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
const RiverGeometrySource = preload("res://scripts/river_geometry_source.gd")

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
var generated_terrain_heights: Dictionary = {}
var generated_terrain_river_columns: Dictionary = {}
var terrain_surface_heights: Dictionary = {}
var terrain_corner_heights: Dictionary = {}
# Shared support envelope keeps curved render/collision surfaces inside the
# actual top terrain voxel; cells at cliffs retain deliberate block retaining walls.
var terrain_support_floor_heights: Dictionary = {}
var terrain_support_ceiling_heights: Dictionary = {}
var terrain_surface_sample_cache: Dictionary = {}
# Vertical voxel faces are checked once for collision and again for rendering.
# Cache their analytic river-bank classification by integer world-space face centre.
var river_face_visibility_cache: Dictionary = {}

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
	# Clear the full bank-to-bank deck and far-ramp landing volume before the
	# terrain corner cache is rebuilt. The final row must reach the same natural
	# land contact tested by the three-lane bridge acceptance fixture.
	var removed_blocks := 0
	for x in range(-2, 3):
		for z in range(-23, -7):
			for y in range(3, 25):
				var position := Vector3i(x, y, z)
				if blocks.has(position):
					blocks.erase(position)
					removed_blocks += 1
	# Construct a two-row far-bank transition: the deck-end landing is y=4,
	# then rises one block to y=5 before joining the unmodified natural valley.
	# Extend the support beyond the deck width so all three traversal lanes and
	# the shoulder columns have a continuous one-block step, not a narrow lip.
	for x in range(-3, 4):
		for landing in [{ "z": -8, "top_block_y": 4 }, { "z": -7, "top_block_y": 5 }]:
			var landing_z := int(landing["z"])
			var target_block_y := int(landing["top_block_y"])
			# The acceptance heightfield records the highest solid block's y,
			# not its upper face. Set the actual top block to y=4 then y=5.
			# Preserve solid lower support and clear only above the intended top.
			for y in range(target_block_y + 1, SPAWN_CLEAR_MAX_Y + 1):
				blocks.erase(Vector3i(x, y, landing_z))
			for y in range(MIN_Y, target_block_y):
				var support_position := Vector3i(x, y, landing_z)
				if str(blocks.get(support_position, "")) == "water":
					blocks[support_position] = "dirt"
				elif not blocks.has(support_position):
					blocks[support_position] = "dirt"
			blocks[Vector3i(x, target_block_y, landing_z)] = "grass"
	# The west shoulder of the natural bank is one block lower than the
	# central landing. Add a single y=4 shoulder block at x=-4 so the ramp
	# feathers into the existing valley without a two-block lateral step.
	for y in range(5, SPAWN_CLEAR_MAX_Y + 1):
		blocks.erase(Vector3i(-4, y, -7))
	for y in range(MIN_Y, 4):
		var shoulder_support := Vector3i(-4, y, -7)
		if str(blocks.get(shoulder_support, "")) == "water":
			blocks[shoulder_support] = "dirt"
		elif not blocks.has(shoulder_support):
			blocks[shoulder_support] = "dirt"
	blocks[Vector3i(-4, 4, -7)] = "grass"
	print("BRIDGE_CLEARANCE_CARVE_PASS removed_terrain_blocks=", removed_blocks, " supported far transition width=7 rows=-8/-7 top_block=4/5")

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

func _distance_to_segment(point: Vector2, start: Vector2, finish: Vector2) -> float:
	var segment := finish - start
	var length_squared := segment.length_squared()
	if length_squared <= 0.0001:
		return point.distance_to(start)
	var t := clampf((point - start).dot(segment) / length_squared, 0.0, 1.0)
	return point.distance_to(start + segment * t)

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
	generated_terrain_heights.clear()
	generated_terrain_river_columns.clear()
	starter_forest_tree_bases.clear()
	var rng := RandomNumberGenerator.new()
	rng.seed = 82417
	var heights: Dictionary = {}
	# Fractal simplex noise breaks up the long, straight sinusoidal ridges that
	# previously read as a continuous cliff wall in the third-person view.
	var terrain_noise := FastNoiseLite.new()
	terrain_noise.seed = 82417
	terrain_noise.noise_type = FastNoiseLite.TYPE_SIMPLEX
	terrain_noise.frequency = 0.052
	terrain_noise.fractal_type = FastNoiseLite.FRACTAL_FBM
	terrain_noise.fractal_octaves = 4
	terrain_noise.fractal_gain = 0.48
	# A separate, longer-wavelength field supplies coherent hills beneath the
	# voxel-scale detail. The former single FBM band was repeatedly relaxed into
	# broad lawns; this second scale preserves landform silhouettes after the
	# walkability projection without adding geometry or runtime scene nodes.
	var macro_noise := FastNoiseLite.new()
	macro_noise.seed = 27183
	macro_noise.noise_type = FastNoiseLite.TYPE_SIMPLEX
	macro_noise.frequency = 0.021
	macro_noise.fractal_type = FastNoiseLite.FRACTAL_FBM
	macro_noise.fractal_octaves = 3
	macro_noise.fractal_gain = 0.52
	# A third, very low-frequency landform field establishes broad rolling
	# shoulders across the playable basin. Its wavelength is deliberately long
	# enough to survive the bounded-slope projection without producing noisy
	# one-cell bumps or isolated spikes.
	var landform_noise := FastNoiseLite.new()
	landform_noise.seed = 90617
	landform_noise.noise_type = FastNoiseLite.TYPE_SIMPLEX
	landform_noise.frequency = 0.014
	landform_noise.fractal_type = FastNoiseLite.FRACTAL_FBM
	landform_noise.fractal_octaves = 3
	landform_noise.fractal_gain = 0.55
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
			var macro_relief := macro_noise.get_noise_2d(fx + local_relief * 5.0, fz - local_relief * 4.0)
			var landform_relief := landform_noise.get_noise_2d(fx - local_relief * 3.0, fz + local_relief * 2.0)
			h += local_relief * 6.0 + macro_relief * 4.4 + landform_relief * 5.2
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
			# Carve a broad, low-gradient basin around the forward scenic river.
			# This is part of the heightfield itself (before slope relaxation and
			# voxelization), so the valley floor, banks and collision all inherit
			# one coherent profile instead of hiding the bridge with a foreground
			# terrace. The tapered envelope preserves the outer mountain shoulders.
			var scenic_valley_center := _scenic_river_centerline(fx)
			var scenic_valley_extent := smoothstep(10.0, 18.0, dist) * (1.0 - smoothstep(40.0, 52.0, dist))
			var scenic_valley_profile := exp(-pow((fz - scenic_valley_center) / 15.0, 2.0))
			# Keep the bridge approaches as part of the continuous valley profile.
			# The protected zone is derived from the bridge deck footprint and fades
			# smoothly into the surrounding bank instead of creating a hard terrain patch.
			var bridge_axis_weight := 1.0 - smoothstep(2.0, 4.5, absf(fx))
			var near_bank_weight := 1.0 - smoothstep(1.5, 4.0, absf(fz + 23.5))
			var far_bank_weight := 1.0 - smoothstep(1.5, 4.0, absf(fz + 10.5))
			var landing_weight := bridge_axis_weight * maxf(near_bank_weight, far_bank_weight)
			var valley_carve_weight := 1.0 - landing_weight
			h -= scenic_valley_profile * scenic_valley_extent * 1.8 * valley_carve_weight
			# Keep the spawn valley open, then blend into rolling hills instead
			# of creating a sudden high wall at the edge of the starter plateau.
			# The spawn contract is a square 7x7 pad: a level 5.0 surface
			# inside the 5x5 core and a one-block lower perimeter ring. Keep
			# this footprint explicit so the generator and walkability test
			# describe the same geometry.
			var spawn_pad_distance := maxi(absi(x), absi(z))
			if spawn_pad_distance <= 2:
				h = 4.0
			elif spawn_pad_distance == 3:
				h = 3.0
			elif dist < 7.5:
				h = lerpf(3.0, h, smoothstep(3.0, 7.5, dist))
			# Apply the finite-world perimeter fade before shaping the water body.
			# Shoreline shelves are a geometric constraint at the fixed waterline;
			# applying the perimeter fade afterwards can pull those bank columns
			# back below the water plane and leave unsupported shoreline corners.
			var edge_distance := float(WORLD_RADIUS - maxi(absi(x), absi(z)))
			if edge_distance < 32.0:
				h = lerpf(float(MIN_Y + 2), h, smoothstep(0.0, 32.0, edge_distance))
			# Natural elevated benches on the two valley flanks provide dry,
			# gently rolling ground for the castle and village. The broad smooth
			# profiles counter the finite-world edge fade without touching either
			# river corridor; their heightfield is shared by visuals and collision.
			var castle_bench_distance := Vector2((fx - 30.0) / 16.0, (fz + 36.0) / 16.0).length()
			var village_bench_distance := Vector2((fx + 30.0) / 16.0, (fz + 36.0) / 16.0).length()
			var bench_weight := maxf(
				1.0 - smoothstep(0.90, 1.45, castle_bench_distance),
				1.0 - smoothstep(0.90, 1.45, village_bench_distance)
			)
			var bench_surface := 6.5 + sin(fx * 0.11) * 0.24 + cos(fz * 0.13) * 0.22
			h = lerpf(h, bench_surface, bench_weight)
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
			var main_river_width := RiverGeometrySource.channel_half_width(fx, fz)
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
				# Shape every shoreline from the same signed-distance union used by
				# the rendered water and wet-silt ribbon. This includes the main
				# channel, scenic branch, tributary and lake; independent centreline
				# approximations previously left the lake and branch junctions with
				# mismatched voxel shelves.
				var shoreline_distance := RiverGeometrySource.signed_distance_to_water_union(fx, fz, float(WORLD_RADIUS))
				if shoreline_distance < RiverGeometrySource.BANK_WIDTH:
					var shoreline_t := smoothstep(0.0, RiverGeometrySource.BANK_WIDTH, shoreline_distance)
					# The dry bank must meet the fixed y=3 water plane instead of
					# ending one voxel below it. Build a continuous raised shelf
					# from the waterline into the existing terrain profile; this
					# gives the wet-silt ribbon a supported land edge and prevents
					# water from visibly overhanging a recessed bank.
					var bank_height := lerpf(2.0, h, shoreline_t)
					h = maxf(2.0, minf(h, bank_height))
			var in_lake := (fx + 22.0) * (fx + 22.0) + (fz - 18.0) * (fz - 18.0) < 55.0
			if in_lake:
				h = mini(h, 1.0)
			heights[Vector2i(x, z)] = {
				"hf": clampf(h, float(MIN_Y + 2), 15.5),
				"river": in_river or in_lake,
				"river_d": mini(river_d if in_main else (trib_d if in_trib else 99.0), 99.0),
				"lake": in_lake,
			}
	# Preserve the authored low-frequency landforms: apply one light
	# neighbourhood blend only. The bounded-slope and integer projections below
	# are responsible for walkability; repeated pre-smoothing was erasing the
	# hills before those constraints even ran and producing broad flat lawns.
	for _pass in range(1):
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
				next_map[key] = lerpf(hf, sum / wsum, 0.42)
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
				# Keep the authored footpath to one voxel row. A wider mask can select
				# two adjacent rows on bends and reads as a broad tan terrace from
				# the gameplay camera rather than a pedestrian trail.
				if along < 0.55:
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
				# The reserved spawn platform is a hard gameplay constraint, not
				# a smoothing suggestion. Neighbouring terrain is relaxed around
				# it; the pad itself must never drift during the 32 slope passes.
				var spawn_pad_distance := maxi(absi(x), absi(z))
				if spawn_pad_distance <= 3:
					slope_updates[key] = 4.0 if spawn_pad_distance <= 2 else 3.0
					continue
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
				# Reapply the same immutable pad constraint during integer
				# relaxation; otherwise quantization passes can erode its edge.
				var spawn_pad_distance := maxi(absi(x), absi(z))
				if spawn_pad_distance <= 3:
					integer_updates[key] = 4 if spawn_pad_distance <= 2 else 3
					continue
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

	# Resolve any residual quantization edge with a local pairwise projection.
	# Simultaneous Jacobi updates can leave a single two-block dry edge when
	# neighbouring constraints compete. Correct only violating dry pairs, never
	# water columns or the immutable spawn pad; unlike a global lowering sweep,
	# this does not erode distant ridgelines or flatten the playable basin.
	var edge_projection_converged := false
	# A local correction can propagate along a long chain of neighbouring
	# columns. A fixed small sweep count is not a convergence guarantee: later
	# corrections can expose an earlier edge again. Continue deterministic
	# Gauss-Seidel sweeps until a complete pass makes no changes, with a hard
	# bound so malformed constraints fail loudly instead of hanging generation.
	for _edge_pass in range(256):
		var edge_pass_changed := false
		for x in range(-WORLD_RADIUS, WORLD_RADIUS + 1):
			for z in range(-WORLD_RADIUS, WORLD_RADIUS + 1):
				var key := Vector2i(x, z)
				var info: Dictionary = heights[key]
				if bool(info["river"]):
					continue
				for offset in [Vector2i.RIGHT, Vector2i.DOWN]:
					var neighbor_key: Vector2i = key + offset
					if not heights.has(neighbor_key):
						continue
					var neighbor: Dictionary = heights[neighbor_key]
					if bool(neighbor["river"]):
						continue
					var current_height := int(info["h"])
					var neighbor_height := int(neighbor["h"])
					if absi(current_height - neighbor_height) <= 1:
						continue
					var current_is_spawn_pad := maxi(absi(x), absi(z)) <= 3
					var neighbor_is_spawn_pad := maxi(absi(neighbor_key.x), absi(neighbor_key.y)) <= 3
					if current_height > neighbor_height:
						if current_is_spawn_pad:
							neighbor["h"] = current_height - 1
							heights[neighbor_key] = neighbor
						else:
							info["h"] = neighbor_height + 1
					else:
						if neighbor_is_spawn_pad:
							info["h"] = neighbor_height - 1
						else:
							neighbor["h"] = current_height + 1
							heights[neighbor_key] = neighbor
					heights[key] = info
					edge_pass_changed = true
		if not edge_pass_changed:
			edge_projection_converged = true
			break
	if not edge_projection_converged:
		push_error("TERRAIN_EDGE_PROJECTION_FAIL: integer slope projection did not converge within 256 sweeps")
	# Preserve this pre-decoration heightfield separately: later buildings and
	# raised landmark platforms legitimately add stone/grass blocks above it.
	for terrain_key in heights:
		generated_terrain_heights[terrain_key] = int(heights[terrain_key]["h"])
		generated_terrain_river_columns[terrain_key] = bool(heights[terrain_key]["river"])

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
			# Preserve diagonal sightlines from spawn to both settlements. Trees
			# remain on the outer flanks, but cannot hide the castle or market.
			var castle_sightline_clearance := _distance_to_segment(Vector2(float(x), float(z)), Vector2.ZERO, Vector2(30.0, -36.0))
			var village_sightline_clearance := _distance_to_segment(Vector2(float(x), float(z)), Vector2.ZERO, Vector2(-30.0, -36.0))
			var outside_settlement_sightlines := minf(castle_sightline_clearance, village_sightline_clearance) >= 5.5
			var shoreline_clearance := RiverGeometrySource.signed_distance_to_water_union(float(x) + 0.5, float(z) + 0.5, float(WORLD_RADIUS))
			if not is_river and shoreline_clearance > RiverGeometrySource.BANK_WIDTH + 1.0 and not steep and height >= 4 and height <= 14 and abs(x) > 10 and abs(z) > 5 and camera_clearance >= 18.0 and camera_clearance <= 30.0 and tree_edge_clearance > 16.0 and not opening_camera_corridor and outside_settlement_sightlines:
				# Keep tree crowns grounded within the visible playable basin.
				# Trees on the far perimeter or central horizon were technically
				# supported, but their trunks fell below the camera horizon and
				# made detached leaf clusters appear to float in the sky.
				var forest_signal := sin(float(x) * 0.17) * cos(float(z) * 0.19)
				var tree_chance := 0.34 if forest_signal > 0.35 else 0.22
				# Keep the central spawn-to-bridge axis open, but let the surrounding
				# basin read as a real starter woodland instead of isolated props.
				if camera_clearance < 24.0:
					tree_chance *= 0.90
				elif camera_clearance < 32.0:
					tree_chance *= 0.95
				if shoreline_clearance < 8.0: tree_chance *= 0.85
				if rng.randf() < tree_chance:
					_make_tree(x, height + 1, z, rng, camera_clearance < 28.0)
			if not is_river and not steep and height >= 3 and abs(x) > 10 and abs(z) > 10 and rng.randf() < 0.0024:
				blocks[Vector3i(x, height + 1, z)] = "chest"

	# Establish a readable starter woodland on both sides of the river.
	# Candidate locations are selected from the final relaxed heightfield and
	# checked against every water branch, path and existing structure. Three
	# staggered rows create an actual grove in the opening camera vista rather
	# than two distant trunks whose crowns disappear above the ridge line.
	var flank_tree_count := 0
	for side_value in [-1, 1]:
		var side_sign: int = int(side_value)
		# Six staggered, grounded rows per bank form a readable grove frame.
		# The outer row stays inside the camera-visible basin and outside the
		# bridge approach corridor; candidate selection still follows final
		# relaxed terrain and the shared river clearance function.
		for target_z_value in [-20, -24, -28, -32, -36, -40]:
			var target_z: int = int(target_z_value)
			var best_position := Vector2i.ZERO
			var best_height := 0
			var best_score := INF
			var found_candidate := false
			# Search a wider inner-basin band on both river flanks, constrained to the
			# exact river-review depth interval. The previous narrow band left
			# several rows without legal ground after river and landmark clearances.
			for candidate_x_offset in range(12, 35):
				var candidate_x: int = side_sign * candidate_x_offset
				for candidate_z in range(-40, -19):
					var candidate_key := Vector2i(candidate_x, candidate_z)
					var candidate_point := Vector2(float(candidate_x), float(candidate_z))
					var candidate_castle_clearance := _distance_to_segment(candidate_point, Vector2.ZERO, Vector2(30.0, -36.0))
					var candidate_village_clearance := _distance_to_segment(candidate_point, Vector2.ZERO, Vector2(-30.0, -36.0))
					# Keep starter trunks and their canopy envelopes outside the
					# settlement parcels. Landmark construction intentionally clears
					# each parcel; selecting a tree on its edge would leave a stale
					# forest-base record after the building pass removes that trunk.
					var castle_footprint_clearance := candidate_point.distance_to(Vector2(30.0, -36.0))
					var village_footprint_clearance := candidate_point.distance_to(Vector2(-30.0, -36.0))
					if minf(candidate_castle_clearance, candidate_village_clearance) < 5.5:
						continue
					if minf(castle_footprint_clearance, village_footprint_clearance) < 13.0:
						continue
					if not heights.has(candidate_key):
						continue
					var candidate_info: Dictionary = heights[candidate_key]
					var candidate_height := int(candidate_info["h"])
					if bool(candidate_info["river"]) or candidate_height < 4 or candidate_height > 11:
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
					if river_clearance < 6.4:
						continue
					var local_max_step := 0
					for offset in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]:
						var neighbor_key: Vector2i = candidate_key + offset
						if heights.has(neighbor_key):
							local_max_step = maxi(local_max_step, absi(candidate_height - int(heights[neighbor_key]["h"])))
					if local_max_step > 1:
						continue
					var base_position := Vector3i(candidate_x, candidate_height + 1, candidate_z)
					var existing_kind := str(blocks.get(base_position, ""))
					if existing_kind != "" and existing_kind != "wood":
						continue
					var too_close_to_previous := false
					for previous_base in starter_forest_tree_bases:
						var separation := Vector2(float(previous_base.x - candidate_x), float(previous_base.z - candidate_z)).length()
						if separation < 4.2:
							too_close_to_previous = true
							break
					if too_close_to_previous:
						continue
					var score := absf(float(candidate_x_offset) - 22.5) + absf(float(candidate_z - target_z)) * 0.8 + absf(river_clearance - 7.4) * 0.3
					if score < best_score:
						best_score = score
						best_position = candidate_key
						best_height = candidate_height
						found_candidate = true
			if not found_candidate:
				push_warning("Blockraft: no valid starter forest site on flank %d near z=%d" % [side_sign, target_z])
				continue
			var tree_base := Vector3i(best_position.x, best_height + 1, best_position.y)
			if str(blocks.get(tree_base, "")) != "wood":
				_make_tree(best_position.x, best_height + 1, best_position.y, rng, true)
			starter_forest_tree_bases.append(tree_base)
			flank_tree_count += 1
	print("STARTER_FOREST_FLANKS trees_placed=", flank_tree_count, " expected=12 bases=", starter_forest_tree_bases)
	_prune_disconnected_foliage()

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

func _make_tree(x: int, y: int, z: int, rng: RandomNumberGenerator = null, compact: bool = false) -> void:
	var r := rng if rng else RandomNumberGenerator.new()
	var trunk := 2 if compact else r.randi_range(2, 4)
	for dy in range(trunk):
		blocks[Vector3i(x, y + dy, z)] = "wood"

	# A weighted mix of narrow and broad crowns creates visible size variation
	# while preserving a connected foliage core for the gameplay silhouette.
	var canopy_y := y + trunk - 1
	var radius := 1 if compact or r.randf() < 0.56 else 2
	var crown_height := 3 if compact else r.randi_range(3, 5)
	var crown_shape := r.randf()
	for dy in range(-1, crown_height + 1):
		var vertical_t := (float(dy) + 0.5) / float(crown_height + 1)
		var profile_power := 0.62 if crown_shape < 0.34 else (1.05 if crown_shape < 0.72 else 1.45)
		var crown_profile := pow(maxf(0.12, 1.0 - pow((vertical_t - 0.48) / 0.78, 2.0)), profile_power)
		var layer_radius := maxf(0.78, float(radius) * crown_profile)
		for dx in range(-radius, radius + 1):
			for dz in range(-radius, radius + 1):
				var radial := (float(dx * dx) + float(dz * dz)) / maxf(layer_radius * layer_radius, 0.5)
				if radial > 1.18:
					continue
				# Preserve a connected axial core; irregularly trim only the
				# outer diagonal cells for a naturally stepped voxel silhouette.
				var axial := (dx == 0 and dz == 0) or (absi(dx) + absi(dz) == 1)
				if not axial and radial > 0.68 and r.randf() < 0.22:
					continue
				var p := Vector3i(x + dx, canopy_y + dy, z + dz)
				if not blocks.has(p):
					blocks[p] = "leaves"
	# Compact near-camera crowns retain a connected lateral cap. This adds
	# foliage mass without increasing tree height or cutting the camera frame.
	if compact:
		# A low 3x3 crown cap keeps the near woodland inside the camera frame
		# while retaining enough connected foliage volume for a readable canopy.
		for dx in range(-1, 2):
			for dz in range(-1, 2):
				if dx == 0 and dz == 0:
					continue
				var crown_side := Vector3i(x + dx, canopy_y + crown_height, z + dz)
				if not blocks.has(crown_side):
					blocks[crown_side] = "leaves"

func _prune_disconnected_foliage() -> void:
	# Overlapping tree trunks can replace the narrow leaf bridges between
	# adjacent crowns. Rebuild canopy connectivity after every tree has been
	# placed, retaining only leaf voxels connected to timber through six-axis
	# neighbours. This is a deterministic world-generation invariant, not a
	# camera-specific exception.
	var connected_foliage: Dictionary = {}
	var frontier: Array[Vector3i] = []
	var leaf_offsets: Array[Vector3i] = [
		Vector3i.UP, Vector3i.DOWN, Vector3i.LEFT,
		Vector3i.RIGHT, Vector3i.FORWARD, Vector3i.BACK
	]
	for position_variant in blocks.keys():
		var position: Vector3i = position_variant
		if str(blocks[position]) != "wood":
			continue
		for offset in leaf_offsets:
			var neighbour: Vector3i = position + offset
			if str(blocks.get(neighbour, "")) == "leaves" and not connected_foliage.has(neighbour):
				connected_foliage[neighbour] = true
				frontier.append(neighbour)
	var frontier_index := 0
	while frontier_index < frontier.size():
		var current: Vector3i = frontier[frontier_index]
		frontier_index += 1
		for offset in leaf_offsets:
			var neighbour: Vector3i = current + offset
			if str(blocks.get(neighbour, "")) == "leaves" and not connected_foliage.has(neighbour):
				connected_foliage[neighbour] = true
				frontier.append(neighbour)
	var orphaned: Array[Vector3i] = []
	for position_variant in blocks.keys():
		var position: Vector3i = position_variant
		if str(blocks[position]) == "leaves" and not connected_foliage.has(position):
			orphaned.append(position)
	for position in orphaned:
		blocks.erase(position)
	print("TREE_CANOPY_CONNECTIVITY_PASS connected_leaves=", connected_foliage.size(), " removed_orphans=", orphaned.size())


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
	# Keep only a compact spawn safety pocket and a three-column travel sightline.
	# The surrounding woodland remains intact on both flanks, so the camera
	# sees a framed valley rather than a cleared lawn or clipped canopy wall.
	var near_foliage_removed := 0
	for x in range(-8, 9):
		for z in range(-8, 9):
			if Vector2(float(x), float(z)).length() > 7.0:
				continue
			for y in range(5, 31):
				var pos := Vector3i(x, y, z)
				var kind := str(blocks.get(pos, ""))
				if kind in ["wood", "leaves"]:
					blocks.erase(pos)
					near_foliage_removed += 1
	# The central 5-cell corridor protects player movement and bridge visibility.
	# Trees outside it are deliberately retained as near/mid-ground framing.
	var forward_removed := 0
	for x in range(-2, 3):
		for z in range(-42, -3):
			for y in range(5, 31):
				var pos := Vector3i(x, y, z)
				var kind := str(blocks.get(pos, ""))
				var is_bridge_rail_post := pos.y == 5 and absi(pos.x) == 2 and pos.z in [-20, -18, -16, -14]
				if kind in ["wood", "leaves"] and not is_bridge_rail_post:
					blocks.erase(pos)
					forward_removed += 1
	if near_foliage_removed > 0 or forward_removed > 0:
		print("BLOCKRAFT_CAMERA_CORRIDOR_CLEAR removed_near_foliage=", near_foliage_removed,
			" removed_forward_foliage=", forward_removed,
			" protected_flank_forest=true corridor_width=5")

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
	var block_scan_started_usec := Time.get_ticks_usec()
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
	var block_scan_usec := Time.get_ticks_usec() - block_scan_started_usec
	var river_build_started_usec := Time.get_ticks_usec()
	# One independent world-space field generates the complete water union and
	# terrain-matched 3.25-unit wet-silt/grass transition before chunk ownership.
	# The exact bank triangle stream is shared by rendering and collision.
	var river_surface := RiverGeometrySource.build_chunk_surface(
		ck, CHUNK_SIZE, WORLD_RADIUS, 0.25,
		Callable(self, "_terrain_collision_height_at")
	)
	_append_generated_surface_group(render_groups, "water", river_surface["water"])
	_append_generated_surface_group(render_groups, "wet_silt", river_surface["bank"])
	var river_bank_faces := RiverGeometrySource.collision_faces_from_surface(river_surface["bank"])
	collision_faces.append_array(river_bank_faces)
	collision_face_count += river_bank_faces.size() / 3
	var river_build_usec := Time.get_ticks_usec() - river_build_started_usec
	print("RIVER_GLOBAL_CHUNK_PASS chunk=", root.name, " water_triangles=", (river_surface["water"]["indices"] as PackedInt32Array).size() / 3, " bank_triangles=", (river_surface["bank"]["indices"] as PackedInt32Array).size() / 3)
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
	var mesh_build_started_usec := Time.get_ticks_usec()
	_build_chunk_surface_meshes(root, render_groups)
	var render_mesh_usec := Time.get_ticks_usec() - mesh_build_started_usec
	var collision_build_started_usec := Time.get_ticks_usec()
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
		# Preserve the exact input stream for an acceptance test against the
		# installed ConcavePolygonShape3D resource, not a reconstructed helper.
		collision.set_meta("expected_installed_faces", collision_faces)
		collision.set_meta("river_bank_face_count", river_bank_faces.size())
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
		var collision_build_usec := Time.get_ticks_usec() - collision_build_started_usec
		var total_build_usec := Time.get_ticks_usec() - build_started * 1000
		print("CHUNK_PERF key=", ck, " blocks=", block_count, " batches=", render_groups.size(), " collision_faces=", collision_face_count, " render_triangles=", render_triangles, " full_cube_triangles=", block_count * 12, " render_face_quads=", render_face_quads, " render_buffer_bytes=", render_vertex_bytes, " nodes=", root.get_child_count(), " build_ms=", snappedf(float(total_build_usec) / 1000.0, 0.1))
		if block_count >= 600 or total_build_usec >= 80000:
			print("CHUNK_PHASE key=", ck, " scan_ms=", snappedf(float(block_scan_usec) / 1000.0, 0.1), " river_ms=", snappedf(float(river_build_usec) / 1000.0, 0.1), " render_mesh_ms=", snappedf(float(render_mesh_usec) / 1000.0, 0.1), " collision_ms=", snappedf(float(collision_build_usec) / 1000.0, 0.1))

func _rebuild_terrain_surface_cache_from_blocks() -> void:
	terrain_surface_heights.clear()
	terrain_corner_heights.clear()
	terrain_support_floor_heights.clear()
	terrain_support_ceiling_heights.clear()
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

func _refresh_terrain_corner_support(corner: Vector2i) -> bool:
	# A smooth corner must lie inside every adjacent solid terrain column.
	# Their common vertical interval is [max(column_base), min(column_top)].
	# If the interval is empty (a real cliff), leave neighbouring cells as
	# voxel tops with explicit retaining faces rather than forcing overlap.
	var support_floor := -INF
	var support_ceiling := INF
	var found := false
	var touches_water := false
	for column in [
		corner + Vector2i(-1, -1),
		corner + Vector2i(0, -1),
		corner + Vector2i(-1, 0),
		corner
	]:
		var water_over_column := str(blocks.get(Vector3i(column.x, 2, column.y), "")) == "water"
		if water_over_column:
			touches_water = true
		if not terrain_surface_heights.has(column):
			continue
		var column_top := float(terrain_surface_heights[column])
		# The solid column beneath a water cell is riverbed, not bank support.
		# It must not pin the shoreline corner below the water plane. However,
		# if solid terrain rises above the water cell in this same column, it is
		# an exposed land column and must constrain the corner ceiling.
		if water_over_column and column_top <= 3.0:
			continue
		support_floor = maxf(support_floor, column_top - 1.0)
		support_ceiling = minf(support_ceiling, column_top)
		found = true
	if not found:
		terrain_support_floor_heights.erase(corner)
		terrain_support_ceiling_heights.erase(corner)
		terrain_corner_heights.erase(corner)
		return false
	if support_floor > support_ceiling + 0.001:
		# A direct water edge can have no common solid-voxel interval. Lower
		# only the floor to the existing ceiling; never raise the ceiling above
		# the actual highest solid top of any adjacent terrain column.
		if not touches_water:
			terrain_support_floor_heights.erase(corner)
			terrain_support_ceiling_heights.erase(corner)
			terrain_corner_heights.erase(corner)
			return false
		support_floor = minf(2.995, support_ceiling)
	elif touches_water:
		support_floor = minf(support_floor, 2.995)
	terrain_support_floor_heights[corner] = support_floor
	terrain_support_ceiling_heights[corner] = support_ceiling
	return true

func _terrain_cell_can_smooth(cell_x: int, cell_z: int) -> bool:
	# All four shared corners must have a non-empty support interval.
	for corner in [
		Vector2i(cell_x, cell_z),
		Vector2i(cell_x + 1, cell_z),
		Vector2i(cell_x, cell_z + 1),
		Vector2i(cell_x + 1, cell_z + 1)
	]:
		if not terrain_corner_heights.has(corner):
			return false
	return true

func _terrain_support_envelope_in_cell(cell_x: int, cell_z: int, u: float, v: float) -> Vector2:
	var c00 := Vector2i(cell_x, cell_z)
	var c10 := Vector2i(cell_x + 1, cell_z)
	var c01 := Vector2i(cell_x, cell_z + 1)
	var c11 := Vector2i(cell_x + 1, cell_z + 1)
	var floor_00 := float(terrain_support_floor_heights.get(c00, MIN_Y))
	var floor_10 := float(terrain_support_floor_heights.get(c10, MIN_Y))
	var floor_01 := float(terrain_support_floor_heights.get(c01, MIN_Y))
	var floor_11 := float(terrain_support_floor_heights.get(c11, MIN_Y))
	var ceil_00 := float(terrain_support_ceiling_heights.get(c00, MIN_Y))
	var ceil_10 := float(terrain_support_ceiling_heights.get(c10, MIN_Y))
	var ceil_01 := float(terrain_support_ceiling_heights.get(c01, MIN_Y))
	var ceil_11 := float(terrain_support_ceiling_heights.get(c11, MIN_Y))
	var support_floor := lerpf(lerpf(floor_00, floor_10, u), lerpf(floor_01, floor_11, u), v)
	var support_ceiling := lerpf(lerpf(ceil_00, ceil_10, u), lerpf(ceil_01, ceil_11, u), v)
	return Vector2(support_floor, support_ceiling)

func _refresh_terrain_corner_height(corner: Vector2i) -> void:
	terrain_surface_sample_cache.clear()
	if not _refresh_terrain_corner_support(corner):
		return
	# Preserve truly level four-cell plateaus exactly. This keeps reserved flat
	# gameplay surfaces (including the spawn landing) stable while the wider
	# kernel blends the surrounding natural slopes.
	var adjacent_columns := [
		corner + Vector2i(-1, -1),
		corner + Vector2i(0, -1),
		corner + Vector2i(-1, 0),
		corner
	]
	var touches_water := false
	# Only the four columns sharing this exact corner can grant the narrow
	# shoreline support tolerance. A broad neighbourhood made inland corners
	# dip below their own voxel support on the side slopes.
	for water_column in adjacent_columns:
		if str(blocks.get(Vector3i(water_column.x, 2, water_column.y), "")) == "water":
			touches_water = true
	# At a river edge, the wet-silt bank is allowed a controlled 5 mm
	# overlap below the adjacent voxel base so the sloped shoreline can meet
	# the level y=3 water sheet without a visible dry lip. The general support
	# envelope remains strict everywhere else; this exception is far below the
	# 0.02 geometry-audit tolerance and is local to the shoreline blend.
	if touches_water and terrain_support_floor_heights.has(corner):
		terrain_support_floor_heights[corner] = minf(float(terrain_support_floor_heights[corner]), 2.995)
	var plateau_height := NAN
	var is_level_plateau := not touches_water
	for column in adjacent_columns:
		if not terrain_surface_heights.has(column):
			is_level_plateau = false
			break
		var column_height := float(terrain_surface_heights[column])
		if is_nan(plateau_height):
			plateau_height = column_height
		elif not is_equal_approx(column_height, plateau_height):
			is_level_plateau = false
			break
	if is_level_plateau:
		terrain_corner_heights[corner] = plateau_height
		return
	var total := 0.0
	var total_weight := 0.0
	# Use a compact 3x3 reconstruction footprint. The former 7x7
	# convolution erased adjacent ridges and turned the playable valley into a
	# broad lawn. Catmull-Rom interpolation already supplies sub-cell continuity;
	# this local filter removes voxel noise without averaging away landforms.
	var kernel := [1.0, 2.0, 1.0]
	for ox in range(-1, 2):
		for oz in range(-1, 2):
			var column := Vector2i(corner.x + ox, corner.y + oz)
			if terrain_surface_heights.has(column):
				var weight: float = kernel[ox + 1] * kernel[oz + 1]
				total += float(terrain_surface_heights[column]) * weight
				total_weight += weight
	if total_weight > 0.0:
		var blended_height := total / total_weight
		# A shared terrain corner may border both high land and a water column.
		# Averaging only the dry samples let the bank mesh rise above the fixed
		# y=3 water plane and overhang the river. Keep every river-edge corner
		# just below the water so the water surface owns the visible boundary.
		if touches_water:
			blended_height = minf(blended_height, 2.995)
		var support := _terrain_support_envelope_in_cell(corner.x, corner.y, 0.0, 0.0)
		blended_height = clampf(blended_height, support.x, support.y)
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

func _catmull_rom_height(a: float, b: float, c: float, d: float, t: float) -> float:
	var t2 := t * t
	var t3 := t2 * t
	return 0.5 * ((2.0 * b) + (-a + c) * t + (2.0 * a - 5.0 * b + 4.0 * c - d) * t2 + (-a + 3.0 * b - 3.0 * c + d) * t3)

func _sample_terrain_surface_height(world_x: float, world_z: float) -> float:
	# River-bank clipping, terrain render and collision repeatedly request the
	# same world-space samples. Cache quantized coordinates so chunk streaming
	# pays for each Catmull-Rom evaluation once, while edits invalidate the cache.
	var cache_key := Vector2i(roundi(world_x * 4096.0), roundi(world_z * 4096.0))
	if terrain_surface_sample_cache.has(cache_key):
		return float(terrain_surface_sample_cache[cache_key])
	var cell_x := floori(world_x)
	var cell_z := floori(world_z)
	var u := clampf(world_x - float(cell_x), 0.0, 1.0)
	var v := clampf(world_z - float(cell_z), 0.0, 1.0)
	var sampled := _sample_terrain_surface_height_in_cell(cell_x, cell_z, u, v)
	if terrain_surface_sample_cache.size() >= 200000:
		terrain_surface_sample_cache.clear()
	terrain_surface_sample_cache[cache_key] = sampled
	return sampled

func _sample_terrain_surface_height_in_cell(cell_x: int, cell_z: int, u: float, v: float) -> float:
	# A cell beside a multi-block cliff has no common support envelope. Keep
	# its real voxel top and let the exposed side wall form the retaining face.
	if not _terrain_cell_can_smooth(cell_x, cell_z):
		return float(terrain_surface_heights.get(Vector2i(cell_x, cell_z), 2.84))
	# Clamp each Catmull-Rom segment to its own central support interval.
	# Clamping to the full 4x4 neighbourhood made adjacent cells use different
	# extrema at their shared edge, producing tiny height discontinuities and
	# dark raster cracks despite identical world-space sample coordinates.
	var rows := PackedFloat32Array()
	rows.resize(4)
	for row in range(4):
		var samples := PackedFloat32Array()
		samples.resize(4)
		for column in range(4):
			var key := Vector2i(cell_x + column - 1, cell_z + row - 1)
			samples[column] = float(terrain_corner_heights.get(key, 2.84))
		var row_value := _catmull_rom_height(samples[0], samples[1], samples[2], samples[3], u)
		rows[row] = clampf(row_value, minf(samples[1], samples[2]), maxf(samples[1], samples[2]))
	var sampled := _catmull_rom_height(rows[0], rows[1], rows[2], rows[3], v)
	var bounded_sample := clampf(sampled, minf(rows[1], rows[2]), maxf(rows[1], rows[2]))
	var support := _terrain_support_envelope_in_cell(cell_x, cell_z, u, v)
	return clampf(bounded_sample, support.x, support.y)

func _terrain_cell_subdivision_count(_cell_x: int, _cell_z: int) -> int:
	# A uniform 2x2 lattice is intentional: it preserves a curved Catmull-Rom
	# terrain profile while guaranteeing identical edge samples for every
	# adjacent cell and chunk. Per-cell adaptive counts caused T-junctions and
	# multiplied chunk build cost without a reliable curvature benefit.
	return 2

func _terrain_side_subdivision_count(_cell_x: int, _cell_z: int) -> int:
	# Retaining faces need a finer edge profile to meet the curved top surface
	# and bridge approaches without a visible or physical lip.
	return 4

func _terrain_surface_normal_at(world_x: float, world_z: float) -> Vector3:
	# Estimate a shared world-space gradient rather than averaging each cell's
	# triangles independently. Adjacent cells now produce the exact same normal
	# at their common edge, removing visible lighting seams without more faces.
	const NORMAL_SAMPLE_STEP := 0.25
	var left_height := _sample_terrain_surface_height(world_x - NORMAL_SAMPLE_STEP, world_z)
	var right_height := _sample_terrain_surface_height(world_x + NORMAL_SAMPLE_STEP, world_z)
	var north_height := _sample_terrain_surface_height(world_x, world_z - NORMAL_SAMPLE_STEP)
	var south_height := _sample_terrain_surface_height(world_x, world_z + NORMAL_SAMPLE_STEP)
	return Vector3(left_height - right_height, 2.0, north_height - south_height).normalized()

func _terrain_top_vertex_color(world_x: float, world_z: float, kind: String, fallback: Color) -> Color:
	if kind != "grass":
		return fallback
	# Evaluate the meadow palette continuously in world space. Per-block colour
	# noise created large square patches that read as cracks/facets from above.
	var broad_biome := 0.5 + 0.5 * sin(world_x * 0.071 + cos(world_z * 0.053) * 1.7)
	var fine_biome := 0.5 + 0.5 * cos((world_x + world_z) * 0.19 + (world_x - world_z) * 0.11)
	var variation := 0.97 + (0.5 + 0.5 * sin(world_x * 0.13 + world_z * 0.09)) * 0.06
	var meadow := Color("#4a8840").lerp(Color("#a0c45a"), clampf(broad_biome * 0.62 + fine_biome * 0.38, 0.0, 1.0))
	return meadow * variation * 1.07

func _append_subdivided_terrain_render_top(
	vertices: PackedVector3Array,
	normals: PackedVector3Array,
	colors: PackedColorArray,
	indices: PackedInt32Array,
	cell_x: int,
	cell_z: int,
	color: Color,
	divisions: int = 4,
	surface_kind: String = ""
) -> void:
	var side := divisions + 1
	var base := vertices.size()
	for sx in range(side):
		for sz in range(side):
			var x := float(cell_x) + float(sx) / float(divisions)
			var z := float(cell_z) + float(sz) / float(divisions)
			vertices.append(Vector3(x, _sample_terrain_surface_height(x, z), z))
			normals.append(_terrain_surface_normal_at(x, z))
			colors.append(_terrain_top_vertex_color(x, z, surface_kind, color))
	for sx in range(divisions):
		for sz in range(divisions):
			var a := sx * side + sz
			var b := sx * side + sz + 1
			var c := (sx + 1) * side + sz + 1
			var d := (sx + 1) * side + sz
			var pa: Vector3 = vertices[base + a]
			var pb: Vector3 = vertices[base + b]
			var pc: Vector3 = vertices[base + c]
			var pd: Vector3 = vertices[base + d]
			var first := -(pc - pa).cross(pb - pa)
			var second := -(pd - pa).cross(pc - pa)
			if first.length_squared() < 0.0001 or second.length_squared() < 0.0001:
				continue
			indices.append_array(PackedInt32Array([base + a, base + c, base + b, base + a, base + d, base + c]))

func _append_subdivided_terrain_collision_top(
	faces: PackedVector3Array,
	cell_x: int,
	cell_z: int,
	divisions: int = 4
) -> void:
	for sx in range(divisions):
		for sz in range(divisions):
			var x0 := float(cell_x) + float(sx) / float(divisions)
			var x1 := float(cell_x) + float(sx + 1) / float(divisions)
			var z0 := float(cell_z) + float(sz) / float(divisions)
			var z1 := float(cell_z) + float(sz + 1) / float(divisions)
			var a := Vector3(x0, _sample_terrain_surface_height(x0, z0), z0)
			var b := Vector3(x0, _sample_terrain_surface_height(x0, z1), z1)
			var c := Vector3(x1, _sample_terrain_surface_height(x1, z1), z1)
			var d := Vector3(x1, _sample_terrain_surface_height(x1, z0), z0)
			faces.append_array(PackedVector3Array([a, c, b, a, d, c]))

func _terrain_side_edge_points(a: Vector3, b: Vector3, c: Vector3, d: Vector3, base_y: float) -> Array:
	# The exposed vertical face perimeter is ordered a-b-c-d. Detect which
	# adjacent pair is its lower edge, then pair it with the corresponding top.
	if absf(a.y - base_y) < 0.01 and absf(b.y - base_y) < 0.01:
		return [a, b, d, c, true]
	return [a, d, b, c, false]

func _append_subdivided_terrain_side_render(
	vertices: PackedVector3Array,
	normals: PackedVector3Array,
	colors: PackedColorArray,
	indices: PackedInt32Array,
	a: Vector3,
	b: Vector3,
	c: Vector3,
	d: Vector3,
	base_y: float,
	color: Color,
	divisions: int
) -> void:
	var edges := _terrain_side_edge_points(a, b, c, d, base_y)
	var bottom_start: Vector3 = edges[0]
	var bottom_end: Vector3 = edges[1]
	var top_start: Vector3 = edges[2]
	var top_end: Vector3 = edges[3]
	for step in range(divisions):
		var t0 := float(step) / float(divisions)
		var t1 := float(step + 1) / float(divisions)
		var bottom0 := bottom_start.lerp(bottom_end, t0)
		var bottom1 := bottom_start.lerp(bottom_end, t1)
		var top0_point := top_start.lerp(top_end, t0)
		var top1_point := top_start.lerp(top_end, t1)
		var top0 := Vector3(top0_point.x, _sample_terrain_surface_height(top0_point.x, top0_point.z), top0_point.z)
		var top1 := Vector3(top1_point.x, _sample_terrain_surface_height(top1_point.x, top1_point.z), top1_point.z)
		var bottom_pair_is_ab := bool(edges[4])
		var first: Vector3
		var second: Vector3
		var segment_vertices: PackedVector3Array
		if bottom_pair_is_ab:
			# -X and +Z faces use [a,c,b] / [a,d,c] winding.
			first = -(top1 - bottom0).cross(bottom1 - bottom0)
			second = -(top0 - bottom0).cross(top1 - bottom0)
			segment_vertices = PackedVector3Array([bottom0, top1, bottom1, bottom0, top0, top1])
		else:
			# +X and -Z faces use the opposite perimeter pairing.
			first = -(top1 - bottom0).cross(top0 - bottom0)
			second = -(bottom1 - bottom0).cross(top1 - bottom0)
			segment_vertices = PackedVector3Array([bottom0, top1, top0, bottom0, bottom1, top1])
		if first.length_squared() < 0.0001 or second.length_squared() < 0.0001:
			continue
		var base := vertices.size()
		vertices.append_array(segment_vertices)
		normals.append_array(PackedVector3Array([first.normalized(), first.normalized(), first.normalized(), second.normalized(), second.normalized(), second.normalized()]))
		colors.append_array(PackedColorArray([color, color, color, color, color, color]))
		indices.append_array(PackedInt32Array([base, base + 1, base + 2, base + 3, base + 4, base + 5]))

func _append_subdivided_terrain_side_collision(
	faces: PackedVector3Array,
	a: Vector3,
	b: Vector3,
	c: Vector3,
	d: Vector3,
	base_y: float,
	divisions: int
) -> void:
	var edges := _terrain_side_edge_points(a, b, c, d, base_y)
	var bottom_start: Vector3 = edges[0]
	var bottom_end: Vector3 = edges[1]
	var top_start: Vector3 = edges[2]
	var top_end: Vector3 = edges[3]
	for step in range(divisions):
		var t0 := float(step) / float(divisions)
		var t1 := float(step + 1) / float(divisions)
		var bottom0 := bottom_start.lerp(bottom_end, t0)
		var bottom1 := bottom_start.lerp(bottom_end, t1)
		var top0_point := top_start.lerp(top_end, t0)
		var top1_point := top_start.lerp(top_end, t1)
		var top0 := Vector3(top0_point.x, _sample_terrain_surface_height(top0_point.x, top0_point.z), top0_point.z)
		var top1 := Vector3(top1_point.x, _sample_terrain_surface_height(top1_point.x, top1_point.z), top1_point.z)
		if bool(edges[4]):
			faces.append_array(PackedVector3Array([bottom0, top1, bottom1, bottom0, top0, top1]))
		else:
			faces.append_array(PackedVector3Array([bottom0, top1, top0, bottom0, bottom1, top1]))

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
	# River bank vertices sample the same curved surface used by terrain render
	# and collision. This prevents a secondary planar approximation at shores.
	return _sample_terrain_surface_height(world_x, world_z)

func _new_owned_surface_group() -> Dictionary:
	# Each material batch owns its buffers. Never alias a shoreline group to a
	# voxel-material dictionary: the two generators have different geometry
	# scales and different triangle validity contracts.
	return {
		"vertices": PackedVector3Array(),
		"normals": PackedVector3Array(),
		"colors": PackedColorArray(),
		"indices": PackedInt32Array()
	}

func _get_or_create_owned_surface_group(groups: Dictionary, group_name: String) -> Dictionary:
	if not groups.has(group_name):
		groups[group_name] = _new_owned_surface_group()
	return groups[group_name]

func _append_generated_surface_group(groups: Dictionary, kind: String, source: Dictionary) -> void:
	var source_vertices: PackedVector3Array = source.get("vertices", PackedVector3Array())
	var source_normals: PackedVector3Array = source.get("normals", PackedVector3Array())
	var source_colors: PackedColorArray = source.get("colors", PackedColorArray())
	var source_indices: PackedInt32Array = source.get("indices", PackedInt32Array())
	if source_indices.is_empty():
		return
	var group: Dictionary = _get_or_create_owned_surface_group(groups, kind)
	var vertices: PackedVector3Array = group["vertices"]
	var normals: PackedVector3Array = group["normals"]
	var colors: PackedColorArray = group["colors"]
	var indices: PackedInt32Array = group["indices"]
	var base := vertices.size()
	vertices.append_array(source_vertices)
	normals.append_array(source_normals)
	colors.append_array(source_colors)
	for index in source_indices:
		indices.append(base + int(index))
	group["vertices"] = vertices
	group["normals"] = normals
	group["colors"] = colors
	group["indices"] = indices
	groups[kind] = group

func _append_exposed_render_faces(groups: Dictionary, pos: Vector3i, kind: String, chunk_min_x: int = -2147483648, chunk_max_x: int = 2147483647) -> void:
	var group: Dictionary = _get_or_create_owned_surface_group(groups, kind)
	var vertices: PackedVector3Array = group["vertices"]
	var normals: PackedVector3Array = group["normals"]
	var colors: PackedColorArray = group["colors"]
	var indices: PackedInt32Array = group["indices"]
	var x := float(pos.x)
	var y := float(pos.y)
	var z := float(pos.z)
	if kind == "water":
		return
	var terrain_column := Vector2i(pos.x, pos.z)
	var smooth_surface := kind in TERRAIN_SURFACE_KINDS and terrain_surface_heights.has(terrain_column) and is_equal_approx(float(terrain_surface_heights[terrain_column]), y + 1.0) and _terrain_cell_can_smooth(pos.x, pos.z)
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
		var visible := not neighbor_exists
		if not visible:
			continue
		var a: Vector3 = face[1]
		var b: Vector3 = face[2]
		var c: Vector3 = face[3]
		var d: Vector3 = face[4]
		var normal: Vector3 = face[5]
		# The old voxel retaining walls are not part of the river surface.
		# Suppress any vertical terrain face intersecting the analytic water/bank
		# envelope; the global ribbon is the only visible shoreline transition.
		if kind in TERRAIN_SURFACE_KINDS and absf(normal.y) < 0.5 and not _river_face_is_outside_bank(a, b, c, d):
			continue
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
		var fine_biome := 0.5 + 0.5 * cos(float(pos.x + pos.z) * 0.19 + float(pos.x - pos.z) * 0.11)
		var variation := 0.94 + (noise_value * 0.5 + 0.5) * 0.10
		var tint := Color(variation, variation, variation, 1.0)
		match kind:
			"grass":
				if normal.y > 0.5:
					var meadow := Color("#4a8840").lerp(Color("#a0c45a"), broad_biome * 0.62 + fine_biome * 0.38)
					tint = meadow * variation * 1.07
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
				tint = Color("#39763b").lerp(Color("#91bb50"), broad_biome * 0.62 + fine_biome * 0.38) * variation * 1.04
		if normal.y > 0.5:
			tint = tint.lightened(0.035)
		elif absf(normal.y) < 0.5:
			tint = tint.darkened(0.045)
		var color_a := tint
		var color_b := tint
		var color_c := tint
		var color_d := tint
		var target_group_name := kind
		var target_vertices: PackedVector3Array = vertices
		var target_normals: PackedVector3Array = normals
		var target_colors: PackedColorArray = colors
		var target_indices: PackedInt32Array = indices
		var output_group: Dictionary = {}
		var base_index := target_vertices.size()
		if smooth_surface and normal.y > 0.5 and kind in TERRAIN_SURFACE_KINDS:
			# Adaptive Catmull-Rom tessellation concentrates triangles on curved
			# slopes; matching collision uses the same subdivision policy/sampler.
			_append_subdivided_terrain_render_top(target_vertices, target_normals, target_colors, target_indices, pos.x, pos.z, tint, _terrain_cell_subdivision_count(pos.x, pos.z), kind)
		elif smooth_surface and absf(normal.y) < 0.5:
			# Subdivide exposed retaining faces along the same curved top edge as
			# the terrain mesh; an unsplit vertical quad leaves visible dark cracks.
			_append_subdivided_terrain_side_render(target_vertices, target_normals, target_colors, target_indices, a, b, c, d, y, tint, _terrain_side_subdivision_count(pos.x, pos.z))
		elif smoothed_face:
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
		# Terrain vertex colours carry the biome hue, while per-material neutral
		# multipliers keep midday grass natural, foliage readable, and exposed
		# soil/stone distinct. Water and the unshaded shoreline retain full colour.
		match kind:
			"grass":
				surface_material.albedo_color = Color(0.46, 0.46, 0.46)
			"leaves":
				surface_material.albedo_color = Color(0.56, 0.56, 0.56)
			"dirt", "stone", "rock", "gravel":
				surface_material.albedo_color = Color(0.58, 0.58, 0.58)
			"water", "wet_silt":
				surface_material.albedo_color = Color.WHITE
		if kind == "sand":
			surface_material.albedo_color = Color("#c6b997")
		elif kind == "wet_silt":
			# The bank ribbon shares the outward-facing winding contract. Keep
			# back-face culling and unshaded colour so the narrow shoreline stays
			# crisp without doubling raster work.
			surface_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			surface_material.cull_mode = BaseMaterial3D.CULL_BACK
			surface_material.roughness = 1.0
			print("RIVER_BANK_MESH_PASS chunk=", parent.name, " vertices=", vertices.size(), " triangles=", indices.size() / 3, " back_face_culling=true")
		instance.material_override = surface_material
		instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		parent.add_child(instance)

func _river_face_is_outside_bank(a: Vector3, b: Vector3, c: Vector3, d: Vector3) -> bool:
	# Collision and rendering query the same exposed terrain face in sequence.
	# Classify it once; five trigonometric signed-distance samples per duplicate
	# query added measurable CPU cost on river-adjacent chunks.
	var centre := (a + b + c + d) * 0.25
	var face_axis := 0
	if is_equal_approx(a.x, b.x) and is_equal_approx(a.x, c.x):
		face_axis = 1
	elif is_equal_approx(a.z, b.z) and is_equal_approx(a.z, c.z):
		face_axis = 2
	var cache_key := Vector4i(
		roundi(centre.x * 2.0),
		roundi(centre.y * 2.0),
		roundi(centre.z * 2.0),
		face_axis
	)
	if river_face_visibility_cache.has(cache_key):
		return bool(river_face_visibility_cache[cache_key])
	# Sample every corner and the face centre. A voxel wall is removed as a
	# whole whenever any part enters the global water/bank field; the continuous
	# wet-silt ribbon owns that shoreline transition.
	var samples: Array[Vector3] = [a, b, c, d, (a + c) * 0.5]
	var outside_bank := true
	for point in samples:
		if RiverGeometrySource.signed_distance_to_water_union(point.x, point.z, float(WORLD_RADIUS)) <= RiverGeometrySource.BANK_WIDTH + 0.05:
			outside_bank = false
			break
	if river_face_visibility_cache.size() >= 32768:
		river_face_visibility_cache.clear()
	river_face_visibility_cache[cache_key] = outside_bank
	return outside_bank

func _append_exposed_collision_faces(faces: PackedVector3Array, pos: Vector3i) -> int:
	var x := float(pos.x)
	var y := float(pos.y)
	var z := float(pos.z)
	var count := 0
	var kind := str(blocks.get(pos, ""))
	var terrain_column := Vector2i(pos.x, pos.z)
	var smooth_surface := kind in TERRAIN_SURFACE_KINDS and terrain_surface_heights.has(terrain_column) and is_equal_approx(float(terrain_surface_heights[terrain_column]), y + 1.0) and _terrain_cell_can_smooth(pos.x, pos.z)

	# Cell side faces are not allowed to recreate the old voxel shoreline wall.
	# Only retain vertical terrain collision outside the global water/bank field.
	if not blocks.has(pos + Vector3i(1, 0, 0)) and _river_face_is_outside_bank(Vector3(x + 1, y, z), Vector3(x + 1, y + 1, z), Vector3(x + 1, y + 1, z + 1), Vector3(x + 1, y, z + 1)):
		_append_surface_aware_collision_quad(faces, Vector3(x + 1, y, z), Vector3(x + 1, y + 1, z), Vector3(x + 1, y + 1, z + 1), Vector3(x + 1, y, z + 1), smooth_surface, y, pos.x, pos.z)
		count += 1
	if not blocks.has(pos + Vector3i(-1, 0, 0)) and _river_face_is_outside_bank(Vector3(x, y, z), Vector3(x, y, z + 1), Vector3(x, y + 1, z + 1), Vector3(x, y + 1, z)):
		_append_surface_aware_collision_quad(faces, Vector3(x, y, z), Vector3(x, y, z + 1), Vector3(x, y + 1, z + 1), Vector3(x, y + 1, z), smooth_surface, y, pos.x, pos.z)
		count += 1
	# Preserve horizontal ground collision and the river floor. The continuous
	# bank triangles are appended from the same indexed payload as the renderer.
	if not blocks.has(pos + Vector3i(0, 1, 0)) or str(blocks.get(pos + Vector3i(0, 1, 0), "")) == "water":
		if smooth_surface:
			_append_subdivided_terrain_collision_top(faces, pos.x, pos.z, _terrain_cell_subdivision_count(pos.x, pos.z))
		else:
			_append_surface_aware_collision_quad(faces, Vector3(x, y + 1, z), Vector3(x, y + 1, z + 1), Vector3(x + 1, y + 1, z + 1), Vector3(x + 1, y + 1, z), false, y)
		count += 1
	if not blocks.has(pos + Vector3i(0, -1, 0)) or str(blocks.get(pos + Vector3i(0, -1, 0), "")) == "water":
		_append_surface_aware_collision_quad(faces, Vector3(x, y, z), Vector3(x + 1, y, z), Vector3(x + 1, y, z + 1), Vector3(x, y, z + 1), smooth_surface, y)
		count += 1
	if not blocks.has(pos + Vector3i(0, 0, 1)) and _river_face_is_outside_bank(Vector3(x, y, z + 1), Vector3(x + 1, y, z + 1), Vector3(x + 1, y + 1, z + 1), Vector3(x, y + 1, z + 1)):
		_append_surface_aware_collision_quad(faces, Vector3(x, y, z + 1), Vector3(x + 1, y, z + 1), Vector3(x + 1, y + 1, z + 1), Vector3(x, y + 1, z + 1), smooth_surface, y, pos.x, pos.z)
		count += 1
	if not blocks.has(pos + Vector3i(0, 0, -1)) and _river_face_is_outside_bank(Vector3(x, y, z), Vector3(x, y + 1, z), Vector3(x + 1, y + 1, z), Vector3(x + 1, y, z)):
		_append_surface_aware_collision_quad(faces, Vector3(x, y, z), Vector3(x, y + 1, z), Vector3(x + 1, y + 1, z), Vector3(x + 1, y, z), smooth_surface, y, pos.x, pos.z)
		count += 1
	return count

func _append_surface_aware_collision_quad(faces: PackedVector3Array, a: Vector3, b: Vector3, c: Vector3, d: Vector3, smooth_surface: bool, base_y: float, terrain_cell_x: int = -2147483648, terrain_cell_z: int = -2147483648) -> void:
	if smooth_surface:
		var face_normal := (b - a).cross(c - a).normalized()
		if absf(face_normal.y) < 0.5:
			var cell_x := terrain_cell_x if terrain_cell_x != -2147483648 else floori(minf(a.x, minf(b.x, minf(c.x, d.x))))
			var cell_z := terrain_cell_z if terrain_cell_z != -2147483648 else floori(minf(a.z, minf(b.z, minf(c.z, d.z))))
			_append_subdivided_terrain_side_collision(faces, a, b, c, d, base_y, _terrain_side_subdivision_count(cell_x, cell_z))
			return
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

func _is_save_coordinate(value: Variant) -> bool:
	if typeof(value) == TYPE_INT:
		return true
	if typeof(value) != TYPE_FLOAT:
		return false
	var number := float(value)
	return is_finite(number) and floorf(number) == number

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
	var entries: Variant = parsed.get("blocks", null)
	if typeof(entries) != TYPE_ARRAY or entries.size() < minimum_blocks:
		return false
	var seen_positions: Dictionary = {}
	for entry in entries:
		var x: Variant
		var y: Variant
		var z: Variant
		var kind: Variant
		if typeof(entry) == TYPE_ARRAY:
			if entry.size() != 4:
				return false
			x = entry[0]
			y = entry[1]
			z = entry[2]
			kind = entry[3]
		elif typeof(entry) == TYPE_DICTIONARY:
			if not entry.has("x") or not entry.has("y") or not entry.has("z") or not entry.has("kind"):
				return false
			x = entry["x"]
			y = entry["y"]
			z = entry["z"]
			kind = entry["kind"]
		else:
			return false
		if not _is_save_coordinate(x) or not _is_save_coordinate(y) or not _is_save_coordinate(z):
			return false
		if typeof(kind) != TYPE_STRING or str(kind).is_empty():
			return false
		var position_key := "%d:%d:%d" % [int(x), int(y), int(z)]
		if seen_positions.has(position_key):
			return false
		seen_positions[position_key] = true
	return seen_positions.size() >= minimum_blocks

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
		# Reject the entire candidate before mutating live world or inventory.
		# Partial block arrays must never be combined with a different inventory
		# snapshot or silently accepted after malformed entries are skipped.
		if not _is_valid_save_candidate(candidate):
			push_warning("Blockraft: save candidate failed full block/inventory validation: " + candidate)
			continue
		var entries: Array = parsed.get("blocks", [])
		var restored: Dictionary = {}
		for entry in entries:
			if typeof(entry) == TYPE_ARRAY:
				restored[Vector3i(int(entry[0]), int(entry[1]), int(entry[2]))] = str(entry[3])
			else:
				restored[Vector3i(int(entry["x"]), int(entry["y"]), int(entry["z"]))] = str(entry["kind"])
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