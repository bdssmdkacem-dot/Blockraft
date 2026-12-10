extends SceneTree
## Ensures the generated terrain is traversable rather than ending in abrupt voxel cliffs.

const GAME_SCENE := "res://scenes/main.tscn"
const GROUND_KINDS := ["grass", "dirt", "stone", "rock", "sand", "gravel"]

func _initialize() -> void:
	call_deferred("_run")

func _run() -> void:
	var packed := load(GAME_SCENE) as PackedScene
	if packed == null:
		_fail("Could not load gameplay scene")
		return
	var game := packed.instantiate() as Node3D
	if game == null:
		_fail("Gameplay scene root is not Node3D")
		return
	# Each acceptance script shares Godot's user:// directory inside the CI
	# container. Remove any snapshot written by an earlier test so this check
	# measures the current procedural generator, not an older saved world.
	game.call("_clear_old_save")
	# _clear_old_save removes the primary snapshot; remove its recovery backup too
	# so this acceptance run cannot silently load an older generated world.
	var backup_path := "user://world_blocks.json.bak"
	if FileAccess.file_exists(backup_path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(backup_path))
	root.add_child(game)
	var ready := false
	for _frame in range(900):
		await process_frame
		if game.get("world_initialized") == true:
			ready = true
			break
	if not ready:
		_fail("World did not initialize")
		return
	if float(game.get("world_generation_ms")) <= 0.0:
		_fail("Terrain test did not run a fresh procedural generation pass")
		return

	# Wet-silt vertex colours define the shoreline palette. A tinted base
	# material multiplies those colours and washes the bank into pale beige.
	var material_table: Dictionary = game.get("block_materials")
	var wet_silt_base_material := material_table.get("wet_silt") as StandardMaterial3D
	if wet_silt_base_material == null or not wet_silt_base_material.albedo_color.is_equal_approx(Color.WHITE) or wet_silt_base_material.shading_mode != BaseMaterial3D.SHADING_MODE_UNSHADED or wet_silt_base_material.cull_mode != BaseMaterial3D.CULL_DISABLED:
		_fail("Wet-silt material must preserve its authored vertex colours without a pale base tint")
		return
	print("RIVER_SHORELINE_VERTEX_COLOR_PASS: neutral unshaded wet-silt material preserves the bank transition palette")

	var blocks: Dictionary = game.get("blocks")
	# Verify the generator's actual deterministic tree placements, not
	# hard-coded coordinates that can drift off the generated terrain.
	var starter_tree_bases: Array = game.get("starter_forest_tree_bases")
	var visible_tree_sides: Dictionary = {}
	for base_variant in starter_tree_bases:
		var tree_base: Vector3i = base_variant
		var ground_kind := str(blocks.get(tree_base - Vector3i.UP, ""))
		if str(blocks.get(tree_base, "")) != "wood" or not GROUND_KINDS.has(ground_kind):
			_fail("Starter flank tree is not grounded at %s: trunk=%s ground=%s" % [tree_base, str(blocks.get(tree_base, "")), ground_kind])
			return
		if tree_base.x <= -7:
			visible_tree_sides[-1] = true
		elif tree_base.x >= 7:
			visible_tree_sides[1] = true
		else:
			_fail("Starter flank tree intrudes into the central camera corridor at %s" % tree_base)
			return
		if tree_base.z < -40 or tree_base.z > -20:
			_fail("Starter flank tree is outside the river review view at %s" % tree_base)
			return
		var radial_distance := Vector2(float(tree_base.x), float(tree_base.z)).length()
		var river_clearance := absf(float(tree_base.z) - float(game.call("_primary_river_centerline", float(tree_base.x))))
		if radial_distance > 12.0 and radial_distance < 48.0:
			river_clearance = minf(river_clearance, absf(float(tree_base.z) - float(game.call("_scenic_river_centerline", float(tree_base.x)))))
		if river_clearance < 5.8:
			_fail("Starter flank tree crowds the river-bank transition at %s: clearance=%.2f" % [tree_base, river_clearance])
			return
	if starter_tree_bases.size() < 2 or not visible_tree_sides.has(-1) or not visible_tree_sides.has(1):
		_fail("Starter river view needs grounded trees on both visible banks; count=%d west=%s east=%s" % [starter_tree_bases.size(), visible_tree_sides.has(-1), visible_tree_sides.has(1)])
		return
	print("STARTER_RIVER_VISIBLE_FOREST_PASS grounded_flank_trees=", starter_tree_bases.size(), " west=", visible_tree_sides.has(-1), " east=", visible_tree_sides.has(1))

	var surface_heights: Dictionary = {}
	var water_columns: Dictionary = {}
	# The replacement bridge is an independent static structure, not voxel
	# terrain. Keep this map empty; its deck and bank contacts are checked by
	# test_bridge_acceptance.gd against the actual physics collider.
	var bridge_columns: Dictionary = {}
	# Exclude the cleared bridge opening and its one-cell edge halo from
	# natural slope continuity. The dedicated bridge test verifies both bank
	# transitions and the actual deck collision across this engineered cut.
	for bridge_x in range(-3, 4):
		for bridge_z in range(-24, -10):
			bridge_columns[Vector2i(bridge_x, bridge_z)] = true
	for position in blocks:
		var kind := str(blocks[position])
		var p: Vector3i = position
		if kind == "water":
			var water_key := Vector2i(p.x, p.z)
			water_columns[water_key] = int(water_columns.get(water_key, 0)) + 1
		var key := Vector2i(p.x, p.z)
		if bridge_columns.has(key):
			continue
		# Bridge timber is a separate elevated structure with its own collision
		# and traversal acceptance test. Do not mix its deck/approach tops into
		# the procedural dry-ground slope field: lateral wood-to-bank adjacency
		# is not a terrain slope. The dedicated bridge test raycasts every lane.
		if kind not in GROUND_KINDS:
			continue
		if not surface_heights.has(key) or p.y > int(surface_heights[key]):
			surface_heights[key] = p.y
	if surface_heights.size() < 10000:
		_fail("Too few terrain columns were generated: %d" % surface_heights.size())
		return

	# The forward river must be a real, modestly varied channel rather than a
	# one-cell slit or an oversized flooded plain. Sample its visible approach.
	var river_rows := 0
	var widest_river_run := 0
	for z in range(-22, -10):
		var current_run := 0
		var row_widest := 0
		for x in range(-12, 13):
			if water_columns.has(Vector2i(x, z)):
				current_run += 1
				row_widest = maxi(row_widest, current_run)
			else:
				current_run = 0
		if row_widest > 0:
			river_rows += 1
			widest_river_run = maxi(widest_river_run, row_widest)
	if river_rows < 5 or widest_river_run < 3 or widest_river_run > 12:
		_fail("Forward river channel is not a traversable, varied-width stream: wet_rows=%d widest_run=%d" % [river_rows, widest_river_run])
		return
	var shallow_river_columns := 0
	var deep_river_columns := 0
	for water_key_variant in water_columns:
		var water_key: Vector2i = water_key_variant
		if water_key.x < -12 or water_key.x > 12 or water_key.y < -22 or water_key.y > -10:
			continue
		var water_depth := int(water_columns[water_key])
		if water_depth == 1:
			shallow_river_columns += 1
		elif water_depth >= 2:
			deep_river_columns += 1
	if shallow_river_columns < 8 or deep_river_columns < 8:
		_fail("River needs both shallow shoreline shelves and a deeper centre: shallow=%d deep=%d" % [shallow_river_columns, deep_river_columns])
		return

	# The scenic crossing must have a broad, smoothly varying meander. This
	# prevents a visually straight channel or a one-cell side-to-side jump.
	var scenic_min := INF
	var scenic_max := -INF
	var previous_center := 0.0
	var previous_delta := 0.0
	var centerline_turns := 0
	var max_centerline_step := 0.0
	for sample_x in range(-24, 25):
		var center_x := float(game.call("_scenic_river_centerline", float(sample_x)))
		scenic_min = minf(scenic_min, center_x)
		scenic_max = maxf(scenic_max, center_x)
		if sample_x > -24:
			var delta := center_x - previous_center
			max_centerline_step = maxf(max_centerline_step, absf(delta))
			if previous_delta != 0.0 and delta * previous_delta < 0.0:
				centerline_turns += 1
			previous_delta = delta
		previous_center = center_x
	if scenic_max - scenic_min < 8.0 or max_centerline_step > 0.7 or centerline_turns < 1:
		_fail("Scenic river meander is too straight or abrupt: range=%.2f max_step=%.2f turns=%d" % [scenic_max - scenic_min, max_centerline_step, centerline_turns])
		return

	var bridge_replacement := game.get_node_or_null("GeneratedWorld/RiverBridge") as Node3D
	if bridge_replacement == null or str(bridge_replacement.get_meta("design", "")) != "timber_truss_replacement":
		_fail("Complete timber-truss bridge replacement is missing from generated world")
		return
	if bridge_replacement.find_children("*", "MeshInstance3D", true, false).size() != 5 or int(bridge_replacement.get_meta("mesh_batch_count", 0)) != 5:
		_fail("Replacement bridge does not contain five optimized material batches for its deck and paired trusses")
		return
	for pad_x in range(-3, 4):
		for pad_z in range(-3, 4):
			var pad_distance := maxi(absi(pad_x), absi(pad_z))
			var expected_pad_height := 3 if pad_distance == 3 else 4
			if int(surface_heights.get(Vector2i(pad_x, pad_z), -999)) != expected_pad_height:
				_fail("Spawn landing pad is not level at (%d,%d)" % [pad_x, pad_z])
				return

	var annulus_min := 999
	var annulus_max := -999
	var annulus_heights: Dictionary = {}
	for key_variant in surface_heights:
		var key: Vector2i = key_variant
		var radius := Vector2(float(key.x), float(key.y)).length()
		if radius >= 14.0 and radius <= 42.0:
			var h := int(surface_heights[key])
			annulus_min = mini(annulus_min, h)
			annulus_max = maxi(annulus_max, h)
			annulus_heights[h] = true
	if annulus_max - annulus_min < 8 or annulus_heights.size() < 8:
		_fail("surrounding hills lack gradual but visible relief: min=%d max=%d range=%d unique_heights=%d" % [annulus_min, annulus_max, annulus_max - annulus_min, annulus_heights.size()])
		return

	var worst_step := 0
	var steep_edges := 0
	var worst_edge := ""
	var samples: Array[String] = []
	for key in surface_heights:
		var height := int(surface_heights[key])
		for offset in [Vector2i(1, 0), Vector2i(0, 1)]:
			var neighbor_key: Vector2i = key + offset
			if not surface_heights.has(neighbor_key):
				continue
			# Water channels are intentionally below the walking surface; their
			# banks are not adjacent walkable ground columns.
			if water_columns.has(key) or water_columns.has(neighbor_key):
				continue
			var neighbor_height := int(surface_heights[neighbor_key])
			var step := absi(height - neighbor_height)
			if step > worst_step:
				worst_step = step
				worst_edge = "%s=%d -> %s=%d" % [key, height, neighbor_key, neighbor_height]
			if step > 1:
				steep_edges += 1
				if samples.size() < 16:
					samples.append("%s=%d -> %s=%d" % [key, height, neighbor_key, neighbor_height])
	# After the 0.45-block slope relaxation, adjacent dry ground must round to
	# at most one voxel step; any two-block edge is a real traversal defect.
	if worst_step > 1 or steep_edges > 0:
		var diagnostic_rows: Array[String] = []
		for debug_z in range(24, 35):
			var row: Array[String] = []
			for debug_x in range(-33, -27):
				var debug_key := Vector2i(debug_x, debug_z)
				var debug_height := int(surface_heights.get(debug_key, -999))
				var wet_marker := "W" if water_columns.has(debug_key) else "-"
				row.append("%d%s" % [debug_height, wet_marker])
			diagnostic_rows.append("%d: %s" % [debug_z, " ".join(row)])
		push_error("TERRAIN_WALKABILITY_GRID x=-33..-28 z=24..34: " + " | ".join(diagnostic_rows))
		push_error("Terrain edge samples: " + str(samples))
		_fail("Generated terrain still contains %d abrupt edges; worst adjacent height difference is %d blocks at %s" % [steep_edges, worst_step, worst_edge])
		return
	# Cardinal water occupancy may replace only the face directly looking
	# into that water column. Diagonal water rounds the top contour but must
	# leave the cardinal wall and its collision intact.
	var shoreline_edges_checked := 0
	var diagonal_edges_checked := 0
	for position_variant in blocks:
		if shoreline_edges_checked >= 64 and diagonal_edges_checked >= 24:
			break
		var position: Vector3i = position_variant
		if position.x < -14 or position.x > 14 or position.z < -27 or position.z > -6:
			continue
		var kind := str(blocks[position])
		if kind not in GROUND_KINDS:
			continue
		for offset in [Vector3i.LEFT, Vector3i.RIGHT, Vector3i.FORWARD, Vector3i.BACK]:
			var same_level_neighbor := str(blocks.get(position + offset, ""))
			if same_level_neighbor != "" and same_level_neighbor != "water":
				continue
			var direct_water := bool(game.call("_bank_face_has_direct_water_neighbor", position.x, position.z, offset))
			var diagonal_water := bool(game.call("_bank_face_has_diagonal_water_neighbor", position.x, position.z, offset))
			if not direct_water and not diagonal_water:
				continue
			var render_groups: Dictionary = {}
			game.call("_append_exposed_render_faces", render_groups, position, kind)
			var rendered_normals: PackedVector3Array = PackedVector3Array()
			for batch_name in render_groups:
				var rendered_group: Dictionary = render_groups[batch_name]
				for normal_variant in rendered_group.get("normals", PackedVector3Array()):
					rendered_normals.append(normal_variant)
			var face_found := false
			for normal in rendered_normals:
				if normal.dot(Vector3(offset)) > 0.99:
					face_found = true
					break
			if direct_water:
				if not face_found:
					_fail("direct water-facing retaining wall is missing from render at %s toward %s" % [position, offset])
					return
				var collision_faces := PackedVector3Array()
				game.call("_append_exposed_collision_faces", collision_faces, position)
				var collision_wall_found := false
				for triangle_index in range(0, collision_faces.size(), 3):
					var ca: Vector3 = collision_faces[triangle_index]
					var cb: Vector3 = collision_faces[triangle_index + 1]
					var cc: Vector3 = collision_faces[triangle_index + 2]
					var collision_normal := (cb - ca).cross(cc - ca).normalized()
					if collision_normal.dot(Vector3(offset)) > 0.99:
						collision_wall_found = true
						break
				if not collision_wall_found:
					_fail("direct water-facing retaining wall is missing from collision at %s toward %s" % [position, offset])
					return
				shoreline_edges_checked += 1
			elif diagonal_water:
				if not face_found:
					_fail("diagonal-only water incorrectly removed cardinal terrain wall at %s toward %s" % [position, offset])
					return
				diagonal_edges_checked += 1
	if shoreline_edges_checked < 16 or diagonal_edges_checked < 8:
		_fail("insufficient direct/diagonal shoreline samples: direct=%d diagonal=%d" % [shoreline_edges_checked, diagonal_edges_checked])
		return
	print("RIVER_DIRECT_DIAGONAL_FACE_PASS direct_replaced=", shoreline_edges_checked, " diagonal_preserved=", diagonal_edges_checked)
	var buffer_groups: Dictionary = {}
	for render_position_variant in blocks:
		var render_position: Vector3i = render_position_variant
		if render_position.x < -14 or render_position.x > 14 or render_position.z < -27 or render_position.z > -6:
			continue
		var render_kind := str(blocks[render_position])
		if render_kind not in GROUND_KINDS and render_kind != "water":
			continue
		game.call("_append_exposed_render_faces", buffer_groups, render_position, render_kind)
	for batch_name_variant in buffer_groups:
		var batch_name := str(batch_name_variant)
		var batch_group: Dictionary = buffer_groups[batch_name]
		var batch_vertices: PackedVector3Array = batch_group.get("vertices", PackedVector3Array())
		var batch_normals: PackedVector3Array = batch_group.get("normals", PackedVector3Array())
		var batch_colors: PackedColorArray = batch_group.get("colors", PackedColorArray())
		var batch_indices: PackedInt32Array = batch_group.get("indices", PackedInt32Array())
		if batch_vertices.size() != batch_normals.size() or batch_vertices.size() != batch_colors.size():
			_fail("render batch %s has mismatched vertex/normal/color buffers: %d/%d/%d" % [batch_name, batch_vertices.size(), batch_normals.size(), batch_colors.size()])
			return
		if batch_indices.size() % 3 != 0:
			_fail("render batch %s has a non-triangle index buffer: %d" % [batch_name, batch_indices.size()])
			return
		for index_value in batch_indices:
			if index_value < 0 or index_value >= batch_vertices.size():
				_fail("render batch %s contains an out-of-range index %d of %d" % [batch_name, index_value, batch_vertices.size()])
				return

	# Measure the actual exposed water contour at sub-cell resolution.
	# Every shoreline edge must retain its shared endpoints and dense, bounded
	# Bezier sampling so the river edge cannot regress into visible grid steps.
	var shoreline_curve_edges := 0
	var shoreline_curve_max_segment := 0.0
	var curve_corner_a: Array[Vector2i] = [
		Vector2i(0, 0), Vector2i(0, 1), Vector2i(1, 1), Vector2i(1, 0)
	]
	var curve_corner_b: Array[Vector2i] = [
		Vector2i(0, 1), Vector2i(1, 1), Vector2i(1, 0), Vector2i(0, 0)
	]
	var curve_sides: Array[Vector3i] = [Vector3i.LEFT, Vector3i.BACK, Vector3i.RIGHT, Vector3i.FORWARD]
	var curve_landward: Array[Vector2i] = [Vector2i(-1, 0), Vector2i(0, 1), Vector2i(1, 0), Vector2i(0, -1)]
	for curve_position_variant in blocks:
		var curve_water_position: Vector3i = curve_position_variant
		if str(blocks[curve_water_position]) != "water" or curve_water_position.x < -14 or curve_water_position.x > 14 or curve_water_position.z < -27 or curve_water_position.z > -6:
			continue
		for curve_side_index in range(4):
			if str(blocks.get(curve_water_position + curve_sides[curve_side_index], "")) == "water":
				continue
			var curve_a_corner: Vector2i = Vector2i(curve_water_position.x + curve_corner_a[curve_side_index].x, curve_water_position.z + curve_corner_a[curve_side_index].y)
			var curve_b_corner: Vector2i = Vector2i(curve_water_position.x + curve_corner_b[curve_side_index].x, curve_water_position.z + curve_corner_b[curve_side_index].y)
			var curve_a: Vector3 = game.call("_water_surface_corner", curve_a_corner, 2)
			var curve_b: Vector3 = game.call("_water_surface_corner", curve_b_corner, 2)
			var curve_points: PackedVector3Array = game.call("_water_surface_edge_points", curve_a, curve_b, curve_landward[curve_side_index], 0.07, 16)
			if curve_points.size() != 17 or curve_points[0].distance_to(curve_a) > 0.0001 or curve_points[16].distance_to(curve_b) > 0.0001:
				_fail("shoreline curve lost shared endpoints or 16-segment tessellation at %s side=%d" % [curve_water_position, curve_side_index])
				return
			for curve_index in range(1, curve_points.size()):
				shoreline_curve_max_segment = maxf(shoreline_curve_max_segment, curve_points[curve_index - 1].distance_to(curve_points[curve_index]))
			shoreline_curve_edges += 1
	if shoreline_curve_edges < 32 or shoreline_curve_max_segment > 0.09:
		_fail("shoreline edge continuity/tessellation failed: edges=%d max_segment=%.3f" % [shoreline_curve_edges, shoreline_curve_max_segment])
		return
	print("RIVER_BANK_EDGE_CONTINUITY_PASS edges=", shoreline_curve_edges, " max_segment=", shoreline_curve_max_segment, " shared_endpoints=true")

	# The bank generator must consume the exact same sampled water contour.
	# This rejects a second independently smoothed shoreline even if both
	# surfaces happen to look close in a single screenshot.
	var global_bank_data: Dictionary = game.call("_build_global_shoreline_bank_paths")
	var global_path_points: Dictionary = {}
	for path_variant in global_bank_data.get("paths", []):
		var global_path: Dictionary = path_variant
		for path_point in global_path.get("points", PackedVector2Array()):
			var path_key := Vector2i(roundi(path_point.x * 100000.0), roundi(path_point.y * 100000.0))
			global_path_points[path_key] = true
	var expected_water_contour_points: Dictionary = {}
	var edge_corners: Array = [
		[Vector2i(0, 0), Vector2i(0, 1)],
		[Vector2i(0, 1), Vector2i(1, 1)],
		[Vector2i(1, 1), Vector2i(1, 0)],
		[Vector2i(1, 0), Vector2i(0, 0)]
	]
	var edge_neighbours: Array[Vector3i] = [Vector3i.LEFT, Vector3i.BACK, Vector3i.RIGHT, Vector3i.FORWARD]
	for water_variant in blocks:
		var water_position: Vector3i = water_variant
		if str(blocks[water_position]) != "water" or water_position.x < -14 or water_position.x > 14 or water_position.z < -27 or water_position.z > -6:
			continue
		if blocks.has(water_position + Vector3i.UP):
			continue
		for edge_index in range(4):
			if str(blocks.get(water_position + edge_neighbours[edge_index], "")) == "water":
				continue
			var corner_a: Vector2i = edge_corners[edge_index][0]
			var corner_b: Vector2i = edge_corners[edge_index][1]
			var point_a: Vector3 = game.call("_water_surface_corner", Vector2i(water_position.x + corner_a.x, water_position.z + corner_a.y), water_position.y)
			var point_b: Vector3 = game.call("_water_surface_corner", Vector2i(water_position.x + corner_b.x, water_position.z + corner_b.y), water_position.y)
			var edge_points: PackedVector3Array = game.call("_water_surface_edge_points", point_a, point_b, Vector2i(edge_neighbours[edge_index].x, edge_neighbours[edge_index].z), 0.07, 16)
			for edge_point in edge_points:
				expected_water_contour_points[Vector2i(roundi(edge_point.x * 100000.0), roundi(edge_point.z * 100000.0))] = true
	for expected_key in expected_water_contour_points:
		if not global_path_points.has(expected_key):
			_fail("global bank contour diverges from rendered water boundary at %s" % str(expected_key))
			return
	if expected_water_contour_points.size() < 64 or int(global_bank_data.get("source_edge_count", 0)) < 16:
		_fail("shared water/bank contour has insufficient connected shoreline samples")
		return
	print("WATER_BANK_SHARED_CONTOUR_PASS water_samples=", expected_water_contour_points.size(), " global_path_samples=", global_path_points.size())

	var water_group: Dictionary = buffer_groups.get("water", {})
	var water_vertices: PackedVector3Array = water_group.get("vertices", PackedVector3Array())
	var water_indices: PackedInt32Array = water_group.get("indices", PackedInt32Array())
	var water_lookup: Dictionary = water_group.get("water_vertex_lookup", {})
	if water_vertices.size() < 64 or water_indices.size() < 192 or water_indices.size() % 3 != 0 or water_lookup.size() != water_vertices.size():
		_fail("water surface is not a welded indexed mesh: vertices=%d indices=%d lookup=%d" % [water_vertices.size(), water_indices.size(), water_lookup.size()])
		return
	for water_index in water_indices:
		if water_index < 0 or water_index >= water_vertices.size():
			_fail("water surface contains an out-of-range welded index %d" % water_index)
			return
	print("WATER_INDEXED_SURFACE_PASS vertices=", water_vertices.size(), " triangles=", water_indices.size() / 3)

	# Rebuild the water top mesh independently for each chunk and compare the
	# actual triangle/plane intersections on both sides of every wet seam.
	var water_chunk_meshes: Dictionary = {}
	for water_variant in blocks:
		var water_position: Vector3i = water_variant
		if str(blocks[water_position]) != "water" or str(blocks.get(water_position + Vector3i.UP, "")) == "water":
			continue
		var water_chunk_key := Vector2i(floori(float(water_position.x) / 16.0), floori(float(water_position.z) / 16.0))
		if not water_chunk_meshes.has(water_chunk_key):
			water_chunk_meshes[water_chunk_key] = {"groups": {}, "cells": 0}
		var chunk_entry: Dictionary = water_chunk_meshes[water_chunk_key]
		var chunk_groups: Dictionary = chunk_entry["groups"]
		game.call("_append_exposed_render_faces", chunk_groups, water_position, "water")
		chunk_entry["groups"] = chunk_groups
		chunk_entry["cells"] = int(chunk_entry["cells"]) + 1
	var water_seams_checked := 0
	for water_chunk_key_variant in water_chunk_meshes:
		var water_chunk_key: Vector2i = water_chunk_key_variant
		for water_neighbour_offset in [Vector2i(1, 0), Vector2i(0, 1)]:
			var water_neighbour_key: Vector2i = water_chunk_key + water_neighbour_offset
			if not water_chunk_meshes.has(water_neighbour_key):
				continue
			var first_entry: Dictionary = water_chunk_meshes[water_chunk_key]
			var second_entry: Dictionary = water_chunk_meshes[water_neighbour_key]
			var first_groups: Dictionary = first_entry["groups"]
			var second_groups: Dictionary = second_entry["groups"]
			var first_water_group: Dictionary = first_groups.get("water", {})
			var second_water_group: Dictionary = second_groups.get("water", {})
			var first_water_vertices: PackedVector3Array = first_water_group.get("vertices", PackedVector3Array())
			var second_water_vertices: PackedVector3Array = second_water_group.get("vertices", PackedVector3Array())
			var seam_coordinate: float = float((water_chunk_key.x + 1) * 16) if water_neighbour_offset.x != 0 else float((water_chunk_key.y + 1) * 16)
			var shared_wet_columns := 0
			for seam_offset in range(16):
				var first_cell := Vector3i(int(seam_coordinate) - 1, 2, water_chunk_key.y * 16 + seam_offset) if water_neighbour_offset.x != 0 else Vector3i(water_chunk_key.x * 16 + seam_offset, 2, int(seam_coordinate) - 1)
				var second_cell := Vector3i(int(seam_coordinate), 2, water_chunk_key.y * 16 + seam_offset) if water_neighbour_offset.x != 0 else Vector3i(water_chunk_key.x * 16 + seam_offset, 2, int(seam_coordinate))
				if str(blocks.get(first_cell, "")) == "water" and str(blocks.get(second_cell, "")) == "water":
					shared_wet_columns += 1
			# A shoreline may legitimately terminate on a chunk plane. Only
			# compare both meshes where water actually crosses the shared seam.
			if shared_wet_columns == 0:
				continue
			var verified_shared_columns := 0
			for seam_offset in range(16):
				var seam_first_cell := Vector3i(int(seam_coordinate) - 1, 2, water_chunk_key.y * 16 + seam_offset) if water_neighbour_offset.x != 0 else Vector3i(water_chunk_key.x * 16 + seam_offset, 2, int(seam_coordinate) - 1)
				var seam_second_cell := Vector3i(int(seam_coordinate), 2, water_chunk_key.y * 16 + seam_offset) if water_neighbour_offset.x != 0 else Vector3i(water_chunk_key.x * 16 + seam_offset, 2, int(seam_coordinate))
				if str(blocks.get(seam_first_cell, "")) != "water" or str(blocks.get(seam_second_cell, "")) != "water":
					continue
				var first_corner_a: Vector2i
				var first_corner_b: Vector2i
				var second_corner_a: Vector2i
				var second_corner_b: Vector2i
				var first_edge_offset: Vector2i
				var second_edge_offset: Vector2i
				if water_neighbour_offset.x != 0:
					first_corner_a = Vector2i(int(seam_coordinate), seam_first_cell.z + 1)
					first_corner_b = Vector2i(int(seam_coordinate), seam_first_cell.z)
					second_corner_a = Vector2i(int(seam_coordinate), seam_second_cell.z)
					second_corner_b = Vector2i(int(seam_coordinate), seam_second_cell.z + 1)
					first_edge_offset = Vector2i(1, 0)
					second_edge_offset = Vector2i(-1, 0)
				else:
					first_corner_a = Vector2i(seam_first_cell.x, int(seam_coordinate))
					first_corner_b = Vector2i(seam_first_cell.x + 1, int(seam_coordinate))
					second_corner_a = Vector2i(seam_second_cell.x + 1, int(seam_coordinate))
					second_corner_b = Vector2i(seam_second_cell.x, int(seam_coordinate))
					first_edge_offset = Vector2i(0, 1)
					second_edge_offset = Vector2i(0, -1)
				var first_a: Vector3 = game.call("_water_surface_corner", first_corner_a, 2)
				var first_b: Vector3 = game.call("_water_surface_corner", first_corner_b, 2)
				var second_a: Vector3 = game.call("_water_surface_corner", second_corner_a, 2)
				var second_b: Vector3 = game.call("_water_surface_corner", second_corner_b, 2)
				var first_edge: PackedVector3Array = game.call("_water_surface_edge_points", first_a, first_b, first_edge_offset, 0.0, 2)
				var second_edge: PackedVector3Array = game.call("_water_surface_edge_points", second_a, second_b, second_edge_offset, 0.0, 2)
				if first_edge.size() != second_edge.size():
					_fail("water seam sample count mismatch at %s -> %s column=%d" % [water_chunk_key, water_neighbour_key, seam_offset])
					return
				for edge_sample in range(first_edge.size()):
					var first_point: Vector3 = first_edge[edge_sample]
					var second_point: Vector3 = second_edge[second_edge.size() - 1 - edge_sample]
					if first_point.distance_to(second_point) > 0.000001:
						_fail("water shared-edge geometry mismatch at %s -> %s column=%d sample=%d first=%s second=%s" % [water_chunk_key, water_neighbour_key, seam_offset, edge_sample, str(first_point), str(second_point)])
						return
					var first_present := false
					for mesh_point in first_water_vertices:
						if mesh_point.distance_to(first_point) <= 0.000001:
							first_present = true
							break
					var second_present := false
					for mesh_point in second_water_vertices:
						if mesh_point.distance_to(second_point) <= 0.000001:
							second_present = true
							break
					if not first_present or not second_present:
						_fail("water shared seam edge is absent from a chunk mesh at %s -> %s column=%d sample=%d" % [water_chunk_key, water_neighbour_key, seam_offset, edge_sample])
						return
				verified_shared_columns += 1
			if verified_shared_columns != shared_wet_columns:
				_fail("water seam shared-column accounting mismatch at %s -> %s expected=%d actual=%d" % [water_chunk_key, water_neighbour_key, shared_wet_columns, verified_shared_columns])
				return
			water_seams_checked += verified_shared_columns
	if water_seams_checked < 1:
		_fail("no adjacent wet chunks were available for water seam validation")
		return
	print("WATER_GLOBAL_CHUNK_SEAMS_PASS shared_columns=", water_seams_checked)

	# Chunk-level bank acceptance: the renderer and collider consume the same
	# welded vertex/index arrays generated once for each chunk.
	var bank_chunk_keys: Dictionary = {}
	var bank_cell_count := 0
	for bank_position_variant in blocks:
		var bank_position: Vector3i = bank_position_variant
		if bank_position.y > 3 or str(blocks[bank_position]) not in GROUND_KINDS:
			continue
		if bank_position.x < -14 or bank_position.x > 14 or bank_position.z < -27 or bank_position.z > -6:
			continue
		if game.call("_shoreline_cardinal_water_side", bank_position.x, bank_position.z) == Vector3i.ZERO:
			continue
		bank_cell_count += 1
		bank_chunk_keys[Vector2i(floori(float(bank_position.x) / 16.0), floori(float(bank_position.z) / 16.0))] = true
	if bank_cell_count < 32:
		_fail("too few bank cells available for chunk mesh validation: %d" % bank_cell_count)
		return
	var stitched_chunks := 0
	var stitched_vertices := 0
	var stitched_triangles := 0
	var bank_min_luminance := 1.0
	var bank_max_luminance := 0.0
	for chunk_key_variant in bank_chunk_keys:
		var chunk_key: Vector2i = chunk_key_variant
		var bank_timing_samples: Array[int] = []
		var bank_mesh: Dictionary = {}
		for timing_repeat in range(3):
			var bank_build_started_usec := Time.get_ticks_usec()
			var measured_bank_mesh: Dictionary = game.call("_build_chunk_integrated_bank_surface", chunk_key)
			var bank_build_usec := Time.get_ticks_usec() - bank_build_started_usec
			if bank_build_usec <= 0:
				_fail("bank generator did not report a measurable duration at %s" % chunk_key)
				return
			bank_timing_samples.append(bank_build_usec)
			if timing_repeat == 0:
				bank_mesh = measured_bank_mesh
		bank_timing_samples.sort()
		print("RIVER_BANK_GENERATION_TIMING chunk=", chunk_key, " samples_usec=", bank_timing_samples, " median_usec=", bank_timing_samples[1], " max_usec=", bank_timing_samples[2])
		var discarded_slivers := int(bank_mesh.get("discarded_sliver_count", 0))
		if not bool(bank_mesh.get("valid", false)) or int(bank_mesh.get("rejected_triangle_count", -1)) != 0 or discarded_slivers != 0:
			_fail("chunk bank generator reported invalid geometry at %s: rejected=%s discarded_slivers=%d samples=%s" % [chunk_key, bank_mesh.get("rejected_triangle_count", "missing"), discarded_slivers, str(bank_mesh.get("rejected_triangle_samples", []))])
			return
		var shoreline_simplification_error := float(bank_mesh.get("shoreline_simplification_error", INF))
		if shoreline_simplification_error > 0.01:
			_fail("bank tessellation deviates too far from the shared water contour at %s: max_error=%.6f" % [chunk_key, shoreline_simplification_error])
			return
		if int(bank_mesh.get("connected_path_count", 0)) <= 0:
			_fail("chunk bank was not generated from connected shoreline paths at %s" % chunk_key)
			return
		var bank_vertices: PackedVector3Array = bank_mesh.get("vertices", PackedVector3Array())
		var bank_indices: PackedInt32Array = bank_mesh.get("indices", PackedInt32Array())
		var bank_colors: PackedColorArray = bank_mesh.get("colors", PackedColorArray())
		if bank_vertices.size() < 50 or bank_indices.size() < 300 or bank_colors.size() != bank_vertices.size():
			_fail("chunk bank mesh is incomplete at %s: vertices=%d indices=%d colors=%d" % [chunk_key, bank_vertices.size(), bank_indices.size(), bank_colors.size()])
			return
		if bank_indices.size() % 3 != 0:
			_fail("chunk bank index buffer is not triangulated at %s" % chunk_key)
			return
		for triangle_offset in range(0, bank_indices.size(), 3):
			var ia := int(bank_indices[triangle_offset])
			var ib := int(bank_indices[triangle_offset + 1])
			var ic := int(bank_indices[triangle_offset + 2])
			if ia >= bank_vertices.size() or ib >= bank_vertices.size() or ic >= bank_vertices.size():
				_fail("chunk bank index is out of range at %s triangle=%d" % [chunk_key, triangle_offset / 3])
				return
			var triangle_a: Vector3 = bank_vertices[ia]
			var triangle_b: Vector3 = bank_vertices[ib]
			var triangle_c: Vector3 = bank_vertices[ic]
			var triangle_normal := (triangle_b - triangle_a).cross(triangle_c - triangle_a)
			# Chunk surfaces use Godot's clockwise front-face convention:
			# their geometric cross product points opposite the authored UP
			# vertex normal. Require a non-degenerate triangle with negative Y;
			# a positive-Y cross product is back-facing and will be culled.
			if triangle_normal.length_squared() < 0.00000000000001 or triangle_normal.y >= -0.00000001:
				_fail("chunk bank contains degenerate or back-facing triangle at %s triangle=%d area2=%.8f normal_y=%.8f" % [chunk_key, triangle_offset / 3, triangle_normal.length_squared(), triangle_normal.y])
				return
		var water_edge_clearance_samples := 0
		for vertex_index in range(bank_vertices.size()):
			var bank_vertex: Vector3 = bank_vertices[vertex_index]
			# The inland edge must meet the terrain collision height and may sit
			# slightly above the water plane. Only the water-facing contour is
			# required to remain below the water surface to prevent z-fighting.
			if bank_vertex.y <= 2.97:
				water_edge_clearance_samples += 1
			if bank_vertex.y > 3.06:
				var connected_terrain_height := float(game.call("_terrain_collision_height_at", bank_vertex.x, bank_vertex.z))
				if bank_vertex.y > connected_terrain_height + 0.02:
					_fail("chunk bank floats above its connected terrain collision surface at %s vertex=%d bank_y=%.4f terrain_y=%.4f" % [chunk_key, vertex_index, bank_vertex.y, connected_terrain_height])
					return
			var luminance := bank_colors[vertex_index].get_luminance()
			bank_min_luminance = minf(bank_min_luminance, luminance)
			bank_max_luminance = maxf(bank_max_luminance, luminance)
		# Independently reconstruct collider triangles from the public surface
		# payload and compare every ordered triangle vertex, not just triangle counts.
		var collision_triangles := PackedVector3Array()
		var emitted_collision_count := int(game.call("_append_chunk_bank_collision", collision_triangles, bank_mesh))
		if emitted_collision_count != bank_indices.size() / 3 or collision_triangles.size() != bank_indices.size():
			_fail("bank render/collision triangle counts differ at %s: render=%d collision=%d vertices=%d" % [chunk_key, bank_indices.size() / 3, emitted_collision_count, collision_triangles.size()])
			return
		for collision_vertex_index in range(collision_triangles.size()):
			var render_index := int(bank_indices[collision_vertex_index])
			if collision_triangles[collision_vertex_index].distance_to(bank_vertices[render_index]) > 0.000001:
				_fail("bank render/collision vertex mismatch at %s flat_vertex=%d" % [chunk_key, collision_vertex_index])
				return
		if water_edge_clearance_samples < 8:
			_fail("chunk bank has too few vertices below the water plane at %s: %d" % [chunk_key, water_edge_clearance_samples])
			return
		stitched_chunks += 1
		stitched_vertices += bank_vertices.size()
		stitched_triangles += bank_indices.size() / 3
	var verified_boundary_pairs := 0
	var shared_boundary_edges := 0
	for chunk_key_variant in bank_chunk_keys:
		var chunk_key: Vector2i = chunk_key_variant
		for neighbour_offset in [Vector2i(1, 0), Vector2i(0, 1)]:
			var neighbour_key: Vector2i = chunk_key + (neighbour_offset as Vector2i)
			if not bank_chunk_keys.has(neighbour_key):
				continue
			var first_mesh: Dictionary = game.call("_build_chunk_integrated_bank_surface", chunk_key)
			var second_mesh: Dictionary = game.call("_build_chunk_integrated_bank_surface", neighbour_key)
			var boundary_coordinate := float((chunk_key.x + 1) * 16) if neighbour_offset.x != 0 else float((chunk_key.y + 1) * 16)
			var first_vertices: PackedVector3Array = first_mesh["vertices"]
			var first_indices: PackedInt32Array = first_mesh["indices"]
			var second_vertices: PackedVector3Array = second_mesh["vertices"]
			var second_indices: PackedInt32Array = second_mesh["indices"]
			var first_edges: Dictionary = {}
			var second_edges: Dictionary = {}
			for triangle_offset in range(0, first_indices.size(), 3):
				for edge_offset in range(3):
					var first_a: Vector3 = first_vertices[first_indices[triangle_offset + edge_offset]]
					var first_b: Vector3 = first_vertices[first_indices[triangle_offset + ((edge_offset + 1) % 3)]]
					var first_a_on_boundary := is_equal_approx(first_a.x, boundary_coordinate) if neighbour_offset.x != 0 else is_equal_approx(first_a.z, boundary_coordinate)
					var first_b_on_boundary := is_equal_approx(first_b.x, boundary_coordinate) if neighbour_offset.x != 0 else is_equal_approx(first_b.z, boundary_coordinate)
					if not first_a_on_boundary or not first_b_on_boundary:
						continue
					var first_key_a := Vector3i(roundi(first_a.x * 10000.0), roundi(first_a.y * 10000.0), roundi(first_a.z * 10000.0))
					var first_key_b := Vector3i(roundi(first_b.x * 10000.0), roundi(first_b.y * 10000.0), roundi(first_b.z * 10000.0))
					var first_edge_key := str(first_key_a) + "|" + str(first_key_b) if str(first_key_a) < str(first_key_b) else str(first_key_b) + "|" + str(first_key_a)
					first_edges[first_edge_key] = PackedVector3Array([first_a, first_b])
			for triangle_offset in range(0, second_indices.size(), 3):
				for edge_offset in range(3):
					var second_a: Vector3 = second_vertices[second_indices[triangle_offset + edge_offset]]
					var second_b: Vector3 = second_vertices[second_indices[triangle_offset + ((edge_offset + 1) % 3)]]
					var second_a_on_boundary := is_equal_approx(second_a.x, boundary_coordinate) if neighbour_offset.x != 0 else is_equal_approx(second_a.z, boundary_coordinate)
					var second_b_on_boundary := is_equal_approx(second_b.x, boundary_coordinate) if neighbour_offset.x != 0 else is_equal_approx(second_b.z, boundary_coordinate)
					if not second_a_on_boundary or not second_b_on_boundary:
						continue
					var second_key_a := Vector3i(roundi(second_a.x * 10000.0), roundi(second_a.y * 10000.0), roundi(second_a.z * 10000.0))
					var second_key_b := Vector3i(roundi(second_b.x * 10000.0), roundi(second_b.y * 10000.0), roundi(second_b.z * 10000.0))
					var second_edge_key := str(second_key_a) + "|" + str(second_key_b) if str(second_key_a) < str(second_key_b) else str(second_key_b) + "|" + str(second_key_a)
					second_edges[second_edge_key] = PackedVector3Array([second_a, second_b])
			if first_edges.is_empty() and second_edges.is_empty():
				continue
			# Compare the actual triangle/plane intersection segments from both
			# chunks. Probe points can be covered by an unrelated nearby triangle
			# and incorrectly associate it with a different seam edge.
			var use_x_axis: bool = neighbour_offset.y != 0
			var first_intervals := _coalesce_collinear_boundary_intervals(_bank_mesh_boundary_intervals(first_vertices, first_indices, boundary_coordinate, use_x_axis))
			var second_intervals := _coalesce_collinear_boundary_intervals(_bank_mesh_boundary_intervals(second_vertices, second_indices, boundary_coordinate, use_x_axis))
			if first_intervals.size() != second_intervals.size():
				var diagnostic_sample := -18.221925
				if not first_intervals.is_empty() and not second_intervals.is_empty():
					var first_tail: Vector4 = first_intervals[mini(first_intervals.size() - 1, 10)]
					var second_tail: Vector4 = second_intervals[mini(second_intervals.size() - 1, 10)]
					diagnostic_sample = (first_tail.x + second_tail.x + first_tail.y + second_tail.y) * 0.25
				var first_probe := Vector2(boundary_coordinate - 0.001 if not use_x_axis else diagnostic_sample, diagnostic_sample if not use_x_axis else boundary_coordinate - 0.001)
				var second_probe := Vector2(boundary_coordinate + 0.001 if not use_x_axis else diagnostic_sample, diagnostic_sample if not use_x_axis else boundary_coordinate + 0.001)
				var first_diagnostic := _bank_mesh_boundary_intersection_diagnostic(first_vertices, first_indices, boundary_coordinate, diagnostic_sample, use_x_axis, first_probe)
				var second_diagnostic := _bank_mesh_boundary_intersection_diagnostic(second_vertices, second_indices, boundary_coordinate, diagnostic_sample, use_x_axis, second_probe)
				_fail("chunk seam interval count mismatch at %s -> %s first=%s second=%s first_triangle=%s second_triangle=%s" % [chunk_key, neighbour_key, str(first_intervals), str(second_intervals), first_diagnostic, second_diagnostic])
				return
			for interval_index in range(first_intervals.size()):
				var first_interval: Vector4 = first_intervals[interval_index]
				var second_interval: Vector4 = second_intervals[interval_index]
				if absf(first_interval.x - second_interval.x) > 0.00001 or absf(first_interval.y - second_interval.y) > 0.00001:
					var diagnostic_sample := minf(first_interval.x, second_interval.x)
					var first_probe := Vector2(boundary_coordinate - 0.001 if not use_x_axis else diagnostic_sample, diagnostic_sample if not use_x_axis else boundary_coordinate - 0.001)
					var second_probe := Vector2(boundary_coordinate + 0.001 if not use_x_axis else diagnostic_sample, diagnostic_sample if not use_x_axis else boundary_coordinate + 0.001)
					var first_diagnostic := _bank_mesh_boundary_intersection_diagnostic(first_vertices, first_indices, boundary_coordinate, diagnostic_sample, use_x_axis, first_probe)
					var second_diagnostic := _bank_mesh_boundary_intersection_diagnostic(second_vertices, second_indices, boundary_coordinate, diagnostic_sample, use_x_axis, second_probe)
					_fail("chunk seam segment mismatch at %s -> %s segment=%d first=%s second=%s first_triangle=%s second_triangle=%s" % [chunk_key, neighbour_key, interval_index, str(first_interval), str(second_interval), first_diagnostic, second_diagnostic])
					return
				if absf(first_interval.z - second_interval.z) > 0.0001 or absf(first_interval.w - second_interval.w) > 0.0001:
					_fail("chunk seam height mismatch at %s -> %s segment=%d first=%s second=%s" % [chunk_key, neighbour_key, interval_index, str(first_interval), str(second_interval)])
					return
			shared_boundary_edges += first_intervals.size()
			verified_boundary_pairs += 1
	if stitched_chunks < 2 or verified_boundary_pairs < 1 or shared_boundary_edges < 2:
		_fail("chunk-boundary coverage test needs a shared rendered boundary: chunks=%d pairs=%d edges=%d" % [stitched_chunks, verified_boundary_pairs, shared_boundary_edges])
		return
	if bank_max_luminance - bank_min_luminance < 0.12:
		_fail("chunk bank has no distinct wet-to-land colour transition: min=%.3f max=%.3f" % [bank_min_luminance, bank_max_luminance])
		return
	var sand_width := float(game.call("_shoreline_bank_sand_width"))
	if sand_width < 0.25 or sand_width > 0.40:
		_fail("chunk bank sand band width is outside 0.25..0.40: %.3f" % sand_width)
		return
	print("RIVER_CHUNK_STITCH_ACCEPTANCE_PASS cells=", bank_cell_count, " chunks=", stitched_chunks, " shared_vertices=", stitched_vertices, " triangles=", stitched_triangles, " luminance_range=", bank_min_luminance, "..", bank_max_luminance, " sand_width=", sand_width)
	print("TERRAIN_WALKABILITY_PASS columns=", surface_heights.size(), " max_adjacent_height_step=", worst_step, " two_block_edges=", steep_edges, " hill_relief=", annulus_max - annulus_min, " distinct_hill_heights=", annulus_heights.size(), " river_wet_rows=", river_rows, " river_widest_run=", widest_river_run, " shallow_river_columns=", shallow_river_columns, " deep_river_columns=", deep_river_columns)
	quit(0)

func _bank_boundary_height_at(edges: Dictionary, coordinate: float, use_x_axis: bool) -> Vector2:
	for edge_points_variant in edges.values():
		var edge_points: PackedVector3Array = edge_points_variant
		var a: Vector3 = edge_points[0]
		var b: Vector3 = edge_points[1]
		var a_value := a.x if use_x_axis else a.z
		var b_value := b.x if use_x_axis else b.z
		if coordinate < minf(a_value, b_value) - 0.00001 or coordinate > maxf(a_value, b_value) + 0.00001:
			continue
		var span := b_value - a_value
		if absf(span) <= 0.0000001:
			return Vector2(1.0, (a.y + b.y) * 0.5)
		var amount := clampf((coordinate - a_value) / span, 0.0, 1.0)
		return Vector2(1.0, lerpf(a.y, b.y, amount))
	return Vector2.ZERO



func _coalesce_collinear_boundary_intervals(source: Array[Vector4]) -> Array[Vector4]:
	# Adjacent triangles can split the same straight seam at different internal
	# vertices on either side of a chunk boundary. Compare the geometric
	# piecewise-linear surface, not incidental triangulation subdivisions.
	var merged: Array[Vector4] = []
	const POSITION_EPSILON := 0.00001
	const HEIGHT_EPSILON := 0.0001
	for interval in source:
		if merged.is_empty():
			merged.append(interval)
			continue
		var previous: Vector4 = merged[merged.size() - 1]
		var gap := interval.x - previous.y
		if absf(gap) > POSITION_EPSILON:
			merged.append(interval)
			continue
		var combined_span := interval.y - previous.x
		if combined_span <= POSITION_EPSILON:
			merged.append(interval)
			continue
		var join_amount := clampf((previous.y - previous.x) / combined_span, 0.0, 1.0)
		var expected_join_height := lerpf(previous.z, interval.w, join_amount)
		if absf(previous.w - interval.z) <= HEIGHT_EPSILON and absf(previous.w - expected_join_height) <= HEIGHT_EPSILON:
			merged[merged.size() - 1] = Vector4(previous.x, interval.y, previous.z, interval.w)
		else:
			merged.append(interval)
	return merged


func _bank_mesh_boundary_intervals(vertices: PackedVector3Array, indices: PackedInt32Array, boundary_coordinate: float, use_x_axis: bool) -> Array[Vector4]:
	# Each result is (low coordinate, high coordinate, height at low, height at high).
	# These are the real intersections of rendered triangles with the chunk plane.
	var segments: Array[Vector4] = []
	const PLANE_EPSILON := 0.00001
	for triangle_offset in range(0, indices.size(), 3):
		var points: Array[Vector3] = [vertices[indices[triangle_offset]], vertices[indices[triangle_offset + 1]], vertices[indices[triangle_offset + 2]]]
		var intersections: Array[Vector3] = []
		for edge_index in range(3):
			var a: Vector3 = points[edge_index]
			var b: Vector3 = points[(edge_index + 1) % 3]
			var av := a.z if use_x_axis else a.x
			var bv := b.z if use_x_axis else b.x
			if absf(av - boundary_coordinate) <= PLANE_EPSILON:
				intersections.append(a)
			if absf(bv - boundary_coordinate) <= PLANE_EPSILON:
				intersections.append(b)
			if (av < boundary_coordinate and bv > boundary_coordinate) or (av > boundary_coordinate and bv < boundary_coordinate):
				intersections.append(a.lerp(b, (boundary_coordinate - av) / (bv - av)))
		if intersections.size() < 2:
			continue
		var low_point: Vector3 = intersections[0]
		var high_point: Vector3 = intersections[0]
		for point in intersections:
			var value := point.x if use_x_axis else point.z
			var low_value := low_point.x if use_x_axis else low_point.z
			var high_value := high_point.x if use_x_axis else high_point.z
			if value < low_value:
				low_point = point
			if value > high_value:
				high_point = point
		if absf((high_point.x if use_x_axis else high_point.z) - (low_point.x if use_x_axis else low_point.z)) > PLANE_EPSILON:
			segments.append(Vector4(low_point.x if use_x_axis else low_point.z, high_point.x if use_x_axis else high_point.z, low_point.y, high_point.y))
	segments.sort_custom(func(a: Vector4, b: Vector4) -> bool:
		if not is_equal_approx(a.x, b.x):
			return a.x < b.x
		return a.y < b.y
	)
	return segments

func _bank_mesh_boundary_height_at(vertices: PackedVector3Array, indices: PackedInt32Array, boundary_coordinate: float, sample_coordinate: float, use_x_axis: bool) -> Vector2:
	# Intersect the actual triangulated surface with the shared chunk plane.
	# This checks geometric coverage rather than relying on a particular
	# triangulation edge being present in an edge lookup dictionary.
	const PLANE_EPSILON := 0.00001
	const SAMPLE_EPSILON := 0.00001
	for triangle_offset in range(0, indices.size(), 3):
		var triangle_points: Array[Vector3] = [
			vertices[indices[triangle_offset]],
			vertices[indices[triangle_offset + 1]],
			vertices[indices[triangle_offset + 2]]
		]
		var intersections: Array[Vector3] = []
		for edge_index in range(3):
			var a: Vector3 = triangle_points[edge_index]
			var b: Vector3 = triangle_points[(edge_index + 1) % 3]
			var a_plane := a.z if use_x_axis else a.x
			var b_plane := b.z if use_x_axis else b.x
			var a_on_plane := absf(a_plane - boundary_coordinate) <= PLANE_EPSILON
			var b_on_plane := absf(b_plane - boundary_coordinate) <= PLANE_EPSILON
			if a_on_plane:
				var duplicate_a := false
				for existing_a in intersections:
					if existing_a.distance_to(a) <= PLANE_EPSILON:
						duplicate_a = true
						break
				if not duplicate_a:
					intersections.append(a)
			if (a_plane < boundary_coordinate and b_plane > boundary_coordinate) or (a_plane > boundary_coordinate and b_plane < boundary_coordinate):
				var amount := (boundary_coordinate - a_plane) / (b_plane - a_plane)
				var crossing := a.lerp(b, amount)
				var duplicate_crossing := false
				for existing_crossing in intersections:
					if existing_crossing.distance_to(crossing) <= PLANE_EPSILON:
						duplicate_crossing = true
						break
				if not duplicate_crossing:
					intersections.append(crossing)
			if b_on_plane:
				var duplicate_b := false
				for existing_b in intersections:
					if existing_b.distance_to(b) <= PLANE_EPSILON:
						duplicate_b = true
						break
				if not duplicate_b:
					intersections.append(b)
		if intersections.size() < 2:
			continue
		for pair_a_index in range(intersections.size()):
			for pair_b_index in range(pair_a_index + 1, intersections.size()):
				var point_a: Vector3 = intersections[pair_a_index]
				var point_b: Vector3 = intersections[pair_b_index]
				var value_a := point_a.x if use_x_axis else point_a.z
				var value_b := point_b.x if use_x_axis else point_b.z
				if sample_coordinate < minf(value_a, value_b) - SAMPLE_EPSILON or sample_coordinate > maxf(value_a, value_b) + SAMPLE_EPSILON:
					continue
				var span := value_b - value_a
				var amount := 0.0 if absf(span) <= PLANE_EPSILON else clampf((sample_coordinate - value_a) / span, 0.0, 1.0)
				return Vector2(1.0, lerpf(point_a.y, point_b.y, amount))
	return Vector2.ZERO


func _bank_mesh_boundary_intersection_diagnostic(vertices: PackedVector3Array, indices: PackedInt32Array, boundary_coordinate: float, sample_coordinate: float, use_x_axis: bool, interior_probe: Vector2) -> String:
	# Diagnostic only: report the closest actual triangle/plane intersection
	# interval without changing the acceptance tolerances or pass criteria.
	const PLANE_EPSILON := 0.00001
	var best_distance := INF
	var best_description := "no triangle intersects the shared plane"
	var containing_probe_description := "no triangle contains the interior probe"
	var probe := interior_probe
	for triangle_offset in range(0, indices.size(), 3):
		var points: Array[Vector3] = [vertices[indices[triangle_offset]], vertices[indices[triangle_offset + 1]], vertices[indices[triangle_offset + 2]]]
		var projected_a := Vector2(points[0].x, points[0].z)
		var projected_b := Vector2(points[1].x, points[1].z)
		var projected_c := Vector2(points[2].x, points[2].z)
		var edge_a := projected_b - projected_a
		var edge_b := projected_c - projected_a
		var relative := probe - projected_a
		var denominator := edge_a.cross(edge_b)
		if absf(denominator) > 0.0000001:
			var u := relative.cross(edge_b) / denominator
			var v := edge_a.cross(relative) / denominator
			if u >= -0.0001 and v >= -0.0001 and u + v <= 1.0001 and containing_probe_description == "no triangle contains the interior probe":
				containing_probe_description = "triangle=%d vertices=%s barycentric=(%.7f,%.7f)" % [triangle_offset / 3, str(points), u, v]
		var crossings: Array[Vector3] = []
		for edge_index in range(3):
			var a: Vector3 = points[edge_index]
			var b: Vector3 = points[(edge_index + 1) % 3]
			var av := a.z if use_x_axis else a.x
			var bv := b.z if use_x_axis else b.x
			if absf(av - boundary_coordinate) <= PLANE_EPSILON:
				crossings.append(a)
			if (av < boundary_coordinate and bv > boundary_coordinate) or (av > boundary_coordinate and bv < boundary_coordinate):
				crossings.append(a.lerp(b, (boundary_coordinate - av) / (bv - av)))
		if crossings.size() < 2:
			continue
		var low := INF
		var high := -INF
		for crossing in crossings:
			var value := crossing.x if use_x_axis else crossing.z
			low = minf(low, value)
			high = maxf(high, value)
		var distance := maxf(maxf(low - sample_coordinate, sample_coordinate - high), 0.0)
		if distance < best_distance:
			best_distance = distance
			best_description = "triangle=%d interval=[%.6f,%.6f] sample_delta=%.6f crossings=%s" % [triangle_offset / 3, low, high, distance, str(crossings)]
	return best_description + " probe_triangle={" + containing_probe_description + "}"


func _bank_mesh_covers_xz(vertices: PackedVector3Array, indices: PackedInt32Array, point: Vector2) -> bool:
	for triangle_offset in range(0, indices.size(), 3):
		var a: Vector3 = vertices[indices[triangle_offset]]
		var b: Vector3 = vertices[indices[triangle_offset + 1]]
		var c: Vector3 = vertices[indices[triangle_offset + 2]]
		var origin := Vector2(a.x, a.z)
		var edge_a := Vector2(b.x - a.x, b.z - a.z)
		var edge_b := Vector2(c.x - a.x, c.z - a.z)
		var relative := point - origin
		var denominator := edge_a.cross(edge_b)
		if absf(denominator) < 0.0000001:
			continue
		var u := relative.cross(edge_b) / denominator
		var v := edge_a.cross(relative) / denominator
		if u >= -0.0001 and v >= -0.0001 and u + v <= 1.0001:
			return true
	return false


func _fail(message: String) -> void:
	push_error("TERRAIN_WALKABILITY_FAIL: " + message)
	quit(1)
