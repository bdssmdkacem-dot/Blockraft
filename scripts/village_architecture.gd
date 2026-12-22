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
	var height := rolling - valley_cut - river_channel - 0.35
	# Match the menu's broad civic paving bench and curved connecting lane;
	# both this architecture and the visual terrain sample the same field.
	var market_offset := Vector2(x, z) - Vector2(17.82, 12.15)
	if absf(market_offset.x) <= 8.0 and absf(market_offset.y) <= 5.8:
		return 0.055
	var lane_start := Vector2(17.82, 17.67)
	var lane_end := Vector2(30.93, -11.03)
	var lane_delta := lane_end - lane_start
	var lane_t := clampf((Vector2(x, z) - lane_start).dot(lane_delta) / lane_delta.length_squared(), 0.0, 1.0)
	if Vector2(x, z).distance_to(lane_start + lane_delta * lane_t) <= 2.7:
		return 0.055
	return height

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

func _village_ground_offset(village: Node3D, local_position: Vector3) -> float:
	var world_x := village.position.x + local_position.x * village.scale.x
	var world_z := village.position.z + local_position.z * village.scale.z
	return (_menu_terrain_height(world_x, world_z) - village.position.y) / village.scale.y


func _build_village() -> void:
	var village := Node3D.new()
	village.name = "Village"
	village.position = Vector3(-1.5, _menu_terrain_height(-1.5, 0.5), 0.5)
	village.scale = Vector3.ONE * 1.30
	add_child(village)

	# Four neighbourhoods contain nine distinct authored buildings. Each
	# building is individually seated against the same continuous terrain field.
	var group_specs := [
		{
			"name": "CottageQuarter", "style": 0,
			"positions": [Vector3(6.0, 0.0, 1.5), Vector3(11.0, 0.0, -5.5), Vector3(5.5, 0.0, -12.5)],
			"rotations": [0.0, -0.12, 0.10]
		},
		{
			"name": "LonghouseQuarter", "style": 1,
			"positions": [Vector3(16.5, 0.0, 2.0), Vector3(21.0, 0.0, -6.5), Vector3(15.0, 0.0, -15.0)],
			"rotations": [0.08, -0.08, 0.16]
		},
		{
			"name": "StoneHallQuarter", "style": 2,
			"positions": [Vector3(27.0, 0.0, -1.0)],
			"rotations": [-0.08]
		},
		{
			"name": "StoneCottageQuarter", "style": 3,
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
			var house: Node3D
			match int(group_spec["style"]):
				0:
					house = _build_house(group, house_position, 3.2, 3.0, 2.45, PLASTER, ROOF_RED, house_index, "Roof_Gable")
				1:
					house = _build_house(group, house_position, 3.8, 3.4, 2.8, PLASTER_PALE, ROOF_DARK, house_index, "Roof_Hipped")
				2:
					house = _build_house(group, house_position, 4.85, 3.75, 3.0, Color("#c6ad82"), Color("#56636a"), house_index, "Roof_Guildhall")
				_:
					house = _build_house(group, house_position, 3.35, 2.82, 2.5, Color("#d9c8a5"), Color("#75443b"), house_index, "Roof_StoneCottage")
			house.name = "%s_%02d" % [group.name, house_index + 1]
			house.set_meta("architecture_style", int(group_spec["style"]))
			house.rotation.y = float(rotations[house_index])
			house.position.y = _village_ground_offset(village, house_position)
			var footing := house.get_node_or_null("Footprint") as MeshInstance3D
			if footing:
				footing.position.y = 0.10
				footing.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

	# The market sits in the north-east village forecourt at the same flattened
	# ground bench sampled by TerrainArtPass and the menu road.
	var market := Node3D.new()
	market.name = "VillageMarketSquare"
	market.position = Vector3(14.86, _village_ground_offset(village, Vector3(14.86, 0.0, 8.96)), 8.96)
	village.add_child(market)
	_box(market, Vector3.ZERO, Vector3(11.2, 0.18, 8.0), STONE_DARK)
	_box(market, Vector3(0.0, 0.12, 0.0), Vector3(10.75, 0.10, 7.55), PATH)
	for x in [-4.95, 4.95]:
		_box(market, Vector3(x, 0.20, 0.0), Vector3(0.075, 0.04, 7.15), PLASTER_PALE)
	for z in [-3.45, 3.45]:
		_box(market, Vector3(0.0, 0.20, z), Vector3(10.4, 0.04, 0.075), PLASTER_PALE)
	for row in range(5):
		for col in range(6):
			_box(market, Vector3(-2.38 + float(col) * 0.95, 0.21, -1.9 + float(row) * 0.95),
				Vector3(0.83, 0.035, 0.83), PATH if (row + col) % 2 == 0 else Color("#c6b18b"))
	_build_market_stall(market, Vector3(0.5, 0.20, 3.0))
	_build_well(market, Vector3(0.0, 0.20, -0.25))
	_build_lamp(market, Vector3(-4.2, 0.20, -2.4))
	_build_lamp(market, Vector3(4.2, 0.20, 2.5))

	# A small green commons and an open fence define a second village scale.
	var commons := Node3D.new()
	commons.name = "CottageCommons"
	commons.position = Vector3(6.0, _village_ground_offset(village, Vector3(6.0, 0.0, -7.0)), -7.0)
	village.add_child(commons)
	_box(commons, Vector3.ZERO, Vector3(6.0, 0.10, 5.2), GRASS)
	for side in [-1.0, 1.0]:
		for segment in range(4):
			_box(commons, Vector3(side * 3.05, 0.25, -1.55 + float(segment) * 1.02),
				Vector3(0.12, 0.42, 0.12), TIMBER)
		_box(commons, Vector3(side * 3.05, 0.48, 0.0), Vector3(0.12, 0.08, 3.65), TIMBER_LIGHT)
	for garden_position in [Vector3(-0.8, 0.0, -2.6), Vector3(25.0, 0.0, -2.5)]:
		_build_garden(village, garden_position)
	_build_fence(village, Vector3(15.0, _village_ground_offset(village, Vector3(15.0, 0.0, -15.0)), -15.0), 8.0)

	# The lane network is made from short, overlapping stone segments so it
	# follows the settlement's curved footprint without a single raised slab.
	var lane := Node3D.new()
	lane.name = "VillageLaneNetwork"
	village.add_child(lane)
	var route_points: Array[Vector3] = []
	for step in range(26):
		var t := float(step) / 25.0
		route_points.append(Vector3(14.0 + t * 11.0 + sin(t * PI) * 0.8, 0.0, 11.5 - t * 27.0))
	for step in range(route_points.size() - 1):
		var a: Vector3 = route_points[step]
		var b: Vector3 = route_points[step + 1]
		var midpoint := (a + b) * 0.5
		var segment := _box(lane, midpoint + Vector3(0.0, _village_ground_offset(village, midpoint) + 0.10, 0.0),
			Vector3(2.4, 0.12, a.distance_to(b) + 0.22), PATH if step % 3 else Color("#c6b18b"))
		segment.rotation.y = atan2(b.x - a.x, b.z - a.z)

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

func _continuous_roof(parent: Node3D, roof_name: String, half_width: float,
		half_depth: float, eave_y: float, ridge_y: float, roof_color_a: Color,
		roof_color_b: Color) -> MeshInstance3D:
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
	roof.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	parent.add_child(roof)
	return roof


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

func _build_house(parent: Node3D, center: Vector3, width: float, depth: float, wall_height: float, wall_color: Color, roof_color: Color, variant: int, roof_name: String) -> Node3D:
	var house := Node3D.new()
	house.position = center
	house.name = "House_%02d" % variant
	parent.add_child(house)
	var rise := width * 0.34
	var front := depth * 0.5 + 0.035
	var footprint := _box(house, Vector3(0.0, 0.22, 0.0), Vector3(width + 0.38, 0.44, depth + 0.38), STONE_DARK)
	footprint.name = "Footprint"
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
	_continuous_roof(house, roof_name, eave_x, (roof_back - roof_front) * 0.5,
		eave_y, ridge_y, roof_color, roof_color.darkened(0.10))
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
	return house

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

