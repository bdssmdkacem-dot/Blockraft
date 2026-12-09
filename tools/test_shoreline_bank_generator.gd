extends SceneTree
## Isolated acceptance tests for connected shoreline tessellation and chunk clipping.

const Generator = preload("res://scripts/shoreline_bank_generator.gd")
const CHUNK_SIZE := 16

func _initialize() -> void:
	call_deferred("_run")

func _run() -> void:
	var edges: Array = [
		{
			"points": PackedVector2Array([Vector2(14.0, 5.0), Vector2(15.0, 5.0), Vector2(16.0, 5.0)]),
			"landward": Vector2(0.0, 1.0)
		},
		{
			"points": PackedVector2Array([Vector2(16.0, 5.0), Vector2(17.0, 5.0), Vector2(18.0, 5.0)]),
			"landward": Vector2(0.0, 1.0)
		},
		{
			"points": PackedVector2Array([Vector2(18.0, 5.0), Vector2(18.0, 6.0), Vector2(18.0, 7.0)]),
			"landward": Vector2(-1.0, 0.0)
		}
	]
	var left: Dictionary = Generator.build_chunk(edges, Vector2i(0, 0), CHUNK_SIZE, 0.56, 8, Callable(self, "_height"), Callable(self, "_color"))
	var right: Dictionary = Generator.build_chunk(edges, Vector2i(16, 0), CHUNK_SIZE, 0.56, 8, Callable(self, "_height"), Callable(self, "_color"))
	if not bool(left.get("valid", false)) or not bool(right.get("valid", false)):
		_fail("path tessellator rejected generated faces: left=%s right=%s" % [left.get("rejected_triangle_count"), right.get("rejected_triangle_count")])
		return
	if int(left.get("connected_path_count", 0)) != 1 or int(right.get("connected_path_count", 0)) != 1:
		_fail("two connected shoreline edges were not assembled into one path")
		return
	for mesh_variant in [left, right]:
		var mesh: Dictionary = mesh_variant
		var vertices: PackedVector3Array = mesh.vertices
		var indices: PackedInt32Array = mesh.indices
		if vertices.size() < 8 or indices.size() < 18 or indices.size() % 3 != 0:
			_fail("path tessellator produced incomplete geometry")
			return
		if int(mesh.get("rejected_triangle_count", -1)) != 0:
			_fail("path tessellator silently rejected a degenerate triangle")
			return
		for offset in range(0, indices.size(), 3):
			var a: Vector3 = vertices[indices[offset]]
			var b: Vector3 = vertices[indices[offset + 1]]
			var c: Vector3 = vertices[indices[offset + 2]]
			var normal := (b - a).cross(c - a)
			if normal.length_squared() < 0.0000000001 or normal.y >= -0.0000001:
				_fail("path tessellator emitted a zero-area or reversed face")
				return
	var left_edges := _boundary_edges(left, 16.0)
	var right_edges := _boundary_edges(right, 16.0)
	if left_edges.is_empty() or left_edges.size() != right_edges.size():
		var left_only: Array[String] = []
		var right_only: Array[String] = []
		for edge_key in left_edges:
			if not right_edges.has(edge_key):
				left_only.append(str(edge_key))
		for edge_key in right_edges:
			if not left_edges.has(edge_key):
				right_only.append(str(edge_key))
		_fail("shared chunk boundary has different edge coverage: left=%d right=%d left_only=%s right_only=%s" % [left_edges.size(), right_edges.size(), str(left_only), str(right_only)])
		return
	for edge_key in left_edges:
		if not right_edges.has(edge_key):
			_fail("adjacent chunk boundary edge mismatch: " + str(edge_key))
			return
	if float(left.get("footprint_area", 0.0)) <= 0.0 or float(right.get("footprint_area", 0.0)) <= 0.0:
		_fail("path tessellator produced zero bank footprint")
		return
	print("CONNECTED_SHORELINE_PATH_PASS paths=1 source_edges=3 joined_corner=true")
	print("SHORELINE_TRIANGLE_ORIENTATION_PASS left_faces=", left.indices.size() / 3, " right_faces=", right.indices.size() / 3)
	print("SHORELINE_CHUNK_BOUNDARY_EXACT_PASS shared_edges=", left_edges.size())
	quit(0)

func _height(_x: float, _z: float) -> float:
	return 5.4

func _color(distance: float, total_width: float) -> Color:
	return Color(0.2 + distance / maxf(total_width, 0.001) * 0.5, 0.5, 0.3, 1.0)

func _boundary_edges(mesh: Dictionary, boundary_x: float) -> Dictionary:
	var vertices: PackedVector3Array = mesh.vertices
	var indices: PackedInt32Array = mesh.indices
	var result: Dictionary = {}
	for triangle_offset in range(0, indices.size(), 3):
		for edge_offset in range(3):
			var a: Vector3 = vertices[indices[triangle_offset + edge_offset]]
			var b: Vector3 = vertices[indices[triangle_offset + ((edge_offset + 1) % 3)]]
			if not is_equal_approx(a.x, boundary_x) or not is_equal_approx(b.x, boundary_x):
				continue
			var key_a := Vector3i(roundi(a.x * 100000.0), roundi(a.y * 100000.0), roundi(a.z * 100000.0))
			var key_b := Vector3i(roundi(b.x * 100000.0), roundi(b.y * 100000.0), roundi(b.z * 100000.0))
			var key := str(key_a) + "|" + str(key_b) if str(key_a) < str(key_b) else str(key_b) + "|" + str(key_a)
			result[key] = true
	return result

func _fail(message: String) -> void:
	push_error("SHORELINE_BANK_GENERATOR_FAIL: " + message)
	quit(1)
