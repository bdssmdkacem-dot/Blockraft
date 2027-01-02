extends SceneTree

const BRIDGE_X := 0.5
const DECK_Z := -17.0
const APPROACH_ZS := [-22.5, -11.5]
const BANK_ZS := [-23.5, -10.5]
const FAR_LAND_Z := -8.0

func _initialize() -> void:
	call_deferred("_run")

func _fail(message: String, code: int = 1) -> void:
	push_error("Bridge replacement acceptance: " + message)
	quit(code)

func _ray_surface(scene: Node3D, x: float, z: float) -> Dictionary:
	var query := PhysicsRayQueryParameters3D.create(Vector3(x, 9.0, z), Vector3(x, -2.0, z))
	query.collision_mask = 1
	return scene.get_world_3d().direct_space_state.intersect_ray(query)

func _run() -> void:
	root.size = Vector2i(1280, 720)
	var packed := load("res://scenes/main.tscn") as PackedScene
	if packed == null:
		_fail("main.tscn failed to load", 2)
		return
	var scene := packed.instantiate() as Node3D
	if scene == null:
		_fail("gameplay root is not Node3D", 3)
		return
	scene.call("_clear_old_save")
	var backup := "user://world_blocks.json.bak"
	if FileAccess.file_exists(backup):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(backup))
	root.add_child(scene)
	current_scene = scene

	var waited := 0
	while waited < 240 and not bool(scene.world_initialized):
		await process_frame
		waited += 1
	if not scene.world_initialized:
		_fail("world generation did not finish", 4)
		return
	# Natural bank raycasts require the real terrain chunks to be streamed.
	# The replacement deck itself has independent collision and does not rely
	# on these chunks, but both landings must be tested against terrain too.
	var required_chunks := [Vector2i(-1, -2), Vector2i(0, -2), Vector2i(-1, -1), Vector2i(0, -1)]
	var chunk_waited := 0
	while chunk_waited < 180:
		var all_ready := true
		for chunk_key in required_chunks:
			if not scene.loaded_chunks.has(chunk_key):
				all_ready = false
				break
		if all_ready:
			break
		await process_frame
		chunk_waited += 1
	for chunk_key in required_chunks:
		if not scene.loaded_chunks.has(chunk_key):
			_fail("natural bank collision chunk did not stream: " + str(chunk_key), 17)
			return
	var bridge := scene.get_node_or_null("GeneratedWorld/RiverBridge") as Node3D
	if bridge == null or str(bridge.get_meta("design", "")) != "timber_truss_replacement":
		_fail("dedicated timber-truss replacement is missing", 5)
		return
	if int(bridge.get_meta("version", 0)) != 1:
		_fail("unexpected replacement bridge design version", 6)
		return
	var meshes := bridge.find_children("*", "MeshInstance3D", true, false)
	if meshes.size() != 5 or int(bridge.get_meta("mesh_batch_count", 0)) != 5:
		_fail("replacement must be consolidated into five material batches: mesh_count=%d" % meshes.size(), 7)
		return
	var body := bridge.get_node_or_null("DeckCollision") as StaticBody3D
	if body == null:
		_fail("independent deck collision body is missing", 8)
		return
	var deck_shape := body.get_node_or_null("ContinuousThreeLaneDeck") as CollisionShape3D
	if deck_shape == null or not (deck_shape.shape is BoxShape3D):
		_fail("continuous three-lane deck collider is missing", 9)
		return
	var collider_size := (deck_shape.shape as BoxShape3D).size
	if collider_size.x < 3.5 or collider_size.z < 12.0:
		_fail("deck collider does not cover all three lanes and both approaches: %s" % str(collider_size), 10)
		return
	for _sync in range(3):
		await physics_frame

	# Every lane must hit the same independent deck/approach collider at y=4.
	for lane in [-0.5, 0.5, 1.5]:
		for z in [APPROACH_ZS[0], DECK_Z, APPROACH_ZS[1]]:
			var hit := _ray_surface(scene, lane, z)
			if hit.is_empty() or absf(float(hit.position.y) - 4.0) > 0.03:
				_fail("replacement collision missing in lane x=%.1f z=%.1f: %s" % [lane, z, str(hit)], 11)
				return
		for z in BANK_ZS:
			var bank := _ray_surface(scene, lane, z)
			if bank.is_empty() or absf(float(bank.position.y) - 4.0) > 1.25:
				_fail("replacement approach does not meet natural bank in lane x=%.1f z=%.1f: %s" % [lane, z, str(bank)], 12)
				return
	print("BRIDGE_REPLACEMENT_GEOMETRY_PASS: meshes=", meshes.size(), " deck_width=", collider_size.x, " deck_length=", collider_size.z)
	print("BRIDGE_LANE_COLLISION_PASS: 3 lanes, 6 approach samples and 6 natural-bank contacts hit collision")
	for lane in [-0.5, 0.5, 1.5]:
		var near_sample := _ray_surface(scene, lane, BANK_ZS[0])
		var far_sample := _ray_surface(scene, lane, BANK_ZS[1])
		print("BRIDGE_BANK_HEIGHT_TRACE lane=", lane, " near_y=", near_sample.get("position", Vector3.ZERO).y, " far_y=", far_sample.get("position", Vector3.ZERO).y)
		var far_land_sample := _ray_surface(scene, lane, FAR_LAND_Z)
		if far_land_sample.is_empty() or absf(float(far_land_sample.position.y) - 4.0) > 1.25:
			_fail("far bridge ramp does not meet natural land in lane x=%.1f: %s" % [lane, str(far_land_sample)], 12)
			return
		print("BRIDGE_FAR_LAND_TRACE lane=", lane, " y=", far_land_sample.position.y)

	# A real CharacterBody3D must walk from the near bank, across the full
	# replacement deck, and through the far ramp onto natural land without a scripted teleport.
	var walker := CharacterBody3D.new()
	walker.name = "BridgeReplacementWalker"
	walker.collision_layer = 0
	walker.collision_mask = 1
	walker.floor_snap_length = 0.5
	walker.floor_max_angle = deg_to_rad(50.0)
	walker.safe_margin = 0.002
	var capsule := CapsuleShape3D.new()
	capsule.radius = 0.28
	capsule.height = 1.65
	var shape_node := CollisionShape3D.new()
	shape_node.shape = capsule
	walker.add_child(shape_node)
	scene.add_child(walker)
	var start_hit := _ray_surface(scene, BRIDGE_X, BANK_ZS[0])
	if start_hit.is_empty():
		_fail("near bank start surface is missing", 13)
		return
	print("BRIDGE_WALKER_START_SURFACE position=", start_hit.position)
	walker.global_position = Vector3(BRIDGE_X, float(start_hit.position.y) + 0.84, BANK_ZS[0])
	for _settle in range(4):
		await physics_frame
		walker.velocity = Vector3.ZERO
		walker.move_and_slide()

	print("BRIDGE_WALKER_SETTLED position=", walker.global_position, " floor=", walker.is_on_floor(), " floor_normal=", walker.get_floor_normal())
	var reached_deck := false
	var reached_far_bank := false
	var min_y := walker.global_position.y
	for frame in range(600):
		await physics_frame
		walker.velocity.x = 0.0
		walker.velocity.z = 2.0
		walker.velocity.y -= 9.8 / 60.0
		walker.move_and_slide()
		min_y = minf(min_y, walker.global_position.y)
		if walker.global_position.z >= -22.9 and walker.global_position.z <= -11.1 and walker.global_position.y >= 4.7:
			reached_deck = true
		if walker.global_position.z >= -7.8 and walker.is_on_floor():
			reached_far_bank = true
			break
		if frame % 30 == 0:
			print("BRIDGE_WALKER_TRACE frame=", frame, " position=", walker.global_position, " velocity=", walker.velocity, " floor=", walker.is_on_floor(), " floor_normal=", walker.get_floor_normal())
		if walker.global_position.y < -1.0:
			break
	if not reached_deck:
		_fail("CharacterBody3D could not enter and traverse the replacement deck: start=%s final=%s min_y=%.3f floor=%s velocity=%s" % [str(start_hit.position), str(walker.global_position), min_y, str(walker.is_on_floor()), str(walker.velocity)], 14)
		return
	if not reached_far_bank:
		_fail("CharacterBody3D did not reach the opposite bank", 15)
		return
	if min_y < 1.5:
		_fail("walker fell through replacement bridge or bank: minimum_y=%f" % min_y, 16)
		return
	print("BRIDGE_WALKTHROUGH_PASS: CharacterBody3D crossed bank -> timber deck -> opposite bank; minimum_y=", min_y)
	walker.queue_free()
	scene.queue_free()
	await process_frame
	await physics_frame
	quit(0)
