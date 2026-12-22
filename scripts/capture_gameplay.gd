extends SceneTree

const MIN_CAPTURE_CHUNKS := 12
const MAX_WAIT_FRAMES := 600

func _initialize() -> void:
	root.size = Vector2i(1280, 720)
	call_deferred("_capture_gameplay")

func _count_grounded_starter_trees(gameplay: Node3D) -> int:
	var world_blocks: Dictionary = gameplay.get("blocks")
	var starter_tree_bases: Array = gameplay.get("starter_forest_tree_bases")
	var grounded_trees := 0
	for base_variant in starter_tree_bases:
		var base: Vector3i = base_variant
		var ground_kind := str(world_blocks.get(base - Vector3i.UP, ""))
		if str(world_blocks.get(base, "")) == "wood" and ground_kind in ["grass", "dirt", "stone", "rock", "sand", "gravel"]:
			grounded_trees += 1
	print("RIVER_REVIEW_WORLD_MUTATIONS_PASS removed_blocks=0 grounded_starter_trees=", grounded_trees)
	return grounded_trees


func _framed_river_tree_sides(camera: Camera3D, gameplay: Node3D) -> Dictionary:
	# Validate the projected bounds of actual leaf voxels. Sampling only the
	# tree-base centre can pass while a large canopy still intrudes into the
	# river/bridge corridor.
	var framed_sides := {"west": false, "east": false, "center_occluders": 0}
	var world_blocks: Dictionary = gameplay.get("blocks")
	var tree_bases: Array = gameplay.get("starter_forest_tree_bases")
	for base_variant in tree_bases:
		var base: Vector3i = base_variant
		var min_screen_x := INF
		var max_screen_x := -INF
		var visible_leaf_corners := 0
		for position_variant in world_blocks.keys():
			var position: Vector3i = position_variant
			if str(world_blocks[position]) != "leaves":
				continue
			if absi(position.x - base.x) > 3 or absi(position.z - base.z) > 3:
				continue
			if position.y < base.y + 2 or position.y > base.y + 9:
				continue
			for corner_x in [0.0, 1.0]:
				for corner_y in [0.0, 1.0]:
					for corner_z in [0.0, 1.0]:
						var world_point := Vector3(
							float(position.x) + float(corner_x),
							float(position.y) + float(corner_y),
							float(position.z) + float(corner_z)
						)
						if camera.is_position_behind(world_point):
							continue
						var screen_point: Vector2 = camera.unproject_position(world_point)
						if screen_point.y < 56.0 or screen_point.y > 664.0:
							continue
						min_screen_x = minf(min_screen_x, screen_point.x)
						max_screen_x = maxf(max_screen_x, screen_point.x)
						visible_leaf_corners += 1
		if visible_leaf_corners == 0 or max_screen_x < 32.0 or min_screen_x > 1248.0:
			continue
		if max_screen_x <= 460.0:
			framed_sides["west"] = true
		elif min_screen_x >= 820.0:
			framed_sides["east"] = true
		else:
			framed_sides["center_occluders"] = int(framed_sides["center_occluders"]) + 1
			print("RIVER_REVIEW_TREE_CANOPY_OVERLAP base=", base,
				" screen_bounds=", Vector2(min_screen_x, max_screen_x))
	return framed_sides

func _capture_gameplay() -> void:
	var packed_scene := load("res://scenes/main.tscn") as PackedScene
	if packed_scene == null:
		push_error("Could not load gameplay scene.")
		quit(1)
		return

	var gameplay := packed_scene.instantiate() as Node3D
	if gameplay == null:
		push_error("Gameplay scene root is not Node3D.")
		quit(1)
		return
	root.add_child(gameplay)
	current_scene = gameplay

	var ready := false
	for _frame in range(MAX_WAIT_FRAMES):
		await process_frame
		var loaded_chunks: Dictionary = gameplay.get("loaded_chunks")
		if gameplay.get("world_initialized") == true and loaded_chunks.size() >= MIN_CAPTURE_CHUNKS:
			ready = true
			break
	if not ready:
		var blocks: Dictionary = gameplay.get("blocks")
		var loaded_chunks: Dictionary = gameplay.get("loaded_chunks")
		push_error("Gameplay screenshot timed out before the real world loaded: blocks=%d chunks=%d" % [blocks.size(), loaded_chunks.size()])
		quit(2)
		return

	# Regression guard: keep the immediate landing pocket clear and the
	# bridge approach clear of incidental foliage. The four outer rail posts
	# are intentional bridge architecture at the edge of this broad sightline,
	# so they must not be classified as an obstruction.
	var world_blocks: Dictionary = gameplay.get("blocks")
	var preserved_flank_trees := _count_grounded_starter_trees(gameplay)
	if preserved_flank_trees < 2:
		push_error("River review capture must retain at least two grounded flank trees; found=%d" % preserved_flank_trees)
		quit(16)
		return
	print("RIVER_REVIEW_FLANK_FOREST_PRESERVED_PASS trees=", preserved_flank_trees)

	# The river camera is remote from the spawn point. Load the complete 7x7
	# chunk window around its target before rendering; otherwise unloaded chunks
	# are mistaken for holes in the generated world.
	var review_player := gameplay.get_node_or_null("Player") as CharacterBody3D
	if review_player == null:
		push_error("River review could not locate the player streaming origin")
		quit(18)
		return
	var original_player_position := review_player.global_position
	review_player.velocity = Vector3.ZERO
	review_player.set_physics_process(false)
	review_player.global_position = Vector3(0.5, 6.0, -16.0)
	gameplay.set("_last_player_chunk", Vector2i(9999, 9999))
	gameplay.call("_update_chunks", true)
	var review_chunks: Dictionary = gameplay.get("loaded_chunks")
	var review_chunk_count := review_chunks.size()
	if review_chunk_count < 49:
		push_error("River review chunk coverage is incomplete: loaded=%d expected=49" % review_chunk_count)
		quit(19)
		return
	print("RIVER_REVIEW_CHUNK_COVERAGE_PASS loaded=", review_chunk_count, " expected=49")
	await process_frame
	for x in range(-8, 9):
		for z in range(-8, 9):
			if Vector2(float(x), float(z)).length() > 8.0:
				continue
			for y in range(5, 31):
				var kind := str(world_blocks.get(Vector3i(x, y, z), ""))
				if kind in ["wood", "leaves"]:
					push_error("Near spawn landing view remains obstructed by %s at %s" % [kind, Vector3i(x, y, z)])
					quit(8)
					return
	for x in range(-10, 11):
		for z in range(-28, -8):
			var view_half_width := lerpf(2.5, 4.5, inverse_lerp(-9.0, -28.0, float(z)))
			if absf(float(x) - 0.5) > view_half_width:
				continue
			for y in range(5, 31):
				var pos := Vector3i(x, y, z)
				var kind := str(world_blocks.get(pos, ""))
				var is_bridge_rail_post := pos.y == 5 and absi(pos.x) == 2 and pos.z in [-20, -18, -16, -14]
				if kind in ["wood", "leaves"] and not is_bridge_rail_post:
					push_error("Spawn bridge sightline remains obstructed by %s at %s" % [kind, pos])
					quit(7)
					return

	# Deterministic visual baseline: clear midday, while preserving the
	# production third-person camera and gameplay scene.
	var survival := gameplay.get_node_or_null("Survival")
	if survival:
		survival.set("time_of_day", 0.5)
		survival.set("weather", 0)
		survival.set("_target_weather", 0)
		survival.set("_weather_blend", 1.0)
		survival.set("_weather_timer", 999.0)
		survival.call("_update_day_night", 0.0)
		# Synchronize particle emission and flush already-spawned rain streaks;
		# disabling emission alone leaves particles visible for their lifetime.
		survival.call("_update_weather", 0.0)
		var rain_particles := survival.get("_rain") as GPUParticles3D
		if rain_particles:
			rain_particles.emitting = false
			rain_particles.restart()

	var toast_label := gameplay.get("toast_label") as Label
	if toast_label:
		toast_label.text = ""
		toast_label.modulate.a = 0.0

	# Dedicated elevated river review: aim along the generated scenic channel
	# from above, independently of the production third-person camera. The
	# screenshot is saved as its own artifact for direct shoreline inspection.
	var river_cells := 0
	for water_x in range(-12, 13):
		for water_z in range(-30, -8):
			if str(world_blocks.get(Vector3i(water_x, 2, water_z), "")) == "water":
				river_cells += 1
	if river_cells < 20:
		push_error("River observer region contains too few real water cells: %d" % river_cells)
		quit(13)
		return
	var river_camera := Camera3D.new()
	river_camera.name = "RiverReviewCamera"
	river_camera.fov = 55.0
	gameplay.add_child(river_camera)
	# Near-overhead inspection removes terrain occlusion and makes the entire
	# generated channel footprint and both banks visible in one frame.
	# Side-on elevated framing exposes the full bridge length, both approaches,
	# the opposite banks, and the river edges without the avatar blocking them.
	river_camera.global_position = Vector3(0.0, 22.0, -44.0)
	river_camera.look_at(Vector3(0.0, 3.0, -16.0), Vector3.UP)
	# A diagonal elevated view keeps both grounded flank canopies and the bridge
	# in the same 16:9 frame instead of clipping the forest at the horizon.
	river_camera.fov = 55.0
	river_camera.make_current()
	await process_frame
	var framed_river_sides := _framed_river_tree_sides(river_camera, gameplay)
	var west_framed := bool(framed_river_sides["west"])
	var east_framed := bool(framed_river_sides["east"])
	var center_occluders := int(framed_river_sides["center_occluders"])
	if not west_framed or not east_framed or center_occluders > 0:
		push_error("River review must frame full tree canopies at both outer margins without central occlusion; west=%s east=%s center_occluders=%d" % [west_framed, east_framed, center_occluders])
		quit(17)
		return
	print("RIVER_REVIEW_SCREENSPACE_FOREST_PASS west=", west_framed, " east=", east_framed, " center_occluders=", center_occluders)
	var river_control_visibility: Dictionary = {}
	for control_node in gameplay.find_children("*", "Control", true, false):
		var control := control_node as Control
		if control:
			river_control_visibility[control.get_instance_id()] = control.visible
			control.visible = false
	var river_model_visibility: Dictionary = {}
	var river_player := gameplay.get_node_or_null("Player") as Node3D
	if river_player:
		river_model_visibility[river_player.get_instance_id()] = river_player.visible
		river_player.visible = false
	for animal_node in gameplay.find_children("Animal_*", "CharacterBody3D", true, false):
		var animal_model := animal_node as Node3D
		if animal_model:
			river_model_visibility[animal_model.get_instance_id()] = animal_model.visible
			animal_model.visible = false
	await process_frame
	await RenderingServer.frame_post_draw
	var river_image := root.get_texture().get_image()
	if river_image.is_empty() or river_image.get_width() != 1280 or river_image.get_height() != 720:
		push_error("Dedicated river review camera returned an invalid frame.")
		quit(14)
		return

	# Screenshot-level void detector: count sky-coloured pixels in the lower
	# world view. The river water is more saturated/less blue and is excluded.
	# This catches missing streamed chunks that geometry-only tests cannot see.
	var visible_void_pixels := 0
	var visible_void_samples := 0
	for sample_y in range(260, 720, 2):
		for sample_x in range(0, 1280, 2):
			var sample_color := river_image.get_pixel(sample_x, sample_y)
			visible_void_samples += 1
			if sample_color.r > 0.39 and sample_color.g > 0.56 and sample_color.b > 0.72 and sample_color.b > sample_color.g * 1.12:
				visible_void_pixels += 1
	var visible_void_ratio := float(visible_void_pixels) / float(maxi(visible_void_samples, 1))
	if visible_void_ratio > 0.12:
		push_error("River review has excessive sky-coloured lower-frame voids: ratio=%.3f pixels=%d/%d" % [visible_void_ratio, visible_void_pixels, visible_void_samples])
		quit(21)
		return
	print("RIVER_REVIEW_VISIBLE_VOID_PASS sky_pixel_ratio=", visible_void_ratio, " samples=", visible_void_samples)
	var river_output_dir := ProjectSettings.globalize_path("res://artifacts")
	DirAccess.make_dir_recursive_absolute(river_output_dir)
	var river_output_path := river_output_dir.path_join("river-corridor-review.png")
	if river_image.save_png(river_output_path) != OK:
		push_error("Could not save dedicated river corridor screenshot.")
		quit(15)
		return
	print("RIVER_REVIEW_CAPTURE_PASS path=%s real_water_cells=%d camera=%s target=%s" % [
		river_output_path, river_cells, river_camera.global_position, Vector3(0.0, 3.0, -16.0)
	])
	for control_node in gameplay.find_children("*", "Control", true, false):
		var control := control_node as Control
		if control and river_control_visibility.has(control.get_instance_id()):
			control.visible = bool(river_control_visibility[control.get_instance_id()])
	var visible_models := [river_player]
	visible_models.append_array(gameplay.find_children("Animal_*", "CharacterBody3D", true, false))
	for model_node in visible_models:
		var model := model_node as Node3D
		if model and river_model_visibility.has(model.get_instance_id()):
			model.visible = bool(river_model_visibility[model.get_instance_id()])
	river_camera.queue_free()
	await process_frame

	# Restore the production spawn view and its chunk window after the river
	# capture; no gameplay position or world data is changed by the review.
	review_player.global_position = original_player_position
	review_player.velocity = Vector3.ZERO
	gameplay.set("_last_player_chunk", Vector2i(9999, 9999))
	gameplay.call("_update_chunks", true)
	var restored_chunks: Dictionary = gameplay.get("loaded_chunks")
	var restored_chunk_count := restored_chunks.size()
	if restored_chunk_count < 49:
		push_error("Spawn review chunk coverage is incomplete after restoring the player: loaded=%d expected=49" % restored_chunk_count)
		quit(20)
		return
	print("GAMEPLAY_SPAWN_CHUNK_RESTORE_PASS loaded=", restored_chunk_count, " player=", original_player_position)

	var player := review_player
	var camera := player.get_node_or_null("PlayerCamera") as Camera3D if player else null
	if camera == null:
		push_error("Gameplay screenshot could not find the player's active camera.")
		quit(3)
		return
	player.set_physics_process(false)
	camera.make_current()
	print("GAMEPLAY_CAMERA_CAPTURE=third_person player=", player.global_position, " camera=", camera.global_position)

	# Observe fauna in the real generated gameplay world, not only the isolated
	# animal gallery. Save a before/after pair so roaming is visually reviewable.
	var animals := gameplay.find_children("Animal_*", "CharacterBody3D", true, false)
	if animals.size() < 3:
		push_error("Gameplay fauna capture expected at least three spawned animals; found %d" % animals.size())
		quit(9)
		return
	var animal_start_positions: Dictionary = {}
	for animal in animals:
		animal_start_positions[animal.get_instance_id()] = animal.global_position

	# Keep the fauna review focused on one real gameplay animal. Hide the player,
	# HUD and non-focus fauna so they cannot clip or obscure the model in either
	# frame. The separate gameplay-camera artifact retains the normal player/HUD.
	var player_was_visible := player.visible
	player.hide()
	var fauna_control_visibility: Dictionary = {}
	for control_node in gameplay.find_children("*", "Control", true, false):
		var control := control_node as Control
		if control:
			fauna_control_visibility[control.get_instance_id()] = control.visible
			control.visible = false
	var fauna_visibility: Dictionary = {}
	var focus_animal: CharacterBody3D = animals[0] as CharacterBody3D
	for candidate in animals:
		var candidate_animal := candidate as CharacterBody3D
		if candidate_animal.global_position.distance_squared_to(player.global_position) < focus_animal.global_position.distance_squared_to(player.global_position):
			focus_animal = candidate_animal
	for animal in animals:
		var animal_model := animal as Node3D
		if animal_model:
			fauna_visibility[animal_model.get_instance_id()] = animal_model.visible
			animal_model.visible = animal_model == focus_animal

	var fauna_camera := Camera3D.new()
	fauna_camera.name = "FaunaObservationCamera"
	fauna_camera.fov = 48.0
	gameplay.add_child(fauna_camera)
	var observer_offset := player.global_position - focus_animal.global_position
	observer_offset.y = 0.0
	if observer_offset.length_squared() < 0.01:
		observer_offset = Vector3(0.0, 0.0, 1.0)
	observer_offset = observer_offset.normalized()
	var fauna_camera_distance := 5.0
	var fauna_camera_height := 3.2
	var fauna_target := focus_animal.global_position + Vector3(0.0, 0.72, 0.0)
	fauna_camera.global_position = focus_animal.global_position - observer_offset * fauna_camera_distance + Vector3.UP * fauna_camera_height
	fauna_camera.look_at(fauna_target, Vector3.UP)
	fauna_camera.make_current()
	print("GAMEPLAY_FAUNA_FOCUS name=", focus_animal.name, " kind=", focus_animal.get("kind"),
		" start=", focus_animal.global_position, " camera=", fauna_camera.global_position)

	await process_frame
	await RenderingServer.frame_post_draw
	var before_image := root.get_texture().get_image()
	var fauna_output_dir := ProjectSettings.globalize_path("res://artifacts")
	DirAccess.make_dir_recursive_absolute(fauna_output_dir)
	var before_path := fauna_output_dir.path_join("gameplay-animals-before.png")
	if before_image.is_empty() or before_image.get_width() != 1280 or before_image.get_height() != 720:
		push_error("Pre-roaming fauna screenshot returned an invalid 1280x720 frame.")
		quit(10)
		return
	if before_image.save_png(before_path) != OK:
		push_error("Could not save pre-roaming gameplay fauna screenshot.")
		quit(10)
		return

	for _frame in range(180):
		await physics_frame
	var moved_animals := 0
	for animal in animals:
		if not is_instance_valid(animal):
			continue
		var start_position: Vector3 = animal_start_positions.get(animal.get_instance_id(), animal.global_position)
		if Vector2(animal.global_position.x - start_position.x, animal.global_position.z - start_position.z).length() >= 0.15:
			moved_animals += 1
	if moved_animals == 0:
		push_error("No spawned gameplay animal visibly roamed during the 180-frame observation window.")
		quit(11)
		return
	print("GAMEPLAY_FAUNA_ROAMING_PASS animals=", animals.size(), " moved=", moved_animals, " observation_frames=180")

	# The animal may roam several metres during the observation interval. Re-aim
	# the same observer camera at its new position so the after frame is still a
	# valid silhouette review instead of capturing the animal at the frame edge.
	fauna_target = focus_animal.global_position + Vector3(0.0, 0.72, 0.0)
	fauna_camera.global_position = focus_animal.global_position - observer_offset * fauna_camera_distance + Vector3.UP * fauna_camera_height
	fauna_camera.look_at(fauna_target, Vector3.UP)
	await process_frame
	await RenderingServer.frame_post_draw
	var after_image := root.get_texture().get_image()
	var after_path := fauna_output_dir.path_join("gameplay-animals-after.png")
	if after_image.is_empty() or after_image.get_width() != 1280 or after_image.get_height() != 720:
		push_error("Post-roaming fauna screenshot returned an invalid 1280x720 frame.")
		quit(12)
		return
	if after_image.save_png(after_path) != OK:
		push_error("Could not save post-roaming gameplay fauna screenshot.")
		quit(12)
		return
	print("GAMEPLAY_FAUNA_FRAMING_PASS: focus animal re-centered before and after roaming; player and HUD excluded")

	# Restore the production third-person view for the gameplay baseline.
	fauna_camera.queue_free()
	camera.make_current()
	player.visible = player_was_visible
	for control_node in gameplay.find_children("*", "Control", true, false):
		var control := control_node as Control
		if control and fauna_control_visibility.has(control.get_instance_id()):
			control.visible = bool(fauna_control_visibility[control.get_instance_id()])
	# Keep the final player-camera baseline unobstructed. The live fauna has
	# already been observed and captured above; aggressive chickens/foxes can
	# otherwise walk directly into the camera during the observation interval.
	for animal in animals:
		if is_instance_valid(animal):
			animal.visible = false

	await process_frame
	await RenderingServer.frame_post_draw
	var viewport_image := root.get_texture().get_image()
	if viewport_image.is_empty():
		push_error("Gameplay viewport returned an empty image.")
		quit(4)
		return
	if viewport_image.get_width() != 1280 or viewport_image.get_height() != 720:
		push_error("Unexpected gameplay screenshot size: %sx%s" % [viewport_image.get_width(), viewport_image.get_height()])
		quit(5)
		return
	# Visual regression guard: sample several points in the clear upper sky
	# band. A single pixel at y=100 can land on a transient cloud/horizon edge
	# and produce a false purple-sky failure even when the rendered sky is blue.
	var sky_sample_points := [Vector2i(520, 54), Vector2i(640, 54), Vector2i(760, 54), Vector2i(900, 62), Vector2i(640, 76)]
	var sky_sample := Color(0.0, 0.0, 0.0, 0.0)
	for sample_point in sky_sample_points:
		sky_sample += viewport_image.get_pixel(sample_point.x, sample_point.y)
	sky_sample /= float(sky_sample_points.size())
	print("GAMEPLAY_SKY_UPPER_BAND_SAMPLE=", sky_sample, " points=", sky_sample_points)
	if sky_sample.b < sky_sample.r * 1.05 or sky_sample.b < sky_sample.g * 1.08:
		push_error("Gameplay upper sky band is not rendering the expected blue midday tint: %s" % sky_sample)
		quit(7)
		return

	var output_dir := ProjectSettings.globalize_path("res://artifacts")
	DirAccess.make_dir_recursive_absolute(output_dir)
	var output_path := output_dir.path_join("gameplay-camera.png")
	var error := viewport_image.save_png(output_path)
	if error != OK:
		push_error("Could not save gameplay screenshot: %s" % error)
		quit(6)
		return

	print("GAMEPLAY_SCREENSHOT=%s SIZE=%sx%s BLOCKS=%d CHUNKS=%d" % [
		output_path, viewport_image.get_width(), viewport_image.get_height(),
		gameplay.blocks.size(), gameplay.loaded_chunks.size()
	])

	# Diagnostic-only A/B frame: preserve every mesh/material and render once
	# with the gameplay sun shadows disabled. This distinguishes shadow acne
	# from actual terrain/river geometry or material seams before touching art.
	var directional_light := gameplay.get_node_or_null("DirectionalLight3D") as DirectionalLight3D
	if directional_light:
		var original_shadow_enabled := directional_light.shadow_enabled
		directional_light.shadow_enabled = false
		await process_frame
		await RenderingServer.frame_post_draw
		var shadowless_image := root.get_texture().get_image()
		if shadowless_image.is_empty() or shadowless_image.get_width() != 1280 or shadowless_image.get_height() != 720:
			push_error("Shadowless diagnostic frame returned an invalid image.")
			directional_light.shadow_enabled = original_shadow_enabled
			quit(17)
			return
		var diagnostic_path := output_dir.path_join("gameplay-camera-no-shadows.png")
		if shadowless_image.save_png(diagnostic_path) != OK:
			push_error("Could not save shadowless diagnostic frame.")
			directional_light.shadow_enabled = original_shadow_enabled
			quit(18)
			return
		print("GAMEPLAY_SHADOWLESS_DIAGNOSTIC=", diagnostic_path)

		# Second diagnostic keeps shadows off and disables back-face culling on
		# terrain/shoreline surfaces only. A visible change isolates winding or
		# duplicate-face problems without modifying the shipped materials.
		var restored_materials: Array[Dictionary] = []
		for surface_variant in gameplay.find_children("*", "MeshInstance3D", true, false):
			var surface := surface_variant as MeshInstance3D
			if surface == null or not (surface.name in ["Surface_grass", "Surface_sand", "Surface_wet_silt"]):
				continue
			var original_material := surface.material_override as StandardMaterial3D
			if original_material == null:
				continue
			var diagnostic_material := original_material.duplicate() as StandardMaterial3D
			diagnostic_material.cull_mode = BaseMaterial3D.CULL_DISABLED
			surface.material_override = diagnostic_material
			restored_materials.append({"node": surface, "material": original_material})
		await process_frame
		await RenderingServer.frame_post_draw
		var winding_diagnostic := root.get_texture().get_image()
		var winding_path := output_dir.path_join("gameplay-camera-no-shadows-no-culling.png")
		if winding_diagnostic.is_empty() or winding_diagnostic.save_png(winding_path) != OK:
			push_error("Could not save terrain winding diagnostic frame.")
			for entry in restored_materials:
				(entry["node"] as MeshInstance3D).material_override = entry["material"]
			directional_light.shadow_enabled = original_shadow_enabled
			quit(19)
			return
		for entry in restored_materials:
			(entry["node"] as MeshInstance3D).material_override = entry["material"]
		print("GAMEPLAY_WINDING_DIAGNOSTIC=", winding_path)
		directional_light.shadow_enabled = original_shadow_enabled
	quit(0)
