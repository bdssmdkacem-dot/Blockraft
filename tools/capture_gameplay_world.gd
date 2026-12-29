extends SceneTree

func _initialize() -> void:
	root.size = Vector2i(1280, 720)
	call_deferred("_capture")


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

	# Verify the two settlement landmarks from the real third-person camera at
	# spawn—not only from the later remote composition camera.
	var spawn_player := scene.get_node_or_null("Player") as CharacterBody3D
	var spawn_camera := spawn_player.get_node_or_null("PlayerCamera") as Camera3D if spawn_player else null
	var landmark_report: Dictionary = scene.get("landmark_report")
	if spawn_camera == null:
		push_error("Gameplay player camera is unavailable for settlement visibility review")
		quit(22)
		return
	for landmark in [
		{"name": "castle", "site": landmark_report.get("castle", Vector2i(9999, 9999)), "height": 18.0},
		{"name": "village", "site": landmark_report.get("village", Vector2i(9999, 9999)), "height": 14.0}
	]:
		var site: Vector2i = landmark["site"]
		if site == Vector2i(9999, 9999):
			push_error("Gameplay camera review has no generated %s site" % str(landmark["name"]))
			quit(23)
			return
		var point := Vector3(float(site.x), float(landmark["height"]), float(site.y))
		if spawn_camera.is_position_behind(point):
			push_error("The %s is behind the actual gameplay camera at spawn" % str(landmark["name"]))
			quit(24)
			return
		var projected := spawn_camera.unproject_position(point)
		if projected.x < 8.0 or projected.x > 1272.0 or projected.y < 8.0 or projected.y > 712.0:
			push_error("The %s is outside the actual gameplay camera frame at %s" % [str(landmark["name"]), str(projected)])
			quit(25)
			return
		print("GAMEPLAY_PLAYER_CAMERA_LANDMARK_VISIBLE name=", landmark["name"], " world=", point, " screen=", projected)

	# The review camera is remote from the spawn point. Move the streaming origin
	# to the review corridor and synchronously build its full 7x7 chunk window;
	# otherwise the screenshot can show sky holes where valid terrain chunks
	# simply have not been loaded yet.
	var review_player := scene.get_node_or_null("Player") as CharacterBody3D
	if review_player:
		review_player.velocity = Vector3.ZERO
		review_player.global_position = Vector3(0.5, 6.0, -16.0)
		scene.set("_last_player_chunk", Vector2i(9999, 9999))
		scene.call("_update_chunks", true)
		await process_frame
		var expected_review_chunks := 49 # 7x7 window for VIEW_CHUNKS=3; update with the streaming radius.
		if scene.loaded_chunks.size() < expected_review_chunks:
			push_error("River review chunk coverage is incomplete: loaded=%d expected=%d" % [scene.loaded_chunks.size(), expected_review_chunks])
			quit(15)
			return
		print("RIVER_REVIEW_CHUNK_COVERAGE_PASS loaded=", scene.loaded_chunks.size(), " expected=", expected_review_chunks)
	else:
		push_error("Gameplay review could not locate the player as streaming origin")
		quit(16)
		return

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

	# Review the untouched generated world. Never erase scenery to manufacture
	# a cleaner screenshot: camera composition must be solved by world layout.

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
		" review_world_mutations=0")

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

	# Dedicated forward-world composition: both terrain-ranked settlements,
	# their market district, river corridor and flank woodland must coexist in
	# one playable-world frame. Keep the earlier river/bridge frame unchanged.
	var landmark_data: Dictionary = scene.get("landmark_report")
	var castle_site: Vector2i = landmark_data.get("castle", Vector2i(9999, 9999))
	var village_site: Vector2i = landmark_data.get("village", Vector2i(9999, 9999))
	if castle_site == Vector2i(9999, 9999) or village_site == Vector2i(9999, 9999):
		push_error("Settlement vista requires both terrain-ranked landmarks")
		quit(17)
		return
	var settlement_camera := Camera3D.new()
	settlement_camera.name = "SettlementVistaCamera"
	scene.add_child(settlement_camera)
	settlement_camera.global_position = Vector3(0.0, 18.0, 14.0)
	settlement_camera.look_at(Vector3(0.0, 8.0, -36.0), Vector3.UP)
	settlement_camera.fov = 82.0
	settlement_camera.near = 0.1
	settlement_camera.far = 150.0
	settlement_camera.make_current()
	await process_frame
	for landmark in [
		{"name": "castle", "point": Vector3(float(castle_site.x), 18.0, float(castle_site.y))},
		{"name": "village", "point": Vector3(float(village_site.x), 14.0, float(village_site.y))}
	]:
		var world_point: Vector3 = landmark["point"]
		if settlement_camera.is_position_behind(world_point):
			push_error("Settlement is behind the gameplay vista camera: %s" % str(landmark["name"]))
			quit(18)
			return
		var projected := settlement_camera.unproject_position(world_point)
		if projected.x < 8.0 or projected.x > 1272.0 or projected.y < 8.0 or projected.y > 712.0:
			push_error("Settlement falls outside the gameplay vista frame: %s at %s" % [str(landmark["name"]), str(projected)])
			quit(19)
			return
		print("SETTLEMENT_VISTA_VISIBLE name=", landmark["name"], " world=", world_point, " screen=", projected)
	await process_frame
	await RenderingServer.frame_post_draw
	var settlement_image := root.get_texture().get_image()
	if settlement_image.is_empty() or settlement_image.get_width() != 1280 or settlement_image.get_height() != 720:
		push_error("Settlement vista capture returned an invalid image")
		quit(20)
		return
	var settlement_output := ProjectSettings.globalize_path("res://settlement_vista_capture.png")
	var settlement_error := settlement_image.save_png(settlement_output)
	if settlement_error != OK:
		push_error("Could not save settlement vista: %s" % settlement_error)
		quit(21)
		return
	print("SETTLEMENT_VISTA_CAPTURE=", settlement_output, " castle=", castle_site, " village=", village_site)

	# Inspect the market as a real district from its pedestrian approach. This
	# close view must include all three stalls, the shared square and house fronts.
	var market_camera := Camera3D.new()
	market_camera.name = "MarketDistrictReviewCamera"
	scene.add_child(market_camera)
	market_camera.global_position = Vector3(float(village_site.x), 23.0, float(village_site.y) + 32.0)
	market_camera.look_at(Vector3(float(village_site.x), 7.0, float(village_site.y) + 2.0), Vector3.UP)
	market_camera.fov = 68.0
	market_camera.near = 0.1
	market_camera.far = 100.0
	market_camera.make_current()
	await process_frame
	for stall_offset_variant in [Vector2i(-6, 6), Vector2i(0, 6), Vector2i(6, 6)]:
		var stall_offset: Vector2i = stall_offset_variant
		var stall_point := Vector3(float(village_site.x + stall_offset.x), 13.0, float(village_site.y + stall_offset.y))
		if market_camera.is_position_behind(stall_point):
			push_error("Market stall is behind the district review camera at %s" % str(stall_offset))
			quit(26)
			return
		var stall_screen := market_camera.unproject_position(stall_point)
		if stall_screen.x < 12.0 or stall_screen.x > 1268.0 or stall_screen.y < 12.0 or stall_screen.y > 708.0:
			push_error("Market stall is outside the district review frame: %s at %s" % [str(stall_offset), str(stall_screen)])
			quit(27)
			return
		print("MARKET_STALL_VISIBLE offset=", stall_offset, " screen=", stall_screen)
	await process_frame
	await RenderingServer.frame_post_draw
	var market_image := root.get_texture().get_image()
	if market_image.is_empty() or market_image.get_width() != 1280 or market_image.get_height() != 720:
		push_error("Market district capture returned an invalid image")
		quit(28)
		return
	var market_output := ProjectSettings.globalize_path("res://market_district_capture.png")
	var market_error := market_image.save_png(market_output)
	if market_error != OK:
		push_error("Could not save market district capture: %s" % market_error)
		quit(29)
		return
	# Record the actual exposed block type in every market-square column.
	# This diagnostic distinguishes a terrain/foundation slab from the analytic
	# shoreline mesh and makes visual regressions traceable to their source.
	var market_top_kinds: Dictionary = {}
	var market_top_y_min := 999
	var market_top_y_max := -999
	for audit_x in range(village_site.x - 9, village_site.x + 10):
		for audit_z in range(village_site.y + 2, village_site.y + 11):
			for audit_y in range(28, -6, -1):
				var audit_kind := str(scene.blocks.get(Vector3i(audit_x, audit_y, audit_z), ""))
				if audit_kind in ["grass", "dirt", "stone", "rock", "sand", "gravel", "stone_brick", "planks", "wood"]:
					market_top_kinds[audit_kind] = int(market_top_kinds.get(audit_kind, 0)) + 1
					market_top_y_min = mini(market_top_y_min, audit_y)
					market_top_y_max = maxi(market_top_y_max, audit_y)
					break
	print("MARKET_TOP_SURFACE_AUDIT site=", village_site, " kinds=", market_top_kinds, " top_y_range=", market_top_y_min, "..", market_top_y_max)
	print("MARKET_DISTRICT_CAPTURE=", market_output)
	quit(0)
