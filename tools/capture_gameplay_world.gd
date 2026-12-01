extends SceneTree

func _initialize() -> void:
	root.size = Vector2i(1280, 720)
	call_deferred("_capture")


func _clear_review_tree_occluders(gameplay: Node3D) -> int:
	var world_blocks: Dictionary = gameplay.get("blocks")
	var removed_positions: Array[Vector3i] = []
	var rebuild_chunks: Dictionary = {}
	var preserved_tree_voxels := 0
	for position_variant in world_blocks.keys():
		var position: Vector3i = position_variant
		var kind := str(world_blocks[position])
		if kind not in ["wood", "leaves"]:
			continue
		# Preserve bridge deck framing, girders and rails. The review camera looks
		# west along z=-16; clear only tree voxels in that narrow sightline so the
		# river remains visible while the real flank forests still frame the scene.
		# This edits only the disposable capture scene, never saved gameplay data.
		var is_bridge_timber := position.x >= -2 and position.x <= 2 \
			and position.y >= 3 and position.y <= 8 \
			and position.z >= -24 and position.z <= -10
		if is_bridge_timber:
			continue
		var blocks_review_sightline := position.x >= -4 and position.x <= 22 \
			and absf(float(position.z) + 16.0) <= 3.0
		if not blocks_review_sightline:
			preserved_tree_voxels += 1
			continue
		removed_positions.append(position)

	var loaded_chunks: Dictionary = gameplay.get("loaded_chunks")
	for position in removed_positions:
		world_blocks.erase(position)
		var chunk_key: Vector2i = gameplay.call("_chunk_key_from_world", position.x, position.z)
		if loaded_chunks.has(chunk_key):
			rebuild_chunks[chunk_key] = true
	for chunk_variant in rebuild_chunks:
		gameplay.call("_rebuild_chunk", chunk_variant)
	print("GAMEPLAY_WORLD_REVIEW_TREE_OCCLUDERS_REMOVED=", removed_positions.size(),
		" preserved_flank_tree_voxels=", preserved_tree_voxels,
		" rebuilt_chunks=", rebuild_chunks.size())
	if preserved_tree_voxels < 80:
		push_error("Gameplay review removed too much of the environment: preserved flank tree voxels=%d" % preserved_tree_voxels)
		return -1
	print("GAMEPLAY_WORLD_REVIEW_TREES_PRESERVED_PASS: flank forest retained outside the camera sightline")
	return removed_positions.size()


func _framed_tree_sides(camera: Camera3D, gameplay: Node3D) -> Dictionary:
	# Classify the trees by their actual screen-space position, not world X:
	# this review camera is on the river axis, so the two banks should frame
	# opposite outer margins while the central water/bridge corridor stays clear.
	var framed_sides := {"left": false, "right": false, "center_occluders": 0}
	var tree_bases: Array = gameplay.get("starter_forest_tree_bases")
	for base_variant in tree_bases:
		var base: Vector3i = base_variant
		for height_offset in [3.0, 4.0, 5.0, 6.0, 7.0]:
			var crown_point := Vector3(float(base.x), float(base.y) + height_offset, float(base.z))
			if camera.is_position_behind(crown_point):
				continue
			var screen_point := camera.unproject_position(crown_point)
			if screen_point.y < 56.0 or screen_point.y > 664.0 or screen_point.x < 32.0 or screen_point.x > 1248.0:
				continue
			if screen_point.x <= 320.0:
				framed_sides["left"] = true
			elif screen_point.x >= 960.0:
				framed_sides["right"] = true
			else:
				framed_sides["center_occluders"] = int(framed_sides["center_occluders"]) + 1
	return framed_sides


func _existing_capture_save_candidate() -> String:
	# This review capture must use a freshly generated deterministic world.
	# Godot validation runs save/reopen tests before screenshots in the same
	# runner, so never silently restore their persisted user:// snapshot here.
	for candidate in [
		"user://world_blocks.json",
		"user://world_blocks.json.bak",
		"user://world_blocks.json.tmp",
		"user://world_blocks.json.invalid"
	]:
		if FileAccess.file_exists(candidate):
			return candidate
	return ""


func _capture() -> void:
	var stale_save_candidate := _existing_capture_save_candidate()
	if not stale_save_candidate.is_empty():
		push_error("Gameplay world review requires isolated Godot user data; found %s" % stale_save_candidate)
		quit(11)
		return
	var packed := load("res://scenes/main.tscn") as PackedScene
	if packed == null:
		push_error("Could not load scenes/main.tscn")
		quit(2)
		return

	var scene := packed.instantiate() as Node3D
	if scene == null:
		push_error("Gameplay root is not Node3D")
		quit(3)
		return
	root.add_child(scene)
	current_scene = scene

	var ready := false
	for _frame in range(600):
		await process_frame
		if scene.world_initialized and scene.loaded_chunks.size() >= 12:
			ready = true
			break
	if not ready:
		push_error("Gameplay capture timed out before terrain/chunk streaming completed")
		quit(4)
		return
	var starter_tree_bases: Array = scene.get("starter_forest_tree_bases")
	if starter_tree_bases.size() < 2:
		push_error("Fresh gameplay review world must generate at least two starter flank trees; found=%d" % starter_tree_bases.size())
		quit(12)
		return
	print("GAMEPLAY_WORLD_REVIEW_STARTER_FOREST_PASS tree_bases=", starter_tree_bases)

	# Lock the visual review to a clear midday state so weather RNG cannot
	# make screenshots appear dark or fogged between CI runs.
	var survival := scene.get_node_or_null("Survival")
	if survival:
		survival.set("time_of_day", 0.5)
		survival.set("weather", 0)
		survival.set("_target_weather", 0)
		survival.set("_weather_blend", 1.0)
		survival.set("_weather_timer", 999.0)
		survival.call("_update_day_night", 0.0)
		survival.call("_update_weather", 0.0)
		var rain_particles := survival.get("_rain") as GPUParticles3D
		if rain_particles:
			rain_particles.emitting = false
			rain_particles.restart()

	var toast_label := scene.get("toast_label") as Label
	if toast_label:
		toast_label.text = ""
		toast_label.modulate.a = 0.0

	# Remove tree voxels only from this disposable review scene. The production
	# gameplay camera is captured separately with its normal flora and HUD.
	var removed_tree_voxels := _clear_review_tree_occluders(scene)
	if removed_tree_voxels < 1:
		push_error("Gameplay world review found no tree occluders to clear")
		quit(8)
		return

	var player := scene.get_node_or_null("Player") as CharacterBody3D
	if player:
		player.hide()
	var hidden_animals := 0
	for animal in scene.find_children("Animal_*", "CharacterBody3D", true, false):
		var animal_model := animal as Node3D
		if animal_model:
			animal_model.hide()
			hidden_animals += 1

	# This is a geometry-review frame, not a UI test. Keep the dedicated
	# gameplay-camera artifact as the separate screenshot with player and HUD.
	var hidden_controls := 0
	for control_node in scene.find_children("*", "Control", true, false):
		var control := control_node as Control
		if control and control.visible:
			control.visible = false
			hidden_controls += 1

	var river_cells := 0
	for water_x in range(-12, 13):
		for water_z in range(-30, -8):
			if str(scene.blocks.get(Vector3i(water_x, 2, water_z), "")) == "water":
				river_cells += 1
	if river_cells < 20:
		push_error("Gameplay review corridor contains too few real water cells: %d" % river_cells)
		quit(9)
		return

	var review_camera := Camera3D.new()
	review_camera.name = "RiverBridgeReviewCamera"
	scene.add_child(review_camera)
	# Look down the river axis so bank-side trees frame the left and right
	# margins instead of projecting across the bridge and water in the foreground.
	review_camera.global_position = Vector3(0.0, 22.0, -30.0)
	review_camera.look_at(Vector3(0.0, 3.0, -16.0), Vector3.UP)
	review_camera.fov = 65.0
	review_camera.make_current()
	await process_frame
	var framed_flank_sides := _framed_tree_sides(review_camera, scene)
	var left_framed := bool(framed_flank_sides["left"])
	var right_framed := bool(framed_flank_sides["right"])
	var center_occluders := int(framed_flank_sides["center_occluders"])
	if not left_framed or not right_framed or center_occluders > 0:
		push_error("River review must frame trees at both outer margins without central tree occlusion; left=%s right=%s center_occluders=%d" % [left_framed, right_framed, center_occluders])
		quit(10)
		return
	print("RIVER_REVIEW_SCREENSPACE_FOREST_PASS left=", left_framed, " right=", right_framed, " center_occluders=", center_occluders)
	print("GAMEPLAY_WORLD_REVIEW_CAMERA position=", review_camera.global_position,
		" target=", Vector3(0.0, 3.0, -16.0),
		" river_cells=", river_cells,
		" animals_hidden=", hidden_animals,
		" controls_hidden=", hidden_controls)

	await process_frame
	await RenderingServer.frame_post_draw
	var image := root.get_texture().get_image()
	if image.is_empty():
		push_error("Gameplay capture returned an empty image")
		quit(5)
		return
	if image.get_width() != 1280 or image.get_height() != 720:
		push_error("Unexpected capture size: %sx%s" % [image.get_width(), image.get_height()])
		quit(6)
		return

	var output_path := ProjectSettings.globalize_path("res://gameplay_world_capture.png")
	var error := image.save_png(output_path)
	if error != OK:
		push_error("Could not save gameplay screenshot: %s" % error)
		quit(7)
		return

	print("GAMEPLAY_WORLD_CAPTURE=", output_path, " blocks=", scene.blocks.size(),
		" animals=", hidden_animals, " chunks=", scene.loaded_chunks.size(),
		" review_tree_voxels_removed=", removed_tree_voxels)

	# A second, dedicated side elevation is required to judge the replacement
	# bridge as architecture. The old valley-wide angle hid the crossing behind
	# the near ridge, so this frame deliberately looks along the river axis.
	review_camera.global_position = Vector3(16.0, 10.0, -17.0)
	review_camera.look_at(Vector3(0.0, 4.7, -17.0), Vector3.UP)
	review_camera.fov = 55.0
	await process_frame
	await RenderingServer.frame_post_draw
	var bridge_image := root.get_texture().get_image()
	if bridge_image.is_empty() or bridge_image.get_width() != 1280 or bridge_image.get_height() != 720:
		push_error("Dedicated bridge replacement capture returned an invalid image")
		quit(13)
		return
	var bridge_output := ProjectSettings.globalize_path("res://bridge_replacement_review.png")
	var bridge_error := bridge_image.save_png(bridge_output)
	if bridge_error != OK:
		push_error("Could not save dedicated bridge replacement capture: %s" % bridge_error)
		quit(14)
		return
	print("BRIDGE_REPLACEMENT_CAPTURE=", bridge_output, " camera=", review_camera.global_position)
	quit(0)
