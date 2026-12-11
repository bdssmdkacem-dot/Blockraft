extends SceneTree
## Isolated acceptance tests for whole-triangle shoreline ownership and chunk coverage.

const Generator = preload("res://scripts/shoreline_bank_generator.gd")
const CHUNK_SIZE := 16
const AREA_MINIMUM_SQUARED := 0.0000000001
const VERTEX_QUANTIZATION := 100000.0

func _initialize() -> void:
	call_deferred("_run")

func _run() -> void:
	var edges: Array = [
		{
			"points": PackedVector2Array([Vector2(14.0, 5.0), Vector2(14.7, 5.0), Vector2(15.4, 5.0)]),
			"landward": Vector2(0.0, 1.0)
		},
		{
			"points": PackedVector2Array([Vector2(15.4, 5.0), Vector2(16.2, 5.0), Vector2(17.0, 5.0)]),
			"landward": Vector2(0.0, 1.0)
		},
		{
			"points": PackedVector2Array([Vector2(17.0, 5.0), Vector2(17.0, 6.0), Vector2(17.0, 7.0)]),
			"landward": Vector2(-1.0, 0.0)
		}
	]
	# The global reference is generated in one encompassing chunk. The two
	# adjacent chunks must partition this exact triangle multiset without
	# clipping, omissions, or duplicate faces.
	var global_mesh: Dictionary = Generator.build_chunk(edges, Vector2i.ZERO, 32, 0.56, 8, Callable(self, "_height"), Callable(self, "_color"))
	var left: Dictionary = Generator.build_chunk(edges, Vector2i.ZERO, CHUNK_SIZE, 0.56, 8, Callable(self, "_height"), Callable(self, "_color"))
	var right: Dictionary = Generator.build_chunk(edges, Vector2i(CHUNK_SIZE, 0), CHUNK_SIZE, 0.56, 8, Callable(self, "_height"), Callable(self, "_color"))
	for mesh_variant in [global_mesh, left, right]:
		var mesh: Dictionary = mesh_variant
		if not bool(mesh.get("valid", false)):
			_fail("whole-triangle tessellator rejected source faces: rejected=%s samples=%s" % [str(mesh.get("rejected_triangle_count")), str(mesh.get("rejected_triangle_samples"))])
			return
		if int(mesh.get("rejected_triangle_count", -1)) != 0:
			_fail("whole-triangle tessellator rejected a source triangle")
			return
		var vertices: PackedVector3Array = mesh.vertices
		var indices: PackedInt32Array = mesh.indices
		if vertices.size() < 8 or indices.size() < 18 or indices.size() % 3 != 0:
			_fail("path tessellator produced incomplete geometry")
			return
		if int(mesh.get("assigned_triangle_count", -1)) != indices.size() / 3:
			_fail("chunk triangle ownership count does not match the emitted index buffer")
			return
		for offset in range(0, indices.size(), 3):
			var a: Vector3 = vertices[indices[offset]]
			var b: Vector3 = vertices[indices[offset + 1]]
			var c: Vector3 = vertices[indices[offset + 2]]
			var normal := (b - a).cross(c - a)
			if normal.length_squared() < AREA_MINIMUM_SQUARED or normal.y >= -0.0000001:
				_fail("whole-triangle tessellator emitted a sub-threshold or reversed face: area_squared=%.12f normal=%s" % [normal.length_squared(), str(normal)])
				return
	if int(global_mesh.get("connected_path_count", 0)) != 1 or int(left.get("connected_path_count", 0)) != 1 or int(right.get("connected_path_count", 0)) != 1:
		_fail("connected shoreline edges were not assembled into one global path")
		return
	if float(left.get("footprint_area", 0.0)) <= 0.0 or float(right.get("footprint_area", 0.0)) <= 0.0:
		_fail("both adjacent chunks must own a non-zero portion of the continuous bank")

	var global_triangles := _triangle_multiset(global_mesh)
	var left_triangles := _triangle_multiset(left)
	var right_triangles := _triangle_multiset(right)
	var combined_triangles: Dictionary = left_triangles.duplicate()
	for triangle_key in right_triangles:
		combined_triangles[triangle_key] = int(combined_triangles.get(triangle_key, 0)) + int(right_triangles[triangle_key])
	if combined_triangles.size() != global_triangles.size():
		_fail("adjacent chunk triangle union differs from global source: global=%d combined=%d" % [global_triangles.size(), combined_triangles.size()])
		return
	for triangle_key in global_triangles:
		if int(combined_triangles.get(triangle_key, 0)) != int(global_triangles[triangle_key]):
			_fail("global source triangle is missing or duplicated across chunks: " + str(triangle_key))
			return
	for triangle_key in combined_triangles:
		if not global_triangles.has(triangle_key):
			_fail("chunk generated a triangle absent from the global source: " + str(triangle_key))
			return

	var global_cross_seam := _count_cross_seam_triangles(global_mesh, float(CHUNK_SIZE))
	var owned_cross_seam := _count_cross_seam_triangles(left, float(CHUNK_SIZE)) + _count_cross_seam_triangles(right, float(CHUNK_SIZE))
	if global_cross_seam < 1 or owned_cross_seam != global_cross_seam:
		_fail("cross-seam triangles were not assigned exactly once: global=%d owned=%d" % [global_cross_seam, owned_cross_seam])
		return

	print("CONNECTED_SHORELINE_PATH_PASS paths=1 source_edges=3 joined_corner=true")
	print("SHORELINE_TRIANGLE_ORIENTATION_PASS global_faces=", global_mesh.indices.size() / 3, " left_faces=", left.indices.size() / 3, " right_faces=", right.indices.size() / 3)
	print("SHORELINE_CHUNK_OWNERSHIP_COVERAGE_PASS global_faces=", global_triangles.size(), " cross_seam_faces=", global_cross_seam, " omitted=0 duplicated=0")
	quit(0)

func _height(_x: float, _z: float) -> float:
	return 5.4

func _color(distance: float, total_width: float) -> Color:
	return Color(0.2 + distance / maxf(total_width, 0.001) * 0.5, 0.5, 0.3, 1.0)

func _vertex_key(point: Vector3) -> String:
	return "%d,%d,%d" % [
		roundi(point.x * VERTEX_QUANTIZATION),
		roundi(point.y * VERTEX_QUANTIZATION),
		roundi(point.z * VERTEX_QUANTIZATION)
	]

func _triangle_multiset(mesh: Dictionary) -> Dictionary:
	var vertices: PackedVector3Array = mesh.vertices
	var indices: PackedInt32Array = mesh.indices
	var result: Dictionary = {}
	for triangle_offset in range(0, indices.size(), 3):
		var keys: Array[String] = [
			_vertex_key(vertices[indices[triangle_offset]]),
			_vertex_key(vertices[indices[triangle_offset + 1]]),
			_vertex_key(vertices[indices[triangle_offset + 2]])
		]
		keys.sort()
		var key := "%s|%s|%s" % [keys[0], keys[1], keys[2]]
		result[key] = int(result.get(key, 0)) + 1
	return result

func _count_cross_seam_triangles(mesh: Dictionary, seam_x: float) -> int:
	var vertices: PackedVector3Array = mesh.vertices
	var indices: PackedInt32Array = mesh.indices
	var count := 0
	for triangle_offset in range(0, indices.size(), 3):
		var a: Vector3 = vertices[indices[triangle_offset]]
		var b: Vector3 = vertices[indices[triangle_offset + 1]]
		var c: Vector3 = vertices[indices[triangle_offset + 2]]
		var minimum_x := minf(a.x, minf(b.x, c.x))
		var maximum_x := maxf(a.x, maxf(b.x, c.x))
		if minimum_x < seam_x - 0.00001 and maximum_x > seam_x + 0.00001:
			count += 1
	return count

func _fail(message: String) -> void:
	push_error("SHORELINE_BANK_GENERATOR_FAIL: " + message)
	quit(1)
