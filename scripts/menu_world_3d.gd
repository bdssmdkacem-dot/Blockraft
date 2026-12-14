extends Node3D
## Blockraft menu 3D panorama — golden-hour valley with grand castle.

const MAT_GRASS := Color("#326b3c")
const MAT_GRASS_LIGHT := Color("#548e45")
const MAT_DIRT := Color("#79513a")
const MAT_STONE := Color("#687b80")
const MAT_STONE_LIGHT := Color("#9eafa8")
const MAT_STONE_CASTLE := Color("#697873")
const MAT_WOOD := Color("#70472f")
const MAT_LEAF_DARK := Color("#276747")
const MAT_LEAF := Color("#397b49")
const MAT_LEAF_LIGHT := Color("#5da64f")
const MAT_ROOF := Color("#a65f42")
const MAT_WALL := Color("#cbb17c")
const MAT_WATER := Color("#48b9d1")
const MAT_SKIN := Color("#e8b896")
const MAT_TEAL := Color("#2ec4b6")
const MAT_BLUE_PANTS := Color("#3a5f9a")
const MAT_DIAMOND := Color("#5ce1e6")
const MAT_BROWN_PACK := Color("#8b5a2b")

func _ready() -> void:
	_setup_environment()
	_setup_lighting()
	_setup_camera()
	_build_camera_sky_backdrop()
	_build_landscape()
	_build_horizon_layers()
	_build_mountain_backdrop()
	_build_sunset_disc()
	_build_river_and_bridge()
	_build_forests()
	_build_settlement_architecture()
	_build_protagonist()

func _material(color: Color, roughness: float = 0.88, metallic: float = 0.0) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = roughness
	material.metallic = metallic
	return material

func _emissive(color: Color, energy: float = 1.2) -> StandardMaterial3D:
	var m := _material(color, 0.35, 0.0)
	m.emission_enabled = true
	m.emission = color
	m.emission_energy_multiplier = energy
	return m

func _box(parent: Node3D, position: Vector3, dimensions: Vector3, color: Color, roughness: float = 0.88) -> MeshInstance3D:
	var block := MeshInstance3D.new()
	var mesh := BoxMesh.new()
	mesh.size = dimensions
	block.mesh = mesh
	block.position = position
	block.material_override = _material(color, roughness)
	block.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	parent.add_child(block)
	return block

func _setup_environment() -> void:
	var world := WorldEnvironment.new()
	var environment := Environment.new()
	environment.background_mode = Environment.BG_SKY
	var sky := Sky.new()
	var sky_material := ProceduralSkyMaterial.new()
	sky_material.sky_top_color = Color("#174f8d")
	sky_material.sky_horizon_color = Color("#f4a36a")
	sky_material.ground_bottom_color = Color("#172b2d")
	sky_material.ground_horizon_color = Color("#b77f58")
	sky_material.sky_energy_multiplier = 1.35
	sky_material.sky_curve = 0.12
	sky_material.sun_angle_max = 18.0
	sky.sky_material = sky_material
	environment.sky = sky
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = Color("#8da8bf")
	environment.ambient_light_energy = 0.23
	environment.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	environment.tonemap_exposure = 0.82
	environment.adjustment_enabled = true
	environment.adjustment_contrast = 1.12
	environment.adjustment_saturation = 1.05
	environment.adjustment_brightness = 1.0
	environment.glow_enabled = true
	environment.glow_intensity = 0.12
	environment.fog_enabled = true
	environment.fog_light_color = Color("#a9b6b5")
	environment.fog_density = 0.00024
	environment.fog_aerial_perspective = 0.35
	world.environment = environment
	add_child(world)

func _build_sky_dome() -> void:
	# A deterministic gradient dome keeps the menu sky vivid in the nested
	# SubViewport on both desktop and software-rendered CI, where the procedural
	# sky background was falling back to a flat grey tone.
	var dome := MeshInstance3D.new()
	dome.name = "MenuSkyDome"
	var sphere := SphereMesh.new()
	sphere.radius = 190.0
	sphere.height = 380.0
	sphere.radial_segments = 32
	sphere.rings = 16
	dome.mesh = sphere
	var shader := Shader.new()
	shader.code = """
shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never;
varying vec3 sky_direction;
void vertex() {
	sky_direction = VERTEX;
}
void fragment() {
	float elevation = clamp(normalize(sky_direction).y, -0.08, 1.0);
	float blend = smoothstep(-0.10, 0.30, elevation);
	vec3 horizon = vec3(0.96, 0.68, 0.48);
	vec3 zenith = vec3(0.13, 0.40, 0.72);
	ALBEDO = mix(horizon, zenith, blend);
}
"""
	var material := ShaderMaterial.new()
	material.shader = shader
	dome.material_override = material
	dome.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(dome)

func _setup_lighting() -> void:
	var sun := DirectionalLight3D.new()
	sun.name = "GoldenHourSun"
	sun.rotation_degrees = Vector3(-32.0, -42.0, 0.0)
	sun.light_color = Color("#ffe0a0")
	sun.light_energy = 0.92
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 100.0
	add_child(sun)
	var fill := DirectionalLight3D.new()
	fill.rotation_degrees = Vector3(-20.0, 120.0, 0.0)
	fill.light_color = Color("#88b8d8")
	fill.light_energy = 0.13
	add_child(fill)

func _setup_camera() -> void:
	var camera := Camera3D.new()
	camera.name = "MenuWorldCamera"
	# Pull the panorama camera back and above the near forest canopy. This
	# keeps the protagonist in the left foreground while revealing the river,
	# village, gatehouse and floating islands behind the menu UI.
	camera.position = Vector3(-17.0, 8.5, 29.0)
	camera.rotation_degrees = Vector3(-15.0, -34.0, 0.0)
	camera.fov = 55.0
	camera.near = 0.1
	camera.far = 200.0
	camera.current = true
	add_child(camera)

func _terrain_height(x: float, z: float) -> float:
	var rolling := sin(x * 0.043 + z * 0.018) * 1.05
	rolling += cos(z * 0.052 - x * 0.021) * 1.90
	rolling += sin((x + z) * 0.031) * 1.20
	# Keep the settlement bench gently buildable while the surrounding valley
	# gains enough relief to read as real rolling country from the menu camera.
	var settlement_distance := maxf(absf(x - 17.0) / 24.0, absf(z + 18.0) / 29.0)
	var relief_weight := 0.28 + 0.72 * smoothstep(0.22, 0.88, settlement_distance)
	rolling *= relief_weight
	var valley_cut := exp(-pow((x - 2.0) / 15.0, 2.0)) * 0.75
	var river_center_x := 3.5 + sin((z - 3.0) * 0.075) * 3.8
	var river_distance := absf(x - river_center_x)
	var river_channel := (1.0 - smoothstep(3.1, 5.5, river_distance)) * 0.85
	return rolling - valley_cut - river_channel - 0.35

func _build_camera_sky_backdrop() -> void:
	# Camera-mounted background quad avoids the intersecting sphere dome and
	# stays behind all world geometry at every camera orientation.
	var camera := get_node_or_null("MenuWorldCamera") as Camera3D
	if camera == null:
		return
	var backdrop := MeshInstance3D.new()
	backdrop.name = "MenuSkyBackdrop"
	var quad := QuadMesh.new()
	quad.size = Vector2(400.0, 240.0)
	backdrop.mesh = quad
	backdrop.position = Vector3(0.0, 0.0, -175.0)
	var shader := Shader.new()
	shader.code = """
shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never;
void fragment() {
	float elevation = 1.0 - clamp(UV.y, 0.0, 1.0);
	float blend = smoothstep(0.10, 0.96, elevation);
	vec3 horizon = vec3(0.96, 0.66, 0.47);
	vec3 zenith = vec3(0.10, 0.31, 0.59);
	vec3 sky_color = mix(horizon, zenith, blend);
	float sunset_band = exp(-pow((elevation - 0.12) / 0.10, 2.0));
	ALBEDO = mix(sky_color, vec3(1.0, 0.78, 0.58), sunset_band * 0.25);
}
"""
	var material := ShaderMaterial.new()
	material.shader = shader
	backdrop.material_override = material
	backdrop.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	camera.add_child(backdrop)

func _build_landscape() -> void:
	var ground := Node3D.new()
	ground.name = "Landscape"
	add_child(ground)
	# Extend well beyond the camera frustum to remove the exposed square island edge.
	var terrain := ArrayMesh.new()
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()
	var uvs := PackedVector2Array()
	var indices := PackedInt32Array()
	const GRID := 112
	const EXTENT := 110.0
	for z_index in range(GRID + 1):
		for x_index in range(GRID + 1):
			var x := -EXTENT + float(x_index) * (EXTENT * 2.0 / GRID)
			var z := -EXTENT + float(z_index) * (EXTENT * 2.0 / GRID)
			var height := _terrain_height(x, z)
			var slope_x := (_terrain_height(x + 0.18, z) - _terrain_height(x - 0.18, z)) / 0.36
			var slope_z := (_terrain_height(x, z + 0.18) - _terrain_height(x, z - 0.18)) / 0.36
			vertices.append(Vector3(x, height, z))
			normals.append(Vector3(-slope_x, 1.0, -slope_z).normalized())
			var tint := 0.94 + 0.055 * sin(x * 0.19 + z * 0.11) + 0.035 * cos(z * 0.23)
			var slope_light := 0.82 + 0.18 * maxf(0.0, normals[ normals.size() - 1 ].dot(Vector3(-0.35, 0.86, 0.36).normalized()))
			var height_blend := clampf((height + 3.5) / 9.0, 0.0, 1.0)
			var grass := Color(0.13, 0.29, 0.15).lerp(Color(0.39, 0.55, 0.27), height_blend)
			colors.append(Color(grass.r * tint * slope_light, grass.g * tint * slope_light, grass.b * tint * slope_light, 1.0))
			uvs.append(Vector2(float(x_index) / GRID * 14.0, float(z_index) / GRID * 14.0))
	for z_index in range(GRID):
		for x_index in range(GRID):
			var a := z_index * (GRID + 1) + x_index
			var b := a + 1
			var c := a + GRID + 1
			var d := c + 1
			indices.append_array(PackedInt32Array([a, c, b, b, c, d]))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_INDEX] = indices
	terrain.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var terrain_instance := MeshInstance3D.new()
	terrain_instance.name = "RollingTerrain"
	terrain_instance.mesh = terrain
	var terrain_material := _material(Color.WHITE, 1.0)
	terrain_material.vertex_color_use_as_albedo = true
	terrain_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	terrain_material.cull_mode = BaseMaterial3D.CULL_DISABLED
	terrain_instance.material_override = terrain_material
	terrain_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	ground.add_child(terrain_instance)

func _append_mountain_triangle(vertices: PackedVector3Array, normals: PackedVector3Array, colors: PackedColorArray, a: Vector3, b: Vector3, c: Vector3, tint: Color) -> void:
	var normal := (b - a).cross(c - a).normalized()
	if normal.length_squared() < 0.5:
		normal = Vector3.UP
	vertices.append(a)
	vertices.append(b)
	vertices.append(c)
	normals.append(normal)
	normals.append(normal)
	normals.append(normal)
	colors.append(tint)
	colors.append(tint.lightened(0.035))
	colors.append(tint.darkened(0.025))

func _mountain_ridge(parent: Node3D, node_name: String, center: Vector3, width: float, height: float, depth: float, base_color: Color, seed: float) -> void:
	# Broad triangulated ridge profiles replace the repeated cone/pyramid peaks.
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()
	const SEGMENTS := 24
	var tops: Array[Vector3] = []
	var fronts: Array[Vector3] = []
	var backs: Array[Vector3] = []
	for i in range(SEGMENTS + 1):
		var t := float(i) / float(SEGMENTS)
		var x := center.x - width * 0.5 + t * width
		var main_peak := exp(-pow((t - (0.22 + fposmod(seed * 0.13, 0.34))) / 0.16, 2.0))
		var secondary_peak := exp(-pow((t - (0.70 - fposmod(seed * 0.07, 0.20))) / 0.12, 2.0)) * 0.72
		var tertiary_peak := exp(-pow((t - (0.48 + sin(seed) * 0.12)) / 0.085, 2.0)) * 0.34
		var broken_profile := 0.06 + 0.12 * absf(sin(t * 23.0 + seed)) + 0.07 * absf(cos(t * 37.0 + seed * 0.7))
		var peak_height := height * clampf(broken_profile + main_peak + secondary_peak + tertiary_peak, 0.06, 1.0)
		var ridge_z := center.z + sin(t * 11.0 + seed) * depth * 0.12
		tops.append(Vector3(x, center.y + peak_height, ridge_z))
		fronts.append(Vector3(x, center.y, center.z + depth * 0.5))
		backs.append(Vector3(x, center.y, center.z - depth * 0.5))
	for i in range(SEGMENTS):
		var tint := base_color.darkened(0.04 + 0.08 * absf(sin(float(i) * 1.7 + seed)))
		_append_mountain_triangle(vertices, normals, colors, fronts[i], tops[i], tops[i + 1], tint.lightened(0.06))
		_append_mountain_triangle(vertices, normals, colors, fronts[i], tops[i + 1], fronts[i + 1], tint)
		_append_mountain_triangle(vertices, normals, colors, backs[i], tops[i + 1], tops[i], tint.darkened(0.14))
		_append_mountain_triangle(vertices, normals, colors, backs[i], backs[i + 1], tops[i + 1], tint.darkened(0.19))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = colors
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var instance := MeshInstance3D.new()
	instance.name = node_name
	instance.mesh = mesh
	var material := _material(Color.WHITE, 0.96)
	material.vertex_color_use_as_albedo = true
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	instance.material_override = material
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(instance)

func _build_horizon_layers() -> void:
	var horizon := Node3D.new()
	horizon.name = "Horizon"
	add_child(horizon)
	# Keep the central castle sightline open; foothills frame the scene from both sides.
	_mountain_ridge(horizon, "MountainRidge_Foothill_Left", Vector3(-49.0, -1.2, -49.0), 48.0, 7.5, 13.0, Color("#597b5b"), 1.2)
	_mountain_ridge(horizon, "MountainRidge_Foothill_Right", Vector3(49.0, -1.3, -51.0), 46.0, 8.0, 14.0, Color("#597b5b"), 4.1)
	_mountain_ridge(horizon, "MountainRidge_Outer_Left", Vector3(-66.0, -2.1, -76.0), 38.0, 11.0, 17.0, Color("#4e6e57"), 12.6)
	_mountain_ridge(horizon, "MountainRidge_Outer_Right", Vector3(65.0, -2.0, -78.0), 40.0, 10.0, 18.0, Color("#4e6e57"), 18.3)

func _build_mountain_backdrop() -> void:
	var ridges := Node3D.new()
	ridges.name = "MountainBackdrop"
	add_child(ridges)
	# Side-framing ranges preserve a clear opening behind the castle instead of a solid central wall.
	var mountain_specs := [
		[-59.0, -2.0, -103.0, 43.0, 18.0, 18.0, 3.1],
		[57.0, -2.0, -101.0, 42.0, 17.0, 18.0, 7.4],
		[-30.0, -1.8, -98.0, 38.0, 15.0, 17.0, 8.3],
		[33.0, -1.8, -96.0, 36.0, 14.0, 17.0, 8.7],
		[-43.0, -1.8, -86.0, 38.0, 13.0, 16.0, 9.1],
		[44.0, -1.8, -85.0, 37.0, 12.0, 16.0, 13.7]
	]
	for spec in mountain_specs:
		_mountain_ridge(ridges, "MountainRidge_Backdrop_%d" % int(spec[6] * 10.0), Vector3(spec[0], spec[1], spec[2]), spec[3], spec[4], spec[5], Color("#526f7d").lerp(Color("#405c6d"), 0.35), spec[6])
	# Low broken shoulders frame the valley without crossing the keep silhouette.
	_mountain_ridge(ridges, "MountainRidge_Front_Left", Vector3(-46.0, -1.5, -70.0), 30.0, 8.5, 13.0, Color("#607c75"), 15.2)
	_mountain_ridge(ridges, "MountainRidge_Front_Right", Vector3(43.0, -1.5, -69.0), 29.0, 8.0, 13.0, Color("#607c75"), 19.4)
	var fall_mat := _material(Color("#75c8dc"), 0.18)
	fall_mat.emission_enabled = true
	fall_mat.emission = Color("#397f9a")
	fall_mat.emission_energy_multiplier = 0.12
	for spec in [[-35.0, 4.5, -52.0], [30.0, 5.0, -54.0]]:
		var fall := MeshInstance3D.new()
		var mesh := BoxMesh.new()
		mesh.size = Vector3(0.36, spec[1], 0.10)
		fall.mesh = mesh
		fall.position = Vector3(spec[0], spec[1] * 0.5, spec[2])
		fall.material_override = fall_mat
		fall.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		ridges.add_child(fall)

func _build_sunset_disc() -> void:
	# A warm, emissive sun gives the valley a clear golden-hour focal point.
	var sun := MeshInstance3D.new()
	sun.name = "SunsetDisc"
	var mesh := SphereMesh.new()
	mesh.radius = 3.2
	mesh.height = 6.4
	mesh.radial_segments = 20
	mesh.rings = 10
	sun.mesh = mesh
	sun.position = Vector3(13.0, 16.5, -50.0)
	sun.scale = Vector3.ONE * 1.35
	var material := _emissive(Color("#ffbd55"), 0.82)
	sun.material_override = material
	add_child(sun)

func _build_sky_clouds() -> void:
	var clouds := Node3D.new()
	clouds.name = "SkyClouds"
	add_child(clouds)
	var cloud_specs := [
		[Vector3(-5.0, 21.0, -38.0), Vector3(5.0, 0.75, 1.8)],
		[Vector3(0.0, 21.25, -38.0), Vector3(3.2, 1.0, 2.0)],
		[Vector3(18.0, 23.0, -44.0), Vector3(5.8, 0.8, 2.0)],
		[Vector3(23.0, 23.2, -44.0), Vector3(3.6, 1.0, 2.2)],
		[Vector3(38.0, 20.5, -52.0), Vector3(5.0, 0.7, 1.8)]
	]
	for spec in cloud_specs:
		var base_position: Vector3 = spec[0]
		var base_size: Vector3 = spec[1]
		_box(clouds, base_position, base_size, Color("#ffe8d2"), 0.25)
		_box(clouds, base_position + Vector3(-base_size.x * 0.28, 0.32, 0.0), base_size * Vector3(0.52, 0.72, 0.9), Color("#fff0df"), 0.28)
		_box(clouds, base_position + Vector3(base_size.x * 0.24, 0.22, 0.05), base_size * Vector3(0.48, 0.62, 0.82), Color("#f4d9c0"), 0.3)

func _pyramid(parent: Node3D, position: Vector3, radius: float, height: float, color: Color) -> MeshInstance3D:
	var spire := MeshInstance3D.new()
	var mesh := CylinderMesh.new()
	mesh.top_radius = radius * 0.16
	mesh.bottom_radius = radius
	mesh.height = height
	mesh.radial_segments = 7
	mesh.rings = 1
	spire.mesh = mesh
	spire.position = position
	spire.rotation.y = PI * 0.25
	spire.material_override = _material(color, 0.62)
	parent.add_child(spire)
	return spire

func _make_ribbon(parent: Node3D, node_name: String, centers: PackedVector3Array, half_width: float, y_offset: float, material: Material) -> MeshInstance3D:
	# One continuous indexed surface: no box-to-box seams along the river bend.
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var indices := PackedInt32Array()
	for i in range(centers.size()):
		var previous := centers[maxi(i - 1, 0)]
		var following := centers[mini(i + 1, centers.size() - 1)]
		var tangent := (following - previous).normalized()
		var side := Vector3(tangent.z, 0.0, -tangent.x).normalized()
		var center := centers[i] + Vector3.UP * y_offset
		vertices.append(center - side * half_width)
		vertices.append(center + side * half_width)
		normals.append(Vector3.UP)
		normals.append(Vector3.UP)
		uvs.append(Vector2(0.0, float(i) / float(centers.size() - 1) * 8.0))
		uvs.append(Vector2(1.0, float(i) / float(centers.size() - 1) * 8.0))
	for i in range(centers.size() - 1):
		var a := i * 2
		var b := a + 1
		var c := a + 2
		var d := a + 3
		indices.append_array(PackedInt32Array([a, c, b, b, c, d]))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var instance := MeshInstance3D.new()
	instance.name = node_name
	instance.mesh = mesh
	instance.material_override = material
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(instance)
	return instance

func _build_river_and_bridge() -> void:
	# A sampled spline-like river ribbon follows a continuous meander through the panorama.
	var river_root := Node3D.new()
	river_root.name = "River"
	add_child(river_root)
	var water_mat := _material(Color("#216d91"), 0.28, 0.08)
	water_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	water_mat.emission_enabled = true
	water_mat.emission = Color("#1e526d")
	water_mat.emission_energy_multiplier = 0.035
	water_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	var bank_mat := _material(Color("#bba477"), 0.96)
	bank_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	var centers := PackedVector3Array()
	for sample in range(81):
		var z := -36.0 + float(sample) * 0.9
		var x := 3.5 + sin((z - 3.0) * 0.075) * 3.8
		centers.append(Vector3(x, _terrain_height(x, z) + 0.09, z))
	_make_ribbon(river_root, "ContinuousWaterSurface", centers, 3.25, 0.0, water_mat)
	# Continuous sandy shoulders are offset from the same centerline and follow its tangent.
	for side_sign in [-1.0, 1.0]:
		var bank_centers := PackedVector3Array()
		for i in range(centers.size()):
			var previous := centers[maxi(i - 1, 0)]
			var following := centers[mini(i + 1, centers.size() - 1)]
			var tangent := (following - previous).normalized()
			var side := Vector3(tangent.z, 0.0, -tangent.x).normalized()
			var bank_point: Vector3 = centers[i] + side * side_sign * 3.82
			bank_point.y = _terrain_height(bank_point.x, bank_point.z) + 0.035
			bank_centers.append(bank_point)
		_make_ribbon(river_root, "RiverBank_%s" % ("Left" if side_sign < 0.0 else "Right"), bank_centers, 0.62, 0.025, bank_mat)
	# Restrained highlights follow the bend without breaking the water silhouette.
	var glint_mat := _material(Color("#b7dce0"), 0.24, 0.12)
	for sample in range(12):
		var z := -29.0 + float(sample) * 5.0
		var x := 3.5 + sin((z - 3.0) * 0.075) * 3.8
		var glint_y := _terrain_height(x, z) + 0.12
		var glint := _box(river_root, Vector3(x - 0.6, glint_y, z), Vector3(1.7, 0.025, 0.07), Color("#b7dce0"))
		glint.material_override = glint_mat
		glint.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# Timber crossing remains above the continuous water ribbon.
	var bridge_ground := _terrain_height(3.5, 3.0)
	_box(river_root, Vector3(1.2, bridge_ground + 0.45, 3.0), Vector3(0.9, 0.18, 7.0), MAT_WOOD)
	_box(river_root, Vector3(5.8, bridge_ground + 0.45, 3.0), Vector3(0.9, 0.18, 7.0), MAT_WOOD)
	_box(river_root, Vector3(3.5, bridge_ground + 0.62, 3.0), Vector3(5.4, 0.16, 1.75), Color("#8b6241"))
	for xz in [[1.2, 0.5], [5.8, 0.5], [1.2, 5.5], [5.8, 5.5]]:
		_box(river_root, Vector3(xz[0], bridge_ground + 1.0, xz[1]), Vector3(0.12, 1.0, 0.12), MAT_WOOD)

func _build_settlement_architecture() -> void:
	# Replace the repeated placeholder huts and block-stack gatehouse with the
	# dedicated, original landmark kit. Keep the panorama composition stable.
	var architecture_script := load("res://scripts/landmark_architecture.gd")
	if architecture_script == null:
		push_error("Blockraft landmark architecture script failed to load")
		return
	var architecture := architecture_script.new() as Node3D
	architecture.name = "SettlementArchitecture"
	add_child(architecture)

func _build_village() -> void:
	var village := Node3D.new()
	village.name = "Village"
	village.position = Vector3(-1.5, 0.0, 0.5)
	village.scale = Vector3.ONE * 1.18
	add_child(village)
	for i in range(9):
		var hx := 8.0 + i * 2.5
		var hz := -2.0 - (i % 3) * 2.8
		_box(village, Vector3(hx, 0.8, hz), Vector3(2.2, 1.6, 2.0), MAT_WALL)
		_box(village, Vector3(hx, 1.9, hz), Vector3(2.6, 0.8, 2.4), MAT_ROOF)
		# Two sloped roof planes and a ridge cap replace the flat slab silhouette.
		var roof_left := _box(village, Vector3(hx - 0.62, 2.28, hz), Vector3(1.55, 0.16, 2.65), Color("#9a5039"))
		roof_left.rotation.z = deg_to_rad(-27.0)
		var roof_right := _box(village, Vector3(hx + 0.62, 2.28, hz), Vector3(1.55, 0.16, 2.65), Color("#b96a48"))
		roof_right.rotation.z = deg_to_rad(27.0)
		_box(village, Vector3(hx, 2.63, hz), Vector3(0.18, 0.14, 2.7), Color("#d18a5b"))
		_box(village, Vector3(hx, 1.85, hz + 1.12), Vector3(0.72, 0.88, 0.08), Color("#594333"))
		_box(village, Vector3(hx - 0.48, 1.45, hz + 1.12), Vector3(0.42, 0.42, 0.07), Color("#8bc5d0"), 0.3)
		_box(village, Vector3(hx + 0.48, 1.45, hz + 1.12), Vector3(0.42, 0.42, 0.07), Color("#8bc5d0"), 0.3)
		_box(village, Vector3(hx, 1.1, hz + 1.05), Vector3(0.5, 0.7, 0.1), MAT_WOOD)
		_box(village, Vector3(hx - 0.58, 1.05, hz + 0.15), Vector3(0.12, 0.62, 0.12), MAT_WOOD)
		_box(village, Vector3(hx + 0.58, 1.05, hz + 0.15), Vector3(0.12, 0.62, 0.12), MAT_WOOD)
		# Chimney cap and warm side lantern make each house readable at panorama scale.
		_box(village, Vector3(hx - 0.72, 2.55, hz - 0.55), Vector3(0.42, 0.95, 0.42), Color("#765344"))
		_box(village, Vector3(hx + 1.14, 1.35, hz + 0.98), Vector3(0.24, 0.34, 0.12), Color("#ffd28a"), 0.25)

func _build_village_details() -> void:
	var details := Node3D.new()
	details.name = "VillageDetails"
	add_child(details)
	_box(details, Vector3(19.0, 0.08, -8.0), Vector3(25.0, 0.12, 1.2), Color("#b89a70"))
	for i in range(8):
		var x := 8.5 + float(i) * 3.0
		_box(details, Vector3(x, 1.35, -6.3), Vector3(0.18, 0.72, 0.18), MAT_WOOD)
		_box(details, Vector3(x, 1.72, -6.3), Vector3(0.22, 0.10, 0.22), Color("#c99b62"))
		_box(details, Vector3(x, 1.10, -3.0), Vector3(0.42, 0.55, 0.08), Color("#f3c879"), 0.3)
	for i in range(4):
		var x := 11.0 + float(i) * 7.0
		_box(details, Vector3(x, 1.1, -12.0), Vector3(0.24, 2.2, 0.24), MAT_WOOD)
		_box(details, Vector3(x, 2.55, -12.0), Vector3(1.45, 1.35, 1.45), MAT_LEAF_DARK)
		_box(details, Vector3(x, 3.2, -12.0), Vector3(1.05, 0.85, 1.05), MAT_LEAF_LIGHT)
		_box(details, Vector3(x + 1.25, 1.3, -5.0), Vector3(0.08, 1.2, 0.08), MAT_WOOD)
		_box(details, Vector3(x + 1.25, 1.85, -5.0), Vector3(0.34, 0.24, 0.12), Color("#ffd58a"), 0.25)

func _spawn_menu_tree(parent: Node3D, position: Vector3, height: float, broadleaf: bool, phase: float) -> void:
	var ground_y := _terrain_height(position.x, position.z)
	var trunk := MeshInstance3D.new()
	var trunk_mesh := CylinderMesh.new()
	trunk_mesh.top_radius = 0.15 + height * 0.012
	trunk_mesh.bottom_radius = 0.27 + height * 0.014
	trunk_mesh.height = height * 0.68
	trunk_mesh.radial_segments = 7
	trunk_mesh.rings = 2
	trunk.mesh = trunk_mesh
	trunk.position = Vector3(position.x, ground_y + height * 0.34, position.z)
	trunk.rotation.z = sin(phase) * 0.035
	trunk.material_override = _material(Color("#62452f"), 0.96)
	parent.add_child(trunk)
	if broadleaf:
		var crown := MeshInstance3D.new()
		var crown_mesh := SphereMesh.new()
		crown_mesh.radius = height * 0.31
		crown_mesh.height = height * 0.72
		crown_mesh.radial_segments = 9
		crown_mesh.rings = 6
		crown.mesh = crown_mesh
		crown.position = Vector3(position.x, ground_y + height * 0.88, position.z)
		crown.scale = Vector3(1.0 + sin(phase) * 0.08, 0.86, 0.92)
		crown.material_override = _material(Color("#397b49") if int(phase * 100.0) % 2 == 0 else Color("#4c8950"), 0.96)
		parent.add_child(crown)
	else:
		for tier in range(4):
			var foliage := MeshInstance3D.new()
			var foliage_mesh := CylinderMesh.new()
			var tier_scale := 1.0 - float(tier) * 0.18
			foliage_mesh.top_radius = 0.035
			foliage_mesh.bottom_radius = height * 0.30 * tier_scale
			foliage_mesh.height = height * (0.40 - float(tier) * 0.035)
			foliage_mesh.radial_segments = 8
			foliage.mesh = foliage_mesh
			foliage.position = Vector3(position.x, ground_y + height * (0.58 + float(tier) * 0.20), position.z)
			foliage.rotation.y = phase + float(tier) * 0.24
			var leaf_colors := [Color("#174d39"), Color("#286747"), Color("#397b49"), Color("#5b9451")]
			foliage.material_override = _material(leaf_colors[tier], 0.96)
			parent.add_child(foliage)

func _build_forests() -> void:
	# Asymmetric woodland clusters frame the valley. Irregular spacing, mixed
	# tree heights and a broad central clearing preserve the river/settlement
	# silhouette instead of creating the previous regimented six-column wall.
	var forest := Node3D.new()
	forest.name = "Forests"
	add_child(forest)
	var trees := [
		[Vector3(-48.0, 0.0, -12.0), 7.8, false], [Vector3(-42.0, 0.0, -18.0), 6.2, true],
		[Vector3(-36.0, 0.0, -11.0), 8.4, false], [Vector3(-31.0, 0.0, -21.0), 6.8, false],
		[Vector3(-46.0, 0.0, -29.0), 9.1, false], [Vector3(-39.0, 0.0, -34.0), 7.0, true],
		[Vector3(-32.0, 0.0, -31.0), 8.6, false], [Vector3(-49.0, 0.0, -43.0), 7.2, false],
		[Vector3(-41.0, 0.0, -48.0), 9.4, false], [Vector3(-34.0, 0.0, -43.0), 6.4, true],
		[Vector3(-25.0, 0.0, -49.0), 7.5, false], [Vector3(-28.0, 0.0, -38.0), 6.1, false],
		[Vector3(34.0, 0.0, -13.0), 7.0, true], [Vector3(42.0, 0.0, -17.0), 9.0, false],
		[Vector3(50.0, 0.0, -12.0), 7.7, false], [Vector3(31.0, 0.0, -27.0), 8.5, false],
		[Vector3(39.0, 0.0, -31.0), 6.4, true], [Vector3(48.0, 0.0, -27.0), 9.6, false],
		[Vector3(55.0, 0.0, -37.0), 7.2, false], [Vector3(34.0, 0.0, -43.0), 6.8, false],
		[Vector3(43.0, 0.0, -48.0), 8.8, true], [Vector3(52.0, 0.0, -49.0), 7.5, false],
		[Vector3(-55.0, 0.0, -62.0), 8.6, false], [Vector3(-44.0, 0.0, -67.0), 7.1, true],
		[Vector3(-32.0, 0.0, -62.0), 9.2, false], [Vector3(33.0, 0.0, -64.0), 7.4, false],
		[Vector3(45.0, 0.0, -68.0), 9.0, false], [Vector3(56.0, 0.0, -61.0), 6.5, true]
	]
	for i in range(trees.size()):
		var spec: Array = trees[i]
		_spawn_menu_tree(forest, spec[0], float(spec[1]), bool(spec[2]), float(i) * 1.37)

func _build_floating_islands() -> void:
	var island := Node3D.new()
	island.name = "FloatingIsland"
	island.position = Vector3(22, 14, -18)
	add_child(island)
	_box(island, Vector3(0, 0, 0), Vector3(6, 1.5, 5), MAT_STONE)
	_box(island, Vector3(0, 1.0, 0), Vector3(5.5, 0.4, 4.5), MAT_GRASS)
	_box(island, Vector3(0, -1.5, 0), Vector3(3, 2, 2.5), MAT_STONE_LIGHT)
	var mid := Node3D.new()
	mid.name = "MidFloatingIsland"
	mid.position = Vector3(28, 18, -28)
	add_child(mid)
	_box(mid, Vector3(0, 0, 0), Vector3(4, 1.2, 3.5), MAT_STONE)
	_box(mid, Vector3(0, 0.8, 0), Vector3(3.5, 0.3, 3), MAT_GRASS)
	var far := Node3D.new()
	far.name = "FarFloatingIsland"
	far.position = Vector3(18, 22, -32)
	add_child(far)
	_box(far, Vector3(0, 0, 0), Vector3(3, 1, 2.5), MAT_STONE)
	_box(far, Vector3(0, 0.7, 0), Vector3(2.5, 0.25, 2), MAT_GRASS)

func _build_gatehouse_castle() -> void:
	var root := Node3D.new()
	root.name = "GatehouseCastle"
	root.position = Vector3(30.0, 0.2, -18.0)
	root.scale = Vector3(1.12, 1.12, 1.12)
	add_child(root)
	var stone := MAT_STONE_CASTLE
	var light := Color("#a8b4ae")
	var dark := Color("#4a5550")
	var roof := MAT_ROOF
	var glow := Color("#ffd98a")
	# Two visible heraldic banners add a focal point to the front towers.
	for side_x in [-4.8, 4.8]:
		_box(root, Vector3(side_x, 10.8, 4.8), Vector3(0.12, 2.6, 0.12), Color("#5c4430"))
		_box(root, Vector3(side_x + 0.52, 10.45, 4.8), Vector3(0.95, 1.25, 0.08), Color("#a83e35"))
		_box(root, Vector3(side_x + 0.52, 10.45, 4.74), Vector3(0.22, 0.82, 0.06), Color("#e8c46f"))
	_box(root, Vector3(0, 1.5, -2), Vector3(16, 3.2, 12), MAT_STONE)
	_box(root, Vector3(0, 3.2, -2), Vector3(14, 0.5, 10), MAT_GRASS)
	_box(root, Vector3(0, 5.0, 3.5), Vector3(12, 3.5, 1.4), stone)
	_box(root, Vector3(-6.2, 5.0, -1), Vector3(1.4, 3.5, 10), stone)
	_box(root, Vector3(6.2, 5.0, -1), Vector3(1.4, 3.5, 10), stone)
	for i in range(9):
		_box(root, Vector3(-5.0 + float(i) * 1.25, 7.0, 4.0), Vector3(0.55, 0.7, 0.5), light)
	_box(root, Vector3(0, 4.2, 4.2), Vector3(2.8, 2.6, 0.5), dark)
	# Deep-set gate frame, layered arch voussoirs and stone pilasters give the
	# entrance a readable architectural silhouette instead of a flat cut-out.
	for side_x in [-1.75, 1.75]:
		_box(root, Vector3(side_x, 4.25, 4.58), Vector3(0.42, 3.15, 0.34), light)
		_box(root, Vector3(side_x * 1.10, 5.9, 4.58), Vector3(0.62, 0.30, 0.42), Color("#c0c6bb"))
	for arch_i in range(7):
		var arch_x := -1.55 + float(arch_i) * 0.52
		_box(root, Vector3(arch_x, 5.58, 4.58), Vector3(0.42, 0.34, 0.34), light)
	for side_x in [-6.5, 6.5]:
		# Vertical corner quoins and narrow arrow slits break up tower mass.
		for level in range(5):
			_box(root, Vector3(side_x + (0.82 if side_x < 0.0 else -0.82), 3.8 + float(level) * 1.25, 4.02), Vector3(0.34, 0.88, 0.16), Color("#b2b9af"))
		_box(root, Vector3(side_x, 8.1, 4.52), Vector3(0.32, 1.05, 0.14), Color("#263a45"))
		_box(root, Vector3(side_x, 8.65, 4.60), Vector3(0.46, 0.12, 0.12), Color("#d7c8a0"))
	for i in range(6):
		_box(root, Vector3(-1.0 + float(i) * 0.4, 4.3, 4.35), Vector3(0.1, 2.2, 0.08), Color("#2a2a2a"))
	for side_x in [-6.5, 6.5]:
		for side_z in [3.0, -5.0]:
			_box(root, Vector3(side_x, 6.5, side_z), Vector3(2.8, 7.0, 2.8), stone)
			_box(root, Vector3(side_x, 10.2, side_z), Vector3(3.2, 0.4, 3.2), roof)
			_box(root, Vector3(side_x, 10.7, side_z), Vector3(2.0, 0.8, 2.0), roof.darkened(0.1))
			_pyramid(root, Vector3(side_x, 12.0, side_z), 1.75, 2.8, Color("#75443a"))
			_box(root, Vector3(side_x, 13.55, side_z), Vector3(0.18, 0.85, 0.18), Color("#f2cf83"), 0.28)
			_box(root, Vector3(side_x, 11.3, side_z), Vector3(0.3, 0.7, 0.3), Color("#f6d78c"), 0.25)
			_box(root, Vector3(side_x + (0.1 if side_x > 0 else -0.1), 5.5, side_z + (1.45 if side_z > 0 else -1.45)), Vector3(0.5, 0.7, 0.12), glow, 0.3)
			_box(root, Vector3(side_x + (0.1 if side_x > 0 else -0.1), 7.5, side_z + (1.45 if side_z > 0 else -1.45)), Vector3(0.5, 0.7, 0.12), glow, 0.3)
	_box(root, Vector3(0, 7.0, -2.5), Vector3(6.5, 8.0, 5.5), stone)
	_box(root, Vector3(0, 11.5, -2.5), Vector3(7.2, 0.45, 6.2), roof)
	_box(root, Vector3(0, 13.0, -2.5), Vector3(3.0, 3.5, 3.0), light)
	_box(root, Vector3(0, 15.0, -2.5), Vector3(3.6, 0.4, 3.6), roof)
	_box(root, Vector3(0, 15.5, -2.5), Vector3(1.8, 0.9, 1.8), roof.darkened(0.12))
	_box(root, Vector3(0, 16.2, -2.5), Vector3(0.25, 0.8, 0.25), Color("#f6d78c"), 0.25)
	_pyramid(root, Vector3(0, 18.2, -2.5), 2.1, 4.2, Color("#6f3e35"))
	_box(root, Vector3(0, 20.45, -2.5), Vector3(0.16, 0.9, 0.16), Color("#f4d68e"), 0.25)
	for side_x in [-6.5, 6.5]:
		for crenel in range(5):
			_box(root, Vector3(side_x, 9.0, -4.5 + float(crenel) * 1.75), Vector3(0.62, 0.72, 0.62), light)
		_box(root, Vector3(side_x, 7.2, 4.45), Vector3(0.20, 1.8, 0.18), dark)
	for win_x in [-3.8, -2.5, 2.5, 3.8]:
		_box(root, Vector3(win_x, 8.8, 0.34), Vector3(0.48, 0.95, 0.12), Color("#253744"))
		_box(root, Vector3(win_x, 9.3, 0.42), Vector3(0.58, 0.12, 0.14), light)
	for level in range(4):
		_box(root, Vector3(0, 4.5 + float(level) * 1.7, 0.3), Vector3(0.55, 0.75, 0.12), glow, 0.35)
		_box(root, Vector3(-1.8, 4.5 + float(level) * 1.7, 0.3), Vector3(0.4, 0.6, 0.12), glow, 0.35)
		_box(root, Vector3(1.8, 4.5 + float(level) * 1.7, 0.3), Vector3(0.4, 0.6, 0.12), glow, 0.35)
	# Layered facade courses, lit arrow windows and roof-edge stonework
	# break up the broad wall planes at the new right-of-centre composition.
	for course in range(5):
		var y := 3.7 + float(course) * 1.45
		_box(root, Vector3(0, y, 4.28), Vector3(10.8, 0.12, 0.18), Color("#b8c0b4"))
	for window_x in [-4.8, -3.2, 3.2, 4.8]:
		_box(root, Vector3(window_x, 6.5, 4.38), Vector3(0.52, 1.05, 0.12), Color("#263b48"))
		_box(root, Vector3(window_x, 6.5, 4.46), Vector3(0.22, 0.78, 0.04), Color("#f4c56f"), 0.3)
		_box(root, Vector3(window_x, 7.08, 4.50), Vector3(0.72, 0.12, 0.14), light)
	for side_x in [-8.0, 8.0]:
		for level in range(3):
			_box(root, Vector3(side_x, 2.9 + float(level) * 1.4, 3.75), Vector3(0.52, 0.62, 0.36), Color("#c2c8bc"))
	_box(root, Vector3(0, 3.6, 7.5), Vector3(2.2, 0.35, 6.0), MAT_WOOD)
	for xz in [[-1.0, 6.0], [1.0, 6.0], [-1.0, 9.0], [1.0, 9.0]]:
		_box(root, Vector3(xz[0], 4.2, xz[1]), Vector3(0.15, 1.2, 0.15), MAT_WOOD)
	var fall := MeshInstance3D.new()
	var fm := BoxMesh.new()
	fm.size = Vector3(1.4, 7.0, 0.5)
	fall.mesh = fm
	fall.position = Vector3(9.5, 4.0, 1.0)
	var fmat := _material(Color(0.45, 0.78, 0.92, 0.5), 0.08)
	fmat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	fall.material_override = fmat
	root.add_child(fall)
	var pool := MeshInstance3D.new()
	var pm := BoxMesh.new()
	pm.size = Vector3(3.5, 0.25, 3.0)
	pool.mesh = pm
	pool.position = Vector3(9.5, 0.5, 3.5)
	pool.material_override = fmat
	root.add_child(pool)

func _build_landmark_details() -> void:
	var details := Node3D.new()
	details.name = "Details"
	add_child(details)
	_box(details, Vector3(12, 0.3, 5), Vector3(1, 0.6, 1), MAT_STONE)
	_box(details, Vector3(-5, 0.4, 8), Vector3(1.5, 0.8, 1.2), MAT_DIRT)

func _build_castle_surface_details() -> void:
	# Layered masonry, slit windows, banners and warm sconces break up the
	# oversized flat wall planes and give the gatehouse a readable focal face.
	var castle := get_node_or_null("GatehouseCastle") as Node3D
	if castle == null:
		return
	var mortar := Color("#59645f")
	var stone_a := Color("#a4aaa0")
	var stone_b := Color("#737f7b")
	var banner := Color("#b84f3c")
	for row in range(5):
		var y := 4.0 + float(row) * 1.15
		for col in range(8):
			var x := -5.1 + float(col) * 1.45 + (0.35 if row % 2 == 1 else 0.0)
			if absf(x) < 1.5 and y < 6.0:
				continue
			_box(castle, Vector3(x, y, 4.28), Vector3(1.25, 0.055, 0.045), mortar)
			if row % 2 == 0:
				_box(castle, Vector3(x + 0.55, y + 0.35, 4.30), Vector3(0.055, 0.55, 0.055), stone_b)
		for side_x in [-6.5, 6.5]:
			_box(castle, Vector3(side_x, 8.7, 4.52), Vector3(0.12, 2.1, 0.12), MAT_WOOD)
			_box(castle, Vector3(side_x + (0.62 if side_x < 0.0 else -0.62), 8.55, 4.52), Vector3(1.15, 1.35, 0.10), banner)
			_box(castle, Vector3(side_x + (0.62 if side_x < 0.0 else -0.62), 7.82, 4.58), Vector3(0.72, 0.12, 0.06), Color("#e7c77c"))
	for side_x in [-4.8, 4.8]:
		_box(castle, Vector3(side_x, 5.6, 4.55), Vector3(0.22, 0.5, 0.16), Color("#f3bd68"), 0.25)
		_box(castle, Vector3(side_x, 5.6, 4.64), Vector3(0.42, 0.18, 0.12), Color("#ffd98a"), 0.22)


func _build_protagonist() -> void:
	# Larger, layered hero silhouette based on the approved Blockraft character:
	# teal tunic, blue trousers, backpack, face, boots and diamond pickaxe.
	var hero := Node3D.new()
	hero.name = "Protagonist"
	hero.position = Vector3(-9.0, _terrain_height(-9.0, 13.0) - 0.20, 13.0)
	hero.rotation_degrees = Vector3(0, 135, 0)
	hero.scale = Vector3(1.28, 1.28, 1.28)
	add_child(hero)
	var skin := Color("#e9b58b")
	var hair := Color("#75401f")
	var teal := Color("#08b7ad")
	var blue := Color("#0756a7")
	var boot := Color("#343b43")
	# Legs and boots are separated to keep the full character readable at menu scale.
	for side in [-1.0, 1.0]:
		_box(hero, Vector3(side * 0.23, 0.88, 0.0), Vector3(0.37, 0.76, 0.43), blue)
		_box(hero, Vector3(side * 0.23, 0.38, 0.08), Vector3(0.40, 0.25, 0.53), boot)
		_box(hero, Vector3(side * 0.23, 0.245, 0.10), Vector3(0.42, 0.06, 0.55), Color("#1f252c"))
		_box(hero, Vector3(side * 0.59, 2.16, 0.0), Vector3(0.30, 0.65, 0.46), teal)
		_box(hero, Vector3(side * 0.60, 1.68, 0.02), Vector3(0.24, 0.48, 0.30), skin)
	_box(hero, Vector3(0.0, 2.05, 0.0), Vector3(0.92, 1.05, 0.48), teal)
	_box(hero, Vector3(0.0, 1.53, 0.0), Vector3(0.94, 0.12, 0.50), Color("#174f9a"))
	_box(hero, Vector3(0.0, 2.92, 0.0), Vector3(0.78, 0.78, 0.68), skin)
	_box(hero, Vector3(0.0, 3.32, -0.01), Vector3(0.84, 0.25, 0.74), hair)
	_box(hero, Vector3(0.0, 2.98, -0.31), Vector3(0.82, 0.58, 0.16), hair)
	_box(hero, Vector3(0.0, 3.18, 0.355), Vector3(0.78, 0.16, 0.08), hair)
	for eye_x in [-0.18, 0.18]:
		_box(hero, Vector3(eye_x, 2.99, 0.353), Vector3(0.105, 0.12, 0.045), Color("#f8f5e9"))
		_box(hero, Vector3(eye_x, 2.99, 0.382), Vector3(0.052, 0.08, 0.025), Color("#25344a"))
	_box(hero, Vector3(0.0, 2.84, 0.39), Vector3(0.12, 0.13, 0.08), Color("#d99a72"))
	# Backpack with lid, side pockets and straps.
	_box(hero, Vector3(0.0, 2.06, -0.36), Vector3(0.62, 0.78, 0.30), MAT_BROWN_PACK)
	_box(hero, Vector3(0.0, 2.43, -0.38), Vector3(0.67, 0.16, 0.34), Color("#b8783d"))
	_box(hero, Vector3(0.0, 1.91, -0.54), Vector3(0.36, 0.29, 0.12), Color("#6c3d25"))
	_box(hero, Vector3(0.0, 2.29, -0.565), Vector3(0.16, 0.09, 0.035), Color("#d9b35f"), 0.4)
	for pocket_x in [-0.34, 0.34]:
		_box(hero, Vector3(pocket_x, 1.98, -0.34), Vector3(0.14, 0.32, 0.26), Color("#754426"))
	for strap_x in [-0.29, 0.29]:
		_box(hero, Vector3(strap_x, 2.12, 0.25), Vector3(0.09, 0.72, 0.06), Color("#8a542e"))
	# Diamond pickaxe held to the hero's right.
	var pick := Node3D.new()
	pick.name = "DiamondPickaxe"
	pick.position = Vector3(0.88, 1.68, 0.12)
	pick.rotation_degrees.z = -18.0
	hero.add_child(pick)
	_box(pick, Vector3(0.0, -0.18, 0.0), Vector3(0.13, 1.02, 0.14), MAT_WOOD)
	_box(pick, Vector3(0.0, 0.12, 0.01), Vector3(0.15, 0.12, 0.16), Color("#d1a05a"))
	_box(pick, Vector3(-0.28, 0.43, 0.0), Vector3(0.48, 0.18, 0.20), MAT_DIAMOND, 0.25)
	_box(pick, Vector3(0.28, 0.43, 0.0), Vector3(0.48, 0.18, 0.20), MAT_DIAMOND, 0.25)
	_box(pick, Vector3(-0.49, 0.32, 0.0), Vector3(0.14, 0.22, 0.20), Color("#76f5ee"), 0.22)
	_box(pick, Vector3(0.49, 0.32, 0.0), Vector3(0.14, 0.22, 0.20), Color("#76f5ee"), 0.22)
