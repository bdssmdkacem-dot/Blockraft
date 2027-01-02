extends SceneTree

const RiverGeometrySource = preload("res://scripts/river_geometry_source.gd")
const CHUNK_SIZE := 16
const WORLD_RADIUS := 56

func _initialize() -> void:
	call_deferred("_run")

func _run() -> void:
	# The per-chunk precomputed field must be numerically identical to the
	# canonical signed-distance implementation, including protected spawn cells,
	# all water bodies, and the world-radius boundary.
	for sample_x in range(-56, 57, 4):
		for sample_z in range(-56, 57, 4):
			var x := float(sample_x) + 0.25
			var z := float(sample_z) + 0.25
			var cached_distance := RiverGeometrySource.signed_distance_to_water_union_precomputed(
				x, z, 56.0,
				x * x, z * z,
				RiverGeometrySource.primary_centerline(x),
				RiverGeometrySource.scenic_centerline(x),
				sin(x * 0.064), cos(x * 0.064),
				sin(z * 0.028), cos(z * 0.028), cos(z * 0.046),
				cos(z * 0.13) * 5.0 - 10.0
			)
			var canonical_distance := RiverGeometrySource.signed_distance_to_water_union(x, z, 56.0)
			_expect(is_equal_approx(cached_distance, canonical_distance), "precomputed river field differs at (%s, %s): %s != %s" % [x, z, cached_distance, canonical_distance])
	print("RIVER_PRECOMPUTED_FIELD_PARITY_PASS: 841 samples match canonical union")
	var height_fn := func(_x: float, _z: float) -> float:
		return 3.2
	var chunk_keys := [Vector2i(-1, -1), Vector2i(0, -1), Vector2i(-1, 0), Vector2i(0, 0)]
	var total_water_triangles := 0
	var total_bank_triangles := 0
	var total_water_area := 0.0
	var total_bank_area := 0.0
	for key in chunk_keys:
		var first: Dictionary = RiverGeometrySource.build_chunk_surface(key, CHUNK_SIZE, WORLD_RADIUS, 0.5, height_fn)
		var second: Dictionary = RiverGeometrySource.build_chunk_surface(key, CHUNK_SIZE, WORLD_RADIUS, 0.5, height_fn)
		for material_key in ["water", "bank"]:
			var surface: Dictionary = first[material_key]
			var report: Dictionary = RiverGeometrySource.triangle_report(surface)
			_expect(report["degenerate"] == 0, "%s contains degenerate triangles in %s" % [material_key, key])
			_expect(report["inverted"] == 0, "%s contains inverted triangles in %s" % [material_key, key])
			if material_key == "bank":
				var bank_vertices: PackedVector3Array = surface["vertices"]
				var bank_normals: PackedVector3Array = surface["normals"]
				var bank_indices: PackedInt32Array = surface["indices"]
				var found_sloped_normal := false
				for offset in range(0, bank_indices.size(), 3):
					var ia := bank_indices[offset]
					var ib := bank_indices[offset + 1]
					var ic := bank_indices[offset + 2]
					var geometric_normal := -(bank_vertices[ib] - bank_vertices[ia]).cross(bank_vertices[ic] - bank_vertices[ia]).normalized()
					for vertex_index in [ia, ib, ic]:
						_expect(bank_normals[vertex_index].dot(geometric_normal) > 0.999, "bank vertex normal does not match its rendered triangle")
					if geometric_normal.y < 0.999:
						found_sloped_normal = true
				_expect(found_sloped_normal, "bank geometry has no correctly shaded sloped triangles")
			_expect(surface["indices"] == second[material_key]["indices"], "%s indices are nondeterministic in %s" % [material_key, key])
			_expect(surface["vertices"] == second[material_key]["vertices"], "%s vertices are nondeterministic in %s" % [material_key, key])
			var collision := RiverGeometrySource.collision_faces_from_surface(surface)
			var expected_faces := PackedVector3Array()
			var vertices: PackedVector3Array = surface["vertices"]
			var indices: PackedInt32Array = surface["indices"]
			for offset in range(0, indices.size(), 3):
				expected_faces.append(vertices[indices[offset]])
				expected_faces.append(vertices[indices[offset + 1]])
				expected_faces.append(vertices[indices[offset + 2]])
			_expect(collision == expected_faces, "render/collision triangle stream differs in %s" % material_key)
			if material_key == "water":
				total_water_triangles += int(report["triangles"])
				total_water_area += float(report["area"])
			else:
				total_bank_triangles += int(report["triangles"])
				total_bank_area += float(report["area"])
	_expect(total_water_triangles > 0, "no global water union reached the four central chunks")
	_expect(total_bank_triangles > 0, "no continuous bank geometry reached the four central chunks")
	_expect(total_water_area > 20.0, "water union area is implausibly small")
	_expect(total_bank_area > 1.0, "bank transition area is implausibly small")
	var outermost_bank_distance := 0.0
	for key in chunk_keys:
		var bank_surface: Dictionary = RiverGeometrySource.build_chunk_surface(key, CHUNK_SIZE, WORLD_RADIUS, 0.5, height_fn)["bank"]
		var bank_vertices: PackedVector3Array = bank_surface["vertices"]
		for vertex in bank_vertices:
			outermost_bank_distance = maxf(outermost_bank_distance, RiverGeometrySource.signed_distance_to_water_union(vertex.x, vertex.z, float(WORLD_RADIUS)))
	_expect(outermost_bank_distance >= RiverGeometrySource.BANK_SLOPE_WIDTH - 0.03, "bank mesh does not reach its declared wide geometric slope limit")
	var has_interpolated_bank_height := false
	for key in chunk_keys:
		var bank_surface: Dictionary = RiverGeometrySource.build_chunk_surface(key, CHUNK_SIZE, WORLD_RADIUS, 0.5, height_fn)["bank"]
		for vertex in bank_surface["vertices"]:
			if vertex.y > 3.0001 and vertex.y < 3.1999:
				has_interpolated_bank_height = true
				break
	_expect(has_interpolated_bank_height, "bank surface did not interpolate from the live terrain height source")
	var left: Dictionary = RiverGeometrySource.build_chunk_surface(Vector2i(0, 0), CHUNK_SIZE, WORLD_RADIUS, 0.5, height_fn)
	var right: Dictionary = RiverGeometrySource.build_chunk_surface(Vector2i(1, 0), CHUNK_SIZE, WORLD_RADIUS, 0.5, height_fn)
	_expect(not (left["water"]["indices"] as PackedInt32Array).is_empty(), "left chunk has no water coverage")
	_expect(not (right["water"]["indices"] as PackedInt32Array).is_empty(), "right chunk has no water coverage")
	print("RIVER_GLOBAL_GEOMETRY_PASS water_triangles=", total_water_triangles, " bank_triangles=", total_bank_triangles, " water_area=", total_water_area, " bank_area=", total_bank_area)
	quit(0)

func _expect(condition: bool, message: String) -> void:
	if not condition:
		push_error("RIVER_GLOBAL_GEOMETRY_FAIL: " + message)
		quit(1)