extends RefCounted
## Deterministic voxel landmarks authored into the persistent world block map.

const SOLID_GROUND := ["grass", "dirt", "stone", "rock", "sand", "gravel"]
const RiverGeometrySource = preload("res://scripts/river_geometry_source.gd")

func populate(blocks: Dictionary) -> Dictionary:
	# Search two forward-facing settlement zones on opposite valley flanks.
	# Candidate ranking uses the generated voxel heightfield, water occupancy,
	# local grade and existing foliage—not a blind coordinate assignment.
	var surface_index := _build_surface_index(blocks)
	var castle_site := _find_site(surface_index, Vector2i(30, -36), 8, 8, [], Vector2i(20, -44), Vector2i(40, -28))
	var village_site := _find_site(surface_index, Vector2i(-30, -36), 8, 10, [castle_site], Vector2i(-40, -44), Vector2i(-20, -28), 3)
	if castle_site == Vector2i(9999, 9999) or village_site == Vector2i(9999, 9999):
		return {"ok": false, "castle": castle_site, "village": village_site, "added": 0}
	var castle_metrics := _site_metrics(surface_index, castle_site, 8)
	var village_metrics := _site_metrics(surface_index, village_site, 10)
	var before := blocks.size()
	_clear_foliage_footprint(blocks, castle_site, 8)
	_clear_foliage_footprint(blocks, village_site, 10)
	_build_castle(blocks, castle_site)
	var natural_surface: Dictionary = surface_index["height"]
	var market_stall_blocks := _build_village(blocks, village_site, natural_surface)
	var castle_road := _build_surface_road(blocks, [
		Vector2i(0, -25), Vector2i(0, -29), Vector2i(12, -30),
		Vector2i(castle_site.x, castle_site.y - 15)
	], natural_surface, 0)
	var village_road := _build_surface_road(blocks, [
		Vector2i(0, -25), Vector2i(0, -29), Vector2i(-12, -30), village_site + Vector2i(0, 4)
	], natural_surface, 0)
	var road_voxels := castle_road + village_road
	return {
		"ok": true,
		"castle": castle_site,
		"village": village_site,
		"added": blocks.size() - before,
		"castle_blocks": _count_region(blocks, castle_site, 9),
		"village_blocks": _count_region(blocks, village_site, 15),
		"castle_grade": int(castle_metrics["grade"]),
		"village_grade": int(village_metrics["grade"]),
		"castle_elevation": int(castle_metrics["mean"]),
		"village_elevation": int(village_metrics["mean"]),
		"market_stalls": 3 if market_stall_blocks >= 100 else 0,
		"market_stall_blocks": market_stall_blocks,
		"road_voxels": road_voxels
	}

func _build_surface_index(blocks: Dictionary) -> Dictionary:
	var surface: Dictionary = {}
	var foliage: Dictionary = {}
	var water: Dictionary = {}
	for position_variant in blocks:
		var position: Vector3i = position_variant
		var kind := str(blocks[position])
		var key := Vector2i(position.x, position.z)
		if kind in SOLID_GROUND:
			if not surface.has(key) or position.y > int(surface[key]):
				surface[key] = position.y
		elif kind in ["wood", "leaves"]:
			foliage[key] = true
		elif kind == "water":
			water[key] = true
	return {"height": surface, "foliage": foliage, "water": water}

func _surface_y(blocks: Dictionary, x: int, z: int) -> int:
	for y in range(24, -6, -1):
		var kind := str(blocks.get(Vector3i(x, y, z), ""))
		if kind in SOLID_GROUND:
			return y
	return -999

func _site_metrics(index: Dictionary, center: Vector2i, half_extent: int) -> Dictionary:
	var surface: Dictionary = index["height"]
	var low := 999
	var high := -999
	var total := 0
	var samples := 0
	for x in range(center.x - half_extent, center.x + half_extent + 1):
		for z in range(center.y - half_extent, center.y + half_extent + 1):
			var height := int(surface.get(Vector2i(x, z), -999))
			if height < 0:
				continue
			low = mini(low, height)
			high = maxi(high, height)
			total += height
			samples += 1
	return {"grade": high - low, "mean": int(round(float(total) / float(maxi(samples, 1))))}

func _find_site(index: Dictionary, desired: Vector2i, radius: int, half_extent: int, excluded: Array = [], zone_min: Vector2i = Vector2i(-56, -56), zone_max: Vector2i = Vector2i(56, 56), max_grade: int = 2) -> Vector2i:
	var surface: Dictionary = index["height"]
	var foliage: Dictionary = index["foliage"]
	var water: Dictionary = index["water"]
	var best := Vector2i(9999, 9999)
	var best_score := INF
	var scanned := 0
	var dry_rejected := 0
	var foliage_rejected := 0
	var grade_rejected := 0
	var elevation_rejected := 0
	var best_foliage_count := 999999
	for x in range(zone_min.x, zone_max.x + 1):
		for z in range(zone_min.y, zone_max.y + 1):
			var candidate := Vector2i(x, z)
			scanned += 1
			if candidate.distance_to(desired) > float(radius + 12):
				continue
			var too_close := false
			for other_variant in excluded:
				var other: Vector2i = other_variant
				if other != Vector2i(9999, 9999) and candidate.distance_to(other) < 38.0:
					too_close = true
					break
			if too_close:
				continue
			var low := 999
			var high := -999
			var total := 0
			var samples := 0
			var footprint_foliage := 0
			var valid := true
			# A one-cell dry-ground buffer protects the district edge from water
			# and voids. Existing trees are excluded only from the actual build
			# footprint, allowing the surrounding woodland to remain a frame.
			for px in range(x - half_extent - 1, x + half_extent + 2):
				for pz in range(z - half_extent - 1, z + half_extent + 2):
					var key := Vector2i(px, pz)
					var ground := int(surface.get(key, -999))
					var inside_footprint := absi(px - x) <= half_extent and absi(pz - z) <= half_extent
					# Keep the complete building footprint outside the generated wet-silt
					# ribbon. A one-cell water check alone allowed shoreline geometry to
					# pass beneath otherwise dry foundations and appear as white slabs.
					var river_clearance := RiverGeometrySource.signed_distance_to_water_union(float(px) + 0.5, float(pz) + 0.5, 56.0)
					if ground < 2 or water.has(key) or (inside_footprint and river_clearance <= RiverGeometrySource.BANK_SLOPE_WIDTH + 1.25):
						dry_rejected += 1
						valid = false
						break
					if inside_footprint:
						if foliage.has(key):
							footprint_foliage += 1
						low = mini(low, ground)
						high = maxi(high, ground)
						total += ground
						samples += 1
				if not valid:
					break
			if not valid:
				continue
			if high - low > max_grade:
				grade_rejected += 1
				continue
			var mean_height := float(total) / float(maxi(samples, 1))
			if mean_height < 2.0 or mean_height > 11.0:
				elevation_rejected += 1
				continue
			# Prefer the target camera-facing zone, a stable low-grade bench,
			# and a mid-valley elevation that will not hide the buildings.
			var score := candidate.distance_to(desired) * 1.0 + float(high - low) * 5.0 + absf(mean_height - 7.0) * 0.7 + float(footprint_foliage) * 0.12
			if score < best_score:
				best_score = score
				best_foliage_count = footprint_foliage
				best = candidate
	print("WORLD_LANDMARK_SITE_SCAN desired=", desired, " half_extent=", half_extent, " max_grade=", max_grade, " scanned=", scanned, " dry_rejected=", dry_rejected, " foliage_rejected=", foliage_rejected, " grade_rejected=", grade_rejected, " elevation_rejected=", elevation_rejected, " selected=", best)
	return best

func _clear_foliage_footprint(blocks: Dictionary, center: Vector2i, half_extent: int) -> void:
	# Settlement footprints are authored clearings: remove only trunks and
	# leaves inside the chosen build parcel, never the surrounding woodland.
	for x in range(center.x - half_extent, center.x + half_extent + 1):
		for z in range(center.y - half_extent, center.y + half_extent + 1):
			for y in range(-8, 40):
				var position := Vector3i(x, y, z)
				var kind := str(blocks.get(position, ""))
				if kind in ["wood", "leaves"]:
					blocks.erase(position)

func _natural_surface_y(surface: Dictionary, x: int, z: int) -> int:
	return int(surface.get(Vector2i(x, z), -999))

func _build_surface_road(blocks: Dictionary, route: Array, natural_surface: Dictionary = {}, road_half_width: int = 1) -> int:
	var placed := 0
	if road_half_width == 0:
		# A one-cell trail must be four-connected in the same grid that the
		# gameplay traversal and pathfinding use. Rounded floating samples can
		# otherwise jump diagonally between cells, creating a visually continuous
		# but physically disconnected gravel ribbon.
		var centreline: Array[Vector2i] = []
		var included: Dictionary = {}
		var previous_cell := Vector2i.ZERO
		var has_previous := false
		for segment in range(route.size() - 1):
			var start_point: Vector2i = route[segment]
			var finish_point: Vector2i = route[segment + 1]
			var delta := Vector2(float(finish_point.x - start_point.x), float(finish_point.y - start_point.y))
			var distance := delta.length()
			var steps := maxi(1, int(ceil(distance * 2.0)))
			for step in range(steps + 1):
				var t := float(step) / float(steps)
				var sample := Vector2(float(start_point.x), float(start_point.y)).lerp(Vector2(float(finish_point.x), float(finish_point.y)), t)
				var cell := Vector2i(roundi(sample.x), roundi(sample.y))
				if has_previous and cell != previous_cell:
					var move_x := cell.x - previous_cell.x
					var move_z := cell.y - previous_cell.y
					if absi(move_x) == 1 and absi(move_z) == 1:
						# Step along the dominant route axis first. The inserted cell
						# stays adjacent to both endpoints and minimizes lateral drift.
						var connector := Vector2i(cell.x, previous_cell.y) if absf(delta.x) >= absf(delta.y) else Vector2i(previous_cell.x, cell.y)
						if not included.has(connector):
							included[connector] = true
							centreline.append(connector)
				if not included.has(cell):
					included[cell] = true
					centreline.append(cell)
				previous_cell = cell
				has_previous = true
		for cell in centreline:
			var ground := _natural_surface_y(natural_surface, cell.x, cell.y) if not natural_surface.is_empty() else _surface_y(blocks, cell.x, cell.y)
			if ground < 2 or str(blocks.get(Vector3i(cell.x, 3, cell.y), "")) == "water":
				continue
			var top_kind := str(blocks.get(Vector3i(cell.x, ground, cell.y), ""))
			if top_kind in ["grass", "dirt", "stone", "rock", "sand", "gravel"] and top_kind != "gravel":
				blocks[Vector3i(cell.x, ground, cell.y)] = "gravel"
				placed += 1
		return placed
	for segment in range(route.size() - 1):
		var start: Vector2i = route[segment]
		var finish: Vector2i = route[segment + 1]
		var delta := Vector2(float(finish.x - start.x), float(finish.y - start.y))
		var distance := delta.length()
		var steps := maxi(1, int(ceil(distance * 2.0)))
		var side := Vector2(-delta.y, delta.x).normalized()
		for step in range(steps + 1):
			var t := float(step) / float(steps)
			var center := Vector2(float(start.x), float(start.y)).lerp(Vector2(float(finish.x), float(finish.y)), t)
			for lane in range(-road_half_width, road_half_width + 1):
				var point := center + side * float(lane)
				var x := int(round(point.x))
				var z := int(round(point.y))
				var ground := _natural_surface_y(natural_surface, x, z) if not natural_surface.is_empty() else _surface_y(blocks, x, z)
				if ground < 2 or str(blocks.get(Vector3i(x, 3, z), "")) == "water":
					continue
				var top_kind := str(blocks.get(Vector3i(x, ground, z), ""))
				if top_kind in ["grass", "dirt", "stone", "rock", "sand", "gravel"]:
					if top_kind != "gravel":
						blocks[Vector3i(x, ground, z)] = "gravel"
						placed += 1
	return placed

func _put(blocks: Dictionary, x: int, y: int, z: int, kind: String) -> void:
	blocks[Vector3i(x, y, z)] = kind

func _clear(blocks: Dictionary, x: int, y: int, z: int) -> void:
	blocks.erase(Vector3i(x, y, z))

func _fill(blocks: Dictionary, x0: int, x1: int, y0: int, y1: int, z0: int, z1: int, kind: String) -> void:
	for x in range(x0, x1 + 1):
		for y in range(y0, y1 + 1):
			for z in range(z0, z1 + 1):
				_put(blocks, x, y, z, kind)

func _build_castle(blocks: Dictionary, site: Vector2i) -> void:
	var x := site.x
	var z := site.y
	var ground := -999
	for px in range(x - 8, x + 9):
		for pz in range(z - 8, z + 9):
			ground = maxi(ground, _surface_y(blocks, px, pz))
	var base := ground + 1
	# A stepped stone plinth follows every terrain column and never floats.
	for px in range(x - 8, x + 9):
		for pz in range(z - 8, z + 9):
			var column_ground := _surface_y(blocks, px, pz)
			for py in range(column_ground + 1, base + 2):
				_put(blocks, px, py, pz, "stone_brick")
	# Outer curtain walls. The south gate is left open for a walkable entrance.
	for y in range(base + 2, base + 6):
		for offset in range(-7, 8):
			if not (y < base + 5 and absi(offset) <= 1):
				_put(blocks, x + offset, y, z - 7, "stone_brick")
			_put(blocks, x + offset, y, z + 7, "stone_brick")
			_put(blocks, x - 7, y, z + offset, "stone_brick")
			_put(blocks, x + 7, y, z + offset, "stone_brick")
	# Four crenellated towers with timber roof caps and narrow slit windows.
	for tx in [-7, 7]:
		for tz in [-7, 7]:
			_fill(blocks, x + tx - 1, x + tx + 1, base + 2, base + 9, z + tz - 1, z + tz + 1, "stone_brick")
			_clear(blocks, x + tx, base + 4, z + tz - 1)
			_clear(blocks, x + tx, base + 6, z + tz - 1)
			_fill(blocks, x + tx - 2, x + tx + 2, base + 10, base + 10, z + tz - 2, z + tz + 2, "planks")
			for edge in range(-2, 3, 2):
				_put(blocks, x + tx + edge, base + 11, z + tz, "stone_brick")
				_put(blocks, x + tx, base + 11, z + tz + edge, "stone_brick")
	# Main keep: solid lower walls, upper hall, recessed windows and layered roof.
	_fill(blocks, x - 4, x + 4, base + 2, base + 7, z - 4, z + 4, "stone_brick")
	for ix in range(x - 3, x + 4):
		for iy in range(base + 3, base + 7):
			for iz in range(z - 3, z + 4):
				_clear(blocks, ix, iy, iz)
	_fill(blocks, x - 3, x + 3, base + 2, base + 2, z - 3, z + 3, "wood")
	for wx in [-2, 0, 2]:
		for wy in [base + 4, base + 6]:
			_put(blocks, x + wx, wy, z - 4, "crystal")
			_put(blocks, x + wx, wy, z + 4, "crystal")
	for edge in range(-4, 5):
		_put(blocks, x + edge, base + 8, z - 4, "planks")
		_put(blocks, x + edge, base + 8, z + 4, "planks")
		_put(blocks, x - 4, base + 8, z + edge, "planks")
		_put(blocks, x + 4, base + 8, z + edge, "planks")
	for layer in range(4):
		var half := 4 - layer
		_fill(blocks, x - half, x + half, base + 9 + layer, base + 9 + layer, z - half, z + half, "planks")
	# Raised causeway links the gate to the outer approach.
	for step in range(1, 8):
		_fill(blocks, x - 1, x + 1, base + 1, base + 1, z - 7 - step, z - 7 - step, "stone_brick")
		if step % 2 == 0:
			_put(blocks, x - 2, base + 2, z - 7 - step, "stone_brick")
			_put(blocks, x + 2, base + 2, z - 7 - step, "stone_brick")

func _build_house(blocks: Dictionary, x: int, z: int, ground: int, width: int, depth: int, natural_surface: Dictionary = {}) -> void:
	var hx := int(floor(float(width) * 0.5))
	var hz := int(floor(float(depth) * 0.5))
	# Establish one floor datum from the highest natural column in the
	# footprint. Hidden support is stone; only the perimeter gets a visible
	# stone-brick plinth, while the interior receives a timber floor.
	var floor_y := ground
	for fx in range(x - hx, x + hx + 1):
		for fz in range(z - hz, z + hz + 1):
			floor_y = maxi(floor_y, _natural_surface_y(natural_surface, fx, fz) if not natural_surface.is_empty() else _surface_y(blocks, fx, fz))
	if floor_y < 2:
		return
	for fx in range(x - hx, x + hx + 1):
		for fz in range(z - hz, z + hz + 1):
			var column_ground := _natural_surface_y(natural_surface, fx, fz) if not natural_surface.is_empty() else _surface_y(blocks, fx, fz)
			for fy in range(column_ground + 1, floor_y):
				# Earth-packed interior support blends into the natural hillside;
				# reserve stone for the exposed perimeter plinth only.
				_put(blocks, fx, fy, fz, "dirt")
			var is_perimeter := fx == x - hx or fx == x + hx or fz == z - hz or fz == z + hz
			_put(blocks, fx, floor_y, fz, "stone_brick" if is_perimeter else "planks")
	var base := floor_y
	for y in range(base + 1, base + 4):
		for dx in range(-hx, hx + 1):
			_put(blocks, x + dx, y, z - hz, "planks")
			_put(blocks, x + dx, y, z + hz, "planks")
		for dz in range(-hz, hz + 1):
			_put(blocks, x - hx, y, z + dz, "planks")
			_put(blocks, x + hx, y, z + dz, "planks")
	# Warm timber frame, windows and a clear two-block doorway.
	for wx in [-hx + 1, hx - 1]:
		_put(blocks, x + wx, base + 1, z - hz, "wood")
		_put(blocks, x + wx, base + 2, z - hz, "wood")
		_put(blocks, x + wx, base + 2, z - hz, "crystal")
	_put(blocks, x, base + 1, z - hz, "wood")
	_clear(blocks, x, base + 1, z + hz)
	_clear(blocks, x, base + 2, z + hz)
	# Stepped pitched roof with overhanging eaves.
	for layer in range(hz + 1):
		var roof_z := hz - layer
		_fill(blocks, x - hx - 1 + layer, x + hx + 1 - layer, base + 4 + layer, base + 4 + layer, z - roof_z, z + roof_z, "planks")
	_put(blocks, x, base + 5 + hz, z, "wood")

func _build_village(blocks: Dictionary, site: Vector2i, natural_surface: Dictionary) -> int:
	var x := site.x
	var z := site.y
	# The market is laid out from the immutable natural heightfield captured
	# before any building is placed. A structure's roof/counter must never be
	# mistaken for terrain when calculating plaza or road elevations.
	for offset in [Vector2i(-7, -7), Vector2i(7, -7), Vector2i(-7, -1), Vector2i(7, -1)]:
		var hx: int = x + offset.x
		var hz: int = z + offset.y
		var ground := _natural_surface_y(natural_surface, hx, hz)
		if ground >= 2:
			_build_house(blocks, hx, hz, ground, 5 if offset.x < 0 else 7, 5, natural_surface)

	# A civic square is not a raised stone platform. Keep its central
	# gathering area on the natural ground and build only narrow, walkable
	# gravel routes around the perimeter and through the centre. This preserves
	# the terrain relief and prevents a single broad paving sheet from visually
	# flattening the settlement.
	for px in range(x - 9, x + 10):
		for pz in range(z + 2, z + 11):
			var is_perimeter_lane := absi(px - x) == 9 or pz == z + 10
			var is_central_crossing := pz in [z + 3, z + 4]
			var is_stall_apron := pz == z + 8 and px in range(x - 8, x + 9)
			if not (is_perimeter_lane or is_central_crossing or is_stall_apron):
				continue
			var ground := _natural_surface_y(natural_surface, px, pz)
			if ground >= 2:
				_put(blocks, px, ground, pz, "gravel")

	# Three individual stalls face the open southern side of the square.
	# Distinct roof materials, sign panels and display goods create readable
	# silhouettes without relying on colour-only changes.
	var market_stall_blocks := 0
	market_stall_blocks += _build_market_stall(blocks, x - 6, z + 6, "planks", "gold", natural_surface)
	market_stall_blocks += _build_market_stall(blocks, x, z + 6, "stone_brick", "crystal", natural_surface)
	market_stall_blocks += _build_market_stall(blocks, x + 6, z + 6, "wood", "iron", natural_surface)

	# Branch lanes connect house entrances to the plaza. Every route samples
	# natural terrain, not the top of nearby buildings or market furniture.
	for route_variant in [
		[Vector2i(-7, -5), Vector2i(-8, -5), Vector2i(-8, 2), Vector2i(0, 2), Vector2i(0, 4)],
		[Vector2i(7, -5), Vector2i(8, -5), Vector2i(8, 2), Vector2i(0, 2), Vector2i(0, 4)],
		[Vector2i(-7, 1), Vector2i(-8, 1), Vector2i(0, 1), Vector2i(0, 4)],
		[Vector2i(7, 1), Vector2i(8, 1), Vector2i(0, 1), Vector2i(0, 4)]
	]:
		var route: Array = route_variant
		var world_route: Array[Vector2i] = []
		for route_point_variant in route:
			var route_point: Vector2i = route_point_variant
			world_route.append(site + route_point)
		_build_surface_road(blocks, world_route, natural_surface, 0)

	# A side boulevard approaches the market from the bridge and terminates
	# at the public edge of the square, clear of all three vendor footprints.
	_build_surface_road(blocks, [
		site + Vector2i(9, 14),
		site + Vector2i(9, 2),
		site + Vector2i(0, 2),
		site + Vector2i(0, 4)
	], natural_surface, 0)
	return market_stall_blocks

func _build_market_stall(blocks: Dictionary, x: int, z: int, roof_kind: String, display_kind: String, natural_surface: Dictionary) -> int:
	var before := blocks.size()
	var ground := _natural_surface_y(natural_surface, x, z)
	if ground < 2:
		return 0
	var stall_ground := ground
	for dx in range(-2, 3):
		for dz in range(-1, 2):
			stall_ground = maxi(stall_ground, _natural_surface_y(natural_surface, x + dx, z + dz))
	var base := stall_ground + 1
	# Timber posts are supported independently by the natural terrain at each
	# corner, so a sloped site cannot leave a floating canopy or counter.
	for dx in [-2, 2]:
		for dz in [-1, 1]:
			var post_ground := _natural_surface_y(natural_surface, x + dx, z + dz)
			if post_ground < 2:
				return 0
			for support_y in range(post_ground + 1, base + 1):
				_put(blocks, x + dx, support_y, z + dz, "wood")
			for dy in range(4):
				_put(blocks, x + dx, base + dy, z + dz, "wood")

	# Service counter faces the plaza. Each segment follows its own ground
	# height and carries a visible product block above the timber counter.
	for dx in range(-1, 2):
		var counter_ground := _natural_surface_y(natural_surface, x + dx, z)
		for support_y in range(counter_ground + 1, base + 2):
			_put(blocks, x + dx, support_y, z, "wood")
		_put(blocks, x + dx, base + 2, z, "wood")
	_put(blocks, x, base + 3, z, display_kind)

	# Canopy uses a deep fascia and a central raised sign, making the three
	# stalls distinct in silhouette as well as in their merchandise.
	for dx in range(-2, 3):
		for dz in range(-1, 2):
			_put(blocks, x + dx, base + 4, z + dz, roof_kind if (dx + dz) % 2 == 0 else "planks")
	for dx in range(-2, 3):
		_put(blocks, x + dx, base + 3, z - 1, "wood")
	_put(blocks, x, base + 5, z - 1, display_kind)
	_put(blocks, x - 1, base + 5, z - 1, "wood")
	_put(blocks, x + 1, base + 5, z - 1, "wood")
	return blocks.size() - before

func _count_region(blocks: Dictionary, center: Vector2i, radius: int) -> int:
	var count := 0
	for pos in blocks:
		var cell: Vector3i = pos
		if Vector2(float(cell.x - center.x), float(cell.z - center.y)).length() <= float(radius):
			count += 1
	return count