extends Node3D
## Non-playable square annulus that extends the valley beyond the voxel boundary.
## Its inner edge samples the exact shared terrain corner cache; it owns no
## collision, blocks, mining data, or save state.

const BACKDROP_EXTENT := 256
const GRID_STEP := 4
const BASE_ELEVATION := 8.0
const TRANSITION_DISTANCE := 22.0

var _height_noise := FastNoiseLite.new()

func setup(parent_world: Node3D, terrain_corners: Dictionary, world_radius: int) -> void:
	name = "DistantValleyBackdrop"
	_height_noise.seed = 82417
	_height_noise.noise_type = FastNoiseLite.TYPE_SIMPLEX
	_height_noise.frequency = 0.018
	_height_noise.fractal_type = FastNoiseLite.FRACTAL_FBM
	_height_noise.fractal_octaves = 3
	_height_noise.fractal_gain = 0.48
	var mesh := _build_mesh(terrain_corners, world_radius)
	if mesh.get_surface_count() == 0:
		push_warning("Blockraft: distant valley backdrop generated no surface")
		return
	var instance := MeshInstance3D.new()
	instance.name = "NonPlayableValleySurface"
	instance.mesh = mesh
	instance.material_override = _make_material()
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(instance)
	parent_world.add_child(self)
	print("DISTANT_BACKDROP_PASS: extent=", BACKDROP_EXTENT, " step=", GRID_STEP, " collision=false blocks=false")

func _build_mesh(terrain_corners: Dictionary, world_radius: int) -> ArrayMesh:
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()
	var indices := PackedInt32Array()
	var coordinate_count := int((BACKDROP_EXTENT * 2) / GRID_STEP) + 1
	var heights := PackedFloat32Array()
	var vertex_colors := PackedColorArray()
	for zi in range(coordinate_count):
		var z := -BACKDROP_EXTENT + zi * GRID_STEP
		for xi in range(coordinate_count):
			var x := -BACKDROP_EXTENT + xi * GRID_STEP
			var clamped_x := clampi(x, -world_radius, world_radius)
			var clamped_z := clampi(z, -world_radius, world_radius)
			var edge_height := float(terrain_corners.get(Vector2i(clamped_x, clamped_z), BASE_ELEVATION))
			var outside_x := maxi(absi(x) - world_radius, 0)
			var outside_z := maxi(absi(z) - world_radius, 0)
			var distance := Vector2(float(outside_x), float(outside_z)).length()
			var fade := smoothstep(0.0, TRANSITION_DISTANCE, distance)
			var broad_noise := _height_noise.get_noise_2d(float(x), float(z))
			var detail_noise := _height_noise.get_noise_2d(float(x) + 173.0, float(z) - 91.0)
			var rolling_hills := (broad_noise * 3.8 + detail_noise * 1.2) * fade
			var ridge_noise := maxf(0.0, _height_noise.get_noise_2d(float(x) * 0.42 + 211.0, float(z) * 0.42 - 137.0))
			var distant_ridge := pow(ridge_noise, 1.35) * 9.0 * fade
			var long_wave := (sin(float(x) * 0.014) * 1.5 + cos(float(z) * 0.017) * 1.2) * fade
			var target_height := BASE_ELEVATION + rolling_hills + distant_ridge + long_wave
			var height := lerpf(edge_height, target_height, fade)
			heights.append(height)
			var elevation_tint := clampf((height - 0.2) / 16.0, 0.0, 1.0)
			var forest_tint := Color("#314f3b").lerp(Color("#71816b"), elevation_tint)
			var distance_tint := Color("#89948b")
			vertex_colors.append(forest_tint.lerp(distance_tint, smoothstep(40.0, 112.0, distance) * 0.62))
	for zi in range(coordinate_count - 1):
		var z := -BACKDROP_EXTENT + zi * GRID_STEP
		for xi in range(coordinate_count - 1):
			var x := -BACKDROP_EXTENT + xi * GRID_STEP
			var center_x := float(x) + GRID_STEP * 0.5
			var center_z := float(z) + GRID_STEP * 0.5
			# Leave the playable square untouched; the backdrop starts exactly
			# along its perimeter and wraps all four sides and all four corners.
			if absf(center_x) < float(world_radius) and absf(center_z) < float(world_radius):
				continue
			var a := zi * coordinate_count + xi
			var b := a + 1
			var d := (zi + 1) * coordinate_count + xi
			var c := d + 1
			var base := vertices.size()
			vertices.append_array(PackedVector3Array([
				Vector3(x, heights[a], z),
				Vector3(x + GRID_STEP, heights[b], z),
				Vector3(x + GRID_STEP, heights[c], z + GRID_STEP),
				Vector3(x, heights[d], z + GRID_STEP)
			]))
			for color_index in [a, b, c, d]:
				colors.append(vertex_colors[color_index])
			normals.append_array(PackedVector3Array([
				_normal_from_height_grid(heights, coordinate_count, xi, zi),
				_normal_from_height_grid(heights, coordinate_count, xi + 1, zi),
				_normal_from_height_grid(heights, coordinate_count, xi + 1, zi + 1),
				_normal_from_height_grid(heights, coordinate_count, xi, zi + 1)
			]))
			indices.append_array(PackedInt32Array([base, base + 2, base + 1, base, base + 3, base + 2]))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_INDEX] = indices
	var result := ArrayMesh.new()
	if not vertices.is_empty():
		result.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return result

func _normal_from_height_grid(heights: PackedFloat32Array, coordinate_count: int, x: int, z: int) -> Vector3:
	var left_x := maxi(x - 1, 0)
	var right_x := mini(x + 1, coordinate_count - 1)
	var north_z := maxi(z - 1, 0)
	var south_z := mini(z + 1, coordinate_count - 1)
	var left_height := heights[z * coordinate_count + left_x]
	var right_height := heights[z * coordinate_count + right_x]
	var north_height := heights[north_z * coordinate_count + x]
	var south_height := heights[south_z * coordinate_count + x]
	return Vector3(left_height - right_height, float((right_x - left_x + south_z - north_z) * GRID_STEP), north_height - south_height).normalized()

func _make_material() -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.vertex_color_use_as_albedo = true
	material.roughness = 1.0
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	material.shading_mode = BaseMaterial3D.SHADING_MODE_PER_PIXEL
	return material
