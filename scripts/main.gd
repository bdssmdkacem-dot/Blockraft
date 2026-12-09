extends Node3D
## Voxel world expanded + resource depot.

const WORLD_RADIUS := 56
const MIN_Y := -6
const CHUNK_SIZE := 16
const VIEW_CHUNKS := 3
const MAX_CHUNK_BUILDS_PER_FRAME := 1
const SAVE_PATH := "user://world_blocks.json"
const SAVE_VERSION := 15
const PREVIOUS_SAVE_VERSION := 14
const AUTO_SAVE_INTERVAL := 8.0
# Spawn is anchored to the reserved, flat 7x7 pad: block (0, 4, 0) has its
# top face at y=5. Keep old saves and player edits from creating an overhead
# obstruction above the spawn point.
const SPAWN_X := 0.5
const SPAWN_Z := 0.5
const SPAWN_SURFACE_Y := 5.0
const SPAWN_CLEAR_MAX_Y := 80
const SPAWN_CONTACT_EPSILON := 0.04
const TERRAIN_SURFACE_KINDS := ["grass", "dirt", "stone", "rock", "sand", "gravel"]
const WATER_EDGE_BULGE := 0.07
const WATER_EDGE_CURVE_SEGMENTS := 16
const WATER_BANK_CROSS_SEGMENTS := 12
const WATER_BANK_GRID_SUBDIVISIONS := 8
const WATER_BANK_SAND_WIDTH := 0.32
const WATER_INTERIOR_EDGE_SEGMENTS := 2

var blocks: Dictionary = {}
var starter_forest_tree_bases: Array[Vector3i] = []
var block_mesh := BoxMesh.new()
var block_materials: Dictionary = {}
var world_root: Node3D
var chunk_root: Node3D
var loaded_chunks: Dictionary = {}
var player: CharacterBody3D
var inventory: Node
var crafting: Node
var landmark_report: Dictionary = {}
var landmark_state: Dictionary = {}
var hotbar_ui: HBoxContainer
var hotbar_slots: Array = []
var backpack_label: Label
var upgrade_btn: Button
var mining_fx: Node
var flora_fauna: Node
var toast_label: Label
var status_label: Label
var _chunk_timer := 0.0
var _last_player_chunk := Vector2i(9999, 9999)
var discovered: Dictionary = {}
var _chunk_queue: Array = []
var _save_dirty := false
var _autosave_timer := 0.0
var _last_save_time := 0.0
var world_initialized := false
# Runtime diagnostics consumed by the long-session acceptance test and debug HUD.
var chunk_build_count := 0
var chunk_build_ms_last := 0.0
var chunk_build_ms_peak := 0.0
var chunk_peak_loaded := 0
var chunk_render_triangle_count_total := 0
var chunk_render_vertex_bytes_total := 0
var chunk_render_full_cube_triangle_equivalent_total := 0
var chunk_render_face_quads_total := 0
# Cold-start terrain generation diagnostics (milliseconds).
var world_generation_ms := 0.0
var world_generation_heightfield_ms := 0.0
var world_generation_voxel_fill_ms := 0.0
var world_generation_block_count := 0
# Shared dry-land corner heights let adjacent voxel tops meet as continuous low-poly slopes.
# Water is excluded so the river stays level instead of inheriting averaged bank heights.
var terrain_surface_heights: Dictionary = {}
var terrain_corner_heights: Dictionary = {}

func _ready() -> void:
	player = get_node_or_null("Player") as CharacterBody3D
	if player:
		player.add_to_group("player")
		player.velocity = Vector3.ZERO
		player.global_position = Vector3(0.0, 6.0, 0.0)
	_spawn_guaranteed_floor()
	world_root = Node3D.new()
	world_root.name = "GeneratedWorld"
	add_child(world_root)
	chunk_root = Node3D.new()
	chunk_root.name = "Chunks"
	world_root.add_child(chunk_root)
	inventory = load("res://scripts/inventory.gd").new()
	inventory.name = "Inventory"
	add_child(inventory)
	mining_fx = load("res://scripts/mining_fx.gd").new()
	mining_fx.name = "MiningFX"
	add_child(mining_fx)
	var settings = load("res://scripts/settings.gd").new()
	settings.name = "Settings"
	add_child(settings)
	_setup_materials()
	_setup_environment()
	# Survival binds to the world's active environment during setup. Create the
	# WorldEnvironment first so day/night and weather can actually tint the sky.
	var survival = load("res://scripts/survival.gd").new()
	survival.name = "Survival"
	add_child(survival)
	survival.setup(self, settings)
	_setup_ui()
	_show_toast("Building expanded world...", 30.0)
	if player:
		var cam := player.get_node_or_null("PlayerCamera") as Camera3D
		if cam:
			cam.make_current()
	call_deferred("_initialize_world_async")

func _initialize_world_async() -> void:
	await get_tree().process_frame
	var restored := _load_world_snapshot()
	if not restored:
		_generate_world()
		if blocks.size() < 2000:
			_generate_world()
	if not restored:
		_clear_spawn_camera_corridor()
	_ensure_spawn_pad()
	if bool(landmark_state.get("generated", false)):
		# Restored worlds must never regenerate landmarks over player edits.
		landmark_report = landmark_state.duplicate(true)
	else:
		var landmark_builder = load("res://scripts/world_landmarks.gd").new()
		landmark_report = landmark_builder.populate(blocks)
		if bool(landmark_report.get("ok", false)):
			landmark_state = landmark_report.duplicate(true)
			landmark_state["generated"] = true
			mark_world_dirty()
		else:
			push_warning("Blockraft: could not find dry, level sites for castle and village")
	_carve_bridge_corridor()
	_rebuild_terrain_surface_cache_from_blocks()
	var distant_backdrop = load("res://scripts/distant_valley_backdrop.gd").new()
	distant_backdrop.setup(world_root, terrain_corner_heights, WORLD_RADIUS)
	_build_replacement_bridge()
	_spawn_depot()
	if player:
		player.velocity = Vector3.ZERO

	# Install collision for the actual spawn pad before positioning the player.
	# Never select an arbitrary nearby surface: old saves may contain floating
	# blocks or structures, which must not become the spawn point.
	var spawn_chunk := _chunk_key_from_world(0, 0)
	_load_chunk(spawn_chunk)
	_snap_player_to_surface()
	_last_player_chunk = Vector2i(9999, 9999)
	_update_chunks(false)

	flora_fauna = load("res://scripts/flora_fauna.gd").new()
	flora_fauna.name = "FloraFauna"
	add_child(flora_fauna)
	flora_fauna.setup(self, blocks)
	crafting = load("res://scripts/crafting.gd").new()
	crafting.name = "Crafting"
	add_child(crafting)
	crafting.setup(self, inventory)
	if player:
		player.velocity = Vector3.ZERO
		# A defensive final assertion prevents the old arbitrary-height fallback.
		if absf(player.global_position.x - SPAWN_X) > 0.01 or absf(player.global_position.z - SPAWN_Z) > 0.01 or absf(player.global_position.y - (SPAWN_SURFACE_Y + SPAWN_CONTACT_EPSILON)) > 0.1:
			_snap_player_to_surface()
	world_initialized = true
	_show_toast("Explore · dig · F=depot · B=upgrade bag · E=eat", 5.0)
	print("Blockraft world ready blocks=", blocks.size(), " chunks=", loaded_chunks.size(), " spawn=", player.global_position if player else Vector3.ZERO)

func _spawn_guaranteed_floor() -> void:
	var floor_y := 2.0
	# This is collision-only spawn insurance, not a visible world floor.
	# The former 100x100 green slab masked the procedural landscape and made
	# the world look like a flat platform with a distant vertical wall.
	var size := Vector3(14.0, 4.0, 14.0)
	var mi := MeshInstance3D.new()
	mi.name = "GuaranteedFloorMesh"
	mi.visible = false
	var box := BoxMesh.new()
	box.size = size
	mi.mesh = box
	mi.position = Vector3(0.0, floor_y, 0.0)
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.32, 0.62, 0.28)
	mat.roughness = 0.9
	mi.material_override = mat
	add_child(mi)
	var body := StaticBody3D.new()
	body.name = "GuaranteedFloorBody"
	body.position = Vector3(0.0, floor_y, 0.0)
	body.collision_layer = 1
	var col := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = size
	col.shape = shape
	body.add_child(col)
	add_child(body)
	if player:
		player.global_position = Vector3(0.0, floor_y + size.y * 0.5 + 1.2, 0.0)
		player.velocity = Vector3.ZERO

func _process(delta: float) -> void:
	if not world_initialized:
		return
	_chunk_timer -= delta
	if _chunk_timer <= 0.0:
		_chunk_timer = 0.25
		_update_chunks(false)
	var built := 0
	while built < MAX_CHUNK_BUILDS_PER_FRAME and not _chunk_queue.is_empty():
		var ck: Vector2i = _chunk_queue.pop_front()
		if not loaded_chunks.has(ck) and _is_chunk_needed(ck):
			_load_chunk(ck)
			built += 1
	_tick_autosave(delta)
	_check_fall_respawn()
	var surv = get_node_or_null("Survival")
	if surv:
		surv.tick(delta)

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_C and crafting:
			crafting.toggle()
		elif event.keycode == KEY_E:
			var surv = get_node_or_null("Survival")
			if surv:
				surv.try_eat()
		elif event.keycode == KEY_F:
			use_depot()

func _setup_environment() -> void:
	var we := WorldEnvironment.new()
	we.name = "WorldEnvironment"
	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	env.background_color = Color("#7aa8d8")
	var sky := Sky.new()
	var sky_mat := ProceduralSkyMaterial.new()
	sky_mat.sky_top_color = Color("#24466f")
	sky_mat.sky_horizon_color = Color("#d8ad80")
	sky_mat.ground_bottom_color = Color("#1e302d")
	sky_mat.ground_horizon_color = Color("#9b8068")
	sky_mat.sun_angle_max = 18.0
	sky.sky_material = sky_mat
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color("#91a8b8")
	env.ambient_light_energy = 0.36
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env.tonemap_exposure = 0.94
	env.fog_enabled = true
	env.fog_light_color = Color("#9aabb0")
	env.fog_density = 0.00034
	env.fog_aerial_perspective = 0.28
	we.environment = env
	add_child(we)

func _setup_materials() -> void:
	var colors := {
		"grass": Color(0.15, 0.29, 0.16), "dirt": Color(0.39, 0.26, 0.16),
		"stone": Color(0.48, 0.50, 0.52), "wood": Color(0.42, 0.25, 0.11),
		"sand": Color(0.72, 0.65, 0.47), "water": Color(0.06, 0.27, 0.48),
		"gravel": Color(0.55, 0.52, 0.48), "rock": Color(0.35, 0.36, 0.38),
		"coal": Color(0.12, 0.12, 0.14), "iron": Color(0.72, 0.58, 0.48),
		"gold": Color(0.92, 0.78, 0.22), "crystal": Color(0.45, 0.85, 0.95),
		"leaves": Color(0.15, 0.33, 0.16), "chest": Color(0.55, 0.32, 0.12),
		"planks": Color(0.68, 0.43, 0.22), "stone_brick": Color(0.58, 0.61, 0.62),
		"wet_silt": Color.WHITE,
	}
	for key in colors:
		var mat := StandardMaterial3D.new()
		mat.albedo_color = colors[key]
		# One shared voxel batch per material remains intact, but each surface
		# now has a physically coherent roughness response instead of the same
		# generic finish across grass, timber, stone and minerals.
		match key:
			"grass", "leaves", "wet_silt":
				mat.roughness = 0.98
			"stone", "rock", "stone_brick", "gravel":
				mat.roughness = 0.94
			"dirt", "sand":
				mat.roughness = 1.0
			"wood", "planks", "chest":
				mat.roughness = 0.86
			"coal":
				mat.roughness = 0.96
			"iron", "gold":
				mat.roughness = 0.42
				mat.metallic = 0.28
			"crystal":
				mat.roughness = 0.24
				mat.metallic = 0.08
			_:
				mat.roughness = 0.92
		if key == "wet_silt":
			mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			mat.cull_mode = BaseMaterial3D.CULL_DISABLED
		if key == "water":
			# Retain the project's alpha water contract, but keep opacity near-opaque so
			# submerged bank geometry cannot break the visible water sheet.
			mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			mat.albedo_color.a = 0.985
			# Keep water matte and non-metallic: the shallow river is stylised,
			# while mineral/crystal surfaces carry the stronger specular response.
			mat.roughness = 0.86
			mat.metallic = 0.0
			mat.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
			mat.metallic_specular = 0.0
			mat.emission_enabled = true
			mat.emission = Color(0.01, 0.04, 0.08)
			mat.emission_energy_multiplier = 0.035
		block_materials[key] = mat

func _clear_old_save() -> void:
	if FileAccess.file_exists(SAVE_PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE_PATH))
		var ud := DirAccess.open("user://")
		if ud and ud.file_exists("world_blocks.json"):
			ud.remove("world_blocks.json")
		print("Blockraft: cleared old save for new terrain")

func _carve_bridge_corridor() -> void:
	# Clear the former bank-to-bank crossing volume before rebuilding the
	# terrain corner cache. This prevents natural voxel tops from protruding
	# through the replacement deck or its approaches.
	var removed_blocks := 0
	for x in range(-2, 3):
		for z in range(-23, -11):
			for y in range(3, 25):
				var position := Vector3i(x, y, z)
				if blocks.has(position):
					blocks.erase(position)
					removed_blocks += 1
	print("BRIDGE_CLEARANCE_CARVE_PASS removed_terrain_blocks=", removed_blocks, " footprint=5x12 above_y=3")

func _build_replacement_bridge() -> void:
	var old_bridge := world_root.get_node_or_null("RiverBridge")
	if old_bridge:
		old_bridge.queue_free()
	var bridge_builder = load("res://scripts/wooden_truss_bridge.gd").new()
	bridge_builder.name = "RiverBridge"
	world_root.add_child(bridge_builder)
	bridge_builder.build()
	print("BRIDGE_REPLACEMENT_BUILT: independent timber truss mesh and static collision installed")

func _spawn_depot() -> void:
	var root := Node3D.new()
	root.name = "ResourceDepot"
	add_child(root)
	var base := StaticBody3D.new()
	base.collision_layer = 1
	base.set_meta("is_depot", true)
	var col := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = Vector3(2.2, 2.4, 2.2)
	col.shape = shape
	base.add_child(col)
	var mi := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = Vector3(2.2, 2.4, 2.2)
	mi.mesh = box
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.45, 0.28, 0.12)
	mi.material_override = mat
	base.add_child(mi)
	var roof := MeshInstance3D.new()
	var rbox := BoxMesh.new()
	rbox.size = Vector3(2.6, 0.35, 2.6)
	roof.mesh = rbox
	roof.position.y = 1.4
	var rmat := StandardMaterial3D.new()
	rmat.albedo_color = Color(0.55, 0.2, 0.12)
	roof.material_override = rmat
	base.add_child(roof)
	root.add_child(base)
	var top := 3
	for y in range(30, -5, -1):
		if blocks.has(Vector3i(3, y, 3)) and str(blocks[Vector3i(3, y, 3)]) != "water":
			top = y
			break
	base.position = Vector3(9.5, float(top) + 1.7, 8.5)

func use_depot() -> void:
	if inventory == null:
		return
	var moved: int = int(inventory.deposit_all())
	if moved > 0:
		_show_toast("Deposited %d items to warehouse" % moved, 2.0)
	else:
		_show_toast(inventory.storage_summary(), 2.5)
	if inventory.try_upgrade():
		_show_toast("Backpack upgraded: %s" % inventory.get_backpack_label(), 2.5)
	else:
		_show_toast(inventory.upgrade_cost_text(), 3.0)
	_refresh_backpack_ui()

func _primary_river_centerline(x: float) -> float:
	# Shared by world generation and acceptance tests so the continuity check
	# cannot silently drift from the procedural channel's actual path.
	return sin(x * 0.052) * 10.2 + cos(x * 0.026) * 4.4 + sin(x * 0.105 + 0.8) * 1.1

func _scenic_river_centerline(x: float) -> float:
	# Preserve the validated bridge-corridor channel centreline. The contour
	# refinement is performed by shared sub-cell water edges, not by shifting
	# the underlying channel away from the accepted approach geometry.
	return -15.0 - sin(x * 0.084) * 5.4 - cos(x * 0.036) * 1.5 + sin(x * 0.024 + 0.2) * 0.55

func _generate_world() -> void:
	var generation_started_usec := Time.get_ticks_usec()
	blocks.clear()
	starter_forest_tree_bases.clear()
	var rng := RandomNumberGenerator.new()
	rng.seed = 82417
	var heights: Dictionary = {}
	# Fractal simplex noise breaks up the long, straight sinusoidal ridges that
	# previously read as a continuous cliff wall in the third-person view.
	var terrain_noise := FastNoiseLite.new()
	terrain_noise.seed = 82417
	terrain_noise.noise_type = FastNoiseLite.TYPE_SIMPLEX
	terrain_noise.frequency = 0.040
	terrain_noise.fractal_type = FastNoiseLite.FRACTAL_FBM
	terrain_noise.fractal_octaves = 4
	terrain_noise.fractal_gain = 0.48
	for x in range(-WORLD_RADIUS, WORLD_RADIUS + 1):
		for z in range(-WORLD_RADIUS, WORLD_RADIUS + 1):
			var fx := float(x)
			var fz := float(z)
			var dist := sqrt(fx * fx + fz * fz)
			var h := 4.6
			h += sin(fx * 0.032) * cos(fz * 0.032) * 1.35
			h += sin(fx * 0.060 + 1.7) * 0.52 + cos(fz * 0.058 + 0.6) * 0.48
			h += sin(fx * 0.12 + fz * 0.06) * 0.20
			var local_relief := terrain_noise.get_noise_2d(fx, fz)
			h += local_relief * 3.0
			# Two broad Gaussian ridges frame the forward river valley. Their
			# gentle profiles restore visible mountain relief without creating
			# isolated spikes or abrupt voxel walls.
			var west_ridge := exp(-pow((fx + 19.0) / 10.0, 2.0) - pow((fz + 34.0) / 11.0, 2.0)) * 6.0
			var east_ridge := exp(-pow((fx - 20.0) / 12.0, 2.0) - pow((fz + 32.0) / 10.0, 2.0)) * 5.8
			h += west_ridge + east_ridge
			# Higher outer ridges are made from local noise peaks rather than one
			# broad cosine band, giving the skyline varied saddles and rounded hills.
			if dist > 22.0:
				var ridge_peak := maxf(0.0, terrain_noise.get_noise_2d(fx * 0.72 + 91.0, fz * 0.72 - 47.0))
				h += pow(ridge_peak, 1.65) * 3.0
			# Keep the spawn valley open, then blend into rolling hills instead
			# of creating a sudden high wall at the edge of the starter plateau.
			# Keep only the protected spawn pad level. Blend into the nearby
			# rolling terrain sooner so the starting area does not read as a
			# broad artificial tabletop.
			if dist < 3.5:
				h = 4.0
			elif dist < 7.5:
				h = lerpf(4.0, h, smoothstep(3.5, 7.5, dist))
			# Keep the channel centreline's lateral drift below half a voxel per step.
			# The previous steep sine could move the river diagonally by a full cell
			# between adjacent columns, leaving only corner-touching water tiles.
			var river_centerline := _primary_river_centerline(fx)
			var river_d := absf(fz - river_centerline)
			# The forward scenic tributary gives the spawn view a visible crossing.
			var scenic_river_centerline := _scenic_river_centerline(fx)
			var scenic_river_d := absf(fz - scenic_river_centerline)
			if dist > 12.0 and dist < 48.0:
				river_d = minf(river_d, scenic_river_d)
			var trib_d := absf(fx - cos(fz * 0.13) * 5.0 + 10.0)
			# A gently varying channel width avoids the ruler-straight, uniformly
			# narrow trench. Width modulation is low-frequency and deterministic.
			var main_river_width := 1.78 + sin(fx * 0.064 + fz * 0.028) * 0.26 + cos(fz * 0.046) * 0.10
			var in_main := river_d < main_river_width and dist > 7.0
			var in_trib := trib_d < 1.25 and dist > 11.0 and fz > 0.0
			var in_river := in_main or in_trib
			if in_river:
				# Deepen the channel centre and leave a shallow shelf near the bank.
				# The water surface stays level while its voxel depth changes gradually.
				var channel_distance := river_d
				var channel_width := main_river_width
				if in_trib and (not in_main or trib_d < river_d):
					channel_distance = trib_d
					channel_width = 1.25
				var edge_t := clampf(channel_distance / maxf(channel_width, 0.1), 0.0, 1.0)
				var channel_floor_height := lerpf(0.35, 1.2, edge_t)
				h = mini(h, channel_floor_height)
			else:
				# Treat the shoreline as a continuous landform, not a narrow
				# trench followed by a one-cell retaining wall. The profile starts
				# just outside the channel and eases into the surrounding valley
				# over several cells; the same profile is used by the main river
				# and its scenic tributary.
				var bank_distance := river_d
				var bank_inner_width := main_river_width
				if dist > 11.0 and fz > 0.0 and trib_d < bank_distance:
					bank_distance = trib_d
					bank_inner_width = 1.25
				var bank_outer_width := bank_inner_width + 3.25
				if bank_distance < bank_outer_width and dist > 7.0:
					var shoreline_t := smoothstep(bank_inner_width * 0.88, bank_outer_width, bank_distance)
					var bank_height := lerpf(1.15, h, shoreline_t)
					h = minf(h, bank_height)
			var in_lake := (fx + 22.0) * (fx + 22.0) + (fz - 18.0) * (fz - 18.0) < 55.0
			if in_lake:
				h = mini(h, 1.0)
			# Fade the terrain down toward the world perimeter. Without this
			# transition the finite map ends in a continuous 10+ block cliff
			# visible from the spawn camera, even when interior slopes are smooth.
			var edge_distance := float(WORLD_RADIUS - maxi(absi(x), absi(z)))
			if edge_distance < 32.0:
				h = lerpf(float(MIN_Y + 2), h, smoothstep(0.0, 32.0, edge_distance))
			heights[Vector2i(x, z)] = {
				"hf": clampf(h, float(MIN_Y + 2), 15.5),
				"river": in_river or in_lake,
				"river_d": mini(river_d if in_main else (trib_d if in_trib else 99.0), 99.0),
				"lake": in_lake,
			}
	for _pass in range(10):
		var next_map: Dictionary = {}
		for x in range(-WORLD_RADIUS, WORLD_RADIUS + 1):
			for z in range(-WORLD_RADIUS, WORLD_RADIUS + 1):
				var key := Vector2i(x, z)
				var info: Dictionary = heights[key]
				var hf: float = float(info["hf"])
				if bool(info["river"]):
					next_map[key] = hf
					continue
				var sum := hf * 2.0
				var wsum := 2.0
				for ox in [-1, 0, 1]:
					for oz in [-1, 0, 1]:
						if ox == 0 and oz == 0:
							continue
						var nkey := Vector2i(x + ox, z + oz)
						if not heights.has(nkey):
							continue
						var neighbor: Dictionary = heights[nkey]
						var nw := 1.0 if (ox == 0 or oz == 0) else 0.55
						sum += float(neighbor["hf"]) * nw
						wsum += nw
				next_map[key] = lerpf(hf, sum / wsum, 0.55)
		for key in next_map.keys():
			var info2: Dictionary = heights[key]
			info2["hf"] = next_map[key]
			heights[key] = info2
	for x in range(-WORLD_RADIUS, WORLD_RADIUS + 1):
		for z in range(-WORLD_RADIUS, WORLD_RADIUS + 1):
			var key := Vector2i(x, z)
			var info: Dictionary = heights[key]
			var hi := clampi(int(round(float(info["hf"]))), MIN_Y + 2, 17)
			info["h"] = hi
			var dist2 := sqrt(float(x * x + z * z))
			var path := false
			if not bool(info["river"]) and dist2 > 4.0 and dist2 < 28.0 and hi >= 3 and hi <= 6:
				var along := absf(float(z) - sin(float(x) * 0.09) * 5.0)
				if along < 1.35:
					path = true
			info["path"] = path
			heights[key] = info

	# Smooth only the designated walkable path corridor. Water channels and high
	# mountain terrain are never modified by this pass.
	for _path_pass in range(2):
		var path_updates: Dictionary = {}
		for x in range(-WORLD_RADIUS, WORLD_RADIUS + 1):
			for z in range(-WORLD_RADIUS, WORLD_RADIUS + 1):
				var key := Vector2i(x, z)
				var info: Dictionary = heights[key]
				if not bool(info.get("path", false)) or bool(info["river"]):
					continue
				var original := float(info["hf"])
				var total := original * 2.0
				var weight := 2.0
				for ox in [-1, 0, 1]:
					for oz in [-1, 0, 1]:
						if ox == 0 and oz == 0:
							continue
						var neighbor_key := Vector2i(x + ox, z + oz)
						if not heights.has(neighbor_key):
							continue
						var neighbor: Dictionary = heights[neighbor_key]
						if not bool(neighbor.get("path", false)) or bool(neighbor["river"]):
							continue
						var neighbor_weight := 1.0 if ox == 0 or oz == 0 else 0.6
						total += float(neighbor["hf"]) * neighbor_weight
						weight += neighbor_weight
				path_updates[key] = clampf(lerpf(original, total / weight, 0.65), 3.0, 6.0)
		for key in path_updates:
			var path_info: Dictionary = heights[key]
			path_info["hf"] = float(path_updates[key])
			path_info["h"] = clampi(int(round(float(path_updates[key]))), 3, 6)
			heights[key] = path_info

	# Erode every non-water terrain edge into a walkable slope. The earlier
	# near-water exemption preserved abrupt river cliffs, and the rounded voxel
	# heights then turned modest height differences into vertical rock faces.
	# This bounded-neighbour relaxation limits each grid step before voxelizing.
	const MAX_WALKABLE_HEIGHT_STEP := 0.50
	for _slope_pass in range(32):
		var slope_updates: Dictionary = {}
		for x in range(-WORLD_RADIUS, WORLD_RADIUS + 1):
			for z in range(-WORLD_RADIUS, WORLD_RADIUS + 1):
				var key := Vector2i(x, z)
				var info: Dictionary = heights[key]
				var current_height := float(info["hf"])
				if bool(info["river"]):
					slope_updates[key] = current_height
					continue
				var lower_bound := -INF
				var upper_bound := INF
				for ox in [-1, 0, 1]:
					for oz in [-1, 0, 1]:
						if ox == 0 and oz == 0:
							continue
						var neighbor_key := Vector2i(x + ox, z + oz)
						if not heights.has(neighbor_key):
							continue
						var neighbor: Dictionary = heights[neighbor_key]
						var neighbor_height := float(neighbor["hf"])
						lower_bound = maxf(lower_bound, neighbor_height - MAX_WALKABLE_HEIGHT_STEP)
						upper_bound = minf(upper_bound, neighbor_height + MAX_WALKABLE_HEIGHT_STEP)
				var constrained_height: float
				if lower_bound <= upper_bound:
					constrained_height = clampf(current_height, lower_bound, upper_bound)
				else:
					constrained_height = (lower_bound + upper_bound) * 0.5
				slope_updates[key] = constrained_height
		for key in slope_updates:
			var slope_info: Dictionary = heights[key]
			slope_info["hf"] = float(slope_updates[key])
			heights[key] = slope_info
	for key in heights:
		var final_info: Dictionary = heights[key]
		final_info["h"] = clampi(int(round(float(final_info["hf"]))), MIN_Y + 2, 13)
		heights[key] = final_info
	# Quantization can turn two compliant floating-point slopes into a two-voxel
	# cliff. Relax the final integer surface as well, while keeping river floors
	# fixed so the water channels remain recessed and readable.
	for _integer_pass in range(48):
		var integer_updates: Dictionary = {}
		for x in range(-WORLD_RADIUS, WORLD_RADIUS + 1):
			for z in range(-WORLD_RADIUS, WORLD_RADIUS + 1):
				var key := Vector2i(x, z)
				var info: Dictionary = heights[key]
				# Preserve every generated river-floor column through integer quantization.
				# Raising a shallow channel cell to water level turns it into a dry gap.
				if bool(info["river"]):
					continue
				var current_height := int(info["h"])
				var lower_bound := MIN_Y + 2
				var upper_bound := 13
				for ox in [-1, 0, 1]:
					for oz in [-1, 0, 1]:
						if ox == 0 and oz == 0:
							continue
						var neighbor_key := Vector2i(x + ox, z + oz)
						if not heights.has(neighbor_key):
							continue
						var neighbor: Dictionary = heights[neighbor_key]
						# Keep river-floor columns fixed, but include their height when
						# constraining adjacent dry banks to a one-block transition.
						var neighbor_height := int(neighbor["h"])
						lower_bound = maxi(lower_bound, neighbor_height - 1)
						upper_bound = mini(upper_bound, neighbor_height + 1)
				integer_updates[key] = clampi(current_height, lower_bound, upper_bound) if lower_bound <= upper_bound else int(round((lower_bound + upper_bound) * 0.5))
		for key in integer_updates:
			var info: Dictionary = heights[key]
			info["h"] = int(integer_updates[key])
			heights[key] = info

	# The bounded float-slope and simultaneous integer passes above are the
	# single source of truth for walkable one-block terrain transitions. Avoid
	# the former 32-pass in-place lowering sweep, which flattened distant ridges.

	var voxel_fill_started_usec := Time.get_ticks_usec()
	for x in range(-WORLD_RADIUS, WORLD_RADIUS + 1):
		for z in range(-WORLD_RADIUS, WORLD_RADIUS + 1):
			var info: Dictionary = heights[Vector2i(x, z)]
			var height: int = int(info["h"])
			var is_river: bool = bool(info["river"])
			var river_d: float = float(info["river_d"])
			var max_dh := 0
			for ox in [-1, 0, 1]:
				for oz in [-1, 0, 1]:
					if ox == 0 and oz == 0: continue
					var nkey := Vector2i(x + ox, z + oz)
					if heights.has(nkey):
						max_dh = maxi(max_dh, absi(height - int(heights[nkey]["h"])))
			var steep := max_dh >= 1 and height >= 8
			var water_level := 2
			for y in range(MIN_Y, height + 1):
				var kind := "stone"
				if is_river and y < water_level: kind = "dirt"
				elif y == height:
					if is_river: kind = "sand" if river_d < 1.85 or bool(info["lake"]) else "dirt"
					elif steep: kind = "rock" if height >= 7 else "stone"
					elif height <= 3 and river_d < 1.55: kind = "sand"
					elif bool(info.get("path", false)): kind = "dirt"
					else: kind = "grass"
				elif y >= height - 1:
					if is_river or (height <= 3 and river_d < 1.55): kind = "sand"
					elif steep: kind = "stone"
					else: kind = "dirt"
				elif y >= height - 3: kind = "dirt" if not steep else "stone"
				else:
					kind = "stone"
					if y <= height - 4 and y >= MIN_Y + 1:
						var n := _ore_noise(x, y, z)
						if n > 0.82 and y <= 2: kind = "crystal"
						elif n > 0.72 and y <= 4: kind = "gold"
						elif n > 0.62: kind = "iron"
						elif n > 0.52: kind = "coal"
				blocks[Vector3i(x, y, z)] = kind
			if is_river:
				for wy in range(height + 1, water_level + 1):
					blocks[Vector3i(x, wy, z)] = "water"
				if height < water_level:
					blocks[Vector3i(x, water_level, z)] = "water"
			if not is_river and river_d < 1.72 and height <= water_level + 1 and rng.randf() < 0.35:
				blocks[Vector3i(x, height, z)] = "gravel"
			var camera_clearance := Vector2(float(x), float(z)).length()
			var tree_edge_clearance := float(WORLD_RADIUS - maxi(absi(x), absi(z)))
			var opening_camera_corridor: bool = z < -3 and z > -40 and abs(x) < 4
			if not is_river and not steep and height >= 4 and height <= 14 and abs(x) > 10 and abs(z) > 5 and camera_clearance >= 18.0 and camera_clearance <= 30.0 and tree_edge_clearance > 16.0 and not opening_camera_corridor:
				# Keep tree crowns grounded within the visible playable basin.
				# Trees on the far perimeter or central horizon were technically
				# supported, but their trunks fell below the camera horizon and
				# made detached leaf clusters appear to float in the sky.
				var forest_signal := sin(float(x) * 0.17) * cos(float(z) * 0.19)
				var tree_chance := 0.045 if forest_signal > 0.35 else 0.018
				if camera_clearance < 22.0:
					tree_chance *= 0.55
				elif camera_clearance < 30.0:
					tree_chance *= 0.80
				if river_d < 8.0: tree_chance *= 0.45
				if rng.randf() < tree_chance:
					_make_tree(x, height + 1, z, rng)
			if not is_river and not steep and height >= 3 and abs(x) > 10 and abs(z) > 10 and rng.randf() < 0.0024:
				blocks[Vector3i(x, height + 1, z)] = "chest"

	# Guarantee visible trees on both sides of the starter river. Search the
	# generated heightfield rather than relying on a few fixed coordinates:
	# the scenic channel moves with the seeded centerline and can invalidate
	# hard-coded points. Keep the trunks at mid-distance so their crowns frame,
	# rather than dominate, the river and third-person camera.
	var flank_tree_count := 0
	for side_value in [-1, 1]:
		var side_sign: int = int(side_value)
		for target_z_value in [-22, -27]:
			var target_z: int = int(target_z_value)
			var best_position := Vector2i.ZERO
			var best_height := 0
			var best_score := INF
			var found_candidate := false
			for candidate_x_offset in range(8, 19):
				var candidate_x: int = side_sign * candidate_x_offset
				for candidate_z in range(-40, -20):
					var candidate_key := Vector2i(candidate_x, candidate_z)
					if not heights.has(candidate_key):
						continue
					var candidate_info: Dictionary = heights[candidate_key]
					var candidate_height := int(candidate_info["h"])
					if bool(candidate_info["river"]) or candidate_height < 4 or candidate_height > 12:
						continue
					if bool(candidate_info.get("path", false)):
						continue
					var radial_distance := Vector2(float(candidate_x), float(candidate_z)).length()
					var river_clearance := absf(float(candidate_z) - _primary_river_centerline(float(candidate_x)))
					if radial_distance > 12.0 and radial_distance < 48.0:
						river_clearance = minf(river_clearance, absf(float(candidate_z) - _scenic_river_centerline(float(candidate_x))))
					if radial_distance > 11.0 and candidate_z > 0:
						var tributary_clearance := absf(float(candidate_x) - cos(float(candidate_z) * 0.13) * 5.0 + 10.0)
						river_clearance = minf(river_clearance, tributary_clearance)
					# Keep trunks at least 1.4 blocks beyond the 4.4-block bank
					# transition so the river remains open in the review camera.
					if river_clearance < 5.8:
						continue
					var local_max_step := 0
					for offset in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]:
						var neighbor_key: Vector2i = candidate_key + Vector2i(int(offset.x), int(offset.y))
						if heights.has(neighbor_key):
							local_max_step = maxi(local_max_step, absi(candidate_height - int(heights[neighbor_key]["h"])))
					if local_max_step >= 1 and candidate_height >= 8:
						continue
					var base_position := Vector3i(candidate_x, candidate_height + 1, candidate_z)
					var existing_kind := str(blocks.get(base_position, ""))
					if existing_kind != "" and existing_kind != "wood":
						continue
					var too_close_to_previous := false
					for previous_base in starter_forest_tree_bases:
						var separation := Vector2(float(previous_base.x - candidate_x), float(previous_base.z - candidate_z)).length()
						if separation < 6.0:
							too_close_to_previous = true
							break
					if too_close_to_previous:
						continue
					var score := absf(float(candidate_x_offset) - 11.0) + absf(float(candidate_z - target_z)) * 0.65 + absf(river_clearance - 7.0) * 0.25
					if score < best_score:
						best_score = score
						best_position = candidate_key
						best_height = candidate_height
						found_candidate = true
			if not found_candidate:
				continue
			var tree_base := Vector3i(best_position.x, best_height + 1, best_position.y)
			if str(blocks.get(tree_base, "")) != "wood":
				_make_tree(best_position.x, best_height + 1, best_position.y, rng)
			starter_forest_tree_bases.append(tree_base)
			flank_tree_count += 1
	print("STARTER_FOREST_FLANKS trees_placed=", flank_tree_count, " bases=", starter_forest_tree_bases)

	# Guarantee one discoverable chest in the generated overworld. The
	# procedural rarity roll remains for additional loot, but a fixed seed must
	# never produce a world with no chest at all.
	var guaranteed_chest_placed := false
	for radius in range(16, 25):
		if guaranteed_chest_placed:
			break
		for x in range(11, 25):
			if guaranteed_chest_placed:
				break
			for z in range(11, 25):
				if Vector2(float(x), float(z)).length() < float(radius - 1) or Vector2(float(x), float(z)).length() > float(radius + 1):
					continue
				var top := MIN_Y - 1
				var wet := false
				for y in range(MIN_Y, 15):
					var kind := str(blocks.get(Vector3i(x, y, z), ""))
					if kind == "water":
						wet = true
					if kind in ["grass", "dirt", "stone", "rock", "sand", "gravel"]:
						top = maxi(top, y)
				if wet or top < 3 or blocks.has(Vector3i(x, top + 1, z)) or blocks.has(Vector3i(x, top + 2, z)):
					continue
				blocks[Vector3i(x, top + 1, z)] = "chest"
				guaranteed_chest_placed = true
				break
	if not guaranteed_chest_placed:
			push_warning("Blockraft: could not place guaranteed overworld chest")
	else:
		print("BLOCKRAFT_GUARANTEED_CHEST position found")

	# The former voxel-block footbridge is intentionally removed. A dedicated
	# timber-truss assembly is installed after terrain generation and owns its
	# own render meshes and static collision instead of patching voxel blocks.
	world_generation_heightfield_ms = float(voxel_fill_started_usec - generation_started_usec) / 1000.0
	world_generation_voxel_fill_ms = float(Time.get_ticks_usec() - voxel_fill_started_usec) / 1000.0
	world_generation_ms = float(Time.get_ticks_usec() - generation_started_usec) / 1000.0
	world_generation_block_count = blocks.size()
	print("WORLD_GENERATION_METRICS total_ms=", snappedf(world_generation_ms, 0.1),
		" heightfield_and_relaxation_ms=", snappedf(world_generation_heightfield_ms, 0.1),
		" voxel_fill_and_decoration_ms=", snappedf(world_generation_voxel_fill_ms, 0.1),
		" blocks=", world_generation_block_count)

func _ore_noise(x: int, y: int, z: int) -> float:
	return 0.5 + 0.5 * sin(float(x) * 0.19 + float(y) * 0.37) * cos(float(z) * 0.17 + float(y) * 0.23) * sin(float(x + z) * 0.11 + float(y) * 0.29)

func _make_tree(x: int, y: int, z: int, rng: RandomNumberGenerator = null) -> void:
	var r := rng if rng else RandomNumberGenerator.new()
	var trunk := 3 + r.randi_range(0, 2)
	for dy in range(trunk):
		blocks[Vector3i(x, y + dy, z)] = "wood"
	# A tapered, broken canopy keeps sight lines open while retaining a full
	# voxel-tree silhouette. Sparse outer leaves avoid solid green walls.
	var canopy_y := y + trunk - 1
	var radius := 1
	for dy in range(-1, 4):
		var layer_radius := maxi(1, radius - (1 if dy == 3 else 0))
		for dx in range(-radius, radius + 1):
			for dz in range(-radius, radius + 1):
				var dist: int = absi(dx) + absi(dz)
				if dist > layer_radius * 2 + 1:
					continue
				if dist > layer_radius + 1 and r.randf() < 0.55:
					continue
				if dy == -1 and dist > 1:
					continue
				var p := Vector3i(x + dx, canopy_y + dy, z + dz)
				# Keep every leaf cell physically connected to the trunk or an
				# earlier canopy layer; random gaps must not create floating leaves.
				var connected_to_tree := false
				for support_offset in [Vector3i.UP, Vector3i.DOWN, Vector3i.LEFT, Vector3i.RIGHT, Vector3i.FORWARD, Vector3i.BACK]:
					var support_kind := str(blocks.get(p + support_offset, ""))
					if support_kind in ["wood", "leaves"]:
						connected_to_tree = true
						break
				if not blocks.has(p) and connected_to_tree:
					blocks[p] = "leaves"

func _ensure_spawn_pad() -> void:
	# Reserve a level 7x7 landing area, then blend it into the original terrain.
	# Preserve the surrounding natural heights as much as possible: each ramp
	# column may differ by only one block per ring from its nearest pad edge.
	var original_heights: Dictionary = {}
	for position in blocks:
		var pos: Vector3i = position
		if abs(pos.x) > 8 or abs(pos.z) > 8 or str(blocks[position]) not in TERRAIN_SURFACE_KINDS:
			continue
		var key := Vector2i(pos.x, pos.z)
		original_heights[key] = maxi(int(original_heights.get(key, MIN_Y)), pos.y)
	var target_heights: Dictionary = {}
	for x in range(-8, 9):
		for z in range(-8, 9):
			var distance := maxi(absi(x), absi(z))
			var boundary_x := clampi(x, -3, 3)
			var boundary_z := clampi(z, -3, 3)
			var boundary_height := 3 if absi(boundary_x) == 3 or absi(boundary_z) == 3 else 4
			var target_height := boundary_height
			if distance <= 3:
				target_height = 3 if distance == 3 else 4
			else:
				var original_height := int(original_heights.get(Vector2i(x, z), boundary_height))
				var allowed_steps := distance - 3
				target_height = clampi(original_height, boundary_height - allowed_steps, boundary_height + allowed_steps)
			target_heights[Vector2i(x, z)] = target_height
	# A few local passes preserve the original landscape while eliminating any
	# quantized two-block seams where the ramp meets natural ground.
	for _ramp_pass in range(4):
		var ramp_changed := false
		for x in range(-8, 9):
			for z in range(-8, 9):
				var key := Vector2i(x, z)
				var height := int(target_heights[key])
				for offset in [Vector2i(1, 0), Vector2i(0, 1)]:
					var neighbor_key: Vector2i = key + offset
					if not target_heights.has(neighbor_key):
						continue
					var neighbor_height := int(target_heights[neighbor_key])
					if height > neighbor_height + 1:
						target_heights[key] = neighbor_height + 1
						height = neighbor_height + 1
						ramp_changed = true
					elif neighbor_height > height + 1:
						target_heights[neighbor_key] = height + 1
						ramp_changed = true
		if not ramp_changed:
			break
	for x in range(-8, 9):
		for z in range(-8, 9):
			var key := Vector2i(x, z)
			var surface_y := int(target_heights[key])
			var original_y := int(original_heights.get(key, surface_y))
			for y in range(mini(original_y, surface_y) + 1, SPAWN_CLEAR_MAX_Y + 1):
				blocks.erase(Vector3i(x, y, z))
			if surface_y > original_y:
				for y in range(original_y + 1, surface_y):
					blocks[Vector3i(x, y, z)] = "dirt"
			blocks[Vector3i(x, surface_y - 1, z)] = "dirt"
			blocks[Vector3i(x, surface_y, z)] = "grass"

func _clear_spawn_camera_corridor() -> void:
	# Clear only the protected landing pocket and a narrow player-width sightline.
	# The previous 57-column forward wedge erased the entire starter forest and
	# left the gameplay camera looking across an empty green basin.
	var near_foliage_removed := 0
	for x in range(-16, 17):
		for z in range(-16, 17):
			if Vector2(float(x), float(z)).length() > 16.0:
				continue
			for y in range(5, 31):
				var pos := Vector3i(x, y, z)
				var kind := str(blocks.get(pos, ""))
				# Keep the outer bridge posts even where the landing-radius pass
				# overlaps the southern end of the bridge.
				var is_bridge_rail_post := pos.y == 5 and absi(pos.x) == 2 and pos.z in [-20, -18, -16, -14]
				if kind in ["wood", "leaves"] and not is_bridge_rail_post:
					blocks.erase(pos)
					near_foliage_removed += 1
	# Preserve both forest flanks while keeping a four-column clear corridor
	# toward the footbridge. This restores visible tree framing without placing
	# foliage directly in front of the player or obscuring the crossing.
	var forward_removed := 0
	for x in range(-8, 9):
		for z in range(-42, -3):
			for y in range(5, 31):
				var pos := Vector3i(x, y, z)
				var kind := str(blocks.get(pos, ""))
				# The camera corridor clears foliage, not bridge architecture.
				# These four raised outer posts sit inside the forward sightline;
				# preserve them so the bridge rail remains complete after cleanup.
				var is_bridge_rail_post := pos.y == 5 and absi(pos.x) == 2 and pos.z in [-20, -18, -16, -14]
				if kind in ["wood", "leaves"] and not is_bridge_rail_post:
					blocks.erase(pos)
					forward_removed += 1
	if near_foliage_removed > 0 or forward_removed > 0:
		print("BLOCKRAFT_CAMERA_CORRIDOR_CLEAR removed_near_foliage=", near_foliage_removed,
			" removed_forward_foliage=", forward_removed)

func _snap_player_to_surface() -> void:
	if player == null:
		return
	# _ensure_spawn_pad() guarantees a solid grass block at (0, 4, 0), whose
	# top is y=5.0. Place the character capsule just above that known surface;
	# do not search for the nearest surface, which can be a floating structure.
	var ground := Vector3i(0, 4, 0)
	if not blocks.has(ground) or str(blocks.get(ground, "")) == "water":
		blocks[ground] = "grass"
	player.global_position = Vector3(SPAWN_X, SPAWN_SURFACE_Y + SPAWN_CONTACT_EPSILON, SPAWN_Z)
	player.velocity = Vector3.ZERO
	print("BLOCKRAFT_SPAWN_SAFE position=", player.global_position, " ground=", str(blocks.get(ground, "missing")))

func _chunk_key_from_world(wx: int, wz: int) -> Vector2i:
	return Vector2i(int(floor(float(wx) / float(CHUNK_SIZE))), int(floor(float(wz) / float(CHUNK_SIZE))))

func _is_chunk_needed(ck: Vector2i) -> bool:
	if player == null: return false
	var pc := _chunk_key_from_world(int(floor(player.global_position.x)), int(floor(player.global_position.z)))
	return abs(ck.x - pc.x) <= VIEW_CHUNKS and abs(ck.y - pc.y) <= VIEW_CHUNKS

func _update_chunks(force: bool) -> void:
	if player == null: return
	var pc := _chunk_key_from_world(int(floor(player.global_position.x)), int(floor(player.global_position.z)))
	if not force and pc == _last_player_chunk: return
	_last_player_chunk = pc
	var needed: Dictionary = {}
	for cx in range(pc.x - VIEW_CHUNKS, pc.x + VIEW_CHUNKS + 1):
		for cz in range(pc.y - VIEW_CHUNKS, pc.y + VIEW_CHUNKS + 1):
			needed[Vector2i(cx, cz)] = true
	var to_remove: Array = []
	for key in loaded_chunks.keys():
		if not needed.has(key): to_remove.append(key)
	for key in to_remove:
		var node: Node = loaded_chunks[key]
		if is_instance_valid(node): node.queue_free()
		loaded_chunks.erase(key)
	_chunk_queue.clear()
	var pending: Array = []
	for key in needed.keys():
		if not loaded_chunks.has(key): pending.append(key)
	pending.sort_custom(func(a, b): return (absi(a.x - pc.x) + absi(a.y - pc.y)) < (absi(b.x - pc.x) + absi(b.y - pc.y)))
	for key in pending: _chunk_queue.append(key)
	if force:
		while not _chunk_queue.is_empty():
			var ck2: Vector2i = _chunk_queue.pop_front()
			if not loaded_chunks.has(ck2):
				_load_chunk(ck2)

func _is_exposed(pos: Vector3i) -> bool:
	for d in [Vector3i(1,0,0), Vector3i(-1,0,0), Vector3i(0,1,0), Vector3i(0,-1,0), Vector3i(0,0,1), Vector3i(0,0,-1)]:
		var n: Vector3i = pos + d
		if not blocks.has(n) or str(blocks[n]) == "water": return true
	return false

func _load_chunk(ck: Vector2i) -> void:
	if loaded_chunks.has(ck): return
	var build_started := Time.get_ticks_msec()
	var root := Node3D.new()
	root.name = "Chunk_%d_%d" % [ck.x, ck.y]
	chunk_root.add_child(root)
	loaded_chunks[ck] = root
	var x0 := ck.x * CHUNK_SIZE
	var z0 := ck.y * CHUNK_SIZE
	var render_groups: Dictionary = {}
	var collision_faces := PackedVector3Array()
	var block_count := 0
	var collision_face_count := 0
	for x in range(x0, x0 + CHUNK_SIZE):
		for z in range(z0, z0 + CHUNK_SIZE):
			for y in range(MIN_Y, 28):
				var pos := Vector3i(x, y, z)
				if not blocks.has(pos): continue
				var kind := str(blocks[pos])
				if not (_is_exposed(pos) or kind in ["chest", "water"]):
					continue
				if kind != "water":
					collision_face_count += _append_exposed_collision_faces(collision_faces, pos)
				_append_exposed_render_faces(render_groups, pos, kind, x0, x0 + CHUNK_SIZE)
				block_count += 1
	# Build one chunk-owned bank surface. Adjacent cell patches are welded by
	# exact quantized world-space position before either renderer or collider
	# receives the mesh, so internal cell seams share indexed vertices.
	var bank_generation_started_usec := Time.get_ticks_usec()
	var bank_surface := _build_chunk_integrated_bank_surface(ck)
	var bank_generation_usec := Time.get_ticks_usec() - bank_generation_started_usec
	if not (bank_surface["indices"] as PackedInt32Array).is_empty():
		var bank_group: Dictionary = render_groups.get("wet_silt", {
			"vertices": PackedVector3Array(),
			"normals": PackedVector3Array(),
			"colors": PackedColorArray(),
			"indices": PackedInt32Array()
		})
		var existing_bank_vertices: PackedVector3Array = bank_group["vertices"]
		var existing_bank_normals: PackedVector3Array = bank_group["normals"]
		var existing_bank_colors: PackedColorArray = bank_group["colors"]
		var existing_bank_indices: PackedInt32Array = bank_group["indices"]
		var bank_base_index := existing_bank_vertices.size()
		var rebased_bank_indices := PackedInt32Array()
		for bank_index in bank_surface["indices"]:
			rebased_bank_indices.append(bank_base_index + int(bank_index))
		bank_group["vertices"] = existing_bank_vertices + (bank_surface["vertices"] as PackedVector3Array)
		bank_group["normals"] = existing_bank_normals + (bank_surface["normals"] as PackedVector3Array)
		bank_group["colors"] = existing_bank_colors + (bank_surface["colors"] as PackedColorArray)
		bank_group["indices"] = existing_bank_indices + rebased_bank_indices
		render_groups["wet_silt"] = bank_group
		var bank_vertices: PackedVector3Array = bank_surface["vertices"]
		var bank_indices: PackedInt32Array = bank_surface["indices"]
		var bank_triangle_count := _append_chunk_bank_collision(collision_faces, bank_surface)
		print("RIVER_CHUNK_BANK_STITCH_PASS chunk=", root.name, " shared_vertices=", bank_vertices.size(), " triangles=", bank_triangle_count, " bank_generation_usec=", bank_generation_usec)
	var render_triangles := 0
	var render_vertex_bytes := 0
	var render_face_quads := 0
	for group_variant in render_groups.keys():
		var render_group: Dictionary = render_groups[group_variant]
		var group_vertices: PackedVector3Array = render_group["vertices"]
		var group_indices: PackedInt32Array = render_group["indices"]
		render_triangles += int(group_indices.size() / 3)
		render_face_quads += int(group_indices.size() / 6)
		render_vertex_bytes += group_vertices.size() * 40 + group_indices.size() * 4
	chunk_render_triangle_count_total += render_triangles
	chunk_render_vertex_bytes_total += render_vertex_bytes
	chunk_render_full_cube_triangle_equivalent_total += block_count * 12
	chunk_render_face_quads_total += render_face_quads
	_build_chunk_surface_meshes(root, render_groups)
	if not collision_faces.is_empty():
		var body := StaticBody3D.new()
		body.name = "ChunkCollision"
		body.collision_layer = 1
		body.collision_mask = 0
		body.set_meta("chunk_key", ck)
		var collision := CollisionShape3D.new()
		collision.name = "ChunkCollisionShape"
		var shape := ConcavePolygonShape3D.new()
		shape.set_faces(collision_faces)
		# Exposed voxel faces meet the CharacterBody from either side during
		# spawn settling, chunk rebuilds, and slopes. Two-sided collision avoids
		# a winding-dependent hole in the concave chunk surface that let the
		# player fall through the spawn floor.
		shape.set_backface_collision_enabled(true)
		collision.shape = shape
		body.add_child(collision)
		root.add_child(body)
	chunk_build_count += 1
	chunk_build_ms_last = float(Time.get_ticks_msec() - build_started)
	chunk_build_ms_peak = maxf(chunk_build_ms_peak, chunk_build_ms_last)
	chunk_peak_loaded = maxi(chunk_peak_loaded, loaded_chunks.size())
	if OS.is_debug_build():
		print("CHUNK_PERF key=", ck, " blocks=", block_count, " batches=", render_groups.size(), " collision_faces=", collision_face_count, " render_triangles=", render_triangles, " full_cube_triangles=", block_count * 12, " render_face_quads=", render_face_quads, " render_buffer_bytes=", render_vertex_bytes, " nodes=", root.get_child_count(), " build_ms=", Time.get_ticks_msec() - build_started)

func _rebuild_terrain_surface_cache_from_blocks() -> void:
	terrain_surface_heights.clear()
	terrain_corner_heights.clear()
	for position_variant in blocks:
		var position: Vector3i = position_variant
		var surface_kind := str(blocks[position])
		if position.y > 14 or surface_kind not in TERRAIN_SURFACE_KINDS:
			continue
		var key := Vector2i(position.x, position.z)
		var surface_y := float(position.y + 1)
		if not terrain_surface_heights.has(key) or surface_y > float(terrain_surface_heights[key]):
			terrain_surface_heights[key] = surface_y
	for x in range(-WORLD_RADIUS - 1, WORLD_RADIUS + 2):
		for z in range(-WORLD_RADIUS - 1, WORLD_RADIUS + 2):
			_refresh_terrain_corner_height(Vector2i(x, z))

func _refresh_terrain_corner_height(corner: Vector2i) -> void:
	var total := 0.0
	var samples := 0
	var touches_water := false
	for ox in [-1, 0]:
		for oz in [-1, 0]:
			var column := Vector2i(corner.x + ox, corner.y + oz)
			if str(blocks.get(Vector3i(column.x, 2, column.y), "")) == "water":
				touches_water = true
			if terrain_surface_heights.has(column):
				total += float(terrain_surface_heights[column])
				samples += 1
	if samples > 0:
		var blended_height := total / float(samples)
		# A shared terrain corner may border both high land and a water column.
		# Averaging only the dry samples let the bank mesh rise above the fixed
		# y=3 water plane and overhang the river. Keep every river-edge corner
		# just below the water so the water surface owns the visible boundary.
		if touches_water:
			blended_height = minf(blended_height, 2.84)
		terrain_corner_heights[corner] = blended_height
	else:
		terrain_corner_heights.erase(corner)

func _refresh_terrain_surface_column(x: int, z: int) -> void:
	# The procedural terrain never exceeds y=13; higher player structures are
	# intentionally excluded from natural-landscape smoothing.
	for structure_y in range(27, 14, -1):
		if str(blocks.get(Vector3i(x, structure_y, z), "")) in TERRAIN_SURFACE_KINDS:
			return
	var key := Vector2i(x, z)
	var found := false
	for y in range(14, MIN_Y - 1, -1):
		var surface_kind := str(blocks.get(Vector3i(x, y, z), ""))
		if surface_kind in TERRAIN_SURFACE_KINDS:
			terrain_surface_heights[key] = float(y + 1)
			found = true
			break
	if not found:
		terrain_surface_heights.erase(key)
	for corner_x in [x, x + 1]:
		for corner_z in [z, z + 1]:
			_refresh_terrain_corner_height(Vector2i(corner_x, corner_z))

func _terrain_normal_at_corner(corner: Vector2i) -> Vector3:
	var center_height := float(terrain_corner_heights.get(corner, 3.0))
	var left_height := float(terrain_corner_heights.get(corner + Vector2i(-1, 0), center_height))
	var right_height := float(terrain_corner_heights.get(corner + Vector2i(1, 0), center_height))
	var north_height := float(terrain_corner_heights.get(corner + Vector2i(0, -1), center_height))
	var south_height := float(terrain_corner_heights.get(corner + Vector2i(0, 1), center_height))
	return Vector3(left_height - right_height, 2.0, north_height - south_height).normalized()

func _smooth_terrain_vertex(vertex: Vector3) -> Vector3:
	var corner := Vector2i(roundi(vertex.x), roundi(vertex.z))
	if terrain_corner_heights.has(corner):
		vertex.y = float(terrain_corner_heights[corner])
	return vertex

func _terrain_collision_height_at(world_x: float, world_z: float) -> float:
	# Sample the exact two-triangle top surface used by
	# _append_surface_aware_collision_quad. This lets the higher-resolution
	# bank ribbon follow collision rather than inventing a floating ramp.
	var cell_x := floori(world_x)
	var cell_z := floori(world_z)
	var u := clampf(world_x - float(cell_x), 0.0, 1.0)
	var v := clampf(world_z - float(cell_z), 0.0, 1.0)
	var h00 := float(terrain_corner_heights.get(Vector2i(cell_x, cell_z), 2.84))
	var h10 := float(terrain_corner_heights.get(Vector2i(cell_x + 1, cell_z), 2.84))
	var h11 := float(terrain_corner_heights.get(Vector2i(cell_x + 1, cell_z + 1), 2.84))
	var h01 := float(terrain_corner_heights.get(Vector2i(cell_x, cell_z + 1), 2.84))
	# Collision triangles use the a-c diagonal. Match their barycentric plane
	# on either side so every subdivided render vertex remains collision-backed.
	if v >= u:
		return h00 + (h01 - h00) * v + (h11 - h01) * u
	return h00 + (h10 - h00) * u + (h11 - h10) * v


func _shoreline_bank_color_at(distance: float, total_width: float) -> Color:
	var wet_color := Color("#80958a")
	var sand_color := Color("#c7b47f")
	var grass_color := Color("#4a7748")
	var meadow_color := Color("#527d48")
	if distance < 0.08:
		return wet_color.lerp(sand_color, smoothstep(0.0, 0.08, distance))
	if distance < 0.08 + WATER_BANK_SAND_WIDTH:
		return sand_color.lerp(grass_color, smoothstep(0.08, 0.08 + WATER_BANK_SAND_WIDTH, distance))
	return grass_color.lerp(meadow_color, smoothstep(0.08 + WATER_BANK_SAND_WIDTH, maxf(total_width, 0.081 + WATER_BANK_SAND_WIDTH), distance) * 0.72)


func _shoreline_bank_sand_width() -> float:
	return WATER_BANK_SAND_WIDTH


func _shoreline_cardinal_water_side(x: int, z: int) -> Vector3i:
	for side in [Vector3i.LEFT, Vector3i.RIGHT, Vector3i.FORWARD, Vector3i.BACK]:
		if _column_contains_water(x + side.x, z + side.z):
			return side
	return Vector3i.ZERO


func _shoreline_cell_has_water_neighbor(x: int, z: int) -> bool:
	for offset in [Vector2i(-1, 0), Vector2i(0, 1), Vector2i(1, 0), Vector2i(0, -1)]:
		if _column_contains_water(x + offset.x, z + offset.y):
			return true
	return false


func _shoreline_distance_to_segments(point: Vector2, shoreline_segments: Array) -> float:
	var nearest_distance := INF
	for segment_variant in shoreline_segments:
		var segment: PackedVector2Array = segment_variant
		if segment.size() < 2:
			continue
		var start_point: Vector2 = segment[0]
		var end_point: Vector2 = segment[1]
		var direction := end_point - start_point
		var length_squared := direction.length_squared()
		if length_squared < 0.0000001:
			continue
		var t := clampf((point - start_point).dot(direction) / length_squared, 0.0, 1.0)
		var closest := start_point + direction * t
		nearest_distance = minf(nearest_distance, point.distance_to(closest))
	return nearest_distance


func _shoreline_segments_near_cell(pos: Vector3i, shoreline_segments: Array, padding: float) -> Array:
	# Spatially cull contour segments before sampling this cell. Only segments
	# whose XZ bounds intersect the cell plus the maximum bank reach can affect
	# its distance field.
	var local_segments: Array = []
	var min_x := float(pos.x) - padding
	var max_x := float(pos.x + 1) + padding
	var min_z := float(pos.z) - padding
	var max_z := float(pos.z + 1) + padding
	for segment_variant in shoreline_segments:
		var segment: PackedVector2Array = segment_variant
		if segment.size() < 2:
			continue
		var a: Vector2 = segment[0]
		var b: Vector2 = segment[1]
		if maxf(a.x, b.x) < min_x or minf(a.x, b.x) > max_x:
			continue
		if maxf(a.y, b.y) < min_z or minf(a.y, b.y) > max_z:
			continue
		local_segments.append(segment)
	return local_segments


func _clip_bank_triangle_to_width(a: Vector4, b: Vector4, c: Vector4, max_distance: float) -> Array[Vector4]:
	# Clip each terrain-grid triangle against the real shoreline band. Vector4.w
	# carries signed-distance magnitude, allowing exact edge interpolation.
	var input_polygon: Array[Vector4] = [a, b, c]
	var output_polygon: Array[Vector4] = []
	var previous: Vector4 = input_polygon[input_polygon.size() - 1]
	var previous_inside := previous.w <= max_distance
	for current in input_polygon:
		var current_inside := current.w <= max_distance
		if current_inside != previous_inside:
			var denominator := current.w - previous.w
			if absf(denominator) > 0.000001:
				var t := clampf((max_distance - previous.w) / denominator, 0.0, 1.0)
				var intersection := previous.lerp(current, t)
				intersection.w = max_distance
				output_polygon.append(intersection)
		if current_inside:
			output_polygon.append(current)
		previous = current
		previous_inside = current_inside
	# Canonicalize clipped convex polygons before triangulation. This preserves
	# the piecewise-linear contour while eliminating duplicate/collinear vertices
	# created when the shoreline is tangent to a source-grid edge or corner.
	var cleaned: Array[Vector4] = []
	for sample in output_polygon:
		if cleaned.is_empty() or Vector2(sample.x, sample.z).distance_to(Vector2(cleaned[cleaned.size() - 1].x, cleaned[cleaned.size() - 1].z)) > 0.00001:
			cleaned.append(sample)
	if cleaned.size() > 2 and Vector2(cleaned[0].x, cleaned[0].z).distance_to(Vector2(cleaned[cleaned.size() - 1].x, cleaned[cleaned.size() - 1].z)) <= 0.00001:
		cleaned.pop_back()
	var removed_collinear := true
	while removed_collinear and cleaned.size() > 3:
		removed_collinear = false
		for clean_index in range(cleaned.size()):
			var previous_sample: Vector4 = cleaned[(clean_index - 1 + cleaned.size()) % cleaned.size()]
			var current_sample: Vector4 = cleaned[clean_index]
			var next_sample: Vector4 = cleaned[(clean_index + 1) % cleaned.size()]
			var edge_a := Vector2(current_sample.x - previous_sample.x, current_sample.z - previous_sample.z)
			var edge_b := Vector2(next_sample.x - current_sample.x, next_sample.z - current_sample.z)
			if absf(edge_a.cross(edge_b)) <= 0.0000001 and edge_a.dot(edge_b) >= -0.00000001:
				cleaned.remove_at(clean_index)
				removed_collinear = true
				break
	if cleaned.size() < 3:
		return []
	return cleaned

func _shoreline_cell_patch_geometry(pos: Vector3i, shoreline_segments: Array) -> Dictionary:
	# Build a high-resolution terrain-aligned grid, then geometrically clip every
	# triangle to the shoreline band. The mesh no longer blankets whole terrain
	# cells: only the wet edge, sand strip, and a narrow grass transition remain.
	var subdivisions := WATER_BANK_GRID_SUBDIVISIONS
	var row_size := subdivisions + 1
	var bank_transition_width := 0.08 + WATER_BANK_SAND_WIDTH
	var bank_max_width := bank_transition_width + 0.16
	var samples := PackedVector4Array()
	for grid_z in range(row_size):
		for grid_x in range(row_size):
			var world_x := float(pos.x) + float(grid_x) / float(subdivisions)
			var world_z := float(pos.z) + float(grid_z) / float(subdivisions)
			var terrain_height := _terrain_collision_height_at(world_x, world_z)
			var shore_distance := _shoreline_distance_to_segments(Vector2(world_x, world_z), shoreline_segments)
			var bank_blend := smoothstep(0.0, bank_transition_width, shore_distance)
			var bank_height := lerpf(3.0, terrain_height + 0.012, bank_blend)
			samples.append(Vector4(world_x, bank_height, world_z, shore_distance))

	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()
	var indices := PackedInt32Array()
	var vertex_lookup: Dictionary = {}
	var footprint_area := 0.0
	for grid_z in range(subdivisions):
		for grid_x in range(subdivisions):
			var a := grid_z * row_size + grid_x
			var b := a + 1
			var d := a + row_size
			var c := d + 1
			# Keep the same upward-facing diagonal as the terrain collision mesh.
			var source_triangles: Array = [
				[samples[a], samples[b], samples[c]],
				[samples[a], samples[c], samples[d]]
			]
			for source_triangle in source_triangles:
				var clipped := _clip_bank_triangle_to_width(source_triangle[0], source_triangle[1], source_triangle[2], bank_max_width)
				if clipped.size() < 3:
					continue
				# Remove coincident and collinear clip intersections before fan
				# triangulation. Clipping can otherwise leave zero-area fan faces
				# at shoreline tangencies; these are invalid for back-face culling
				# and static collision even though the source triangle was valid.
				var clean_polygon: Array[Vector4] = []
				for sample in clipped:
					if clean_polygon.is_empty() or Vector2(sample.x, sample.z).distance_to(Vector2(clean_polygon[clean_polygon.size() - 1].x, clean_polygon[clean_polygon.size() - 1].z)) > 0.00001:
						clean_polygon.append(sample)
				if clean_polygon.size() > 2 and Vector2(clean_polygon[0].x, clean_polygon[0].z).distance_to(Vector2(clean_polygon[clean_polygon.size() - 1].x, clean_polygon[clean_polygon.size() - 1].z)) <= 0.00001:
					clean_polygon.pop_back()
				var removed_collinear := true
				while removed_collinear and clean_polygon.size() > 3:
					removed_collinear = false
					for clean_index in range(clean_polygon.size()):
						var previous_sample: Vector4 = clean_polygon[(clean_index - 1 + clean_polygon.size()) % clean_polygon.size()]
						var current_sample: Vector4 = clean_polygon[clean_index]
						var next_sample: Vector4 = clean_polygon[(clean_index + 1) % clean_polygon.size()]
						var edge_a := Vector2(current_sample.x - previous_sample.x, current_sample.z - previous_sample.z)
						var edge_b := Vector2(next_sample.x - current_sample.x, next_sample.z - current_sample.z)
						if absf(edge_a.cross(edge_b)) <= 0.0000001 and edge_a.dot(edge_b) >= 0.0:
							clean_polygon.remove_at(clean_index)
							removed_collinear = true
							break
				if clean_polygon.size() < 3:
						continue
				var polygon_indices := PackedInt32Array()
				for sample in clean_polygon:
					var point := Vector3(sample.x, sample.y, sample.z)
					var key := Vector3i(roundi(point.x * 10000.0), roundi(point.y * 10000.0), roundi(point.z * 10000.0))
					if not vertex_lookup.has(key):
						vertex_lookup[key] = vertices.size()
						vertices.append(point)
						normals.append(Vector3.UP)
						colors.append(_shoreline_bank_color_at(sample.w, bank_max_width))
					polygon_indices.append(int(vertex_lookup[key]))
				for fan_index in range(1, polygon_indices.size() - 1):
					var ia := polygon_indices[0]
					var ib := polygon_indices[fan_index]
					var ic := polygon_indices[fan_index + 1]
					var pa: Vector3 = vertices[ia]
					var pb: Vector3 = vertices[ib]
					var pc: Vector3 = vertices[ic]
					var triangle_normal := (pb - pa).cross(pc - pa)
					if triangle_normal.length_squared() < 0.0000000001 or triangle_normal.y >= -0.0000001:
						# Reject malformed faces at the generator boundary. Count them
						# explicitly so diagnostics and acceptance tests can distinguish
						# intentional rejection from silent collision-side filtering.
						rejected_triangle_count += 1
						continue
					indices.append_array(PackedInt32Array([ia, ib, ic]))
					footprint_area += absf(triangle_normal.y) * 0.5
	return {
		"vertices": vertices,
		"normals": normals,
		"colors": colors,
		"indices": indices,
		"footprint_area": footprint_area,
		"surface_area_xz": footprint_area
	}

func _build_chunk_integrated_bank_surface(chunk_key: Vector2i) -> Dictionary:
	# Generate one continuous high-resolution surface for the entire chunk.
	# There are no per-cell bank patches: all cells share one sampled height
	# field, one triangulation lattice, and one indexed vertex pool. The two
	# chunk halos make distance samples deterministic at shared borders.
	var shoreline_segments: Array = []
	var x0 := chunk_key.x * CHUNK_SIZE
	var z0 := chunk_key.y * CHUNK_SIZE
	var edge_neighbours := [Vector2i(-1, 0), Vector2i(0, 1), Vector2i(1, 0), Vector2i(0, -1)]
	for water_x in range(x0 - 2, x0 + CHUNK_SIZE + 2):
		for water_z in range(z0 - 2, z0 + CHUNK_SIZE + 2):
			if not _column_contains_water(water_x, water_z):
				continue
			var water_pos := Vector3i(water_x, 2, water_z)
			var water_corners := [
				_water_surface_corner(Vector2i(water_x, water_z), water_pos.y),
				_water_surface_corner(Vector2i(water_x, water_z + 1), water_pos.y),
				_water_surface_corner(Vector2i(water_x + 1, water_z + 1), water_pos.y),
				_water_surface_corner(Vector2i(water_x + 1, water_z), water_pos.y)
			]
			for edge_index in range(4):
				var offset: Vector2i = edge_neighbours[edge_index]
				if _column_contains_water(water_x + offset.x, water_z + offset.y):
					continue
				var next_index := (edge_index + 1) % 4
				var edge_points := _water_surface_edge_points(
					water_corners[edge_index],
					water_corners[next_index],
					offset,
					WATER_EDGE_BULGE,
					WATER_EDGE_CURVE_SEGMENTS
				)
				for edge_point_index in range(edge_points.size() - 1):
					var edge_a: Vector3 = edge_points[edge_point_index]
					var edge_b: Vector3 = edge_points[edge_point_index + 1]
					shoreline_segments.append(PackedVector2Array([
						Vector2(edge_a.x, edge_a.z),
						Vector2(edge_b.x, edge_b.z)
					]))

	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()
	var indices := PackedInt32Array()
	if shoreline_segments.is_empty():
		return {"vertices": vertices, "normals": normals, "colors": colors, "indices": indices, "footprint_area": 0.0, "surface_area_xz": 0.0}

	var subdivisions := WATER_BANK_GRID_SUBDIVISIONS
	var grid_steps := CHUNK_SIZE * subdivisions
	var row_size := grid_steps + 1
	var bank_transition_width := 0.08 + WATER_BANK_SAND_WIDTH
	var bank_max_width := bank_transition_width + 0.16
	var bank_reach := bank_max_width
	# Build a spatial hash once per chunk. Each shoreline segment is registered
	# only in the cells it can influence, avoiding a full contour scan per sample.
	var segment_bins: Dictionary = {}
	for segment_variant in shoreline_segments:
		var segment: PackedVector2Array = segment_variant
		if segment.size() < 2:
			continue
		var segment_a: Vector2 = segment[0]
		var segment_b: Vector2 = segment[1]
		var min_bin_x := floori(minf(segment_a.x, segment_b.x) - bank_reach)
		var max_bin_x := floori(maxf(segment_a.x, segment_b.x) + bank_reach)
		var min_bin_z := floori(minf(segment_a.y, segment_b.y) - bank_reach)
		var max_bin_z := floori(maxf(segment_a.y, segment_b.y) + bank_reach)
		for bin_x in range(min_bin_x, max_bin_x + 1):
			for bin_z in range(min_bin_z, max_bin_z + 1):
				var bin_key := Vector2i(bin_x, bin_z)
				if not segment_bins.has(bin_key):
					segment_bins[bin_key] = []
				(segment_bins[bin_key] as Array).append(segment)

	var samples := PackedVector4Array()
	samples.resize(row_size * row_size)
	for grid_z in range(row_size):
		for grid_x in range(row_size):
			var world_x := float(x0) + float(grid_x) / float(subdivisions)
			var world_z := float(z0) + float(grid_z) / float(subdivisions)
			var terrain_height := _terrain_collision_height_at(world_x, world_z)
			var bin_key := Vector2i(floori(world_x), floori(world_z))
			var local_segments: Array = segment_bins.get(bin_key, [])
			var shore_distance := bank_max_width + 1.0
			if not local_segments.is_empty():
				shore_distance = _shoreline_distance_to_segments(Vector2(world_x, world_z), local_segments)
			var bank_blend := smoothstep(0.0, bank_transition_width, shore_distance)
			var bank_height := lerpf(3.0, terrain_height + 0.012, bank_blend)
			samples[grid_z * row_size + grid_x] = Vector4(world_x, bank_height, world_z, shore_distance)

	var vertex_lookup: Dictionary = {}
	var footprint_area := 0.0
	var rejected_triangle_count := 0
	for grid_z in range(grid_steps):
		for grid_x in range(grid_steps):
			var a := grid_z * row_size + grid_x
			var b := a + 1
			var d := a + row_size
			var c := d + 1
			var source_triangles: Array = [
				[samples[a], samples[b], samples[c]],
				[samples[a], samples[c], samples[d]]
			]
			for source_triangle in source_triangles:
				var clipped := _clip_bank_triangle_to_width(source_triangle[0], source_triangle[1], source_triangle[2], bank_max_width)
				if clipped.size() < 3:
					continue
				var polygon_indices := PackedInt32Array()
				for sample in clipped:
					var point := Vector3(sample.x, sample.y, sample.z)
					var key := Vector3i(roundi(point.x * 10000.0), roundi(point.y * 10000.0), roundi(point.z * 10000.0))
					if not vertex_lookup.has(key):
						vertex_lookup[key] = vertices.size()
						vertices.append(point)
						normals.append(Vector3.UP)
						colors.append(_shoreline_bank_color_at(sample.w, bank_max_width))
					polygon_indices.append(int(vertex_lookup[key]))
				for fan_index in range(1, polygon_indices.size() - 1):
					var ia := polygon_indices[0]
					var ib := polygon_indices[fan_index]
					var ic := polygon_indices[fan_index + 1]
					var pa: Vector3 = vertices[ia]
					var pb: Vector3 = vertices[ib]
					var pc: Vector3 = vertices[ic]
					var triangle_normal := (pb - pa).cross(pc - pa)
					# Reject zero-area and reversed faces at generation time. The
					# acceptance test independently verifies every emitted face.
					if triangle_normal.y >= -0.0000001:
						continue
					indices.append_array(PackedInt32Array([ia, ib, ic]))
					footprint_area += absf(triangle_normal.y) * 0.5

	return {
		"vertices": vertices,
		"normals": normals,
		"colors": colors,
		"indices": indices,
		"footprint_area": footprint_area,
		"surface_area_xz": footprint_area,
		"rejected_triangle_count": rejected_triangle_count
	}


func _append_chunk_bank_collision(faces: PackedVector3Array, bank_surface: Dictionary) -> int:
	# Collision is emitted from the exact indexed mesh arrays assigned to the
	# chunk renderer; there is no second surface reconstruction path.
	var vertices: PackedVector3Array = bank_surface.get("vertices", PackedVector3Array())
	var indices: PackedInt32Array = bank_surface.get("indices", PackedInt32Array())
	var triangle_count := 0
	for triangle_offset in range(0, indices.size(), 3):
		var a: Vector3 = vertices[indices[triangle_offset]]
		var b: Vector3 = vertices[indices[triangle_offset + 1]]
		var c: Vector3 = vertices[indices[triangle_offset + 2]]
		var triangle_normal := (b - a).cross(c - a)
		# The renderer and collider must consume identical valid faces. A malformed
		# face here is a generator contract violation, not something collision may
		# silently discard while leaving it visible in the render index buffer.
		assert(triangle_normal.length_squared() >= 0.0000000001 and triangle_normal.y < -0.0000001, "Invalid bank triangle reached collision generation")
		faces.append_array(PackedVector3Array([a, b, c]))
		triangle_count += 1
	return triangle_count


func _water_surface_corner(corner: Vector2i, water_y: int) -> Vector3:
	# Shared topology-aware rounding: every adjacent water cell and every chunk
	# derives the exact same corner from the global four-cell neighbourhood.
	var centroid := Vector2.ZERO
	var samples := 0
	for offset in [Vector2i(-1, -1), Vector2i(0, -1), Vector2i(-1, 0), Vector2i(0, 0)]:
		var cell := Vector3i(corner.x + offset.x, water_y, corner.y + offset.y)
		if str(blocks.get(cell, "")) != "water":
			continue
		centroid += Vector2(float(offset.x) + 0.5, float(offset.y) + 0.5)
		samples += 1
	var position := Vector2(float(corner.x), float(corner.y))
	if samples > 0:
		var inward := centroid / float(samples)
		if inward.length_squared() > 0.0001:
			# Keep a generous shared corner cut, then curve each exposed edge
			# between these points. The shared cut prevents sharp tile tips;
			# the edge curve removes the remaining straight stair-step contour.
			var rounding := 0.48 if samples == 1 else (0.42 if samples == 2 else (0.34 if samples == 3 else 0.0))
			position += inward.normalized() * rounding
	return Vector3(position.x, float(water_y + 1), position.y)

func _water_boundary_tangent(corner: Vector2i, edge_direction: Vector3, water_y: int) -> Vector3:
	# Derive one deterministic tangent from the global four-cell water
	# neighbourhood. Every water cell and every chunk therefore uses the same
	# tangent at a shared contour corner instead of choosing a per-cell curve.
	var inward := Vector2.ZERO
	for offset in [Vector2i(-1, -1), Vector2i(0, -1), Vector2i(-1, 0), Vector2i(0, 0)]:
		var cell := Vector3i(corner.x + offset.x, water_y, corner.y + offset.y)
		if str(blocks.get(cell, "")) == "water":
			inward += Vector2(float(offset.x) + 0.5, float(offset.y) + 0.5)
	if inward.length_squared() < 0.0001:
		return edge_direction.normalized()
	inward = inward.normalized()
	var tangent := Vector3(-inward.y, 0.0, inward.x).normalized()
	if tangent.dot(edge_direction) < 0.0:
		tangent = -tangent
	return tangent

func _water_surface_edge_points(a: Vector3, b: Vector3, landward_offset: Vector2i, bulge: float, segments: int) -> PackedVector3Array:
	# Cubic Bezier samples share endpoint tangents computed from the global
	# water occupancy field. Consecutive exposed edges meet with matching
	# tangents, producing one visually continuous shoreline through cell and
	# chunk boundaries. Interior edges remain exactly coincident and straight.
	var offset := Vector3(float(landward_offset.x), 0.0, float(landward_offset.y))
	if offset.length_squared() > 0.0001:
		offset = offset.normalized()
	# Interior water-to-water edges must stay exactly linear: both adjacent
	# cells emit the same shared seam even when built by different chunks.
	if bulge <= 0.0001:
		var straight_points := PackedVector3Array()
		var straight_segments := maxi(segments, 1)
		for straight_index in range(straight_segments + 1):
			straight_points.append(a.lerp(b, float(straight_index) / float(straight_segments)))
		return straight_points
	var edge_direction := (b - a).normalized()
	var corner_a := Vector2i(roundi(a.x), roundi(a.z))
	var corner_b := Vector2i(roundi(b.x), roundi(b.z))
	var water_y := roundi(a.y - 1.0)
	var tangent_a := _water_boundary_tangent(corner_a, edge_direction, water_y)
	var tangent_b := _water_boundary_tangent(corner_b, edge_direction, water_y)
	var handle := a.distance_to(b) * 0.28
	var control_a := a + tangent_a * handle + offset * bulge
	var control_b := b - tangent_b * handle + offset * bulge
	var segment_count := maxi(segments, 1)
	var points := PackedVector3Array()
	for point_index in range(segment_count + 1):
		var t := float(point_index) / float(segment_count)
		var inverse_t := 1.0 - t
		var point := a * (inverse_t * inverse_t * inverse_t) + control_a * (3.0 * inverse_t * inverse_t * t) + control_b * (3.0 * inverse_t * t * t) + b * (t * t * t)
		points.append(point)
	return points

func _water_surface_polygon(pos: Vector3i) -> PackedVector3Array:
	var corners := [
		_water_surface_corner(Vector2i(pos.x, pos.z), pos.y),
		_water_surface_corner(Vector2i(pos.x, pos.z + 1), pos.y),
		_water_surface_corner(Vector2i(pos.x + 1, pos.z + 1), pos.y),
		_water_surface_corner(Vector2i(pos.x + 1, pos.z), pos.y)
	]
	# Corner order: west, south, east, north. A wet neighbour keeps the shared
	# edge straight and identical in both chunks; an exposed shoreline edge is
	# a shared tangent-matched cubic curve.
	var edge_neighbours := [Vector2i(-1, 0), Vector2i(0, 1), Vector2i(1, 0), Vector2i(0, -1)]
	var polygon := PackedVector3Array()
	for edge_index in range(4):
		var next_index := (edge_index + 1) % 4
		var neighbour_offset: Vector2i = edge_neighbours[edge_index]
		var neighbour := pos + Vector3i(neighbour_offset.x, 0, neighbour_offset.y)
		var exposed := str(blocks.get(neighbour, "")) != "water"
		var edge_bulge := WATER_EDGE_BULGE if exposed else 0.0
		var segments := WATER_EDGE_CURVE_SEGMENTS if exposed else WATER_INTERIOR_EDGE_SEGMENTS
		var edge_points := _water_surface_edge_points(corners[edge_index], corners[next_index], neighbour_offset, edge_bulge, segments)
		# The next edge contributes its own starting corner; omit this edge's
		# final endpoint so every polygon vertex appears exactly once.
		for point_index in range(edge_points.size() - 1):
			polygon.append(edge_points[point_index])
	return polygon

func _column_has_water_at_or_above(x: int, z: int, from_y: int) -> bool:
	# Water is filled upward to y=2. A lower bank block can face a wet column
	# even when there is no water voxel at that exact block height.
	for water_y in range(maxi(from_y, MIN_Y), 3):
		if str(blocks.get(Vector3i(x, water_y, z), "")) == "water":
			return true
	return false

func _column_contains_water(x: int, z: int) -> bool:
	# A bank's vertical face can start at y=3 while the adjacent water volume
	# ends at that same top plane. Check the complete water column, not only
	# water at or above the face's base height.
	for water_y in range(MIN_Y, 3):
		if str(blocks.get(Vector3i(x, water_y, z), "")) == "water":
			return true
	return false

func _bank_face_has_direct_water_neighbor(x: int, z: int, side: Vector3i) -> bool:
	# A vertical face is replaced only when the water column is directly across
	# that face. Diagonal occupancy rounds the visible contour but must never
	# erase a full cardinal wall or its collision.
	if absi(side.x) + absi(side.z) != 1:
		return false
	return _column_contains_water(x + side.x, z + side.z)

func _bank_face_has_diagonal_water_neighbor(x: int, z: int, side: Vector3i) -> bool:
	# Diagonal water affects top-face tint/contour only; it is not a neighbour
	# of this vertical face and cannot authorize removing that face.
	if absi(side.x) + absi(side.z) != 1:
		return false
	var diagonal_offsets: Array[Vector3i] = []
	if side.x != 0:
		diagonal_offsets = [side + Vector3i(0, 0, -1), side + Vector3i(0, 0, 1)]
	else:
		diagonal_offsets = [side + Vector3i(-1, 0, 0), side + Vector3i(1, 0, 0)]
	for offset in diagonal_offsets:
		if _column_contains_water(x + offset.x, z + offset.z):
			return true
	return false

func _bank_face_has_water_neighbor(x: int, z: int, side: Vector3i) -> bool:
	# Compatibility alias for callers that mean a true face-adjacent column.
	return _bank_face_has_direct_water_neighbor(x, z, side)

func _terrain_top_touches_water(x: int, z: int) -> bool:
	# Curved water corners also wash over diagonal land cells. Include all
	# eight surrounding columns so exposed top faces use the same wet transition.
	for ox in [-1, 0, 1]:
		for oz in [-1, 0, 1]:
			if ox == 0 and oz == 0:
				continue
			if _column_contains_water(x + ox, z + oz):
				return true
	return false

func _append_exposed_render_faces(groups: Dictionary, pos: Vector3i, kind: String, chunk_min_x: int = -2147483648, chunk_max_x: int = 2147483647) -> void:
	if not groups.has(kind):
		groups[kind] = {"vertices": PackedVector3Array(), "normals": PackedVector3Array(), "colors": PackedColorArray(), "indices": PackedInt32Array()}
	var group: Dictionary = groups[kind]
	var vertices: PackedVector3Array = group["vertices"]
	var normals: PackedVector3Array = group["normals"]
	var colors: PackedColorArray = group["colors"]
	var indices: PackedInt32Array = group["indices"]
	var x := float(pos.x)
	var y := float(pos.y)
	var z := float(pos.z)
	# Emit one exact quad for every exposed water cell. A previous X-run merger
	# could suppress a cell based on a neighbour outside the current chunk and
	# made narrow diagonal channels vulnerable to visible gaps at run boundaries.
	# Per-cell quads share identical edge coordinates, normals and tint, so they
	# render as one uninterrupted surface while remaining independently owned
	# by the chunk containing each water cell.
	if kind == "water":
		if blocks.has(pos + Vector3i(0, 1, 0)):
			return
		var water_boundary := _water_surface_polygon(pos)
		if water_boundary.size() < 4:
			return
		# Triangulate the actual curved outline instead of assuming every
		# per-cell boundary is convex enough for a centre fan. Concave shoreline
		# corners can otherwise invert individual fan wedges as tessellation rises.
		var water_vertices := water_boundary
		var water_polygon_2d := PackedVector2Array()
		for boundary_point in water_boundary:
			water_polygon_2d.append(Vector2(boundary_point.x, boundary_point.z))
		var local_triangles := Geometry2D.triangulate_polygon(water_polygon_2d)
		if local_triangles.size() < 3:
			return
		var water_tint := Color("#1d5366").lerp(Color("#367d83"), 0.16)
		var base_index := vertices.size()
		group["vertices"] = vertices + water_vertices
		var water_normals := PackedVector3Array()
		var water_colors := PackedColorArray()
		var water_indices := PackedInt32Array()
		for _vertex_index in range(water_vertices.size()):
			water_normals.append(Vector3.UP)
			water_colors.append(water_tint)
		for triangle_index in range(0, local_triangles.size(), 3):
			var ia := int(local_triangles[triangle_index])
			var ib := int(local_triangles[triangle_index + 1])
			var ic := int(local_triangles[triangle_index + 2])
			var geometric_normal := (water_vertices[ib] - water_vertices[ia]).cross(water_vertices[ic] - water_vertices[ia])
			# Polygon triangulation can retain near-collinear sliver triangles at
			# Bezier joins. Do not submit zero-area faces to the renderer; the
			# acceptance test separately verifies that the remaining triangles
			# still cover the complete polygon area within a tight tolerance.
			if geometric_normal.length_squared() < 0.0000000001:
				continue
			if geometric_normal.dot(Vector3.UP) > 0.0:
				var swap_index := ib
				ib = ic
				ic = swap_index
			water_indices.append_array(PackedInt32Array([base_index + ia, base_index + ib, base_index + ic]))
		group["normals"] = normals + water_normals
		group["colors"] = colors + water_colors
		group["indices"] = indices + water_indices
		groups[kind] = group
		var water_top := y + 1.0
		return
	var terrain_column := Vector2i(pos.x, pos.z)
	var smooth_surface := kind in TERRAIN_SURFACE_KINDS and terrain_surface_heights.has(terrain_column) and is_equal_approx(float(terrain_surface_heights[terrain_column]), y + 1.0)
	var faces := [
		[Vector3i(1, 0, 0), Vector3(x + 1, y, z), Vector3(x + 1, y + 1, z), Vector3(x + 1, y + 1, z + 1), Vector3(x + 1, y, z + 1), Vector3.RIGHT],
		[Vector3i(-1, 0, 0), Vector3(x, y, z), Vector3(x, y, z + 1), Vector3(x, y + 1, z + 1), Vector3(x, y + 1, z), Vector3.LEFT],
		[Vector3i(0, 1, 0), Vector3(x, y + 1, z), Vector3(x, y + 1, z + 1), Vector3(x + 1, y + 1, z + 1), Vector3(x + 1, y + 1, z), Vector3.UP],
		[Vector3i(0, -1, 0), Vector3(x, y, z), Vector3(x + 1, y, z), Vector3(x + 1, y, z + 1), Vector3(x, y, z + 1), Vector3.DOWN],
		[Vector3i(0, 0, 1), Vector3(x, y, z + 1), Vector3(x + 1, y, z + 1), Vector3(x + 1, y + 1, z + 1), Vector3(x, y + 1, z + 1), Vector3.BACK],
		[Vector3i(0, 0, -1), Vector3(x, y, z), Vector3(x, y + 1, z), Vector3(x + 1, y + 1, z), Vector3(x + 1, y, z), Vector3.FORWARD]
	]
	for face in faces:
		var neighbor: Vector3i = pos + face[0]
		var neighbor_exists: bool = blocks.has(neighbor)
		var neighbor_kind := str(blocks.get(neighbor, ""))
		var visible := not neighbor_exists
		# Keep the bank's real vertical face so the terrain remains watertight.
		# The adjacent-water tint below renders this narrow face as pale wet silt
		# rather than the dark brown soil stripe; hiding it exposed sky-blue gaps.
		if kind != "water" and neighbor_kind == "water":
			visible = true
		if kind == "water" and neighbor_exists:
			visible = false
		if not visible:
			continue
		var a: Vector3 = face[1]
		var b: Vector3 = face[2]
		var c: Vector3 = face[3]
		var d: Vector3 = face[4]
		var normal: Vector3 = face[5]
		# Render water as a continuous horizontal surface. Its exposed voxel side
		# walls created dark, jagged blue cliffs along every shoreline step; the
		# underlying water voxels and terrain collision remain unchanged.
		if kind == "water" and normal.y < 0.5:
			continue
		var smoothed_face := false
		# Natural ground surface blocks share corner heights across neighbouring
		# columns. Render and collision therefore agree on the same gentle slopes.
		if smooth_surface:
			if is_equal_approx(a.y, y + 1.0):
				var next_a := _smooth_terrain_vertex(a)
				smoothed_face = smoothed_face or not is_equal_approx(next_a.y, a.y)
				a = next_a
			if is_equal_approx(b.y, y + 1.0):
				var next_b := _smooth_terrain_vertex(b)
				smoothed_face = smoothed_face or not is_equal_approx(next_b.y, b.y)
				b = next_b
			if is_equal_approx(c.y, y + 1.0):
				var next_c := _smooth_terrain_vertex(c)
				smoothed_face = smoothed_face or not is_equal_approx(next_c.y, c.y)
				c = next_c
			if is_equal_approx(d.y, y + 1.0):
				var next_d := _smooth_terrain_vertex(d)
				smoothed_face = smoothed_face or not is_equal_approx(next_d.y, d.y)
				d = next_d
		# Per-face biome colour is baked into the existing vertex buffer: no
		# extra materials, texture lookups, nodes, draw calls or triangles.
		# Grass tops vary with local moisture/altitude while their exposed sides
		# read as an earthy soil-and-rock layer instead of one flat green plane.
		var noise_value := sin(float(pos.x) * 12.9898 + float(pos.y) * 78.233 + float(pos.z) * 37.719)
		var broad_biome := 0.5 + 0.5 * sin(float(pos.x) * 0.071 + cos(float(pos.z) * 0.053) * 1.7)
		var fine_biome := 0.5 + 0.5 * cos(float(pos.x + pos.z) * 0.31 + float(pos.x - pos.z) * 0.17)
		var variation := 0.88 + (noise_value * 0.5 + 0.5) * 0.20
		var tint := Color(variation, variation, variation, 1.0)
		match kind:
			"grass":
				if normal.y > 0.5:
					var meadow := Color("#397b35").lerp(Color("#86b94a"), broad_biome * 0.72 + fine_biome * 0.28)
					tint = meadow * variation * 1.04
				else:
					var soil := Color("#604b35").lerp(Color("#8a7048"), fine_biome * 0.55)
					tint = soil * variation * 0.92
			"dirt":
				tint = Color("#795337").lerp(Color("#a0784b"), fine_biome * 0.45) * variation
			"stone", "rock":
				tint = Color("#59666a").lerp(Color("#929b98"), fine_biome * 0.48) * variation
			"sand", "gravel":
				tint = Color("#b69b68").lerp(Color("#e2d09b"), fine_biome * 0.48) * variation
			"water":
				# Keep the river's broad surface visually continuous. Small world-space
				# colour waves replace per-voxel contrast that made the water look tiled.
				var depth_tint := 0.5 + 0.5 * sin(float(pos.x) * 0.075 + float(pos.z) * 0.061)
				var water_variation := 0.97 + depth_tint * 0.045
				tint = Color("#1d5366").lerp(Color("#367d83"), depth_tint * 0.18) * water_variation
			"leaves":
				tint = Color("#245c2c").lerp(Color("#69a83e"), broad_biome * 0.65 + fine_biome * 0.35) * variation
		if normal.y > 0.5:
			tint = tint.lightened(0.035)
		elif absf(normal.y) < 0.5:
			tint = tint.darkened(0.045)
		# Pale sand/gravel side faces exposed directly to the waterline were
		# creating repeated beige vertical stripes. Keep the faces watertight,
		# but render them in the existing dirt batch with a muted wet-earth tint.
		var wet_bank_side := Vector3i(roundi(normal.x), 0, roundi(normal.z))
		var wet_bank_wall := kind in TERRAIN_SURFACE_KINDS and absf(normal.y) < 0.5 and _bank_face_has_direct_water_neighbor(pos.x, pos.z, wet_bank_side)
		if wet_bank_wall:
			# The stitched bank surface owns the complete water-facing shoreline
			# transition. Omit the voxel wall here just as collision does, so the
			# renderer cannot retain a submerged vertical face absent from physics.
			# The water surface covers the submerged volume; the bank ribbon seals
			# the visible top contour with the shared collision-backed heights.
			continue
		# The reddish band was often the *top* of a low dirt/sand bank block,
		# not its vertical wall. Route every ground top that touches a water
		# column into the dedicated unshaded silt batch.
		var wet_shore_face := false
		var wet_shore_offset := Vector3i.ZERO
		if smooth_surface and kind in TERRAIN_SURFACE_KINDS and normal.y > 0.5 and pos.y <= 3 and _shoreline_cardinal_water_side(pos.x, pos.z) != Vector3i.ZERO:
			wet_shore_face = true
			# Prefer a cardinal wet edge for the vertex gradient. If the only
			# contact is diagonal, choose its dominant axis consistently.
			var found_cardinal_water := false
			for water_offset in [Vector3i.LEFT, Vector3i.RIGHT, Vector3i.FORWARD, Vector3i.BACK]:
				if _column_contains_water(pos.x + water_offset.x, pos.z + water_offset.z):
					wet_shore_offset = water_offset
					found_cardinal_water = true
					break
			if not found_cardinal_water:
				for diagonal_x in [-1, 1]:
					for diagonal_z in [-1, 1]:
						if _column_contains_water(pos.x + diagonal_x, pos.z + diagonal_z):
							wet_shore_offset = Vector3i(diagonal_x, 0, 0)
							found_cardinal_water = true
							break
					if found_cardinal_water:
						break
			# The visible brown strip was the native dirt top of a wet bank cell.
			# Give every water-facing top a continuous olive/grass transition
			# rather than blending back to the original brown dirt vertex colour.
			tint = Color("#a0a77f").lerp(Color("#adb083"), fine_biome * 0.24) * variation * 1.02
		# Vertical bank walls keep their authored terrain material. The narrow
		# shoreline ribbon and exposed ground tops carry the wet-silt transition.
		# Fade the water colour toward a soft turquoise at exposed shoreline
		# edges. The fade is vertex-coloured on the existing top quad: it adds no
		# geometry, collision, water voxels, draw calls, or chunk rebuild work.
		var color_a := tint
		var color_b := tint
		var color_c := tint
		var color_d := tint
		# Blend a water-facing ground top across its existing four vertices.
		# The wet edge stays silt-coloured while the landward edge returns toward
		# the original grass/sand tint, avoiding a uniform pale one-cell shelf.
		if wet_shore_face and normal.y > 0.5:
			# The chunk-level stitched bank mesh replaces this voxel top face.
			continue
		if kind == "water" and normal.y > 0.5:
			var shore_tint := Color("#668c83")
			if str(blocks.get(pos + Vector3i(-1, 0, 0), "")) != "water":
				color_a = tint.lerp(shore_tint, 0.08)
				color_b = tint.lerp(shore_tint, 0.22)
			if str(blocks.get(pos + Vector3i(1, 0, 0), "")) != "water":
				color_c = tint.lerp(shore_tint, 0.34)
				color_d = tint.lerp(shore_tint, 0.34)
			if str(blocks.get(pos + Vector3i(0, 0, -1), "")) != "water":
				color_a = color_a.lerp(shore_tint, 0.34)
				color_d = color_d.lerp(shore_tint, 0.34)
			if str(blocks.get(pos + Vector3i(0, 0, 1), "")) != "water":
				color_b = color_b.lerp(shore_tint, 0.34)
				color_c = color_c.lerp(shore_tint, 0.34)
		# Route only wet-bank faces into the pale sand batch. This reuses the
		# shoreline mesh's existing material and adds no extra chunk draw call.
		var target_group_name := kind
		var target_vertices: PackedVector3Array = vertices
		var target_normals: PackedVector3Array = normals
		var target_colors: PackedColorArray = colors
		var target_indices: PackedInt32Array = indices
		var output_group: Dictionary = {}
		if wet_bank_wall:
			target_group_name = "wet_silt"
			output_group = groups.get("dirt", {})
			if output_group.is_empty():
				output_group = {"vertices": PackedVector3Array(), "normals": PackedVector3Array(), "colors": PackedColorArray(), "indices": PackedInt32Array()}
			target_vertices = output_group["vertices"]
			target_normals = output_group["normals"]
			target_colors = output_group["colors"]
			target_indices = output_group["indices"]
		elif wet_shore_face and normal.y > 0.5 and kind != "wet_silt":
			target_group_name = "wet_silt"
			output_group = groups.get("wet_silt", {})
			if output_group.is_empty():
				output_group = {"vertices": PackedVector3Array(), "normals": PackedVector3Array(), "colors": PackedColorArray(), "indices": PackedInt32Array()}
			target_vertices = output_group["vertices"]
			target_normals = output_group["normals"]
			target_colors = output_group["colors"]
			target_indices = output_group["indices"]
		var base_index := target_vertices.size()
		if smoothed_face:
			# A warped quad is two non-coplanar triangles. Give each triangle its
			# own three vertices/normals so the mesh winding test and lighting stay exact.
			var first_normal := (c - a).cross(b - a)
			var second_normal := (d - a).cross(c - a)
			if first_normal.length_squared() < 0.0001 or second_normal.length_squared() < 0.0001:
				continue
			target_vertices.append_array(PackedVector3Array([a, c, b, a, d, c]))
			if normal.y > 0.5:
				# The indexed-surface acceptance contract requires each triangle's
				# vertex normals to match its exact geometric face normal. Keep the
				# normals deterministic and correct; visual smoothing belongs in
				# finer surface tessellation, not mismatched shading vectors.
				var first_outward := -first_normal.normalized()
				var second_outward := -second_normal.normalized()
				var normal_a := first_outward
				var normal_b := first_outward
				var normal_c := first_outward
				var normal_d := second_outward
				var second_normal_a := second_outward
				var second_normal_c := second_outward
				target_normals.append_array(PackedVector3Array([normal_a, normal_c, normal_b, second_normal_a, normal_d, second_normal_c]))
			else:
				target_normals.append_array(PackedVector3Array([-first_normal.normalized(), -first_normal.normalized(), -first_normal.normalized(), -second_normal.normalized(), -second_normal.normalized(), -second_normal.normalized()]))
			target_colors.append_array(PackedColorArray([color_a, color_c, color_b, color_a, color_d, color_c]))
			target_indices.append_array(PackedInt32Array([base_index, base_index + 1, base_index + 2, base_index + 3, base_index + 4, base_index + 5]))
		else:
			target_vertices.append_array(PackedVector3Array([a, b, c, d]))
			target_normals.append_array(PackedVector3Array([normal, normal, normal, normal]))
			target_colors.append_array(PackedColorArray([color_a, color_b, color_c, color_d]))
			target_indices.append_array(PackedInt32Array([base_index, base_index + 2, base_index + 1, base_index, base_index + 3, base_index + 2]))
		if target_group_name == kind:
			vertices = target_vertices
			normals = target_normals
			colors = target_colors
			indices = target_indices
		else:
			output_group["vertices"] = target_vertices
			output_group["normals"] = target_normals
			output_group["colors"] = target_colors
			output_group["indices"] = target_indices
			groups[target_group_name] = output_group
	group["vertices"] = vertices
	group["normals"] = normals
	group["colors"] = colors
	group["indices"] = indices
	groups[kind] = group

func _build_chunk_surface_meshes(parent: Node3D, render_groups: Dictionary) -> void:
	for kind_variant in render_groups.keys():
		var kind := str(kind_variant)
		var group: Dictionary = render_groups[kind_variant]
		var vertices: PackedVector3Array = group["vertices"]
		var normals: PackedVector3Array = group["normals"]
		var colors: PackedColorArray = group["colors"]
		var indices: PackedInt32Array = group["indices"]
		if vertices.is_empty() or indices.is_empty():
			continue
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = vertices
		arrays[Mesh.ARRAY_NORMAL] = normals
		arrays[Mesh.ARRAY_COLOR] = colors
		arrays[Mesh.ARRAY_INDEX] = indices
		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		var instance := MeshInstance3D.new()
		instance.name = "Surface_" + kind
		instance.mesh = mesh
		var surface_material := (block_materials.get(kind, block_materials["stone"]) as StandardMaterial3D).duplicate() as StandardMaterial3D
		# Preserve normal back-face culling after emitting clockwise front faces.
		surface_material.cull_mode = BaseMaterial3D.CULL_BACK
		surface_material.vertex_color_use_as_albedo = kind != "sand"
		# Water vertex colours already contain the full display colour. A dark
		# blue base albedo multiplied them a second time and crushed the river.
		if kind == "water":
			surface_material.albedo_color = Color.WHITE
		elif kind == "sand":
			surface_material.albedo_color = Color("#c6b997")
		elif kind == "wet_silt":
			# The bank ribbon is generated with the same outward-facing winding
			# contract as the other terrain batches. Keep back-face culling enabled
			# so the high-resolution transition does not double its raster workload.
			surface_material.albedo_color = Color.WHITE
			surface_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			surface_material.cull_mode = BaseMaterial3D.CULL_BACK
			surface_material.roughness = 1.0
			print("RIVER_BANK_MESH_PASS chunk=", parent.name, " vertices=", vertices.size(), " triangles=", indices.size() / 3, " back_face_culling=true")
		instance.material_override = surface_material
		instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		parent.add_child(instance)

func _append_exposed_collision_faces(faces: PackedVector3Array, pos: Vector3i) -> int:
	var x := float(pos.x)
	var y := float(pos.y)
	var z := float(pos.z)
	var count := 0
	var kind := str(blocks.get(pos, ""))
	var terrain_column := Vector2i(pos.x, pos.z)
	var smooth_surface := kind in TERRAIN_SURFACE_KINDS and terrain_surface_heights.has(terrain_column) and is_equal_approx(float(terrain_surface_heights[terrain_column]), y + 1.0)
	var bank_side := _shoreline_cardinal_water_side(pos.x, pos.z) if smooth_surface and pos.y <= 3 else Vector3i.ZERO
	var integrated_bank := bank_side != Vector3i.ZERO
	# The chunk-level stitched bank mesh is appended once by _load_chunk.
	# Suppress this voxel top face so render and collision share that mesh.
	# Build only boundary faces. The smoothed render top and collision top use
	# the same shared corner heights, so the player does not float or sink.
	# Water-facing vertical collision walls are intentionally omitted. Their
	# replacement is the same high-resolution shoreline mesh used for rendering,
	# installed as a concave collision surface in _build_chunk_surface_meshes.
	if not blocks.has(pos + Vector3i(1, 0, 0)):
		_append_surface_aware_collision_quad(faces, Vector3(x + 1, y, z), Vector3(x + 1, y + 1, z), Vector3(x + 1, y + 1, z + 1), Vector3(x + 1, y, z + 1), smooth_surface, y)
		count += 1
	if not blocks.has(pos + Vector3i(-1, 0, 0)):
		_append_surface_aware_collision_quad(faces, Vector3(x, y, z), Vector3(x, y, z + 1), Vector3(x, y + 1, z + 1), Vector3(x, y + 1, z), smooth_surface, y)
		count += 1
	if not integrated_bank and (not blocks.has(pos + Vector3i(0, 1, 0)) or str(blocks.get(pos + Vector3i(0, 1, 0), "")) == "water"):
		_append_surface_aware_collision_quad(faces, Vector3(x, y + 1, z), Vector3(x, y + 1, z + 1), Vector3(x + 1, y + 1, z + 1), Vector3(x + 1, y + 1, z), smooth_surface, y)
		count += 1
	if not blocks.has(pos + Vector3i(0, -1, 0)) or str(blocks.get(pos + Vector3i(0, -1, 0), "")) == "water":
		_append_surface_aware_collision_quad(faces, Vector3(x, y, z), Vector3(x + 1, y, z), Vector3(x + 1, y, z + 1), Vector3(x, y, z + 1), smooth_surface, y)
		count += 1
	if not blocks.has(pos + Vector3i(0, 0, 1)):
		_append_surface_aware_collision_quad(faces, Vector3(x, y, z + 1), Vector3(x + 1, y, z + 1), Vector3(x + 1, y + 1, z + 1), Vector3(x, y + 1, z + 1), smooth_surface, y)
		count += 1
	if not blocks.has(pos + Vector3i(0, 0, -1)):
		_append_surface_aware_collision_quad(faces, Vector3(x, y, z), Vector3(x, y + 1, z), Vector3(x + 1, y + 1, z), Vector3(x + 1, y, z), smooth_surface, y)
		count += 1
	return count

func _append_surface_aware_collision_quad(faces: PackedVector3Array, a: Vector3, b: Vector3, c: Vector3, d: Vector3, smooth_surface: bool, base_y: float) -> void:
	if smooth_surface:
		if a.y > base_y + 0.5: a = _smooth_terrain_vertex(a)
		if b.y > base_y + 0.5: b = _smooth_terrain_vertex(b)
		if c.y > base_y + 0.5: c = _smooth_terrain_vertex(c)
		if d.y > base_y + 0.5: d = _smooth_terrain_vertex(d)
	_append_collision_quad(faces, a, b, c, d)

func _append_collision_quad(faces: PackedVector3Array, a: Vector3, b: Vector3, c: Vector3, d: Vector3) -> void:
	faces.append(a)
	faces.append(b)
	faces.append(c)
	faces.append(a)
	faces.append(c)
	faces.append(d)

func _build_chunk_multimeshes(parent: Node3D, render_groups: Dictionary) -> void:
	for kind_variant in render_groups.keys():
		var kind := str(kind_variant)
		var transforms: Array = render_groups[kind_variant]
		if transforms.is_empty(): continue
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = block_mesh
		mm.instance_count = transforms.size()
		for i in range(transforms.size()):
			mm.set_instance_transform(i, transforms[i])
		var mi := MultiMeshInstance3D.new()
		mi.name = "Batch_" + kind
		mi.multimesh = mm
		mi.material_override = block_materials.get(kind, block_materials["stone"])
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		parent.add_child(mi)

func _rebuild_chunk(ck: Vector2i) -> void:
	if not loaded_chunks.has(ck): return
	var old_root: Node = loaded_chunks[ck]
	loaded_chunks.erase(ck)
	if is_instance_valid(old_root): old_root.queue_free()
	_load_chunk(ck)

func _spawn_block_in(parent: Node, pos: Vector3i, kind: String) -> void:
	var body := StaticBody3D.new()
	body.position = Vector3(float(pos.x) + 0.5, float(pos.y) + 0.5, float(pos.z) + 0.5)
	body.collision_layer = 1
	body.collision_mask = 0
	body.set_meta("block_position", pos)
	body.set_meta("block_kind", kind)
	var mesh_instance := MeshInstance3D.new()
	mesh_instance.mesh = block_mesh
	mesh_instance.material_override = block_materials.get(kind, block_materials["stone"])
	mesh_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	body.add_child(mesh_instance)
	if kind != "water":
		var collision := CollisionShape3D.new()
		var shape := BoxShape3D.new()
		shape.size = Vector3.ONE
		collision.shape = shape
		body.add_child(collision)
	parent.add_child(body)

func _find_block_node(pos: Vector3i) -> Node:
	var ck := _chunk_key_from_world(pos.x, pos.z)
	if not loaded_chunks.has(ck): return null
	for node in loaded_chunks[ck].get_children():
		if node.has_meta("block_position") and node.get_meta("block_position") == pos:
			return node
	return null

func _reveal_neighbors(pos: Vector3i) -> void:
	for d in [Vector3i(1,0,0), Vector3i(-1,0,0), Vector3i(0,1,0), Vector3i(0,-1,0), Vector3i(0,0,1), Vector3i(0,0,-1)]:
		var n: Vector3i = pos + d
		if not blocks.has(n) or _find_block_node(n) != null: continue
		var ck := _chunk_key_from_world(n.x, n.z)
		if loaded_chunks.has(ck):
			_spawn_block_in(loaded_chunks[ck], n, str(blocks[n]))

func remove_block(pos: Vector3i) -> void:
	if not blocks.has(pos): return
	var kind := str(blocks[pos])
	if mining_fx and mining_fx.has_method("play_break"):
		mining_fx.play_break(Vector3(pos), kind)
	blocks.erase(pos)
	_refresh_terrain_surface_column(pos.x, pos.z)
	_rebuild_chunk(_chunk_key_from_world(pos.x, pos.z))
	# A boundary edit can expose faces in the neighboring chunk.
	for d in [Vector3i(1,0,0), Vector3i(-1,0,0), Vector3i(0,0,1), Vector3i(0,0,-1)]:
		var neighbor_ck := _chunk_key_from_world(pos.x + d.x, pos.z + d.z)
		if neighbor_ck != _chunk_key_from_world(pos.x, pos.z):
			_rebuild_chunk(neighbor_ck)
	mark_world_dirty()

func place_block(pos: Vector3i, kind: String = "dirt") -> void:
	if blocks.has(pos) or pos.y < MIN_Y or pos.y > 80: return
	if player and player.global_position.distance_to(Vector3(pos) + Vector3(0.5, 0.5, 0.5)) < 1.8: return
	blocks[pos] = kind
	_refresh_terrain_surface_column(pos.x, pos.z)
	var ck := _chunk_key_from_world(pos.x, pos.z)
	_rebuild_chunk(ck)
	if mining_fx and mining_fx.has_method("play_place"):
		mining_fx.play_place(Vector3(pos), kind)
	mark_world_dirty()

func mark_world_dirty() -> void:
	_save_dirty = true
	_autosave_timer = AUTO_SAVE_INTERVAL

func _tick_autosave(delta: float) -> void:
	if not _save_dirty: return
	_autosave_timer -= delta
	if _autosave_timer <= 0.0: save_world()

func _respawn_at_safe_pad() -> void:
	if player == null:
		return
	# Repair terrain and rebuild its collision together, so recovery cannot
	# teleport the player onto a surface that exists only in the block dictionary.
	_ensure_spawn_pad()
	var spawn_chunk := _chunk_key_from_world(0, 0)
	if loaded_chunks.has(spawn_chunk):
		_rebuild_chunk(spawn_chunk)
	else:
		_load_chunk(spawn_chunk)
	_snap_player_to_surface()
	_last_player_chunk = Vector2i(9999, 9999)
	_update_chunks(false)
	mark_world_dirty()
	print("BLOCKRAFT_RESPAWN_SAFE position=", player.global_position)

func _check_fall_respawn() -> void:
	if player == null:
		return
	if player.global_position.y < float(MIN_Y) - 8.0:
		_respawn_at_safe_pad()
		_show_toast("You fell — safe spawn restored", 2.0)

func _notification(what: int) -> void:
	if what in [NOTIFICATION_WM_CLOSE_REQUEST, NOTIFICATION_APPLICATION_PAUSED, NOTIFICATION_WM_GO_BACK_REQUEST, NOTIFICATION_EXIT_TREE]:
		if _save_dirty or what == NOTIFICATION_WM_CLOSE_REQUEST:
			save_world(what != NOTIFICATION_EXIT_TREE)

func _is_valid_save_candidate(path: String, minimum_blocks: int = 2000) -> bool:
	if not FileAccess.file_exists(path):
		return false
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return false
	var parsed = JSON.parse_string(file.get_as_text())
	file.close()
	if typeof(parsed) != TYPE_DICTIONARY:
		return false
	var version := int(parsed.get("version", -1))
	if version != SAVE_VERSION and version != PREVIOUS_SAVE_VERSION:
		return false
	if version >= SAVE_VERSION and (inventory == null or not inventory.has_method("validate_state") or not inventory.validate_state(parsed.get("inventory", {}))):
		return false
	var entries = parsed.get("blocks", [])
	if typeof(entries) != TYPE_ARRAY or entries.size() < minimum_blocks:
		return false
	var valid_blocks := 0
	for entry in entries:
		if typeof(entry) == TYPE_ARRAY and entry.size() >= 4:
			valid_blocks += 1
		elif typeof(entry) == TYPE_DICTIONARY and entry.has("x") and entry.has("y") and entry.has("z") and entry.has("kind"):
			valid_blocks += 1
		if valid_blocks >= minimum_blocks:
			return true
	return false

func save_world(show_feedback: bool = false) -> void:
	# Write and validate a complete snapshot before replacing the last known-good save.
	var serialized: Array = []
	serialized.resize(blocks.size())
	var index := 0
	for p in blocks:
		serialized[index] = [p.x, p.y, p.z, str(blocks[p])]
		index += 1
	var payload := {
		"version": SAVE_VERSION,
		"blocks": serialized,
		"inventory": inventory.export_state() if inventory and inventory.has_method("export_state") else {},
		"landmarks": _serialize_landmark_state(),
		"saved_at": Time.get_datetime_string_from_system()
	}
	var encoded := JSON.stringify(payload)
	var temp_path := SAVE_PATH + ".tmp"
	var backup_path := SAVE_PATH + ".bak"
	var file := FileAccess.open(temp_path, FileAccess.WRITE)
	if file == null:
		push_error("Blockraft: could not open temporary save; error=" + str(FileAccess.get_open_error()))
		return
	file.store_string(encoded)
	file.flush()
	var write_error := file.get_error()
	file.close()
	if write_error != OK:
		push_error("Blockraft: temporary save write failed; error=" + str(write_error))
		return
	var verify_file := FileAccess.open(temp_path, FileAccess.READ)
	if verify_file == null:
		push_error("Blockraft: temporary save could not be reopened")
		return
	var verified = JSON.parse_string(verify_file.get_as_text())
	verify_file.close()
	if typeof(verified) != TYPE_DICTIONARY:
		push_error("Blockraft: temporary save JSON root is not a Dictionary; previous save preserved")
		return
	var verified_blocks: Variant = verified.get("blocks", null)
	if typeof(verified_blocks) != TYPE_ARRAY or verified_blocks.size() != blocks.size():
		push_error("Blockraft: temporary save block count mismatch; expected=%d actual=%d; previous save preserved" % [blocks.size(), verified_blocks.size() if typeof(verified_blocks) == TYPE_ARRAY else -1])
		return
	if not _is_valid_save_candidate(temp_path, 1):
		var candidate_inventory: Variant = verified.get("inventory", {})
		var candidate_inventory_valid: bool = false
		if inventory != null and inventory.has_method("validate_state"):
			candidate_inventory_valid = bool(inventory.call("validate_state", candidate_inventory))
		push_error("Blockraft: temporary save candidate rejected; version=%d blocks=%d inventory_valid=%s inventory=%s; previous save preserved" % [
			int(verified.get("version", -1)), verified_blocks.size(), str(candidate_inventory_valid), JSON.stringify(candidate_inventory)
		])
		return
	var absolute_save := ProjectSettings.globalize_path(SAVE_PATH)
	var absolute_temp := ProjectSettings.globalize_path(temp_path)
	var absolute_backup := ProjectSettings.globalize_path(backup_path)
	var quarantined_path := SAVE_PATH + ".invalid"
	var absolute_quarantined := ProjectSettings.globalize_path(quarantined_path)
	var moved_primary_to_backup := false
	var moved_invalid_to_quarantine := false
	if FileAccess.file_exists(SAVE_PATH):
		if _is_valid_save_candidate(SAVE_PATH):
			# Rotate only a valid primary snapshot. Once it is in .bak, it is
			# the last-known-good copy if the new temporary save cannot be committed.
			if FileAccess.file_exists(backup_path):
				var remove_backup_error := DirAccess.remove_absolute(absolute_backup)
				if remove_backup_error != OK:
					push_error("Blockraft: could not retire old backup; error=" + str(remove_backup_error))
					return
			var backup_error := DirAccess.rename_absolute(absolute_save, absolute_backup)
			if backup_error != OK:
				push_error("Blockraft: could not preserve previous save; error=" + str(backup_error))
				return
			moved_primary_to_backup = true
		else:
			# A corrupt primary must never replace a valid backup during recovery.
			if FileAccess.file_exists(quarantined_path):
				var remove_quarantine_error := DirAccess.remove_absolute(absolute_quarantined)
				if remove_quarantine_error != OK:
					push_error("Blockraft: could not clear stale invalid-save quarantine; error=" + str(remove_quarantine_error))
					return
			var quarantine_error := DirAccess.rename_absolute(absolute_save, absolute_quarantined)
			if quarantine_error != OK:
				push_error("Blockraft: could not quarantine invalid primary save; error=" + str(quarantine_error))
				return
			moved_invalid_to_quarantine = true
	var replace_error := DirAccess.rename_absolute(absolute_temp, absolute_save)
	if replace_error != OK:
		if moved_primary_to_backup and FileAccess.file_exists(backup_path):
			var restore_error := DirAccess.rename_absolute(absolute_backup, absolute_save)
			if restore_error != OK:
				push_error("Blockraft: new save failed and previous primary could not be restored; backup remains available")
		elif moved_invalid_to_quarantine and FileAccess.file_exists(quarantined_path):
			var restore_invalid_error := DirAccess.rename_absolute(absolute_quarantined, absolute_save)
			if restore_invalid_error != OK:
				push_error("Blockraft: invalid primary could not be restored; last-known-good backup remains untouched")
		push_error("Blockraft: could not commit new save; error=" + str(replace_error))
		return
	if moved_invalid_to_quarantine and FileAccess.file_exists(quarantined_path):
		DirAccess.remove_absolute(absolute_quarantined)
	_save_dirty = false
	_autosave_timer = AUTO_SAVE_INTERVAL
	if show_feedback:
		_show_toast("World saved", 1.2)

func _load_world_snapshot() -> bool:
	var candidates := [SAVE_PATH, SAVE_PATH + ".bak"]
	for candidate in candidates:
		if not FileAccess.file_exists(candidate):
			continue
		var file := FileAccess.open(candidate, FileAccess.READ)
		if file == null:
			push_warning("Blockraft: could not open save candidate " + candidate)
			continue
		var parsed = JSON.parse_string(file.get_as_text())
		file.close()
		if typeof(parsed) != TYPE_DICTIONARY:
			push_warning("Blockraft: invalid save JSON in " + candidate)
			continue
		var version := int(parsed.get("version", -1))
		if version != SAVE_VERSION and version != PREVIOUS_SAVE_VERSION:
			push_warning("Blockraft: unsupported save version in " + candidate)
			continue
		if version >= SAVE_VERSION and (inventory == null or not inventory.has_method("validate_state") or not inventory.validate_state(parsed.get("inventory", {}))):
			push_warning("Blockraft: invalid inventory snapshot in " + candidate)
			continue
		var entries = parsed.get("blocks", [])
		if typeof(entries) != TYPE_ARRAY or entries.size() < 2000:
			push_warning("Blockraft: incomplete block snapshot in " + candidate)
			continue
		var restored: Dictionary = {}
		for entry in entries:
			if typeof(entry) == TYPE_ARRAY:
				if entry.size() < 4:
					continue
				restored[Vector3i(int(entry[0]), int(entry[1]), int(entry[2]))] = str(entry[3])
			elif typeof(entry) == TYPE_DICTIONARY:
				if not entry.has("x") or not entry.has("y") or not entry.has("z") or not entry.has("kind"):
					continue
				restored[Vector3i(int(entry["x"]), int(entry["y"]), int(entry["z"]))] = str(entry["kind"])
		if restored.size() < 2000:
			push_warning("Blockraft: too few valid blocks in " + candidate)
			continue
		blocks = restored
		var saved_landmarks: Variant = parsed.get("landmarks", {})
		landmark_state = _deserialize_landmark_state(saved_landmarks)
		if version >= SAVE_VERSION and inventory and inventory.has_method("import_state"):
			if not inventory.import_state(parsed.get("inventory", {})):
				push_warning("Blockraft: inventory snapshot invalid; starting with default inventory")
		print("Blockraft: restored save candidate=", candidate, " blocks=", blocks.size(), " version=", version)
		return true
	return false

func _serialize_landmark_state() -> Dictionary:
	var data := landmark_state.duplicate(true)
	for key in ["castle", "village"]:
		var position: Variant = data.get(key, Vector2i.ZERO)
		if typeof(position) == TYPE_VECTOR2I:
			data[key] = [position.x, position.y]
	return data

func _deserialize_landmark_state(value: Variant) -> Dictionary:
	if typeof(value) != TYPE_DICTIONARY:
		return {}
	var data: Dictionary = value.duplicate(true)
	for key in ["castle", "village"]:
		var position: Variant = data.get(key, null)
		if typeof(position) == TYPE_ARRAY and position.size() >= 2:
			data[key] = Vector2i(int(position[0]), int(position[1]))
		elif typeof(position) == TYPE_STRING:
			# Backward compatibility for version-15 saves written before the
			# explicit coordinate-array representation was introduced.
			var parts := str(position).replace("(", "").replace(")", "").split(",")
			if parts.size() >= 2:
				data[key] = Vector2i(int(parts[0].strip_edges()), int(parts[1].strip_edges()))
	return data

func _setup_ui() -> void:
	var layer := CanvasLayer.new()
	layer.name = "GameUI"
	add_child(layer)
	status_label = Label.new()
	status_label.position = Vector2(12, 246)
	status_label.size = Vector2(320, 22)
	status_label.visible = false
	status_label.autowrap_mode = TextServer.AUTOWRAP_OFF
	status_label.add_theme_color_override("font_color", Color("#f4f7e8"))
	status_label.add_theme_font_size_override("font_size", 13)
	status_label.add_theme_color_override("font_color", Color("#c8e0d0"))
	layer.add_child(status_label)
	toast_label = Label.new()
	toast_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	toast_label.add_theme_font_size_override("font_size", 16)
	toast_label.add_theme_color_override("font_color", Color("#ffe9a0"))
	toast_label.position = Vector2(100, 120)
	toast_label.size = Vector2(600, 40)
	layer.add_child(toast_label)
	_build_hotbar(layer)
	inventory.selection_changed.connect(_refresh_hotbar)
	inventory.counts_changed.connect(_refresh_hotbar)
	inventory.backpack_changed.connect(_on_backpack_changed)
	_build_backpack_ui(layer)
	_refresh_hotbar()
	_refresh_status()

func _show_toast(text: String, duration: float = 2.5) -> void:
	if toast_label == null: return
	toast_label.text = text
	toast_label.modulate.a = 1.0
	var tw := create_tween()
	tw.tween_interval(duration)
	tw.tween_property(toast_label, "modulate:a", 0.0, 0.6)

func _refresh_status() -> void:
	if status_label == null: return
	var bits: PackedStringArray = []
	for k in ["coal", "iron", "gold", "crystal", "chest"]:
		if discovered.get(k, false): bits.append(k.capitalize())
	status_label.text = "Discovered: " + ", ".join(bits)
	status_label.visible = not bits.is_empty()

func _build_hotbar(layer: CanvasLayer) -> void:
	var bar := HBoxContainer.new()
	bar.name = "Hotbar"
	bar.add_theme_constant_override("separation", 6)
	layer.add_child(bar)
	hotbar_ui = bar
	hotbar_slots.clear()
	for i in range(inventory.SLOT_COUNT):
		var slot := Panel.new()
		slot.mouse_filter = Control.MOUSE_FILTER_STOP
		slot.custom_minimum_size = Vector2(56, 56)
		var style := StyleBoxFlat.new()
		style.bg_color = Color(0.05, 0.08, 0.1, 0.82)
		style.border_color = Color("#6ab88a")
		style.set_border_width_all(2)
		style.set_corner_radius_all(8)
		style.content_margin_left = 0
		style.content_margin_right = 0
		style.content_margin_top = 0
		style.content_margin_bottom = 0
		slot.add_theme_stylebox_override("panel", style)
		var v := VBoxContainer.new()
		v.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		v.mouse_filter = Control.MOUSE_FILTER_IGNORE
		v.add_theme_constant_override("separation", 0)
		slot.add_child(v)
		var icon := ColorRect.new()
		icon.name = "Icon"
		icon.custom_minimum_size = Vector2(36, 28)
		v.add_child(icon)
		var count := Label.new()
		count.name = "Count"
		count.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		count.add_theme_font_size_override("font_size", 11)
		v.add_child(count)
		var key := Label.new()
		key.name = "Key"
		key.text = str(i + 1)
		key.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		key.add_theme_font_size_override("font_size", 10)
		v.add_child(key)
		var slot_index := i
		slot.gui_input.connect(func(event: InputEvent):
			if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
				inventory.select(slot_index)
			elif event is InputEventScreenTouch and event.pressed:
				inventory.select(slot_index)
		)
		bar.add_child(slot)
		hotbar_slots.append(slot)
	_layout_hotbar()
	get_viewport().size_changed.connect(_layout_hotbar)

func _layout_hotbar(viewport_size: Vector2 = Vector2.ZERO) -> void:
	if hotbar_ui == null: return
	var vs := viewport_size if viewport_size.x > 0.0 else get_viewport().get_visible_rect().size
	var compact := vs.x < 700.0
	var gap := 2 if compact else 6
	var slot_size := 56.0
	if compact:
		slot_size = clampf((vs.x - 24.0 - float(gap * (inventory.SLOT_COUNT - 1))) / float(inventory.SLOT_COUNT), 26.0, 56.0)
	hotbar_ui.add_theme_constant_override("separation", gap)
	for slot_variant in hotbar_slots:
		var slot := slot_variant as Panel
		slot.custom_minimum_size = Vector2(slot_size, slot_size)
		var icon := slot.find_child("Icon", true, false) as ColorRect
		if icon:
			icon.custom_minimum_size = Vector2(slot_size * 0.64, slot_size * 0.32)
		var count := slot.find_child("Count", true, false) as Label
		if count:
			count.add_theme_font_size_override("font_size", 8 if compact else 10)
		var key := slot.find_child("Key", true, false) as Label
		if key:
			key.add_theme_font_size_override("font_size", 7 if compact else 9)
	var total_width := slot_size * float(inventory.SLOT_COUNT) + float(gap * (inventory.SLOT_COUNT - 1))
	hotbar_ui.size = Vector2(total_width, slot_size)
	hotbar_ui.position = Vector2(maxf(0.0, (vs.x - total_width) * 0.5), vs.y - (250.0 if compact else slot_size + 28.0))
	if toast_label:
		toast_label.size = Vector2(maxf(0.0, vs.x - 24.0), 40.0) if compact else Vector2(600.0, 40.0)
		toast_label.position = Vector2(12.0, 300.0) if compact else Vector2(vs.x * 0.5 - 300.0, 110.0)
	if status_label:
		status_label.position = Vector2(12.0, 246.0)
		status_label.size = Vector2(maxf(0.0, vs.x - 24.0), 22.0)
	_layout_backpack_ui(vs)

func _layout_backpack_ui(viewport_size: Vector2 = Vector2.ZERO) -> void:
	if backpack_label == null or upgrade_btn == null:
		return
	var vs := viewport_size if viewport_size.x > 0.0 else get_viewport().get_visible_rect().size
	var compact := vs.x < 700.0
	# Keep the bag label comfortably inside the safe area; a wide right-aligned
	# control can appear clipped on narrow devices even when its text is short.
	var label_width := minf(160.0, maxf(120.0, vs.x * 0.44)) if compact else minf(320.0, vs.x * 0.34)
	var button_width := minf(156.0, maxf(112.0, vs.x * 0.42))
	# On narrow touch screens the survival panel occupies the upper-left
	# quadrant. Keep the backpack readout in a dedicated top-right strip above
	# that panel instead of letting its 42px Y offset collide at 360px width.
	backpack_label.size = Vector2(label_width, 28.0 if compact else 20.0)
	# The workbench CRAFT action occupies the upper-right 42px band on
	# desktop and touch layouts. Place the backpack readout beneath it, then
	# the depot action, so the three controls never paint over one another.
	backpack_label.position = Vector2(vs.x - label_width - 20.0, 78.0)
	backpack_label.clip_text = false
	backpack_label.autowrap_mode = TextServer.AUTOWRAP_OFF
	backpack_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	backpack_label.add_theme_font_size_override("font_size", 11 if compact else 12)
	upgrade_btn.size = Vector2(button_width, 28.0)
	upgrade_btn.position = Vector2(vs.x - button_width - 12.0, 120.0)

func _build_backpack_ui(layer: CanvasLayer) -> void:
	backpack_label = Label.new()
	backpack_label.add_theme_font_size_override("font_size", 12)
	backpack_label.add_theme_color_override("font_color", Color("#d8e8d0"))
	layer.add_child(backpack_label)
	upgrade_btn = Button.new()
	upgrade_btn.text = "Depot / Upgrade"
	upgrade_btn.custom_minimum_size = Vector2(156, 28)
	upgrade_btn.pressed.connect(_on_upgrade_pressed)
	layer.add_child(upgrade_btn)
	_refresh_backpack_ui()

func _on_backpack_changed(_tier: String = "") -> void:
	_refresh_backpack_ui()
	_refresh_hotbar()

func _on_upgrade_pressed() -> void:
	use_depot()

func _refresh_backpack_ui() -> void:
	if backpack_label == null: return
	backpack_label.text = "%s · %d max" % [inventory.get_backpack_label(), inventory.get_max_stack()]
	if upgrade_btn:
		upgrade_btn.tooltip_text = inventory.upgrade_cost_text()

func _refresh_hotbar(_arg = null) -> void:
	_refresh_backpack_ui()
	if hotbar_slots.is_empty(): return
	for i in range(inventory.SLOT_COUNT):
		var slot: Panel = hotbar_slots[i]
		var data: Dictionary = inventory.slots[i]
		var style := StyleBoxFlat.new()
		if i == inventory.selected:
			style.border_color = Color("#f1c86c")
			style.set_border_width_all(3)
			style.bg_color = Color(0.12, 0.16, 0.12, 0.92)
		else:
			style.border_color = Color("#6ab88a")
			style.set_border_width_all(2)
			style.bg_color = Color(0.05, 0.08, 0.1, 0.82)
		style.set_corner_radius_all(8)
		style.content_margin_left = 0
		style.content_margin_right = 0
		style.content_margin_top = 0
		style.content_margin_bottom = 0
		slot.add_theme_stylebox_override("panel", style)
		var icon := slot.find_child("Icon", true, false) as ColorRect
		var count := slot.find_child("Count", true, false) as Label
		if icon:
			icon.color = Color(0.15, 0.18, 0.18, 0.4) if str(data.get("id", "")) == "" else data.get("color", Color.GRAY)
		if count:
			if data.get("is_tool", false): count.text = "Pick"
			elif str(data.get("id", "")) == "": count.text = ""
			else: count.text = str(int(data.get("count", 0)))
	_layout_hotbar()

func try_place_selected(pos: Vector3i) -> bool:
	var kind: String = str(inventory.get_place_kind())
	if kind == "" or kind == "chest": return false
	if blocks.has(pos) or pos.y < MIN_Y or pos.y > 80: return false
	if player:
		var target_center := Vector3(pos) + Vector3(0.5, 0.5, 0.5)
		var target_distance := player.global_position.distance_to(target_center)
		if target_distance < 1.8 or target_distance > 7.0:
			return false
	if not inventory.consume_place(): return false
	blocks[pos] = kind
	var ck := _chunk_key_from_world(pos.x, pos.z)
	# Rebuild the whole edited chunk so neighboring exposed faces disappear
	# from both rendering and collision. Boundary edits also affect the adjacent
	# chunk's shared face and must rebuild it when that chunk is resident.
	_rebuild_chunk(ck)
	for direction in [Vector3i(1, 0, 0), Vector3i(-1, 0, 0), Vector3i(0, 0, 1), Vector3i(0, 0, -1)]:
		var neighbor_ck := _chunk_key_from_world(pos.x + direction.x, pos.z + direction.z)
		if neighbor_ck != ck:
			_rebuild_chunk(neighbor_ck)
	if mining_fx and mining_fx.has_method("play_place"):
		mining_fx.play_place(Vector3(pos), kind)
	mark_world_dirty()
	return true

func on_block_mined(kind: String) -> void:
	if kind == "chest":
		_open_chest_loot()
		return
	inventory.add_block(kind, 1)
	if kind in ["coal", "iron", "gold", "crystal"] and not discovered.get(kind, false):
		discovered[kind] = true
		_show_toast("Discovered %s ore!" % kind.capitalize(), 2.8)
		_refresh_status()
	elif kind in ["coal", "iron", "gold", "crystal"]:
		_show_toast("+1 %s" % kind.capitalize(), 1.2)

func _open_chest_loot() -> void:
	var loot := [["gold", 3], ["crystal", 2], ["iron", 6], ["coal", 8], ["wood", 12]]
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	var pick: Array = loot[rng.randi_range(0, loot.size() - 1)]
	inventory.add_block(str(pick[0]), int(pick[1]))
	if not discovered.get("chest", false):
		discovered["chest"] = true
		_refresh_status()
	_show_toast("Chest! +%d %s" % [int(pick[1]), str(pick[0])], 3.0)
