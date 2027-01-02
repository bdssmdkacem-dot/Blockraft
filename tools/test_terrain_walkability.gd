extends SceneTree
## Ensures the generated terrain is traversable rather than ending in abrupt voxel cliffs.

const GAME_SCENE := "res://scenes/main.tscn"
const GROUND_KINDS := ["grass", "dirt", "stone", "rock", "sand", "gravel"]
const RiverGeometrySource = preload("res://scripts/river_geometry_source.gd")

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

	# Inspect the actual ConcavePolygonShape3D resources installed under loaded
	# chunks. The expected stream was captured at set_faces(), so this is not
	# a helper-vs-itself comparison and catches installation/serialization drift.
	var installed_collision_shapes := 0
	var installed_river_bank_faces := 0
	var loaded_chunks: Dictionary = game.get("loaded_chunks")
	for chunk_key in loaded_chunks:
		var chunk_root := loaded_chunks[chunk_key] as Node3D
		var collision_node := chunk_root.find_child("ChunkCollisionShape", true, false) as CollisionShape3D
		if collision_node == null:
			continue
		var installed_shape := collision_node.shape as ConcavePolygonShape3D
		if installed_shape == null:
			_fail("Chunk %s does not contain an installed ConcavePolygonShape3D" % str(chunk_key))
			return
		if not collision_node.has_meta("expected_installed_faces"):
			_fail("Chunk %s has no captured set_faces input stream" % str(chunk_key))
			return
		var expected_faces: PackedVector3Array = collision_node.get_meta("expected_installed_faces")
		var actual_faces := installed_shape.get_faces()
		if actual_faces != expected_faces:
			_fail("Installed ConcavePolygonShape3D faces differ from set_faces input in chunk %s: expected=%d actual=%d" % [str(chunk_key), expected_faces.size(), actual_faces.size()])
			return
		installed_collision_shapes += 1
		installed_river_bank_faces += int(collision_node.get_meta("river_bank_face_count", 0))
	if installed_collision_shapes == 0 or installed_river_bank_faces == 0:
		_fail("No installed chunk collision shape containing river-bank faces was inspected")
		return
	print("INSTALLED_CONCAVE_COLLISION_PASS shapes=", installed_collision_shapes, " river_bank_faces=", installed_river_bank_faces)

	# Wet-silt vertex colours define the shoreline palette. A tinted base
	# material multiplies those colours and washes the bank into pale beige.
	var material_table: Dictionary = game.get("block_materials")
	var wet_silt_base_material := material_table.get("wet_silt") as StandardMaterial3D
	if wet_silt_base_material == null or not wet_silt_base_material.albedo_color.is_equal_approx(Color.WHITE) or wet_silt_base_material.shading_mode != BaseMaterial3D.SHADING_MODE_UNSHADED or wet_silt_base_material.cull_mode != BaseMaterial3D.CULL_DISABLED:
		_fail("Wet-silt material must preserve its authored vertex colours without a pale base tint")
		return
	print("RIVER_SHORELINE_VERTEX_COLOR_PASS: neutral unshaded wet-silt material preserves the bank transition palette")

	var blocks: Dictionary = game.get("blocks")
	var water_columns: Dictionary = {}
	for water_position_variant in blocks:
		var water_position: Vector3i = water_position_variant
		if str(blocks[water_position]) == "water":
			var water_key := Vector2i(water_position.x, water_position.z)
			water_columns[water_key] = int(water_columns.get(water_key, 0)) + 1
	var generator_source := FileAccess.get_file_as_string("res://scripts/main.gd")
	if not generator_source.contains("RiverGeometrySource.signed_distance_to_water_union(fx, fz") or not generator_source.contains("smoothstep(0.0, RiverGeometrySource.BANK_SLOPE_WIDTH, shoreline_distance)"):
		_fail("voxel shoreline is not shaped from the same global signed-distance union as rendered river banks")
		return
	print("RIVER_TERRAIN_FIELD_PARITY_PASS: voxel channel, tributary and lake banks use the global shoreline distance field")
	# Dry sand must be owned by a narrow shoreline band measured from the
	# actual water union, never from distance to a centreline. This prevents
	# wide stepped tan terraces when the river bends or joins the lake.
	var generated_heights: Dictionary = game.get("generated_terrain_heights")
	var generated_river_columns: Dictionary = game.get("generated_terrain_river_columns")
	var dry_sand_outside_band: Array[Vector2i] = []
	var dry_sand_cells := 0
	for position_variant in blocks:
		var position: Vector3i = position_variant
		if str(blocks[position]) != "sand":
			continue
		var terrain_key := Vector2i(position.x, position.z)
		if bool(generated_river_columns.get(terrain_key, false)):
			continue
		if position.y != int(generated_heights.get(terrain_key, -999)):
			continue
		dry_sand_cells += 1
		var shoreline_distance := RiverGeometrySource.signed_distance_to_water_union(float(position.x) + 0.5, float(position.z) + 0.5, 56.0)
		if shoreline_distance > 0.65:
			dry_sand_outside_band.append(terrain_key)
	if not dry_sand_outside_band.is_empty():
		_fail("dry sand exceeds the narrow shoreline material band: cells=%d examples=%s" % [dry_sand_outside_band.size(), str(dry_sand_outside_band.slice(0, 12))], 91)
		return
	print("DRY_SHORELINE_SAND_BAND_PASS cells=", dry_sand_cells, " maximum_distance=0.65")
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

	# Audit the smoothed terrain surface against the solid support column.
	# A Catmull-Rom sample below the base of its highest voxel creates an
	# inverted retaining wall: the rendered top crosses the wall's lower edge.
	var terrain_surface_heights: Dictionary = game.get("terrain_surface_heights")
	var invalid_below_support := 0
	var invalid_above_support := 0
	var maximum_support_penetration := 0.0
	var maximum_support_overhang := 0.0
	var maximum_support_overhang_column := Vector2i.ZERO
	var maximum_overhang_sample := Vector2.ZERO
	var maximum_overhang_surface := 0.0
	var maximum_overhang_top := 0.0
	var first_invalid_column := Vector2i.ZERO
	var audited_support_columns := 0
	var skipped_submerged_columns := 0
	for column_variant in terrain_surface_heights:
		var column: Vector2i = column_variant
		# Riverbed terrain below a water block is intentionally not a walkable
		# support surface. Shoreline bank geometry is validated independently
		# by the global river render/collision parity and seam checks below.
		if water_columns.has(column):
			skipped_submerged_columns += 1
			continue
		audited_support_columns += 1
		var top_height := float(terrain_surface_heights[column])
		var support_base_y := top_height - 1.0
		# Sample strictly inside this column. Integer boundaries belong to the
		# neighbouring voxel column and are validated by shared-edge tests.
		for sample_x in range(3):
			for sample_z in range(3):
				var sample_world_x := float(column.x) + 0.25 + float(sample_x) * 0.25
				var sample_world_z := float(column.y) + 0.25 + float(sample_z) * 0.25
				var sampled_height := float(game.call("_sample_terrain_surface_height", sample_world_x, sample_world_z))
				var penetration := support_base_y - sampled_height
				var overhang := sampled_height - top_height
				if penetration > 0.02:
					invalid_below_support += 1
					if penetration > maximum_support_penetration:
						maximum_support_penetration = penetration
						first_invalid_column = column
				if overhang > 0.02:
					invalid_above_support += 1
					if overhang > maximum_support_overhang:
						maximum_support_overhang = overhang
						maximum_support_overhang_column = column
						maximum_overhang_sample = Vector2(sample_world_x, sample_world_z)
						maximum_overhang_surface = sampled_height
						maximum_overhang_top = top_height
	print("TERRAIN_SUPPORT_SURFACE_AUDIT dry_columns=", audited_support_columns,
		" skipped_submerged_columns=", skipped_submerged_columns,
		" below_support=", invalid_below_support,
		" above_support=", invalid_above_support,
		" max_penetration=", snappedf(maximum_support_penetration, 0.001),
		" max_overhang=", snappedf(maximum_support_overhang, 0.001),
		" overhang_column=", maximum_support_overhang_column,
		" overhang_sample=", maximum_overhang_sample,
		" overhang_surface=", snappedf(maximum_overhang_surface, 0.001),
		" column_top=", snappedf(maximum_overhang_top, 0.001),
		" support_corners=", [
			game.get("terrain_support_ceiling_heights").get(maximum_support_overhang_column, NAN),
			game.get("terrain_support_ceiling_heights").get(maximum_support_overhang_column + Vector2i.RIGHT, NAN),
			game.get("terrain_support_ceiling_heights").get(maximum_support_overhang_column + Vector2i.DOWN, NAN),
			game.get("terrain_support_ceiling_heights").get(maximum_support_overhang_column + Vector2i(1, 1), NAN)
		],
		" smoothed_corners=", [
			game.get("terrain_corner_heights").get(maximum_support_overhang_column, NAN),
			game.get("terrain_corner_heights").get(maximum_support_overhang_column + Vector2i.RIGHT, NAN),
			game.get("terrain_corner_heights").get(maximum_support_overhang_column + Vector2i.DOWN, NAN),
			game.get("terrain_corner_heights").get(maximum_support_overhang_column + Vector2i(1, 1), NAN)
		],
		" first_column=", first_invalid_column)
	# Inspect the actual indexed ArrayMesh payloads before failing the support
	# check. This catches reversed winding, mismatched normals and degenerate
	# triangles in the surface batches that produce the visible black wedges.
	var mesh_triangle_counts: Dictionary = {}
	var mesh_bad_winding: Dictionary = {}
	var mesh_bad_alignment: Dictionary = {}
	var mesh_degenerate: Dictionary = {}
	var mesh_loaded_chunks: Dictionary = game.get("loaded_chunks")
	for chunk_key in mesh_loaded_chunks:
		var chunk_root := mesh_loaded_chunks[chunk_key] as Node3D
		for mesh_node in chunk_root.find_children("*", "MeshInstance3D", true, false):
			var mesh_instance := mesh_node as MeshInstance3D
			var array_mesh := mesh_instance.mesh as ArrayMesh
			if array_mesh == null:
				continue
			var kind_name := mesh_instance.name.replace("Surface_", "")
			for surface_index in range(array_mesh.get_surface_count()):
				var mesh_arrays := array_mesh.surface_get_arrays(surface_index)
				var mesh_vertices: PackedVector3Array = mesh_arrays[Mesh.ARRAY_VERTEX]
				var mesh_normals: PackedVector3Array = mesh_arrays[Mesh.ARRAY_NORMAL]
				var mesh_indices: PackedInt32Array = mesh_arrays[Mesh.ARRAY_INDEX]
				for triangle_offset in range(0, mesh_indices.size(), 3):
					var ia := mesh_indices[triangle_offset]
					var ib := mesh_indices[triangle_offset + 1]
					var ic := mesh_indices[triangle_offset + 2]
					if ia >= mesh_vertices.size() or ib >= mesh_vertices.size() or ic >= mesh_vertices.size():
						mesh_bad_winding[kind_name] = int(mesh_bad_winding.get(kind_name, 0)) + 1
						continue
					var va: Vector3 = mesh_vertices[ia]
					var vb: Vector3 = mesh_vertices[ib]
					var vc: Vector3 = mesh_vertices[ic]
					var geometric_cross := (vb - va).cross(vc - va)
					if geometric_cross.length_squared() < 0.00000001:
						mesh_degenerate[kind_name] = int(mesh_degenerate.get(kind_name, 0)) + 1
						continue
					var expected_outward := -geometric_cross.normalized()
					var average_normal := (mesh_normals[ia] + mesh_normals[ib] + mesh_normals[ic]).normalized()
					var alignment := expected_outward.dot(average_normal)
					mesh_triangle_counts[kind_name] = int(mesh_triangle_counts.get(kind_name, 0)) + 1
					if alignment < -0.05:
						mesh_bad_winding[kind_name] = int(mesh_bad_winding.get(kind_name, 0)) + 1
					elif alignment < 0.15:
						mesh_bad_alignment[kind_name] = int(mesh_bad_alignment.get(kind_name, 0)) + 1
	print("TERRAIN_ARRAYMESH_ORIENTATION_AUDIT triangles_by_material=", mesh_triangle_counts,
		" reversed_winding=", mesh_bad_winding,
		" weak_normal_alignment=", mesh_bad_alignment,
		" degenerate=", mesh_degenerate)
	if invalid_below_support > 0 or invalid_above_support > 0:
		_fail("Smoothed terrain surface leaves its supporting voxel envelope: below=%d above=%d max_penetration=%.3f max_overhang=%.3f at %s" % [invalid_below_support, invalid_above_support, maximum_support_penetration, maximum_support_overhang, maximum_support_overhang_column])
		return

	# Use the generator's immutable natural heightfield, captured before
	# landmark architecture and market structures are added to the voxel map.
	# This keeps roof/platform blocks from being misclassified as terrain cliffs.
	var surface_heights: Dictionary = game.get("generated_terrain_heights")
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
		var generated_river_flags: Dictionary = game.get("generated_terrain_river_columns")
		for debug_key in [Vector2i(5, 6), Vector2i(5, 7)]:
			var block_column: Array[String] = []
			for debug_y in range(0, 4):
				block_column.append(str(blocks.get(Vector3i(debug_key.x, debug_y, debug_key.y), "empty")))
			push_error("TERRAIN_EDGE_DIAGNOSTIC column=%s height=%d generated_river=%s water_column=%s blocks_y0_y3=%s" % [debug_key, int(surface_heights.get(debug_key, -999)), str(generated_river_flags.get(debug_key, false)), str(water_columns.has(debug_key)), str(block_column)])
		_fail("Generated terrain still contains %d abrupt edges; worst adjacent height difference is %d blocks at %s" % [steep_edges, worst_step, worst_edge])
		return
	# The global field must replace every cell-derived water/shoreline source
	# in the live renderer. Semantic water blocks remain for gameplay/save logic.
	var main_source := FileAccess.get_file_as_string("res://scripts/main.gd")
	for retired_symbol in [
		"_water_surface_shoreline_edges",
		"_water_surface_polygon",
		"_build_global_shoreline_bank_paths",
		"_build_chunk_integrated_bank_surface",
		"_shoreline_bank_paths_cache",
		"_shoreline_cardinal_water_side"
	]:
		if main_source.contains(retired_symbol):
			_fail("retired cell-derived shoreline path remains in main.gd: " + retired_symbol)
			return
	if not main_source.contains("RiverGeometrySource.build_chunk_surface") or not main_source.contains("RiverGeometrySource.collision_faces_from_surface"):
		_fail("main.gd is not using the global river source for both render and collision")
		return

	var geometry_chunk_keys: Array[Vector2i] = [
		Vector2i(-1, -1), Vector2i(0, -1), Vector2i(-1, 0), Vector2i(0, 0)
	]
	var water_triangles := 0
	var bank_triangles := 0
	var water_area := 0.0
	var bank_area := 0.0
	var geometry_build_samples_usec: Array[int] = []
	var terrain_height_callback := Callable(game, "_terrain_collision_height_at")
	for chunk_key in geometry_chunk_keys:
		var build_started := Time.get_ticks_usec()
		var generated: Dictionary = RiverGeometrySource.build_chunk_surface(chunk_key, 16, 56, 0.25, terrain_height_callback)
		geometry_build_samples_usec.append(Time.get_ticks_usec() - build_started)
		var repeated: Dictionary = RiverGeometrySource.build_chunk_surface(chunk_key, 16, 56, 0.25, terrain_height_callback)
		for material_key in ["water", "bank"]:
			var surface: Dictionary = generated[material_key]
			var report: Dictionary = RiverGeometrySource.triangle_report(surface)
			if int(report["degenerate"]) != 0 or int(report["inverted"]) != 0:
				_fail("%s surface has degenerate or inverted triangles in chunk %s: %s" % [material_key, chunk_key, str(report)])
				return
			if surface["vertices"] != repeated[material_key]["vertices"] or surface["indices"] != repeated[material_key]["indices"]:
				_fail("%s surface is not deterministic in chunk %s" % [material_key, chunk_key])
				return
			var vertices: PackedVector3Array = surface["vertices"]
			var indices: PackedInt32Array = surface["indices"]
			for index_value in indices:
				if index_value < 0 or index_value >= vertices.size():
					_fail("%s surface has an out-of-range index in chunk %s" % [material_key, chunk_key])
					return
			if material_key == "water":
				water_triangles += int(report["triangles"])
				water_area += float(report["area"])
			else:
				bank_triangles += int(report["triangles"])
				bank_area += float(report["area"])
				var bank_colors: PackedColorArray = surface["colors"]
				if bank_colors.size() != vertices.size():
					_fail("bank vertex-color stream does not match the rendered vertex stream in chunk %s" % chunk_key)
					return
				var gradient_triangles := 0
				for color_offset in range(0, bank_colors.size(), 3):
					var color_a: Color = bank_colors[color_offset]
					var color_b: Color = bank_colors[color_offset + 1]
					var color_c: Color = bank_colors[color_offset + 2]
					var color_delta := absf(color_a.r - color_b.r) + absf(color_a.g - color_b.g) + absf(color_a.b - color_b.b) + absf(color_a.r - color_c.r) + absf(color_a.g - color_c.g) + absf(color_a.b - color_c.b)
					if color_delta > 0.01:
						gradient_triangles += 1
				if gradient_triangles < 5:
					_fail("bank surface has no continuous per-vertex wet-silt color gradient in chunk %s" % chunk_key)
					return
				var collision_faces := RiverGeometrySource.collision_faces_from_surface(surface)
				if collision_faces.size() != indices.size():
					_fail("bank render/collision triangle counts differ in chunk %s" % chunk_key)
					return
				for flat_index in range(collision_faces.size()):
					if collision_faces[flat_index].distance_to(vertices[int(indices[flat_index])]) > 0.000001:
						_fail("bank render/collision triangle stream differs in chunk %s at vertex %d" % [chunk_key, flat_index])
						return
	if water_triangles < 100 or bank_triangles < 20 or water_area < 20.0 or bank_area < 1.0:
		_fail("global river union coverage is insufficient: water_triangles=%d bank_triangles=%d water_area=%.3f bank_area=%.3f" % [water_triangles, bank_triangles, water_area, bank_area])
		return
	geometry_build_samples_usec.sort()
	var median_build_usec := geometry_build_samples_usec[geometry_build_samples_usec.size() / 2]
	if median_build_usec > 100000:
		_fail("global river chunk generation exceeded 100 ms median: %s" % str(geometry_build_samples_usec))
		return
	print("RIVER_GLOBAL_GEOMETRY_PASS water_triangles=", water_triangles, " bank_triangles=", bank_triangles, " water_area=", water_area, " bank_area=", bank_area, " chunk_build_usec=", geometry_build_samples_usec)

	# Chunk ownership is derived from a globally aligned lattice. Compare the
	# exact triangle/plane intersections on both sides of two adjacent seams.
	var left_chunk: Dictionary = RiverGeometrySource.build_chunk_surface(Vector2i(-1, 0), 16, 56, 0.25, terrain_height_callback)
	var right_chunk: Dictionary = RiverGeometrySource.build_chunk_surface(Vector2i(0, 0), 16, 56, 0.25, terrain_height_callback)
	for material_key in ["water", "bank"]:
		var left_surface: Dictionary = left_chunk[material_key]
		var right_surface: Dictionary = right_chunk[material_key]
		var left_intervals := _coalesce_collinear_boundary_intervals(_bank_mesh_boundary_intervals(left_surface["vertices"], left_surface["indices"], 0.0, false))
		var right_intervals := _coalesce_collinear_boundary_intervals(_bank_mesh_boundary_intervals(right_surface["vertices"], right_surface["indices"], 0.0, false))
		if left_intervals.size() != right_intervals.size():
			_fail("%s chunk seam interval count differs: left=%s right=%s" % [material_key, str(left_intervals), str(right_intervals)])
			return
		for interval_index in range(left_intervals.size()):
			var left_interval: Vector4 = left_intervals[interval_index]
			var right_interval: Vector4 = right_intervals[interval_index]
			if absf(left_interval.x - right_interval.x) > 0.00001 or absf(left_interval.y - right_interval.y) > 0.00001 or absf(left_interval.z - right_interval.z) > 0.0001 or absf(left_interval.w - right_interval.w) > 0.0001:
				_fail("%s chunk seam geometry differs at interval %d: left=%s right=%s" % [material_key, interval_index, str(left_interval), str(right_interval)])
				return
	print("RIVER_GLOBAL_CHUNK_UNION_PASS water_and_bank_seams=true x=0")

	# No voxel side wall may survive inside the analytic water/bank envelope.
	var suppressed_wall_samples := 0
	for position_variant in blocks:
		var position: Vector3i = position_variant
		var kind := str(blocks[position])
		if kind not in GROUND_KINDS or position.y > 3:
			continue
		if position.x < -14 or position.x > 14 or position.z < -27 or position.z > -6:
			continue
		for offset in [Vector3i.LEFT, Vector3i.RIGHT, Vector3i.FORWARD, Vector3i.BACK]:
			var face_center_x := float(position.x) + 0.5 + float(offset.x) * 0.5
			var face_center_z := float(position.z) + 0.5 + float(offset.z) * 0.5
			if RiverGeometrySource.signed_distance_to_water_union(face_center_x, face_center_z, 56.0) > RiverGeometrySource.BANK_SLOPE_WIDTH + 0.05:
				continue
			if blocks.has(position + offset):
				continue
			var render_groups: Dictionary = {}
			game.call("_append_exposed_render_faces", render_groups, position, kind)
			for batch_variant in render_groups:
				var batch: Dictionary = render_groups[batch_variant]
				for normal_variant in batch.get("normals", PackedVector3Array()):
					if Vector3(normal_variant).dot(Vector3(offset)) > 0.99:
						_fail("voxel shoreline wall remains in render at %s toward %s" % [position, offset])
						return
			var collision_faces := PackedVector3Array()
			game.call("_append_exposed_collision_faces", collision_faces, position)
			for face_offset in range(0, collision_faces.size(), 3):
				var ca: Vector3 = collision_faces[face_offset]
				var cb: Vector3 = collision_faces[face_offset + 1]
				var cc: Vector3 = collision_faces[face_offset + 2]
				var face_normal := (cb - ca).cross(cc - ca).normalized()
				if face_normal.dot(Vector3(offset)) > 0.99:
					_fail("voxel shoreline wall remains in collision at %s toward %s" % [position, offset])
					return
			suppressed_wall_samples += 1
	if suppressed_wall_samples < 16:
		_fail("insufficient analytic shoreline wall suppression samples: %d" % suppressed_wall_samples)
		return
	print("RIVER_ANALYTIC_BANK_OWNERSHIP_PASS suppressed_voxel_walls=", suppressed_wall_samples)

	print("TERRAIN_WALKABILITY_PASS columns=", surface_heights.size(), " max_adjacent_height_step=", worst_step, " two_block_edges=", steep_edges, " hill_relief=", annulus_max - annulus_min, " distinct_hill_heights=", annulus_heights.size(), " river_wet_rows=", river_rows, " river_widest_run=", widest_river_run, " shallow_river_columns=", shallow_river_columns, " deep_river_columns=", deep_river_columns)
	quit(0)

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