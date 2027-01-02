extends RefCounted
## World-space river geometry. This source is deliberately independent of voxel
## occupancy: analytic water-body fields are unioned before any chunk is built.
## A globally aligned sub-cell lattice is clipped against the union field, then
## each complete lattice triangle belongs to exactly one chunk.

const WATER_LEVEL := 3.0
const BANK_WIDTH := 1.55 # Narrow wet-silt / sand colour band.
const BANK_SLOPE_WIDTH := 3.25 # Wider geometric rise from water to natural terrain.
const FIELD_EPSILON := 0.000001

static func primary_centerline(x: float) -> float:
	return sin(x * 0.052) * 10.2 + cos(x * 0.026) * 4.4 + sin(x * 0.105 + 0.8) * 1.1

static func scenic_centerline(x: float) -> float:
	return -15.0 - sin(x * 0.084) * 5.4 - cos(x * 0.036) * 1.5 + sin(x * 0.024 + 0.2) * 0.55

static func channel_half_width(x: float, z: float) -> float:
	return 1.58 + sin(x * 0.064 + z * 0.028) * 0.22 + cos(z * 0.046) * 0.08

static func signed_distance_to_water_union(x: float, z: float, world_radius: float = 56.0) -> float:
	# Match voxel generation's protected spawn reserve using floor-based cell
	# ownership. Samples owned by cells inside [-8, 8] are excluded from both
	# water and bank clipping; adjacent x=9/z=9 cells may still carry the river.
	if floori(x) >= -8 and floori(x) <= 8 and floori(z) >= -8 and floori(z) <= 8:
		return BANK_SLOPE_WIDTH + 0.25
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

static func signed_distance_to_water_union_precomputed(
	x: float,
	z: float,
	world_radius: float,
	x_squared: float,
	z_squared: float,
	primary_center: float,
	scenic_center: float,
	sin_x_width: float,
	cos_x_width: float,
	sin_z_width: float,
	cos_z_width: float,
	cos_z_band: float,
	tributary_center_x: float
) -> float:
	# Equivalent to signed_distance_to_water_union(), but accepts the
	# x-only / z-only trigonometric terms precomputed once for a chunk lattice.
	# This removes repeated sin/cos and temporary Vector2 allocations from
	# every one of the thousands of field samples in a streamed chunk.
	if floori(x) >= -8 and floori(x) <= 8 and floori(z) >= -8 and floori(z) <= 8:
		return BANK_SLOPE_WIDTH + 0.25
	var radial_squared := x_squared + z_squared
	var result := INF
	if radial_squared > 49.0:
		var width := 1.58 + (sin_x_width * cos_z_width + cos_x_width * sin_z_width) * 0.22 + cos_z_band * 0.08
		result = minf(result, absf(z - primary_center) - width)
	if radial_squared > 144.0 and radial_squared < 2304.0:
		var scenic_width := 1.58 + (sin_x_width * cos_z_width + cos_x_width * sin_z_width) * 0.22 + cos_z_band * 0.08
		result = minf(result, absf(z - scenic_center) - scenic_width)
	if radial_squared > 121.0 and z > 0.0:
		result = minf(result, absf(x - tributary_center_x) - 1.25)
	var lake_dx := x + 22.0
	var lake_dz := z - 18.0
	var lake_distance := sqrt(lake_dx * lake_dx + lake_dz * lake_dz) - sqrt(55.0)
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
	var is_bank := material_kind == "wet_silt"
	for fan_index in range(1, polygon.size() - 1):
		var p0: Vector3 = polygon[0]
		var p1: Vector3 = polygon[fan_index]
		var p2: Vector3 = polygon[fan_index + 1]
		var a_y := WATER_LEVEL
		var b_y := WATER_LEVEL
		var c_y := WATER_LEVEL
		if is_bank:
			var a_target := float(terrain_height.call(p0.x, p0.y))
			var b_target := float(terrain_height.call(p1.x, p1.y))
			var c_target := float(terrain_height.call(p2.x, p2.y))
			a_y = lerpf(WATER_LEVEL, a_target, smoothstep(0.0, BANK_SLOPE_WIDTH, clampf(p0.z, 0.0, BANK_SLOPE_WIDTH)))
			b_y = lerpf(WATER_LEVEL, b_target, smoothstep(0.0, BANK_SLOPE_WIDTH, clampf(p1.z, 0.0, BANK_SLOPE_WIDTH)))
			c_y = lerpf(WATER_LEVEL, c_target, smoothstep(0.0, BANK_SLOPE_WIDTH, clampf(p2.z, 0.0, BANK_SLOPE_WIDTH)))
		var a := Vector3(p0.x, a_y, p0.y)
		var b := Vector3(p1.x, b_y, p1.y)
		var c := Vector3(p2.x, c_y, p2.y)
		var geometric_cross := (b - a).cross(c - a)
		if geometric_cross.length_squared() < 0.0000000001:
			continue
		var distance_a := p0.z
		var distance_b := p1.z
		var distance_c := p2.z
		if geometric_cross.y > 0.0:
			var point_swap := b
			b = c
			c = point_swap
			var distance_swap := distance_b
			distance_b = distance_c
			distance_c = distance_swap
		# The clipped shoreline is a real sloped surface. Preserve its geometric
		# lighting instead of assigning every bank vertex a flat UP normal.
		var face_normal := -geometric_cross.normalized()
		var base := vertices.size()
		vertices.append(a)
		vertices.append(b)
		vertices.append(c)
		normals.append(face_normal)
		normals.append(face_normal)
		normals.append(face_normal)
		if is_bank:
			for vertex_index in range(3):
				var point := a if vertex_index == 0 else (b if vertex_index == 1 else c)
				var distance := distance_a if vertex_index == 0 else (distance_b if vertex_index == 1 else distance_c)
				var blend := clampf(distance / BANK_WIDTH, 0.0, 1.0)
				# Keep the saturated wet edge tight, expose a narrow warm silt band,
				# then break the grass return into subtle natural colour patches.
				var wet_to_sand := smoothstep(0.035, 0.22, blend)
				var sand_to_grass := smoothstep(0.20, 0.62, blend)
				var broad_noise := sin(point.x * 0.37 + point.z * 0.21) * 0.022
				var fine_noise := (sin(point.x * 1.17 + point.z * 0.53) + cos(point.z * 0.91 - point.x * 0.31)) * 0.026
				var color_noise := broad_noise + fine_noise
				var color := Color("#354f4d").lerp(Color("#a28a65"), wet_to_sand)
				color = color.lerp(Color("#3f6943"), sand_to_grass * 0.82)
				colors.append(color.lightened(color_noise))
		else:
			colors.append(Color("#245d70"))
			colors.append(Color("#245d70"))
			colors.append(Color("#245d70"))
		indices.append(base)
		indices.append(base + 1)
		indices.append(base + 2)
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
	var x_squared := PackedFloat32Array()
	var x_primary_center := PackedFloat32Array()
	var x_scenic_center := PackedFloat32Array()
	var x_sin_width := PackedFloat32Array()
	var x_cos_width := PackedFloat32Array()
	x_squared.resize(grid_width)
	x_primary_center.resize(grid_width)
	x_scenic_center.resize(grid_width)
	x_sin_width.resize(grid_width)
	x_cos_width.resize(grid_width)
	for grid_x in range(grid_width):
		var world_x := float(gx0 + grid_x) * sample_step
		x_squared[grid_x] = world_x * world_x
		x_primary_center[grid_x] = primary_centerline(world_x)
		x_scenic_center[grid_x] = scenic_centerline(world_x)
		x_sin_width[grid_x] = sin(world_x * 0.064)
		x_cos_width[grid_x] = cos(world_x * 0.064)
	var z_squared := PackedFloat32Array()
	var z_sin_width := PackedFloat32Array()
	var z_cos_width := PackedFloat32Array()
	var z_cos_band := PackedFloat32Array()
	var z_tributary_center := PackedFloat32Array()
	z_squared.resize(grid_height)
	z_sin_width.resize(grid_height)
	z_cos_width.resize(grid_height)
	z_cos_band.resize(grid_height)
	z_tributary_center.resize(grid_height)
	for grid_z in range(grid_height):
		var world_z := float(gz0 + grid_z) * sample_step
		z_squared[grid_z] = world_z * world_z
		z_sin_width[grid_z] = sin(world_z * 0.028)
		z_cos_width[grid_z] = cos(world_z * 0.028)
		z_cos_band[grid_z] = cos(world_z * 0.046)
		z_tributary_center[grid_z] = cos(world_z * 0.13) * 5.0 - 10.0
	for grid_x in range(grid_width):
		var world_x := float(gx0 + grid_x) * sample_step
		for grid_z in range(grid_height):
			var world_z := float(gz0 + grid_z) * sample_step
			field_values[grid_x * grid_height + grid_z] = signed_distance_to_water_union_precomputed(
				world_x,
				world_z,
				float(world_radius),
				float(x_squared[grid_x]),
				float(z_squared[grid_z]),
				float(x_primary_center[grid_x]),
				float(x_scenic_center[grid_x]),
				float(x_sin_width[grid_x]),
				float(x_cos_width[grid_x]),
				float(z_sin_width[grid_z]),
				float(z_cos_width[grid_z]),
				float(z_cos_band[grid_z]),
				float(z_tributary_center[grid_z])
			)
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
				if triangle_min > BANK_SLOPE_WIDTH:
					continue
				var source: Array[Vector3] = [p0, p1, p2]
				if triangle_min <= 0.0:
					var water_polygon := source if triangle_max <= 0.0 else _clip_polygon_by_distance(source, 0.0, true)
					_append_polygon_triangles(water, water_polygon, "water", terrain_height)
				if triangle_min <= BANK_SLOPE_WIDTH and triangle_max >= 0.0:
					var bank_polygon: Array[Vector3] = source
					if triangle_min < 0.0 or triangle_max > BANK_SLOPE_WIDTH:
						bank_polygon = _clip_polygon_by_distance(bank_polygon, BANK_SLOPE_WIDTH, true)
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