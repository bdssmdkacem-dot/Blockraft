extends RefCounted
## World-space river geometry. This source is deliberately independent of voxel
## occupancy: analytic water-body fields are unioned before any chunk is built.
## A globally aligned sub-cell lattice is clipped against the union field, then
## each complete lattice triangle belongs to exactly one chunk.

const WATER_LEVEL := 3.0
const BANK_WIDTH := 1.75
const FIELD_EPSILON := 0.000001

static func primary_centerline(x: float) -> float:
	return sin(x * 0.052) * 10.2 + cos(x * 0.026) * 4.4 + sin(x * 0.105 + 0.8) * 1.1

static func scenic_centerline(x: float) -> float:
	return -15.0 - sin(x * 0.084) * 5.4 - cos(x * 0.036) * 1.5 + sin(x * 0.024 + 0.2) * 0.55

static func channel_half_width(x: float, z: float) -> float:
	return 1.58 + sin(x * 0.064 + z * 0.028) * 0.22 + cos(z * 0.046) * 0.08

static func signed_distance_to_water_union(x: float, z: float, world_radius: float = 56.0) -> float:
	var radial_distance := Vector2(x, z).length()
	var result := INF
	if radial_distance > 7.0:
		var width := channel_half_width(x, z)
		result = minf(result, absf(z - primary_centerline(x)) - width)
	if radial_distance > 12.0 and radial_distance < 48.0:
		var scenic_width := channel_half_width(x, z)
		result = minf(result, absf(z - scenic_centerline(x)) - scenic_width)
	if radial_distance > 11.0 and z > 0.0:
		var tributary_center_x := cos(z * 0.13) * 5.0 - 10.0
		result = minf(result, absf(x - tributary_center_x) - 1.25)
	var lake_distance := Vector2(x + 22.0, z - 18.0).length() - sqrt(55.0)
	result = minf(result, lake_distance)
	if absf(x) > world_radius or absf(z) > world_radius:
		result = maxf(result, maxf(absf(x) - world_radius, absf(z) - world_radius))
	return result

static func _clip_polygon_by_distance(source: Array[Vector3], threshold: float, keep_less: bool) -> Array[Vector3]:
	var output: Array[Vector3] = []
	if source.is_empty():
		return output
	for index in range(source.size()):
		var a: Vector3 = source[index]
		var b: Vector3 = source[(index + 1) % source.size()]
		var a_inside := a.z <= threshold + FIELD_EPSILON if keep_less else a.z >= threshold - FIELD_EPSILON
		var b_inside := b.z <= threshold + FIELD_EPSILON if keep_less else b.z >= threshold - FIELD_EPSILON
		if a_inside and b_inside:
			output.append(b)
		elif a_inside and not b_inside:
			var denominator := b.z - a.z
			if absf(denominator) > FIELD_EPSILON:
				var t := clampf((threshold - a.z) / denominator, 0.0, 1.0)
				output.append(a.lerp(b, t))
		elif not a_inside and b_inside:
			var denominator := b.z - a.z
			if absf(denominator) > FIELD_EPSILON:
				var t := clampf((threshold - a.z) / denominator, 0.0, 1.0)
				output.append(a.lerp(b, t))
			output.append(b)
	return output

static func _append_polygon_triangles(surface: Dictionary, polygon: Array[Vector3], material_kind: String, terrain_height: Callable) -> void:
	if polygon.size() < 3:
		return
	var vertices: PackedVector3Array = surface["vertices"]
	var normals: PackedVector3Array = surface["normals"]
	var colors: PackedColorArray = surface["colors"]
	var indices: PackedInt32Array = surface["indices"]
	for fan_index in range(1, polygon.size() - 1):
		var p0: Vector3 = polygon[0]
		var p1: Vector3 = polygon[fan_index]
		var p2: Vector3 = polygon[fan_index + 1]
		var points := [p0, p1, p2]
		var world_points: Array[Vector3] = []
		var vertex_distances: Array[float] = []
		for point in points:
			var world_x: float = point.x
			var world_z: float = point.y
			var distance: float = point.z
			var world_y := WATER_LEVEL
			if material_kind == "wet_silt":
				var target_height := float(terrain_height.call(world_x, world_z))
				world_y = lerpf(WATER_LEVEL, target_height, smoothstep(0.0, BANK_WIDTH, clampf(distance, 0.0, BANK_WIDTH)))
			world_points.append(Vector3(world_x, world_y, world_z))
			vertex_distances.append(distance)
		var a: Vector3 = world_points[0]
		var b: Vector3 = world_points[1]
		var c: Vector3 = world_points[2]
		var cross := (b - a).cross(c - a)
		if cross.length_squared() < 0.0000000001:
			continue
		if cross.y > 0.0:
			var swap := b
			b = c
			c = swap
			var point_swap: Vector3 = world_points[1]
			world_points[1] = world_points[2]
			world_points[2] = point_swap
			var distance_swap := vertex_distances[1]
			vertex_distances[1] = vertex_distances[2]
			vertex_distances[2] = distance_swap
		# The clipped shoreline is a real sloped surface. Preserve its geometric
		# lighting instead of assigning every bank vertex a flat UP normal.
		var face_normal := -cross.normalized()
		var base := vertices.size()
		vertices.append_array(PackedVector3Array([a, b, c]))
		normals.append_array(PackedVector3Array([face_normal, face_normal, face_normal]))
		for vertex_index in range(vertex_distances.size()):
			var distance: float = vertex_distances[vertex_index]
			var color := Color("#245d70")
			if material_kind == "wet_silt":
				var blend := clampf(distance / BANK_WIDTH, 0.0, 1.0)
				# Keep the saturated wet edge tight, expose a narrow warm silt band,
				# then break the grass return into subtle natural colour patches.
				var wet_to_sand := smoothstep(0.035, 0.22, blend)
				var sand_to_grass := smoothstep(0.20, 0.62, blend)
				var color_point: Vector3 = world_points[vertex_index]
				var broad_noise := sin(color_point.x * 0.37 + color_point.z * 0.21) * 0.022
				var fine_noise := (sin(color_point.x * 1.17 + color_point.z * 0.53) + cos(color_point.z * 0.91 - color_point.x * 0.31)) * 0.026
				var color_noise := broad_noise + fine_noise
				color = Color("#354f4d").lerp(Color("#a28a65"), wet_to_sand)
				color = color.lerp(Color("#3f6943"), sand_to_grass * 0.82)
				color = color.lightened(color_noise)
			colors.append(color)
		indices.append_array(PackedInt32Array([base, base + 1, base + 2]))
	surface["vertices"] = vertices
	surface["normals"] = normals
	surface["colors"] = colors
	surface["indices"] = indices

static func _empty_surface() -> Dictionary:
	return {
		"vertices": PackedVector3Array(),
		"normals": PackedVector3Array(),
		"colors": PackedColorArray(),
		"indices": PackedInt32Array()
	}

## Returns the two non-overlapping clipped surfaces for one deterministic chunk.
static func build_chunk_surface(chunk_key: Vector2i, chunk_size: int, world_radius: int, sample_step: float, terrain_height: Callable) -> Dictionary:
	assert(sample_step > 0.0 and is_finite(sample_step))
	var water := _empty_surface()
	var bank := _empty_surface()
	var origin_x := chunk_key.x * chunk_size
	var origin_z := chunk_key.y * chunk_size
	var min_x := maxi(origin_x, -world_radius)
	var min_z := maxi(origin_z, -world_radius)
	var max_x := mini(origin_x + chunk_size, world_radius)
	var max_z := mini(origin_z + chunk_size, world_radius)
	if max_x <= min_x or max_z <= min_z:
		return {"water": water, "bank": bank}
	var gx0 := floori(float(min_x) / sample_step)
	var gz0 := floori(float(min_z) / sample_step)
	var gx1 := ceili(float(max_x) / sample_step)
	var gz1 := ceili(float(max_z) / sample_step)
	# Cache each globally aligned lattice vertex once. Adjacent cells share the
	# exact same field sample, reducing SDF evaluations by roughly four times.
	var grid_width := gx1 - gx0 + 1
	var grid_height := gz1 - gz0 + 1
	var field_values := PackedFloat32Array()
	field_values.resize(grid_width * grid_height)
	for grid_x in range(grid_width):
		var world_x := float(gx0 + grid_x) * sample_step
		for grid_z in range(grid_height):
			var world_z := float(gz0 + grid_z) * sample_step
			field_values[grid_x * grid_height + grid_z] = signed_distance_to_water_union(world_x, world_z, float(world_radius))
	for grid_x in range(grid_width - 1):
		var x0 := float(gx0 + grid_x) * sample_step
		var x1 := x0 + sample_step
		for grid_z in range(grid_height - 1):
			var z0 := float(gz0 + grid_z) * sample_step
			var z1 := z0 + sample_step
			var field_index := grid_x * grid_height + grid_z
			var p00 := Vector3(x0, z0, field_values[field_index])
			var p10 := Vector3(x1, z0, field_values[field_index + grid_height])
			var p11 := Vector3(x1, z1, field_values[field_index + grid_height + 1])
			var p01 := Vector3(x0, z1, field_values[field_index + 1])
			for triangle in [[p00, p10, p11], [p00, p11, p01]]:
				var p0: Vector3 = triangle[0]
				var p1: Vector3 = triangle[1]
				var p2: Vector3 = triangle[2]
				var triangle_min := minf(p0.z, minf(p1.z, p2.z))
				var triangle_max := maxf(p0.z, maxf(p1.z, p2.z))
				if triangle_min > BANK_WIDTH:
					continue
				var source: Array[Vector3] = [p0, p1, p2]
				if triangle_min <= 0.0:
					var water_polygon := source if triangle_max <= 0.0 else _clip_polygon_by_distance(source, 0.0, true)
					_append_polygon_triangles(water, water_polygon, "water", terrain_height)
				if triangle_min <= BANK_WIDTH and triangle_max >= 0.0:
					var bank_polygon: Array[Vector3] = source
					if triangle_min < 0.0 or triangle_max > BANK_WIDTH:
						bank_polygon = _clip_polygon_by_distance(bank_polygon, BANK_WIDTH, true)
						bank_polygon = _clip_polygon_by_distance(bank_polygon, 0.0, false)
					_append_polygon_triangles(bank, bank_polygon, "wet_silt", terrain_height)
	return {"water": water, "bank": bank}

static func collision_faces_from_surface(surface: Dictionary) -> PackedVector3Array:
	var vertices: PackedVector3Array = surface.get("vertices", PackedVector3Array())
	var indices: PackedInt32Array = surface.get("indices", PackedInt32Array())
	var faces := PackedVector3Array()
	for offset in range(0, indices.size(), 3):
		faces.append(vertices[indices[offset]])
		faces.append(vertices[indices[offset + 1]])
		faces.append(vertices[indices[offset + 2]])
	return faces

static func triangle_report(surface: Dictionary) -> Dictionary:
	var vertices: PackedVector3Array = surface.get("vertices", PackedVector3Array())
	var indices: PackedInt32Array = surface.get("indices", PackedInt32Array())
	var degenerate := 0
	var inverted := 0
	var area := 0.0
	for offset in range(0, indices.size(), 3):
		var a: Vector3 = vertices[indices[offset]]
		var b: Vector3 = vertices[indices[offset + 1]]
		var c: Vector3 = vertices[indices[offset + 2]]
		var cross := (b - a).cross(c - a)
		if cross.length_squared() < 0.0000000001:
			degenerate += 1
		if cross.y >= -0.00000001:
			inverted += 1
		area += cross.length() * 0.5
	return {"triangles": indices.size() / 3, "degenerate": degenerate, "inverted": inverted, "area": area}
