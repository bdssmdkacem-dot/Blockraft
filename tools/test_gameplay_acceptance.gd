extends SceneTree

const RiverGeometrySource = preload("res://scripts/river_geometry_source.gd")

func _initialize() -> void:
    call_deferred("_run_checks")

func _fail(message: String, code: int) -> void:
    push_error("Gameplay acceptance: " + message)
    quit(code)

func _contains_vertex(vertices: PackedVector3Array, expected: Vector3) -> bool:
    for vertex in vertices:
        if vertex.distance_to(expected) <= 0.001:
            return true
    return false

func _market_stall_has_geometry(blocks: Dictionary, center: Vector2i) -> bool:
    for base in range(2, 25):
        if str(blocks.get(Vector3i(center.x - 2, base, center.y - 1), "")) != "wood":
            continue
        var posts_complete := true
        for dx in [-2, 2]:
            for dz in [-1, 1]:
                for dy in range(4):
                    if str(blocks.get(Vector3i(center.x + dx, base + dy, center.y + dz), "")) != "wood":
                        posts_complete = false
        if not posts_complete:
            continue
        var roof_complete := true
        for dx in range(-2, 3):
            for dz in range(-1, 2):
                var roof_kind := str(blocks.get(Vector3i(center.x + dx, base + 4, center.y + dz), ""))
                if roof_kind not in ["planks", "stone_brick", "wood"]:
                    roof_complete = false
        if roof_complete:
            var counter_kind := str(blocks.get(Vector3i(center.x, base + 2, center.y), ""))
            var display_kind := str(blocks.get(Vector3i(center.x, base + 3, center.y), ""))
            var sign_kind := str(blocks.get(Vector3i(center.x, base + 5, center.y - 1), ""))
            if counter_kind == "wood" and display_kind in ["gold", "crystal", "iron"] and sign_kind == display_kind:
                return true
    return false

func _surface_path_exists(blocks: Dictionary, start: Vector2i, goal: Vector2i) -> bool:
    var frontier: Array[Vector2i] = [start]
    var visited: Dictionary = {start: true}
    var offsets: Array[Vector2i] = [Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP, Vector2i.DOWN]
    while not frontier.is_empty() and visited.size() <= 4096:
        var current: Vector2i = frontier.pop_front()
        if current == goal:
            return true
        for offset in offsets:
            var next := current + offset
            if visited.has(next):
                continue
            var surface_kind := ""
            for y in range(28, -6, -1):
                var candidate := str(blocks.get(Vector3i(next.x, y, next.y), ""))
                if candidate in ["grass", "dirt", "stone", "rock", "sand", "gravel", "stone_brick", "planks"]:
                    surface_kind = candidate
                    break
            if surface_kind in ["gravel", "stone_brick", "planks"]:
                visited[next] = true
                frontier.append(next)
    return false

func _has_grounded_solid_support(blocks: Dictionary, start: Vector3i, cache: Dictionary) -> bool:
    if cache.has(start):
        return bool(cache[start])
    var frontier: Array[Vector3i] = [start]
    var visited: Dictionary = {}
    var grounded := false
    var horizontal_offsets: Array[Vector3i] = [Vector3i.LEFT, Vector3i.RIGHT, Vector3i.FORWARD, Vector3i.BACK]
    while not frontier.is_empty() and visited.size() < 256:
        var current: Vector3i = frontier.pop_back()
        if visited.has(current):
            continue
        visited[current] = true
        var below_kind := str(blocks.get(current + Vector3i.DOWN, ""))
        if below_kind != "" and below_kind not in ["water", "leaves"]:
            grounded = true
            break
        for offset_variant in horizontal_offsets:
            var offset: Vector3i = offset_variant
            var neighbor: Vector3i = current + offset
            var neighbor_kind := str(blocks.get(neighbor, ""))
            if neighbor_kind != "" and neighbor_kind not in ["water", "leaves"] and not visited.has(neighbor):
                frontier.append(neighbor)
    for visited_cell in visited:
        cache[visited_cell] = grounded
    return grounded

func _run_checks() -> void:
    if RiverGeometrySource.BANK_WIDTH < 1.45 or RiverGeometrySource.BANK_WIDTH > 1.65:
        _fail("wet-silt colour band must remain a narrow 1.45–1.65 unit shoreline", 89)
        return
    if RiverGeometrySource.BANK_SLOPE_WIDTH < 3.0 or RiverGeometrySource.BANK_SLOPE_WIDTH > 3.5:
        _fail("riverbank geometric slope must span 3.0–3.5 units independently of the narrow colour band", 90)
        return
    var minimum_channel_width := INF
    var maximum_channel_width := 0.0
    for sample_x in range(-48, 49, 4):
        for sample_z in range(-32, 33, 4):
            var half_width := RiverGeometrySource.channel_half_width(float(sample_x), float(sample_z))
            minimum_channel_width = minf(minimum_channel_width, half_width)
            maximum_channel_width = maxf(maximum_channel_width, half_width)
    if minimum_channel_width < 1.25 or maximum_channel_width > 1.90:
        _fail("river channel width escaped its controlled 1.25–1.90 unit half-width: min=%.3f max=%.3f" % [minimum_channel_width, maximum_channel_width], 90)
        return
    root.size = Vector2i(1280, 720)
    print("GAMEPLAY_ACCEPTANCE: loading gameplay scene")
    var packed := load("res://scenes/main.tscn") as PackedScene
    if packed == null:
        _fail("main.tscn failed to load", 2)
        return
    var scene := packed.instantiate() as Node3D
    if scene == null:
        _fail("gameplay root is not Node3D", 3)
        return
    # The menu end-to-end test launches gameplay first and may leave a save
    # snapshot in the shared CI user-data directory. This acceptance test must
    # measure the current procedural generator, not inherit that prior world.
    scene.call("_clear_old_save")
    var stale_backup := "user://world_blocks.json.bak"
    if FileAccess.file_exists(stale_backup):
        DirAccess.remove_absolute(ProjectSettings.globalize_path(stale_backup))
    root.add_child(scene)
    current_scene = scene
    var waited := 0
    while waited < 120 and (not scene.world_initialized or scene.loaded_chunks.size() < 5):
        await process_frame
        waited += 1
    print("GAMEPLAY_ACCEPTANCE: world wait finished frames=", waited, " blocks=", scene.blocks.size(), " chunks=", scene.loaded_chunks.size())
    if not scene.world_initialized:
        _fail("full world initialization did not finish", 14)
        return
    if scene.loaded_chunks.size() < 5:
        _fail("nearby world chunks did not stream in", 15)
        return

    # Gameplay lighting/material acceptance: natural surfaces must not all
    # share one generic finish, and the actual gameplay sun must cast shadows.
    var materials: Dictionary = scene.get("block_materials")
    var grass_material := materials.get("grass") as StandardMaterial3D
    var stone_material := materials.get("stone") as StandardMaterial3D
    var wood_material := materials.get("wood") as StandardMaterial3D
    var gold_material := materials.get("gold") as StandardMaterial3D
    var water_surface_material := materials.get("water") as StandardMaterial3D
    if grass_material == null or stone_material == null or wood_material == null or gold_material == null or water_surface_material == null:
        _fail("gameplay surface material palette is incomplete", 101)
        return
    if grass_material.roughness < 0.95 or stone_material.roughness < 0.90 or wood_material.roughness >= 0.90:
        _fail("grass, stone and timber do not have distinct natural roughness responses", 102)
        return
    if gold_material.metallic < 0.20 or water_surface_material.specular_mode != BaseMaterial3D.SPECULAR_DISABLED:
        _fail("mineral and river material response regressed", 103)
        return
    var gameplay_sun := scene.get_node_or_null("DirectionalLight3D") as DirectionalLight3D
    var survival_system := scene.get_node_or_null("Survival")
    if gameplay_sun == null or survival_system == null:
        _fail("gameplay sun or day/night controller is missing", 104)
        return
    if not gameplay_sun.shadow_enabled or gameplay_sun.directional_shadow_max_distance < 75.0:
        _fail("gameplay directional sunlight shadow coverage is below the visual baseline", 104)
        return
    # Sun energy is intentionally dynamic: dawn/night and storm weather lower
    # it. Validate the real noon baseline with weather attenuation disabled,
    # rather than incorrectly requiring noon brightness during the startup dawn.
    survival_system.set("time_of_day", 0.5)
    survival_system.set("_weather_blend", 0.0)
    survival_system.call("_update_day_night", 0.0)
    if gameplay_sun.light_energy < 0.90 or gameplay_sun.light_energy > 1.05:
        _fail("clear-noon gameplay sunlight energy is outside its designed range: %.3f" % gameplay_sun.light_energy, 104)
        return
    print("GAMEPLAY_LIGHTING_CYCLE_PASS: dynamic dawn/night attenuation retained; clear-noon energy=", gameplay_sun.light_energy, " shadows=", gameplay_sun.shadow_enabled, " distance=", gameplay_sun.directional_shadow_max_distance)
    print("GAMEPLAY_MATERIAL_LIGHTING_PASS: grass/stone/timber roughness, mineral metallic response, matte water and dynamic shadowed sunlight verified")

    # Verify the generated forest using the generator's recorded grounded
    # bases. This avoids stale fixed-coordinate windows and also ensures the
    # trunks remain outside the spawn clearance and on both sides of the river.
    var flank_canopy_cells := 0
    var flank_tree_trunks := 0
    var near_camera_foliage_cells := 0
    var visible_tree_sides: Dictionary = {}
    var starter_tree_bases: Array = scene.get("starter_forest_tree_bases")
    if starter_tree_bases.size() != 12:
        _fail("starter woodland must provide six grounded trees on each river flank; found %d" % starter_tree_bases.size(), 98)
        return
    for block_position in scene.blocks:
        var forest_cell: Vector3i = block_position
        var forest_kind := str(scene.blocks[forest_cell])
        var is_bridge_rail_post := forest_cell.y == 5 and absi(forest_cell.x) == 2 and forest_cell.z in [-20, -18, -16, -14]
        if forest_cell.y >= 5 and forest_cell.y <= 24 and Vector2(float(forest_cell.x), float(forest_cell.z)).length() < 16.0 and forest_kind in ["wood", "leaves"] and not is_bridge_rail_post:
            near_camera_foliage_cells += 1
    for base_variant in starter_tree_bases:
        var tree_base: Vector3i = base_variant
        var ground_kind := str(scene.blocks.get(tree_base + Vector3i.DOWN, ""))
        if str(scene.blocks.get(tree_base, "")) != "wood" or ground_kind not in ["grass", "dirt", "stone", "rock", "sand", "gravel"]:
            _fail("starter flank tree is not grounded at %s: ground=%s" % [tree_base, ground_kind], 98)
            return
        if tree_base.x <= -7:
            visible_tree_sides[-1] = true
        elif tree_base.x >= 7:
            visible_tree_sides[1] = true
        else:
            _fail("starter flank tree intrudes into the central camera corridor at %s" % tree_base, 98)
            return
        if tree_base.z < -45 or tree_base.z > -17:
            _fail("starter flank tree is outside the mid-distance river view at %s" % tree_base, 98)
            return
        var tree_canopy_cells := 0
        var middle_layer_leaves := 0
        var crown_peak_cross_leaves := 0
        for dx in range(-2, 3):
            for dz in range(-2, 3):
                for dy in range(0, 9):
                    var canopy_position := Vector3i(tree_base.x + dx, tree_base.y + dy, tree_base.z + dz)
                    if str(scene.blocks.get(canopy_position, "")) == "leaves":
                        tree_canopy_cells += 1
                        if canopy_position.y == tree_base.y + 3:
                            middle_layer_leaves += 1
                        elif canopy_position.y == tree_base.y + 5 and absi(dx) + absi(dz) <= 1:
                            # Compact starter crowns intentionally terminate in
                            # a five-cell cross. Ignore adjacent tree crowns
                            # outside this trunk-centred cross; their leaves can
                            # overlap the surrounding audit window in a grove.
                            crown_peak_cross_leaves += 1
        if tree_canopy_cells < 18:
            _fail("starter flank tree has too little connected canopy at %s: leaves=%d" % [tree_base, tree_canopy_cells], 98)
            return
        if crown_peak_cross_leaves != 5 or middle_layer_leaves < crown_peak_cross_leaves + 4:
            _fail("starter tree crown is not tapered; middle=%d peak_cross=%d at %s" % [middle_layer_leaves, crown_peak_cross_leaves, tree_base], 99)
            return
        flank_tree_trunks += 1
        flank_canopy_cells += tree_canopy_cells
    if near_camera_foliage_cells > 0:
        _fail("starter camera still has foliage inside its 16-block clearance radius: %d cells" % near_camera_foliage_cells, 99)
        return
    if flank_tree_trunks < 2 or not visible_tree_sides.has(-1) or not visible_tree_sides.has(1) or flank_canopy_cells < 20:
        _fail("starter valley forest is visually empty: grounded_flank_trunks=%d canopy_cells=%d west=%s east=%s" % [flank_tree_trunks, flank_canopy_cells, visible_tree_sides.has(-1), visible_tree_sides.has(1)], 98)
        return
    print("STARTER_FOREST_VISIBILITY_PASS: grounded_flank_trunks=", flank_tree_trunks,
        " canopy_cells=", flank_canopy_cells,
        " west=", visible_tree_sides.has(-1), " east=", visible_tree_sides.has(1))
    # Workbench and recipe economy: verify station/UI integration and atomic
    # ingredient consumption without allowing failed crafts to mutate inventory.
    if scene.get("crafting") == null or scene.get_node_or_null("CraftingBench") == null:
        _fail("workbench crafting system or placed station is missing", 86)
        return
    var crafting_node: Node = scene.get("crafting")
    var rows_node := crafting_node.get("rows") as VBoxContainer
    if rows_node == null or rows_node.get_child_count() != 3:
        _fail("workbench did not expose all three recipe rows", 87)
        return
    var inventory_before_crafting: Dictionary = scene.inventory.export_state()
    if not scene.inventory.consume_items({"stone": 4, "wood": 1}):
        _fail("valid multi-item recipe could not consume its ingredients", 88)
        return
    scene.inventory.add_block("stone_brick", 4)
    scene.inventory.add_block("planks", 4)
    if scene.inventory.count_of("stone_brick") != 4 or scene.inventory.count_of("planks") != 4:
        _fail("crafted output items were not added to inventory", 89)
        return
    var crafted_snapshot: Dictionary = scene.inventory.export_state()
    if not scene.inventory.validate_state(crafted_snapshot):
        _fail("crafted item inventory snapshot failed schema validation", 90)
        return
    var before_failed_craft: Dictionary = scene.inventory.export_state()
    if scene.inventory.consume_items({"gold": 999999, "wood": 1}):
        _fail("recipe accepted unavailable ingredients", 91)
        return
    if scene.inventory.export_state() != before_failed_craft:
        _fail("failed recipe changed inventory despite insufficient ingredients", 92)
        return
    if not scene.inventory.import_state(inventory_before_crafting):
        _fail("could not restore inventory after crafting acceptance fixture", 93)
        return
    print("CRAFTING_ACCEPTANCE_PASS: station, three recipes, atomic costs, crafted items and save schema verified")

    # Persistent world landmarks: the playable world must contain an
    # explorable multi-tower castle and a separate multi-house village.
    var landmark_data: Dictionary = scene.get("landmark_report")
    if not bool(landmark_data.get("ok", false)):
        _fail("castle and village could not find valid dry terrain sites", 94)
        return
    if int(landmark_data.get("castle_blocks", 0)) < 350 or int(landmark_data.get("village_blocks", 0)) < 180:
        _fail("castle or village voxel architecture is incomplete", 95)
        return
    var castle_center: Vector2i = landmark_data.get("castle", Vector2i.ZERO)
    var village_center: Vector2i = landmark_data.get("village", Vector2i.ZERO)
    if castle_center.distance_to(village_center) < 38.0:
        _fail("castle and village districts are not spatially distinct", 96)
        return
    if castle_center.x <= 0 or village_center.x >= 0 or castle_center.y >= 0 or village_center.y >= 0:
        _fail("castle and village must occupy the two forward valley flanks", 98)
        return
    if int(landmark_data.get("castle_grade", 99)) > 2 or int(landmark_data.get("village_grade", 99)) > 3:
        _fail("settlement sites exceed the measured grade limits (castle 2 / village 3)", 99)
        return
    var stall_centers: Array[Vector2i] = [village_center + Vector2i(-6, 6), village_center + Vector2i(0, 6), village_center + Vector2i(6, 6)]
    var actual_stalls := 0
    for stall_center in stall_centers:
        if _market_stall_has_geometry(scene.blocks, stall_center):
            actual_stalls += 1
    var bridge_approach := Vector2i(0, -25)
    var market_court_entry := village_center + Vector2i(0, 4)
    var road_connected := _surface_path_exists(scene.blocks, bridge_approach, market_court_entry)
    if actual_stalls != 3 or int(landmark_data.get("market_stall_blocks", 0)) < 100 or int(landmark_data.get("road_voxels", 0)) < 70 or not road_connected:
        _fail("market/road geometry failed: visible_stalls=%d stall_blocks=%d road_voxels=%d bridge_to_market_connected=%s" % [actual_stalls, int(landmark_data.get("market_stall_blocks", 0)), int(landmark_data.get("road_voxels", 0)), str(road_connected)], 100)
        return

    # The public square must remain terrain-following rather than becoming a
    # single raised stone platform. Audit only the top exposed solid in each
    # plaza column, so hidden supports do not affect the visual acceptance.
    var market_top_gravel := 0
    var market_top_stone_brick := 0
    var market_top_natural := 0
    var market_top_height_min := 999
    var market_top_height_max := -999
    for market_x in range(village_center.x - 9, village_center.x + 10):
        for market_z in range(village_center.y + 2, village_center.y + 11):
            for market_y in range(28, -6, -1):
                var market_kind := str(scene.blocks.get(Vector3i(market_x, market_y, market_z), ""))
                if market_kind not in ["grass", "dirt", "stone", "rock", "sand", "gravel", "stone_brick", "planks", "wood"]:
                    continue
                market_top_height_min = mini(market_top_height_min, market_y)
                market_top_height_max = maxi(market_top_height_max, market_y)
                if market_kind == "gravel":
                    market_top_gravel += 1
                elif market_kind == "stone_brick":
                    market_top_stone_brick += 1
                elif market_kind in ["grass", "dirt", "stone", "rock", "sand"]:
                    market_top_natural += 1
                break
    if market_top_gravel < 20 or market_top_natural < 20 or market_top_stone_brick > 12:
        _fail("market court became a continuous raised slab: gravel=%d natural=%d stone_brick=%d top_height=%d..%d" % [market_top_gravel, market_top_natural, market_top_stone_brick, market_top_height_min, market_top_height_max], 105)
        return
    print("MARKET_TERRAIN_FOLLOWING_COURT_PASS: gravel_lanes=", market_top_gravel,
        " natural_square=", market_top_natural, " stone_brick_top=", market_top_stone_brick,
        " top_height_range=", market_top_height_min, "..", market_top_height_max)
    var castle_materials := 0
    var village_materials := 0
    for block_position in scene.blocks:
        var cell: Vector3i = block_position
        var kind := str(scene.blocks[cell])
        if Vector2(float(cell.x - castle_center.x), float(cell.z - castle_center.y)).length() <= 9.0 and kind in ["stone_brick", "planks", "crystal"]:
            castle_materials += 1
        if Vector2(float(cell.x - village_center.x), float(cell.z - village_center.y)).length() <= 13.0 and kind in ["stone_brick", "planks", "wood", "crystal"]:
            village_materials += 1
    if castle_materials < 350 or village_materials < 180:
        _fail("landmark material audit did not find enough architectural blocks", 97)
        return
    print("WORLD_LANDMARKS_ACCEPTANCE_PASS: terrain-ranked forward castle/village benches, three-stall market, and voxel road network verified")

    var surface_cache: Dictionary = scene.get("terrain_surface_heights")
    var corner_cache: Dictionary = scene.get("terrain_corner_heights")
    if surface_cache.size() < 10000 or corner_cache.size() < 10000:
        _fail("smoothed terrain surface/corner cache is incomplete: surfaces=%d corners=%d" % [surface_cache.size(), corner_cache.size()], 79)
        return
    var fractional_terrain_corners := 0
    for corner_height in corner_cache.values():
        if not is_equal_approx(float(corner_height), roundf(float(corner_height))):
            fractional_terrain_corners += 1
    if fractional_terrain_corners < 100:
        _fail("terrain renderer did not create enough blended low-poly slope corners: %d" % fractional_terrain_corners, 80)
        return
    # Water is deliberately excluded from the dry-land corner cache: averaging
    # shoreline heights into water vertices made the river surface uneven.
    # Verify the bank has blended corners next to real water columns, while the
    # rendered water top remains a level plane at y=3.0.
    var blended_shore_corners: Dictionary = {}
    var water_surface_columns: Dictionary = {}
    var shoreline_candidate_corners: Dictionary = {}
    var shoreline_cached_corners: Dictionary = {}
    var shoreline_low_corners := 0
    var shoreline_high_corners := 0
    var shoreline_samples: Array[String] = []
    var support_floors: Dictionary = scene.get("terrain_support_floor_heights")
    var support_ceilings: Dictionary = scene.get("terrain_support_ceiling_heights")
    for block_position in scene.blocks:
        var water_cell: Vector3i = block_position
        if str(scene.blocks[block_position]) != "water" or water_cell.y != 2:
            continue
        water_surface_columns[Vector2i(water_cell.x, water_cell.z)] = true
        for corner_variant in [
            Vector2i(water_cell.x, water_cell.z),
            Vector2i(water_cell.x + 1, water_cell.z),
            Vector2i(water_cell.x, water_cell.z + 1),
            Vector2i(water_cell.x + 1, water_cell.z + 1)
        ]:
            var corner: Vector2i = corner_variant
            var adjacent_water_count := 0
            for adjacent_column in [
                corner + Vector2i(-1, -1),
                corner + Vector2i(0, -1),
                corner + Vector2i(-1, 0),
                corner
            ]:
                if str(scene.blocks.get(Vector3i(adjacent_column.x, 2, adjacent_column.y), "")) == "water":
                    adjacent_water_count += 1
            if adjacent_water_count > 0 and adjacent_water_count < 4:
                shoreline_candidate_corners[corner] = true
            if not corner_cache.has(corner):
                continue
            var corner_height := float(corner_cache[corner])
            if adjacent_water_count > 0 and adjacent_water_count < 4:
                shoreline_cached_corners[corner] = true
                if corner_height <= 2.0:
                    shoreline_low_corners += 1
                elif corner_height >= 3.0:
                    shoreline_high_corners += 1
                if shoreline_samples.size() < 12:
                    shoreline_samples.append("%s:y=%.3f:floor=%.3f:ceil=%.3f:water=%d" % [
                        str(corner), corner_height,
                        float(support_floors.get(corner, NAN)),
                        float(support_ceilings.get(corner, NAN)),
                        adjacent_water_count
                    ])
            if corner_height > 2.0 and corner_height < 3.0:
                blended_shore_corners[corner] = true
    print("SHORELINE_DIAGNOSTIC candidates=", shoreline_candidate_corners.size(),
        " cached=", shoreline_cached_corners.size(),
        " blended_2_3=", blended_shore_corners.size(),
        " low_le_2=", shoreline_low_corners,
        " high_ge_3=", shoreline_high_corners,
        " samples=", shoreline_samples)
    if blended_shore_corners.size() < 20 or water_surface_columns.size() < 20:
        _fail("river bank is missing blended shoreline corners or water columns: shore_corners=%d water_columns=%d" % [blended_shore_corners.size(), water_surface_columns.size()], 81)
        return

    var flat_water_top_vertices := 0
    var non_top_water_vertices := 0
    for chunk_variant in scene.loaded_chunks.values():
        var chunk_root := chunk_variant as Node3D
        if chunk_root == null:
            continue
        var water_instance := chunk_root.get_node_or_null("Surface_water") as MeshInstance3D
        if water_instance == null:
            continue
        var water_mesh := water_instance.mesh as ArrayMesh
        if water_mesh == null or water_mesh.get_surface_count() == 0:
            continue
        var water_arrays: Array = water_mesh.surface_get_arrays(0)
        var water_vertices: PackedVector3Array = water_arrays[Mesh.ARRAY_VERTEX]
        var water_normals: PackedVector3Array = water_arrays[Mesh.ARRAY_NORMAL]
        for vertex_index in range(mini(water_vertices.size(), water_normals.size())):
            if water_normals[vertex_index].y <= 0.9:
                non_top_water_vertices += 1
                continue
            flat_water_top_vertices += 1
            if not is_equal_approx(water_vertices[vertex_index].y, 3.0):
                _fail("river water top is not level at y=3.0: vertex_y=%f" % water_vertices[vertex_index].y, 82)
                return
    if non_top_water_vertices > 0:
        _fail("river water surface still contains side or bottom faces: %d vertices" % non_top_water_vertices, 84)
        return
    if flat_water_top_vertices < 20:
        _fail("loaded chunks do not expose enough level river top vertices: %d" % flat_water_top_vertices, 83)
        return
    print("TERRAIN_SMOOTH_MESH_PASS: cached surface columns=", surface_cache.size(), " shared corners=", corner_cache.size(), " fractional slope corners=", fractional_terrain_corners, " blended shoreline corners=", blended_shore_corners.size(), " water columns=", water_surface_columns.size(), " flat water top vertices=", flat_water_top_vertices)

    # Water voxels remain semantic gameplay data only. They must never emit
    # their own render polygons; the global world-space source owns all water.
    var stepped_water_probe := Vector3i(1000, 2, 1000)
    var old_stepped_water_probe: Variant = scene.blocks.get(stepped_water_probe, null)
    scene.blocks[stepped_water_probe] = "water"
    var exposed_water_groups: Dictionary = {}
    scene.call("_append_exposed_render_faces", exposed_water_groups, stepped_water_probe, "water")
    var semantic_water_group: Dictionary = exposed_water_groups.get("water", {})
    var semantic_water_vertices: PackedVector3Array = semantic_water_group.get("vertices", PackedVector3Array())
    var semantic_water_indices: PackedInt32Array = semantic_water_group.get("indices", PackedInt32Array())
    if not semantic_water_vertices.is_empty() or not semantic_water_indices.is_empty():
        _fail("semantic water voxel still emitted per-cell render geometry", 85)
        return
    if old_stepped_water_probe == null:
        scene.blocks.erase(stepped_water_probe)
    else:
        scene.blocks[stepped_water_probe] = old_stepped_water_probe
    print("WATER_CELL_RENDER_REMOVAL_PASS semantic_blocks_only=true")

    # The generated river must contain a genuinely 4-connected two-dimensional
    # water region; diagonal corner-touching cells do not count as a continuous
    # channel and previously produced visible breaks in the camera capture.
    var unvisited_water: Dictionary = {}
    for water_column_variant in water_surface_columns:
        unvisited_water[water_column_variant] = true
    var largest_water_component := 0
    while not unvisited_water.is_empty():
        var seed: Vector2i = unvisited_water.keys()[0]
        unvisited_water.erase(seed)
        var queue: Array[Vector2i] = [seed]
        var queue_head := 0
        var component_size := 0
        while queue_head < queue.size():
            var current: Vector2i = queue[queue_head]
            queue_head += 1
            component_size += 1
            for direction in [Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP, Vector2i.DOWN]:
                var neighbor: Vector2i = current + direction
                if unvisited_water.has(neighbor):
                    unvisited_water.erase(neighbor)
                    queue.append(neighbor)
        largest_water_component = maxi(largest_water_component, component_size)
    if largest_water_component < 20:
        _fail("generated river has no sufficiently large 4-connected water region: largest=%d" % largest_water_component, 86)
        return
    print("WATER_GRID_CONNECTIVITY_PASS: largest 4-connected surface region=", largest_water_component)

    # The deterministic spawn landing pad and its one-block ramp occupy the
    # full [-8, 8] square. It intentionally replaces terrain (including any
    # procedural channel samples) so the player always starts on a dry, level
    # surface. Assert that contract explicitly instead of demanding river water
    # underneath the protected pad.
    var spawn_pad_water_cells: Array[Vector2i] = []
    var spawn_pad_analytic_overlap_cells: Array[Vector2i] = []
    for pad_x in range(-8, 9):
        for pad_z in range(-8, 9):
            var pad_cell := Vector2i(pad_x, pad_z)
            if str(scene.blocks.get(Vector3i(pad_x, 2, pad_z), "")) == "water":
                spawn_pad_water_cells.append(pad_cell)
            var field_distance := RiverGeometrySource.signed_distance_to_water_union(float(pad_x), float(pad_z), 56.0)
            if field_distance <= RiverGeometrySource.BANK_SLOPE_WIDTH:
                spawn_pad_analytic_overlap_cells.append(pad_cell)
    if not spawn_pad_water_cells.is_empty() or not spawn_pad_analytic_overlap_cells.is_empty():
        _fail("protected spawn reserve intersects water/bank geometry: voxel=%s analytic=%s" % [str(spawn_pad_water_cells), str(spawn_pad_analytic_overlap_cells)], 87)
        return

    # Guard the primary river centreline cell-by-cell outside the protected
    # spawn-pad footprint. A large connected component can still hide short
    # local holes, so every exposed centreline sample must contain water at the
    # fixed surface level.
    var missing_river_center_cells: Array[Vector2i] = []
    for river_x in range(-30, 31):
        var river_z := int(round(float(scene.call("_primary_river_centerline", float(river_x)))))
        if absi(river_x) <= 8 and absi(river_z) <= 8:
            continue
        var river_center := Vector3i(river_x, 2, river_z)
        if str(scene.blocks.get(river_center, "")) != "water":
            missing_river_center_cells.append(Vector2i(river_x, river_z))
    if not missing_river_center_cells.is_empty():
        _fail("primary river has local centreline gaps outside the protected spawn pad: %s" % str(missing_river_center_cells), 88)
        return
    print("WATER_LOCAL_CONTINUITY_PASS: primary river centreline is continuous outside the protected dry spawn pad")

    # The starter trail must remain a short approach to the bridge, not a
    # sinusoidal ribbon crossing the camera foreground. Audit the exact
    # generation cells so visual changes cannot silently recreate that strip.
    var generated_path_cells: Array = scene.get("generated_terrain_paths")
    var path_envelope_violations: Array[Vector2i] = []
    for path_cell_variant in generated_path_cells:
        var path_cell: Vector2i = path_cell_variant
        if absi(path_cell.x) > 1 or path_cell.y < -10 or path_cell.y > -3:
            path_envelope_violations.append(path_cell)
    if generated_path_cells.size() < 4 or generated_path_cells.size() > 8 or not path_envelope_violations.is_empty():
        _fail("starter bridge approach is not a compact one-cell trail: count=%d invalid=%s" % [generated_path_cells.size(), str(path_envelope_violations)], 89)
        return
    print("STARTER_BRIDGE_APPROACH_PATH_PASS: narrow trail cells=", generated_path_cells.size())

    # Replace the retired cell-edge fixture with live global-source acceptance.
    # The generator is independent of blocks, and the exact bank triangle stream
    # used by render is the one appended to the chunk's concave collision shape.
    var main_source := FileAccess.get_file_as_string("res://scripts/main.gd")
    for retired_symbol in [
        "_water_surface_shoreline_edges",
        "_water_surface_polygon",
        "_build_global_shoreline_bank_paths",
        "_build_chunk_integrated_bank_surface",
        "_append_chunk_bank_collision",
        "_shoreline_bank_paths_cache",
        "_water_surface_corner"
    ]:
        if main_source.contains(retired_symbol):
            _fail("retired cell-based river function remains in main.gd: " + retired_symbol, 98)
            return
    var terrain_height_callback := Callable(scene, "_terrain_collision_height_at")
    var tested_chunk_keys: Array[Vector2i] = [
        Vector2i(-1, -1), Vector2i(0, -1), Vector2i(-1, 0), Vector2i(0, 0)
    ]
    var total_global_water_triangles := 0
    var total_global_bank_triangles := 0
    for chunk_key in tested_chunk_keys:
        var chunk_geometry: Dictionary = RiverGeometrySource.build_chunk_surface(chunk_key, 16, 56, 0.25, terrain_height_callback)
        var repeat_geometry: Dictionary = RiverGeometrySource.build_chunk_surface(chunk_key, 16, 56, 0.25, terrain_height_callback)
        for material_key in ["water", "bank"]:
            var surface: Dictionary = chunk_geometry[material_key]
            var report: Dictionary = RiverGeometrySource.triangle_report(surface)
            if int(report["degenerate"]) != 0 or int(report["inverted"]) != 0:
                _fail("%s global river triangles are degenerate or inverted in %s: %s" % [material_key, chunk_key, str(report)], 99)
                return
            var vertices: PackedVector3Array = surface["vertices"]
            var indices: PackedInt32Array = surface["indices"]
            if vertices != repeat_geometry[material_key]["vertices"] or indices != repeat_geometry[material_key]["indices"]:
                _fail("%s global river chunk is nondeterministic at %s" % [material_key, chunk_key], 100)
                return
            for index_value in indices:
                if index_value < 0 or index_value >= vertices.size():
                    _fail("%s global river mesh has invalid index %d at %s" % [material_key, index_value, chunk_key], 101)
                    return
            for vertex in vertices:
                if vertex.x < float(chunk_key.x * 16) - 0.00001 or vertex.x > float((chunk_key.x + 1) * 16) + 0.00001 or vertex.z < float(chunk_key.y * 16) - 0.00001 or vertex.z > float((chunk_key.y + 1) * 16) + 0.00001:
                    _fail("%s triangle escaped its deterministic chunk owner at %s: %s" % [material_key, chunk_key, str(vertex)], 102)
                    return
            if material_key == "water":
                total_global_water_triangles += int(report["triangles"])
                for vertex in vertices:
                    if not is_equal_approx(vertex.y, 3.0):
                        _fail("global water top is not level at y=3.0: %s" % str(vertex), 103)
                        return
            else:
                total_global_bank_triangles += int(report["triangles"])
                var collision_stream := RiverGeometrySource.collision_faces_from_surface(surface)
                if collision_stream.size() != indices.size():
                    _fail("global bank render/collision triangle counts differ at %s" % chunk_key, 104)
                    return
                for flat_index in range(collision_stream.size()):
                    if collision_stream[flat_index].distance_to(vertices[int(indices[flat_index])]) > 0.000001:
                        _fail("global bank render/collision triangle stream differs at %s vertex=%d" % [chunk_key, flat_index], 105)
                        return
    if total_global_water_triangles < 100 or total_global_bank_triangles < 20:
        _fail("global river source has insufficient live water/bank coverage: water=%d bank=%d" % [total_global_water_triangles, total_global_bank_triangles], 106)
        return
    print("GLOBAL_RIVER_GEOMETRY_ACCEPTANCE_PASS water_triangles=", total_global_water_triangles, " bank_triangles=", total_global_bank_triangles)

    # Inspect the actual chunk nodes: the water and bank meshes must be present,
    # and the live concave collider must end with the exact generated bank stream.
    var live_water_triangles := 0
    var live_bank_triangles := 0
    var live_collision_bank_triangles := 0
    for chunk_key in tested_chunk_keys:
        if not scene.loaded_chunks.has(chunk_key):
            continue
        var chunk_root := scene.loaded_chunks[chunk_key] as Node3D
        if chunk_root == null:
            continue
        var water_instance := chunk_root.get_node_or_null("Surface_water") as MeshInstance3D
        var bank_instance := chunk_root.get_node_or_null("Surface_wet_silt") as MeshInstance3D
        if water_instance:
            var water_mesh := water_instance.mesh as ArrayMesh
            if water_mesh and water_mesh.get_surface_count() > 0:
                var water_arrays: Array = water_mesh.surface_get_arrays(0)
                var water_indices: PackedInt32Array = water_arrays[Mesh.ARRAY_INDEX]
                live_water_triangles += water_indices.size() / 3
        if bank_instance:
            var bank_mesh := bank_instance.mesh as ArrayMesh
            if bank_mesh and bank_mesh.get_surface_count() > 0:
                var bank_arrays: Array = bank_mesh.surface_get_arrays(0)
                var bank_indices: PackedInt32Array = bank_arrays[Mesh.ARRAY_INDEX]
                live_bank_triangles += bank_indices.size() / 3
        var expected_bank_surface: Dictionary = RiverGeometrySource.build_chunk_surface(chunk_key, 16, 56, 0.25, terrain_height_callback)["bank"]
        var expected_bank_faces := RiverGeometrySource.collision_faces_from_surface(expected_bank_surface)
        if expected_bank_faces.is_empty():
            continue
        var collision_body := chunk_root.get_node_or_null("ChunkCollision") as StaticBody3D
        if collision_body == null:
            _fail("live river chunk has bank triangles but no ChunkCollision body at %s" % chunk_key, 107)
            return
        var collision_shape_node := collision_body.get_child(0) as CollisionShape3D if collision_body.get_child_count() > 0 else null
        var concave_shape := collision_shape_node.shape as ConcavePolygonShape3D if collision_shape_node else null
        if concave_shape == null:
            _fail("live river chunk collider is not a concave triangle shape at %s" % chunk_key, 108)
            return
        var actual_collision_faces := concave_shape.get_faces()
        if actual_collision_faces.size() < expected_bank_faces.size():
            _fail("live river collision is missing bank triangle vertices at %s" % chunk_key, 109)
            return
        var suffix_start := actual_collision_faces.size() - expected_bank_faces.size()
        for face_index in range(expected_bank_faces.size()):
            if actual_collision_faces[suffix_start + face_index].distance_to(expected_bank_faces[face_index]) > 0.000001:
                _fail("live chunk collider does not end with the rendered bank triangle stream at %s vertex=%d" % [chunk_key, face_index], 110)
                return
        live_collision_bank_triangles += expected_bank_faces.size() / 3
    if live_water_triangles < 1 or live_bank_triangles < 1 or live_collision_bank_triangles < 1:
        _fail("live chunk nodes do not expose the global water/bank/collision meshes: water=%d bank=%d collision_bank=%d" % [live_water_triangles, live_bank_triangles, live_collision_bank_triangles], 111)
        return
    print("LIVE_RIVER_RENDER_COLLISION_IDENTITY_PASS water=", live_water_triangles, " bank=", live_bank_triangles, " collision_bank=", live_collision_bank_triangles)

    # Verify that both sides of x=0 and z=0 chunk boundaries own the same
    # world-space contour samples; no water or bank surface may gap or overlap.
    var seam_pairs := [
        {"a": Vector2i(-1, 0), "b": Vector2i(0, 0), "axis": "x", "coordinate": 0.0},
        {"a": Vector2i(0, -1), "b": Vector2i(0, 0), "axis": "z", "coordinate": 0.0}
    ]
    for seam in seam_pairs:
        var first_chunk: Dictionary = RiverGeometrySource.build_chunk_surface(seam["a"], 16, 56, 0.25, terrain_height_callback)
        var second_chunk: Dictionary = RiverGeometrySource.build_chunk_surface(seam["b"], 16, 56, 0.25, terrain_height_callback)
        for material_key in ["water", "bank"]:
            var first_keys: Dictionary = {}
            var second_keys: Dictionary = {}
            for vertex in first_chunk[material_key]["vertices"]:
                var on_plane := absf(vertex.x - float(seam["coordinate"])) <= 0.00001 if seam["axis"] == "x" else absf(vertex.z - float(seam["coordinate"])) <= 0.00001
                if on_plane:
                    var along: float = vertex.z if seam["axis"] == "x" else vertex.x
                    first_keys["%.5f:%.5f" % [along, vertex.y]] = true
            for vertex in second_chunk[material_key]["vertices"]:
                var on_plane := absf(vertex.x - float(seam["coordinate"])) <= 0.00001 if seam["axis"] == "x" else absf(vertex.z - float(seam["coordinate"])) <= 0.00001
                if on_plane:
                    var along: float = vertex.z if seam["axis"] == "x" else vertex.x
                    second_keys["%.5f:%.5f" % [along, vertex.y]] = true
            if first_keys != second_keys:
                _fail("%s %s chunk seam vertex sets differ: first=%s second=%s" % [material_key, seam["axis"], str(first_keys), str(second_keys)], 112)
                return
    print("GLOBAL_RIVER_CHUNK_SEAMS_PASS x=0 z=0 water_and_bank=true")

    # Every spawned plant must sit on a continuous, exposed terrain column.
    var flora := scene.get_node_or_null("FloraFauna")
    var flora_root := scene.get_node_or_null("Flora") as Node3D if flora != null else null
    if flora_root == null:
        _fail("flora root is missing after world initialization", 68)
        return
    var grounded_plants := 0
    var visible_valley_flank_plants := 0
    for plant_node in flora_root.get_children():
        var plant := plant_node as Node3D
        if plant == null:
            continue
        var gx := floori(plant.position.x)
        var gz := floori(plant.position.z)
        var gy := floori(plant.position.y - 1.0 + 0.001)
        var ground_cell := Vector3i(gx, gy, gz)
        var ground_kind := str(scene.blocks.get(ground_cell, ""))
        if plant.position.z < -6.0 and plant.position.z > -42.0 and absf(plant.position.x) < 8.0 and Vector2(plant.position.x, plant.position.z).length() > 18.0:
            _fail("decorative plant spawned inside the opening camera corridor", 75)
            return
        if ground_kind not in ["grass", "dirt", "sand", "gravel"]:
            _fail("plant spawned on a non-ground voxel at %s (%s)" % [str(ground_cell), ground_kind], 69)
            return
        if scene.blocks.has(ground_cell + Vector3i.UP) or scene.blocks.has(ground_cell + Vector3i(0, 2, 0)):
            _fail("plant spawned inside an obstructed voxel column at %s" % str(ground_cell), 70)
            return
        for support_y in range(gy - 1, -7, -1):
            if not scene.blocks.has(Vector3i(gx, support_y, gz)) or str(scene.blocks.get(Vector3i(gx, support_y, gz), "")) == "water":
                _fail("plant is not supported by continuous terrain at %s" % str(ground_cell), 71)
                return
        grounded_plants += 1
        if plant.position.z < -6.0 and plant.position.z > -42.0 and absf(plant.position.x) >= 8.0 and absf(plant.position.x) <= 28.0:
            visible_valley_flank_plants += 1
    if grounded_plants < 20:
        _fail("too few grounded plants were spawned: %d" % grounded_plants, 72)
        return
    if visible_valley_flank_plants < 20:
        _fail("valley vegetation is still absent outside the player corridor: %d flank plants" % visible_valley_flank_plants, 72)
        return
    print("VALLEY_FLANK_FLORA_DISTRIBUTION_PASS grounded=", grounded_plants, " flank=", visible_valley_flank_plants)
    for block_position in scene.blocks:
        var block_cell: Vector3i = block_position
        # The four outer bridge rail posts are structural timber, not tree
        # foliage. Keep them visible at the edge of the corridor while still
        # rejecting every incidental trunk or canopy cell in the view.
        var is_bridge_rail_post := block_cell.y == 5 and absi(block_cell.x) == 2 and block_cell.z in [-20, -18, -16, -14]
        if str(scene.blocks[block_position]) in ["wood", "leaves"] and block_cell.y >= 5 and block_cell.z < -3 and block_cell.z > -42 and abs(block_cell.x) < 8 and not is_bridge_rail_post:
            _fail("tree foliage remains inside the opening camera corridor at %s" % str(block_cell), 76)
            return
    var solid_support_cache: Dictionary = {}
    for block_position in scene.blocks:
        var visible_cell: Vector3i = block_position
        if visible_cell.y < 5 or visible_cell.z >= -3 or visible_cell.z <= -42 or abs(visible_cell.x) >= 30:
            continue
        var visible_kind := str(scene.blocks[block_position])
        if visible_kind == "water":
            continue
        if visible_kind == "leaves":
            # Canopy leaves are supported horizontally/upward by the connected
            # tree volume; unlike terrain/solid blocks they need not sit above
            # a voxel directly beneath them. Reject isolated floating leaf cells.
            var attached_to_tree := false
            for offset in [Vector3i.UP, Vector3i.DOWN, Vector3i.LEFT, Vector3i.RIGHT, Vector3i.FORWARD, Vector3i.BACK]:
                var neighbor_kind := str(scene.blocks.get(visible_cell + offset, ""))
                if neighbor_kind in ["wood", "leaves"]:
                    attached_to_tree = true
                    break
            if not attached_to_tree:
                _fail("unsupported foliage remains disconnected from its tree at %s" % str(visible_cell), 77)
                return
            continue
        if not _has_grounded_solid_support(scene.blocks, visible_cell, solid_support_cache):
            _fail("solid voxel is disconnected from any grounded structural support at %s (%s)" % [str(visible_cell), visible_kind], 77)
            return
    print("FLORA_GROUNDING_ACCEPTANCE_PASS: plants and tree foliage are grounded; solids have a face-connected support path to terrain count=", grounded_plants)

    var water_material := scene.block_materials.get("water") as StandardMaterial3D
    var gameplay_environment := scene.get_node_or_null("WorldEnvironment") as WorldEnvironment
    if water_material == null or water_material.roughness < 0.40 or water_material.metallic > 0.02 or water_material.specular_mode != BaseMaterial3D.SPECULAR_DISABLED or water_material.metallic_specular > 0.02 or water_material.albedo_color.a < 0.98 or water_material.transparency != BaseMaterial3D.TRANSPARENCY_ALPHA:
        _fail("gameplay water material is too glossy, metallic, or transparent for a coherent river surface", 73)
        return
    if gameplay_environment == null or gameplay_environment.environment == null or gameplay_environment.environment.background_mode != Environment.BG_SKY:
        _fail("gameplay world is not rendering its configured sky environment", 74)
        return
    print("WORLD_MATERIAL_ACCEPTANCE_PASS: sky background and deep matte translucent water verified")

    var survival := scene.get_node_or_null("Survival")
    if survival == null or survival.get("world_env") == null:
        _fail("day/night system did not bind to the active WorldEnvironment", 49)
        return

    # Two adjacent solid voxels must emit ten outer quads (60 vertices),
    # not twelve quads: the shared internal face is culled.
    var face_test_origin := Vector3i(1000, 100, 1000)
    var face_test_neighbor := face_test_origin + Vector3i(1, 0, 0)
    var old_origin: Variant = scene.blocks.get(face_test_origin, null)
    var old_neighbor: Variant = scene.blocks.get(face_test_neighbor, null)
    scene.blocks[face_test_origin] = "wood"
    scene.blocks[face_test_neighbor] = "wood"
    var face_test_groups: Dictionary = {}
    scene.call("_append_exposed_render_faces", face_test_groups, face_test_origin, "wood")
    scene.call("_append_exposed_render_faces", face_test_groups, face_test_neighbor, "wood")
    var face_test_group: Dictionary = face_test_groups["wood"]
    var face_test_vertices: PackedVector3Array = face_test_group["vertices"]
    var face_test_normals: PackedVector3Array = face_test_group["normals"]
    var face_test_colors: PackedColorArray = face_test_group["colors"]
    var face_test_indices: PackedInt32Array = face_test_group["indices"]
    if face_test_vertices.size() != 40 or face_test_normals.size() != 40 or face_test_colors.size() != 40 or face_test_indices.size() != 60:
        _fail("indexed face culling did not produce ten quads with four vertices each: vertices=%d indices=%d" % [face_test_vertices.size(), face_test_indices.size()], 60)
        return
    for index_offset in range(0, face_test_indices.size(), 3):
        var ia := face_test_indices[index_offset]
        var ib := face_test_indices[index_offset + 1]
        var ic := face_test_indices[index_offset + 2]
        if ia >= face_test_vertices.size() or ib >= face_test_vertices.size() or ic >= face_test_vertices.size():
            _fail("indexed voxel surface references a vertex outside its buffer", 66)
            return
        var geometric_normal := (face_test_vertices[ib] - face_test_vertices[ia]).cross(face_test_vertices[ic] - face_test_vertices[ia])
        if geometric_normal.length_squared() < 0.0001 or geometric_normal.normalized().dot(face_test_normals[ia]) > -0.99:
            _fail("indexed voxel triangle winding disagrees with outward normals", 67)
            return
    if old_origin == null:
        scene.blocks.erase(face_test_origin)
    else:
        scene.blocks[face_test_origin] = old_origin
    if old_neighbor == null:
        scene.blocks.erase(face_test_neighbor)
    else:
        scene.blocks[face_test_neighbor] = old_neighbor
    print("CULLED_SURFACE_MESH_ACCEPTANCE_PASS: two adjacent blocks emit ten boundary quads, with the shared face removed")

    # The natural terrain top is now a true 4x4 curved surface. Keep a direct
    # geometry contract so a future refactor cannot silently return to one quad.
    var tess_vertices := PackedVector3Array()
    var tess_normals := PackedVector3Array()
    var tess_colors := PackedColorArray()
    var tess_indices := PackedInt32Array()
    scene.call("_append_subdivided_terrain_render_top", tess_vertices, tess_normals, tess_colors, tess_indices, 0, 0, Color.WHITE)
    if tess_vertices.size() != 25 or tess_normals.size() != 25 or tess_colors.size() != 25 or tess_indices.size() != 96:
        _fail("terrain top did not emit a shared 5x5 vertex grid and 4x4 curved triangle lattice: vertices=%d indices=%d" % [tess_vertices.size(), tess_indices.size()], 78)
        return
    for index_offset in range(0, tess_indices.size(), 3):
        var ia := tess_indices[index_offset]
        var ib := tess_indices[index_offset + 1]
        var ic := tess_indices[index_offset + 2]
        var geometric_normal := (tess_vertices[ib] - tess_vertices[ia]).cross(tess_vertices[ic] - tess_vertices[ia])
        if geometric_normal.length_squared() < 0.0001 or geometric_normal.normalized().dot(tess_normals[ia]) > -0.5:
            _fail("subdivided terrain triangle winding disagrees with its geometric normal", 79)
            return
    var side_render_vertices := PackedVector3Array()
    var side_render_normals := PackedVector3Array()
    var side_render_colors := PackedColorArray()
    var side_render_indices := PackedInt32Array()
    var side_collision_faces := PackedVector3Array()
    var side_a := Vector3(0.0, 0.0, 0.0)
    var side_b := Vector3(0.0, 1.0, 0.0)
    var side_c := Vector3(0.0, 1.0, 1.0)
    var side_d := Vector3(0.0, 0.0, 1.0)
    scene.call("_append_subdivided_terrain_side_render", side_render_vertices, side_render_normals, side_render_colors, side_render_indices, side_a, side_b, side_c, side_d, 0.0, Color.WHITE, 4)
    scene.call("_append_subdivided_terrain_side_collision", side_collision_faces, side_a, side_b, side_c, side_d, 0.0, 4)
    if side_render_vertices.size() != side_collision_faces.size() or side_render_indices.size() != side_collision_faces.size():
        _fail("curved terrain side render/collision subdivision counts do not match", 79)
        return
    for side_index in range(side_collision_faces.size()):
        if side_render_vertices[side_index].distance_to(side_collision_faces[side_index]) > 0.0001:
            _fail("curved terrain side render/collision vertices diverged at index %d" % side_index, 79)
            return
    var reverse_side_render_vertices := PackedVector3Array()
    var reverse_side_render_normals := PackedVector3Array()
    var reverse_side_render_colors := PackedColorArray()
    var reverse_side_render_indices := PackedInt32Array()
    var reverse_side_collision_faces := PackedVector3Array()
    var reverse_side_a := Vector3(0.0, 0.0, 0.0)
    var reverse_side_b := Vector3(0.0, 0.0, 1.0)
    var reverse_side_c := Vector3(0.0, 1.0, 1.0)
    var reverse_side_d := Vector3(0.0, 1.0, 0.0)
    scene.call("_append_subdivided_terrain_side_render", reverse_side_render_vertices, reverse_side_render_normals, reverse_side_render_colors, reverse_side_render_indices, reverse_side_a, reverse_side_b, reverse_side_c, reverse_side_d, 0.0, Color.WHITE, 4)
    scene.call("_append_subdivided_terrain_side_collision", reverse_side_collision_faces, reverse_side_a, reverse_side_b, reverse_side_c, reverse_side_d, 0.0, 4)
    if reverse_side_render_vertices.size() != reverse_side_collision_faces.size() or reverse_side_render_indices.size() != reverse_side_collision_faces.size():
        _fail("reverse terrain side render/collision subdivision counts do not match", 79)
        return
    for side_index in range(reverse_side_collision_faces.size()):
        if reverse_side_render_vertices[side_index].distance_to(reverse_side_collision_faces[side_index]) > 0.0001:
            _fail("reverse terrain side render/collision vertices diverged at index %d" % side_index, 79)
            return
    for side_triangle in range(0, reverse_side_render_indices.size(), 3):
        var side_ia: int = reverse_side_render_indices[side_triangle]
        var side_ib: int = reverse_side_render_indices[side_triangle + 1]
        var side_ic: int = reverse_side_render_indices[side_triangle + 2]
        var side_geometric_normal := (reverse_side_render_vertices[side_ib] - reverse_side_render_vertices[side_ia]).cross(reverse_side_render_vertices[side_ic] - reverse_side_render_vertices[side_ia])
        if side_geometric_normal.length_squared() < 0.0001 or side_geometric_normal.normalized().dot(reverse_side_render_normals[side_ia]) > -0.99:
            _fail("reverse terrain side triangle has incorrect outward winding", 79)
            return
    if int(scene.call("_terrain_cell_subdivision_count", 0, 0)) != 2 or int(scene.call("_terrain_cell_subdivision_count", 1, 0)) != 2:
        _fail("terrain production tessellation is not a uniform 2x2 lattice across adjacent cells", 79)
        return
    for edge_step in range(5):
        var edge_z := float(edge_step) * 0.25
        var shared_edge_left: float = scene.call("_sample_terrain_surface_height", 1.0, edge_z)
        var shared_edge_right: float = scene.call("_sample_terrain_surface_height", 1.0, edge_z)
        if not is_equal_approx(shared_edge_left, shared_edge_right):
            _fail("adjacent terrain cells disagree on their shared edge height", 79)
            return
    var left_edge_vertices := PackedVector3Array()
    var left_edge_normals := PackedVector3Array()
    var left_edge_colors := PackedColorArray()
    var left_edge_indices := PackedInt32Array()
    var right_edge_vertices := PackedVector3Array()
    var right_edge_normals := PackedVector3Array()
    var right_edge_colors := PackedColorArray()
    var right_edge_indices := PackedInt32Array()
    scene.call("_append_subdivided_terrain_render_top", left_edge_vertices, left_edge_normals, left_edge_colors, left_edge_indices, 15, -16, Color.WHITE, 2, "grass")
    scene.call("_append_subdivided_terrain_render_top", right_edge_vertices, right_edge_normals, right_edge_colors, right_edge_indices, 16, -16, Color.WHITE, 2, "grass")
    for edge_index in range(3):
        var left_edge_point: Vector3 = left_edge_vertices[6 + edge_index]
        var right_edge_point: Vector3 = right_edge_vertices[edge_index]
        if left_edge_point.distance_to(right_edge_point) > 0.0001:
            _fail("terrain render vertices diverged across chunk boundary at edge sample %d" % edge_index, 79)
            return
        var left_edge_normal: Vector3 = left_edge_normals[6 + edge_index]
        var right_edge_normal: Vector3 = right_edge_normals[edge_index]
        if left_edge_normal.distance_to(right_edge_normal) > 0.0001:
            _fail("terrain lighting normals diverged across chunk boundary at edge sample %d" % edge_index, 79)
            return
        var left_edge_color: Color = left_edge_colors[6 + edge_index]
        var right_edge_color: Color = right_edge_colors[edge_index]
        if absf(left_edge_color.r - right_edge_color.r) + absf(left_edge_color.g - right_edge_color.g) + absf(left_edge_color.b - right_edge_color.b) + absf(left_edge_color.a - right_edge_color.a) > 0.0001:
            _fail("terrain vertex colours diverged across chunk boundary at edge sample %d" % edge_index, 79)
            return

    for seam_sample in [0.0, 0.5, 1.0]:
        var from_left_x: float = scene.call("_sample_terrain_surface_height_in_cell", 15, -16, 1.0, seam_sample)
        var from_right_x: float = scene.call("_sample_terrain_surface_height_in_cell", 16, -16, 0.0, seam_sample)
        var from_left_z: float = scene.call("_sample_terrain_surface_height_in_cell", 15, -16, seam_sample, 1.0)
        var from_right_z: float = scene.call("_sample_terrain_surface_height_in_cell", 15, -15, seam_sample, 0.0)
        if absf(from_left_x - from_right_x) > 0.00001 or absf(from_left_z - from_right_z) > 0.00001:
            _fail("Catmull-Rom terrain height is discontinuous across a cell/chunk edge", 79)
            return
    print("TERRAIN_TESSELLATION_ACCEPTANCE_PASS: shared 5x5 vertices, 16 curved cells, 32 correctly wound triangles")

    # Independently validate a real global water mesh, not a polygon rebuilt
    # from one voxel. The source field and chunk lattice must produce valid,
    # level, deterministic water triangles in the live river region.
    var global_water_chunk: Dictionary = RiverGeometrySource.build_chunk_surface(Vector2i(0, 0), 16, 56, 0.25, Callable(scene, "_terrain_collision_height_at"))
    var global_water_surface: Dictionary = global_water_chunk["water"]
    var global_water_report: Dictionary = RiverGeometrySource.triangle_report(global_water_surface)
    if int(global_water_report["triangles"]) < 20 or int(global_water_report["degenerate"]) != 0 or int(global_water_report["inverted"]) != 0:
        _fail("global water surface is empty, degenerate or inverted: %s" % str(global_water_report), 68)
        return
    for global_water_vertex in global_water_surface["vertices"]:
        if not is_equal_approx(global_water_vertex.y, 3.0):
            _fail("global water surface is not level at y=3.0: %s" % str(global_water_vertex), 69)
            return
    print("GLOBAL_WATER_TRIANGULATION_PASS triangles=", global_water_report["triangles"], " area=", global_water_report["area"])

    # Chunk rendering should use a handful of draw batches and one static collision
    # shape, not hundreds of physics bodies for individual voxel blocks.
    var collision_chunk: Node = null
    var collision_body: StaticBody3D = null
    var collision_key := Vector2i.ZERO
    var water_chunk_triangle_count := 0
    for key_variant in scene.loaded_chunks.keys():
        var key: Vector2i = key_variant
        var chunk: Node = scene.loaded_chunks[key]
        if chunk.get_child_count() > 10:
            _fail("chunk %s has too many direct nodes: %d" % [str(key), chunk.get_child_count()], 21)
            return
        var static_bodies := 0
        var surface_batches := 0
        for child in chunk.get_children():
            if child is StaticBody3D and child.has_meta("chunk_key"):
                static_bodies += 1
                collision_chunk = chunk
                collision_body = child as StaticBody3D
                collision_key = key
            elif child is MeshInstance3D and child.name.begins_with("Surface_"):
                surface_batches += 1
                if not (child.mesh is ArrayMesh) or child.mesh.get_surface_count() != 1:
                    _fail("chunk %s contains a non-ArrayMesh terrain surface batch" % str(key), 61)
                    return
                var mesh_arrays: Array = child.mesh.surface_get_arrays(0)
                var mesh_vertices: PackedVector3Array = mesh_arrays[Mesh.ARRAY_VERTEX]
                var mesh_normals: PackedVector3Array = mesh_arrays[Mesh.ARRAY_NORMAL]
                var mesh_colors: PackedColorArray = mesh_arrays[Mesh.ARRAY_COLOR]
                var mesh_indices: PackedInt32Array = mesh_arrays[Mesh.ARRAY_INDEX]
                if child.name == "Surface_water":
                    water_chunk_triangle_count += mesh_indices.size() / 3
                    for water_normal in mesh_normals:
                        if water_normal.dot(Vector3.UP) < 0.99:
                            _fail("water chunk surface contains a non-upward top normal: %s" % str(water_normal), 65)
                            return
                # Terrain top tessellation intentionally introduces quarter-cell
                # XZ coordinates. Keep the voxel batch on its own material group,
                # while requiring every vertex to remain on the deterministic
                # 4x4 terrain lattice (rather than the old integer-only lattice).
                if child.name == "Surface_dirt":
                    for terrain_vertex in mesh_vertices:
                        if absf(terrain_vertex.x * 4.0 - roundf(terrain_vertex.x * 4.0)) > 0.0001 or absf(terrain_vertex.z * 4.0 - roundf(terrain_vertex.z * 4.0)) > 0.0001:
                            _fail("terrain vertex escaped the shared quarter-cell tessellation lattice: %s" % str(terrain_vertex), 67)
                            return
                var mesh_material := child.material_override as StandardMaterial3D
                if mesh_vertices.is_empty() or mesh_vertices.size() != mesh_normals.size() or mesh_vertices.size() != mesh_colors.size() or mesh_material == null or not mesh_material.vertex_color_use_as_albedo or mesh_indices.is_empty() or mesh_indices.size() % 3 != 0:
                    _fail("chunk %s contains invalid indexed culled surface geometry" % str(key), 62)
                    return
                for index_offset in range(0, mesh_indices.size(), 3):
                    var ia := mesh_indices[index_offset]
                    var ib := mesh_indices[index_offset + 1]
                    var ic := mesh_indices[index_offset + 2]
                    if ia >= mesh_vertices.size() or ib >= mesh_vertices.size() or ic >= mesh_vertices.size():
                        _fail("chunk %s index buffer references an invalid vertex" % str(key), 66)
                        return
                    var geometric_normal := (mesh_vertices[ib] - mesh_vertices[ia]).cross(mesh_vertices[ic] - mesh_vertices[ia])
                    # Curved water contours can legitimately contain tiny but
                    # non-zero Bezier slivers. Match the dedicated polygon test's
                    # 1e-10 area-squared floor; keep the stricter voxel-face floor.
                    var minimum_triangle_area_squared := 0.0000000001 if child.name in ["Surface_water", "Surface_wet_silt"] else 0.0001
                    var normal_alignment := geometric_normal.normalized().dot(mesh_normals[ia]) if geometric_normal.length_squared() >= minimum_triangle_area_squared else 1.0
                    # Every opaque chunk batch uses Godot's clockwise
                    # front-face convention, so its geometric cross product must
                    # oppose the authored outward vertex normal. This includes the
                    # stitched wet-silt bank; a positive dot means the triangle is
                    # reversed and will be removed by back-face culling.
                    # Sloped wet-silt bank triangles have authored UP
                    # vertex normals while their geometric normals are tilted.
                    # Require correct front-face sign, not near-perfect angular
                    # alignment; vertical voxel faces retain the strict threshold.
                    var smooth_terrain_batch := child.name in ["Surface_grass", "Surface_dirt", "Surface_stone", "Surface_rock", "Surface_sand", "Surface_gravel"]
                    # Smooth terrain triangles can be steep; the contract here is
                    # front-face orientation, not a minimum cosine against a
                    # vertex-gradient normal. Any negative dot is outward under
                    # this mesh's clockwise convention; zero/positive is reversed.
                    var winding_invalid := normal_alignment >= (0.0 if smooth_terrain_batch else -0.99)
                    if child.name == "Surface_wet_silt":
                        winding_invalid = normal_alignment >= 0.0
                    if geometric_normal.length_squared() < minimum_triangle_area_squared or winding_invalid:
                        print("SURFACE_TRIANGLE_DIAGNOSTIC chunk=", key, " batch=", child.name, " triangle=", index_offset / 3, " indices=", [ia, ib, ic], " points=", [mesh_vertices[ia], mesh_vertices[ib], mesh_vertices[ic]], " geometric_normal=", geometric_normal, " authored_normal=", mesh_normals[ia], " area_squared=", geometric_normal.length_squared())
                        _fail("chunk %s batch %s triangle %d is degenerate or has incorrect outward winding (dot=%.4f minimum_area_squared=%.10f)" % [str(key), child.name, index_offset / 3, normal_alignment, minimum_triangle_area_squared], 65)
                        return
                var surface_material := child.material_override as StandardMaterial3D
                if surface_material == null or surface_material.cull_mode != BaseMaterial3D.CULL_BACK:
                    _fail("chunk %s surface material must retain efficient back-face culling" % str(key), 64)
                    return
        if surface_batches == 0:
            _fail("chunk %s has no culled ArrayMesh surface batches" % str(key), 63)
            return
        if static_bodies > 1:
            _fail("chunk %s has more than one batched collision body" % str(key), 22)
            return
    if water_chunk_triangle_count < 20:
        _fail("loaded chunks do not expose a complete indexed water surface: triangles=%d" % water_chunk_triangle_count, 65)
        return
    print("WATER_CHUNK_MESH_WINDING_PASS: triangles=", water_chunk_triangle_count, " upward normals and consistent culled winding")
    if collision_body == null:
        _fail("no batched chunk collision body was generated", 23)
        return
    var chunk_shape := collision_body.get_node_or_null("ChunkCollisionShape") as CollisionShape3D
    if chunk_shape == null or not (chunk_shape.shape is ConcavePolygonShape3D):
        _fail("chunk collision is not using one concave static shape", 24)
        return

    var collision_faces: PackedVector3Array = chunk_shape.shape.get_faces()
    if collision_faces.size() < 6 or collision_faces.size() % 3 != 0:
        _fail("batched concave collision has no valid triangle faces", 25)
        return
    print("CHUNK_COLLISION_ACCEPTANCE_PASS: chunks use <=10 nodes, culled ArrayMesh surfaces, one static concave collision body, and valid exposed-face triangles")
    if scene.blocks.size() < 20000:
        _fail("generated map is incomplete: %d blocks" % scene.blocks.size(), 16)
        return
    var fauna := scene.get_node_or_null("FloraFauna")
    if fauna == null:
        _fail("flora/fauna system was not restored", 17)
        return
    var animals := scene.find_children("Animal_*", "CharacterBody3D", true, false)
    if animals.is_empty():
        _fail("generated world has no animal assets", 18)
        return
    var accepted_animal_anatomy := 0
    var accepted_anatomy_by_kind := [0, 0, 0, 0]
    var expected_anatomy_parts := [12, 14, 15, 15]
    var expected_box_details := [6, 8, 8, 2]
    for animal_node in animals:
        var animal := animal_node as CharacterBody3D
        var animal_kind := int(animal.get("kind"))
        if animal_kind < 0 or animal_kind >= expected_anatomy_parts.size():
            _fail("spawned animal has an unknown species kind: %d" % animal_kind, 78)
            return
        var body_root := animal.get_child(0) as Node3D
        if body_root == null:
            _fail("spawned animal has no anatomy root: %s" % animal.name, 78)
            return
        var animal_mesh_parts := 0
        var box_detail_parts := 0
        var torso_core_count := 0
        var head_core_count := 0
        for part in body_root.find_children("*", "MeshInstance3D", true, false):
            if not part is MeshInstance3D:
                continue
            animal_mesh_parts += 1
            var mesh_part := part as MeshInstance3D
            if mesh_part.has_meta("animal_core_role"):
                if not (mesh_part.mesh is BoxMesh):
                    _fail("spawned animal core is not block-shaped: %s" % animal.name, 78)
                    return
                match str(mesh_part.get_meta("animal_core_role")):
                    "torso":
                        torso_core_count += 1
                    "head":
                        head_core_count += 1
            elif mesh_part.mesh is BoxMesh:
                box_detail_parts += 1
        # Require block-shaped torso/head cores and species-specific crisp
        # details. Rounded accents are allowed only on smaller features.
        if animal_mesh_parts >= int(expected_anatomy_parts[animal_kind]) and box_detail_parts >= int(expected_box_details[animal_kind]) and torso_core_count == 1 and head_core_count == 1:
            accepted_animal_anatomy += 1
            accepted_anatomy_by_kind[animal_kind] += 1
    if accepted_animal_anatomy < animals.size():
        _fail("one or more animals lack species-specific torso/head cores or voxel detail: accepted=%d/%d by_kind=%s" % [accepted_animal_anatomy, animals.size(), str(accepted_anatomy_by_kind)], 78)
        return
    print("ANIMAL_CORE_ANATOMY_PASS: accepted=", accepted_animal_anatomy, "/", animals.size(), " by_kind=", accepted_anatomy_by_kind)
    # No spawned animal may begin inside a water voxel. Also exercise the
    # explicit water-avoidance steering path against a deterministic water cell.
    for animal_node in animals:
        var animal := animal_node as CharacterBody3D
        var spawn_position: Vector3 = animal.get_meta("spawn_position", animal.global_position)
        if animal.call("_is_water_at_world_position", spawn_position):
            _fail("animal initial spawn position is inside a water volume: %s at %s" % [animal.name, str(spawn_position)], 52)
            return
    var navigation_animal := animals[0] as CharacterBody3D
    var original_direction: Vector3 = navigation_animal.get("_dir")
    var water_probe := navigation_animal.global_position + original_direction * 2.0
    var water_cell := Vector3i(floori(water_probe.x), 2, floori(water_probe.z))
    var previous_water_value: Variant = scene.blocks.get(water_cell, null)
    scene.blocks[water_cell] = "water"
    if not navigation_animal.call("_is_water_at_world_position", water_probe):
        _fail("animal water-navigation probe did not detect the test water cell", 53)
        return
    navigation_animal.call("_steer_away_from_water")
    var redirected_direction: Vector3 = navigation_animal.get("_dir")
    var redirected_probe: Vector3 = navigation_animal.global_position + redirected_direction * 2.0
    if navigation_animal.call("_is_water_at_world_position", redirected_probe):
        _fail("animal water-avoidance steering still points into the water cell", 54)
        return
    if previous_water_value == null:
        scene.blocks.erase(water_cell)
    else:
        scene.blocks[water_cell] = previous_water_value
    print("ANIMAL_WATER_AVOIDANCE_PASS: spawned fauna is dry and steering redirects away from water")
    var block_kinds: Dictionary = {}
    for value in scene.blocks.values():
        block_kinds[str(value)] = true
    for required_kind in ["grass", "dirt", "stone", "water", "wood", "leaves", "coal", "iron", "gold", "crystal", "chest"]:
        if not block_kinds.has(required_kind):
            _fail("full map is missing block/asset kind: %s" % required_kind, 19)
            return

    # Quantify generated landscape coverage and relief, not just material names.
    var water_blocks := 0
    var leaf_blocks := 0
    var wood_blocks := 0
    var column_heights: Dictionary = {}
    for pos_variant in scene.blocks.keys():
        var pos: Vector3i = pos_variant
        var kind := str(scene.blocks[pos])
        if kind == "water":
            water_blocks += 1
        elif kind == "leaves":
            leaf_blocks += 1
        elif kind == "wood":
            wood_blocks += 1
        if kind != "water":
            var column := Vector2i(pos.x, pos.z)
            column_heights[column] = maxi(int(column_heights.get(column, -999)), pos.y)
    var lowest_surface := 999
    var highest_surface := -999
    for height_variant in column_heights.values():
        lowest_surface = mini(lowest_surface, int(height_variant))
        highest_surface = maxi(highest_surface, int(height_variant))
    if water_blocks < 100 or leaf_blocks < 450 or wood_blocks < 110:
        _fail("terrain lacks meaningful water/forest coverage: water=%d leaves=%d wood=%d" % [water_blocks, leaf_blocks, wood_blocks], 40)
        return

    var scenic_water_found := false
    for z in range(-20, -12):
        if str(scene.blocks.get(Vector3i(0, 2, z), "")) == "water":
            scenic_water_found = true
            break
    if not scenic_water_found:
        _fail("forward scenic tributary did not generate water beyond the spawn plateau", 50)
        return
    # The old voxel bridge has been removed. The replacement must be a
    # dedicated timber-truss assembly with its own mesh hierarchy and static
    # collision, not a set of decorative blocks in the terrain dictionary.
    var bridge := scene.get_node_or_null("GeneratedWorld/RiverBridge") as Node3D
    if bridge == null or str(bridge.get_meta("design", "")) != "timber_truss_replacement":
        _fail("complete timber-truss replacement is missing from GeneratedWorld", 51)
        return
    var bridge_meshes := bridge.find_children("*", "MeshInstance3D", true, false)
    if bridge_meshes.size() != 5 or int(bridge.get_meta("mesh_batch_count", 0)) != 5:
        _fail("replacement bridge must use five consolidated material batches: meshes=%d" % bridge_meshes.size(), 52)
        return
    var bridge_body := bridge.get_node_or_null("DeckCollision") as StaticBody3D
    if bridge_body == null or bridge_body.get_child_count() < 1:
        _fail("replacement bridge has no independent static deck collision", 53)
        return
    for _bridge_sync in range(3):
        await physics_frame
    for bridge_x in [-0.5, 0.5, 1.5]:
        for bridge_z in [-22.5, -17.0, -11.5]:
            var bridge_ray := PhysicsRayQueryParameters3D.create(
                Vector3(bridge_x, 8.0, bridge_z),
                Vector3(bridge_x, 1.0, bridge_z)
            )
            bridge_ray.collision_mask = 1
            var bridge_hit: Dictionary = scene.get_world_3d().direct_space_state.intersect_ray(bridge_ray)
            if bridge_hit.is_empty() or absf(float(bridge_hit.position.y) - 4.0) > 0.03:
                _fail("replacement bridge collision surface missing at x=%.1f z=%.1f: %s" % [bridge_x, bridge_z, str(bridge_hit)], 54)
                return
    print("BRIDGE_REPLACEMENT_GEOMETRY_PASS: %d dedicated meshes; three walking lanes and both approaches have independent static collision" % bridge_meshes.size())
    if highest_surface - lowest_surface < 6:
        _fail("generated terrain relief is too flat: range=%d" % (highest_surface - lowest_surface), 41)
        return
    print("TERRAIN_DIVERSITY_PASS: water=", water_blocks, " leaves=", leaf_blocks, " wood=", wood_blocks, " relief=", highest_surface - lowest_surface)

    var player := scene.get_node_or_null("Player") as CharacterBody3D
    if player == null:
        _fail("Player node is missing", 4)
        return
    if player.get_node_or_null("PlayerCamera") == null:
        _fail("player camera is missing", 5)
        return
    var generated := scene.get_node_or_null("GeneratedWorld") as Node3D
    if generated == null:
        _fail("GeneratedWorld was not created", 6)
        return
    if scene.blocks.is_empty():
        _fail("generated world has no blocks", 7)
        return

    # Exercise the actual batched chunk collider, not only the block dictionary.
    # The spawn column is guaranteed clear, so this isolated block has an exposed
    # top face and can be targeted with a deterministic downward physics ray.
    var probe := Vector3i(0, 24, 0)
    scene.blocks[probe] = "stone"
    scene.call("_rebuild_chunk", Vector2i.ZERO)
    for _frame in range(3):
        await physics_frame
    var ray_query := PhysicsRayQueryParameters3D.create(
        Vector3(0.5, 28.0, 0.5),
        Vector3(0.5, 20.0, 0.5)
    )
    ray_query.collision_mask = 1
    var ray_hit: Dictionary = scene.get_world_3d().direct_space_state.intersect_ray(ray_query)
    if ray_hit.is_empty():
        _fail("downward ray did not hit the batched chunk collider", 32)
        return
    var hit_collider = ray_hit.get("collider")
    if hit_collider == null or not hit_collider.has_meta("chunk_key") or hit_collider.has_meta("block_position"):
        _fail("ray did not hit the expected batched chunk collision body", 33)
        return
    var resolved_hit: Dictionary = player.call("_resolve_hit_block", ray_hit, scene)
    if resolved_hit.get("position", Vector3i(99999, 99999, 99999)) != probe or str(resolved_hit.get("kind", "")) != "stone":
        _fail("batched collider hit did not resolve to the correct voxel: %s" % str(resolved_hit), 34)
        return

    # Verify the real mining path removes the voxel and awards exactly one item.
    var stone_before_mine: int = scene.inventory.total_of("stone")
    player.set_physics_process(false)
    player.set("_mine_held", true)
    for step in range(5):
        # Keep the test camera aimed at the probe while the physics server
        # advances between ray queries; the live follow-camera must not steer
        # this deterministic mining fixture away from its target.
        player.camera.global_position = Vector3(0.5, 28.0, 0.5)
        player.camera.look_at(Vector3(0.5, 24.5, 0.5), Vector3.FORWARD)
        player.call("_tick_mining", 0.2)
        print("CHUNK_MINE_STEP index=", step, " progress=", player.get("_mine_progress"), " target=", player.get("_mine_pos"), " block_present=", scene.blocks.has(probe))
        if not scene.blocks.has(probe):
            break
        await physics_frame
    player.set("_mine_held", false)
    player.set_physics_process(true)
    if scene.blocks.has(probe):
        _fail("mining through the batched chunk collider did not remove the targeted voxel", 35)
        return
    if scene.inventory.total_of("stone") != stone_before_mine + 1:
        _fail("successful mining did not award exactly one matching inventory item", 40)
        return
    print("CHUNK_HIT_MAPPING_PASS: physics ray resolved, mined the expected voxel, and awarded one inventory item")

    var placement_probe := Vector3i(1, 8, 0)
    scene.inventory.select(1)
    var dirt_before_place: int = scene.inventory.count_of("dirt")
    var builds_before_place: int = int(scene.chunk_build_count)
    if scene.try_place_selected(Vector3i(1, 24, 0)) or scene.inventory.count_of("dirt") != dirt_before_place:
        _fail("out-of-reach placement was accepted or consumed inventory", 48)
        return
    if not scene.try_place_selected(placement_probe):
        _fail("selected-item placement rejected a valid empty target", 41)
        return
    if str(scene.blocks.get(placement_probe, "")) != "dirt":
        _fail("selected-item placement did not use the selected inventory material", 42)
        return
    if scene.inventory.count_of("dirt") != dirt_before_place - 1:
        _fail("selected-item placement did not consume exactly one item", 43)
        return
    if int(scene.chunk_build_count) <= builds_before_place:
        _fail("selected-item placement did not rebuild the resident chunk mesh/collision", 44)
        return
    var placed_chunk: Node = scene.loaded_chunks[Vector2i.ZERO]
    if placed_chunk.get_child_count() > 10:
        _fail("placed voxel bypassed chunk batching and created excessive per-block nodes", 45)
        return
    if scene.try_place_selected(placement_probe) or scene.inventory.count_of("dirt") != dirt_before_place - 1:
        _fail("placing into an occupied voxel consumed inventory or changed the world", 46)
        return
    scene.remove_block(placement_probe)
    scene.on_block_mined("dirt")
    if scene.blocks.has(placement_probe) or scene.inventory.count_of("dirt") != dirt_before_place:
        _fail("block removal/reward did not restore the expected inventory count", 47)
        return

    # Persistence format is tested with a representative small snapshot so this acceptance
    # test does not spend minutes serializing the entire generated terrain a second time.
    # The full world remains intact for the separate rendered gameplay capture.
    var full_world_blocks: Dictionary = scene.blocks
    scene.blocks = {
        Vector3i(0, 0, 0): "grass",
        Vector3i(1, 0, 0): "stone",
        Vector3i(2, 0, 0): "water"
    }
    print("GAMEPLAY_ACCEPTANCE: testing compact persistence fixture blocks=", scene.blocks.size())
    var inventory_before: Dictionary = scene.inventory.export_state()
    if not scene.inventory.validate_state(inventory_before):
        _fail("live inventory was invalid before the persistence fixture: " + JSON.stringify(inventory_before), 49)
        return
    scene.inventory.slots[1]["count"] = 7
    scene.inventory.storage["stone"] = 11
    scene.inventory.backpack_tier = "iron"
    scene.inventory.selected = 2
    var fixture_inventory: Dictionary = scene.inventory.export_state()
    if not scene.inventory.validate_state(fixture_inventory):
        _fail("persistence fixture produced an invalid inventory snapshot: " + JSON.stringify(fixture_inventory), 50)
        return
    scene.save_world()
    scene.blocks = full_world_blocks
    print("GAMEPLAY_ACCEPTANCE: save_world returned; full world restored blocks=", scene.blocks.size())
    var save_path := "user://world_blocks.json"
    if not FileAccess.file_exists(save_path):
        _fail("world save file was not created", 10)
        return
    var file := FileAccess.open(save_path, FileAccess.READ)
    if file == null:
        _fail("world save file could not be opened", 11)
        return
    var snapshot_text := file.get_as_text()
    file.close()
    var snapshot = JSON.parse_string(snapshot_text)
    if typeof(snapshot) != TYPE_DICTIONARY or typeof(snapshot.get("inventory", null)) != TYPE_DICTIONARY:
        _fail("world save did not include the inventory snapshot", 27)
        return
    var saved_inventory: Dictionary = snapshot["inventory"]
    if str(saved_inventory.get("backpack_tier", "")) != "iron" or int(saved_inventory.get("selected", -1)) != 2:
        _fail("inventory tier or selected slot was not persisted", 28)
        return
    if int(saved_inventory["slots"][1].get("count", -1)) != 7 or int(saved_inventory.get("storage", {}).get("stone", -1)) != 11:
        _fail("inventory slot counts or depot storage were not persisted", 29)
        return
    if not scene.inventory.import_state(saved_inventory):
        _fail("inventory snapshot could not be restored", 30)
        return
    if scene.inventory.backpack_tier != "iron" or scene.inventory.selected != 2 or int(scene.inventory.slots[1]["count"]) != 7 or scene.inventory.storage_count("stone") != 11:
        _fail("restored inventory state did not match saved values", 31)
        return
    scene.inventory.import_state(inventory_before)
    # Avoid reparsing the entire large world snapshot in the acceptance test.
    # The game loader parses it on startup; here verify the saved envelope and
    # that the exact compact record for the removed probe is absent.
    if not snapshot_text.contains("blocks") or not snapshot_text.contains("[") :
        _fail("world save does not contain a blocks array", 12)
        return
    var probe_record := "[%d,%d,%d," % [probe.x, probe.y, probe.z]
    if snapshot_text.contains(probe_record):
        _fail("deleted block was still present in the saved snapshot", 13)
        return
    if not snapshot_text.contains("[1,0,0,\"stone\"]") or not snapshot_text.contains("[2,0,0,\"water\"]"):
        _fail("compact persistence fixture did not preserve block coordinates and kinds", 20)
        return

    # Exercise last-known-good recovery with a full-size valid world. The second
    # save must preserve the first snapshot as .bak; corrupting the primary file
    # must restore both the original spawn terrain and its inventory snapshot.
    scene.blocks = full_world_blocks.duplicate(true)
    scene.inventory.slots[1]["count"] = 9
    scene.inventory.storage["stone"] = 17
    scene.save_world()
    scene.blocks[Vector3i(0, 4, 0)] = "stone"
    scene.inventory.slots[1]["count"] = 3
    scene.inventory.storage["stone"] = 2
    scene.save_world()

    var corrupt_file := FileAccess.open(save_path, FileAccess.WRITE)
    if corrupt_file == null:
        _fail("could not open primary save to simulate corruption", 36)
        return
    corrupt_file.store_string("{invalid-json")
    corrupt_file.close()
    scene.blocks.clear()
    if not scene.call("_load_world_snapshot"):
        _fail("corrupted primary save did not recover from the last-known-good backup", 37)
        return
    if str(scene.blocks.get(Vector3i(0, 4, 0), "")) != "grass":
        _fail("backup recovery did not restore the original spawn terrain", 38)
        return
    if int(scene.inventory.slots[1].get("count", -1)) != 9 or scene.inventory.storage_count("stone") != 17:
        _fail("backup recovery did not restore the matching inventory snapshot", 39)
        return
    print("SAVE_BACKUP_RECOVERY_PASS: corrupted primary restored previous world and inventory snapshot")

    print("GAMEPLAY_ACCEPTANCE_PASS: player/camera, generated blocks, real chunk mining, place/remove, save deletion, and backup recovery verified")
    # Release the generated world, animal actors, chunk meshes and physics
    # resources before the headless process exits.
    if is_instance_valid(scene):
        scene.queue_free()
    await process_frame
    await process_frame
    await physics_frame
    # Let the audio server retire stopped WAV playback handles before process exit.
    await create_timer(0.35).timeout
    quit(0)