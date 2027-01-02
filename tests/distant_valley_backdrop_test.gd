extends SceneTree

func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var exit_code := _run_checks()
	# _run_checks owns all temporary references; returning releases them before exit.
	await process_frame
	quit(exit_code)


func _run_checks() -> int:
	var backdrop_script = load("res://scripts/distant_valley_backdrop.gd")
	if backdrop_script == null:
		push_error("Distant valley backdrop script could not be loaded")
		return 1
	var backdrop = backdrop_script.new()
	var result := _validate_backdrop(backdrop)
	# The helper owns this Node3D instance; free it even when an assertion fails.
	# Resource locals in _validate_backdrop have left scope before this call.
	backdrop.free()
	return result


func _validate_backdrop(backdrop: Node3D) -> int:
	var corners: Dictionary = {}
	for x in range(-57, 58):
		for z in range(-57, 58):
			corners[Vector2i(x, z)] = 1.0
	var mesh: ArrayMesh = backdrop.call("_build_mesh", corners, 56)
	if mesh == null or mesh.get_surface_count() != 1:
		push_error("Distant valley backdrop did not produce exactly one mesh surface")
		return 2

	var arrays := mesh.surface_get_arrays(0)
	var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	if vertices.size() < 10000 or indices.size() < 15000:
		push_error("Distant backdrop geometry is too small to cover the horizon: vertices=%d indices=%d" % [vertices.size(), indices.size()])
		return 3

	var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
	if normals.size() != vertices.size():
		push_error("Distant backdrop normals do not match its duplicated quad vertices")
		return 10
	var sloped_normal_count := 0
	for normal in normals:
		if absf(normal.length() - 1.0) > 0.02:
			push_error("Distant backdrop contains a non-unit surface normal")
			return 11
		if normal.y < 0.999:
			sloped_normal_count += 1
	if sloped_normal_count < 100:
		push_error("Distant hills still use flat upward normals instead of their generated relief")
		return 12

	var bounds := mesh.get_aabb()
	if bounds.position.x > -256.0 or bounds.position.z > -256.0 or bounds.end.x < 256.0 or bounds.end.z < 256.0:
		push_error("Distant backdrop does not cover the required 256-unit horizon extent: %s" % bounds)
		return 4

	if bounds.end.y < 12.0:
		push_error("Distant backdrop has no meaningful far-hill relief: max_height=%s" % bounds.end.y)
		return 9

	var side_coverage := {"west": false, "east": false, "north": false, "south": false}
	var perimeter_match := false
	for vertex in vertices:
		if vertex.x <= -56.0 and absf(vertex.z) < 56.0:
			side_coverage["west"] = true
		if vertex.x >= 56.0 and absf(vertex.z) < 56.0:
			side_coverage["east"] = true
		if vertex.z <= -56.0 and absf(vertex.x) < 56.0:
			side_coverage["north"] = true
		if vertex.z >= 56.0 and absf(vertex.x) < 56.0:
			side_coverage["south"] = true
		if is_equal_approx(vertex.x, 56.0) and is_equal_approx(vertex.z, 0.0) and is_equal_approx(vertex.y, 1.0):
			perimeter_match = true
	for side in side_coverage:
		if not bool(side_coverage[side]):
			push_error("Distant backdrop is missing perimeter coverage on %s" % side)
			return 5
	if not perimeter_match:
		push_error("Distant backdrop inner edge does not retain the exact terrain-corner height")
		return 6

	for base in range(0, vertices.size(), 4):
		var center := (vertices[base] + vertices[base + 1] + vertices[base + 2] + vertices[base + 3]) * 0.25
		if absf(center.x) < 56.0 and absf(center.z) < 56.0:
			push_error("Distant backdrop overlaps the playable voxel square at %s" % center)
			return 7

	var material: StandardMaterial3D = backdrop.call("_make_material")
	if material.cull_mode != BaseMaterial3D.CULL_DISABLED:
		push_error("Distant backdrop material must remain two-sided")
		return 8

	print("DISTANT_BACKDROP_GEOMETRY_ACCEPTANCE_PASS extent=256 max_height=", bounds.end.y, " vertices=", vertices.size(), " triangles=", indices.size() / 3, " four_sides=true inner_edge_match=true playable_overlap=false collision=false")
	return 0
