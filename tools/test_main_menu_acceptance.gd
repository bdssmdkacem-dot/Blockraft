extends SceneTree

func _initialize() -> void:
	call_deferred("_run_checks")

func _fail(message: String, code: int) -> void:
	push_error("Acceptance test: " + message)
	quit(code)

func _run_checks() -> void:
	root.size = Vector2i(1280, 720)
	var packed := load("res://scenes/main_menu.tscn") as PackedScene
	if packed == null:
		_fail("main_menu.tscn failed to load", 2)
		return

	var scene := packed.instantiate() as Control
	if scene == null:
		_fail("menu root is not a Control", 3)
		return
	root.add_child(scene)
	current_scene = scene
	await process_frame
	await process_frame
	await process_frame

	var backdrop := scene.find_child("ThreeDMenuBackdrop", true, false) as SubViewportContainer
	if backdrop == null:
		_fail("real-time 3D menu backdrop is missing", 23)
		return
	var world_viewport := backdrop.get_node_or_null("WorldViewport") as SubViewport
	if world_viewport == null:
		_fail("3D menu SubViewport is missing", 24)
		return
	var world := world_viewport.get_node_or_null("VoxelMenuWorld") as Node3D
	if world == null:
		_fail("3D voxel menu world did not instantiate", 25)
		return
	var camera := world.find_child("MenuWorldCamera", true, false) as Camera3D
	if camera == null:
		_fail("3D menu world has no perspective camera", 26)
		return
	if camera.rotation.x > -0.05:
		_fail("menu camera is not pitched down toward the voxel landscape", 29)
		return
	if world.find_child("SunsetDisc", true, false) == null:
		_fail("menu sunset focal light is missing", 39)
		return
	if world.find_child("MenuSkyDome", true, false) != null:
		_fail("menu sky must use the scene environment without an intersecting opaque dome", 56)
		return
	var sky_backdrop := camera.find_child("MenuSkyBackdrop", true, false) as MeshInstance3D
	if sky_backdrop == null or not (sky_backdrop.mesh is QuadMesh):
		_fail("menu needs a camera-aligned gradient backdrop behind the 3D valley", 57)
		return
	var sky_quad := sky_backdrop.mesh as QuadMesh
	if sky_quad.size.x < 390.0 or sky_quad.size.y < 230.0:
		_fail("menu sky backdrop must overscan the viewport to avoid exposed edges", 58)
		return
	if world.find_child("GoldenHourSun", true, false) == null:
		_fail("3D menu world has no key light", 27)
		return
	if world.find_child("MountainBackdrop", true, false) == null:
		_fail("menu panorama is missing layered mountain and waterfall backdrop", 34)
		return
	var environment_nodes := world.find_children("*", "WorldEnvironment", true, false)
	var world_environment: WorldEnvironment = environment_nodes[0] as WorldEnvironment if not environment_nodes.is_empty() else null
	if world_environment == null or world_environment.environment == null:
		_fail("menu panorama has no controlled environment/tonemapping", 35)
		return
	if world_environment.environment.tonemap_exposure > 0.9 or world_environment.environment.ambient_light_energy > 0.32:
		_fail("menu lighting exceeds the visual exposure budget", 36)
		return
	var village := world.find_child("Village", true, false) as Node3D
	if village == null:
		_fail("village architecture root is missing", 37)
		return
	var houses := village.find_children("House_*", "Node3D", true, false)
	if houses.size() < 6:
		_fail("village must contain six distinct layered house builds", 37)
		return
	for house_node in houses:
		if house_node.get_child_count() < 30:
			_fail("village house is missing its roof, timber frame or facade details", 46)
			return
		if house_node.find_child("RoofSlope_Left", true, false) == null or house_node.find_child("RoofSlope_Right", true, false) == null:
			_fail("village roofs must use two explicit pitched mesh surfaces", 60)
			return
		if house_node.find_child("FrontGable", true, false) == null or house_node.find_child("RearGable", true, false) == null:
			_fail("village roof ends must have modeled gable geometry", 61)
			return
	var forests := world.find_child("Forests", true, false) as Node3D
	if forests == null or forests.get_child_count() < 90:
		_fail("menu woodland must contain mixed, irregular grove silhouettes rather than a sparse row", 62)
		return
	var river := world.find_child("River", true, false) as Node3D
	if river == null:
		_fail("menu panorama is missing its river and bridge", 38)
		return
	var water_surface := river.find_child("ContinuousWaterSurface", true, false) as MeshInstance3D
	if water_surface == null or not (water_surface.mesh is ArrayMesh):
		_fail("river must use a continuous generated ribbon mesh, not segmented box slabs", 47)
		return
	if water_surface.mesh.get_surface_count() != 1:
		_fail("continuous river ribbon must contain one indexed surface", 48)
		return
	var landscape := world.find_child("Landscape", true, false) as Node3D
	var rolling_terrain := landscape.find_child("RollingTerrain", true, false) as MeshInstance3D if landscape != null else null
	if rolling_terrain == null or not (rolling_terrain.mesh is ArrayMesh):
		_fail("menu landscape must use a generated rolling terrain mesh", 49)
		return
	var terrain_arrays := (rolling_terrain.mesh as ArrayMesh).surface_get_arrays(0)
	var terrain_vertices: PackedVector3Array = terrain_arrays[Mesh.ARRAY_VERTEX]
	var terrain_colors: PackedColorArray = terrain_arrays[Mesh.ARRAY_COLOR]
	if terrain_vertices.size() < 5000 or terrain_colors.size() != terrain_vertices.size():
		_fail("menu terrain must be a continuous, vertex-coloured valley surface", 52)
		return
	var terrain_bounds := rolling_terrain.mesh.get_aabb()
	if terrain_bounds.size.x < 200.0 or terrain_bounds.size.z < 200.0:
		_fail("menu terrain ends inside the camera view and exposes a hard platform edge", 53)
		return
	if terrain_bounds.size.y < 6.0:
		_fail("menu valley relief is too shallow to read as rolling terrain", 59)
		return
	if world.find_child("HeroForegroundLedge", true, false) != null:
		_fail("menu protagonist must stand on the shared landscape, not a detached display pedestal", 54)
		return
	if world.find_child("FloatingIsland", true, false) != null:
		_fail("menu skyline must not contain detached floating block islands", 28)
		return

	var hero := world.find_child("Protagonist", true, false) as Node3D
	if hero == null:
		_fail("menu protagonist is missing", 31)
		return
	if hero.get_child_count() < 24 or hero.find_child("DiamondPickaxe", true, false) == null:
		_fail("menu protagonist silhouette is missing layered clothing, backpack or pickaxe detail", 32)
		return
	if hero.position.x < -10.0:
		_fail("menu protagonist remains underneath the left action-button column", 42)
		return
	var mountain_ridges := world.find_children("MountainRidge_*", "MeshInstance3D", true, false)
	if mountain_ridges.size() < 5:
		_fail("panorama needs layered, continuous mountain ridge silhouettes", 43)
		return
	for ridge_node in mountain_ridges:
		var ridge_mesh := (ridge_node as MeshInstance3D).mesh
		if not (ridge_mesh is ArrayMesh) or ridge_mesh.get_surface_count() != 1:
			_fail("mountain silhouettes must use continuous triangulated ridge meshes", 55)
			return
	var castle := world.find_child("GatehouseCastle", true, false) as Node3D
	if castle == null or castle.get_child_count() < 120:
		_fail("menu castle lacks the layered facade and landmark detail pass", 33)
		return
	if castle.scale.x > 1.15:
		_fail("castle scale clips the upper landmark at menu framing", 44)
		return
	var foundation := castle.find_child("CastleFoundation", true, false) as MeshInstance3D
	if foundation == null or not (foundation.mesh is BoxMesh):
		_fail("castle must use a grounded, bounded foundation rather than a floating platform", 50)
		return
	var foundation_size := (foundation.mesh as BoxMesh).size
	if foundation_size.x > 15.0 or foundation_size.z > 12.0 or foundation_size.y > 0.5:
		_fail("castle foundation overwhelms the valley floor and village composition", 51)
		return

	var strip := scene.find_child("FeatureStrip", true, false) as HBoxContainer
	if strip == null:
		_fail("FeatureStrip is missing", 4)
		return
	if strip.get_child_count() != 6:
		_fail("expected six feature cards, got %s" % strip.get_child_count(), 5)
		return

	var buttons_found := {}
	for node in scene.find_children("*", "Button", true, false):
		if node is Button:
			buttons_found[(node as Button).text] = true
	var primary_ok := false
	for caption in buttons_found.keys():
		if "PLAY" in caption.to_upper() or caption.strip_edges().begins_with("▶"):
			primary_ok = true
			break
	if not primary_ok:
		_fail("missing Play action button", 6)
		return

	for card_node in strip.get_children():
		var card := card_node as Control
		if card == null:
			_fail("feature card is not a Control", 15)
			return
		if card.mouse_filter == Control.MOUSE_FILTER_IGNORE:
			_fail("feature card blocks neither input nor accessibility", 7)
			return

	scene._on_menu_action("settings")
	await process_frame
	var settings_panel := scene.find_child("SettingsPanel", true, false)
	if settings_panel == null:
		_fail("Settings action did not open SettingsPanel", 12)
		return
	if is_instance_valid(scene.dialog_layer):
		scene.dialog_layer.queue_free()
		scene.dialog_layer = null
	await process_frame
	scene._on_menu_action("help")
	await process_frame
	var dialog := scene.find_child("MenuDialog", true, false)
	if dialog == null:
		_fail("How to Play action did not open MenuDialog", 11)
		return
	if is_instance_valid(scene.dialog_layer):
		scene.dialog_layer.queue_free()
		scene.dialog_layer = null
	await process_frame

	var play_button := scene.find_child("PlayButton", true, false) as Button
	if play_button == null:
		_fail("PlayButton was not found for end-to-end interaction test", 30)
		return
	play_button.emit_signal("pressed")
	var transitioned := false
	for attempt in range(120):
		await process_frame
		if current_scene != null and str(current_scene.scene_file_path) == "res://scenes/main.tscn":
			transitioned = true
			break
	if not transitioned:
		_fail("Play button signal did not transition to scenes/main.tscn", 13)
		return

	# Let the deferred gameplay bootstrap finish before releasing the scene.
	# Freeing it on the first transition frame leaves queued world-generation
	# callbacks and resources alive at process shutdown.
	var gameplay_scene := current_scene
	var world_ready := false
	for attempt in range(180):
		if gameplay_scene == null or not is_instance_valid(gameplay_scene):
			break
		if bool(gameplay_scene.get("world_initialized")):
			world_ready = true
			break
		await process_frame
	if not world_ready:
		_fail("gameplay scene did not finish deferred initialization after Play", 45)
		return

	print("MENU_ACCEPTANCE_PASS: 3D world, six feature cards, primary actions, dialogs, and gameplay transition verified")
	if gameplay_scene != null and is_instance_valid(gameplay_scene):
		gameplay_scene.queue_free()
	if scene != null and is_instance_valid(scene):
		scene.queue_free()
	await process_frame
	await process_frame
	await physics_frame
	quit(0)
