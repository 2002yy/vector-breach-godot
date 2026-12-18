extends Node

const MAIN_SCENE = preload("res://scenes/Main.tscn")
const ACTOR_SCENE = preload("res://scenes/combat/TacticalActor.tscn")
const MatchExperience = preload("res://scripts/tests/MatchExperienceFixtures.gd")
const LazyLoad = preload("res://scripts/tests/LazyLoadFixtures.gd")
const C4ExplosionTests = preload("res://scripts/tests/C4ExplosionFixtures.gd")
const SpectatorPanelTests = preload("res://scripts/tests/SpectatorPanelFixtures.gd")
const RadarInformationTests = preload("res://scripts/tests/RadarInformationFixtures.gd")

var _failures: PackedStringArray = []
var _passes: int = 0

func _test_spectator_lifecycle() -> void:
	await MatchExperience.spectator_lifecycle(self)
	await MatchExperience.spectator_boundaries(self)

func _test_purchases_and_help() -> void:
	await MatchExperience.purchases_and_help(self)

func _test_lobby_controls() -> void:
	await MatchExperience.lobby_controls(self)

func _test_training_mode() -> void:
	var main := _instantiate_main()
	await _await_main_ready()
	main.call("_on_map_selected", main.call("find_level_option_index", "training-range"))
	await main.call("_on_start_pressed")
	_assert_true(not GameState.match_active, "training must not start a scored match")
	_assert_equal(RoundManager.state, RoundManager.RoundState.LIVE, "training must begin immediately")
	RoundManager.call("_process", 2000.0)
	_assert_equal(RoundManager.state, RoundManager.RoundState.LIVE, "training must have no round timeout")
	var weapons = main.get_node("WeaponSystem")
	var states: Array = weapons.get("_weapon_states")
	states[0]["ammo_in_mag"] = 2
	states[0]["ammo_reserve"] = 0
	weapons.call("refill_training_reserve")
	_assert_equal(states[0]["ammo_in_mag"], 2, "infinite reserve must preserve magazine and normal reload discipline")
	_assert_true(int(states[0]["ammo_reserve"]) > 0, "training reserves must replenish")
	var knife_key := InputEventKey.new()
	knife_key.keycode = KEY_3
	knife_key.physical_keycode = KEY_3
	knife_key.pressed = true
	main.call("_unhandled_input", knife_key)
	_assert_equal(String(main.get_node("TacticalEquipment").get("equipped")), "knife", "training shortcuts must not swallow normal equipment keys")
	var rifle_key := InputEventKey.new()
	rifle_key.keycode = KEY_1
	rifle_key.physical_keycode = KEY_1
	rifle_key.pressed = true
	main.call("_unhandled_input", rifle_key)
	_assert_equal(String(main.get_node("TacticalEquipment").get("equipped")), "firearm", "normal weapon selection must work in training")
	var equipment = main.get_node("TacticalEquipment")
	(equipment.get("grenade_counts") as Dictionary)["he_grenade"] = 0
	main.call("_training_supply")
	_assert_equal(int(equipment.get("grenade_counts")["he_grenade"]), 1, "training must replenish grenades")
	GameState.register_hit(true, "knife", "CT")
	_assert_equal(GameState.player_money, 0, "training hits must not award match economy")
	for target in main.get_node("CombatSandbox").get_children():
		target.call("apply_hitscan_damage", 1000, target.global_position)
	main.call("_tick_training", 2.1)
	await get_tree().physics_frame
	_assert_equal(main.get_node("CombatSandbox").get_child_count(), 3, "killed targets must automatically respawn")
	_assert_equal(get_tree().get_nodes_in_group("weapon_pickups").size(), 0, "repeated training resets must not accumulate target weapon drops")
	var reset := InputEventKey.new()
	reset.keycode = KEY_F5
	reset.pressed = true
	var training_player = main.get_node("Player")
	training_player.call("apply_explosive_damage", 30)
	training_player.call("apply_flash_effect", 1.0, 3.0)
	GameState.record_scoreboard_damage("你", "T", {"hit":true,"killed":true,"target_name":"训练靶","target_team":"CT"})
	main.call("_unhandled_input", reset)
	_assert_equal(int(main.get("training_telemetry").call("get_snapshot")["shots"]), 0, "F5 must clear training statistics")
	_assert_equal(GameState.player_health, 100, "F5 must heal actual self-damage")
	_assert_equal(float(training_player.call("get_flash_intensity")), 0.0, "respawn must clear old flash blindness")
	for row in GameState.unit_scoreboard.values():
		_assert_true(int(row.get("kills",0)) == 0 and int(row.get("hits",0)) == 0 and int(row.get("deaths",0)) == 0, "F5 must clear Tab scoreboard statistics as well as aggregate counters")
	training_player.call("apply_explosive_damage", 1000)
	await get_tree().process_frame
	await get_tree().physics_frame
	_assert_equal(GameState.player_health, 100, "death must defer a healthy training respawn")
	_assert_true(not bool(training_player.get("is_dead")) and bool(training_player.get("controls_enabled")) and bool(training_player.get("movement_enabled")), "death reset must restore living movement controls")
	var leave := InputEventKey.new()
	leave.keycode = KEY_F7
	leave.pressed = true
	main.call("_unhandled_input", leave)
	_assert_true(not bool(main.get("game_started")) and bool(main.get("menu_open")), "F7 must return to selectable menu")
	main.call("_on_map_selected", main.call("find_level_option_index", "gatehouse"))
	await main.call("_on_start_pressed")
	_assert_true(GameState.match_active, "normal match must start after training")
	_assert_equal(GameState.player_money, 800, "normal match must restore pistol-round economy")
	_assert_equal(String(equipment.get("equipped")), "firearm", "training equipment must not leak into a match")
	_assert_equal(int(equipment.get("grenade_counts")["he_grenade"]), 0, "training grenades must not leak")
	main.call("_on_player_ready")
	var time_before := RoundManager.time_remaining
	RoundManager.call("_process", 1.0)
	_assert_true(RoundManager.time_remaining < time_before, "match timer must resume after training")
	await _cleanup_main(main)

func _test_knife_backstab() -> void:
	var main := _instantiate_main()
	await get_tree().physics_frame
	main.set_process(false)
	for bot in main.get_node("CombatSandbox").get_children():
		bot.queue_free()
	var player: CharacterBody3D = main.get_node("Player")
	player.set_physics_process(false)
	player.global_position = Vector3(0, 15, 0)
	player.rotation = Vector3.ZERO
	var camera: Camera3D = player.call("get_camera_node")
	camera.rotation = Vector3.ZERO
	var victim: CharacterBody3D = ACTOR_SCENE.instantiate()
	main.add_child(victim)
	victim.set_physics_process(false)
	victim.team = "CT" if GameState.player_team == "T" else "T"
	victim.current_health = 1000
	victim.current_armor = 0
	victim.global_position = camera.global_position + Vector3.FORWARD * 1.35
	var equipment = main.get_node("TacticalEquipment")
	await get_tree().physics_frame
	var rear: Dictionary = equipment.call("_knife_attack", player, true)
	_assert_equal(int(rear.get("damage", 0)), 195, "rear heavy stab must deal three times base through the real hit resolver")
	_assert_true(bool(rear.get("backstab", false)), "rear contact should be tagged")
	_assert_true(String(main.get_node("HitFeedbackLayer/BottomMessage").text).contains("背刺"), "backstab must produce visible contact feedback")
	victim.rotation.y = PI
	var front: Dictionary = equipment.call("_knife_attack", player, true)
	_assert_equal(int(front.get("damage", 0)), 65, "front heavy stab must retain base damage")
	victim.rotation.y = PI / 2
	var side: Dictionary = equipment.call("_knife_attack", player, false)
	_assert_equal(int(side.get("damage", 0)), 40, "side contact must not count as backstab")
	var wall := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(3, 3, 0.1)
	shape.shape = box
	wall.add_child(shape)
	main.add_child(wall)
	wall.global_position = camera.global_position + Vector3.FORWARD * 0.5
	await get_tree().physics_frame
	var before: int = victim.current_health
	equipment.call("_knife_attack", player, true)
	_assert_equal(victim.current_health, before, "backstab must never pass through a wall")
	await _cleanup_main(main)

func _ready() -> void:
	if "--objective-owner-only" in OS.get_cmdline_user_args():
		await _run_test(
			"buy_page_ready_and_pause_contract", _test_buy_page_ready_and_pause_contract
		)
		await get_tree().process_frame
		await get_tree().process_frame
	elif "--c4-prompts-only" in OS.get_cmdline_user_args():
		await _run_test("c4_slot_and_context_prompt_guards", _test_c4_prompts)
		await get_tree().process_frame
		await get_tree().process_frame
	elif "--radar-information-only" in OS.get_cmdline_user_args():
		await _run_test(
			"radar_information_and_view_pose", func() -> void: await RadarInformationTests.run(self)
		)
		await get_tree().process_frame
		await get_tree().process_frame
	elif "--official-assets-only" in OS.get_cmdline_user_args():
		await _run_test("character_profiles_settings_and_native_hands", _test_character_profiles)
		await _run_test(
			"official_equipment_team_switch_reload_pause_and_c4_fallback",
			_test_official_equipment_contract
		)
	else:
		await _run_all_tests()
	if _failures.is_empty():
		print("[MainStateFlowTests] PASS (%d tests)" % _passes)
		get_tree().quit(0)
		return

	push_error(
		"[MainStateFlowTests] FAIL (%d/%d failed)" % [_failures.size(), _passes + _failures.size()]
	)
	for failure in _failures:
		push_error("  - %s" % failure)
	get_tree().quit(1)


func _run_all_tests() -> void:
	await _run_test(
		"menu_selection_is_lazy_and_start_is_single_with_failure_recovery", _test_lazy_loading
	)
	await _run_test("lobby_card_selection_guide_tabs_and_camera_restore", _test_lobby_controls)
	await _run_test(
		"teammate_spectator_lifecycle_and_information_boundary", _test_spectator_lifecycle
	)
	await _run_test(
		"primary_purchase_replacement_grenade_capacity_and_expanded_help", _test_purchases_and_help
	)
	await _run_test("independent_training_resupply_reset_and_match_isolation", _test_training_mode)
	await _run_test("knife_backstab_uses_contact_facing_and_real_occlusion", _test_knife_backstab)
	await _run_test(
		"initial_boot_shows_menu_and_default_map", _test_initial_boot_shows_menu_and_default_map
	)
	await _run_test(
		"classic_layout_is_frozen_and_rejects_changed_assets", _test_frozen_classic_layout
	)
	await _run_test(
		"new_classic_maps_keep_competitive_buy_and_frozen_layout_contract", _test_classic_catalog
	)
	await _run_test("paused_match_can_return_to_map_selection", _test_return_to_maps)

	await _run_test(
		"squad_economy_includes_player_and_help_matches_loadout",
		_test_squad_economy_includes_player_and_help_matches_loadout
	)
	await _run_test(
		"map_selection_updates_game_state_and_menu_copy",
		_test_map_selection_updates_game_state_and_menu_copy
	)
	await _run_test(
		"start_game_enters_freeze_buy_state", _test_start_game_transitions_to_live_state
	)
	await _run_test("buy_page_ready_and_pause_contract", _test_buy_page_ready_and_pause_contract)
	await _run_test("planted_bomb_outlives_attackers", _test_planted_bomb_outlives_attackers)
	await _run_test(
		"pause_then_resume_restores_live_state", _test_pause_then_resume_restores_live_state
	)
	await _run_test(
		"level_environment_overrides_restore_defaults",
		_test_level_environment_overrides_restore_defaults
	)
	await _run_test(
		"weapon_view_model_tracks_switch_and_shot", _test_weapon_view_model_tracks_switch_and_shot
	)
	await _run_test("player_scale_matches_cs_reference", _test_player_scale_matches_cs_reference)
	await _run_test(
		"player_input_maps_to_local_forward_and_right",
		_test_player_input_maps_to_local_forward_and_right
	)
	await _run_test(
		"player_counter_strafe_and_air_control_are_bounded",
		_test_player_counter_strafe_and_air_control_are_bounded
	)
	await _run_test(
		"tactical_movement_solver_has_sharp_stops_and_bounded_air_control",
		_test_tactical_movement_solver_has_sharp_stops_and_bounded_air_control
	)
	await _run_test(
		"classic_shift_walk_and_settings_apply", _test_classic_shift_walk_and_settings_apply
	)
	await _run_test(
		"bot_configuration_settings_ui_and_persistence", _test_bot_configuration_settings
	)
	await _run_test(
		"player_traverses_authored_height_step", _test_player_traverses_authored_height_step
	)
	await _run_test(
		"player_uses_crouch_hull_without_double_jump",
		_test_player_uses_crouch_hull_without_double_jump
	)
	await _run_test(
		"player_clears_classic_cs_height_tiers", _test_player_clears_classic_cs_height_tiers
	)
	await _run_test(
		"rotating_radar_tracks_bounds_targets_and_heading",
		_test_rotating_radar_tracks_bounds_targets_and_heading
	)
	await _run_test(
		"radar_information_and_view_pose", func() -> void: await RadarInformationTests.run(self)
	)
	await _run_test(
		"movement_and_radar_scale_are_map_invariant",
		_test_movement_and_radar_scale_are_map_invariant
	)
	await _run_test(
		"ladder_water_and_tactical_actors_are_runtime_systems",
		_test_ladder_water_and_tactical_actors_are_runtime_systems
	)
	await _run_test(
		"combat_audio_tracks_shot_hit_reload_and_switch",
		_test_combat_audio_tracks_shot_hit_reload_and_switch
	)
	await _run_test(
		"scoreboard_kill_feed_and_training_summary_work",
		_test_scoreboard_kill_feed_and_training_summary_work
	)
	await _run_test(
		"player_mouse_look_bypasses_gui_consumption",
		_test_player_mouse_look_bypasses_gui_consumption
	)
	await _run_test("pause_menu_blocks_combat_commands", _test_pause_menu_blocks_combat_commands)
	await _run_test("freeze_allows_weapon_management", _test_freeze_allows_weapon_management)
	await _run_test(
		"economy_escalates_losses_and_caps_money", _test_economy_escalates_losses_and_caps_money
	)
	await _run_test(
		"knife_and_grenade_equipment_are_actionable",
		_test_knife_and_grenade_equipment_are_actionable
	)
	await _run_test("heavy_stab_has_contact_damage_range_and_shared_cooldown", _test_heavy_stab)
	await _run_test(
		"pending_equipment_use_cancels_on_switch_and_pause", _test_pending_use_cancellation
	)
	await _run_test("character_profiles_settings_and_native_hands", _test_character_profiles)
	await _run_test(
		"official_equipment_team_switch_reload_pause_and_c4_fallback",
		_test_official_equipment_contract
	)
	await _run_test("hands_animate_joints_and_cancel_objective_reload", _test_hands_actions)
	await _run_test("sleeves_follow_wrist_without_duplicate_weapon_arms", _test_sleeve_contacts)
	await _run_test(
		"reload_animation_pauses_and_equipment_switch_cancels_ammo_load",
		_test_reload_pause_and_cancel
	)
	await _run_test(
		"equipment_models_follow_inventory_and_same_gun_reselection", _test_equipment_models
	)
	await _run_test("c4_slot_and_context_prompt_guards", _test_c4_prompts)
	await _run_test("bot_c4_pickup_cannot_duplicate_player_carrier", _test_bot_c4_ownership)
	await _run_test("c4_ai_hint_distinguishes_enemy_and_ally", _test_c4_ai_hint)
	await _run_test(
		"player_damage_tags_and_death_ends_round", _test_player_damage_tags_and_death_ends_round
	)
	await _run_test("buy_plant_defuse_round_loop", _test_buy_plant_defuse_round_loop)
	await _run_test("c4_blast_damage_precedes_terminal_record_and_result", _test_c4_explosion)
	await _run_test("spectator_roster_number_keys_clutch_and_terminal_ui", _test_spectator_panel)


func _run_test(test_name: String, callable: Callable) -> void:
	var failed_before: int = _failures.size()
	print("[MainStateFlowTests] START %s" % test_name)
	await callable.call()
	if _failures.size() == failed_before:
		_passes += 1
		print("[MainStateFlowTests] PASS %s" % test_name)

func _assert_true(condition: bool, message: String) -> void:
	if condition:
		return
	_failures.append(message)

func _assert_equal(actual: Variant, expected: Variant, message: String) -> void:
	if actual == expected:
		return
	_failures.append("%s | expected=%s actual=%s" % [message, str(expected), str(actual)])

func _assert_vec3_close(actual: Vector3, expected: Vector3, epsilon: float, message: String) -> void:
	if actual.distance_to(expected) <= epsilon:
		return
	_failures.append("%s | expected=%s actual=%s epsilon=%s" % [message, str(expected), str(actual), str(epsilon)])

func _assert_vec2_close(actual: Vector2, expected: Vector2, epsilon: float, message: String) -> void:
	if actual.distance_to(expected) <= epsilon:
		return
	_failures.append("%s | expected=%s actual=%s epsilon=%s" % [message, str(expected), str(actual), str(epsilon)])

func _assert_float_close(actual: float, expected: float, epsilon: float, message: String) -> void:
	if is_equal_approx(actual, expected) or absf(actual - expected) <= epsilon:
		return
	_failures.append("%s | expected=%s actual=%s epsilon=%s" % [message, str(expected), str(actual), str(epsilon)])

func _test_lazy_loading() -> void:
	await LazyLoad.run(self)

func _test_c4_explosion() -> void:
	await C4ExplosionTests.run(self)

func _test_spectator_panel() -> void:
	await SpectatorPanelTests.run(self)

func _instantiate_main(with_level := true) -> Node3D:
	GameState.reset_runtime_state()
	GameState.set_menu_state(true)
	GameState.set_game_started(false)
	RoundManager.set_warmup()
	var main: Node3D = MAIN_SCENE.instantiate()
	add_child(main)
	# Physics/combat fixtures explicitly prepare a world; boot/menu cases opt out.
	if with_level:
		main.get_node("Level").call("load_level", "gatehouse")
		main.get_node("Player").call("reset_to_spawn")
		main.get_node("Player").set_physics_process(true)
	main.call("_on_team_selected", "T")
	return main

func _cleanup_main(main: Node3D) -> void:
	main.queue_free()
	await get_tree().physics_frame
	await get_tree().process_frame

func _await_main_ready() -> void:
	await get_tree().physics_frame
	await get_tree().process_frame
	await get_tree().process_frame

func _test_initial_boot_shows_menu_and_default_map() -> void:
	var main: Node3D = _instantiate_main(false)
	await _await_main_ready()

	var start_menu: CanvasLayer = main.get_node("StartMenu")
	var map_select: OptionButton = start_menu.get_node("MenuPanel/Margin/VBox/Controls/MapRow/MapSelect")
	var menu_panel: PanelContainer = start_menu.get_node("MenuPanel")
	var title_label: Label = start_menu.get_node("MenuPanel/Margin/VBox/Title")
	var start_button: Button = start_menu.get_node("MenuPanel/Margin/VBox/Buttons/StartButton")
	var resume_button: Button = start_menu.get_node("MenuPanel/Margin/VBox/Buttons/ResumeButton")
	var description_label: RichTextLabel = start_menu.get_node("MenuPanel/Margin/VBox/Description")
	var level: Node3D = main.get_node("Level")
	var status_panel: CanvasLayer = main.get_node("StatusPanel")

	_assert_true(bool(main.get("menu_open")), "main should start with menu open")
	_assert_true(not bool(main.get("game_started")), "main should start before gameplay begins")
	_assert_true(start_menu.visible, "start menu should be visible on boot")
	_assert_equal(map_select.item_count, 3, "game menu should expose the match, showcase and independent training range")
	_assert_equal((main.get("level_options") as Array).size(), 6, "five existing maps plus the independent training range should be available without local references")
	_assert_equal(title_label.text, "矢量突袭", "menu should expose a concise localized tactical title")
	_assert_equal(start_button.text, "开始 3 对 3 比赛", "primary map should clearly start a match")
	_assert_float_close(menu_panel.anchor_bottom, 1.0, 0.001, "menu panel should remain a full-height left navigation surface")
	_assert_equal(map_select.get_selected_id(), 2, "filtered menu must preserve the Gatehouse source index")
	_assert_true(not start_menu.get_node("PlayerHelp").visible, "boot should keep help collapsed")
	var help_key := InputEventKey.new()
	help_key.keycode = KEY_F1
	help_key.pressed = true
	main.call("_unhandled_input", help_key)
	_assert_true(
		start_menu.get_node("PlayerHelp").visible,
		"F1 should expose menu controls and pistol-round rules"
	)
	main.call("_unhandled_input", help_key)
	_assert_true(not start_menu.get_node("PlayerHelp").visible, "F1 should collapse menu help")
	start_menu.set("_show_archive", true)
	start_menu.call("_refresh_map_options")
	_assert_equal(map_select.item_count, 3, "developer menu should contain only regression maps")
	for index in range(map_select.item_count):
		_assert_true(map_select.get_item_id(index) in [0, 1, 3], "developer menu must exclude game maps")
	_assert_true(not start_menu.get_node("SettingsPanel").visible, "settings must be collapsed on boot")
	start_menu.call("_toggle_settings", true)
	_assert_true(start_menu.get_node("SettingsPanel").visible, "settings should open separately")
	_assert_true(not start_menu.get_node("PlayerHelp").visible, "settings must not overlap controls")
	start_menu.call("_toggle_settings", false)
	_assert_true(not start_menu.get_node("PlayerHelp").visible, "closing settings must keep help collapsed")
	var local_options: Array = (main.get("level_options") as Array).duplicate(true)
	local_options.append({"id": "dustline-depths", "name": "沙线深层"})
	local_options.append({"id": "dustline-depths-original-local", "name": "沙线原始材质"})
	start_menu.set("_show_archive", false)
	start_menu.call("set_map_options", local_options, 2)
	_assert_equal(map_select.item_count, 5, "available classic research variants and training must be visible without enabling test maps")
	_assert_equal(map_select.get_item_id(3), 6, "classic map source id must survive menu filtering")
	_assert_true(map_select.get_item_text(3).contains("经典研究"), "classic playable research maps must not be labeled as tests")
	_assert_true(not resume_button.visible, "resume button should stay hidden before the first run")
	_assert_true(not status_panel.visible, "debug status panel should be hidden by default")
	_assert_equal(String(GameState.current_level_id), "gatehouse", "boot should sync the active 3v3 map id into GameState")
	_assert_true(String(GameState.current_level_name).contains("门厅区"), "boot should expose the localized Gatehouse name")
	_assert_true(description_label.text.contains("门厅区"), "menu description should render the Gatehouse copy")
	_assert_true((level.call("get_current_level_data") as Dictionary).is_empty(), "boot should not load any level data")
	_assert_equal(level.get_node("VisualRoot").get_child_count(), 0, "boot should use a static preview without instantiating a map")
	_assert_equal(String(RoundManager.get_state_name()), "Warmup", "boot should leave round manager in warmup/menu state")

	await _cleanup_main(main)

func _test_map_selection_updates_game_state_and_menu_copy() -> void:
	var main: Node3D = _instantiate_main(false)
	await _await_main_ready()

	var start_menu: CanvasLayer = main.get_node("StartMenu")
	var map_select: OptionButton = start_menu.get_node("MenuPanel/Margin/VBox/Controls/MapRow/MapSelect")
	var description_label: RichTextLabel = start_menu.get_node("MenuPanel/Margin/VBox/Description")
	var reforged_index := int(main.call("find_level_option_index", "foundry-reforged"))
	_assert_true(reforged_index >= 0, "Foundry Reforged should be available as a shipped map")
	if reforged_index < 0:
		await _cleanup_main(main)
		return
	map_select.select(map_select.get_item_index(reforged_index))
	map_select.item_selected.emit(map_select.selected)
	await get_tree().process_frame

	_assert_equal(int(main.get("selected_level_index")), reforged_index, "main should store the newly selected level index")
	_assert_equal(String(GameState.current_level_id), "foundry-reforged", "selecting Reforged should update GameState level id")
	_assert_true(String(GameState.current_level_name).contains("\u91cd\u6784"), "selecting Reforged should update GameState level name")
	_assert_true(description_label.text.contains("\u91cd\u6784"), "menu description should update to the Reforged copy")

	await _cleanup_main(main)

func _test_squad_economy_includes_player_and_help_matches_loadout() -> void:
	for start_team in ["T", "CT"]:
		var main: Node3D = _instantiate_main()
		await _await_main_ready()
		main.call("_on_team_selected", start_team)
		await main.call("_on_start_pressed")
		GameState.player_money = 3200
		var sandbox := main.get_node("CombatSandbox")
		for actor in sandbox.get_children():
			actor.get_node("TacticalBotBrain").set("ai_money", 2900)
		sandbox.call("_sync_team_economy")
		for actor in sandbox.get_children():
			var brain := actor.get_node("TacticalBotBrain")
			var expected_money := 9000 if String(actor.get("team")) == start_team else 8700
			_assert_equal(int(brain.get("team_money")), expected_money, "player squad economy must count all three participants on either side")
			_assert_equal(String(brain.get("_current_weapon_id")), "pistol", "real opening AI weapon must match the visible pistol")
			_assert_true(not bool(brain.call("_weapon_is_owned", "rifle")), "opening AI must not own a hidden free rifle")
		main.call("_update_ui", true)
		var hud := main.get_node("CombatHud")
		_assert_true((hud.get("_controls_hint") as Label).text.contains("2700"), "freeze HUD should explain rifle price")
		var help_key := InputEventKey.new()
		help_key.keycode = KEY_F1
		help_key.pressed = true
		main.call("_unhandled_input", help_key)
		var buy := hud.get_node("HudRoot/BuyMenu")
		_assert_true(
			(buy.get("_help_copy") as Control).visible, "F1 opens inline buying explanation"
		)
		_assert_true(
			not (hud.get("_player_help") as PanelContainer).visible,
			"buying explanation does not stack full help"
		)
		main.call("_unhandled_input", help_key)
		_assert_true(not (buy.get("_help_copy") as Control).visible, "F1 closes buying explanation")
		await _cleanup_main(main)

func _test_planted_bomb_outlives_attackers() -> void:
	var main: Node3D = _instantiate_main()
	await _await_main_ready()
	await main.call("_on_start_pressed")
	main.call("_on_player_ready")
	RoundManager.plant_bomb("A")
	main.get_node("Player").set("is_dead", true)
	for actor in main.get_node("CombatSandbox").get_children():
		if String(actor.get("team")) == "T":
			actor.set("is_dead", true)
	main.call("_check_team_elimination")
	_assert_equal(RoundManager.state, RoundManager.RoundState.BOMB_PLANTED, "planted bomb must remain active after all attackers die")
	for actor in main.get_node("CombatSandbox").get_children():
		actor.set("is_dead", true)
	main.call("_check_team_elimination")
	_assert_equal(RoundManager.round_winner, "T", "eliminating all defenders should award T even after attackers die")
	await _cleanup_main(main)

func _test_buy_page_ready_and_pause_contract() -> void:
	var main: Node3D = _instantiate_main()
	await _await_main_ready()
	(main.get_node("StartMenu").get("team_select") as OptionButton).select(1)
	await main.call("_on_start_pressed")
	_assert_equal(GameState.player_team, "CT", "actual start must honor the visible menu selection")
	_assert_true(
		RoundManager.time_remaining > 55.0, "AI match should allow up to sixty seconds to buy"
	)
	_assert_true(bool(main.get("_buy_menu_open")), "opening must show the purchase page")
	var page := main.get_node("CombatHud").get("buy_menu") as PanelContainer
	var buttons := page.get("_buttons") as Dictionary
	_assert_true(
		(buttons["rifle"] as Button).disabled,
		"800-dollar opening must not offer an unaffordable rifle"
	)
	_assert_true(
		(buttons["pistol"] as Button).disabled, "already-owned pistol must not charge again"
	)
	_assert_true(not (buttons["armor"] as Button).disabled, "affordable armor should be actionable")
	(buttons["armor"] as Button).pressed.emit()
	_assert_equal(GameState.player_money, 150, "actual page purchase should charge exactly once")
	_assert_equal(GameState.player_armor, 100, "actual page purchase must grant armor")
	main.call("_open_menu", false)
	_assert_true(not bool(main.get("_buy_menu_open")), "pause must close the purchase page")
	page.get("_ready_button").pressed.emit()
	_assert_equal(
		RoundManager.state, RoundManager.RoundState.PAUSED_MENU, "ready cannot bypass pause"
	)
	main.call("_resume_game")
	main.call("_set_buy_menu", true)
	page.get("_ready_button").pressed.emit()
	_assert_equal(
		RoundManager.state,
		RoundManager.RoundState.LIVE,
		"actual ready button should skip remaining wait"
	)
	_assert_true(not bool(main.get("_buy_menu_open")), "ready must close purchase page")
	_assert_true(not RoundManager.player_ready(), "repeated ready must not restart a live round")
	var latch = load("res://scripts/player/CombatInputLatch.gd").new()
	_assert_true(
		not latch.step(true, false, false, false), "fast UI release blocks transition frame"
	)
	_assert_true(latch.step(true, true, false, false), "fresh next-frame press is accepted")
	latch.disarm()
	_assert_true(not latch.step(true, true, false, false), "held automatic fire cannot leak")
	_assert_true(not latch.step(true, false, true, false), "held secondary cannot leak")
	_assert_true(not latch.step(true, false, false, true), "held interact cannot leak")
	_assert_true(not latch.step(true, false, false, false), "release arms only following frame")
	_assert_true(latch.step(true, true, false, false), "new press works after release")
	latch = null
	var player: CharacterBody3D = main.get_node("Player")
	var c4: Node3D = main.get_node("C4Device")
	var ready_weapons: Node = main.get_node("WeaponSystem")
	var ready_state: Dictionary = ready_weapons.call("_current_state")
	ready_state["equip_timer"] = 0.0
	ready_state["is_equipping"] = false
	var ready_ammo := int(ready_state["ammo_in_mag"])
	Input.action_press("fire_primary")
	await get_tree().process_frame
	main.call("_process", 0.0)
	_assert_equal(
		int((ready_weapons.call("_current_state") as Dictionary)["ammo_in_mag"]),
		ready_ammo,
		"ready click/held fire cannot discharge weapon"
	)
	Input.action_release("fire_primary")
	main.call("_process", 0.0)
	await get_tree().process_frame
	var carrier := instance_from_id(int(c4.get("carrier_id"))) as Node
	_assert_true(is_instance_valid(carrier), "actual match has an AI carrier")
	if is_instance_valid(carrier):
		_assert_true(RoundManager.begin_plant("A", "T", "ai", carrier, c4), "AI owns plant")
		var weapons: Node = main.get_node("WeaponSystem")
		var weapon_state: Dictionary = weapons.call("_current_state")
		weapon_state["equip_timer"] = 0.0
		weapon_state["is_equipping"] = false
		weapon_state["fire_cooldown"] = 0.0
		var ammo_before := int(weapon_state["ammo_in_mag"])
		Input.action_press("fire_primary")
		await get_tree().process_frame
		main.call("_process", 0.0)
		Input.action_release("fire_primary")
		_assert_true(player.get("movement_enabled"), "AI interaction must allow player movement")
		_assert_true(
			main.call("_can_accept_weapon_management"),
			"AI interaction must allow weapon management"
		)
		_assert_equal(
			int((weapons.call("_current_state") as Dictionary)["ammo_in_mag"]),
			ammo_before - 1,
			"player can fire while AI interacts"
		)
		RoundManager.cancel_objective_interaction()
		RoundManager.plant_bomb("A")
		c4.call("plant_at", player.global_position, "A")
		RoundManager.begin_defuse("CT", false, "player", player, c4)
		Input.action_press("interact")
		main.call("_process", 0.0)
		_assert_true(not player.get("movement_enabled"), "own defuse still locks movement")
		_assert_true(
			not main.call("_can_accept_weapon_management"), "own defuse still locks weapons"
		)
		Input.action_release("interact")
		RoundManager.cancel_objective_interaction()
	GameState.start_match("T", 5)
	main.get_node("StartMenu").call("set_match_summary", GameState.get_match_snapshot(), "fixture")
	_assert_true(
		(main.get_node("StartMenu").get("description_label") as RichTextLabel).text.contains("5V5"),
		"classic result page must show five-player teams"
	)
	await _cleanup_main(main)


func _test_start_game_transitions_to_live_state() -> void:
	var main: Node3D = _instantiate_main()
	await _await_main_ready()

	var reforged_index := int(main.call("find_level_option_index", "foundry-reforged"))
	_assert_true(reforged_index >= 0, "Foundry Reforged should be available to the start flow")
	if reforged_index < 0:
		await _cleanup_main(main)
		return
	main.call("_on_map_selected", reforged_index)
	await get_tree().process_frame
	await main.call("_on_start_pressed")
	await _await_main_ready()

	var start_menu: CanvasLayer = main.get_node("StartMenu")
	var player: CharacterBody3D = main.get_node("Player")
	var weapon_system: Node = main.get_node("WeaponSystem")
	var level: Node3D = main.get_node("Level")
	var snapshot: Dictionary = weapon_system.call("get_runtime_snapshot")

	_assert_true(bool(main.get("game_started")), "start flow should mark the game as started")
	_assert_true(not bool(main.get("menu_open")), "start flow should close the menu")
	_assert_true(not start_menu.visible, "start menu should hide after starting")
	_assert_true(bool(player.get("controls_enabled")), "player controls should enable after starting")
	_assert_true(bool(player.get("mouse_capture_enabled")), "mouse capture should enable after starting")
	_assert_equal(String(GameState.current_level_id), "foundry-reforged", "starting from map selection should load Reforged")
	_assert_equal(String(level.call("get_current_level_data").get("id", "")), "foundry-reforged", "level scene should swap to Reforged on start")
	_assert_true(GameState.player_spawn != Vector3.ZERO, "starting the game should populate a non-zero player spawn")
	_assert_vec2_close(
		Vector2(player.global_position.x, player.global_position.z),
		Vector2(GameState.player_spawn.x, GameState.player_spawn.z),
		0.06,
		"player reset should use the selected level spawn coordinates"
	)
	_assert_true(
		player.global_position.y > 0.4 and player.global_position.y <= GameState.player_spawn.y + 0.06,
		"player should remain between the floor and spawn height while initial gravity settles"
	)
	_assert_float_close(player.rotation.y, GameState.player_spawn_yaw_radians, 0.001, "starting should face the player along the authored route heading")
	_assert_true(not bool(player.get("movement_enabled")), "freeze time should block movement while keeping mouse look enabled")
	_assert_equal(String(RoundManager.get_state_name()), "Freeze", "starting should enter the freeze/buy state")
	_assert_equal(snapshot.get("weapon_slot"), 0, "practice maps should start with the owned rifle")
	_assert_equal(snapshot.get("ammo_in_mag"), 30, "practice rifle should have a full magazine")
	_assert_true(bool(weapon_system.call("is_slot_owned", 1)), "practice must also retain the pistol for switching")
	_assert_true(bool(RoundManager.can_buy()), "freeze time should permit purchases")
	_assert_true(bool(GameState.game_started), "GameState should reflect started gameplay")
	_assert_true(not bool(GameState.menu_open), "GameState should reflect closed menu after start")
	var combat_sandbox: Node3D = main.get_node("CombatSandbox")
	_assert_equal(combat_sandbox.get_child_count(), 6, "Reforged should spawn five enemies plus one graybox teammate")
	_assert_equal(GameState.friendly_alive, 2, "the competitive HUD count should include the local player and authored teammate")
	_assert_equal(GameState.enemy_alive, 5, "the competitive HUD count should track authored enemy actors")

	await _cleanup_main(main)

func _test_pause_then_resume_restores_live_state() -> void:
	var main: Node3D = _instantiate_main()
	await _await_main_ready()
	await main.call("_on_start_pressed")
	await _await_main_ready()
	RoundManager.set_live()
	await get_tree().process_frame

	var start_menu: CanvasLayer = main.get_node("StartMenu")
	var resume_button: Button = start_menu.get_node("MenuPanel/Margin/VBox/Buttons/ResumeButton")
	var player: CharacterBody3D = main.get_node("Player")

	main.call("_open_menu", false)
	await get_tree().process_frame
	_assert_true(bool(main.get("menu_open")), "opening pause menu should flip menu_open back on")
	_assert_true(start_menu.visible, "pause menu should become visible")
	_assert_true(resume_button.visible, "resume button should be shown once a run exists")
	_assert_true(not bool(player.get("controls_enabled")), "opening pause menu should disable controls")
	_assert_true(not bool(player.get("mouse_capture_enabled")), "opening pause menu should release mouse capture")
	_assert_equal(String(RoundManager.get_state_name()), "Paused/Menu", "pause menu should move round manager to paused/menu")

	main.call("_on_resume_pressed")
	await get_tree().process_frame
	_assert_true(not bool(main.get("menu_open")), "resume should close the menu again")
	_assert_true(not start_menu.visible, "resume should hide the menu")
	_assert_true(bool(player.get("controls_enabled")), "resume should restore controls")
	_assert_true(bool(player.get("mouse_capture_enabled")), "resume should restore mouse capture")
	_assert_equal(String(RoundManager.get_state_name()), "Live", "resume should restore live round state")

	await _cleanup_main(main)

func _test_level_environment_overrides_restore_defaults() -> void:
	var main: Node3D = _instantiate_main()
	await _await_main_ready()
	var environment_node: WorldEnvironment = main.get_node("WorldEnvironment")
	var sun: DirectionalLight3D = main.get_node("Sun")
	# Boot now applies Gatehouse's authored environment. Restore the project
	# defaults before sampling the baseline this test expects to recover.
	main.call("_apply_level_environment", {})
	var default_sky := environment_node.environment.sky
	var default_sun_color := sun.light_color
	var default_sun_rotation := sun.rotation

	main.call("_apply_level_environment", {
		"environment": {
			"ambient_light_energy": 0.3,
			"ambient_light_color": [0.5, 0.6, 0.7],
			"sun_energy": 0.65,
			"sun_color": [1.0, 0.8, 0.6],
			"sun_rotation_degrees": [-52.0, -34.0, 0.0],
			"sun_shadow_enabled": true,
			"sky_mode": "physical",
			"sky_energy_multiplier": 0.72,
			"sky_turbidity": 13.5,
			"sky_ground_color": [0.11, 0.13, 0.14],
			"sky_mie_coefficient": 0.009,
			"sky_rayleigh_coefficient": 1.45,
			"sky_sun_disk_scale": 0.65,
			"fog_enabled": true,
			"fog_density": 0.0012,
			"tonemap": "aces",
			"tonemap_exposure": 1.05,
			"ssao_enabled": true,
			"ssao_radius": 1.8,
			"ssao_intensity": 1.35
		}
	})
	_assert_float_close(environment_node.environment.ambient_light_energy, 0.3, 0.001, "level data should override ambient light energy")
	_assert_float_close(sun.light_energy, 0.65, 0.001, "level data should override sun energy")
	_assert_true(sun.shadow_enabled, "level data should enable the single directional shadow caster")
	_assert_true(environment_node.environment.sky.sky_material is PhysicalSkyMaterial, "level data should build the configured physical sky")
	var physical_sky := environment_node.environment.sky.sky_material as PhysicalSkyMaterial
	_assert_float_close(physical_sky.turbidity, 13.5, 0.001, "level data should apply the physical sky turbidity")
	_assert_float_close(physical_sky.sun_disk_scale, 0.65, 0.001, "level data should apply the physical sun disk scale")
	_assert_true(environment_node.environment.fog_enabled, "level data should enable lightweight distance fog")
	_assert_true(environment_node.environment.ssao_enabled, "level data should enable ambient occlusion")
	_assert_float_close(environment_node.environment.ssao_radius, 1.8, 0.001, "level data should apply the authored SSAO radius")
	_assert_equal(environment_node.environment.tonemap_mode, Environment.TONE_MAPPER_ACES, "level data should select ACES tonemapping")
	main.call("_apply_level_environment", {
		"environment": {
			"sky_panorama": "res://assets/environment/overcast_soil_puresky_1k.hdr",
			"sky_energy_multiplier": 0.62
		}
	})
	_assert_true(environment_node.environment.sky.sky_material is PanoramaSkyMaterial, "level data should retain a pure-sky panorama option")

	main.call("_apply_level_environment", {})
	_assert_float_close(environment_node.environment.ambient_light_energy, 0.27, 0.001, "maps without overrides should restore the shared cool ambient light")
	_assert_float_close(sun.light_energy, 0.74, 0.001, "maps without overrides should restore the shared warm key light")
	_assert_true(environment_node.environment.sky == default_sky, "maps without overrides should restore the shared overcast panorama")
	_assert_true(sun.light_color.is_equal_approx(default_sun_color), "maps without overrides should restore default sun color")
	_assert_vec3_close(sun.rotation, default_sun_rotation, 0.001, "maps without overrides should restore default sun rotation")
	_assert_true(environment_node.environment.fog_enabled, "maps without overrides should retain lightweight distance fog")
	_assert_true(environment_node.environment.ssao_enabled, "maps without overrides should retain shared contact-depth SSAO")
	_assert_equal(environment_node.environment.tonemap_mode, Environment.TONE_MAPPER_ACES, "maps without overrides should retain shared ACES tonemapping")

	await _cleanup_main(main)

func _test_weapon_view_model_tracks_switch_and_shot() -> void:
	var main: Node3D = _instantiate_main()
	await _await_main_ready()
	await main.call("_on_start_pressed")
	await _await_main_ready()

	var weapon_system: Node = main.get_node("WeaponSystem")
	var view_model: Node3D = main.get_node("Player/CameraPivot/Camera3D/WeaponViewModel")
	var initial_snapshot: Dictionary = view_model.call("get_debug_snapshot")
	_assert_true(view_model.visible, "starting gameplay should show the first-person weapon view model")
	_assert_equal(initial_snapshot.get("weapon_slot"), 1, "the competitive view model should start on the pistol slot")
	_assert_true(not bool(initial_snapshot.get("rifle_visible", true)), "the unowned rifle should be hidden initially")
	_assert_true(bool(initial_snapshot.get("pistol_visible", false)), "the owned pistol should be visible initially")

	GameState.player_money = 4000
	main.call("_purchase_item", "rifle")
	var switched_snapshot: Dictionary = view_model.call("get_debug_snapshot")
	_assert_equal(switched_snapshot.get("weapon_slot"), 0, "buying a rifle should equip its view model")
	_assert_true(bool(switched_snapshot.get("rifle_visible", false)), "the purchased rifle model should become visible")
	_assert_true(not bool(switched_snapshot.get("pistol_visible", true)), "the pistol model should hide after equipping the rifle")

	main.call("_on_shot_resolved", {"hit": false})
	var shot_snapshot: Dictionary = view_model.call("get_debug_snapshot")
	_assert_true(float(shot_snapshot.get("shot_kick", 0.0)) > 0.0, "a resolved shot should trigger view model recoil")
	view_model.call("update_motion", 5.8, true, false)
	view_model.call("play_landing", 0.8)
	view_model.call("play_reload_started")
	var motion_snapshot := view_model.call("get_debug_snapshot") as Dictionary
	_assert_float_close(float(motion_snapshot.get("movement_speed", 0.0)), 5.8, 0.001, "view model should receive player movement speed")
	_assert_true(float(motion_snapshot.get("landing_offset", 0.0)) > 0.0, "landing should add a view-model drop impulse")
	_assert_true(bool(motion_snapshot.get("reload_active", false)), "reload start should enter the lowered view-model pose")
	view_model.call("play_reload_finished")
	_assert_true(not bool((view_model.call("get_debug_snapshot") as Dictionary).get("reload_active", true)), "reload finish should restore the ready pose")

	await _cleanup_main(main)

func _test_player_scale_matches_cs_reference() -> void:
	var main: Node3D = _instantiate_main()
	await _await_main_ready()
	var player: CharacterBody3D = main.get_node("Player")
	var collision: CollisionShape3D = player.get_node("CollisionShape3D")
	var capsule: CapsuleShape3D = collision.shape as CapsuleShape3D
	var camera_pivot: Node3D = player.get_node("CameraPivot")

	_assert_true(capsule != null, "player should use a capsule collision hull")
	if capsule != null:
		_assert_float_close(capsule.height, 1.8, 0.001, "standing player collision should be approximately 1.8 meters tall")
		_assert_float_close(capsule.radius, 0.4, 0.001, "player collision width should stay close to the CS reference hull")
	_assert_float_close(float(player.get("standing_height")), 0.9, 0.001, "player origin should remain centered over the standing hull")
	_assert_float_close(camera_pivot.position.y + float(player.get("standing_height")), 1.62, 0.001, "standing eye height should be approximately 1.62 meters")
	_assert_true(float(player.get("max_step_height")) <= 0.42, "automatic step-up should not climb waist-high graybox blocks")

	await _cleanup_main(main)

func _test_player_input_maps_to_local_forward_and_right() -> void:
	var main: Node3D = _instantiate_main()
	await _await_main_ready()
	var player: CharacterBody3D = main.get_node("Player")

	var forward: Vector3 = player.call("get_world_move_direction", Vector2(0.0, -1.0))
	var right: Vector3 = player.call("get_world_move_direction", Vector2(1.0, 0.0))
	var expected_forward := (player.global_transform.basis * Vector3.FORWARD).normalized()
	var expected_right := (player.global_transform.basis * Vector3.RIGHT).normalized()
	_assert_vec3_close(forward, expected_forward, 0.001, "forward input should follow the player's local forward axis")
	_assert_vec3_close(right, expected_right, 0.001, "right input should follow the player's local right axis")

	await _cleanup_main(main)

func _test_player_counter_strafe_and_air_control_are_bounded() -> void:
	var main: Node3D = _instantiate_main()
	await _await_main_ready()
	var player: CharacterBody3D = main.get_node("Player")
	player.velocity = Vector3(5.0, 0.0, 0.0)
	var counter_response := float(player.call("get_movement_response_acceleration", Vector3.LEFT, true))
	var normal_response := float(player.call("get_movement_response_acceleration", Vector3.RIGHT, true))
	var air_response := float(player.call("get_movement_response_acceleration", Vector3.LEFT, false))
	_assert_true(counter_response > normal_response, "opposite input should brake faster for deliberate peeking")
	_assert_true(air_response < normal_response, "air control should stay below grounded acceleration")
	_assert_true(float(player.get("max_step_height")) >= 0.4, "step-up should clear authored 20 cm stair risers with margin")
	await _cleanup_main(main)

func _test_tactical_movement_solver_has_sharp_stops_and_bounded_air_control() -> void:
	var main: Node3D = _instantiate_main()
	await _await_main_ready()
	var player: CharacterBody3D = main.get_node("Player")
	player.velocity = Vector3.ZERO
	var launch: Vector3 = player.call("simulate_tactical_horizontal_velocity", Vector3.ZERO, Vector3.RIGHT, 6.2, true, 0.1)
	_assert_true(launch.x > 3.5 and launch.x < 6.2, "tactical acceleration should feel immediate without snapping to full speed")
	player.velocity = Vector3(6.2, 0.0, 0.0)
	var released: Vector3 = player.call("simulate_tactical_horizontal_velocity", player.velocity, Vector3.ZERO, 6.2, true, 0.1)
	_assert_true(released.length() < 2.5, "releasing movement should enter the accurate deadzone quickly")
	player.velocity = Vector3(5.0, 0.0, 0.0)
	var countered: Vector3 = player.call("simulate_tactical_horizontal_velocity", player.velocity, Vector3.LEFT, 6.2, true, 0.1)
	_assert_true(countered.x < 0.0, "opposite input should cross zero quickly for deliberate counter-strafing")
	player.velocity = Vector3(5.5, 0.0, 0.0)
	var air_turn: Vector3 = player.call("simulate_tactical_horizontal_velocity", player.velocity, Vector3.FORWARD, 6.2, false, 0.25)
	_assert_true(air_turn.z < 0.0, "air input should still allow a limited trajectory correction")
	_assert_true(air_turn.length() <= float(player.get("air_speed_cap")) + 0.001, "air input must not create bunny-hop speed gain")
	GameState.current_weapon_slot = 0
	_assert_float_close(float(player.call("get_equipped_movement_multiplier")), 0.94, 0.001, "rifle should move slower than the pistol")
	GameState.current_weapon_slot = 1
	_assert_float_close(float(player.call("get_equipped_movement_multiplier")), 1.0, 0.001, "pistol should retain baseline movement speed")
	await _cleanup_main(main)

func _test_player_traverses_authored_height_step() -> void:
	var main: Node3D = _instantiate_main()
	await _await_main_ready()
	var player: CharacterBody3D = main.get_node("Player")
	var fixture := Node3D.new()
	fixture.name = "MovementFixture"
	main.add_child(fixture)
	_add_static_box(fixture, Vector3(0.0, 99.95, 0.0), Vector3(8.0, 0.1, 12.0))
	_add_static_box(fixture, Vector3(0.0, 100.1, -1.0), Vector3(3.0, 0.2, 2.0))
	player.global_position = Vector3(0.0, 100.9, 2.4)
	player.rotation.y = 0.0
	player.velocity = Vector3.ZERO
	player.call("set_controls_enabled", true)
	Input.action_press("move_forward")
	for _frame in range(45):
		await get_tree().physics_frame
		if player.global_position.z < -0.55:
			break
	Input.action_release("move_forward")
	for _frame in range(4):
		await get_tree().physics_frame
	_assert_true(player.global_position.z < 0.6, "forward movement should continue across a 20 cm authored stair step")
	_assert_true(player.global_position.y >= 101.04, "the player capsule should settle on top of the authored stair step (y=%.3f probe=%s)" % [player.global_position.y, str(player.get("_last_step_probe"))])
	await _cleanup_main(main)

func _test_classic_shift_walk_and_settings_apply() -> void:
	var main: Node3D = _instantiate_main()
	await _await_main_ready()
	var player: CharacterBody3D = main.get_node("Player")
	var hud: CanvasLayer = main.get_node("CombatHud")
	_assert_float_close(float(player.call("resolve_move_speed", false)), 6.2, 0.001, "default movement should use the classic run speed")
	_assert_float_close(float(player.call("resolve_move_speed", true)), 3.2, 0.001, "holding Shift should reduce speed for quiet walking")
	player.set("is_crouching", true)
	_assert_float_close(float(player.call("resolve_move_speed", false)), 2.2, 0.001, "crouching should remain slower than quiet walking")
	player.set("is_crouching", false)
	var original_settings: Dictionary = UserSettings.get_snapshot()
	UserSettings.apply_snapshot({
		"mouse_sensitivity_multiplier": 1.5,
		"master_volume": 0.65,
		"crosshair_gap": 10.0,
		"crosshair_size": 9.0,
		"dynamic_crosshair": false,
	}, false)
	_assert_float_close(float(player.get("mouse_sensitivity")), 0.0033, 0.00001, "sensitivity setting should update the player controller")
	_assert_float_close(float(hud.get("crosshair_gap_base")), 10.0, 0.001, "crosshair gap setting should update the HUD")
	_assert_true(not bool(hud.get("_dynamic_crosshair")), "crosshair dynamic setting should update the HUD")
	UserSettings.apply_snapshot(original_settings, false)
	await _cleanup_main(main)

func _test_bot_configuration_settings() -> void:
	var original_settings: Dictionary = UserSettings.get_snapshot()
	var original_ai := {
		"team_brain_enabled": GameState.team_brain_enabled,
		"team_brain_t_enabled": GameState.team_brain_t_enabled,
		"team_brain_ct_enabled": GameState.team_brain_ct_enabled,
		"bot_decision_enabled": GameState.bot_decision_enabled,
		"bot_difficulty": GameState.bot_difficulty,
		"bot_personality_mode": GameState.bot_personality_mode,
		"bot_personality": GameState.bot_personality,
		"bot_observation_mode": GameState.bot_observation_mode,
	}
	UserSettings.apply_snapshot({
		"ai_mode": "classic",
		"bot_difficulty": "normal",
		"bot_personality_mode": "off",
		"bot_personality": "assault",
		"bot_observation_mode": "off",
	}, false)
	UserSettings.apply_bot_settings_to_game_state()
	var main := _instantiate_main()
	await _await_main_ready()
	var start_menu: CanvasLayer = main.get_node("StartMenu")
	start_menu.call("_toggle_settings", true)
	var ai_mode: OptionButton = start_menu.find_child("AiMode", true, false) as OptionButton
	var difficulty: OptionButton = start_menu.find_child("BotDifficulty", true, false) as OptionButton
	var personality: OptionButton = start_menu.find_child("BotPersonality", true, false) as OptionButton
	var observation: OptionButton = start_menu.find_child("BotObservation", true, false) as OptionButton
	_assert_true(
		ai_mode != null and difficulty != null and personality != null and observation != null,
		"AI configuration controls must exist in settings"
	)
	if ai_mode != null and difficulty != null and personality != null and observation != null:
		_assert_equal(ai_mode.get_item_count(), 4, "AI mode exposes classic and three new-AI combinations")
		_assert_equal(difficulty.get_item_count(), 3, "difficulty exposes easy/normal/hard")
		_assert_equal(personality.get_item_count(), 5, "personality exposes off/three archetypes/mixed lineup")
		_assert_equal(observation.get_item_count(), 5, "observation exposes off/auto/calm/balanced/vigilant")
		_assert_equal(ai_mode.selected, 0, "classic AI stays the default selection")
		_assert_equal(difficulty.selected, 1, "normal difficulty stays the default selection")
		_assert_equal(observation.selected, 0, "classic fixed scan stays the default observation style")
		_assert_true(not GameState.team_brain_enabled and not GameState.bot_decision_enabled, "classic selection keeps both experiment switches off")
		ai_mode.select(3)
		ai_mode.item_selected.emit(3)
		difficulty.select(2)
		difficulty.item_selected.emit(2)
		personality.select(4)
		personality.item_selected.emit(4)
		observation.select(3)
		observation.item_selected.emit(3)
		_assert_true(GameState.team_brain_enabled, "full new-AI mode enables TeamBrain")
		_assert_true(GameState.team_brain_for("T") and GameState.team_brain_for("CT"), "TeamBrain applies to both sides")
		_assert_true(GameState.bot_decision_enabled, "full new-AI mode enables BotDecision")
		_assert_equal(GameState.bot_difficulty, "hard", "difficulty control applies to GameState")
		_assert_equal(GameState.bot_personality_mode, "mixed", "mixed lineup control applies to GameState")
		_assert_equal(GameState.bot_observation_mode, "balanced", "observation style applies to GameState")
		var snapshot: Dictionary = UserSettings.get_snapshot()
		_assert_equal(String(snapshot.get("ai_mode", "")), "full", "AI mode persists into user settings")
		_assert_equal(String(snapshot.get("bot_difficulty", "")), "hard", "difficulty persists into user settings")
		_assert_equal(String(snapshot.get("bot_personality_mode", "")), "mixed", "mixed lineup persists into user settings")
		_assert_equal(String(snapshot.get("bot_observation_mode", "")), "balanced", "observation style persists into user settings")
		personality.select(2)
		personality.item_selected.emit(2)
		_assert_equal(GameState.bot_personality_mode, "fixed", "fixed personality selection uses fixed mode")
		_assert_equal(GameState.bot_personality, "cautious", "fixed personality selection stores the archetype")
		ai_mode.select(1)
		ai_mode.item_selected.emit(1)
		_assert_true(GameState.team_brain_enabled and not GameState.bot_decision_enabled, "team-brain-only mode keeps BotDecision off")
		ai_mode.select(2)
		ai_mode.item_selected.emit(2)
		_assert_true(not GameState.team_brain_enabled and GameState.bot_decision_enabled, "decision-only mode keeps TeamBrain off")
		ai_mode.select(0)
		ai_mode.item_selected.emit(0)
		_assert_true(not GameState.team_brain_enabled and not GameState.bot_decision_enabled, "classic selection disables both new-AI switches")
	UserSettings.apply_snapshot({
		"ai_mode": "cheat",
		"bot_difficulty": "nightmare",
		"bot_personality_mode": "weird",
		"bot_personality": "hero",
		"bot_observation_mode": "psychic",
	}, false)
	_assert_equal(UserSettings.ai_mode, "classic", "invalid AI mode falls back to classic")
	_assert_equal(UserSettings.bot_difficulty, "normal", "invalid difficulty falls back to normal")
	_assert_equal(UserSettings.bot_personality_mode, "off", "invalid personality mode falls back to off")
	_assert_equal(UserSettings.bot_personality, "assault", "invalid personality falls back to assault")
	_assert_equal(UserSettings.bot_observation_mode, "off", "invalid observation mode falls back to off")
	start_menu.call("_toggle_settings", false)
	await _cleanup_main(main)
	UserSettings.apply_snapshot(original_settings, true)
	GameState.team_brain_enabled = bool(original_ai["team_brain_enabled"])
	GameState.team_brain_t_enabled = bool(original_ai["team_brain_t_enabled"])
	GameState.team_brain_ct_enabled = bool(original_ai["team_brain_ct_enabled"])
	GameState.bot_decision_enabled = bool(original_ai["bot_decision_enabled"])
	GameState.bot_difficulty = String(original_ai["bot_difficulty"])
	GameState.bot_personality_mode = String(original_ai["bot_personality_mode"])
	GameState.bot_personality = String(original_ai["bot_personality"])
	GameState.bot_observation_mode = String(original_ai["bot_observation_mode"])

func _test_player_uses_crouch_hull_without_double_jump() -> void:
	var main: Node3D = _instantiate_main()
	await _await_main_ready()
	var player: CharacterBody3D = main.get_node("Player")
	var collision: CollisionShape3D = player.get_node("CollisionShape3D")
	var capsule := collision.shape as CapsuleShape3D
	player.call("set_controls_enabled", true)
	Input.action_press("crouch")
	for _frame in range(3):
		await get_tree().physics_frame
	_assert_true(bool(player.get("is_crouching")), "held crouch should enter the crouched stance")
	_assert_float_close(capsule.height, 1.2, 0.001, "crouch should shrink the player collision hull to 1.2 meters")
	Input.action_press("jump")
	for _frame in range(2):
		await get_tree().physics_frame
	Input.action_release("jump")
	var first_jump_velocity := player.velocity.y
	for _frame in range(5):
		await get_tree().physics_frame
	var velocity_before_second_press := player.velocity.y
	Input.action_press("jump")
	await get_tree().physics_frame
	Input.action_release("jump")
	_assert_true(first_jump_velocity > float(player.get("jump_velocity")), "crouch-jump should use the dedicated higher impulse")
	_assert_true(player.velocity.y < velocity_before_second_press, "pressing jump in mid-air must not add a second jump impulse")
	Input.action_release("crouch")
	await _cleanup_main(main)

func _test_player_clears_classic_cs_height_tiers() -> void:
	var tiers := [
		{"height": 0.4, "jump": true, "crouch": false, "start_z": 2.0},
		{"height": 0.65, "jump": true, "crouch": false, "start_z": 2.0},
		{"height": 0.8, "jump": true, "crouch": false, "start_z": 2.1},
		{"height": 1.3, "jump": true, "crouch": false, "start_z": 2.55},
		{"height": 1.55, "jump": true, "crouch": true, "start_z": 1.75},
	]
	for tier_variant in tiers:
		var tier: Dictionary = tier_variant as Dictionary
		var reached := await _run_height_tier(float(tier.height), bool(tier.jump), bool(tier.crouch), float(tier.start_z))
		_assert_true(reached, "player should clear the %.2f m tier with the authored stance" % float(tier.height))

func _run_height_tier(height: float, should_jump: bool, crouch_jump: bool, start_z: float) -> bool:
	var main: Node3D = _instantiate_main()
	await _await_main_ready()
	var player: CharacterBody3D = main.get_node("Player")
	var fixture := Node3D.new()
	fixture.name = "HeightTierFixture"
	main.add_child(fixture)
	_add_static_box(fixture, Vector3(0.0, 99.95, 0.0), Vector3(8.0, 0.1, 14.0))
	_add_static_box(fixture, Vector3(0.0, 100.0 + height * 0.5, -2.0), Vector3(3.0, height, 4.0))
	player.global_position = Vector3(0.0, 100.9, start_z)
	player.rotation.y = 0.0
	player.velocity = Vector3.ZERO
	player.call("set_controls_enabled", true)
	for _frame in range(3):
		await get_tree().physics_frame
	if crouch_jump:
		Input.action_press("crouch")
		for _frame in range(2):
			await get_tree().physics_frame
	Input.action_press("move_forward")
	if should_jump:
		Input.action_press("jump")
		for _frame in range(2):
			await get_tree().physics_frame
		Input.action_release("jump")
	var movement_released := false
	for _frame in range(100):
		await get_tree().physics_frame
		if not movement_released and player.global_position.z < -1.25:
			Input.action_release("move_forward")
			movement_released = true
	Input.action_release("move_forward")
	Input.action_release("jump")
	Input.action_release("crouch")
	var reached := player.global_position.z < -0.25 and player.global_position.y >= 100.9 + height - 0.09
	await _cleanup_main(main)
	return reached

func _test_rotating_radar_tracks_bounds_targets_and_heading() -> void:
	var main: Node3D = _instantiate_main()
	await _await_main_ready()
	var reforged_index := int(main.call("find_level_option_index", "foundry-reforged"))
	main.call("_on_map_selected", reforged_index)
	await main.call("_on_start_pressed")
	await _await_main_ready()
	var player: CharacterBody3D = main.get_node("Player")
	player.rotation.y = 0.75
	var radar_snapshot: Dictionary = main.call("_build_radar_snapshot")
	var radar: Control = main.get_node("CombatHud/HudRoot/Radar")
	radar.call("set_snapshot", radar_snapshot)
	var debug_snapshot: Dictionary = radar.call("get_debug_snapshot")
	_assert_vec2_close(debug_snapshot.get("bounds", Vector2.ZERO), Vector2(50.0, 40.0), 0.001, "radar should use the authored Foundry map bounds")
	_assert_equal(debug_snapshot.get("target_count"), 2, "Foundry radar should expose both objective zones")
	_assert_float_close(float(debug_snapshot.get("range_meters", 0.0)), 24.0, 0.001, "radar should use the shared 24 meter local range")
	_assert_true(int(debug_snapshot.get("feature_count", 0)) > 0, "radar should expose nearby authored map geometry")
	_assert_float_close(float(debug_snapshot.get("width_fraction", 0.0)), 0.48, 0.001, "Foundry radar diameter should cover 48 percent of map width")
	_assert_float_close(float(debug_snapshot.get("height_fraction", 0.0)), 0.6, 0.001, "Foundry radar diameter should cover 60 percent of map height")
	_assert_float_close(float(debug_snapshot.get("player_yaw", 0.0)), 0.75, 0.001, "radar should track player heading for map rotation")
	_assert_vec2_close(debug_snapshot.get("player_position", Vector2.ZERO), Vector2(player.global_position.x, player.global_position.z), 0.001, "radar should track the live player position")
	await _cleanup_main(main)

func _test_movement_and_radar_scale_are_map_invariant() -> void:
	var main: Node3D = _instantiate_main()
	await _await_main_ready()
	var level: Node3D = main.get_node("Level")
	var player: CharacterBody3D = main.get_node("Player")
	var environment_node: WorldEnvironment = main.get_node("WorldEnvironment")
	var sun: DirectionalLight3D = main.get_node("Sun")
	var baseline_profile: Dictionary = player.call("get_movement_profile")
	for level_id in ["test-collision-room", "depot", "gatehouse", "core-vault", "foundry-reforged"]:
		level.call("load_level", level_id)
		await get_tree().process_frame
		var current_profile: Dictionary = player.call("get_movement_profile")
		var radar_snapshot: Dictionary = main.call("_build_radar_snapshot")
		_assert_equal(current_profile, baseline_profile, "%s should retain the shared movement profile" % level_id)
		_assert_float_close(float(radar_snapshot.get("range_meters", 0.0)), 24.0, 0.001, "%s should retain the shared radar range" % level_id)
		_assert_true(environment_node.environment.sky.sky_material is PanoramaSkyMaterial, "%s should inherit or override with the shared overcast panorama" % level_id)
		_assert_true(environment_node.environment.fog_enabled, "%s should retain lightweight distance fog" % level_id)
		_assert_true(environment_node.environment.ssao_enabled, "%s should retain contact-depth SSAO" % level_id)
		_assert_equal(environment_node.environment.tonemap_mode, Environment.TONE_MAPPER_ACES, "%s should retain ACES tonemapping" % level_id)
		_assert_true(sun.shadow_enabled, "%s should retain the single shadowed key light" % level_id)
		_assert_equal(level.get_node("LightingRoot").get_child_count(), 0, "%s should not instantiate legacy overhead point lights" % level_id)
	await _cleanup_main(main)

func _test_ladder_water_and_tactical_actors_are_runtime_systems() -> void:
	var main: Node3D = _instantiate_main()
	await _await_main_ready()
	main.call("_on_map_selected", int(main.call("find_level_option_index", "test-collision-room")))
	await main.call("_on_start_pressed")
	await _await_main_ready()
	var player := main.get_node("Player") as CharacterBody3D
	RoundManager.set_live()
	await get_tree().process_frame
	player.call("set_controls_enabled", true)
	player.call("set_movement_enabled", true)
	var actors := get_tree().get_nodes_in_group("combat_actors")
	_assert_equal(actors.size(), 2, "test room should spawn one friendly and one enemy tactical actor")
	var friendly_actor: CharacterBody3D = null
	var enemy_actor: CharacterBody3D = null
	for actor_variant in actors:
		var actor := actor_variant as CharacterBody3D
		_assert_true(actor != null and actor.collision_layer == 1, "tactical actors should be CharacterBody3D capsules on the gameplay collision layer")
		if actor != null and String(actor.get("team")) == GameState.player_team:
			friendly_actor = actor
		else:
			enemy_actor = actor
	_assert_true(friendly_actor != null and enemy_actor != null, "team-relative records should resolve into friendly and enemy teams")
	if friendly_actor != null:
		player.global_position = friendly_actor.global_position + Vector3(-1.0, 0.0, 0.0)
		player.reset_physics_interpolation()
		_assert_true(player.test_move(player.global_transform, Vector3(0.7, 0.0, 0.0)), "the authored teammate capsule should physically block the local player")
	var radar_players: Array = main.call("_build_radar_players")
	var friendly_visible := false
	for record_variant in radar_players:
		var record := record_variant as Dictionary
		if String(record.get("team", "")) == GameState.player_team and not bool(record.get("local", false)):
			friendly_visible = bool(record.get("spotted", false))
	_assert_true(friendly_visible, "living teammates should always appear on the rotating radar")
	var money_before_friendly_kill := GameState.player_money
	GameState.register_hit(true, "rifle", GameState.player_team)
	_assert_equal(GameState.friendly_alive, 1, "friendly casualties should decrement the friendly count without removing the local player")
	_assert_equal(GameState.player_money, money_before_friendly_kill, "friendly casualties should not award kill money")
	if enemy_actor != null:
		var damage_result := enemy_actor.call("apply_hitscan_damage", 30, enemy_actor.global_position + Vector3.UP * 0.7, 1.0, false) as Dictionary
		_assert_true(bool(damage_result.get("killed", false)) and bool(damage_result.get("headshot", false)), "graybox actors should use shared hit-group damage and death rules")
		_assert_true(not String(damage_result.get("target_team", "")).is_empty(), "actor damage should report its team for economy and alive counts")

	player.global_position = Vector3(-20.0, 1.05, 0.0)
	player.velocity = Vector3.ZERO
	player.reset_physics_interpolation()
	await get_tree().physics_frame
	await get_tree().physics_frame
	player.call("_update_environment_state")
	_assert_true(bool((player.call("get_environment_state") as Dictionary).get("on_ladder", false)), "entering the authored ladder area should activate ladder movement")
	var ladder_y_before := player.global_position.y
	Input.action_press("move_forward")
	await get_tree().physics_frame
	await get_tree().physics_frame
	Input.action_release("move_forward")
	_assert_true(player.global_position.y > ladder_y_before, "forward input on a ladder should climb upward")
	player.global_position.y = 2.88
	var ladder_z_before := player.global_position.z
	Input.action_press("move_forward")
	await get_tree().physics_frame
	Input.action_release("move_forward")
	_assert_true(not bool((player.call("get_environment_state") as Dictionary).get("on_ladder", true)) and player.global_position.z < ladder_z_before, "reaching the ladder top should move the player onto the authored exit side")
	player.global_position = Vector3(-20.0, 1.05, 0.0)
	player.velocity = Vector3.ZERO
	player.set("_ladder_detach_cooldown", 0.0)
	await get_tree().physics_frame
	player.call("_update_environment_state")
	player.call("detach_from_ladder")
	_assert_true(not bool((player.call("get_environment_state") as Dictionary).get("on_ladder", true)), "jumping from a ladder should detach with a short reattach cooldown")

	player.global_position = Vector3(-21.0, 1.05, 11.0)
	player.velocity = Vector3.ZERO
	player.reset_physics_interpolation()
	await get_tree().physics_frame
	await get_tree().physics_frame
	player.call("_update_environment_state")
	var shallow_state := player.call("get_environment_state") as Dictionary
	_assert_true(bool(shallow_state.get("in_water", false)) and not bool(shallow_state.get("submerged", true)), "shallow water should slow wading without marking the camera underwater")
	_assert_float_close(float(player.call("resolve_water_speed_multiplier")), 0.72, 0.001, "shallow water should use the authored wading speed tier")
	_assert_equal(String(player.call("_detect_floor_surface")), "water", "water movement should emit the water footstep surface")

	player.global_position = Vector3(-2.0, 1.05, 16.0)
	player.velocity = Vector3.ZERO
	player.reset_physics_interpolation()
	await get_tree().physics_frame
	await get_tree().physics_frame
	player.call("_update_environment_state")
	var deep_state := player.call("get_environment_state") as Dictionary
	_assert_true(bool(deep_state.get("in_water", false)) and bool(deep_state.get("submerged", false)), "deep water should expose an underwater camera state")
	_assert_float_close(float(player.call("resolve_water_speed_multiplier")), 0.52, 0.001, "deep water should use the swimming speed tier")
	Input.action_release("move_forward")
	Input.action_release("jump")
	await _cleanup_main(main)

func _add_static_box(parent: Node3D, position: Vector3, size: Vector3) -> void:
	var body := StaticBody3D.new()
	var collision := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = size
	collision.shape = shape
	body.position = position
	body.add_child(collision)
	parent.add_child(body)

func _test_combat_audio_tracks_shot_hit_reload_and_switch() -> void:
	var main: Node3D = _instantiate_main()
	await _await_main_ready()
	var audio: Node = main.get_node("CombatAudioFeedback")
	main.call("_on_shot_resolved", {"hit": true, "weapon_slot": 0})
	main.call("_on_reload_started")
	main.call("_on_reload_finished")
	main.call("_on_weapon_switched", "pistol", 1)
	main.call("_on_player_footstep", Vector3(1.0, 0.0, 2.0), "metal", true)
	main.call("_on_player_landed", Vector3(1.0, 0.0, 2.0), "concrete", 0.8)
	var snapshot: Dictionary = audio.call("get_debug_snapshot")
	_assert_equal(snapshot.get("shots"), 1, "shot feedback should count the resolved shot")
	_assert_equal(snapshot.get("hits"), 1, "hit feedback should layer an impact cue")
	_assert_equal(snapshot.get("reloads"), 1, "reload start should play a mechanical cue")
	_assert_equal(snapshot.get("switches"), 1, "weapon switching should play an equip cue")
	_assert_equal(snapshot.get("footsteps"), 1, "quiet material footsteps should reach the movement audio channel")
	_assert_equal(snapshot.get("landings"), 1, "landing impacts should reach the movement audio channel")
	_assert_equal(snapshot.get("players"), 4, "combat audio should separate shot, impact, movement, and mechanical channels")
	_assert_equal(snapshot.get("spatial_players"), 3, "shot, impact, and movement sounds should be spatialized")
	_assert_equal(snapshot.get("sample_assets"), 14, "combat audio should load the licensed real-sample bank")
	_assert_equal(snapshot.get("sampled_events"), 4, "shot, reload, footstep, and landing should use real samples")
	_assert_equal(snapshot.get("fallback_events"), 0, "complete audio assets should avoid fallback synthesis")
	await _cleanup_main(main)

func _test_player_mouse_look_bypasses_gui_consumption() -> void:
	var main: Node3D = _instantiate_main()
	await _await_main_ready()
	await main.call("_on_start_pressed")
	await _await_main_ready()
	var player: CharacterBody3D = main.get_node("Player")
	var camera_pivot: Node3D = player.get_node("CameraPivot")
	player.call("set_controls_enabled", true)
	player.call("set_movement_enabled", false)
	player.call("set_mouse_capture_enabled", true)
	var yaw_before := player.rotation.y
	var pitch_before := camera_pivot.rotation.x
	var look_event := InputEventMouseMotion.new()
	look_event.relative = Vector2(40.0, -20.0)
	player.call("_input", look_event)
	_assert_true(not is_equal_approx(player.rotation.y, yaw_before), "captured mouse motion should rotate player yaw before GUI handling")
	_assert_true(not is_equal_approx(camera_pivot.rotation.x, pitch_before), "captured mouse motion should rotate camera pitch before GUI handling")

	main.call("_open_menu", false)
	var paused_yaw := player.rotation.y
	var paused_pitch := camera_pivot.rotation.x
	player.call("_input", look_event)
	_assert_float_close(player.rotation.y, paused_yaw, 0.0001, "pause menu should block mouse yaw")
	_assert_float_close(camera_pivot.rotation.x, paused_pitch, 0.0001, "pause menu should block mouse pitch")

	await _cleanup_main(main)

func _test_scoreboard_kill_feed_and_training_summary_work() -> void:
	var main: Node3D = _instantiate_main()
	await _await_main_ready()
	await main.call("_on_start_pressed")
	await _await_main_ready()
	var hud: CanvasLayer = main.get_node("CombatHud")
	var scoreboard: PanelContainer = hud.get_node("HudRoot/Scoreboard")
	Input.action_press("show_scoreboard")
	await get_tree().process_frame
	_assert_true(scoreboard.visible, "holding Tab should reveal the scoreboard during live play")
	Input.action_release("show_scoreboard")
	hud.call("add_kill_feed", "YOU", "TARGET", "RIFLE")
	_assert_equal(hud.get_node("HudRoot/KillFeed").get_child_count(), 1, "a kill should add a transient kill-feed entry")
	var telemetry: Node = main.get("training_telemetry") as Node
	telemetry.call("record_shot", {"hit": true, "position": Vector3(2.0, 1.0, 4.0), "damage_result": {"hit": true, "headshot": true}})
	telemetry.call("record_shot", {"hit": false, "damage_result": {}})
	telemetry.call("record_grenade", {"type": "smoke_grenade", "distance": 12.5, "flight_time": 1.2})
	GameState.set_training_target_count(1)
	GameState.register_hit(true)
	RoundManager.set_live()
	RoundManager.end_round("T", "ELIMINATION")
	main.call("_update_ui", true)
	_assert_true(hud.get_node("HudRoot/TrainingEnd").visible, "round completion should show the training summary")
	_assert_true(String(hud.get_node("HudRoot/TrainingEnd/Margin/Stack/Shots").text).contains("2 发"), "round debrief should show fired shots")
	_assert_true(String(hud.get_node("HudRoot/TrainingEnd/Margin/Stack/Shots").text).contains("爆头  1"), "round debrief should show headshots")
	_assert_true(String(hud.get_node("HudRoot/TrainingEnd/Margin/Stack/Accuracy").text).contains("50.0%"), "round debrief should calculate accuracy")
	_assert_true(String(hud.get_node("HudRoot/TrainingEnd/Margin/Stack/Grenade").text).contains("烟雾弹"), "round debrief should show the localized latest grenade")
	hud.call("toggle_training_telemetry")
	await get_tree().process_frame
	_assert_true(hud.get_node("HudRoot/TrainingTelemetry").visible, "F4 telemetry view should remain independently available")
	main.call("_on_round_restart_requested")
	main.call("_update_ui", true)
	await get_tree().process_frame
	_assert_true(not hud.get_node("HudRoot/TrainingEnd").visible, "new round should hide the completed-round debrief")
	_assert_equal(int((telemetry.call("get_snapshot") as Dictionary).get("shots", -1)), 0, "new round should reset round-only telemetry")
	await _cleanup_main(main)

func _test_pause_menu_blocks_combat_commands() -> void:
	var main: Node3D = _instantiate_main()
	await _await_main_ready()
	await main.call("_on_start_pressed")
	await _await_main_ready()

	var weapon_system: Node = main.get_node("WeaponSystem")
	var state: Dictionary = weapon_system.call("_current_state")
	state["ammo_in_mag"] = 20
	weapon_system.call("_store_current_state", state)
	main.call("_open_menu", false)

	var reload_event := InputEventAction.new()
	reload_event.action = "reload_weapon"
	reload_event.pressed = true
	main.call("_unhandled_input", reload_event)
	var snapshot: Dictionary = weapon_system.call("get_runtime_snapshot")
	_assert_true(not bool(snapshot.get("is_reloading", false)), "reload input should be ignored while the pause menu is open")

	await _cleanup_main(main)

func _test_freeze_allows_weapon_management() -> void:
	var main: Node3D = _instantiate_main()
	await _await_main_ready()
	await main.call("_on_start_pressed")
	await _await_main_ready()
	_assert_equal(String(RoundManager.get_state_name()), "Freeze", "fixture should remain in freeze")
	var weapon_system: Node = main.get_node("WeaponSystem")
	var state: Dictionary = weapon_system.call("_current_state")
	state["ammo_in_mag"] = maxi(0, int(state.get("ammo_in_mag", 12)) - 3)
	weapon_system.call("_store_current_state", state)
	var reload_event := InputEventAction.new()
	reload_event.action = "reload_weapon"
	reload_event.pressed = true
	main.call("_unhandled_input", reload_event)
	_assert_true(bool((weapon_system.call("get_runtime_snapshot") as Dictionary).get("is_reloading", false)), "freeze should allow reloading an owned weapon")
	await _cleanup_main(main)

func _test_economy_escalates_losses_and_caps_money() -> void:
	GameState.reset_runtime_state()
	GameState.player_team = "T"
	GameState.player_money = 0
	RoundManager.bomb_site = ""
	GameState.complete_round("CT", "ELIMINATION")
	_assert_equal(GameState.player_money, 1400, "first loss should grant the base loss bonus")
	GameState.complete_round("CT", "ELIMINATION")
	_assert_equal(GameState.player_money, 3300, "second consecutive loss should escalate to 1900")
	GameState.player_money = 15900
	GameState.register_hit(true, "knife")
	_assert_equal(GameState.player_money, GameState.MAX_MONEY, "knife reward should respect the money cap")

func _test_player_damage_tags_and_death_ends_round() -> void:
	var main: Node3D = _instantiate_main()
	await _await_main_ready()
	await main.call("_on_start_pressed")
	await _await_main_ready()
	RoundManager.set_live()
	await get_tree().process_frame
	var player: CharacterBody3D = main.get_node("Player")
	_assert_equal(int(player.call("calculate_fall_damage", 9.5)), 0, "short falls should not damage the player")
	_assert_true(int(player.call("calculate_fall_damage", 15.0)) > 0, "high-impact falls should deal armor-bypassing damage")
	GameState.player_armor = 100
	var damage_result: Dictionary = player.call("apply_hitscan_damage", 20, player.global_position, 0.5, false)
	_assert_equal(damage_result.get("remaining_health"), 90, "armor penetration should split incoming damage from health")
	_assert_true(float(player.call("resolve_move_speed", false)) < 3.1, "taking damage should apply classic tagging slowdown")
	var death_result: Dictionary = player.call("apply_hitscan_damage", 250, player.global_position, 1.0, false)
	GameState.set_scoreboard_combatants([])
	GameState.record_scoreboard_damage("CT-FIXTURE", "CT", death_result)
	_assert_true(bool(death_result.get("killed", false)), "lethal damage should mark the player dead")
	_assert_true(bool(player.get("is_dead")), "player controller should retain the dead state")
	_assert_equal(String(RoundManager.get_state_name()), "Live", "surviving teammates must keep the round alive")
	_assert_equal(String(main.get_node("C4Device").get("device_state")), "dropped", "player death must leave C4 recoverable")
	for actor in main.get_node("CombatSandbox").get_children():
		if String(actor.get("team")) == GameState.player_team:
			actor.set("is_dead", true)
	main.call("_check_team_elimination")
	_assert_equal(String(RoundManager.get_state_name()), "Round End", "whole squad elimination should end the round")
	_assert_equal(String(RoundManager.round_winner), "CT", "whole T squad elimination should award CT")
	_assert_equal(int((GameState.unit_scoreboard.get("你", {}) as Dictionary).get("deaths", 0)), 1, "AI damage should record the player death under the stable player identity")
	_assert_true(not GameState.unit_scoreboard.has("战术单位"), "player death should not create a phantom scoreboard target")
	await _cleanup_main(main)

func _test_knife_and_grenade_equipment_are_actionable() -> void:
	var main: Node3D = _instantiate_main()
	await _await_main_ready()
	await main.call("_on_start_pressed")
	await _await_main_ready()
	RoundManager.set_live()
	var equipment: Node = main.get_node("TacticalEquipment")
	equipment.call("select_knife")
	_assert_equal(GameState.current_weapon_slot, 2, "knife should occupy the third equipment slot")
	_assert_true(float(main.get_node("Player").call("get_equipped_movement_multiplier")) > 1.0, "holding the knife should grant the fastest movement tier")
	RoundManager.start_round()
	GameState.player_money = 1000
	main.call("_purchase_item", "he_grenade")
	RoundManager.set_live()
	_assert_true(bool(equipment.call("select_next_grenade")), "grenade slot should select a purchased grenade")
	var result := equipment.call("use_primary", main.get_node("Player")) as Dictionary
	_assert_true(bool(result.get("queued", false)), "primary fire should start a grenade throw")
	equipment.call("tick", 0.31)
	_assert_equal(result.get("type"), "he_grenade", "first grenade selection should use HE")
	await _cleanup_main(main)

func _test_heavy_stab() -> void:
	var main := _instantiate_main()
	await _await_main_ready()
	await main.call("_on_start_pressed")
	await _await_main_ready()
	main.call("_on_player_ready")
	main.set_process(false)
	var player: CharacterBody3D = main.get_node("Player")
	player.set_physics_process(false)
	player.global_position = Vector3(0, 8, 0)
	var camera: Camera3D = player.call("get_camera_node")
	var target: CharacterBody3D = ACTOR_SCENE.instantiate()
	main.add_child(target)
	target.set_physics_process(false)
	target.global_position = camera.global_position - camera.global_transform.basis.z * 1.4 - Vector3.UP * 0.18
	target.call("configure_from_record", {"team": "enemy", "health": 500, "armor": 0})
	await get_tree().physics_frame
	await get_tree().physics_frame
	var equipment: Node = main.get_node("TacticalEquipment")
	equipment.call("select_knife")
	_assert_true(InputMap.has_action("fire_secondary"), "right mouse has an actual input mapping")
	_assert_true((equipment.call("use_secondary", player) as Dictionary).get("queued", false), "heavy stab starts")
	_assert_equal(target.get("current_health"), 500, "windup cannot apply immediate damage")
	equipment.call("tick", 0.21)
	_assert_equal(target.get("current_health"), 500, "damage waits for the stabbing contact frame")
	equipment.call("tick", 0.02)
	_assert_equal(target.get("current_health"), 435, "heavy contact applies 65 through the real damage path")
	_assert_true((equipment.call("use_primary", player) as Dictionary).is_empty(), "slash cannot bypass heavy cooldown")
	equipment.call("tick", 1.0)
	target.global_position = camera.global_position - camera.global_transform.basis.z * 2.4 - Vector3.UP * 0.18
	await get_tree().physics_frame
	equipment.call("use_secondary", player)
	equipment.call("tick", 1.0)
	_assert_equal(target.get("current_health"), 435, "heavy stab misses outside shorter reach")
	equipment.call("use_primary", player)
	equipment.call("tick", 0.13)
	_assert_equal(target.get("current_health"), 395, "slash reaches farther and applies 40")
	await _cleanup_main(main)

func _test_pending_use_cancellation() -> void:
	var main := _instantiate_main()
	await _await_main_ready()
	await main.call("_on_start_pressed")
	await _await_main_ready()
	main.call("_on_player_ready")
	main.set_process(false)
	var equipment: Node = main.get_node("TacticalEquipment")
	var player: CharacterBody3D = main.get_node("Player")
	equipment.call("purchase_grenade", "he_grenade")
	equipment.call("select_next_grenade")
	equipment.call("use_primary", player)
	equipment.call("select_knife")
	equipment.call("tick", 1.0)
	_assert_equal((equipment.get("grenade_counts") as Dictionary)["he_grenade"], 1, "switch before release preserves the grenade")
	equipment.call("select_next_grenade")
	equipment.call("use_primary", player)
	main.call("_open_menu", false)
	main.call("_process", 0.5)
	_assert_equal((equipment.get("grenade_counts") as Dictionary)["he_grenade"], 1, "pause cancels release before equipment tick")
	main.call("_resume_game")
	equipment.call("tick", 1.0)
	equipment.call("use_primary", player)
	equipment.call("tick", 0.31)
	_assert_equal((equipment.get("grenade_counts") as Dictionary)["he_grenade"], 0, "released grenade is consumed once")
	main.call("_open_menu", false)
	main.call("_process", 0.5)
	_assert_equal(equipment.get("equipped"), "knife", "pause after release cannot cancel inventory recovery and strand an empty grenade slot")
	for projectile in get_tree().get_nodes_in_group("grenade_projectiles"):
		projectile.queue_free()
	await _cleanup_main(main)

func _test_hands_actions() -> void:
	var main := _instantiate_main()
	await _await_main_ready()
	main.set_process(false)
	var view: Node = main.get_node("Player/CameraPivot/Camera3D/WeaponViewModel")
	var hands: Node = view.get("hands")
	_assert_equal((hands.call("snapshot") as Dictionary).get("joints"), 32, "both hands have wrist and finger joints")
	view.call("set_equipment", "knife", false)
	view.call("play_equipment_use", "knife_heavy")
	var right: Node3D = hands.get("right")
	var rest := right.position
	var animator: AnimationPlayer = hands.get("animator")
	animator.seek(0.22, true)
	_assert_true(right.position.distance_to(rest) > 0.20, "heavy stab moves the wrist and attached blade forward")
	view.call("set_weapon_slot", 1, false)
	_assert_equal(hands.get("action"), "idle", "weapon switching clears the prior stab")
	view.call("play_reload_started")
	animator.seek(0.5, true)
	_assert_true(float(hands.get("grip")) < 0.85, "reload animates fingers as well as the weapon root")
	view.call("play_reload_finished")
	_assert_equal(hands.get("action"), "idle", "reload completion returns to grip")
	view.call("play_reload_started")
	view.call("set_objective_action", "defuse")
	view.call("set_reload_paused", true)
	_assert_true(not view.get("_reload_active"), "objective animation replaces and clears the prior visual reload")
	_assert_equal(animator.speed_scale, 1.0, "an active objective cannot inherit the paused reload speed")
	_assert_equal(hands.get("action"), "defuse", "objective interaction animates the hands")
	view.call("set_objective_action", "")
	_assert_equal(hands.get("action"), "idle", "released interaction cannot leave a looping hand action")
	await _cleanup_main(main)

func _test_sleeve_contacts() -> void:
	var main := _instantiate_main()
	await get_tree().physics_frame
	var view: Node3D = main.get_node("Player/CameraPivot/Camera3D/WeaponViewModel")
	var hands: Node3D = view.get("hands")
	for weapon_name in ["RifleModel", "PistolModel"]:
		for part in hands.get_node("Right/" + weapon_name).find_children("GEO-*", "MeshInstance3D", true, false):
			if "-sleeve-" in part.name or "-glove-" in part.name:
				_assert_true(not part.visible, "static imported weapon arms must not overlap articulated hands")
	for kind in ["rifle", "pistol", "knife", "he_grenade", "c4"]:
		hands.call("set_equipment", kind, false)
		for action_name in ["idle", "reload", "knife_heavy", "throw", "plant"]:
			if action_name != "idle":
				hands.call("play_action", action_name, 0.95)
				(hands.get("animator") as AnimationPlayer).seek(0.22, true)
			hands.call("_process", 0.0)
			for label in ["Right", "Left"]:
				var wrist: Node3D = hands.get(label.to_lower())
				var sleeve: Node3D = hands.get_node(label + "Forearm")
				var sleeve_end := sleeve.to_global(Vector3(0, 0.5, 0))
				var cuff_anchor := wrist.to_global(Vector3(0, 0, 0.055))
				_assert_true(sleeve_end.distance_to(cuff_anchor) < 0.0001, "cloth must stay seated at the animated glove cuff")
	await _cleanup_main(main)


func _test_reload_pause_and_cancel() -> void:
	var main := _instantiate_main()
	await _await_main_ready()
	await main.call("_on_start_pressed")
	await _await_main_ready()
	main.call("_on_player_ready")
	main.set_process(false)
	var weapon: Node = main.get_node("WeaponSystem")
	var state: Dictionary = weapon.call("_current_state")
	state["ammo_in_mag"] = 5
	weapon.call("_store_current_state", state)
	weapon.call("request_reload")
	var view: Node = main.get_node("Player/CameraPivot/Camera3D/WeaponViewModel")
	_assert_true(view.get("_reload_active"), "actual reload signal starts hand action")
	main.call("_open_menu", false)
	main.call("_process", 0.2)
	var hands: Node = view.get("hands")
	_assert_equal((hands.get("animator") as AnimationPlayer).speed_scale, 0.0, "pause freezes reload time and its hand action together")
	main.call("_resume_game")
	main.call("_process", 0.05)
	_assert_equal((hands.get("animator") as AnimationPlayer).speed_scale, 1.0, "resume continues hand animation")
	main.get_node("TacticalEquipment").call("select_knife")
	_assert_true(not (weapon.call("get_runtime_snapshot") as Dictionary).get("is_reloading"), "switching to knife cancels the actual reload")
	_assert_equal((weapon.call("get_runtime_snapshot") as Dictionary).get("ammo_in_mag"), 5, "canceled reload cannot grant ammo")
	main.get_node("TacticalEquipment").call("select_firearm")
	weapon.call("request_reload")
	var player: Node3D = main.get_node("Player")
	var target: Dictionary = (main.call("_build_radar_snapshot") as Dictionary).get("targets")[0]
	player.set_physics_process(false)
	player.global_position.x = target.x
	player.global_position.z = target.z
	Input.action_press("interact")
	main.call("_process", 0.1)
	_assert_equal(hands.get("action"), "plant", "real E input replaces reload with C4 hand animation")
	_assert_equal((hands.get("animator") as AnimationPlayer).speed_scale, 1.0, "real objective action keeps animating")
	_assert_true(not (weapon.call("get_runtime_snapshot") as Dictionary).get("is_reloading"), "objective cancels the actual firearm reload")
	_assert_true(GameState.weapon_status_text != "换弹中", "objective must clear the stale reload HUD message")
	Input.action_release("interact")
	await _cleanup_main(main)

func _test_buy_plant_defuse_round_loop() -> void:
	var main: Node3D = _instantiate_main()
	await _await_main_ready()
	await main.call("_on_start_pressed")
	await _await_main_ready()
	var weapon_system: Node = main.get_node("WeaponSystem")
	GameState.player_money = 4000
	main.call("_purchase_item", "rifle")
	var purchased: Dictionary = weapon_system.call("get_runtime_snapshot")
	_assert_equal(purchased.get("weapon_slot"), 0, "buying a rifle during freeze should own and equip it")
	_assert_equal(GameState.player_money, 1300, "rifle purchase should deduct its classic-style price")
	RoundManager.set_live()
	await get_tree().process_frame
	var radar: Dictionary = main.call("_build_radar_snapshot")
	var targets: Array = radar.get("targets", [])
	_assert_true(not targets.is_empty(), "selected map should expose a bomb target")
	if not targets.is_empty():
		var target: Dictionary = targets[0]
		var player: CharacterBody3D = main.get_node("Player")
		player.global_position.x = float(target.get("x", 0.0))
		player.global_position.z = float(target.get("z", 0.0))
		Input.action_press("interact")
		_assert_true(bool(main.call("_try_plant_c4")), "T player should begin planting C4 inside an objective zone")
		main.call("_update_objective_interaction", 3.3)
		Input.action_release("interact")
		_assert_equal(String(RoundManager.get_state_name()), "Bomb Planted", "planting should enter the bomb timer state")
		GameState.player_team = "CT"
		GameState.player_defuse_kit = true
		Input.action_press("interact")
		_assert_true(bool(main.call("_try_begin_objective_interaction")), "CT should begin defusing while holding interact near C4")
		main.call("_update_objective_interaction", 5.1)
		Input.action_release("interact")
		_assert_equal(String(RoundManager.get_state_name()), "Round End", "defuse should close the round")
		_assert_equal(String(RoundManager.round_winner), "CT", "successful defuse should award CT")
		_assert_equal(GameState.friendly_score, 1, "CT score should increment after defuse")
		main.call("_on_round_restart_requested")
		await _await_main_ready()
		_assert_equal(String(RoundManager.get_state_name()), "Freeze", "round restart should return to freeze/buy time")
		_assert_equal(GameState.player_health, 100, "new round should restore player health")
		_assert_equal(weapon_system.call("get_runtime_snapshot").get("weapon_slot"), 0, "surviving player should retain the purchased rifle next round")
		GameState.player_team = "T"
		# This fixture switches sides manually; assign the new local carrier too.
		main.get_node("C4Device").call("set_carried", "T", player.get_instance_id())
		RoundManager.set_live()
		await get_tree().process_frame
		player.global_position.x = float(target.get("x", 0.0))
		player.global_position.z = float(target.get("z", 0.0))
		Input.action_press("interact")
		_assert_true(bool(main.call("_try_plant_c4")), "next round should provide a fresh carried C4")
		main.call("_update_objective_interaction", 3.3)
		Input.action_release("interact")
		RoundManager.call("_process", RoundManager.bomb_duration + 0.1)
		_assert_equal(String(RoundManager.round_winner), "T", "expired bomb timer should award T")
		_assert_equal(GameState.player_squad_score, 2, "the stable player squad should retain both scripted role wins")
	await _cleanup_main(main)

func _test_frozen_classic_layout() -> void:
	await preload("res://scripts/tests/LayoutVerifierFixtures.gd").run(self)
	var source_path := "user://classic-frozen-source-test.txt"
	var manifest_path := "user://classic-frozen-manifest-test.json"
	var file := FileAccess.open(source_path, FileAccess.WRITE)
	file.store_string("audited collision")
	file.close()
	var spawns := [[0, 1, 0], [1, 1, 0], [2, 1, 0], [3, 1, 0], [4, 1, 0]]
	var expected := {
		"navigationGraph": {"points": [[0, 1, 0], [1, 1, 0]], "links": [{"from": 0, "to": 1}]},
		"objectives": [{"x": 10}, {"x": 20}], "matchSpawns": {"T": spawns, "CT": spawns},
	}
	var manifest := {"schema": 1, "collision_path": source_path, "collision_sha256": FileAccess.get_sha256(source_path), "level_sha256": {"res://data/levels/gatehouse.json": FileAccess.get_sha256("res://data/levels/gatehouse.json")}, "layout": expected}
	file = FileAccess.open(manifest_path, FileAccess.WRITE)
	file.store_string(JSON.stringify(manifest))
	file.close()
	var LayoutLoader := preload("res://scripts/level/ClassicMatchLayout.gd")
	var data := {"id": "gatehouse", "visual_scene": source_path}
	_assert_equal(LayoutLoader.load_authored(data, manifest_path), JSON.parse_string(JSON.stringify(expected)), "runtime must consume authored positions unchanged")
	data["match_manifest"] = manifest_path
	_assert_equal(LayoutLoader.load_authored(data), JSON.parse_string(JSON.stringify(expected)), "per-map manifest must work without the Dust II default")
	data["match_manifest"] = "user://missing-map-manifest.json"
	_assert_true(LayoutLoader.load_authored(data, manifest_path).is_empty(), "missing selected map baseline must not fall back to another map")
	data["match_manifest"] = manifest_path
	file = FileAccess.open(source_path, FileAccess.WRITE)
	file.store_string("modified collision")
	file.close()
	_assert_true(LayoutLoader.load_authored(data, manifest_path).is_empty(), "collision change must fail closed rather than regenerate routes")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(source_path))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(manifest_path))

func _test_classic_catalog() -> void:
	var ClassicCatalog := preload("res://scripts/level/LocalClassicMaps.gd")
	var previous_id := GameState.current_level_id
	for id in ClassicCatalog.MAPS:
		_assert_true(ClassicCatalog.is_classic(id), "new maps must be recognized as classic matches")
		GameState.current_level_id = id
		_assert_true(GameState.is_competitive_level(), "new maps must use competitive economy and buy phase")
	_assert_true(not ClassicCatalog.is_classic("unknown-classic-local"), "unregistered map names must not silently enable classic handling")
	for option in ClassicCatalog.installed_options():
		_assert_true(ClassicCatalog.MAPS.has(option.id), "only registered installed maps may appear")
	for id in ClassicCatalog.MAPS:
		var rebuilt: Dictionary = ClassicCatalog.describe_option(id, {})
		_assert_true(String(rebuilt.name).contains("重建材质"), "missing provenance cannot claim original textures")
		var original: Dictionary = ClassicCatalog.describe_option(id, {"sourceTrace": {"originalTextures": true}})
		_assert_true(String(original.name).contains("原始材质"), "installed original textures need accurate menu labels")
		var overridden: Dictionary = ClassicCatalog.describe_option(id, {"sourceTrace": {"originalTextures": true}, "reconstructed_materials": true})
		_assert_true(String(overridden.name).contains("重建材质"), "runtime material override must override source provenance label")
	GameState.current_level_id = previous_id

func _test_return_to_maps() -> void:
	var main := _instantiate_main()
	await _await_main_ready()
	await main.call("_on_start_pressed")
	main.call("_open_menu", false)
	var menu := main.get_node("StartMenu")
	_assert_true((menu.get("map_select") as OptionButton).disabled, "paused match must not offer an ignored map selector")
	_assert_true((menu.get("_return_to_maps_button") as Button).visible, "paused match needs an explicit return-to-maps action")
	menu.emit_signal("return_to_maps_pressed")
	_assert_true(not main.get("game_started") and not GameState.match_active, "returning to selection must end the previous match")
	_assert_true(not (menu.get("map_select") as OptionButton).disabled, "map selector must work after leaving match")
	var next := int(main.call("find_level_option_index", "foundry-reforged"))
	main.call("_on_map_selected", next)
	_assert_equal(GameState.current_level_id, "foundry-reforged", "new selection must reach the actual game state")
	await _cleanup_main(main)

func _test_equipment_models() -> void:
	var main: Node3D = _instantiate_main()
	await _await_main_ready()
	await main.call("_on_start_pressed")
	await _await_main_ready()
	main.call("_set_buy_menu", false)
	var equipment: Node = main.get_node("TacticalEquipment")
	var view: Node = main.get_node("Player/CameraPivot/Camera3D/WeaponViewModel")
	equipment.call("select_knife")
	var state: Dictionary = view.call("get_debug_snapshot")
	_assert_equal(state.get("visible_equipment"), ["knife"], "knife selection shows only independent knife")
	_assert_true(not state.get("pistol_visible"), "knife must hide previous pistol")
	var event := InputEventAction.new()
	event.action = "weapon_slot_1"
	event.pressed = true
	main.call("_unhandled_input", event)
	_assert_equal(equipment.get("equipped"), "knife", "unowned rifle cannot leave knife equipped")
	event.action = "weapon_slot_2"
	main.call("_unhandled_input", event)
	_assert_equal((view.call("get_debug_snapshot") as Dictionary).get("equipped_kind"), "pistol", "reselecting same pistol restores model without gun switch signal")
	_assert_equal(GameState.current_weapon_slot, 1, "same gun reselection restores firearm HUD")
	for kind in ["he_grenade", "flash_grenade", "smoke_grenade"]:
		equipment.call("purchase_grenade", kind)
		equipment.call("select_next_grenade")
		state = view.call("get_debug_snapshot")
		_assert_equal(state.get("visible_equipment"), [kind], "grenade type has its own exclusive visible model")
	RoundManager.set_live()
	var result: Dictionary = equipment.call("use_primary", main.get_node("Player"))
	_assert_true(result.get("queued", false), "selected grenade starts a real throw")
	_assert_true(float((view.call("get_debug_snapshot") as Dictionary).get("use_blend")) > 0, "throw action produces visual feedback")
	equipment.call("tick", 0.31)
	await get_tree().process_frame
	var projectiles := get_tree().get_nodes_in_group("grenade_projectiles")
	_assert_true(not projectiles.is_empty(), "throw creates real projectile")
	if not projectiles.is_empty():
		_assert_true(projectiles[-1].get_node_or_null("SmokeGrenadeModel") != null, "world projectile uses same smoke shape as held grenade")
		_assert_true(not projectiles[-1].get_node("SmokeGrenadeModel/SafetyRing").visible, "thrown grenade no longer carries the pulled safety pin")
		_assert_true(not projectiles[-1].get_node("SmokeGrenadeModel/SafetyLever").visible, "lever releases when the grenade leaves the hand")
	equipment.call("reset_loadout")
	_assert_equal((view.call("get_debug_snapshot") as Dictionary).get("equipped_kind"), "pistol", "loadout reset restores gun model")
	await _cleanup_main(main)

func _test_c4_prompts() -> void:
	var main: Node3D = _instantiate_main()
	await _await_main_ready()
	await main.call("_on_start_pressed")
	await _await_main_ready()
	main.call("_set_buy_menu", false)
	var key := InputEventKey.new()
	key.keycode = KEY_5
	key.pressed = true
	main.call("_unhandled_input", key)
	var view: Node = main.get_node("Player/CameraPivot/Camera3D/WeaponViewModel")
	_assert_equal(
		(view.call("get_debug_snapshot") as Dictionary).get("equipped_kind"),
		"c4",
		"T carrier can inspect C4 via slot five"
	)
	RoundManager.set_live()
	# Observe a released combat frame after the buy UI closes.
	await get_tree().process_frame
	main.call("_process", 0.0)
	var hint := String(main.call("_get_objective_hint"))
	_assert_true(
		hint.contains("前往 A / B"),
		"outside site prompt gives destination rather than false plant instruction"
	)
	var player: CharacterBody3D = main.get_node("Player")
	var radar: Dictionary = main.call("_build_radar_snapshot")
	var target: Dictionary = radar["targets"][0]
	player.global_position.x = float(target["x"])
	player.global_position.z = float(target["z"])
	_assert_true(
		String(main.call("_get_objective_hint")).contains("[按住 E]"),
		"inside site prompts actual hold interaction"
	)
	Input.action_press("interact")
	main.call("_try_begin_objective_interaction")
	main.call("_update_objective_interaction", 1.0)
	_assert_true(
		String(main.call("_get_objective_hint")).contains("松开即取消"),
		"active plant explains cancellation"
	)
	Input.action_release("interact")
	main.call("_update_objective_interaction", 0.01)
	_assert_true(not RoundManager.is_objective_interacting(), "release cancels actual install")
	Input.action_press("fire_primary")
	main.call("_update_objective_interaction", 0.5)
	_assert_true(
		RoundManager.is_objective_interacting(),
		"holding primary while C4 selected starts actual install"
	)
	Input.action_release("fire_primary")
	main.call("_update_objective_interaction", 0.01)
	_assert_true(
		not RoundManager.is_objective_interacting(), "releasing C4 primary cancels actual install"
	)
	var c4: Node = main.get_node("C4Device")
	RoundManager.bomb_carried = false
	c4.call("drop_at", player.global_position)
	_assert_true(
		String(main.call("_get_objective_hint")).contains("拾取"), "near dropped C4 prompts pickup"
	)
	GameState.player_team = "CT"
	main.call("_unhandled_input", key)
	main.call("_process", 0.0)
	_assert_true(
		(view.call("get_debug_snapshot") as Dictionary).get("equipped_kind") != "c4",
		"CT cannot equip C4 and lost carrier model clears"
	)
	RoundManager.state = RoundManager.RoundState.BOMB_PLANTED
	c4.call("plant_at", player.global_position, "A")
	GameState.player_defuse_kit = false
	_assert_true(
		String(main.call("_get_objective_hint")).contains("10 秒"),
		"no kit prompt matches actual duration"
	)
	GameState.player_defuse_kit = true
	_assert_true(
		String(main.call("_get_objective_hint")).contains("5 秒"),
		"kit prompt matches actual duration"
	)
	await _cleanup_main(main)


func _test_bot_c4_ownership() -> void:
	var main: Node3D = _instantiate_main()
	await _await_main_ready()
	await main.call("_on_start_pressed")
	await _await_main_ready()
	main.call("_set_buy_menu", false)
	RoundManager.set_live()
	var sandbox: Node = main.get_node("CombatSandbox")
	var carrier: CharacterBody3D
	for actor in sandbox.get_children():
		if actor is CharacterBody3D and String(actor.get("team")) == "T":
			carrier = actor
			break
	_assert_true(is_instance_valid(carrier), "fixture contains a T bot")
	if not is_instance_valid(carrier):
		await _cleanup_main(main)
		return
	var player: CharacterBody3D = main.get_node("Player")
	var c4: Node = main.get_node("C4Device")
	c4.call("drop_at", carrier.global_position)
	RoundManager.bomb_carried = false
	var brain: Node = carrier.get_node("TacticalBotBrain")
	_assert_true(bool(brain.call("_try_pick_up_c4")), "actual bot pickup succeeds")
	brain.set("bomb_carrier", true)
	RoundManager.bomb_carried = true
	_assert_true(bool(c4.call("is_carried_by", carrier)), "C4 identifies actual bot owner")
	_assert_true(not bool(main.call("_player_has_c4")), "team-wide carried flag does not give player another C4")
	var hud: Dictionary = main.call("_build_hud_snapshot", GameState.get_hud_snapshot())
	_assert_true(not bool((hud.get("bomb", {}) as Dictionary).get("bomb_carried")), "HUD never says player carries a bot-owned C4")
	_assert_true(String(hud.get("objective_hint")).contains("队友携带"), "bot ownership displays cover-carrier hint")
	var key := InputEventKey.new()
	key.keycode = KEY_5
	key.pressed = true
	main.call("_unhandled_input", key)
	_assert_true(main.get_node("TacticalEquipment").get("equipped") != "c4", "slot five is rejected after bot pickup")
	var target: Dictionary = (main.call("_build_radar_snapshot") as Dictionary)["targets"][0]
	player.global_position.x = float(target["x"])
	player.global_position.z = float(target["z"])
	_assert_true(not bool(main.call("_try_begin_objective_interaction")), "E cannot duplicate bot C4 at bomb site")
	main.get_node("TacticalEquipment").call("select_c4")
	Input.action_press("fire_primary")
	main.call("_update_objective_interaction", 3.3)
	Input.action_release("fire_primary")
	_assert_true(not RoundManager.is_objective_interacting(), "even a stale C4 model cannot start planting via primary")
	main.call("_on_player_died")
	_assert_true(bool(c4.call("is_carried_by", carrier)), "player death cannot drop a bot-owned bomb")
	sandbox.call("_on_actor_killed", carrier.name, "T", carrier)
	_assert_equal(c4.get("device_state"), "dropped", "death of recovered bot owner drops actual C4")
	_assert_true(not RoundManager.bomb_carried, "owner death clears carried team flag")
	await _cleanup_main(main)

func _test_c4_ai_hint() -> void:
	var main: Node3D = _instantiate_main()
	await _await_main_ready()
	await main.call("_on_start_pressed")
	await _await_main_ready()
	RoundManager.interaction_owner = "ai"
	for interaction in ["plant", "defuse"]:
		RoundManager.interaction_type = interaction
		var action_team := "T" if interaction == "plant" else "CT"
		GameState.player_team = action_team
		_assert_true(String(main.call("_get_objective_hint")).contains("队友"), "same team objective interaction prompts covering ally")
		GameState.player_team = "CT" if action_team == "T" else "T"
		_assert_true(String(main.call("_get_objective_hint")).contains("敌方"), "opposite team interaction prompts stopping enemy")
		_assert_true(not String(main.call("_get_objective_hint")).contains("掩护"), "enemy action never instructs player to cover")
	RoundManager.cancel_objective_interaction()
	await _cleanup_main(main)


func _test_character_profiles() -> void:
	preload("res://scripts/tests/HandsLifecycleFixtures.gd").run(self)
	var Appearance = preload("res://scripts/characters/CharacterAppearance.gd")
	var original_settings := UserSettings.get_snapshot()
	UserSettings.apply_snapshot({"ct_appearance": "t-elite", "t_appearance": "../../bad"}, false)
	_assert_equal(UserSettings.ct_appearance, "ct-st6", "cross-team character choice must be rejected")
	_assert_equal(UserSettings.t_appearance, "t-phoenix", "unknown profile cannot become an asset path")
	var main := _instantiate_main()
	await _await_main_ready()
	var view: Node3D = main.get_node("Player/CameraPivot/Camera3D/WeaponViewModel")
	var hands: Node3D = view.get("hands")
	var previous_team := GameState.player_team
	for team in ["CT", "T"]:
		GameState.player_team = team
		for id in Appearance.PROFILES[team]:
			UserSettings.apply_snapshot({"ct_appearance": id} if team == "CT" else {"t_appearance": id}, false)
			hands.call("_process", 0.0)
			_assert_equal(hands.call("snapshot").appearance, id, "team/profile switch must update the actual first-person mesh")
			var native: Node3D = hands.get("_native_hands")
			_assert_equal(native != null, Appearance.available(id), "local assets must load when installed and fall back when absent")
			if native == null:
				continue
			var pinned_right_grip := Quaternion.IDENTITY
			for action_name in ["idle", "reload", "knife_heavy", "throw", "plant", "defuse"]:
				hands.call("set_equipment", "knife", false)
				if action_name != "idle":
					hands.call("play_action", action_name, 0.95)
					(hands.get("animator") as AnimationPlayer).seek(0.22, true)
				hands.call("_process", 0.0)
				for side in ["L", "R"]:
					var rig: Dictionary = native.rigs[side]
					var skeleton: Skeleton3D = rig.skeleton
					skeleton.force_update_all_bone_transforms()
					if side == "R":
						var finger_pose := skeleton.get_bone_pose_rotation(skeleton.find_bone("finger_middle_1_R"))
						if action_name == "idle":
							pinned_right_grip = finger_pose
						elif action_name in ["reload", "plant", "defuse"]:
							_assert_true(finger_pose.is_equal_approx(pinned_right_grip), "the hand holding equipment must retain its grip while the other hand works")
					var wrist: Node3D = hands.get("right" if side == "R" else "left")
					var actual_wrist := skeleton.global_transform * skeleton.get_bone_global_pose(rig.hand).origin
					_assert_true(actual_wrist.distance_to(wrist.global_position) < 0.005, "native glove stays on weapon wrist through every action")
					var elbow := hands.to_global(Vector3(0.36 if side == "R" else -0.36, -0.36, 0.06))
					var actual_elbow := skeleton.global_transform * skeleton.get_bone_global_pose(rig.forearm).origin
					_assert_true(actual_elbow.distance_to(elbow) < 0.005, "native cloth remains anchored to the elbow")
	GameState.player_team = previous_team
	UserSettings.apply_snapshot(original_settings, false)
	await _cleanup_main(main)


func _test_official_equipment_contract() -> void:
	var Official = preload("res://scripts/player/OfficialEquipment.gd")
	_assert_true(not Official.available("../../other"), "unknown equipment cannot become a local resource path")
	var previous_team := GameState.player_team
	var main := _instantiate_main()
	await _await_main_ready()
	var view: Node3D = main.get_node("Player/CameraPivot/Camera3D/WeaponViewModel")
	for team in ["CT", "T", "CT"]:
		GameState.player_team = team
		view.call("set_weapon_slot", 0, false)
		view.call("_process", 0.0)
		var snapshot: Dictionary = view.call("get_debug_snapshot")
		for kind in ["rifle", "pistol", "knife", "c4"]:
			var key: String = Official.item_key(kind, team)
			_assert_equal(snapshot["official_" + kind], key if Official.available(key) else "", "team changes select actual installed equipment with project fallback")
		if Official.available(Official.item_key("rifle", team)):
			var rifle: Node3D = view.get("rifle_model")
			_assert_true(rifle.position.length() < 0.0001, "native attachment origin stays exactly on the animated wrist")
			_assert_true(Official.play(rifle, "reload", 2.0), "original weapon reload track must be usable")
			view.call("play_reload_started")
			var skeleton := rifle.find_children("*", "Skeleton3D", true, false)[0] as Skeleton3D
			var clip_bone := skeleton.find_bone("clip")
			_assert_true(clip_bone >= 0, "original rifle must retain its actual magazine bone")
			if clip_bone >= 0:
				var largest_motion := 0.0
				for player in rifle.find_children("*", "AnimationPlayer", true, false):
					if not player.has_animation("reload"):
						continue
					player.advance(0.1)
					player.seek(0.0, true)
					player.advance(0.0)
					var start := skeleton.get_bone_pose_position(clip_bone)
					for fraction in [0.25, 0.5, 0.75]:
						player.seek(player.get_animation("reload").length * fraction, true)
						player.advance(0.0)
						largest_motion = maxf(largest_motion, start.distance_to(skeleton.get_bone_pose_position(clip_bone)))
				_assert_true(largest_motion > 0.02, "native reload must animate the real magazine instead of only moving the whole gun")
			view.call("set_reload_paused", true)
			for player in rifle.find_children("*", "AnimationPlayer", true, false):
				_assert_equal(player.speed_scale, 0.0, "pause freezes native magazine/bolt animation with the hands")
			view.call("set_reload_paused", false)
			view.call("play_reload_finished")
			view.call("set_equipment", "knife", false)
			_assert_true(not rifle.visible, "switching to native knife hides previous firearm")
		var world: Node3D = main.get_node("C4Device/MeshRoot/Visual")
		_assert_equal(world.get_meta("official_cs", ""), "c4-world" if Official.available("c4-world") else "", "C4 world state uses installed original mesh with unchanged objective controller")
	if Official.available("rifle-t") and Official.available("rifle-ct"):
		GameState.player_team = "T"
		view.call("set_weapon_slot", 0, false)
		var installed: Dictionary = Official._items["rifle-ct"]
		Official._items.erase("rifle-ct")
		GameState.player_team = "CT"
		view.call("set_weapon_slot", 0, false)
		_assert_equal(view.call("get_debug_snapshot").official_rifle, "", "partial installation must restore project rifle instead of retaining the previous team's native gun")
		Official._items["rifle-ct"] = installed
		GameState.player_team = "T"
		view.call("set_weapon_slot", 0, false)
		GameState.player_team = "CT"
		view.call("set_weapon_slot", 0, false)
		_assert_equal(view.call("get_debug_snapshot").official_rifle, "rifle-ct", "restored native data must remain usable on the next team switch")
	GameState.player_team = previous_team
	await _cleanup_main(main)
