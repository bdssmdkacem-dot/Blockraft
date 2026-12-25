extends SceneTree

const ANIMAL_SCRIPT := preload("res://scripts/animal.gd")

func _initialize() -> void:
	call_deferred("_run_checks")

func _fail(message: String, code: int) -> void:
	push_error("Animal readability acceptance: " + message)
	quit(code)

func _run_checks() -> void:
	# A real collision floor keeps the roaming test grounded. Without it, the
	# animal's obstacle/ground probe correctly changes direction while falling,
	# making movement assertions depend on random wander choices.
	var floor_body := StaticBody3D.new()
	var floor_collision := CollisionShape3D.new()
	var floor_shape := BoxShape3D.new()
	floor_shape.size = Vector3(40.0, 1.0, 40.0)
	floor_collision.shape = floor_shape
	floor_collision.position.y = -0.5
	floor_body.add_child(floor_collision)
	root.add_child(floor_body)
	for kind in range(4):
		var animal := ANIMAL_SCRIPT.new() as CharacterBody3D
		if animal == null:
			_fail("animal script did not instantiate", 2)
			return
		root.add_child(animal)
		animal.setup(kind, Vector3(float(kind) * 3.0, 0.05, 0.0))
		await process_frame
		await process_frame

		# Child names can be auto-adjusted by Godot; assert the actual node type
		# rather than relying on the default name CollisionShape3D.
		var colliders := animal.find_children("*", "CollisionShape3D", true, false)
		var collision: CollisionShape3D = colliders[0] as CollisionShape3D if not colliders.is_empty() else null
		if collision == null or not (collision.shape is CapsuleShape3D):
			_fail("animal %d has no capsule collision" % kind, 3)
			return
		var capsule := collision.shape as CapsuleShape3D
		if capsule.radius < (0.34 if kind == 1 else 0.27):
			_fail("animal %d collision/body scale is still too small" % kind, 4)
			return

		var body := animal.get_child(0) as Node3D
		if body == null:
			_fail("animal %d has no anatomy root" % kind, 6)
			return
		var meshes := body.find_children("*", "MeshInstance3D", true, false)
		var min_parts: int = int([12, 14, 15, 15][kind])
		if meshes.size() < min_parts or body.get_child_count() < min_parts:
			_fail("animal %d has too few visible anatomy parts: meshes=%d children=%d" % [kind, meshes.size(), body.get_child_count()], 5)
			return
		var box_detail_parts := 0
		var rounded_parts := 0
		var torso_core_count := 0
		var head_core_count := 0
		var fleece_panel_count := 0
		var torso_core_size := Vector3.ZERO
		var torso_top := -INF
		var head_core_size := Vector3.ZERO
		for mesh_variant in meshes:
			var mesh_instance := mesh_variant as MeshInstance3D
			if mesh_instance.has_meta("animal_core_role"):
				if not (mesh_instance.mesh is BoxMesh):
					_fail("animal %d torso/head core must use a crisp BoxMesh silhouette" % kind, 18)
					return
				var core_role := str(mesh_instance.get_meta("animal_core_role"))
				var core_size: Vector3 = mesh_instance.get_meta("animal_part_size", Vector3.ZERO)
				if core_role == "torso":
					torso_core_count += 1
					torso_core_size = core_size
					torso_top = mesh_instance.position.y + core_size.y * 0.5
					if core_size.x < 0.8 or core_size.y < 0.55 or core_size.z < 0.8:
						_fail("animal %d torso core is undersized: %s" % [kind, str(core_size)], 16)
						return
					var torso_material := mesh_instance.material_override as StandardMaterial3D
					if torso_material == null:
						_fail("animal %d torso core has no authored coat material" % kind, 25)
						return
					var coat := torso_material.albedo_color
					if kind in [1, 2, 3] and maxf(coat.r, maxf(coat.g, coat.b)) > 0.62:
						_fail("animal %d pale coat exceeds the authored contrast ceiling and loses body volume: %s" % [kind, str(coat)], 26)
						return
				elif core_role == "head":
					head_core_count += 1
					head_core_size = core_size
					if core_size.x < 0.25 or core_size.y < 0.25 or core_size.z < 0.25:
						_fail("animal %d head core is undersized: %s" % [kind, str(core_size)], 17)
						return
				elif core_role == "fleece":
					fleece_panel_count += 1
					var fleece_material := mesh_instance.material_override as StandardMaterial3D
					if fleece_material == null or maxf(fleece_material.albedo_color.r, maxf(fleece_material.albedo_color.g, fleece_material.albedo_color.b)) > 0.45:
						_fail("sheep fleece panel is too bright to preserve coat volume: %s" % str(fleece_material.albedo_color if fleece_material else Color.WHITE), 27)
						return
				else:
					_fail("animal %d has an unknown core role: %s" % [kind, core_role], 19)
					return
			else:
				if mesh_instance.mesh is BoxMesh:
					box_detail_parts += 1
				elif mesh_instance.mesh is SphereMesh:
					rounded_parts += 1
		if box_detail_parts < int([6, 8, 8, 2][kind]) or torso_core_count != 1 or head_core_count != 1:
			_fail("animal %d must combine one block-shaped torso, one block-shaped head and species-specific voxel details (boxes=%d rounded_accents=%d torso=%d head=%d)" % [kind, box_detail_parts, rounded_parts, torso_core_count, head_core_count], 12)
			return
		var animated_legs: Array = animal.get("_animated_legs")
		var expected_leg_counts := [4, 2, 4, 4]
		if animated_legs.size() != expected_leg_counts[kind]:
			_fail("animal %d has the wrong number of articulated legs: %d" % [kind, animated_legs.size()], 7)
			return
		for leg_variant in animated_legs:
			var leg := leg_variant as MeshInstance3D
			if kind == 3 and not (leg.mesh is SphereMesh):
				_fail("sheep legs should retain tapered rounded joints", 13)
				return
			if kind != 3 and not (leg.mesh is BoxMesh):
				_fail("voxel animal leg was softened into a rounded sphere", 14)
				return
		if kind == 0:
			var fox_tail := animal.get("_tail_mesh") as MeshInstance3D
			if fox_tail == null:
				_fail("fox tail mesh is missing", 20)
				return
			var fox_tail_size: Vector3 = fox_tail.get_meta("animal_part_size", Vector3.ZERO)
			if fox_tail_size.z < 1.2:
				_fail("fox tail must remain a visible, extended silhouette behind the torso", 20)
				return
		if kind == 1:
			var animated_wings: Array = animal.get("_animated_wings")
			if animated_wings.size() != 2:
				_fail("chicken must expose two animated wing panels", 10)
				return
			for wing_variant in animated_wings:
				var wing := wing_variant as MeshInstance3D
				if not (wing.mesh is BoxMesh):
					_fail("chicken wing panels must keep a crisp feathered voxel profile", 15)
					return
				var wing_size: Vector3 = wing.get_meta("animal_part_size", Vector3.ZERO)
				if absf(wing.position.x) + wing_size.x * 0.5 <= torso_core_size.x * 0.5 + 0.05:
					_fail("chicken wing panel is buried inside the torso instead of reading in silhouette", 21)
					return
		if kind == 2:
			if head_core_size.x < 0.85:
				_fail("cow head must be broad enough to read as a distinct livestock face", 22)
				return
			for leg_variant in animated_legs:
				var cow_leg := leg_variant as MeshInstance3D
				var cow_leg_size: Vector3 = cow_leg.get_meta("animal_part_size", Vector3.ZERO)
				if cow_leg_size.y < 0.95:
					_fail("cow legs are too short for a clear four-legged livestock silhouette", 23)
					return
		if kind == 3:
			var visible_fleece_count := 0
			for fleece_variant in meshes:
				var fleece_part := fleece_variant as MeshInstance3D
				if not fleece_part.has_meta("animal_rounded_part"):
					continue
				var fleece_size: Vector3 = fleece_part.get_meta("animal_part_size", Vector3.ZERO)
				if fleece_part.position.y + fleece_size.y * 0.5 > torso_top + 0.05:
					visible_fleece_count += 1
			if visible_fleece_count < 4 or fleece_panel_count < 6:
				_fail("sheep fleece panels/tufts are hidden or fail the matte contrast requirement", 24)
				return
		animal._dir = Vector3(1.0, 0.0, 0.0)
		animal._timer = 4.0
		var before := (animated_legs[0] as MeshInstance3D).rotation.x
		var before_position := animal.global_position
		var wing_before := (animal.get("_animated_wings")[0] as MeshInstance3D).rotation.z if kind == 1 else 0.0
		for _frame in range(12):
			await physics_frame
		var after := (animated_legs[0] as MeshInstance3D).rotation.x
		var moved_distance := Vector2(animal.global_position.x - before_position.x, animal.global_position.z - before_position.z).length()
		if moved_distance < 0.08:
			_fail("animal %d gait animated without actual roaming movement" % kind, 9)
			return
		if is_equal_approx(before, after):
			_fail("animal %d gait did not animate while moving" % kind, 8)
			return
		if kind == 1 and is_equal_approx(wing_before, (animal.get("_animated_wings")[0] as MeshInstance3D).rotation.z):
			_fail("chicken wing flap did not animate during roaming", 11)
			return
		animal.queue_free()
		await process_frame

	floor_body.queue_free()
	print("ANIMAL_READABILITY_ACCEPTANCE_PASS: four animal types have species-specific silhouettes, mobile-scale collision, grounded roaming and animated gait")
	quit(0)
