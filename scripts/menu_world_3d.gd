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
	_build_sky_dome()
	_setup_lighting()
	_setup_camera()
	_build_landscape()
	_build_terrain_art_pass()
	# Use the connected alpine ridges as the sole mountain skyline; the old
	# repeated cone layer made the panorama look like a row of identical peaks.
	_build_mountain_ridge_art_pass()
	_build_sunset_disc()
	_build_sky_clouds()
	_build_river_and_bridge()
	_build_floating_islands()
	_build_village_architecture()
	_build_forests()
	# Keep the PR #8 great-keep and four-tower castle assembly; the new village
	# architecture module replaces only the domestic quarter and civic spaces.
	_build_castle_replacement()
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
	sky_material.sky_top_color = Color("#245f9d")
	sky_material.sky_horizon_color = Color("#f2a66a")
	sky_material.ground_bottom_color = Color("#172b2d")
	sky_material.ground_horizon_color = Color("#b77f58")
	sky_material.sky_energy_multiplier = 1.2
	sky_material.sky_curve = 0.05
	sky_material.sun_angle_max = 22.0
	sky.sky_material = sky_material
	environment.sky = sky
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = Color("#8da8bf")
	environment.ambient_light_energy = 0.30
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
	fill.light_energy = 0.20
	add_child(fill)

func _setup_camera() -> void:
	var camera := Camera3D.new()
	camera.name = "MenuWorldCamera"
	# Pull the panorama camera back and above the near forest canopy. This
	# keeps the protagonist in the left foreground while revealing the river,
	# village, gatehouse and softened mountain ridges behind the menu UI.
	camera.position = Vector3(-17.0, 8.5, 29.0)
	camera.rotation_degrees = Vector3(-15.0, -34.0, 0.0)
	camera.fov = 55.0
	camera.near = 0.1
	camera.far = 200.0
	camera.current = true
	add_child(camera)

func _build_landscape() -> void:
	# Deep backing terrain prevents the enlarged rolling landscape from exposing
	# a hard square edge at the far camera frustum.
	var ground := Node3D.new()
	ground.name = "Landscape"
	add_child(ground)
	_box(ground, Vector3(0.0, -8.0, 0.0), Vector3(180.0, 1.0, 180.0), MAT_GRASS)

func _menu_terrain_height(x: float, z: float) -> float:
	var rolling := sin(x * 0.043 + z * 0.018) * 1.05
	rolling += cos(z * 0.052 - x * 0.021) * 1.90
	rolling += sin((x + z) * 0.031) * 1.20
	var settlement_distance := maxf(absf(x - 17.0) / 24.0, absf(z + 18.0) / 29.0)
	var relief_weight := 0.28 + 0.72 * smoothstep(0.22, 0.88, settlement_distance)
	rolling *= relief_weight
	var valley_cut := exp(-pow((x - 2.0) / 15.0, 2.0)) * 0.75
	var river_center_x := 3.5 + sin((z - 3.0) * 0.075) * 3.8
	var river_distance := absf(x - river_center_x)
	var river_channel := (1.0 - smoothstep(3.1, 5.5, river_distance)) * 0.85
	var height := rolling - valley_cut - river_channel - 0.35
	var market_offset := Vector2(x, z) - Vector2(17.82, 12.15)
	if absf(market_offset.x) <= 8.0 and absf(market_offset.y) <= 5.8:
		return 0.055
	var lane_start := Vector2(17.82, 17.67)
	var lane_end := Vector2(30.93, -11.03)
	var lane_delta := lane_end - lane_start
	var lane_t := clampf((Vector2(x, z) - lane_start).dot(lane_delta) / lane_delta.length_squared(), 0.0, 1.0)
	if Vector2(x, z).distance_to(lane_start + lane_delta * lane_t) <= 2.7:
		return 0.055
	# The menu hero stands on a broad natural bench instead of a raised plinth.
	var hero_offset := Vector2((x + 9.0) / 3.2, (z - 13.0) / 3.0)
	if hero_offset.length_squared() <= 1.0:
		return 0.055
	return height


func _build_village_architecture() -> void:
	var architecture_script := load("res://scripts/village_architecture.gd")
	if architecture_script == null:
		push_error("Blockraft village architecture script failed to load")
		return
	var architecture := architecture_script.new() as Node3D
	architecture.name = "VillageArchitecture"
	add_child(architecture)


func _build_terrain_art_pass() -> void:
	# A broad vertex-coloured landscape shares its analytic height field with
	# the settlement roots, house foundations, market and connecting lanes.
	var terrain := MeshInstance3D.new()
	terrain.name = "TerrainArtPass"
	var vertices := PackedVector3Array()
	var colors := PackedColorArray()
	var indices := PackedInt32Array()
	const GRID := 96
	const EXTENT := 60.0
	for z_index in range(GRID + 1):
		for x_index in range(GRID + 1):
			var px := -EXTENT + float(x_index) * (EXTENT * 2.0 / float(GRID))
			var pz := -EXTENT + float(z_index) * (EXTENT * 2.0 / float(GRID))
			var terrain_y := _menu_terrain_height(px, pz)
			var height_x := _menu_terrain_height(px + 0.22, pz) - _menu_terrain_height(px - 0.22, pz)
			var height_z := _menu_terrain_height(px, pz + 0.22) - _menu_terrain_height(px, pz - 0.22)
			var normal := Vector3(-height_x, 0.44, -height_z).normalized()
			var slope_light := 0.84 + 0.16 * maxf(0.0, normal.dot(Vector3(-0.35, 0.86, 0.36).normalized()))
			var noise := sin(px * 0.19 + pz * 0.11) * 0.5 + cos(pz * 0.23 - px * 0.07) * 0.35
			var elevation := smoothstep(-0.8, 3.8, terrain_y)
			var grass := Color("#244d31").lerp(Color("#6f9c4d"), clampf(0.36 + noise * 0.33 + elevation * 0.22, 0.0, 1.0))
			var exposed_soil := Color("#9c8661")
			grass = grass.lerp(exposed_soil, clampf((normal.y * -0.6 + 0.65) * 0.18, 0.0, 0.24))
			grass *= Color(slope_light, slope_light, slope_light, 1.0)
			if absf(px - (3.5 + sin((pz - 3.0) * 0.075) * 3.8)) < 5.2:
				grass = grass.lerp(Color("#a58c61"), 0.22)
			vertices.append(Vector3(px, terrain_y, pz))
			colors.append(grass)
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
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	terrain.mesh = mesh
	var material := StandardMaterial3D.new()
	material.vertex_color_use_as_albedo = true
	material.roughness = 1.0
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	terrain.material_override = material
	terrain.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(terrain)

	# A narrow segmented footpath connects the hero-side meadow to the market.
	var path := Node3D.new()
	path.name = "VillageFootpath"
	path.position = Vector3(13.0, 0.18, -3.5)
	path.rotation.y = deg_to_rad(-8.0)
	add_child(path)
	for i in range(13):
		var local_z := float(i) * 1.25
		var width := 1.35 + sin(float(i) * 0.55) * 0.18
		_box(path, Vector3(sin(float(i) * 0.22) * 0.42, 0.0, local_z), Vector3(width, 0.10, 1.05), Color("#a98a62") if i % 3 else Color("#c1a477"))
		if i % 2 == 0:
			_box(path, Vector3(-0.9 + sin(float(i)) * 0.2, 0.04, local_z + 0.28), Vector3(0.24, 0.12, 0.30), Color("#8a8a78"))

	# Low, faceted rock groups soften the meadow-to-ridge transition.
	for i in range(24):
		var x := -49.0 + float((i * 19) % 96)
		var z := -30.0 + float((i * 13) % 63)
		if Vector2(x + 9.0, z - 13.0).length() < 4.0:
			continue
		var rock := MeshInstance3D.new()
		var rock_mesh := SphereMesh.new()
		rock_mesh.radius = 0.5
		rock_mesh.height = 0.72
		rock_mesh.radial_segments = 8
		rock_mesh.rings = 5
		rock.mesh = rock_mesh
		rock.position = Vector3(x, _menu_terrain_height(x, z) + 0.18, z)
		rock.scale = Vector3(0.55 + float(i % 3) * 0.16, 0.55, 0.7 + float(i % 2) * 0.18)
		rock.material_override = _material(Color("#68736c") if i % 2 == 0 else Color("#817e70"), 0.96)
		rock.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(rock)

func _build_horizon_layers() -> void:
	# Keep the horizon low and broken: the old continuous block wall hid the
	# ridgelines and read as an inaccessible cliff across the whole panorama.
	var far := Node3D.new()
	far.name = "Horizon"
	add_child(far)
	var foothill_colors := [Color("#486858"), Color("#587663"), Color("#6b8064")]
	for i in range(9):
		var x := -42.0 + float(i) * 10.5
		var depth := -38.0 - float(i % 3) * 3.0
		var height := 5.0 + float((i * 5) % 4) * 1.35
		_box(far, Vector3(x, height * 0.34, depth), Vector3(12.0, height * 0.68, 9.0), foothill_colors[i % foothill_colors.size()])
		_pyramid(far, Vector3(x, height * 0.72, depth - 0.2), 6.8, height * 0.72, foothill_colors[(i + 1) % foothill_colors.size()])
	# A low valley saddle leaves a visible gap between the foothills and the
	# taller snow ridges behind them.
	_box(far, Vector3(0.0, 1.4, -34.0), Vector3(34.0, 2.8, 5.0), Color("#527454"))


func _build_mountain_backdrop() -> void:
	# Layered faceted peaks replace the old continuous rectangular cliff wall.
	# Each ridge has a sloped silhouette, visible valley gaps and a separate
	# snow crown so the castle sits in a mountain landscape rather than a box canyon.
	var ridges := Node3D.new()
	ridges.name = "MountainBackdrop"
	add_child(ridges)
	var rock_colors := [Color("#405c6d"), Color("#526f7d"), Color("#607c86"), Color("#718c91")]
	for i in range(9):
		var x := -43.0 + float(i) * 10.5
		var peak := 12.0 + float((i * 7) % 6) * 2.1
		var radius := 7.5 + float(i % 3) * 1.6
		var depth := -57.0 - float(i % 3) * 7.0
		var rock: Color = rock_colors[i % rock_colors.size()]
		_pyramid(ridges, Vector3(x, peak * 0.50, depth), radius, peak, rock)
		# Offset secondary shoulders create irregular mountain profiles.
		if i % 2 == 0:
			_pyramid(ridges, Vector3(x - radius * 0.72, peak * 0.30, depth + 2.0), radius * 0.66, peak * 0.60, rock.lightened(0.10))
		if i % 3 != 1:
			_pyramid(ridges, Vector3(x + radius * 0.62, peak * 0.27, depth + 1.0), radius * 0.58, peak * 0.54, rock.darkened(0.10))
		# Small snow facets sit only on the tallest rear peaks.
		if i % 2 == 0:
			_pyramid(ridges, Vector3(x, peak * 0.88, depth - 0.3), radius * 0.34, peak * 0.34, Color("#d8e1df"))
	# Lower green foothills retain a broad valley floor and do not form a wall.
	for i in range(7):
		var x := -36.0 + float(i) * 12.0
		var height := 4.5 + float((i * 3) % 4) * 1.0
		_pyramid(ridges, Vector3(x, height * 0.5, -34.0 - float(i % 2) * 3.0), 10.0, height, Color("#496b55").lightened(float(i % 3) * 0.035))
	# Narrow waterfalls descend through two visible mountain gaps.
	var fall_mat := _material(Color("#75c8dc"), 0.18)
	fall_mat.emission_enabled = true
	fall_mat.emission = Color("#397f9a")
	fall_mat.emission_energy_multiplier = 0.12
	for spec in [[-19.0, 5.0, -30.0], [20.0, 6.0, -31.0]]:
		var fall := MeshInstance3D.new()
		var mesh := BoxMesh.new()
		mesh.size = Vector3(0.55, spec[1], 0.16)
		fall.mesh = mesh
		fall.position = Vector3(spec[0], spec[1] * 0.5, spec[2])
		fall.material_override = fall_mat
		ridges.add_child(fall)


func _build_mountain_ridge_art_pass() -> void:
	# Connected alpine ridgelines create a continuous skyline behind the older
	# peak silhouettes. Height samples form several asymmetric summits and
	# saddles; vertex colours separate forest foothills, exposed rock and snow.
	var root := Node3D.new()
	root.name = "ConnectedMountainRidges"
	add_child(root)
	var ridge_specs := [
		{"z": -50.0, "base": 1.5, "height": 19.0, "phase": 0.0, "color": Color("#536c79")},
		{"z": -59.0, "base": 0.0, "height": 24.0, "phase": 2.2, "color": Color("#405a6b")},
		{"z": -68.0, "base": -0.8, "height": 27.0, "phase": 4.1, "color": Color("#617782")}
	]
	for ridge_index in range(ridge_specs.size()):
		var spec: Dictionary = ridge_specs[ridge_index]
		var vertices := PackedVector3Array()
		var colors := PackedColorArray()
		var indices := PackedInt32Array()
		const SEGMENTS := 64
		const DEPTH_ROWS := 5
		for row in range(DEPTH_ROWS):
			var depth_t := float(row) / float(DEPTH_ROWS - 1)
			for segment in range(SEGMENTS + 1):
				var t := float(segment) / float(SEGMENTS)
				var x := -52.0 + t * 104.0
				var envelope := 0.50 + 0.50 * sin(PI * t)
				var peaks := 0.0
				for peak_spec in [[-0.78, 0.78, 0.13], [-0.48, 0.54, 0.10], [-0.12, 1.0, 0.12], [0.22, 0.68, 0.09], [0.57, 0.92, 0.12], [0.84, 0.48, 0.08]]:
					var distance := (t - float(peak_spec[0])) / float(peak_spec[2])
					peaks = maxf(peaks, float(peak_spec[1]) * exp(-distance * distance * 0.5))
				var serration := (sin(t * 93.0 + float(spec["phase"])) * 0.035 + sin(t * 171.0 + float(spec["phase"]) * 1.7) * 0.018) * envelope
				var height := float(spec["base"]) + float(spec["height"]) * (peaks * envelope + serration)
				var z := float(spec["z"]) - depth_t * (5.0 + ridge_index * 1.5)
				var side_drop := absf(depth_t - 0.5) * 0.22
				vertices.append(Vector3(x, height - side_drop, z))
				var rock: Color = spec["color"]
				var facet := 0.5 + 0.5 * sin(t * 137.0 + depth_t * 8.0 + ridge_index)
				var color := rock.lerp(Color("#89969a"), facet * 0.24)
				if height > 15.0 + ridge_index * 1.3:
					color = color.lerp(Color("#e1e8e4"), clampf((height - 15.0 - ridge_index * 1.3) / 8.0, 0.0, 0.92))
				elif height < 6.0:
					color = color.lerp(Color("#42664f"), 0.72)
				colors.append(color)
		for row in range(DEPTH_ROWS - 1):
			for segment in range(SEGMENTS):
				var a := row * (SEGMENTS + 1) + segment
				var b := a + 1
				var d := a + SEGMENTS + 1
				var e := d + 1
				indices.append_array(PackedInt32Array([a, b, d, b, e, d]))
		var normals := PackedVector3Array()
		normals.resize(vertices.size())
		for index_offset in range(0, indices.size(), 3):
			var ia := indices[index_offset]
			var ib := indices[index_offset + 1]
			var ic := indices[index_offset + 2]
			var face_normal := (vertices[ib] - vertices[ia]).cross(vertices[ic] - vertices[ia])
			normals[ia] += face_normal
			normals[ib] += face_normal
			normals[ic] += face_normal
		for normal_index in range(normals.size()):
			normals[normal_index] = normals[normal_index].normalized()
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = vertices
		arrays[Mesh.ARRAY_NORMAL] = normals
		arrays[Mesh.ARRAY_COLOR] = colors
		arrays[Mesh.ARRAY_INDEX] = indices
		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		var ridge := MeshInstance3D.new()
		ridge.name = "ConnectedAlpineRidge_%d" % ridge_index
		ridge.mesh = mesh
		var material := StandardMaterial3D.new()
		material.vertex_color_use_as_albedo = true
		material.roughness = 0.98
		material.cull_mode = BaseMaterial3D.CULL_DISABLED
		ridge.material_override = material
		ridge.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		root.add_child(ridge)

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
	var cloud_material := _material(Color("#fff0e2"), 0.96)
	var lobe_offsets := [-0.30, 0.0, 0.28, -0.12, 0.18]
	var lobe_widths := [0.34, 0.42, 0.32, 0.26, 0.24]
	var lobe_heights := [0.70, 0.92, 0.72, 0.62, 0.60]
	for spec in cloud_specs:
		var base_position: Vector3 = spec[0]
		var base_size: Vector3 = spec[1]
		for lobe_index in range(lobe_offsets.size()):
			var puff := MeshInstance3D.new()
			var sphere := SphereMesh.new()
			sphere.radius = 1.0
			sphere.height = 2.0
			sphere.radial_segments = 16
			sphere.rings = 10
			puff.mesh = sphere
			puff.position = base_position + Vector3(base_size.x * lobe_offsets[lobe_index], base_size.y * (0.10 if lobe_index == 1 else 0.0), 0.0)
			puff.scale = Vector3(base_size.x * lobe_widths[lobe_index], base_size.y * lobe_heights[lobe_index], base_size.z * 0.48)
			puff.material_override = cloud_material
			puff.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			clouds.add_child(puff)

func _pyramid(parent: Node3D, position: Vector3, radius: float, height: float, color: Color) -> MeshInstance3D:
	# Faceted multi-ring mountain mesh: broad shoulders, broken ridge lines and
	# irregular rock facets replace the old straight-sided cone silhouette.
	var spire := MeshInstance3D.new()
	spire.name = "FacetedLandform"
	var surface := SurfaceTool.new()
	surface.begin(Mesh.PRIMITIVE_TRIANGLES)
	const SEGMENTS := 18
	var ring_radii := [1.0, 0.84, 0.62, 0.39, 0.17]
	var ring_heights := [0.0, 0.20, 0.46, 0.73, 1.0]
	for ring in range(ring_radii.size() - 1):
		for segment in range(SEGMENTS):
			var angle_a := TAU * float(segment) / float(SEGMENTS)
			var angle_b := TAU * float(segment + 1) / float(SEGMENTS)
			var jitter_a := 1.0 + sin(float(segment) * 4.13 + position.x * 0.17) * 0.055
			var jitter_b := 1.0 + sin(float(segment + 1) * 4.13 + position.x * 0.17) * 0.055
			var lower_a := Vector3(cos(angle_a) * radius * ring_radii[ring] * jitter_a, height * ring_heights[ring], sin(angle_a) * radius * ring_radii[ring] * jitter_a)
			var lower_b := Vector3(cos(angle_b) * radius * ring_radii[ring] * jitter_b, height * ring_heights[ring], sin(angle_b) * radius * ring_radii[ring] * jitter_b)
			var upper_a := Vector3(cos(angle_a) * radius * ring_radii[ring + 1] * jitter_a, height * ring_heights[ring + 1], sin(angle_a) * radius * ring_radii[ring + 1] * jitter_a)
			var upper_b := Vector3(cos(angle_b) * radius * ring_radii[ring + 1] * jitter_b, height * ring_heights[ring + 1], sin(angle_b) * radius * ring_radii[ring + 1] * jitter_b)
			var facet := color.darkened(float((segment + ring * 3) % 5) * 0.035)
			if segment % 6 == 0:
				facet = facet.lightened(0.10)
			surface.set_color(facet)
			surface.add_vertex(lower_a)
			surface.set_color(facet.darkened(0.025))
			surface.add_vertex(lower_b)
			surface.set_color(facet.lightened(0.035))
			surface.add_vertex(upper_b)
			surface.set_color(facet)
			surface.add_vertex(lower_a)
			surface.set_color(facet.lightened(0.035))
			surface.add_vertex(upper_b)
			surface.set_color(facet.lightened(0.06))
			surface.add_vertex(upper_a)
	surface.generate_normals()
	var mesh := surface.commit()
	spire.mesh = mesh
	spire.position = position
	spire.rotation.y = PI * 0.25
	var material := StandardMaterial3D.new()
	material.albedo_color = Color.WHITE
	material.vertex_color_use_as_albedo = true
	material.roughness = 0.94
	spire.material_override = material
	parent.add_child(spire)
	return spire

func _build_river_and_bridge() -> void:
	# The menu river is a single curved, vertex-coloured ribbon rather than a
	# rectangular water slab. A modest segment count keeps this panorama cheap.
	var water := Node3D.new()
	water.name = "River"
	add_child(water)
	const SEGMENTS := 72
	var river_vertices := PackedVector3Array()
	var river_normals := PackedVector3Array()
	var river_colors := PackedColorArray()
	var river_uvs := PackedVector2Array()
	var river_indices := PackedInt32Array()
	var bank_vertices := PackedVector3Array()
	var bank_normals := PackedVector3Array()
	var bank_colors := PackedColorArray()
	var bank_indices := PackedInt32Array()
	for segment in range(SEGMENTS + 1):
		var t := float(segment) / float(SEGMENTS)
		var z := 18.0 - t * 52.0
		# Keep the bridge crossing centred while the channel bends gently away
		# from it in both directions.
		var center_x := 4.5 + sin((z - 3.0) * 0.065) * 1.35 + sin((z - 3.0) * 0.13) * 0.30
		var half_width := 2.75 + sin(t * TAU * 1.15) * 0.22 + cos(t * TAU * 2.1) * 0.12
		for side in [-1.0, 1.0]:
			var edge_x: float = center_x + float(side) * half_width
			var ripple := sin(t * TAU * 3.0 + side) * 0.018
			river_vertices.append(Vector3(edge_x, 0.22 + ripple, z))
			river_normals.append(Vector3.UP)
			var depth_tint := 0.5 + 0.5 * sin(t * TAU * 2.0 + side * 0.35)
			river_colors.append(Color(0.10 + depth_tint * 0.025, 0.42 + depth_tint * 0.08, 0.62 + depth_tint * 0.10, 0.94))
			river_uvs.append(Vector2(0.0 if side < 0.0 else 1.0, t * 8.0))
			# Each bank is a narrow, irregular sand-to-grass transition strip.
			bank_vertices.append(Vector3(edge_x, 0.18, z))
			bank_normals.append(Vector3.UP)
			bank_colors.append(Color("#c6ae7c"))
			bank_vertices.append(Vector3(edge_x + side * (0.9 + sin(t * TAU * 1.7) * 0.12), 0.11, z))
			bank_normals.append(Vector3.UP)
			bank_colors.append(Color("#6f9856"))
		if segment < SEGMENTS:
			var a := segment * 2
			var b := a + 1
			var c := a + 2
			var d := a + 3
			river_indices.append_array(PackedInt32Array([a, c, b, b, c, d]))
			# Two independent bank ribbons share one mesh and one draw call.
			var bank_a := segment * 4
			# Connect each bank's inner/outer edge to the next river sample.
			bank_indices.append_array(PackedInt32Array([bank_a, bank_a + 4, bank_a + 1, bank_a + 1, bank_a + 4, bank_a + 5]))
			bank_indices.append_array(PackedInt32Array([bank_a + 2, bank_a + 3, bank_a + 6, bank_a + 3, bank_a + 7, bank_a + 6]))
	var river_arrays := []
	river_arrays.resize(Mesh.ARRAY_MAX)
	river_arrays[Mesh.ARRAY_VERTEX] = river_vertices
	river_arrays[Mesh.ARRAY_NORMAL] = river_normals
	river_arrays[Mesh.ARRAY_COLOR] = river_colors
	river_arrays[Mesh.ARRAY_TEX_UV] = river_uvs
	river_arrays[Mesh.ARRAY_INDEX] = river_indices
	var river_mesh := ArrayMesh.new()
	river_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, river_arrays)
	var river := MeshInstance3D.new()
	river.name = "RiverSurface"
	river.mesh = river_mesh
	var water_material := _material(Color.WHITE, 0.12, 0.16)
	water_material.vertex_color_use_as_albedo = true
	water_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	water_material.emission_enabled = true
	water_material.emission = Color(0.035, 0.11, 0.16)
	water_material.emission_energy_multiplier = 0.08
	river.material_override = water_material
	river.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	water.add_child(river)
	var bank_arrays := []
	bank_arrays.resize(Mesh.ARRAY_MAX)
	bank_arrays[Mesh.ARRAY_VERTEX] = bank_vertices
	bank_arrays[Mesh.ARRAY_NORMAL] = bank_normals
	bank_arrays[Mesh.ARRAY_COLOR] = bank_colors
	bank_arrays[Mesh.ARRAY_INDEX] = bank_indices
	var bank_mesh := ArrayMesh.new()
	bank_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, bank_arrays)
	var banks := MeshInstance3D.new()
	banks.name = "RiverBanks"
	banks.mesh = bank_mesh
	var bank_material := _material(Color.WHITE, 0.96)
	bank_material.vertex_color_use_as_albedo = true
	bank_material.cull_mode = BaseMaterial3D.CULL_DISABLED
	banks.material_override = bank_material
	banks.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	water.add_child(banks)
	# Four low-profile foam streaks follow the channel instead of spanning it
	# as full-width rectangular bars.
	var foam_material := _material(Color(0.82, 0.94, 0.98, 0.42), 0.22)
	foam_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	for foam_index in range(4):
		var foam_t := 0.18 + float(foam_index) * 0.19
		var foam_z := 18.0 - foam_t * 52.0
		var foam_x := 4.5 + sin((foam_z - 3.0) * 0.065) * 1.35 + sin((foam_z - 3.0) * 0.13) * 0.30
		var streak := MeshInstance3D.new()
		var streak_mesh := BoxMesh.new()
		streak_mesh.size = Vector3(0.9 + float(foam_index % 2) * 0.45, 0.025, 0.12)
		streak.mesh = streak_mesh
		streak.position = Vector3(foam_x + sin(float(foam_index)) * 0.55, 0.16, foam_z)
		streak.rotation.y = deg_to_rad(-8.0 + float(foam_index) * 5.0)
		streak.material_override = foam_material
		streak.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		water.add_child(streak)
	# The timber crossing remains aligned with the river's centreline.
	_box(water, Vector3(1.2, 0.45, 3), Vector3(1.0, 0.18, 7), MAT_WOOD)
	_box(water, Vector3(5.8, 0.45, 3), Vector3(1.0, 0.18, 7), MAT_WOOD)
	_box(water, Vector3(3.5, 0.6, 3), Vector3(5.5, 0.14, 1.8), MAT_WOOD)
	for xz in [[1.2, 0.5], [5.8, 0.5], [1.2, 5.5], [5.8, 5.5]]:
		_box(water, Vector3(xz[0], 1.0, xz[1]), Vector3(0.12, 1.0, 0.12), MAT_WOOD)

func _build_village() -> void:
	var village := Node3D.new()
	village.name = "Village"
	village.position = Vector3(-1.5, 0.0, 1.8)
	village.scale = Vector3.ONE * 1.38
	add_child(village)

	# Three small neighbourhoods replace the former nine-copy cottage row.
	# Each group has a distinct footprint, roof language and facade material.
	var group_specs := [
		{
			"name": "CottageQuarter",
			"style": 0,
			"positions": [Vector3(6.0, 0.0, 1.5), Vector3(11.0, 0.0, -5.5), Vector3(5.5, 0.0, -12.5)],
			"rotations": [0.0, -0.12, 0.10]
		},
		{
			"name": "LonghouseQuarter",
			"style": 1,
			"positions": [Vector3(16.5, 0.0, 2.0), Vector3(21.0, 0.0, -6.5), Vector3(15.0, 0.0, -15.0)],
			"rotations": [0.08, -0.08, 0.16]
		},
		{
			"name": "StoneHallQuarter",
			"style": 2,
			"positions": [Vector3(27.0, 0.0, -1.0)],
			"rotations": [-0.08]
		},
		{
			"name": "StoneCottageQuarter",
			"style": 3,
			"positions": [Vector3(31.0, 0.0, -8.5), Vector3(25.0, 0.0, -17.0)],
			"rotations": [0.12, -0.14]
		}
	]
	for group_spec_variant in group_specs:
		var group_spec: Dictionary = group_spec_variant
		var group := Node3D.new()
		group.name = str(group_spec["name"])
		group.set_meta("architecture_style", int(group_spec["style"]))
		village.add_child(group)
		var positions: Array = group_spec["positions"]
		var rotations: Array = group_spec["rotations"]
		for house_index in range(positions.size()):
			var house_position: Vector3 = positions[house_index]
			var house_rotation := float(rotations[house_index])
			_build_village_house(group, "%s_%02d" % [group.name, house_index + 1],
				int(group_spec["style"]), house_position, house_rotation)


func _build_village_settlement_pass() -> void:
	# One legible public square and two connected paved routes, designed as
	# continuous ground surfaces rather than a collection of raised tile blocks.
	var village := get_node_or_null("Village") as Node3D
	if village == null:
		return
	var paving := Color("#a99a7d")
	var paving_light := Color("#c0ad8b")
	var edge := Color("#756f61")
	var market := Node3D.new()
	market.name = "VillageMarketSquare"
	village.add_child(market)
	_box(market, Vector3(14.0, 0.055, 7.5), Vector3(11.2, 0.11, 8.0), edge)
	_box(market, Vector3(14.0, 0.125, 7.5), Vector3(10.75, 0.08, 7.55), paving)
	for x in [-4.95, 4.95]:
		_box(market, Vector3(14.0 + x, 0.18, 7.5), Vector3(0.075, 0.035, 7.15), paving_light)
	for z in [-3.45, 3.45]:
		_box(market, Vector3(14.0, 0.18, 7.5 + z), Vector3(10.4, 0.035, 0.075), paving_light)
	for row in range(5):
		for col in range(6):
			_box(market, Vector3(11.5 + float(col) * 0.95, 0.18, 5.6 + float(row) * 0.95),
				Vector3(0.83, 0.035, 0.83), paving_light if (row + col) % 2 == 0 else paving)
	# A market stall and a roofed stone well give the square a civic centre.
	# Their footprints sit on opposite edges so the walking route stays open.
	var stall := Node3D.new()
	stall.name = "MarketStall"
	stall.position = Vector3(11.0, 0.0, 5.0)
	market.add_child(stall)
	for sx in [-1.25, 1.25]:
		for sz in [-0.72, 0.72]:
			_box(stall, Vector3(sx, 1.22, sz), Vector3(0.14, 2.44, 0.14), Color("#60432f"))
	_box(stall, Vector3(0.0, 2.48, 0.0), Vector3(3.15, 0.18, 1.95), Color("#60432f"))
	for stripe in range(7):
		var stripe_x := -1.35 + float(stripe) * 0.45
		_box(stall, Vector3(stripe_x, 2.72, 0.0), Vector3(0.44, 0.34, 2.08),
			Color("#d8c49b") if stripe % 2 == 0 else Color("#a65343"))
	_box(stall, Vector3(0.0, 1.08, 0.78), Vector3(2.75, 0.16, 0.16), Color("#8a6240"))
	for item in range(4):
		_box(stall, Vector3(-0.92 + float(item) * 0.62, 0.94, 0.0),
			Vector3(0.42, 0.24, 0.40), Color("#a87542") if item % 2 == 0 else Color("#78934f"))
	var well := Node3D.new()
	well.name = "VillageWell"
	well.position = Vector3(17.8, 0.0, 9.0)
	market.add_child(well)
	_box(well, Vector3(0.0, 0.42, 0.0), Vector3(1.55, 0.84, 1.55), Color("#586762"))
	_box(well, Vector3(0.0, 0.90, 0.0), Vector3(1.78, 0.16, 1.78), Color("#b7b19b"))
	_box(well, Vector3(0.0, 0.92, 0.0), Vector3(1.24, 0.06, 1.24), Color("#315d6c"))
	for sx in [-0.78, 0.78]:
		_box(well, Vector3(sx, 1.78, 0.0), Vector3(0.14, 1.68, 0.14), Color("#60432f"))
	_box(well, Vector3(0.0, 2.65, 0.0), Vector3(2.0, 0.14, 1.68), Color("#96523d"))
	_box(well, Vector3(0.0, 2.82, 0.0), Vector3(1.28, 0.14, 1.12), Color("#633b35"))
	for lamp_x in [8.4, 20.0]:
		_box(market, Vector3(lamp_x, 1.28, 3.2), Vector3(0.14, 2.56, 0.14), Color("#60432f"))
		_box(market, Vector3(lamp_x, 2.55, 3.2), Vector3(0.48, 0.12, 0.48), Color("#394b50"))
		_box(market, Vector3(lamp_x, 2.26, 3.2), Vector3(0.28, 0.40, 0.28), Color("#f6c879"), 0.3)
	var commons := Node3D.new()
	commons.name = "CottageCommons"
	village.add_child(commons)
	_box(commons, Vector3(6.0, 0.045, -7.0), Vector3(6.0, 0.09, 5.2), Color("#557d48"))
	for side in [-1.0, 1.0]:
		for segment in range(4):
			_box(commons, Vector3(6.0 + side * 3.05, 0.22, -8.55 + float(segment) * 1.02),
				Vector3(0.10, 0.36, 0.10), Color("#735039"))
		_box(commons, Vector3(6.0 + side * 3.05, 0.38, -7.0), Vector3(0.10, 0.07, 3.65), Color("#a17a50"))
	var lane := Node3D.new()
	lane.name = "VillageLaneNetwork"
	village.add_child(lane)
	var route_points: Array[Vector3] = []
	for step in range(19):
		var t := float(step) / 18.0
		route_points.append(Vector3(14.0 + t * 9.5 + sin(t * PI) * 0.8, 0.0, 11.5 - t * 20.8))
	for step in range(route_points.size() - 1):
		var point_a: Vector3 = route_points[step]
		var point_b: Vector3 = route_points[step + 1]
		var segment := _box(lane, (point_a + point_b) * 0.5 + Vector3(0.0, 0.12, 0.0),
			Vector3(2.75, 0.12, point_a.distance_to(point_b) + 0.30), paving_light if step % 4 == 0 else paving)
		segment.rotation.y = atan2(point_b.x - point_a.x, point_b.z - point_a.z)
	for step in range(7):
		var t := float(step) / 6.0
		var spur := _box(lane, Vector3(20.0 + t * 4.0, 0.12, -3.0 - t * 4.2),
			Vector3(2.55, 0.12, 1.05), paving_light if step % 3 == 0 else paving)
		spur.rotation.y = deg_to_rad(-38.0)
	for quarter_name in ["CottageQuarter", "LonghouseQuarter", "StoneHallQuarter", "StoneCottageQuarter"]:
		var quarter := village.get_node_or_null(quarter_name) as Node3D
		if quarter == null:
			continue
		for house_variant in quarter.get_children():
			var house := house_variant as Node3D
			if house == null:
				continue
			var footprint := house.get_node_or_null("Footprint") as MeshInstance3D
			if footprint:
				footprint.position.y = 0.10
				footprint.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

func _build_continuous_roof(parent: Node3D, roof_name: String, half_width: float,
	half_depth: float, eave_y: float, ridge_y: float, roof_color_a: Color,
	roof_color_b: Color) -> MeshInstance3D:
	# Both roof slopes and gable ends are a single indexed surface with shared
	# ridge/eave vertices, not separate boxes that can gap or overlap.
	var roof := MeshInstance3D.new()
	roof.name = roof_name
	var vertices := PackedVector3Array([
		Vector3(-half_width, eave_y, -half_depth), Vector3(0.0, ridge_y, -half_depth),
		Vector3(half_width, eave_y, -half_depth), Vector3(-half_width, eave_y, half_depth),
		Vector3(0.0, ridge_y, half_depth), Vector3(half_width, eave_y, half_depth)
	])
	var colors := PackedColorArray([
		roof_color_a, roof_color_a.lightened(0.08), roof_color_b,
		roof_color_a.darkened(0.04), roof_color_a.lightened(0.08), roof_color_b.darkened(0.04)
	])
	var indices := PackedInt32Array([0, 3, 1, 3, 4, 1, 1, 4, 2, 4, 5, 2, 0, 1, 2, 3, 5, 4])
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	roof.mesh = mesh
	var material := StandardMaterial3D.new()
	material.vertex_color_use_as_albedo = true
	material.roughness = 0.91
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	roof.material_override = material
	parent.add_child(roof)
	return roof

func _build_village_house(parent: Node3D, house_name: String, style: int, position: Vector3, rotation_y: float) -> void:
	var house := Node3D.new()
	house.name = house_name
	house.position = position
	house.rotation.y = rotation_y
	house.set_meta("architecture_style", style)
	parent.add_child(house)

	var wood := Color("#563d2b")
	var trim := Color("#e2c99c")
	var stone := Color("#858b80")
	var roof_a := Color("#96523d")
	var roof_b := Color("#bd7650")
	var wall := MAT_WALL
	var footprint_size := Vector3(2.9, 0.22, 2.55)
	var footprint := _box(house, Vector3(0.0, 0.11, 0.0), footprint_size, stone)
	footprint.name = "Footprint"

	match style:
		0:
			# Compact plaster cottage: a steep gable, exposed timber frame and
			# offset chimney create the small rural-house silhouette.
			_box(house, Vector3(0.0, 1.05, 0.0), Vector3(2.55, 1.82, 2.25), wall)
			for side_x in [-0.94, 0.94]:
				_box(house, Vector3(side_x, 1.05, 1.14), Vector3(0.12, 1.78, 0.12), wood)
			_box(house, Vector3(0.0, 1.88, 1.16), Vector3(2.48, 0.12, 0.12), wood)
			_build_continuous_roof(house, "Roof_Gable", 1.62, 1.48, 1.98, 2.82, roof_a, roof_b)
			_box(house, Vector3(-0.88, 2.45, -0.66), Vector3(0.40, 0.92, 0.40), Color("#755344"))
			_box(house, Vector3(0.0, 0.72, 1.18), Vector3(0.58, 1.42, 0.10), wood)
			for side_x in [-0.76, 0.76]:
				_box(house, Vector3(side_x, 1.42, 1.19), Vector3(0.44, 0.48, 0.07), Color("#8bc5d0"), 0.3)
				_box(house, Vector3(side_x, 1.42, 1.24), Vector3(0.06, 0.52, 0.06), trim)
		1:
			# Broad timber longhouse: a stone lower storey, framed upper level,
			# four-sided roof and covered porch distinguish the market street.
			footprint_size = Vector3(3.72, 0.24, 2.82)
			footprint.mesh.size = footprint_size
			footprint.position.y = 0.12
			_box(house, Vector3(0.0, 0.88, 0.0), Vector3(3.42, 1.52, 2.48), Color("#a99a7a"))
			_box(house, Vector3(0.0, 1.88, 0.0), Vector3(3.18, 0.70, 2.30), Color("#d0b88b"))
			for side_x in [-1.42, -0.48, 0.48, 1.42]:
				_box(house, Vector3(side_x, 1.88, 1.17), Vector3(0.12, 0.78, 0.12), wood)
			_box(house, Vector3(0.0, 1.52, 1.22), Vector3(3.18, 0.12, 0.12), wood)
			_build_continuous_roof(house, "Roof_Hipped", 2.02, 1.58, 2.35, 3.18, roof_a, roof_b)
			_box(house, Vector3(0.0, 0.70, 1.30), Vector3(0.66, 1.38, 0.10), wood)
			for side_x in [-1.02, 1.02]:
				_box(house, Vector3(side_x, 1.88, 1.20), Vector3(0.48, 0.48, 0.07), Color("#82b9c4"), 0.3)
				_box(house, Vector3(side_x, 1.88, 1.25), Vector3(0.06, 0.54, 0.06), trim)
			for side_x in [-1.24, 1.24]:
				_box(house, Vector3(side_x, 0.98, 1.55), Vector3(0.14, 1.82, 0.14), wood)
			_box(house, Vector3(0.0, 1.90, 1.57), Vector3(2.72, 0.14, 0.86), roof_a)
			_box(house, Vector3(-1.36, 2.44, -0.62), Vector3(0.40, 0.90, 0.40), Color("#765342"))
		2:
			# A single broad stone guildhall replaces the repeated miniature towers.
			# Its connected side aisle and continuous slate roof give the village
			# one civic landmark that remains subordinate to the castle keep.
			footprint_size = Vector3(4.85, 0.24, 3.75)
			footprint.mesh.size = footprint_size
			footprint.position.y = 0.12
			_box(house, Vector3(0.0, 1.10, 0.0), Vector3(4.45, 1.90, 3.35), Color("#a6ada2"))
			_box(house, Vector3(0.0, 0.30, 0.0), Vector3(4.62, 0.34, 3.52), Color("#737d78"))
			_build_continuous_roof(house, "Roof_Guildhall", 2.55, 1.95, 2.12, 3.58, Color("#56636a"), Color("#78858a"))
			# Attached side aisle is part of the hall mass, not a detached tower.
			var aisle := Node3D.new()
			aisle.name = "ConnectedSideAisle"
			house.add_child(aisle)
			_box(aisle, Vector3(-2.35, 0.82, 0.10), Vector3(1.45, 1.35, 2.65), Color("#929b91"))
			_build_continuous_roof(aisle, "AisleRoof_Continuous", 0.86, 1.42, 1.52, 2.38, Color("#657279"), Color("#859095"))
			for side_x in [-1.55, -0.55, 0.55, 1.55]:
				_box(house, Vector3(side_x, 1.45, 1.70), Vector3(0.42, 0.64, 0.08), Color("#314b55"))
				_box(house, Vector3(side_x, 1.45, 1.76), Vector3(0.08, 0.72, 0.04), trim)
			_box(house, Vector3(0.0, 0.78, 1.73), Vector3(0.82, 1.38, 0.10), wood)
			_box(house, Vector3(0.0, 1.52, 1.80), Vector3(1.18, 0.16, 0.14), trim)
			_box(house, Vector3(1.72, 2.58, -1.05), Vector3(0.48, 1.05, 0.48), Color("#727c77"))
			_box(house, Vector3(1.72, 3.12, -1.05), Vector3(0.56, 0.12, 0.56), trim)
		3:
			# Low stone cottages provide a quiet domestic counterpoint to the hall.
			footprint_size = Vector3(3.35, 0.24, 2.82)
			footprint.mesh.size = footprint_size
			footprint.position.y = 0.12
			_box(house, Vector3(0.0, 0.98, 0.0), Vector3(3.08, 1.72, 2.52), Color("#b4ad98"))
			_box(house, Vector3(0.0, 0.30, 0.0), Vector3(3.22, 0.34, 2.66), Color("#858d83"))
			_build_continuous_roof(house, "Roof_StoneCottage", 1.86, 1.52, 1.90, 2.86, Color("#6e5545"), Color("#94705a"))
			_box(house, Vector3(0.0, 0.72, 1.30), Vector3(0.58, 1.30, 0.10), wood)
			for side_x in [-0.94, 0.94]:
				_box(house, Vector3(side_x, 1.32, 1.31), Vector3(0.42, 0.50, 0.07), Color("#8fc0c8"), 0.25)
				_box(house, Vector3(side_x, 1.32, 1.36), Vector3(0.06, 0.56, 0.05), trim)
			_box(house, Vector3(-1.10, 2.36, -0.72), Vector3(0.34, 0.78, 0.34), Color("#7d5947"))

	# Exposed timber diagonals and ridge caps give the domestic rooflines a
	# readable craft-built silhouette instead of plain coloured roof planes.
	if style == 0:
		for side_x in [-0.48, 0.48]:
			var brace := _box(house, Vector3(side_x, 1.08, 1.245), Vector3(0.075, 0.78, 0.075), wood)
			brace.rotation.z = deg_to_rad(34.0 if side_x < 0.0 else -34.0)
		_box(house, Vector3(0.0, 2.84, 0.0), Vector3(0.14, 0.13, 3.05), wood)
	elif style == 1:
		for side_x in [-0.92, 0.92]:
			var brace := _box(house, Vector3(side_x, 1.88, 1.255), Vector3(0.07, 0.68, 0.07), wood)
			brace.rotation.z = deg_to_rad(31.0 if side_x < 0.0 else -31.0)
		_box(house, Vector3(0.0, 3.20, 0.0), Vector3(0.14, 0.13, 3.20), wood)
	elif style == 3:
		for side_x in [-1.48, 1.48]:
			_box(house, Vector3(side_x, 1.02, 1.285), Vector3(0.12, 1.48, 0.12), Color("#8c8978"))

func _build_village_details() -> void:
	var details := Node3D.new()
	details.name = "VillageDetails"
	add_child(details)
	# A gently bending village lane replaces the single ruler-straight paving slab.
	for path_step in range(17):
		var path_t := float(path_step) / 16.0
		var path_x := 7.0 + path_t * 25.0
		var path_z := -2.0 - path_t * 10.0 + sin(path_t * PI) * 1.8
		var path_width := 1.45 + sin(path_t * TAU * 2.0) * 0.16
		_box(details, Vector3(path_x, 0.08, path_z), Vector3(path_width, 0.12, 1.35), Color("#b89a70") if path_step % 3 else Color("#c6aa7c"))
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

func _build_village_architecture_pass() -> void:
	var village := get_node_or_null("Village") as Node3D
	if village == null:
		return
	var cottage_group := village.get_node_or_null("CottageQuarter") as Node3D
	var longhouse_group := village.get_node_or_null("LonghouseQuarter") as Node3D
	var stone_hall_group := village.get_node_or_null("StoneHallQuarter") as Node3D
	var stone_cottage_group := village.get_node_or_null("StoneCottageQuarter") as Node3D
	if cottage_group == null or longhouse_group == null or stone_hall_group == null or stone_cottage_group == null:
		return

	# Give each neighbourhood one or two authored landmarks rather than
	# repeating the same dormer/balcony on every roof.
	var first_cottage := cottage_group.get_child(0) as Node3D
	if first_cottage:
		var dormer := Node3D.new()
		dormer.name = "CottageDormer"
		first_cottage.add_child(dormer)
		_box(dormer, Vector3(0.0, 2.40, -0.38), Vector3(0.68, 0.54, 0.52), Color("#d6c19a"))
		_box(dormer, Vector3(0.0, 2.70, -0.38), Vector3(0.88, 0.12, 0.70), Color("#8d4c39"))
	var second_cottage := cottage_group.get_child(1) as Node3D
	if second_cottage:
		_box(second_cottage, Vector3(0.0, 0.48, 1.34), Vector3(1.10, 0.28, 0.16), Color("#6d4a31"))
		for flower_x in [-0.36, 0.0, 0.36]:
			_box(second_cottage, Vector3(flower_x, 0.70, 1.34), Vector3(0.14, 0.18, 0.14), Color("#d97962") if flower_x < 0.0 else Color("#e5bd65"))
	var third_cottage := cottage_group.get_child(2) as Node3D
	if third_cottage:
		for fence_x in [-1.85, -1.25, -0.65]:
			_box(third_cottage, Vector3(fence_x, 0.42, 1.75), Vector3(0.08, 0.74, 0.08), Color("#785137"))
		_box(third_cottage, Vector3(-1.25, 0.66, 1.75), Vector3(1.28, 0.08, 0.08), Color("#b48a5a"))

	var first_longhouse := longhouse_group.get_child(0) as Node3D
	if first_longhouse:
		# A market awning and two timber braces make the first longhouse the
		# village's public-facing workshop rather than another cottage copy.
		_box(first_longhouse, Vector3(-1.05, 1.38, 1.70), Vector3(0.10, 0.72, 0.10), Color("#563d2b"))
		_box(first_longhouse, Vector3(1.05, 1.38, 1.70), Vector3(0.10, 0.72, 0.10), Color("#563d2b"))
		_box(first_longhouse, Vector3(0.0, 1.78, 1.70), Vector3(2.35, 0.12, 0.76), Color("#d2a16b"))
	var second_longhouse := longhouse_group.get_child(1) as Node3D
	if second_longhouse:
		_box(second_longhouse, Vector3(-1.90, 0.34, 1.35), Vector3(0.56, 0.50, 0.48), Color("#9a7048"))
		_box(second_longhouse, Vector3(-1.90, 0.62, 1.35), Vector3(0.62, 0.08, 0.54), Color("#c49a63"))
	var third_longhouse := longhouse_group.get_child(2) as Node3D
	if third_longhouse:
		for rail_x in [-1.20, -0.40, 0.40, 1.20]:
			_box(third_longhouse, Vector3(rail_x, 0.76, 1.74), Vector3(0.06, 0.66, 0.06), Color("#65442e"))
		_box(third_longhouse, Vector3(0.0, 1.08, 1.74), Vector3(2.56, 0.08, 0.08), Color("#b88a58"))

	var guildhall := stone_hall_group.get_child(0) as Node3D
	if guildhall:
		# A single carved guild sign identifies the civic hall without adding
		# repeated tower ornaments across the skyline.
		_box(guildhall, Vector3(0.0, 2.18, 1.84), Vector3(0.62, 0.34, 0.10), Color("#b88a4e"))
		_box(guildhall, Vector3(0.0, 2.18, 1.91), Vector3(0.18, 0.24, 0.04), Color("#344a50"))
	var first_stone_cottage := stone_cottage_group.get_child(0) as Node3D
	if first_stone_cottage:
		_box(first_stone_cottage, Vector3(-1.45, 0.42, 1.52), Vector3(0.72, 0.58, 0.48), Color("#8c6a49"))
	var second_stone_cottage := stone_cottage_group.get_child(1) as Node3D
	if second_stone_cottage:
		_box(second_stone_cottage, Vector3(1.38, 0.42, 1.52), Vector3(0.72, 0.58, 0.48), Color("#8c6a49"))

func _build_forests() -> void:
	var forest := Node3D.new()
	forest.name = "Forests"
	add_child(forest)
	# Rebuild the left flank with the same layered, faceted tree language as
	# the right grove. The former identical cube crowns read as a hedge wall.
	var left_grove := Node3D.new()
	left_grove.name = "LeftGrove"
	forest.add_child(left_grove)
	var left_trunk_material := _material(MAT_WOOD, 0.98)
	var left_canopy_materials := [
		_material(MAT_LEAF_DARK, 0.98),
		_material(MAT_LEAF, 0.98),
		_material(MAT_LEAF_LIGHT, 0.98)
	]
	for i in range(14):
		var tx := -19.0 + float(i % 5) * 2.35 + sin(float(i) * 1.7) * 0.45
		var tz := -5.5 + float(i / 5) * 3.2 + cos(float(i) * 1.3) * 0.4
		var tree_scale := 0.78 + float((i * 7) % 6) * 0.075
		_add_menu_grove_tree(left_grove, i, Vector3(tx, 0.0, tz),
			tree_scale, left_trunk_material, left_canopy_materials)

	# The previous menu composition left the entire right foreground as an
	# uninterrupted green plane. Add a second, deliberately broken grove on
	# the outer meadow edge; the centre path, river crossing and house fronts
	# remain open. Low-poly layered crowns retain the voxel game's visual style
	# without repeating identical cube stacks.
	var right_grove := Node3D.new()
	right_grove.name = "RightGrove"
	forest.add_child(right_grove)
	var trunk_material := _material(MAT_WOOD, 0.98)
	var canopy_materials := [
		_material(MAT_LEAF_DARK, 0.98),
		_material(MAT_LEAF, 0.98),
		_material(MAT_LEAF_LIGHT, 0.98)
	]
	var tree_positions := [
		Vector3(7.0, 0.0, 14.0), Vector3(14.0, 0.0, 14.5),
		Vector3(21.5, 0.0, 9.0), Vector3(22.0, 0.0, 14.0),
		Vector3(27.0, 0.0, 10.0), Vector3(11.0, 0.0, 18.0),
		Vector3(16.0, 0.0, 22.0), Vector3(21.0, 0.0, 19.0),
		Vector3(26.0, 0.0, 23.0), Vector3(7.5, 0.0, 23.0),
		Vector3(30.0, 0.0, 18.0), Vector3(32.0, 0.0, 11.0)
	]
	for tree_index in range(tree_positions.size()):
		_add_menu_grove_tree(right_grove, tree_index, tree_positions[tree_index],
			0.82 + float((tree_index * 3) % 5) * 0.09, trunk_material, canopy_materials)


func _add_menu_grove_tree(parent: Node3D, tree_index: int, tree_position: Vector3,
		tree_scale: float, trunk_material: Material, canopy_materials: Array) -> void:
	var tree := Node3D.new()
	tree.name = "RightGroveTree_%02d" % tree_index
	tree.position = tree_position
	tree.scale = Vector3.ONE * tree_scale
	parent.add_child(tree)

	var trunk := MeshInstance3D.new()
	trunk.name = "Trunk"
	var trunk_mesh := CylinderMesh.new()
	trunk_mesh.top_radius = 0.12
	trunk_mesh.bottom_radius = 0.20
	trunk_mesh.height = 2.8
	trunk_mesh.radial_segments = 7
	trunk.mesh = trunk_mesh
	trunk.position.y = 1.4
	trunk.material_override = trunk_material
	trunk.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	tree.add_child(trunk)

	var canopy_specs := [
		{"name": "Canopy_Core", "position": Vector3(0.0, 2.95, 0.0), "scale": Vector3(1.15, 1.0, 1.05), "material": 0},
		{"name": "Canopy_Left", "position": Vector3(-0.62, 2.78, 0.12), "scale": Vector3(0.82, 0.78, 0.82), "material": 1},
		{"name": "Canopy_Right", "position": Vector3(0.60, 2.84, -0.10), "scale": Vector3(0.84, 0.82, 0.78), "material": 1},
		{"name": "Canopy_Crown", "position": Vector3(0.0, 3.72, -0.04), "scale": Vector3(0.72, 0.70, 0.70), "material": 2}
	]
	for canopy_spec in canopy_specs:
		var canopy := MeshInstance3D.new()
		canopy.name = str(canopy_spec["name"])
		var canopy_mesh := SphereMesh.new()
		canopy_mesh.radius = 1.0
		canopy_mesh.height = 2.0
		canopy_mesh.radial_segments = 8
		canopy_mesh.rings = 5
		canopy.mesh = canopy_mesh
		canopy.position = canopy_spec["position"]
		canopy.scale = canopy_spec["scale"]
		canopy.material_override = canopy_materials[int(canopy_spec["material"])]
		canopy.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		tree.add_child(canopy)

func _build_floating_islands() -> void:
	var waterfall_material := _material(Color("#72cce0"), 0.24)
	waterfall_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	waterfall_material.albedo_color.a = 0.74
	waterfall_material.emission_enabled = true
	waterfall_material.emission = Color("#2b91b4")
	waterfall_material.emission_energy_multiplier = 0.24
	var trunk_material := _material(MAT_WOOD, 0.98)
	var canopy_materials := [
		_material(MAT_LEAF_DARK, 0.98),
		_material(MAT_LEAF, 0.98),
		_material(MAT_LEAF_LIGHT, 0.98)
	]

	# These islands now occupy the open right-hand skyline instead of hiding
	# behind the keep. Each uses a broad grass crown, a tapered faceted rock
	# belly, layered ledges, vegetation and a distinct landmark silhouette.
	_build_floating_island("FloatingIsland", Vector3(42.0, 18.0, -23.0),
		Vector2(9.6, 7.6), 5.8, waterfall_material, true, trunk_material, canopy_materials)
	_build_floating_island("MidFloatingIsland", Vector3(51.0, 23.5, -34.0),
		Vector2(7.0, 5.5), 4.8, waterfall_material, false, trunk_material, canopy_materials)
	_build_floating_island("FarFloatingIsland", Vector3(45.0, 28.0, -45.0),
		Vector2(5.1, 4.0), 3.9, waterfall_material, false, trunk_material, canopy_materials)


func _build_floating_island(node_name: String, world_position: Vector3, footprint: Vector2,
		rock_depth: float, waterfall_material: Material, showcase: bool,
		trunk_material: Material, canopy_materials: Array) -> void:
	var island := Node3D.new()
	island.name = node_name
	island.position = world_position
	add_child(island)

	var stone := Color("#68736f")
	var stone_light := Color("#89928a")
	var stone_dark := Color("#4d5b57")
	var roof := Color("#934d3d")
	var grass := Color("#4c8747")
	var half_width := footprint.x * 0.5
	var half_depth := footprint.y * 0.5

	# A coherent top deck and grass cap provide a stable planting surface.
	_box(island, Vector3(0.0, -0.20, 0.0), Vector3(footprint.x, 0.78, footprint.y), stone)
	_box(island, Vector3(0.0, 0.30, 0.0), Vector3(footprint.x - 0.42, 0.28, footprint.y - 0.42), grass)

	# Low-poly tapered underside, deliberately eight-sided so it reads as
	# carved floating rock rather than a smooth primitive cone.
	var underside := MeshInstance3D.new()
	underside.name = "FacetedRockUnderside"
	var rock_mesh := CylinderMesh.new()
	rock_mesh.top_radius = maxf(half_width, half_depth) * 0.94
	rock_mesh.bottom_radius = 0.16
	rock_mesh.height = rock_depth
	rock_mesh.radial_segments = 8
	rock_mesh.rings = 3
	underside.mesh = rock_mesh
	underside.position = Vector3(0.0, -rock_depth * 0.5 - 0.18, 0.0)
	underside.material_override = _material(stone, 0.96)
	island.add_child(underside)

	# Broken strata around the rim create a stepped silhouette and catch
	# directional light without adding hundreds of tiny mesh nodes.
	for segment in range(8):
		var angle := TAU * float(segment) / 8.0
		var radial_x := cos(angle) * half_width * 0.43
		var radial_z := sin(angle) * half_depth * 0.43
		var ledge := _box(island, Vector3(radial_x, -0.38, radial_z),
			Vector3(footprint.x * 0.30, 0.48, footprint.y * 0.22),
			stone_light if segment % 3 == 0 else stone_dark)
		ledge.rotation.y = angle
		ledge.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON

	# Two separated water ribbons give the island a readable vertical waterfall
	# and avoid the old single needle-thin blue line.
	var fall_height := rock_depth + 5.8
	for fall_index in range(2 if showcase else 1):
		var fall_x := -half_width * 0.42 + float(fall_index) * 0.34
		var fall := _box(island,
			Vector3(fall_x, -rock_depth * 0.5 - fall_height * 0.46, half_depth * 0.28),
			Vector3(0.22 if showcase else 0.16, fall_height, 0.12),
			Color("#72cce0"), 0.18)
		fall.name = "IslandWaterfall_%02d" % fall_index
		fall.material_override = waterfall_material

	if showcase:
		# A compact fortified hall and corner turrets give the largest island
		# a memorable silhouette at menu scale, distinct from the valley keep.
		var hall := Node3D.new()
		hall.name = "SkyIslandKeep"
		hall.position = Vector3(0.0, 0.46, -0.15)
		island.add_child(hall)
		_box(hall, Vector3(0.0, 1.45, 0.0), Vector3(2.65, 2.75, 2.30), Color("#78847d"))
		_box(hall, Vector3(0.0, 2.88, 0.0), Vector3(2.92, 0.18, 2.56), stone_light)
		for sx in [-1.42, 1.42]:
			for sz in [-1.22, 1.22]:
				_box(hall, Vector3(sx, 2.05, sz), Vector3(0.52, 3.9, 0.52), stone_light)
				var turret_cap := MeshInstance3D.new()
				var cap_mesh := CylinderMesh.new()
				cap_mesh.top_radius = 0.04
				cap_mesh.bottom_radius = 0.43
				cap_mesh.height = 0.88
				cap_mesh.radial_segments = 4
				turret_cap.mesh = cap_mesh
				turret_cap.position = Vector3(sx, 4.35, sz)
				turret_cap.material_override = _material(roof, 0.9)
				hall.add_child(turret_cap)
		for window_x in [-0.72, 0.0, 0.72]:
			var window_glow := _box(hall, Vector3(window_x, 1.62, 1.18),
				Vector3(0.23, 0.62, 0.06), Color("#f7cc82"), 0.30)
			var window_material := window_glow.material_override as StandardMaterial3D
			window_material.emission_enabled = true
			window_material.emission = Color("#f7cc82")
			window_material.emission_energy_multiplier = 0.32
		var keep_roof := MeshInstance3D.new()
		var keep_roof_mesh := CylinderMesh.new()
		keep_roof_mesh.top_radius = 0.08
		keep_roof_mesh.bottom_radius = 1.65
		keep_roof_mesh.height = 1.55
		keep_roof_mesh.radial_segments = 4
		keep_roof.mesh = keep_roof_mesh
		keep_roof.position = Vector3(0.0, 4.08, 0.0)
		keep_roof.material_override = _material(roof, 0.9)
		hall.add_child(keep_roof)

		_add_menu_grove_tree(island, 90, Vector3(-3.35, 0.44, 1.75), 0.62, trunk_material, canopy_materials)
		_add_menu_grove_tree(island, 91, Vector3(3.30, 0.44, 1.75), 0.58, trunk_material, canopy_materials)
	else:
		# Smaller islands retain a single distinct silhouette: one pine-like
		# canopy or a stone beacon, rather than repeated miniature castles.
		if footprint.x > 6.0:
			_add_menu_grove_tree(island, 92, Vector3(-1.8, 0.44, 0.9), 0.66, trunk_material, canopy_materials)
			var beacon := Node3D.new()
			beacon.name = "SkyBeacon"
			beacon.position = Vector3(1.65, 0.44, -0.55)
			island.add_child(beacon)
			_box(beacon, Vector3(0.0, 0.9, 0.0), Vector3(0.75, 1.8, 0.75), stone_light)
			_box(beacon, Vector3(0.0, 1.9, 0.0), Vector3(0.98, 0.16, 0.98), roof)
			var beacon_glow := _box(beacon, Vector3(0.0, 2.4, 0.0),
				Vector3(0.38, 0.72, 0.38), Color("#f6cc80"), 0.24)
			var beacon_material := beacon_glow.material_override as StandardMaterial3D
			beacon_material.emission_enabled = true
			beacon_material.emission = Color("#f6cc80")
			beacon_material.emission_energy_multiplier = 0.45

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
		var tower_z := 3.0
		_box(root, Vector3(side_x, 6.5, tower_z), Vector3(2.8, 7.0, 2.8), stone)
		_box(root, Vector3(side_x, 10.2, tower_z), Vector3(3.2, 0.4, 3.2), roof)
		_box(root, Vector3(side_x, 10.7, tower_z), Vector3(2.0, 0.8, 2.0), roof.darkened(0.1))
		if side_x < 0.0:
			# West tower becomes a low crenellated watch platform rather than
			# repeating the same tall cone silhouette as the central spire.
			_box(root, Vector3(side_x, 11.25, tower_z), Vector3(2.45, 0.24, 2.45), light)
			for merlon_x in [-0.82, 0.0, 0.82]:
				_box(root, Vector3(side_x + merlon_x, 11.72, tower_z), Vector3(0.34, 0.72, 0.34), light)
			for merlon_z in [-0.82, 0.82]:
				_box(root, Vector3(side_x, 11.72, tower_z + merlon_z), Vector3(0.34, 0.72, 0.34), light)
		else:
			# East tower uses a stepped pavilion cap with a small lantern crown.
			for roof_tier in range(3):
				var half := 1.32 - float(roof_tier) * 0.30
				_box(root, Vector3(side_x, 11.20 + float(roof_tier) * 0.52, tower_z), Vector3(half * 2.0, 0.34, half * 2.0), roof.lightened(float(roof_tier) * 0.08))
			_box(root, Vector3(side_x, 12.95, tower_z), Vector3(0.58, 0.72, 0.58), light)
			_box(root, Vector3(side_x, 13.48, tower_z), Vector3(0.14, 0.44, 0.14), Color("#f2cf83"))
		_box(root, Vector3(side_x + (0.1 if side_x > 0 else -0.1), 5.5, tower_z + 1.45), Vector3(0.5, 0.7, 0.12), glow, 0.3)
		_box(root, Vector3(side_x + (0.1 if side_x > 0 else -0.1), 7.5, tower_z + 1.45), Vector3(0.5, 0.7, 0.12), glow, 0.3)
	_box(root, Vector3(0, 7.0, -2.5), Vector3(6.5, 8.0, 5.5), stone)
	_box(root, Vector3(0, 11.5, -2.5), Vector3(7.2, 0.45, 6.2), roof)
	_box(root, Vector3(0, 13.0, -2.5), Vector3(3.0, 3.5, 3.0), light)
	_box(root, Vector3(0, 15.0, -2.5), Vector3(3.6, 0.4, 3.6), roof)
	_box(root, Vector3(0, 15.5, -2.5), Vector3(1.8, 0.9, 1.8), roof.darkened(0.12))
	_box(root, Vector3(0, 16.2, -2.5), Vector3(0.25, 0.8, 0.25), Color("#f6d78c"), 0.25)
	_pyramid(root, Vector3(0, 17.1, -2.5), 2.0, 2.6, Color("#6f3e35"))
	_box(root, Vector3(0, 18.65, -2.5), Vector3(0.16, 0.9, 0.16), Color("#f4d68e"), 0.25)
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
	var castle := get_node_or_null("GatehouseCastle") as Node3D
	if castle == null:
		return

	# Two inhabited side wings turn the isolated gatehouse into a broader
	# fortified landmark. Roof slopes, corner towers, connecting galleries and
	# repeated lit windows give the silhouette depth at menu-camera distance.
	for side in [-1.0, 1.0]:
		var wing_x: float = float(side) * 11.2
		var wing_root := Node3D.new()
		wing_root.name = "CastleWestWing" if side < 0.0 else "CastleEastWing"
		# Bring the side wings forward to the gatehouse facade plane; otherwise
		# their walls sit behind the main mass and only the roofline reads as floating.
		wing_root.position.z = 1.8
		castle.add_child(wing_root)
		_box(wing_root, Vector3(wing_x, 3.4, -1.6), Vector3(7.0, 6.6, 9.5), Color("#78847e"))
		_box(wing_root, Vector3(wing_x, 6.9, -1.6), Vector3(7.6, 0.35, 10.0), Color("#a8b1a7"))
		var front_roof := _box(wing_root, Vector3(wing_x - side * 1.55, 6.95, 1.0), Vector3(4.0, 0.28, 10.4), Color("#854a3b"))
		front_roof.rotation.z = deg_to_rad(side * -24.0)
		front_roof.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var rear_roof := _box(wing_root, Vector3(wing_x + side * 1.55, 6.95, 1.0), Vector3(4.0, 0.28, 10.4), Color("#a45c43"))
		rear_roof.rotation.z = deg_to_rad(side * 24.0)
		rear_roof.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_box(wing_root, Vector3(wing_x, 7.45, 1.0), Vector3(0.22, 0.32, 10.6), Color("#c28b61"))
		for window_z in [-4.4, -1.8, 0.8, 3.4]:
			_box(wing_root, Vector3(wing_x - side * 3.56, 4.4, window_z), Vector3(0.12, 1.25, 0.72), Color("#253b49"))
			_box(wing_root, Vector3(wing_x - side * 3.64, 4.4, window_z), Vector3(0.08, 0.18, 0.86), Color("#e9b96b"), 0.32)
		# Four shallow stone buttresses articulate the long wing walls and
		# restore the detailed facade rhythm without adding another roof tower.
		for buttress_z in [-5.2, 2.8]:
			_box(wing_root, Vector3(wing_x - side * 3.48, 3.35, buttress_z), Vector3(0.42, 6.9, 0.72), Color("#89958d"))
			_box(wing_root, Vector3(wing_x - side * 3.58, 6.72, buttress_z), Vector3(0.58, 0.22, 0.86), Color("#b9c2b5"))
		for tower_z in [3.0]:
			_box(wing_root, Vector3(wing_x, 8.3, tower_z), Vector3(2.3, 3.2, 2.3), Color("#66756f"))
			_box(wing_root, Vector3(wing_x, 10.0, tower_z), Vector3(2.8, 0.28, 2.8), Color("#b2b8ad"))
			_pyramid(wing_root, Vector3(wing_x, 10.05, tower_z), 1.35, 1.75, Color("#75463b"))
			_box(wing_root, Vector3(wing_x, 11.65, tower_z), Vector3(0.12, 0.7, 0.12), Color("#f0ce83"))
	# Raised stone causeway and retaining walls visually anchor the expanded wings.
	_box(castle, Vector3(0.0, 0.35, 8.4), Vector3(24.0, 0.55, 2.0), Color("#777f76"))
	for side in [-1.0, 1.0]:
		_box(castle, Vector3(side * 10.0, 0.9, 8.4), Vector3(0.42, 1.2, 2.0), Color("#aab2a8"))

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



func _build_castle_compound_pass() -> void:
	# A varied outer compound gives the landmark a readable skyline beyond the
	# central gatehouse: a chapel, two inhabited bastions and a stepped curtain.
	var castle := get_node_or_null("GatehouseCastle") as Node3D
	if castle == null:
		return
	var stone := Color("#78857e")
	var trim := Color("#b9c2b5")
	var roof_a := Color("#75463b")
	var roof_b := Color("#a85e43")
	var window_glow := Color("#ffd58a")
	# Rear chapel: a narrower footprint and a tall gabled roof break the
	# repeated square-tower rhythm of the original gatehouse.
	var chapel := Node3D.new()
	chapel.name = "CastleChapel"
	chapel.position = Vector3(0.0, 0.0, -10.0)
	castle.add_child(chapel)
	_box(chapel, Vector3(0.0, 4.0, -1.0), Vector3(8.0, 7.0, 7.0), stone)
	_box(chapel, Vector3(0.0, 7.65, -1.0), Vector3(8.6, 0.28, 7.6), trim)
	for side in [-1.0, 1.0]:
		var slope := _box(chapel, Vector3(side * 1.65, 9.0, -1.0), Vector3(4.2, 0.24, 8.0), roof_a if side < 0.0 else roof_b)
		slope.rotation.z = deg_to_rad(side * 34.0)
	_box(chapel, Vector3(0.0, 10.25, -1.0), Vector3(0.22, 0.20, 8.2), Color("#d19a68"))
	for window_z in [-3.0, -0.8, 1.4]:
		_box(chapel, Vector3(-4.08, 4.9, window_z), Vector3(0.10, 1.35, 0.68), Color("#263b48"))
		_box(chapel, Vector3(-4.15, 4.9, window_z), Vector3(0.07, 0.86, 0.34), window_glow)
	# Outer bastions are deliberately asymmetric in height and roof treatment.
	for side in [-1.0, 1.0]:
		var bastion := Node3D.new()
		bastion.name = "OuterBastionWest" if side < 0.0 else "OuterBastionEast"
		bastion.position = Vector3(side * 17.2, 0.0, -2.0 if side < 0.0 else -4.0)
		castle.add_child(bastion)
		var height := 7.2 if side < 0.0 else 5.8
		_box(bastion, Vector3(0.0, height * 0.5, 0.0), Vector3(4.6, height, 5.2), stone.darkened(0.04 if side < 0.0 else 0.0))
		_box(bastion, Vector3(0.0, height + 0.12, 0.0), Vector3(5.0, 0.28, 5.6), trim)
		if side < 0.0:
			# West bastion uses a steep octagonal-looking spire.
			_pyramid(bastion, Vector3(0.0, height + 0.18, 0.0), 2.8, 4.8, roof_a)
		else:
			# East bastion has a broad stepped roof and a small lantern crown.
			for level in range(3):
				var half := 2.45 - float(level) * 0.55
				_box(bastion, Vector3(0.0, height + 0.42 + float(level) * 0.72, 0.0), Vector3(half * 2.0, 0.42, half * 2.0), roof_b.darkened(float(level) * 0.06))
			_box(bastion, Vector3(0.0, height + 2.75, 0.0), Vector3(0.8, 0.8, 0.8), trim)
		for window_y in [2.4, 4.6]:
			_box(bastion, Vector3(0.0, window_y, 2.66), Vector3(0.58, 0.92, 0.10), Color("#263b48"))
			_box(bastion, Vector3(0.0, window_y, 2.73), Vector3(0.24, 0.58, 0.05), window_glow)
		# Small merlons articulate the outer parapet rather than leaving a flat cap.
		for edge in [-1.7, -0.55, 0.55, 1.7]:
			_box(bastion, Vector3(edge, height + 0.52, 0.0), Vector3(0.42, 0.62, 0.52), trim)
	# Low connecting curtain walls and a central courtyard stair anchor the
	# separate masses to one continuous fortified site.
	for side in [-1.0, 1.0]:
		_box(castle, Vector3(side * 13.4, 2.2, 4.8), Vector3(5.2, 4.4, 0.72), stone)
		for merlon in range(4):
			_box(castle, Vector3(side * (11.4 + float(merlon) * 1.3), 4.65, 4.8), Vector3(0.62, 0.58, 0.78), trim)
	for step in range(4):
		_box(castle, Vector3(0.0, 0.18 + float(step) * 0.22, 10.2 + float(step) * 0.72), Vector3(5.2 - float(step) * 0.45, 0.32, 0.82), Color("#9b9a88"))

func _build_protagonist() -> void:
	# Larger, layered hero silhouette based on the approved Blockraft character:
	# teal tunic, blue trousers, backpack, face, boots and diamond pickaxe.
	var ledge := Node3D.new()
	ledge.name = "HeroForegroundLedge"
	add_child(ledge)
	# Remove the broad oval rock plinth: it reads as a floating display base.
	# Seat the character on the actual meadow elevation and use small, irregular
	# grass/stone accents around the boots to blend the silhouette into terrain.
	for patch_index in range(6):
		var patch_angle := TAU * float(patch_index) / 6.0
		var grass_patch := MeshInstance3D.new()
		var patch_mesh := SphereMesh.new()
		patch_mesh.radius = 1.0
		patch_mesh.height = 2.0
		patch_mesh.radial_segments = 9
		patch_mesh.rings = 5
		grass_patch.mesh = patch_mesh
		grass_patch.position = Vector3(-9.0 + cos(patch_angle) * 1.55, 0.39 + float(patch_index % 2) * 0.035, 13.0 + sin(patch_angle) * 1.35)
		grass_patch.scale = Vector3(0.72 + float(patch_index % 3) * 0.12, 0.07, 0.52 + float(patch_index % 2) * 0.10)
		grass_patch.material_override = _material(Color("#477f3f") if patch_index % 2 == 0 else Color("#5b9149"), 0.96)
		grass_patch.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		ledge.add_child(grass_patch)
	for rock_index in range(7):
		var angle := TAU * float(rock_index) / 7.0
		var pebble := MeshInstance3D.new()
		var pebble_mesh := SphereMesh.new()
		pebble_mesh.radius = 0.42
		pebble_mesh.height = 0.62
		pebble_mesh.radial_segments = 8
		pebble_mesh.rings = 5
		pebble.mesh = pebble_mesh
		pebble.position = Vector3(-9.0 + cos(angle) * 2.05, 0.49, 13.0 + sin(angle) * 1.85)
		pebble.scale = Vector3(0.42 + float(rock_index % 3) * 0.10, 0.28, 0.40 + float(rock_index % 2) * 0.12)
		pebble.material_override = _material(Color("#788078") if rock_index % 2 == 0 else Color("#8c8978"), 0.98)
		pebble.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		ledge.add_child(pebble)
	var hero := Node3D.new()
	hero.name = "Protagonist"
	hero.position = Vector3(-9.0, 0.06, 13.0)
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


func _build_castle_tower(parent: Node3D, tower_name: String, base: Vector3, width: float, height: float, roof_color: Color, stone: Color, trim: Color, glass: Color) -> void:
	var tower := Node3D.new()
	tower.name = tower_name
	tower.position = base
	parent.add_child(tower)
	_box(tower, Vector3(0.0, height * 0.40, 0.0), Vector3(width, height * 0.80, width), stone)
	_box(tower, Vector3(0.0, height * 0.82, 0.0), Vector3(width + 0.42, 0.42, width + 0.42), trim)
	_box(tower, Vector3(0.0, height * 0.93, 0.0), Vector3(width + 0.62, 0.20, width + 0.62), stone.darkened(0.18))
	for side in [-1.0, 1.0]:
		for notch in range(4):
			var offset := -width * 0.38 + float(notch) * width * 0.25
			_box(tower, Vector3(offset, height + 0.42, side * width * 0.48), Vector3(0.42, 0.72, 0.42), trim)
			_box(tower, Vector3(side * width * 0.48, height + 0.42, offset), Vector3(0.42, 0.72, 0.42), trim)
	for y in [2.8, 5.5, 8.0]:
		_box(tower, Vector3(0.0, y, width * 0.5 + 0.06), Vector3(0.42, 0.86, 0.12), stone.darkened(0.42))
		_box(tower, Vector3(0.0, y, width * 0.5 + 0.13), Vector3(0.12, 0.58, 0.04), glass, 0.25)
	for course in range(5):
		_box(tower, Vector3(0.0, 1.7 + float(course) * 1.85, width * 0.5 + 0.08), Vector3(width + 0.24, 0.12, 0.18), trim)
	for corner_x in [-1.0, 1.0]:
		for corner_z in [-1.0, 1.0]:
			for course in range(6):
				var block_y := 1.0 + float(course) * 1.45
				_box(tower, Vector3(corner_x * (width * 0.5 + 0.04), block_y, corner_z * (width * 0.5 + 0.04)), Vector3(0.30, 0.72, 0.30), trim if course % 2 == 0 else stone.lightened(0.12))
	_box(tower, Vector3(0.0, height + 1.0, 0.0), Vector3(width + 0.12, 0.28, width + 0.12), roof_color)
	var watch_tower := tower_name.ends_with("_W_N")
	var lantern_tower := tower_name.ends_with("_E_N")
	if watch_tower:
		# The north-west bastion is a crenellated watch platform, not a fifth
		# copy of the pointed roof silhouette.
		_box(tower, Vector3(0.0, height + 1.22, 0.0), Vector3(width + 0.42, 0.16, width + 0.42), trim)
		for edge in [-1.0, 1.0]:
			for notch in range(3):
				var offset := -width * 0.34 + float(notch) * width * 0.34
				_box(tower, Vector3(offset, height + 1.72, edge * width * 0.48), Vector3(0.42, 0.78, 0.42), trim)
				_box(tower, Vector3(edge * width * 0.48, height + 1.72, offset), Vector3(0.42, 0.78, 0.42), trim)
	elif lantern_tower:
		# The north-east tower uses a stepped pavilion cap and lantern crown.
		for tier in range(3):
			var half_extent := width * (0.54 - float(tier) * 0.12)
			_box(tower, Vector3(0.0, height + 1.30 + float(tier) * 0.46, 0.0),
				Vector3(half_extent * 2.0, 0.32, half_extent * 2.0), roof_color.lightened(float(tier) * 0.08))
	var cap := MeshInstance3D.new()
	cap.name = "FourSidedTowerCap"
	if watch_tower:
		var watch_roof := BoxMesh.new()
		watch_roof.size = Vector3(width + 0.62, 0.18, width + 0.62)
		cap.mesh = watch_roof
		cap.position = Vector3(0.0, height + 1.34, 0.0)
	elif lantern_tower:
		var lantern_cap := CylinderMesh.new()
		lantern_cap.top_radius = 0.08
		lantern_cap.bottom_radius = width * 0.34
		lantern_cap.height = 2.0
		lantern_cap.radial_segments = 4
		cap.mesh = lantern_cap
		cap.position = Vector3(0.0, height + 2.35, 0.0)
		cap.rotation.y = PI * 0.25
	else:
		var pointed_cap := CylinderMesh.new()
		pointed_cap.top_radius = 0.08
		pointed_cap.bottom_radius = width * 0.58
		pointed_cap.height = 4.0
		pointed_cap.radial_segments = 4
		cap.mesh = pointed_cap
		cap.position = Vector3(0.0, height + 3.0, 0.0)
		cap.rotation.y = PI * 0.25
	cap.material_override = _material(roof_color.darkened(0.08), 0.78)
	tower.add_child(cap)
	_box(tower, Vector3(0.0, height + (4.0 if watch_tower else 4.95), 0.0), Vector3(0.14, 0.52, 0.14), Color("#e4c47c"))

func _build_castle_arch_ring(parent: Node3D, center: Vector3, inner_radius: float, outer_radius: float, color: Color) -> void:
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var indices := PackedInt32Array()
	const SEGMENTS := 20
	for i in range(SEGMENTS + 1):
		var angle := PI - float(i) / float(SEGMENTS) * PI
		vertices.append(Vector3(cos(angle) * outer_radius, sin(angle) * outer_radius, 0.0))
		vertices.append(Vector3(cos(angle) * inner_radius, sin(angle) * inner_radius, 0.0))
		normals.append(Vector3.FORWARD)
		normals.append(Vector3.FORWARD)
	for i in range(SEGMENTS):
		var base := i * 2
		indices.append_array(PackedInt32Array([base, base + 1, base + 2, base + 1, base + 3, base + 2]))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var arch := MeshInstance3D.new()
	arch.name = "CastleGateArchVoussoirs"
	arch.mesh = mesh
	arch.position = center
	var material := _material(color, 0.9)
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	arch.material_override = material
	parent.add_child(arch)

func _build_castle_replacement() -> void:
	# Rebuild the landmark as one coherent composition instead of layering
	# multiple historical gatehouse passes over one another.
	var castle := Node3D.new()
	castle.name = "GatehouseCastle"
	castle.position = Vector3(30.0, _menu_terrain_height(30.0, -18.0), -18.0)
	add_child(castle)
	var stone := Color("#718078")
	var trim := Color("#b7c0b3")
	var roof_a := Color("#75443a")
	var roof_b := Color("#a65d43")
	var glass := Color("#ffd58a")

	var keep := Node3D.new()
	keep.name = "CastleGreatKeep"
	keep.position = Vector3(0.0, 0.0, -7.2)
	castle.add_child(keep)
	_box(keep, Vector3(0.0, 7.0, 0.0), Vector3(9.2, 14.0, 8.2), stone)
	_box(keep, Vector3(0.0, 13.9, 0.0), Vector3(9.55, 0.30, 8.55), trim)
	for x in [-4.25, 4.25]:
		for z in [-3.75, 3.75]:
			_box(keep, Vector3(x, 7.0, z), Vector3(0.46, 13.8, 0.46), Color("#8d9990"))
	for level in range(4):
		for x in [-2.9, -1.0, 1.0, 2.9]:
			_box(keep, Vector3(x, 3.2 + float(level) * 2.6, 4.18), Vector3(0.55, 1.25, 0.10), Color("#273b45"))
			_box(keep, Vector3(x, 3.2 + float(level) * 2.6, 4.25), Vector3(0.22, 0.90, 0.04), glass, 0.3)
	_build_continuous_roof(keep, "KeepRoof_Continuous", 5.05, 4.55, 14.05, 17.15, roof_a, roof_b)
	# A single dominant lantern tower rises from the keep roof; its cap is
	# a four-sided pyramid, not a stack of unrelated cubes and cones.
	_box(keep, Vector3(0.0, 18.25, -0.45), Vector3(2.35, 2.35, 2.35), stone.darkened(0.06))
	_box(keep, Vector3(0.0, 19.48, -0.45), Vector3(2.65, 0.28, 2.65), trim)
	var lantern := _box(keep, Vector3(0.0, 20.45, -0.45), Vector3(1.65, 1.75, 1.65), Color("#344a50"))
	for x in [-0.48, 0.48]:
		_box(keep, Vector3(x, 20.45, 0.40), Vector3(0.16, 1.15, 0.06), glass, 0.25)
	var spire_mesh := CylinderMesh.new()
	spire_mesh.top_radius = 0.06
	spire_mesh.bottom_radius = 1.38
	spire_mesh.height = 2.0
	spire_mesh.radial_segments = 4
	var spire := MeshInstance3D.new()
	spire.name = "UnifiedKeepPyramidCap"
	spire.mesh = spire_mesh
	spire.position = Vector3(0.0, 22.32, -0.45)
	spire.material_override = _material(roof_a, 0.9)
	keep.add_child(spire)
	_box(keep, Vector3(0.0, 23.72, -0.45), Vector3(0.14, 0.52, 0.14), Color("#f0ce83"))

	# Lower inhabited wings meet the keep walls and share a continuous curtain.
	for side in [-1.0, 1.0]:
		var wing := Node3D.new()
		wing.name = "CastleWestWing" if side < 0.0 else "CastleEastWing"
		wing.position = Vector3(side * 9.0, 0.0, 0.55)
		castle.add_child(wing)
		var wing_height := 8.4 if side < 0.0 else 9.4
		_box(wing, Vector3(0.0, wing_height * 0.5, 0.0), Vector3(8.2, wing_height, 7.6), stone)
		_box(wing, Vector3(0.0, wing_height, 0.0), Vector3(8.45, 0.28, 7.85), trim)
		_build_continuous_roof(wing, "WingRoof_Continuous", 4.45, 4.05,
			wing_height + 0.12, wing_height + (1.45 if side < 0.0 else 1.85),
			roof_b if side < 0.0 else roof_a, roof_a if side < 0.0 else roof_b)
		for x in [-3.0, -1.0, 1.0, 3.0]:
			for level in [2.6, 5.4]:
				_box(wing, Vector3(x, level, 3.86), Vector3(0.48, 1.05, 0.10), Color("#273b45"))
				_box(wing, Vector3(x, level, 3.93), Vector3(0.18, 0.74, 0.04), glass, 0.3)
		for x in [-3.8, 3.8]:
			_box(wing, Vector3(x, wing_height * 0.5, 0.0), Vector3(0.34, wing_height + 0.12, 0.42), Color("#8d9990"))
	# Tie the masses together at their wall bases; no isolated decorative towers.
	for side in [-1.0, 1.0]:
		_box(castle, Vector3(side * 4.75, 3.8, -2.5), Vector3(1.0, 7.6, 6.5), stone)
		_box(castle, Vector3(side * 13.05, 2.6, -2.0), Vector3(2.0, 5.2, 7.0), stone)
	# Four detailed corner towers carry the masonry language from PR #9 into
	# the existing PR #8 keep-and-wing composition without replacing its layout.
	for sx in [-13.2, 13.2]:
		for sz in [-5.0, 4.2]:
			var tower_name := "CastleTower_%s_%s" % ["W" if sx < 0.0 else "E", "N" if sz < 0.0 else "S"]
			_build_castle_tower(castle, tower_name, Vector3(sx, 0.0, sz), 3.1, 10.2, roof_a, stone, trim, glass)
	# A modeled semicircular voussoir band gives the central entrance a readable
	# stone arch rather than another flat lintel.
	_build_castle_arch_ring(castle, Vector3(0.0, 4.55, 4.25), 1.25, 1.78, trim)

	# Grounded forecourt: broad landing, visible paving bands and a stair run.
	var forecourt := Node3D.new()
	forecourt.name = "CastleForecourt"
	forecourt.position = Vector3(0.0, 0.0, 7.0)
	castle.add_child(forecourt)
	_box(forecourt, Vector3(0.0, 0.16, 0.0), Vector3(25.0, 0.32, 7.0), Color("#777f76"))
	_box(forecourt, Vector3(0.0, 0.34, 0.0), Vector3(23.8, 0.08, 6.2), Color("#aaa58e"))
	for stripe in [-9.0, -4.5, 0.0, 4.5, 9.0]:
		_box(forecourt, Vector3(stripe, 0.42, 0.0), Vector3(0.08, 0.035, 5.8), Color("#d0c3a5"))
	for stair in range(7):
		_box(forecourt, Vector3(0.0, 0.12 + float(stair) * 0.16, 3.8 + float(stair) * 0.78),
			Vector3(5.8 - float(stair) * 0.32, 0.24, 0.86), Color("#a39b84"))

