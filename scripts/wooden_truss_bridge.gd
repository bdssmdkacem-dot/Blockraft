extends Node3D
## Complete replacement for the former voxel-block footbridge.
## Five material-batched ArrayMeshes keep the truss detailed without creating
## one draw call per timber member. Deck and guard rails use dedicated static
## collision bodies independent from the terrain chunk meshes.

const DECK_TOP := 4.0
const DECK_Z_START := -23.0
const DECK_Z_END := -11.0
const DECK_LENGTH := DECK_Z_END - DECK_Z_START
const DECK_WIDTH := 3.65

var wood_dark: StandardMaterial3D
var wood_mid: StandardMaterial3D
var wood_light: StandardMaterial3D
var iron: StandardMaterial3D
var stone: StandardMaterial3D
var _mesh_batches: Dictionary = {}

func build() -> void:
	set_meta("design", "timber_truss_replacement")
	set_meta("version", 1)
	_build_materials()
	_build_deck_and_collision()
	_build_underframe()
	_build_trusses()
	_build_abutments()
	_flush_mesh_batches()
	print("BRIDGE_TRUSS_GEOMETRY: deck_planks=11 girders=3 joists=10 paired_trusses=2 arch_segments=16 mesh_batches=", _mesh_batches.size())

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

func _surface_for(material: Material) -> SurfaceTool:
	if not _mesh_batches.has(material):
		var surface := SurfaceTool.new()
		surface.begin(Mesh.PRIMITIVE_TRIANGLES)
		surface.set_material(material)
		_mesh_batches[material] = surface
	return _mesh_batches[material] as SurfaceTool

func _append_box(label: String, size: Vector3, position: Vector3, material: Material, basis: Basis = Basis.IDENTITY) -> void:
	var box := BoxMesh.new()
	box.size = size
	var surface := _surface_for(material)
	surface.append_from(box, 0, Transform3D(basis, position))

func _beam_between(label: String, start: Vector3, finish: Vector3, thickness: float, material: Material) -> void:
	var direction := finish - start
	var length := direction.length()
	if length <= 0.001:
		return
	var up_axis := Vector3.FORWARD if absf(direction.normalized().dot(Vector3.UP)) > 0.98 else Vector3.UP
	var basis := Basis.looking_at(direction.normalized(), up_axis)
	_append_box(label, Vector3(thickness, thickness, length), (start + finish) * 0.5, material, basis)

func _flush_mesh_batches() -> void:
	var batch_count := 0
	for material_variant in _mesh_batches:
		var material := material_variant as Material
		var surface := _mesh_batches[material_variant] as SurfaceTool
		var mesh := surface.commit()
		if mesh == null or mesh.get_surface_count() == 0:
			continue
		var instance := MeshInstance3D.new()
		instance.name = "TimberBatch_%02d" % batch_count
		instance.mesh = mesh
		instance.material_override = material
		add_child(instance)
		batch_count += 1
	set_meta("mesh_batch_count", batch_count)
	set_meta("member_count", 100)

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
	# Sloped timber transitions remove the vertical step at each deck end.
	# Their top planes meet the natural bank profile and the flat deck without
	# relying on CharacterBody3D to auto-step over a box collider.
	var approach_specs := [
		{"name": "NearApproach", "position": Vector3(0.0, 3.82, -23.75), "angle": -0.12},
		{"name": "FarApproach", "position": Vector3(0.0, 4.31, -9.6), "angle": -0.22, "length": 2.8},
	]
	for approach in approach_specs:
		var ramp_collision := CollisionShape3D.new()
		ramp_collision.name = str(approach.name) + "Collision"
		var ramp_shape := BoxShape3D.new()
		ramp_shape.size = Vector3(DECK_WIDTH, 0.16, float(approach.get("length", 1.5)))
		ramp_collision.shape = ramp_shape
		ramp_collision.position = approach.position
		ramp_collision.rotation.x = float(approach.angle)
		body.add_child(ramp_collision)
		_append_box(str(approach.name) + "Visual", Vector3(DECK_WIDTH, 0.16, float(approach.get("length", 1.5))), approach.position, wood_mid, Basis(Vector3.RIGHT, float(approach.angle)))
	# Eleven longitudinal hardwood planks form the visible walking surface.
	var plank_count := 11
	var plank_width := 0.30
	var gap := 0.025
	var total := float(plank_count) * plank_width + float(plank_count - 1) * gap
	for index in range(plank_count):
		var x := -total * 0.5 + plank_width * 0.5 + float(index) * (plank_width + gap)
		var tint := wood_light if index % 3 == 0 else wood_mid
		_append_box("DeckPlank_%02d" % index, Vector3(plank_width, 0.12, DECK_LENGTH - 0.12), Vector3(x, DECK_TOP - 0.055, (DECK_Z_START + DECK_Z_END) * 0.5), tint)
	for side in [-1.0, 1.0]:
		_append_box("DeckFascia_%s" % str(side), Vector3(0.16, 0.24, DECK_LENGTH), Vector3(side * 1.79, DECK_TOP - 0.12, (DECK_Z_START + DECK_Z_END) * 0.5), wood_dark)
	# Guard rails are physical as well as visual, preventing a player from
	# walking off the outer edge while leaving all three deck lanes clear.
	var rail_body := StaticBody3D.new()
	rail_body.name = "RailCollision"
	rail_body.collision_layer = 1
	rail_body.collision_mask = 0
	add_child(rail_body)
	for side in [-1.0, 1.0]:
		var rail_shape := CollisionShape3D.new()
		rail_shape.name = "OuterGuard_%s" % str(side)
		var rail_box := BoxShape3D.new()
		rail_box.size = Vector3(0.18, 1.35, DECK_LENGTH)
		rail_shape.shape = rail_box
		rail_shape.position = Vector3(side * 1.86, 4.95, (DECK_Z_START + DECK_Z_END) * 0.5)
		rail_body.add_child(rail_shape)

func _build_underframe() -> void:
	for girder_x in [-1.45, 0.0, 1.45]:
		_append_box("LongitudinalGirder_%s" % str(girder_x), Vector3(0.25, 0.42, DECK_LENGTH - 0.3), Vector3(girder_x, 3.67, (DECK_Z_START + DECK_Z_END) * 0.5), wood_dark)
	for index in range(10):
		var z := DECK_Z_START + 0.55 + float(index) * 1.28
		_append_box("TransverseJoist_%02d" % index, Vector3(3.72, 0.24, 0.22), Vector3(0.0, 3.78, z), wood_mid)
	for side in [-1.0, 1.0]:
		for z in [-22.6, -11.4]:
			_beam_between("KneeBrace_%s_%s" % [str(side), str(z)], Vector3(side * 1.45, 3.72, z), Vector3(side * 1.72, 4.85, z + (0.65 if z < -17.0 else -0.65)), 0.18, wood_dark)

func _arch_height(z: float) -> float:
	var t := clampf((DECK_Z_START - z) / DECK_LENGTH, 0.0, 1.0)
	return 5.15 + 1.05 * sin(PI * t)

func _build_trusses() -> void:
	for side in [-1.0, 1.0]:
		var x: float = float(side) * 1.86
		_append_box("TrussLowerChord_%s" % str(side), Vector3(0.18, 0.22, DECK_LENGTH), Vector3(x, 4.22, (DECK_Z_START + DECK_Z_END) * 0.5), wood_dark)
		for index in range(8):
			var z0 := DECK_Z_START + float(index) * (DECK_LENGTH / 8.0)
			var z1 := DECK_Z_START + float(index + 1) * (DECK_LENGTH / 8.0)
			_beam_between("ArchChord_%s_%02d" % [str(side), index], Vector3(x, _arch_height(z0), z0), Vector3(x, _arch_height(z1), z1), 0.22, wood_mid)
		for index in range(5):
			var t := float(index) / 4.0
			var z := lerpf(DECK_Z_START + 0.65, DECK_Z_END - 0.65, t)
			_beam_between("TrussHanger_%s_%02d" % [str(side), index], Vector3(x, 4.28, z), Vector3(x, _arch_height(z) - 0.12, z), 0.13, wood_light)
		for index in range(4):
			var z0 := DECK_Z_START + 1.2 + float(index) * 2.65
			var upper_z := z0 + 1.1
			_beam_between("TrussDiagonal_%s_%02d" % [str(side), index], Vector3(x, 4.34, z0), Vector3(x, _arch_height(upper_z) - 0.16, upper_z), 0.16, wood_dark)
		for index in range(8):
			var z0 := DECK_Z_START + float(index) * (DECK_LENGTH / 8.0)
			var z1 := DECK_Z_START + float(index + 1) * (DECK_LENGTH / 8.0)
			_beam_between("OuterHandrail_%s_%02d" % [str(side), index], Vector3(x, _arch_height(z0) + 0.18, z0), Vector3(x, _arch_height(z1) + 0.18, z1), 0.12, wood_light)
		for z in [-22.8, -19.5, -16.2, -12.9, -11.0]:
			_append_box("IronJoint_%s_%s" % [str(side), str(z)], Vector3(0.205, 0.28, 0.08), Vector3(x + side * 0.012, _arch_height(z), z), iron)

func _build_abutments() -> void:
	for z in [DECK_Z_START + 0.18, DECK_Z_END - 0.18]:
		for side in [-1.0, 1.0]:
			_append_box("StoneAbutment_%s_%s" % [str(side), str(z)], Vector3(0.48, 0.72, 0.7), Vector3(side * 1.63, 3.62, z), stone)
			_append_box("TimberBearing_%s_%s" % [str(side), str(z)], Vector3(0.34, 0.16, 0.5), Vector3(side * 1.48, 4.05, z), wood_dark)
