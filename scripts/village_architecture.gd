extends Node3D
## Standalone, mobile-conscious Blockraft village architecture.
## Distinct house masses, genuine pitched roof meshes and connected civic space.

const STONE := Color("#78827d")
const STONE_LIGHT := Color("#b3b7a7")
const STONE_DARK := Color("#4b5956")
const MORTAR := Color("#5d6862")
const PLASTER := Color("#d5c29a")
const PLASTER_PALE := Color("#e6d7b8")
const TIMBER := Color("#60432f")
const TIMBER_LIGHT := Color("#8a6240")
const ROOF_RED := Color("#914b39")
const ROOF_LIGHT := Color("#b96d4c")
const ROOF_DARK := Color("#633b35")
const GLASS := Color("#f6c879")
const METAL := Color("#394b50")
const PATH := Color("#b49a72")
const GRASS := Color("#59794c")

var _materials: Dictionary = {}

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
	return rolling - valley_cut - river_channel - 0.35

func _ready() -> void:
	_build_village()

func _mat(color: Color, roughness: float = 0.86, emission: float = 0.0) -> StandardMaterial3D:
	var key := color.to_html() + ":" + str(roughness) + ":" + str(emission)
	if _materials.has(key):
		return _materials[key] as StandardMaterial3D
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = roughness
	if emission > 0.0:
		material.emission_enabled = true
		material.emission = color
		material.emission_energy_multiplier = emission
	_materials[key] = material
	return material

func _box(parent: Node3D, pos: Vector3, size: Vector3, color: Color, rotation: Vector3 = Vector3.ZERO, roughness: float = 0.86, glow: float = 0.0) -> MeshInstance3D:
	var instance := MeshInstance3D.new()
	var mesh := BoxMesh.new()
	mesh.size = size
	instance.mesh = mesh
	instance.position = pos
	instance.rotation = rotation
	instance.material_override = _mat(color, roughness, glow)
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	parent.add_child(instance)
	return instance

func _beam(parent: Node3D, a: Vector3, b: Vector3, thickness: float, color: Color) -> void:
	var delta := b - a
	var instance := _box(parent, (a + b) * 0.5, Vector3(thickness, thickness, delta.length()), color)
	instance.look_at(b, Vector3.UP)

func _build_village() -> void:
	var village := Node3D.new()
	village.name = "Village"
	village.position = Vector3(-1.5, _menu_terrain_height(-1.5, 0.5), 0.5)
	village.scale = Vector3.ONE * 1.30
	add_child(village)

	# A deliberately varied street plan: no repeated row of identical huts.
	_build_house(village, Vector3(10.0, 0.0, -3.0), 3.2, 3.0, 2.45, PLASTER, ROOF_RED, 0)
	_build_house(village, Vector3(15.0, 0.0, -7.0), 3.8, 3.4, 2.8, PLASTER_PALE, ROOF_DARK, 1)
	_build_house(village, Vector3(21.0, 0.0, -2.8), 3.1, 3.0, 2.35, Color("#c6ad82"), Color("#a45b42"), 2)
	_build_house(village, Vector3(26.0, 0.0, -7.5), 4.1, 3.5, 2.9, Color("#d9c8a5"), Color("#75443b"), 3)
	_build_house(village, Vector3(13.0, 0.0, -12.5), 3.0, 3.2, 2.3, Color("#bda985"), Color("#a95c43"), 4)
	_build_house(village, Vector3(22.0, 0.0, -13.0), 3.5, 3.1, 2.6, PLASTER_PALE, Color("#75453b"), 5)

	# Shared civic space, stone edging and a small market canopy.
	_box(village, Vector3(18.0, 0.10, -9.8), Vector3(9.5, 0.18, 3.2), PATH)
	_box(village, Vector3(18.0, 0.20, -9.8), Vector3(7.4, 0.10, 2.2), Color("#c6b18b"))
	_build_market_stall(village, Vector3(18.5, 0.0, -5.8))
	_build_well(village, Vector3(18.0, 0.0, -10.0))
	_build_lamp(village, Vector3(11.0, 0.0, -9.0))
	_build_lamp(village, Vector3(25.0, 0.0, -10.0))
	_build_garden(village, Vector3(8.0, 0.0, -12.0))
	_build_garden(village, Vector3(28.8, 0.0, -2.5))
	_build_fence(village, Vector3(15.0, 0.0, -15.0), 8.0)

func _roof_surface(parent: Node3D, node_name: String, a: Vector3, b: Vector3, c: Vector3, d: Vector3, color: Color) -> MeshInstance3D:
	# A thin, double-sided roof plane with a true ridge/eave profile.
	var vertices := PackedVector3Array([a, b, c, d])
	var normal := (b - a).cross(c - a).normalized()
	var normals := PackedVector3Array([normal, normal, normal, normal])
	var indices := PackedInt32Array([0, 1, 2, 0, 2, 3])
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var instance := MeshInstance3D.new()
	instance.name = node_name
	instance.mesh = mesh
	var roof_material := _mat(color, 0.92)
	roof_material.cull_mode = BaseMaterial3D.CULL_DISABLED
	instance.material_override = roof_material
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	parent.add_child(instance)
	return instance

func _gable_end(parent: Node3D, node_name: String, half_width: float, base_y: float, ridge_y: float, z: float, color: Color) -> MeshInstance3D:
	var vertices := PackedVector3Array([
		Vector3(-half_width, base_y, z),
		Vector3(0.0, ridge_y, z),
		Vector3(half_width, base_y, z)
	])
	var normal := (vertices[1] - vertices[0]).cross(vertices[2] - vertices[0]).normalized()
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = PackedVector3Array([normal, normal, normal])
	arrays[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2])
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var instance := MeshInstance3D.new()
	instance.name = node_name
	instance.mesh = mesh
	var gable_material := _mat(color, 0.94)
	gable_material.cull_mode = BaseMaterial3D.CULL_DISABLED
	instance.material_override = gable_material
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(instance)
	return instance

func _build_house(parent: Node3D, center: Vector3, width: float, depth: float, wall_height: float, wall_color: Color, roof_color: Color, variant: int) -> void:
	var house := Node3D.new()
	house.position = center
	house.name = "House_%02d" % variant
	parent.add_child(house)
	var rise := width * 0.34
	var front := depth * 0.5 + 0.035
	_box(house, Vector3(0.0, 0.22, 0.0), Vector3(width + 0.38, 0.44, depth + 0.38), STONE_DARK)
	_box(house, Vector3(0.0, wall_height * 0.5 + 0.38, 0.0), Vector3(width, wall_height, depth), wall_color)
	_box(house, Vector3(0.0, 0.55, front), Vector3(width + 0.12, 0.16, 0.12), STONE_LIGHT)

	# Exposed half-timber frame gives each facade a legible, crafted silhouette.
	for x in [-width * 0.46, width * 0.46]:
		_box(house, Vector3(x, wall_height * 0.5 + 0.38, front + 0.07), Vector3(0.16, wall_height + 0.08, 0.14), TIMBER)
	_box(house, Vector3(0.0, wall_height + 0.30, front + 0.07), Vector3(width + 0.18, 0.18, 0.14), TIMBER)
	_box(house, Vector3(0.0, 0.78, front + 0.08), Vector3(width + 0.12, 0.14, 0.14), TIMBER)
	_box(house, Vector3(-width * 0.25, wall_height * 0.62 + 0.38, front + 0.08), Vector3(width * 0.34, 0.12, 0.12), TIMBER_LIGHT, Vector3(0.0, 0.0, -0.42))
	_box(house, Vector3(width * 0.25, wall_height * 0.62 + 0.38, front + 0.08), Vector3(width * 0.34, 0.12, 0.12), TIMBER_LIGHT, Vector3(0.0, 0.0, 0.42))

	# Recessed door, stone lintel and warm divided windows.
	_box(house, Vector3(0.0, 1.05, front + 0.095), Vector3(0.78, 1.55, 0.10), TIMBER)
	_box(house, Vector3(0.0, 1.82, front + 0.16), Vector3(0.94, 0.16, 0.18), STONE_LIGHT)
	_box(house, Vector3(0.27, 1.02, front + 0.16), Vector3(0.06, 0.08, 0.05), Color("#e2bd70"), Vector3.ZERO, 0.4)
	for side in [-1.0, 1.0]:
		var wx: float = float(side) * width * 0.29
		_box(house, Vector3(wx, 1.63, front + 0.105), Vector3(0.74, 0.82, 0.10), TIMBER)
		_box(house, Vector3(wx, 1.63, front + 0.17), Vector3(0.54, 0.62, 0.045), GLASS, Vector3.ZERO, 0.28, 0.38)
		_box(house, Vector3(wx, 1.63, front + 0.20), Vector3(0.075, 0.70, 0.04), TIMBER)
		_box(house, Vector3(wx, 1.63, front + 0.20), Vector3(0.62, 0.075, 0.04), TIMBER)
		_box(house, Vector3(wx - side * 0.48, 1.63, front + 0.12), Vector3(0.16, 0.90, 0.12), TIMBER_LIGHT)
		_box(house, Vector3(wx + side * 0.48, 1.63, front + 0.12), Vector3(0.16, 0.90, 0.12), TIMBER_LIGHT)

	# True pitched roof planes meet at a ridge; varied eaves and gable ends
	# replace the old pair of intersecting rotated cuboids.
	var eave_y := wall_height + 0.38
	var ridge_y := eave_y + rise
	var eave_x := width * 0.5 + 0.34
	var roof_front := -depth * 0.5 - 0.36
	var roof_back := depth * 0.5 + 0.36
	_roof_surface(house, "RoofSlope_Left", Vector3(-eave_x, eave_y, roof_front), Vector3(0.0, ridge_y, roof_front), Vector3(0.0, ridge_y, roof_back), Vector3(-eave_x, eave_y, roof_back), roof_color)
	_roof_surface(house, "RoofSlope_Right", Vector3(0.0, ridge_y, roof_front), Vector3(eave_x, eave_y, roof_front), Vector3(eave_x, eave_y, roof_back), Vector3(0.0, ridge_y, roof_back), roof_color.darkened(0.10))
	_gable_end(house, "FrontGable", width * 0.5, eave_y, ridge_y, roof_front + 0.025, wall_color.darkened(0.04))
	_gable_end(house, "RearGable", width * 0.5, eave_y, ridge_y, roof_back - 0.025, wall_color.darkened(0.08))
	_box(house, Vector3(0.0, ridge_y + 0.10, 0.0), Vector3(0.24, 0.22, depth + 0.88), ROOF_DARK)
	var angle := atan2(rise, width * 0.5 + 0.34)
	for z_index in range(6):
		var z := -depth * 0.48 + float(z_index) * depth * 0.192
		for side in [-1.0, 1.0]:
			var t := 0.18 + float(z_index % 2) * 0.035
			var tile_x := float(side) * eave_x * t
			var tile_y := ridge_y - rise * t + 0.055
			var tile := _box(house, Vector3(tile_x, tile_y, z), Vector3(0.075, 0.045, 0.12), ROOF_LIGHT if z_index % 2 == 0 else roof_color.lightened(0.12), Vector3(0.0, 0.0, angle * float(side)))
			tile.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# Exposed rafter tails make the eaves visibly supported rather than floating.
	for side in [-1.0, 1.0]:
		for z in [-depth * 0.42, depth * 0.0, depth * 0.42]:
			_beam(house, Vector3(float(side) * width * 0.5, eave_y - 0.10, z), Vector3(float(side) * (width * 0.5 + 0.34), eave_y - 0.10, z), 0.10, TIMBER)
	_box(house, Vector3(0.0, wall_height + 0.38 + rise * 0.55, depth * 0.5 + 0.40), Vector3(width + 0.48, 0.18, 0.16), TIMBER)
	_box(house, Vector3(0.0, wall_height + 0.38 + rise * 0.55, -depth * 0.5 - 0.40), Vector3(width + 0.48, 0.18, 0.16), TIMBER)

	# Gable infill and decorative truss on the street-facing end.
	for row in range(3):
		var span := width * (0.66 - float(row) * 0.20)
		_box(house, Vector3(0.0, wall_height + 0.55 + float(row) * rise * 0.23, front + 0.08), Vector3(span, 0.10, 0.10), TIMBER_LIGHT)
	_box(house, Vector3(0.0, wall_height + 0.65, front + 0.10), Vector3(0.12, rise * 0.72, 0.12), TIMBER)

	# A chimney with a projecting cap makes the skyline less repetitive.
	var chimney_x := -width * 0.30 if variant % 2 == 0 else width * 0.30
	_box(house, Vector3(chimney_x, wall_height + rise * 0.72 + 0.75, -depth * 0.18), Vector3(0.52, 1.8, 0.56), STONE)
	_box(house, Vector3(chimney_x, wall_height + rise * 0.72 + 1.70, -depth * 0.18), Vector3(0.72, 0.18, 0.76), STONE_LIGHT)
	_box(house, Vector3(chimney_x, wall_height + rise * 0.72 + 1.82, -depth * 0.18), Vector3(0.30, 0.10, 0.34), ROOF_DARK)

	# Small side awning and wall lantern.
	_box(house, Vector3(width * 0.50 + 0.05, 1.95, 0.0), Vector3(0.18, 1.8, depth * 0.72), TIMBER)
	_box(house, Vector3(0.0, 2.25, front + 0.25), Vector3(0.18, 0.42, 0.16), GLASS, Vector3.ZERO, 0.25, 0.75)

func _build_market_stall(parent: Node3D, center: Vector3) -> void:
	var stall := Node3D.new()
	stall.position = center
	stall.name = "MarketStall"
	parent.add_child(stall)
	for x in [-1.25, 1.25]:
		for z in [-0.72, 0.72]:
			_box(stall, Vector3(x, 1.25, z), Vector3(0.14, 2.5, 0.14), TIMBER)
	_box(stall, Vector3(0.0, 2.55, 0.0), Vector3(3.1, 0.18, 2.0), TIMBER)
	for stripe in range(7):
		var x := -1.35 + float(stripe) * 0.45
		_box(stall, Vector3(x, 2.78, 0.0), Vector3(0.44, 0.32, 2.15), Color("#d6bd91") if stripe % 2 == 0 else Color("#a64e40"))
	_box(stall, Vector3(0.0, 1.15, 0.78), Vector3(2.8, 0.16, 0.16), TIMBER_LIGHT)
	for x in [-0.7, 0.0, 0.7]:
		_box(stall, Vector3(x, 0.92, 0.0), Vector3(0.46, 0.24, 0.42), Color("#a87542"))

func _build_well(parent: Node3D, center: Vector3) -> void:
	var well := Node3D.new()
	well.position = center
	well.name = "VillageWell"
	parent.add_child(well)
	_box(well, Vector3(0.0, 0.45, 0.0), Vector3(1.65, 0.9, 1.65), STONE_DARK)
	_box(well, Vector3(0.0, 0.96, 0.0), Vector3(1.82, 0.16, 1.82), STONE_LIGHT)
	_box(well, Vector3(0.0, 0.93, 0.0), Vector3(1.28, 0.08, 1.28), Color("#315b68"), Vector3.ZERO, 0.25)
	for x in [-0.82, 0.82]:
		_box(well, Vector3(x, 1.85, 0.0), Vector3(0.16, 1.8, 0.16), TIMBER)
	_box(well, Vector3(0.0, 2.78, 0.0), Vector3(2.05, 0.16, 1.75), ROOF_RED)
	_box(well, Vector3(0.0, 2.96, 0.0), Vector3(1.25, 0.14, 1.1), ROOF_DARK)
	_box(well, Vector3(0.0, 1.8, 0.0), Vector3(0.10, 1.45, 0.10), TIMBER_LIGHT)

func _build_lamp(parent: Node3D, pos: Vector3) -> void:
	var lamp := Node3D.new()
	lamp.position = pos
	lamp.name = "StreetLantern"
	parent.add_child(lamp)
	_box(lamp, Vector3(0.0, 1.25, 0.0), Vector3(0.14, 2.5, 0.14), TIMBER)
	_box(lamp, Vector3(0.0, 2.48, 0.0), Vector3(0.48, 0.12, 0.48), METAL)
	_box(lamp, Vector3(0.0, 2.18, 0.0), Vector3(0.30, 0.42, 0.30), GLASS, Vector3.ZERO, 0.24, 1.1)
	_box(lamp, Vector3(0.0, 2.43, 0.0), Vector3(0.55, 0.12, 0.55), TIMBER)

func _build_garden(parent: Node3D, center: Vector3) -> void:
	var garden := Node3D.new()
	garden.position = center
	garden.name = "KitchenGarden"
	parent.add_child(garden)
	_box(garden, Vector3(0.0, 0.12, 0.0), Vector3(2.6, 0.22, 2.0), Color("#654b35"))
	for row in range(3):
		for col in range(4):
			var x := -0.82 + float(col) * 0.55
			var z := -0.55 + float(row) * 0.55
			_box(garden, Vector3(x, 0.38, z), Vector3(0.28, 0.42, 0.28), Color("#527d43") if (row + col) % 2 == 0 else Color("#77944a"))
	_box(garden, Vector3(0.0, 0.35, 0.95), Vector3(2.8, 0.42, 0.12), TIMBER_LIGHT)

func _build_fence(parent: Node3D, center: Vector3, length: float) -> void:
	var fence := Node3D.new()
	fence.position = center
	fence.name = "VillageFence"
	parent.add_child(fence)
	var count := int(length / 0.8)
	for i in range(count + 1):
		var x := -length * 0.5 + float(i) * 0.8
		_box(fence, Vector3(x, 0.65, 0.0), Vector3(0.12, 1.3, 0.12), TIMBER)
	for y in [0.42, 0.92]:
		_box(fence, Vector3(0.0, y, 0.0), Vector3(length, 0.12, 0.12), TIMBER_LIGHT)

