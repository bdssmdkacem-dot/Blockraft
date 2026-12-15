func use_depot() -> void:
	if inventory == null:
		return
	var moved: int = int(inventory.deposit_all())
	if moved > 0:
		_show_toast("Deposited %d items to warehouse" % moved, 2.0)
	else:
		_show_toast(inventory.storage_summary(), 2.5)
	if inventory.try_upgrade():
		_show_toast("Backpack upgraded: %s" % inventory.get_backpack_label(), 2.5)
	else:
		_show_toast(inventory.upgrade_cost_text(), 3.0)
	_refresh_backpack_ui()

func _primary_river_centerline(x: float) -> float:
	# Shared by world generation and acceptance tests so the continuity check
	# cannot silently drift from the procedural channel's actual path.
	return sin(x * 0.052) * 10.2 + cos(x * 0.026) * 4.4 + sin(x * 0.105 + 0.8) * 1.1

func _scenic_river_centerline(x: float) -> float:
	# Preserve the validated bridge-corridor channel centreline. The contour
	# refinement is performed by shared sub-cell water edges, not by shifting
	# the underlying channel away from the accepted approach geometry.
	return -15.0 - sin(x * 0.084) * 5.4 - cos(x * 0.036) * 1.5 + sin(x * 0.024 + 0.2) * 0.55

func _generate_world() -> void:
	var generation_started_usec := Time.get_ticks_usec()
	blocks.clear()
	starter_forest_tree_bases.clear()
	var rng := RandomNumberGenerator.new()
	rng.seed = 82417
	var heights: Dictionary = {}
	# Fractal simplex noise breaks up the long, straight sinusoidal ridges that
	# previously read as a continuous cliff wall in the third-person view.
	var terrain_noise := FastNoiseLite.new()
	terrain_noise.seed = 82417
	terrain_noise.noise_type = FastNoiseLite.TYPE_SIMPLEX
	terrain_noise.frequency = 0.040
	terrain_noise.fractal_type = FastNoiseLite.FRACTAL_FBM
	terrain_noise.fractal_octaves = 4
	terrain_noise.fractal_gain = 0.48
	for x in range(-WORLD_RADIUS, WORLD_RADIUS + 1):
		for z in range(-WORLD_RADIUS, WORLD_RADIUS + 1):
			var fx := float(x)
			var fz := float(z)
			var dist := sqrt(fx * fx + fz * fz)
			var h := 4.6
			h += sin(fx * 0.032) * cos(fz * 0.032) * 1.35
			h += sin(fx * 0.060 + 1.7) * 0.52 + cos(fz * 0.058 + 0.6) * 0.48
			h += sin(fx * 0.12 + fz * 0.06) * 0.20
			var local_relief := terrain_noise.get_noise_2d(fx, fz)
			h += local_relief * 3.0
			# Two broad Gaussian ridges frame the forward river valley. Their
			# gentle profiles restore visible mountain relief without creating
			# isolated spikes or abrupt voxel walls.
			var west_ridge := exp(-pow((fx + 19.0) / 10.0, 2.0) - pow((fz + 34.0) / 11.0, 2.0)) * 6.0
			var east_ridge := exp(-pow((fx - 20.0) / 12.0, 2.0) - pow((fz + 32.0) / 10.0, 2.0)) * 5.8
			h += west_ridge + east_ridge
			# Higher outer ridges are made from local noise peaks rather than one
			# broad cosine band, giving the skyline varied saddles and rounded hills.
			if dist > 22.0:
				var ridge_peak := maxf(0.0, terrain_noise.get_noise_2d(fx * 0.72 + 91.0, fz * 0.72 - 47.0))
				h += pow(ridge_peak, 1.65) * 3.0
			# Carve a broad, low-gradient basin around the forward scenic river.
			# This is part of the heightfield itself (before slope relaxation and
			# voxelization), so the valley floor, banks and collision all inherit
			# one coherent profile instead of hiding the bridge with a foreground
			# terrace. The tapered envelope preserves the outer mountain shoulders.
			var scenic_valley_center := _scenic_river_centerline(fx)
			var scenic_valley_extent := smoothstep(10.0, 18.0, dist) * (1.0 - smoothstep(40.0, 52.0, dist))
			var scenic_valley_profile := exp(-pow((fz - scenic_valley_center) / 15.0, 2.0))
			# Keep the two natural landing shelves at the replacement bridge ends
			# at their validated height. The valley basin must not lower these
			# narrow approach zones and create a step the CharacterBody cannot climb.
			var near_bridge_axis := 1.0 - smoothstep(2.0, 4.5, absf(fx))
			var near_near_bank := 1.0 - smoothstep(1.5, 4.0, absf(fz + 23.5))
			var near_far_bank := 1.0 - smoothstep(1.5, 4.0, absf(fz + 10.5))
			var bridge_landing_protection := near_bridge_axis * maxf(near_near_bank, near_far_bank)
			var valley_carve_strength := 1.0 - bridge_landing_protection
			h -= scenic_valley_profile * scenic_valley_extent * 1.8 * valley_carve_strength
			# Keep the spawn valley open, then blend into rolling hills instead
			# of creating a sudden high wall at the edge of the starter plateau.
			# Keep only the protected spawn pad level. Blend into the nearby
			# rolling terrain sooner so the starting area does not read as a
			# broad artificial tabletop.
			if dist < 3.5:
				h = 4.0
			elif dist < 7.5:
				h = lerpf(4.0, h, smoothstep(3.5, 7.5, dist))
			# Keep the channel centreline's lateral drift below half a voxel per step.
			# The previous steep sine could move the river diagonally by a full cell
			# between adjacent columns, leaving only corner-touching water tiles.
			var river_centerline := _primary_river_centerline(fx)
			var river_d := absf(fz - river_centerline)
			# The forward scenic tributary gives the spawn view a visible crossing.
			var scenic_river_centerline := _scenic_river_centerline(fx)
			var scenic_river_d := absf(fz - scenic_river_centerline)
			if dist > 12.0 and dist < 48.0:
				river_d = minf(river_d, scenic_river_d)
			var trib_d := absf(fx - cos(fz * 0.13) * 5.0 + 10.0)
			# A gently varying channel width avoids the ruler-straight, uniformly
			# narrow trench. Width modulation is low-frequency and deterministic.
			var main_river_width := RiverGeometrySource.channel_half_width(fx, fz)
			var in_main := river_d < main_river_width and dist > 7.0
			var in_trib := trib_d < 1.25 and dist > 11.0 and fz > 0.0
			var in_river := in_main or in_trib
			if in_river:
				# Deepen the channel centre and leave a shallow shelf near the bank.
				# The water surface stays level while its voxel depth changes gradually.
				var channel_distance := river_d
				var channel_width := main_river_width
				if in_trib and (not in_main or trib_d < river_d):
					channel_distance = trib_d
					channel_width = 1.25
				var edge_t := clampf(channel_distance / maxf(channel_width, 0.1), 0.0, 1.0)
				var channel_floor_height := lerpf(0.35, 1.2, edge_t)
				h = mini(h, channel_floor_height)
			else:
				# Shape every shoreline from the same signed-distance union used by
				# the rendered water and wet-silt ribbon. This includes the main
				# channel, scenic branch, tributary and lake; independent centreline
				# approximations previously left the lake and branch junctions with
				# mismatched voxel shelves.
				var shoreline_distance := RiverGeometrySource.signed_distance_to_water_union(fx, fz, float(WORLD_RADIUS))
				if shoreline_distance < RiverGeometrySource.BANK_WIDTH:
					var shoreline_t := smoothstep(0.0, RiverGeometrySource.BANK_WIDTH, shoreline_distance)
					var bank_height := lerpf(1.15, h, shoreline_t)
					h = minf(h, bank_height)
			var in_lake := (fx + 22.0) * (fx + 22.0) + (fz - 18.0) * (fz - 18.0) < 55.0