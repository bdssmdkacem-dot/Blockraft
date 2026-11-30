extends Node3D
## Complete replacement for the former voxel-block footbridge.
## A timber deck, longitudinal girders, transverse joists and paired arched
## side trusses are rendered as individual low-poly members. A single static
## deck collider guarantees a continuous three-lane walking surface.

const DECK_TOP := 4.0
const DECK_Z_START := -23.5
const DECK_Z_END := -10.5
const DECK_LENGTH := DECK_Z_END - DECK_Z_START
const DECK_WIDTH := 3.65

var wood_dark: StandardMaterial3D
var wood_mid: StandardMaterial3D
var wood_light: StandardMaterial3D
var iron: StandardMaterial3D
var stone: StandardMaterial3D

func build() -> void:
	set_meta("design", "timber_truss_replacement")
	set_meta("version", 1)
	_build_materials()
	_build_deck_and_collision()
	_build_underframe()
	_build_trusses()
	_build_abutments()
	print("BRIDGE_TRUSS_GEOMETRY: deck_planks=11 girders=3 joists=10 paired_trusses=2 arch_segments=16")

func _build_materials() -> void:
	wood_dark = _material(Color("#49301f"), 0.94)
	wood_mid = _material(Color("#80532f"), 0.9)
	wood_light = _material(Color("#ad7b49"), 0.88)
	iron = _material(Color("#454d50"), 0.72, 0.35)
	stone = _material(Color("#777b78"), 0.96)

func _material(color: Color, roughness: float, metallic: float = 0.0) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = roughness
	material.metallic = metallic
	return material

func _box_mesh(parent: Node, label: String, size: Vector3, position: Vector3, material: Material, rotation: Vector3 = Vector3.ZERO) -> MeshInstance3D:
	var instance := MeshInstance3D.new()
	instance.name = label
	var mesh := BoxMesh.new()
	mesh.size = size
	instance.mesh = mesh
	instance.material_override = material
	instance.position = position
	instance.rotation = rotation
	parent.add_child(instance)
	return instance

func _beam_between(parent: Node, label: String, start: Vector3, finish: Vector3, thickness: float, material: Material) -> void:
	var direction := finish - start
	var length := direction.length()
	if length <= 0.001:
		return
	var instance := _box_mesh(parent, label, Vector3(thickness, thickness, length), (start + finish) * 0.5, material)
	var up_axis := Vector3.FORWARD if absf(direction.normalized().dot(Vector3.UP)) > 0.98 else Vector3.UP
	instance.look_at(finish, up_axis)

func _build_deck_and_collision() -> void:
	var body := StaticBody3D.new()
	body.name = "DeckCollision"
	body.collision_layer = 1
	body.collision_mask = 0
	add_child(body)
	var collision := CollisionShape3D.new()
	collision.name = "ContinuousThreeLaneDeck"
	var shape := BoxShape3D.new()
	shape.size = Vector3(DECK_WIDTH, 0.24, DECK_LENGTH)
	collision.shape = shape
	collision.position = Vector3(0.0, DECK_TOP - 0.12, (DECK_Z_START + DECK_Z_END) * 0.5)
	body.add_child(collision)
	# Eleven longitudinal hardwood planks create a readable walking surface.
	var plank_count := 11
	var plank_width := 0.30
	var gap := 0.025
	var total := float(plank_count) * plank_width + float(plank_count - 1) * gap
	for index in range(plank_count):
		var x := -total * 0.5 + plank_width * 0.5 + float(index) * (plank_width + gap)
		var tint := wood_light if index % 3 == 0 else wood_mid
		_box_mesh(self, "DeckPlank_%02d" % index, Vector3(plank_width, 0.12, DECK_LENGTH - 0.12), Vector3(x, DECK_TOP - 0.055, (DECK_Z_START + DECK_Z_END) * 0.5), tint)
	# End fascia closes the deck edges and gives the timber platform a finished profile.
	for side in [-1.0, 1.0]:
		_box_mesh(self, "DeckFascia_%s" % str(side), Vector3(0.16, 0.24, DECK_LENGTH), Vector3(side * 1.79, DECK_TOP - 0.12, (DECK_Z_START + DECK_Z_END) * 0.5), wood_dark)

func _build_underframe() -> void:
	# Three full-length girders carry the deck; ten transverse joists tie them together.
	for girder_x in [-1.45, 0.0, 1.45]:
		_box_mesh(self, "LongitudinalGirder_%s" % str(girder_x), Vector3(0.25, 0.42, DECK_LENGTH - 0.3), Vector3(girder_x, 3.67, (DECK_Z_START + DECK_Z_END) * 0.5), wood_dark)
	for index in range(10):
		var z := DECK_Z_START + 0.55 + float(index) * 1.28
		_box_mesh(self, "TransverseJoist_%02d" % index, Vector3(3.72, 0.24, 0.22), Vector3(0.0, 3.78, z), wood_mid)
	# Exposed diagonal knee braces make the load path legible at both ends.
	for side in [-1.0, 1.0]:
		for z in [-22.6, -11.4]:
			_beam_between(self, "KneeBrace_%s_%s" % [str(side), str(z)], Vector3(side * 1.45, 3.72, z), Vector3(side * 1.72, 4.85, z + (0.65 if z < -17.0 else -0.65)), 0.18, wood_dark)

func _arch_height(z: float) -> float:
	var t := clampf((DECK_Z_START - z) / DECK_LENGTH, 0.0, 1.0)
	return 5.15 + 1.05 * sin(PI * t)

func _build_trusses() -> void:
	for side in [-1.0, 1.0]:
		var x: float = float(side) * 1.86
		# Continuous lower chord and segmented raised arch chord.
		_box_mesh(self, "TrussLowerChord_%s" % str(side), Vector3(0.18, 0.22, DECK_LENGTH), Vector3(x, 4.22, (DECK_Z_START + DECK_Z_END) * 0.5), wood_dark)
		for index in range(8):
			var z0 := DECK_Z_START + float(index) * (DECK_LENGTH / 8.0)
			var z1 := DECK_Z_START + float(index + 1) * (DECK_LENGTH / 8.0)
			_beam_between(self, "ArchChord_%s_%02d" % [str(side), index], Vector3(x, _arch_height(z0), z0), Vector3(x, _arch_height(z1), z1), 0.22, wood_mid)
		# Five vertical hangers and four alternating diagonal braces per side.
		for index in range(5):
			var t := float(index) / 4.0
			var z := lerpf(DECK_Z_START + 0.65, DECK_Z_END - 0.65, t)
			_beam_between(self, "TrussHanger_%s_%02d" % [str(side), index], Vector3(x, 4.28, z), Vector3(x, _arch_height(z) - 0.12, z), 0.13, wood_light)
		for index in range(4):
			var z0 := DECK_Z_START + 1.2 + float(index) * 2.65
			var z1 := z0 + 2.15
			var upper_z := z0 + 1.1
			_beam_between(self, "TrussDiagonal_%s_%02d" % [str(side), index], Vector3(x, 4.34, z0), Vector3(x, _arch_height(upper_z) - 0.16, upper_z), 0.16, wood_dark)
		# Handrail cap follows the arch at human height without crossing the walkway.
		for index in range(8):
			var z0 := DECK_Z_START + float(index) * (DECK_LENGTH / 8.0)
			var z1 := DECK_Z_START + float(index + 1) * (DECK_LENGTH / 8.0)
			_beam_between(self, "OuterHandrail_%s_%02d" % [str(side), index], Vector3(x, _arch_height(z0) + 0.18, z0), Vector3(x, _arch_height(z1) + 0.18, z1), 0.12, wood_light)
		# Forged iron straps at truss joints add restrained structural detailing.
		for z in [-22.8, -19.5, -16.2, -12.9, -11.0]:
			_box_mesh(self, "IronJoint_%s_%s" % [str(side), str(z)], Vector3(0.205, 0.28, 0.08), Vector3(x + side * 0.012, _arch_height(z), z), iron)

func _build_abutments() -> void:
	for z in [DECK_Z_START + 0.18, DECK_Z_END - 0.18]:
		for side in [-1.0, 1.0]:
			_box_mesh(self, "StoneAbutment_%s_%s" % [str(side), str(z)], Vector3(0.48, 0.72, 0.7), Vector3(side * 1.63, 3.62, z), stone)
			_box_mesh(self, "TimberBearing_%s_%s" % [str(side), str(z)], Vector3(0.34, 0.16, 0.5), Vector3(side * 1.48, 4.05, z), wood_dark)
