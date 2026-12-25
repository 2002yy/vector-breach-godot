extends Node

const RouteFixtures = preload("res://scripts/tests/BotRouteProgressFixtures.gd")

const ACTOR_SCENE = preload("res://scenes/combat/TacticalActor.tscn")
const PLAYER_SCENE = preload("res://scenes/player/Player.tscn")
const ShapeBuilder = preload("res://scripts/level/ShapeBuilder.gd")
const BotNavigationModel = preload("res://scripts/ai/BotNavigationModel.gd")
const BotNavigationState = preload("res://scripts/ai/BotNavigationState.gd")
const BotCombatExecutor = preload("res://scripts/ai/BotCombatExecutor.gd")
const BotViewControl = preload("res://scripts/ai/BotViewControl.gd")
const BotMapSemantics = preload("res://scripts/ai/BotMapSemantics.gd")
const BotProfile = preload("res://scripts/ai/BotProfile.gd")
const BotDecision = preload("res://scripts/ai/BotDecision.gd")
const LearnedMovePolicyScript = preload("res://scripts/ai/LearnedMovePolicy.gd")

var _failures: PackedStringArray = []
var _passes: int = 0

func _ready() -> void:
	await _run_test("shared_weapon_pose_navigation_limits", _test_shared_movement)
	await _run_test("prepared_topology_preserves_independent_navigation", _test_prepared_navigation)
	await _run_test("oscillation_detection_and_bounded_waypoint_reselection", _test_route_progress)
	await _run_test("navigation_state_recovery_budget", _test_navigation_state_recovery_budget)
	await _run_test("combat_executor_state", _test_combat_executor_state)
	await _run_test("utility_objective_self_defense_keeps_task", _test_utility_objective_self_defense)
	await _run_test("attack_commitment_route", _test_attack_commitment_route)
	await _run_test("view_and_movement_are_independent", _test_view_and_movement)
	await _run_test("view_scan_finds_side_enemy", _test_view_scan_finds_side_enemy)
	await _run_test("map_semantics_extracts_space", _test_map_semantics_space)
	await _run_test("map_semantics_floor_and_static_cache", _test_map_semantics_cache)
	await _run_test("view_attention_uses_space_and_intel", _test_view_attention_uses_space)
	await _run_test("natural_observation_mode_bridge_and_priority", _test_natural_observation_mode)
	await _run_test("natural_observation_memory_and_damage_intel", _test_observation_memory_and_damage_intel)
	await _run_test("runtime_avoidance_transient_reset_and_stance", _test_runtime_avoidance_transient_reset_and_stance)
	await _run_test("temporary_recovery_blockers_do_not_become_unreachable", _test_temporary_recovery_blockers)
	await _run_test("multirate_schedule_staggers_perception_and_decision", _test_multirate_schedule)
	await _run_test("schedule_emergency_events_and_real_time_timers", _test_schedule_emergency_and_timers)
	await _run_test("bot_profile_difficulty_personality_and_weapon", _test_bot_profile)
	await _run_test("learned_move_feature_parity_override_and_fallback", _test_learned_move_policy)
	await _run_test("bot_configuration_uses_route_and_classic_timing", _test_bot_configuration_uses_route_and_classic_timing)
	await _run_test("freeze_holds_then_live_patrols", _test_freeze_holds_then_live_patrols)
	await _run_test("long_navigation_edge_preserves_forward_progress", _test_long_navigation_edge)
	await _run_test("holding_ally_yields_to_passing_teammate", _test_teammate_yield)
	await _run_test("walkable_ramp_is_not_a_wall", _test_walkable_ramp_is_not_a_wall)
	await _run_test("bot_walks_from_flat_ground_onto_steep_ramp", _test_ramp_entry)
	await _run_test("bot_climbs_low_steps_but_keeps_tall_cover_blocking", _test_low_steps)
	await _run_test("dense_portal_path_keeps_authored_arrival_radius", _test_portal_arrival)
	await _run_test("five_player_economy_uses_per_player_thresholds", _test_five_player_economy)
	await _run_test("opponent_sound_triggers_investigation", _test_opponent_sound_triggers_investigation)
	await _run_test("investigation_uses_connected_navigation_graph", _test_investigation_uses_connected_navigation_graph)
	await _run_test("navigation_attributes_prefer_cover_and_apply_crouch", _test_navigation_attributes_prefer_cover_and_apply_crouch)
	await _run_test("navigation_model_preserves_weighted_path_choice", _test_navigation_model_preserves_weighted_path_choice)
	await _run_test("dense_native_navigation_preserves_danger_and_reconfigure", _test_dense_native_navigation)
	await _run_test("blocked_bot_detects_stall_and_recovers", _test_blocked_bot_detects_stall_and_recovers)
	await _run_test("local_avoidance_modes_both_recover_and_report", _test_local_avoidance_modes)
	await _run_test("visible_enemy_is_acquired_then_burst_fired", _test_visible_enemy_is_acquired_then_burst_fired)
	await _run_test("visible_enemy_wins_over_nearer_occluded_enemy", _test_visible_enemy_wins_over_nearer_occluded_enemy)
	await _run_test("pistol_bot_buys_rifle_before_utility_once", _test_pistol_bot_buys_rifle_before_utility_once)
	await _run_test("bot_uses_ladder_and_water_semantics", _test_bot_uses_ladder_and_water_semantics)
	await _run_test("bot_reacts_to_damage_source", _test_bot_reacts_to_damage_source)
	await _run_test("bot_records_dynamic_danger_and_reroutes", _test_bot_records_dynamic_danger_and_reroutes)
	await _run_test("bot_switches_to_knife_at_close_range", _test_bot_switches_to_knife_at_close_range)
	await _run_test("knife_commit_pursues_stationary_target_into_reach", _test_knife_pursuit)
	await _run_test("combat_side_step_stops_at_obstruction", _test_blocked_side_step)
	await _run_test("bot_dodges_and_crouches_during_combat", _test_bot_dodges_and_crouches_during_combat)
	await _run_test("bot_retreats_at_low_health", _test_bot_retreats_at_low_health)
	await _run_test("bot_spray_plan_scales_with_distance", _test_bot_spray_plan_scales_with_distance)
	await _run_test("bot_strafes_without_orbiting_target", _test_bot_strafes_without_orbiting_target)
	await _run_test("bot_applies_recoil_compensation_during_spray", _test_bot_applies_recoil_compensation_during_spray)
	await _run_test("local_character_rig_and_fallback", _test_character_rig)
	await _run_test("visual_actor_keeps_collision_and_hit_model_independent", _test_visual_actor_keeps_collision_and_hit_model_independent)
	await _run_test("bot_motion_pace_and_bounded_combat_shuffle", _test_motion_pace)
	await _run_test("team_brain_site_choice_and_defender_split", _test_team_brain)
	await _run_test("team_plan_authority_and_replanning", _test_team_plan_authority)
	await _run_test("utility_support_executes_plan_target", _test_utility_support_executes_plan_target)
	await _run_test("utility_hold_does_not_patrol", _test_utility_hold_does_not_patrol)
	await _run_test("team_order_blocks_route_rotation", _test_team_order_blocks_route_rotation)
	await _run_test("team_plan_post_plant_carrier_and_shared_orders", _test_team_plan_post_plant_carrier_and_shared_orders)
	await _run_test("perception_snapshot_and_memory", _test_perception_snapshot_and_memory)
	await _run_test("perception_hides_unseen_target", _test_perception_hides_unseen_target)
	if _failures.is_empty():
		print("[TacticalBotTests] PASS (%d tests)" % _passes)
		get_tree().quit(0)
		return
	push_error("[TacticalBotTests] FAIL (%d/%d failed)" % [_failures.size(), _passes + _failures.size()])
	for failure in _failures:
		push_error("  - %s" % failure)
	get_tree().quit(1)

func _test_prepared_navigation() -> void:
	preload("res://scripts/tests/PreparedNavigationFixtures.gd").run(self)

func _test_motion_pace() -> void:
	await preload("res://scripts/tests/BotMotionFixtures.gd").run(self)

func _test_dense_native_navigation() -> void:
	var model := BotNavigationModel.new()
	var graph := {"points": [], "links": []}
	for z in range(20):
		for x in range(20):
			var index := z * 20 + x
			graph.points.append([float(x), 0.0, float(z)])
			if x > 0:
				graph.links.append([index - 1, index])
			if z > 0:
				graph.links.append([index - 20, index])
	model.configure(graph)
	_assert_true(model.get("_uniform_search") != null, "dense ordinary graph uses native search")
	_assert_equal(model.nearest_index(Vector3(17.1, 0, 12.1)), 257, "native closest node agrees with geometry")
	var empty_danger: Array[Dictionary] = []
	var direct := model.find_path(0, 19, empty_danger)
	_assert_equal(direct.size(), 20, "native path follows shortest straight corridor")
	var danger: Array[Dictionary] = [{"position": Vector3(9, 0, 0), "radius": 5.0, "intensity": 100.0}]
	var detour := model.find_path(0, 19, danger)
	_assert_true(detour.size() > direct.size(), "live danger still selects the longer safer detour")
	_assert_true(detour.any(func(index: int) -> bool: return model.points[index].z >= 4.0), "detour clears dangerous corridor")
	_assert_equal(model.find_path(0, 19, empty_danger), direct, "expired danger returns to ordinary route")
	_assert_true(model.find_path(0, 400, empty_danger).is_empty(), "invalid goal is rejected")
	graph.links[0] = {"from": 0, "to": 1, "cover": 0.8}
	model.configure(graph)
	_assert_true(model.get("_uniform_search") == null, "weighted graph cannot use Euclidean shortcut")
	model.configure({"points": [[0, 0, 0], [1, 0, 0]], "links": []})
	_assert_true(model.find_path(0, 1, empty_danger).is_empty(), "reconfigure discards previous native topology")

func _test_route_progress() -> void:
	RouteFixtures.oscillation_and_blocked_nodes(self)


func _test_navigation_state_recovery_budget() -> void:
	var model := BotNavigationModel.new()
	model.configure(
		{"points": [[0, 1, 0], [0, 1, 2], [0, 1, 4]], "links": [[0, 1], [1, 2]]}
	)
	var state := BotNavigationState.new()
	state.configure(model)
	var stalled := Vector3(0, 1, 2)
	_assert_true(not state.note_stalled(stalled), "first stall only replans")
	_assert_equal(int(state.blocked_points.size()), 1, "the stalled waypoint is rejected")
	state.progress.attempts = 3
	_assert_true(state.note_stalled(stalled), "exhausted budget reports blocked")
	_assert_true(state.is_blocked(), "blocked cooldown starts")
	_assert_true(state.tick(3.0), "cooldown expiry asks for a repath")
	_assert_true(not state.is_blocked(), "cooldown clears")
	_assert_equal(int(state.progress.attempts), 0, "cooldown expiry resets route progress")
	_assert_true(state.tick(9.0), "blocked waypoint expiry asks for a repath")
	_assert_true(state.blocked_points.is_empty(), "expired waypoint is released")


func _test_utility_objective_self_defense() -> void:
	var fixture := await _make_fixture()
	var actor: CharacterBody3D = fixture.actor
	var player: CharacterBody3D = fixture.player
	GameState.player_team = "CT"
	GameState.bot_decision_enabled = true
	actor.call(
		"configure_from_record", {"team": "T", "aiEnabled": true, "aiCombatEnabled": true}
	)
	RoundManager.set_live()
	var brain: Node = actor.get_node("TacticalBotBrain")
	brain.call("configure_objective", "plant", Vector3(0, 1.15, -6), "A", true)
	player.global_position = Vector3(0.0, 1.05, -10.0)
	var before_ammo := int(brain.get("ammo_in_mag"))
	for _frame in range(45):
		await get_tree().physics_frame
	var snap: Dictionary = brain.get_snapshot()
	_assert_equal(String(snap.get("state", "")), "ENGAGE", "visible close enemy is fought")
	_assert_equal(
		String(brain.get("_executor").action), "objective", "self-defence keeps the plant task"
	)
	for _frame in range(45):
		await get_tree().physics_frame
	_assert_true(int(brain.get("_shot_count")) > 0, "self-defence actually fires")
	_assert_true(int(brain.get("ammo_in_mag")) <= before_ammo, "self-defence consumes ammo")
	GameState.bot_decision_enabled = false
	await _cleanup_fixture(fixture)


func _test_attack_commitment_route() -> void:
	var fixture := await _make_fixture()
	var actor: CharacterBody3D = fixture.actor
	actor.call(
		"configure_from_record", {"team": "T", "aiEnabled": true, "aiCombatEnabled": false}
	)
	RoundManager.set_live()
	var brain: Node = actor.get_node("TacticalBotBrain")
	brain.set("bomb_carrier", true)
	brain.call("configure_objective", "plant", actor.global_position + Vector3(0, 0, -20), "A", true)
	brain.call("record_dynamic_danger", actor.global_position + Vector3(0, 0, 5), 0.4)
	_assert_true(
		(brain.call("_route_danger_events") as Array).is_empty(),
		"final approach ignores gunshot detours"
	)
	brain.set("bomb_carrier", false)
	_assert_true(
		not (brain.call("_route_danger_events") as Array).is_empty(),
		"non-carrier still avoids dynamic danger"
	)
	await _cleanup_fixture(fixture)


func _test_view_and_movement() -> void:
	var fixture := await _make_fixture()
	var actor: CharacterBody3D = fixture.actor
	GameState.player_team = "T"
	actor.call(
		"configure_from_record", {"team": "T", "aiEnabled": true, "aiCombatEnabled": false}
	)
	RoundManager.set_live()
	var brain: Node = actor.get_node("TacticalBotBrain")
	var start := actor.global_position
	brain.call("configure_objective", "support", Vector3(10.0, 1.15, 6.0), "A")
	var max_offset := 0.0
	for _frame in range(100):
		await get_tree().physics_frame
		if Vector2(actor.velocity.x, actor.velocity.z).length() > 0.6:
			var movement_yaw := atan2(-actor.velocity.x, -actor.velocity.z)
			max_offset = maxf(
				max_offset, absf(wrapf(actor.rotation.y - movement_yaw, -PI, PI))
			)
	_assert_true(actor.global_position.distance_to(start) > 1.0, "the bot keeps moving")
	_assert_true(max_offset > 0.25, "the view sweeps away from the movement direction")
	await _cleanup_fixture(fixture)


func _test_view_scan_finds_side_enemy() -> void:
	var fixture := await _make_fixture()
	var actor: CharacterBody3D = fixture.actor
	var player: CharacterBody3D = fixture.player
	GameState.player_team = "CT"
	actor.call(
		"configure_from_record", {"team": "T", "aiEnabled": true, "aiCombatEnabled": true}
	)
	RoundManager.set_live()
	actor.rotation.y = -PI * 0.5
	var brain: Node = actor.get_node("TacticalBotBrain")
	brain.set("move_speed", 1.5)
	brain.call("configure_objective", "support", Vector3(20.0, 1.15, 6.0), "A")
	player.global_position = Vector3(5.0, 1.05, 16.0)
	var seen := false
	for _frame in range(260):
		await get_tree().physics_frame
		if bool(brain.get("_perception").visible):
			seen = true
			break
	_assert_true(seen, "shoulder checks find an enemy beside the route")
	await _cleanup_fixture(fixture)

	# Control: with the sweep disabled the same flank stays outside the view.
	var control := await _make_fixture()
	var control_actor: CharacterBody3D = control.actor
	var control_player: CharacterBody3D = control.player
	GameState.player_team = "CT"
	control_actor.call(
		"configure_from_record",
		{"team": "T", "aiEnabled": true, "aiCombatEnabled": true}
	)
	RoundManager.set_live()
	control_actor.rotation.y = -PI * 0.5
	var control_brain: Node = control_actor.get_node("TacticalBotBrain")
	control_brain.set("move_speed", 1.5)
	control_brain.get("_view").set("scan_enabled", false)
	control_brain.call("configure_objective", "support", Vector3(20.0, 1.15, 6.0), "A")
	control_player.global_position = Vector3(5.0, 1.05, 16.0)
	var control_seen := false
	for _frame in range(260):
		await get_tree().physics_frame
		if bool(control_brain.get("_perception").visible):
			control_seen = true
			break
	_assert_true(not control_seen, "without the sweep the same flank is not observed")
	await _cleanup_fixture(control)


func _test_map_semantics_space() -> void:
	var fixture := await _make_fixture()
	var actor: CharacterBody3D = fixture.actor
	var world: Node = fixture.world
	actor.call(
		"configure_from_record", {"team": "T", "aiEnabled": true, "aiCombatEnabled": false}
	)
	RoundManager.set_live()
	var brain: Node = actor.get_node("TacticalBotBrain")
	var semantics = brain.get("_map_semantics")
	BotMapSemantics.clear_shared_cache()
	var open_space: Dictionary = semantics.sample(actor.global_position)
	_assert_equal(String(open_space.get("space_class", "")), "open", "open floor reads as open space")
	for side in [-1.0, 1.0]:
		var wall := StaticBody3D.new()
		wall.collision_layer = 1
		var shape := CollisionShape3D.new()
		var box := BoxShape3D.new()
		box.size = Vector3(0.2, 3.0, 12.0)
		shape.shape = box
		wall.add_child(shape)
		wall.position = Vector3(
			actor.global_position.x + side * 1.05,
			actor.global_position.y + 1.5,
			actor.global_position.z
		)
		world.add_child(wall)
	await get_tree().physics_frame
	await get_tree().physics_frame
	BotMapSemantics.clear_shared_cache()
	var corridor: Dictionary = semantics.sample(actor.global_position)
	_assert_equal(String(corridor.get("space_class", "")), "corridor", "parallel walls read as a corridor")
	_assert_true(float(corridor.get("width", 99.0)) <= 2.4, "corridor width is measured")
	await _cleanup_fixture(fixture)


func _test_map_semantics_cache() -> void:
	var fixture := await _make_fixture()
	var actor: CharacterBody3D = fixture.actor
	actor.call(
		"configure_from_record", {"team": "T", "aiEnabled": true, "aiCombatEnabled": false}
	)
	RoundManager.set_live()
	var brain: Node = actor.get_node("TacticalBotBrain")
	var semantics = brain.get("_map_semantics")
	# Floor bucket: a wall that covers the lower probe height must not leak into
	# the cache entry for the same X/Z on another floor.
	for side in [-1.0, 1.0]:
		var wall := StaticBody3D.new()
		wall.collision_layer = 1
		var shape := CollisionShape3D.new()
		var box := BoxShape3D.new()
		box.size = Vector3(0.2, 3.0, 12.0)
		shape.shape = box
		wall.add_child(shape)
		wall.position = Vector3(
			actor.global_position.x + side * 1.05,
			actor.global_position.y + 1.5,
			actor.global_position.z
		)
		fixture.world.add_child(wall)
	await get_tree().physics_frame
	await get_tree().physics_frame
	BotMapSemantics.clear_shared_cache()
	var lower: Dictionary = semantics.sample(actor.global_position)
	_assert_equal(String(lower.get("space_class", "")), "corridor", "lower floor sees the walls")
	var upper_position := actor.global_position + Vector3(0, 4.5, 0)
	var upper: Dictionary = semantics.sample(upper_position)
	_assert_equal(String(upper.get("space_class", "")), "open", "another floor has its own cache entry")
	# Shared static cache: a second bot reuses the cell without probing again.
	var second = BotMapSemantics.new()
	second.configure(brain.get("_navigation"), actor)
	second.sample(actor.global_position)
	_assert_equal(int(second.probe_count), 0, "second bot reuses shared static semantics")
	await _cleanup_fixture(fixture)

	# Dynamic characters must not be baked into the static cache as walls.
	var open_fixture := await _make_fixture()
	var open_actor: CharacterBody3D = open_fixture.actor
	open_actor.call(
		"configure_from_record", {"team": "T", "aiEnabled": true, "aiCombatEnabled": false}
	)
	RoundManager.set_live()
	var blocker := ACTOR_SCENE.instantiate() as CharacterBody3D
	blocker.position = open_actor.global_position + Vector3(1.2, 0, 0)
	open_fixture.world.add_child(blocker)
	blocker.call(
		"configure_from_record", {"team": "T", "aiEnabled": true, "aiCombatEnabled": false}
	)
	await get_tree().physics_frame
	await get_tree().physics_frame
	BotMapSemantics.clear_shared_cache()
	var open_brain: Node = open_actor.get_node("TacticalBotBrain")
	var open_semantics = open_brain.get("_map_semantics")
	var space: Dictionary = open_semantics.sample(open_actor.global_position)
	_assert_true(
		float(space.get("width", 0.0)) > 2.4,
		"another character is not cached as a wall"
	)
	await _cleanup_fixture(open_fixture)


func _test_view_attention_uses_space() -> void:
	var fixture := await _make_fixture()
	var actor: CharacterBody3D = fixture.actor
	actor.call(
		"configure_from_record", {"team": "T", "aiEnabled": true, "aiCombatEnabled": false}
	)
	RoundManager.set_live()
	var brain: Node = actor.get_node("TacticalBotBrain")
	var view = brain.get("_view")
	view.scan_enabled = true
	var base := -PI * 0.5
	view.reset(base)
	var corridor_max := 0.0
	for _i in range(240):
		view.travel(Vector3(1, 0, 0), 1.0 / 60.0, {"space": {"space_class": "corridor"}})
		corridor_max = maxf(corridor_max, absf(wrapf(view.yaw - base, -PI, PI)))
	var open_view = BotViewControl.new()
	open_view.configure(actor)
	open_view.reset(base)
	var open_max := 0.0
	for _i in range(240):
		open_view.travel(Vector3(1, 0, 0), 1.0 / 60.0, {"space": {"space_class": "open"}})
		open_max = maxf(open_max, absf(wrapf(open_view.yaw - base, -PI, PI)))
	_assert_true(open_max > corridor_max + 0.15, "open space sweeps wider than a corridor")
	var intel_view = BotViewControl.new()
	intel_view.configure(actor)
	intel_view.reset(base)
	var attention_point := actor.global_position + Vector3(0, 0, 10)
	var attended := 0.0
	for _i in range(180):
		intel_view.travel(
			Vector3(1, 0, 0),
			1.0 / 60.0,
			{"space": {"space_class": "room"}, "attention_point": attention_point}
		)
		attended += wrapf(intel_view.yaw - base, -PI, PI)
	attended /= 180.0
	_assert_true(absf(attended) > 0.6, "legal intel biases the travel view toward the known point")
	await _cleanup_fixture(fixture)


func _test_natural_observation_mode() -> void:
	var previous_player_team := GameState.player_team
	_assert_equal(
		String(BotProfile.build().get("observation_style", "")), "classic",
		"default profile keeps classic view observation"
	)
	_assert_equal(
		String(BotProfile.build("normal", "fixed", "cautious", 1, "a").get("observation_style", "")),
		"classic", "off observation mode keeps classic even with personality"
	)
	_assert_equal(
		String(BotProfile.build("normal", "fixed", "cautious", 1, "a", [], "auto").get("observation_style", "")),
		"calm", "auto maps cautious personality to calm observation"
	)
	_assert_equal(
		String(BotProfile.build("normal", "fixed", "assault", 1, "a", [], "auto").get("observation_style", "")),
		"vigilant", "auto maps assault personality to vigilant observation"
	)
	_assert_equal(
		String(BotProfile.build("normal", "fixed", "cooperative", 1, "a", [], "auto").get("observation_style", "")),
		"balanced", "auto maps cooperative personality to balanced observation"
	)
	_assert_equal(
		String(BotProfile.build("normal", "off", "assault", 1, "a", [], "auto").get("observation_style", "")),
		"balanced", "auto neutral personality maps to balanced observation"
	)
	_assert_equal(
		String(BotProfile.build("normal", "fixed", "cautious", 1, "a", [], "vigilant").get("observation_style", "")),
		"vigilant", "explicit observation style overrides personality mapping"
	)
	_assert_equal(
		String(BotProfile.build("normal", "off", "assault", 1, "a", [], "invalid").get("observation_style", "")),
		"classic", "invalid observation mode falls back to classic"
	)
	var fixture := await _make_fixture()
	var actor := fixture.actor as CharacterBody3D
	actor.call("configure_from_record", {
		"name": "自然观察测试", "team": "T", "aiEnabled": true, "aiCombatEnabled": false,
		"aiObservationMode": "balanced",
	})
	var brain: Node = actor.get_node("TacticalBotBrain")
	var snapshot: Dictionary = brain.call("get_snapshot") as Dictionary
	_assert_equal(String(snapshot.get("observation_style", "")), "balanced", "brain applies natural observation style")
	_assert_equal(
		String((brain.get("bot_profile") as Dictionary).get("observation_style", "")),
		"balanced", "profile exposes applied observation style"
	)
	var view = brain.get("_view")
	view.reset(0.0)
	var previous_yaw := float(view.yaw)
	var peak_rate := 0.0
	for _i in range(120):
		view.travel(Vector3(1, 0, 0), 1.0 / 60.0, {
			"space": {"space_class": "room", "junction": false},
			"bot_position": actor.global_position,
			"memory_active": false,
		})
		var current_yaw := float(view.yaw)
		peak_rate = maxf(peak_rate, absf(wrapf(current_yaw - previous_yaw, -PI, PI)) * 60.0)
		previous_yaw = current_yaw
	_assert_true(peak_rate <= 3.6 + 0.01, "natural balanced travel respects max turn rate (%.3f)" % peak_rate)
	_assert_equal(String(view.mode), "travel", "natural travel keeps travel mode")
	var target := actor.global_position + Vector3(0, 0, 10)
	for _i in range(30):
		view.look_at(target, 1.0 / 60.0, 0.1)
	_assert_equal(String(view.mode), "combat", "combat aim owns view while active")
	var aim_yaw := float(view.yaw)
	previous_yaw = aim_yaw
	peak_rate = 0.0
	for _i in range(30):
		view.travel(Vector3(1, 0, 0), 1.0 / 60.0, {
			"space": {"space_class": "room", "junction": false},
			"bot_position": actor.global_position,
			"memory_active": false,
		})
		var current_yaw := float(view.yaw)
		peak_rate = maxf(peak_rate, absf(wrapf(current_yaw - previous_yaw, -PI, PI)) * 60.0)
		previous_yaw = current_yaw
	_assert_true(peak_rate <= 3.6 + 0.01, "travel resumes smoothly after combat aim (%.3f)" % peak_rate)
	_assert_true(
		absf(wrapf(previous_yaw - aim_yaw, -PI, PI)) > 0.01,
		"natural observation resumes after combat aim"
	)
	await _cleanup_fixture(fixture)
	# Default profile remains classic with no observation controller.
	var classic_fixture := await _make_fixture()
	var classic_actor := classic_fixture.actor as CharacterBody3D
	classic_actor.call("configure_from_record", {
		"name": "经典观察测试", "team": "T", "aiEnabled": true, "aiCombatEnabled": false,
	})
	var classic_snap: Dictionary = classic_actor.get_node("TacticalBotBrain").call("get_snapshot") as Dictionary
	_assert_equal(String(classic_snap.get("observation_style", "")), "", "default brain keeps classic view style")
	await _cleanup_fixture(classic_fixture)
	# Natural observation keeps scanning while stationary; classic stays still.
	var idle_fixture := await _make_fixture()
	var idle_actor := idle_fixture.actor as CharacterBody3D
	idle_actor.call("configure_from_record", {
		"name": "自然待机测试", "team": "T", "aiEnabled": true, "aiCombatEnabled": false,
		"aiObservationMode": "balanced",
	})
	RoundManager.set_live()
	var idle_brain: Node = idle_actor.get_node("TacticalBotBrain")
	var start_yaw := float(idle_actor.rotation.y)
	var max_idle_rate := 0.0
	var previous_idle_yaw := start_yaw
	for _i in range(120):
		await get_tree().physics_frame
		var current_idle_yaw := float(idle_actor.rotation.y)
		max_idle_rate = maxf(
			max_idle_rate, absf(wrapf(current_idle_yaw - previous_idle_yaw, -PI, PI)) * 60.0
		)
		previous_idle_yaw = current_idle_yaw
	_assert_true(
		absf(wrapf(previous_idle_yaw - start_yaw, -PI, PI)) > 0.05,
		"natural observation keeps scanning while stationary"
	)
	_assert_true(max_idle_rate <= 3.6 + 0.01, "stationary natural observation respects turn-rate cap")
	_assert_equal(
		String((idle_brain.call("get_snapshot") as Dictionary).get("view_mode", "")),
		"idle", "stationary natural observation reports idle mode"
	)
	await _cleanup_fixture(idle_fixture)
	# Movement and task execution remain independent from the observation style.
	var move_fixture := await _make_fixture()
	var move_actor := move_fixture.actor as CharacterBody3D
	move_actor.global_position = Vector3(0.0, 1.15, 6.0)
	move_actor.call("configure_from_record", {
		"name": "自然移动任务测试", "team": "T", "aiEnabled": true, "aiCombatEnabled": false,
		"aiObservationMode": "balanced",
		"navigationGraph": {
			"points": [[0, 1.15, 6], [0, 1.15, 3], [0, 1.15, 0], [0, 1.15, -3]],
			"links": [[0, 1], [1, 2], [2, 3]],
		},
	})
	RoundManager.set_live()
	var move_brain: Node = move_actor.get_node("TacticalBotBrain")
	move_brain.call("configure_objective", "support", Vector3(0, 1.15, -3))
	var move_start := move_actor.global_position
	for _i in range(120):
		await get_tree().physics_frame
	var move_snap: Dictionary = move_brain.call("get_snapshot") as Dictionary
	_assert_true(
		move_actor.global_position.distance_to(move_start) > 0.8,
		"natural observation does not block task movement"
	)
	_assert_true(
		String(move_snap.get("view_mode", "")) in ["travel", "idle"],
		"natural observation keeps non-combat view mode during task movement"
	)
	_assert_true(
		String(move_snap.get("attention_target", "")) in [
			"route", "flank_left", "flank_right", "memory", "rear", "confirm"
		],
		"natural observation exposes a legal attention target during movement"
	)
	_assert_true(
		(move_snap.get("execution_failures", {}) as Dictionary).is_empty(),
		"natural observation does not create task execution failures"
	)
	await _cleanup_fixture(move_fixture)
	# Auto observation style integrates with the existing personality system.
	var auto_fixture := await _make_fixture()
	var auto_actor := auto_fixture.actor as CharacterBody3D
	auto_actor.call("configure_from_record", {
		"name": "自动观察性格", "team": "T", "aiEnabled": true, "aiCombatEnabled": false,
		"aiPersonalityMode": "fixed", "aiPersonality": "cautious",
		"aiObservationMode": "auto",
	})
	var auto_snap: Dictionary = auto_actor.get_node("TacticalBotBrain").call("get_snapshot") as Dictionary
	_assert_equal(
		String(auto_snap.get("observation_style", "")), "calm",
		"auto observation maps cautious personality to calm"
	)
	await _cleanup_fixture(auto_fixture)
	# Natural observation integrates with legal perception: flank check sees an enemy.
	var sight_fixture := await _make_fixture()
	var sight_actor := sight_fixture.actor as CharacterBody3D
	var sight_player := sight_fixture.player as CharacterBody3D
	GameState.player_team = "CT"
	sight_actor.call("configure_from_record", {
		"name": "自然感知测试", "team": "T", "aiEnabled": true, "aiCombatEnabled": true,
		"aiObservationMode": "balanced",
	})
	RoundManager.set_live()
	sight_actor.rotation.y = -PI * 0.5
	var sight_brain: Node = sight_actor.get_node("TacticalBotBrain")
	sight_brain.set("move_speed", 1.5)
	sight_brain.call("configure_objective", "support", Vector3(20.0, 1.15, 6.0), "A")
	sight_player.global_position = Vector3(5.0, 1.05, 16.0)
	var sight_seen := false
	for _i in range(260):
		await get_tree().physics_frame
		if bool((sight_brain.get("_perception") as Object).get("visible")):
			sight_seen = true
			break
	_assert_true(sight_seen, "natural flank observation finds a side enemy through legal perception")
	await _cleanup_fixture(sight_fixture)
	# Combat aim priority in the real brain tick: visible enemy keeps combat aim.
	var combat_fixture := await _make_fixture()
	var combat_actor := combat_fixture.actor as CharacterBody3D
	var combat_player := combat_fixture.player as CharacterBody3D
	GameState.player_team = "CT"
	combat_player.global_position = Vector3(0.0, 1.05, 0.0)
	combat_actor.global_position = Vector3(0.0, 1.15, 8.0)
	combat_actor.call("configure_from_record", {
		"name": "自然战斗测试", "team": "T", "aiEnabled": true, "aiCombatEnabled": true,
		"aiObservationMode": "balanced", "aiReactionTime": 0.05, "aiAimAcquisitionTime": 0.05,
	})
	RoundManager.set_live()
	var combat_brain: Node = combat_actor.get_node("TacticalBotBrain")
	for _i in range(25):
		await get_tree().physics_frame
	var combat_snap: Dictionary = combat_brain.call("get_snapshot") as Dictionary
	_assert_equal(String(combat_snap.get("observation_style", "")), "balanced", "combat keeps natural style")
	_assert_true(
		String(combat_snap.get("state", "")) in ["ACQUIRE", "ENGAGE"],
		"visible enemy triggers combat state"
	)
	_assert_equal(String(combat_snap.get("view_mode", "")), "combat", "combat aim owns view during acquire/engage")
	_assert_equal(String(combat_snap.get("attention_target", "")), "", "combat aim clears observation target")
	await _cleanup_fixture(combat_fixture)
	GameState.player_team = previous_player_team


func _test_observation_memory_and_damage_intel() -> void:
	var Attention = preload("res://scripts/ai/ObservationAttentionController.gd")
	var controller = Attention.new()
	controller.configure("balanced", 1)
	controller.reset(0.0)
	controller.set("_time_since_switch", 0.4)
	var base_ctx := {
		"path_yaw": 0.0,
		"space": {"space_class": "room", "junction": false},
		"idle": false,
		"memory_active": false,
		"memory_age_ratio": 1.0,
		"memory_point": Vector3.ZERO,
		"memory_distance": 99.0,
		"bot_position": Vector3.ZERO,
		"detected_count": 0,
	}
	controller.update(1.0 / 60.0, base_ctx)
	var memory_ctx := base_ctx.duplicate(true)
	memory_ctx["memory_active"] = true
	memory_ctx["memory_point"] = Vector3(0.0, 0.0, -8.0)
	memory_ctx["memory_age_ratio"] = 0.05
	memory_ctx["memory_distance"] = 8.0
	var first: Dictionary = controller.update(1.0 / 60.0, memory_ctx)
	_assert_true(
		String(first.get("target_kind", "")) != "memory",
		"new legal memory waits for the reaction delay"
	)
	_assert_true(bool(controller.get("_pending_intel")), "new memory arms pending intel")
	var targeted := false
	for _i in range(45):
		var result: Dictionary = controller.update(1.0 / 60.0, memory_ctx)
		if String(result.get("target_kind", "")) == "memory":
			targeted = true
			break
	_assert_true(targeted, "pending memory becomes the target after the reaction delay")
	_assert_true(not bool(controller.get("_pending_intel")), "memory trigger clears pending intel")

	var rear = Attention.new()
	rear.configure("balanced", 2)
	rear.reset(0.0)
	rear.call("_set_target", "memory", PI, 0.35, 0.0)
	var rear_ctx := base_ctx.duplicate(true)
	rear_ctx["memory_active"] = true
	rear_ctx["memory_point"] = Vector3(0.0, 0.0, 8.0)
	rear_ctx["memory_age_ratio"] = 0.08
	rear_ctx["memory_distance"] = 8.0
	for _i in range(28):
		rear.update(1.0 / 60.0, rear_ctx)
	_assert_equal(
		String(rear.get("target_kind")),
		"memory",
		"rear memory dwell waits until the saccade arrives"
	)
	_assert_true(
		absf(wrapf(float(rear.get("yaw")) - PI, -PI, PI)) > 0.5,
		"rear memory is still turning toward its bearing after 28 ticks"
	)

	var fixture := await _make_fixture()
	var actor := fixture.actor as CharacterBody3D
	actor.call(
		"configure_from_record",
		{"name": "注意力损害来源测试", "team": "T", "aiEnabled": true, "aiCombatEnabled": false}
	)
	RoundManager.set_live()
	var brain: Node = actor.get_node("TacticalBotBrain")
	var perception: Variant = brain.get("_perception")
	perception.call("note_damage", Vector3.ZERO, "", Vector3.INF, "T")
	var stale_point: Vector3 = brain.call("_legal_attention_point") as Vector3
	_assert_true(
		not stale_point.is_finite(),
		"source-less damage does not turn stale memory into a fresh attention point"
	)
	perception.call("note_damage", Vector3(1.0, 1.0, 1.0), "CT", Vector3(4.0, 1.0, 4.0), "T")
	var enemy_point: Vector3 = brain.call("_legal_attention_point") as Vector3
	_assert_true(enemy_point.is_finite(), "enemy damage still provides a legal attention point")
	await _cleanup_fixture(fixture)


func _test_runtime_avoidance_transient_reset_and_stance() -> void:
	var fixture := await _make_fixture()
	var actor := fixture.actor as CharacterBody3D
	actor.call(
		"configure_from_record",
		{
			"name": "避让状态复位测试",
			"team": "T",
			"aiEnabled": true,
			"aiCombatEnabled": false,
			"aiLocalAvoidance": "improved",
		}
	)
	RoundManager.set_live()
	var brain: Node = actor.get_node("TacticalBotBrain")
	brain.set("_avoidance_stuck_ticks", 50)
	brain.set("_avoidance_maneuver", "sidestep_left")
	brain.set("_avoidance_side_hold", 20)
	brain.set("_avoidance_cache_ticks", 2)
	brain.set("_avoidance_cached_direction", Vector3(1.0, 0.0, 0.0))
	actor.call("set_ai_crouching", true)
	brain.call("_stop", 1.0 / 60.0, true)
	_assert_equal(
		int(brain.get("_avoidance_stuck_ticks")), 0, "stop clears stale avoidance stuck ticks"
	)
	_assert_equal(String(brain.get("_avoidance_maneuver")), "direct", "stop clears stale maneuver")
	_assert_true(
		bool(actor.get("ai_crouching")), "preserve-stance stop keeps crouch for wait on a crouch edge"
	)
	brain.call("_stop", 1.0 / 60.0)
	_assert_true(not bool(actor.get("ai_crouching")), "normal stop clears crouch")

	brain.set("_avoidance_stuck_ticks", 0)
	brain.set("_avoidance_side_hold", 0)
	brain.set("_avoidance_side_sign", 0)
	brain.set("_avoidance_cache_ticks", 3)
	brain.set("_avoidance_cached_direction", Vector3(1.0, 0.0, 0.0))
	brain.set("_avoidance_cached_speed_scale", 0.6)
	brain.set("_avoidance_cached_wait", false)
	brain.set(
		"_avoidance_cached_desired_sector",
		int(brain.call("_avoidance_sector_for_direction", Vector3(1.0, 0.0, 0.0)))
	)
	brain.set("_avoidance_last_position", actor.global_position)
	var avoidance: Dictionary = brain.call(
		"_improved_local_avoidance_direction", Vector3(0.0, 0.0, -1.0), 1.0 / 60.0
	) as Dictionary
	var direction := avoidance.get("direction", Vector3.ZERO) as Vector3
	_assert_true(
		direction.distance_to(Vector3(0.0, 0.0, -1.0)) < 0.05,
		"changed desired direction invalidates the avoidance cache"
	)
	brain.set("_avoidance_stuck_ticks", 40)
	brain.set("_avoidance_last_position", actor.global_position - Vector3(0.05, 0.0, 0.0))
	brain.call("_improved_local_avoidance_direction", Vector3(0.0, 0.0, -1.0), 1.0 / 60.0)
	_assert_equal(
		int(brain.get("_avoidance_stuck_ticks")), 0, "actual movement clears accumulated stuck ticks"
	)
	await _cleanup_fixture(fixture)


func _test_temporary_recovery_blockers() -> void:
	var fixture := await _make_fixture()
	var actor: CharacterBody3D = fixture.actor
	actor.global_position = Vector3(0, 1.15, 6)
	actor.call(
		"configure_from_record",
		{
			"team": "T",
			"aiEnabled": true,
			"aiCombatEnabled": false,
			"navigationGraph": {
				"points": [[0, 1.15, 6], [0, 1.15, 3], [0, 1.15, 0]],
				"links": [[0, 1], [1, 2]],
			},
		}
	)
	RoundManager.set_live()
	var brain: Node = actor.get_node("TacticalBotBrain")
	var state = brain.get("_navigation_state")
	state.note_stalled(Vector3(0, 1.15, 3))
	_assert_true(state.blocked_points.size() > 0, "stalled waypoint is temporarily blocked")
	brain.call("_resolve_navigation_target", Vector3(0, 1.15, 0))
	_assert_true(not state.unreachable, "temporary blockers do not make the route unreachable")
	_assert_true(state.blocked_points.is_empty(), "blockers are released when they cut the only route")
	# A second lock/clear of the same waypoint is observed as a repeat cycle,
	# not silently absorbed into the recovery counters.
	brain.set("_repath_seconds", 0.0)
	state.note_stalled(Vector3(0, 1.15, 3))
	brain.call("_resolve_navigation_target", Vector3(0, 1.15, 0))
	_assert_true(state.blocked_points.is_empty(), "second temporary block is also released")
	_assert_true(int(state.blocked_point_clears) >= 2, "both clears are counted")
	_assert_true(
		int(state.blocked_repeat_cycles) >= 1, "re-blocking a cleared waypoint is counted as a repeat cycle"
	)
	await _cleanup_fixture(fixture)


func _test_multirate_schedule() -> void:
	var fixture := await _make_fixture()
	var actor: CharacterBody3D = fixture.actor
	GameState.player_team = "T"
	var graph := {
		"points": [[0, 1.15, 6], [0, 1.15, 0], [0, 1.15, -6]],
		"links": [[0, 1], [1, 2]],
	}
	actor.set_meta("squad_role_index", 0)
	actor.call(
		"configure_from_record",
		{
			"team": "T", "aiEnabled": true, "aiCombatEnabled": false, "navigationGraph": graph,
		}
	)
	RoundManager.set_live()
	var brain: Node = actor.get_node("TacticalBotBrain")
	brain.call("configure_objective", "support", Vector3(0, 1.15, -6), "A", false)
	brain.set("utility_decisions", true)
	var start := actor.global_position
	for _frame in range(120):
		await get_tree().physics_frame
	var snap: Dictionary = brain.get_snapshot()
	var scans := int(snap.get("perception_scans", 0))
	var decisions := int(snap.get("decision_evaluations", 0))
	_assert_true(scans >= 35 and scans <= 45, "2 s at 20 Hz gives about 40 perception scans")
	_assert_true(decisions >= 16 and decisions <= 24, "2 s at 10 Hz gives about 20 personal decisions")
	_assert_true(actor.global_position.distance_to(start) > 0.5, "movement still executes every frame")
	# Deterministic per-bot phase offsets: same identity gives the same phase,
	# a different squad ordinal gives a different phase on both clocks.
	var other := ACTOR_SCENE.instantiate() as CharacterBody3D
	other.position = Vector3(10, 1.15, 6)
	fixture.world.add_child(other)
	other.call(
		"configure_from_record",
		{"name": "相位测试队友", "team": "T", "aiEnabled": true, "aiCombatEnabled": false, "navigationGraph": graph}
	)
	var other_brain: Node = other.get_node("TacticalBotBrain")
	other.set_meta("squad_role_index", 1)
	other_brain.call("_schedule_tick", 1.0 / 60.0)
	var other_perception := float(other_brain.get("_perception_phase"))
	var other_decision := float(other_brain.get("_decision_phase"))
	_assert_true(other_perception >= 0.0 and other_perception < 1.0, "perception phase is a valid fraction")
	_assert_true(other_decision >= 0.0 and other_decision < 1.0, "decision phase is a valid fraction")
	_assert_true(other_perception != 0.0, "another bot does not start on the same perception phase")
	_assert_true(other_decision != 0.0, "another bot does not start on the same decision phase")
	other_brain.call("_reset_runtime")
	other_brain.call("_schedule_tick", 1.0 / 60.0)
	_assert_equal(
		float(other_brain.get("_decision_phase")), other_decision, "phase offset is deterministic"
	)
	await _cleanup_fixture(fixture)


func _test_bot_profile() -> void:
	# Normal + neutral reproduces the current base parameters exactly.
	var neutral: Dictionary = BotProfile.build("normal", "off", "assault", 3, "a:T", [])
	var neutral_params: Dictionary = neutral.get("params", {}) as Dictionary
	_assert_true(is_equal_approx(float(neutral_params.get("reaction_time", 0.0)), 0.34), "normal reaction is unchanged")
	_assert_true(is_equal_approx(float(neutral_params.get("aim_acquisition_time", 0.0)), 0.30), "normal aim acquisition is unchanged")
	_assert_true(is_equal_approx(float(neutral_params.get("aim_tracking_time", 0.0)), 0.16), "normal aim tracking is unchanged")
	_assert_true(is_equal_approx(float(neutral_params.get("recoil_compensation", 0.0)), 0.006), "normal recoil compensation is unchanged")
	_assert_true(is_equal_approx(float(neutral_params.get("crouch_during_combat_chance", 0.0)), 0.34), "normal crouch chance is unchanged")
	_assert_true(is_equal_approx(float(neutral_params.get("dodge_interval", 0.0)), 1.8), "normal dodge interval is unchanged")
	_assert_true(is_equal_approx(float(neutral_params.get("self_defense_range_meters", 0.0)), 20.0), "neutral self-defense range is unchanged")
	_assert_true(is_equal_approx(float(neutral_params.get("retreat_health_ratio", 0.0)), 0.35), "neutral retreat threshold is unchanged")
	_assert_true(is_equal_approx(float(neutral_params.get("hold_angle_seconds", 0.0)), 1.25), "neutral hold angle is unchanged")
	_assert_true(String(neutral.get("personality", "")) == "neutral", "off personality is neutral")
	# Difficulty order and decoupling from personality/weapon preference.
	var easy_cautious: Dictionary = BotProfile.build("easy", "fixed", "cautious", 9, "bot1:T", ["smg", "rifle"])
	var normal_cautious: Dictionary = BotProfile.build("normal", "fixed", "cautious", 9, "bot1:T", ["smg", "rifle"])
	var hard_cautious: Dictionary = BotProfile.build("hard", "fixed", "cautious", 9, "bot1:T", ["smg", "rifle"])
	var easy_params: Dictionary = easy_cautious.get("params", {}) as Dictionary
	var normal_params: Dictionary = normal_cautious.get("params", {}) as Dictionary
	var hard_params: Dictionary = hard_cautious.get("params", {}) as Dictionary
	_assert_true(float(easy_params.reaction_time) > float(normal_params.reaction_time), "easy reacts slower than normal")
	_assert_true(float(normal_params.reaction_time) > float(hard_params.reaction_time), "hard reacts faster than normal")
	_assert_true(float(easy_params.aim_acquisition_time) > float(hard_params.aim_acquisition_time), "aim acquisition scales with difficulty")
	_assert_true(float(easy_params.recoil_compensation) < float(hard_params.recoil_compensation), "hard compensates recoil more")
	for key in ["aggression", "patience", "teamwork"]:
		_assert_equal(easy_cautious[key], normal_cautious[key], "difficulty does not alter %s" % key)
		_assert_equal(normal_cautious[key], hard_cautious[key], "difficulty does not alter %s" % key)
	for key in ["self_defense_range_meters", "retreat_health_ratio", "hold_angle_seconds"]:
		_assert_equal(easy_params[key], normal_params[key], "difficulty does not alter personality param %s" % key)
	_assert_equal(Array(easy_cautious["weapon_preference"]), ["smg", "rifle"], "weapon preference is normalized and preserved")
	# Continuous personality values stay inside their bands and are deterministic.
	for personality in BotProfile.PERSONALITIES:
		var first: Dictionary = BotProfile.build("normal", "fixed", personality, 21, "actor:T", [])
		var second: Dictionary = BotProfile.build("normal", "fixed", personality, 21, "actor:T", [])
		var bands: Dictionary = BotProfile.PERSONALITY_BANDS[personality] as Dictionary
		for key in ["aggression", "patience", "teamwork"]:
			_assert_equal(first[key], second[key], "profile generation is deterministic for %s/%s" % [personality, key])
			var value := float(first[key])
			_assert_true(
				value >= float(bands[key][0]) - 0.001 and value <= float(bands[key][1]) + 0.001,
				"%s %s stays within its archetype band" % [personality, key]
			)
	var mixed_a: Dictionary = BotProfile.build("normal", "mixed", "assault", 5, "actor-a:T", [])
	var mixed_a_again: Dictionary = BotProfile.build("normal", "mixed", "assault", 5, "actor-a:T", [])
	var mixed_b: Dictionary = BotProfile.build("normal", "mixed", "assault", 5, "actor-b:T", [])
	_assert_equal(mixed_a.personality, mixed_a_again.personality, "mixed personality assignment is deterministic")
	_assert_true(mixed_a.personality in BotProfile.PERSONALITIES, "mixed assignment yields a valid archetype")
	_assert_true(
		mixed_a.personality != mixed_b.personality or float(mixed_a.aggression) != float(mixed_b.aggression),
		"individual profiles differ by actor key"
	)
	# Weapon preference is independent of difficulty/personality.
	var pref_a: Dictionary = BotProfile.build("easy", "fixed", "assault", 4, "w:T", ["shotgun", "smg"])
	var pref_b: Dictionary = BotProfile.build("hard", "fixed", "cooperative", 4, "w:T", ["shotgun", "smg"])
	_assert_equal(pref_a["weapon_preference"], pref_b["weapon_preference"], "weapon preference is independent of difficulty/personality")
	var invalid_pref: Dictionary = BotProfile.build("normal", "off", "assault", 0, "x:T", ["knife", "bad", "sniper"])
	_assert_equal(invalid_pref["weapon_preference"], ["sniper"], "invalid preference entries are filtered")
	# BotDecision consumes the continuous parameters; neutral equals old scores.
	var far_ctx := {
		"visible_target": true, "target_distance": 18.0, "objective_available": true,
		"ammo_ratio": 1.0, "reserve": 90, "health_ratio": 1.0,
	}
	var neutral_result: Dictionary = BotDecision.decide(far_ctx, "", 0.0)
	var explicit_neutral: Dictionary = far_ctx.duplicate(true)
	explicit_neutral.merge(
		{"aggression": 0.5, "patience": 0.5, "teamwork": 0.5, "retreat_threshold": 0.35}
	)
	var explicit_result: Dictionary = BotDecision.decide(explicit_neutral, "", 0.0)
	_assert_equal(neutral_result.action, explicit_result.action, "neutral personality keeps the baseline action")
	_assert_equal(
		_row_score(neutral_result, "engage"), _row_score(explicit_result, "engage"),
		"neutral personality keeps the baseline engage score"
	)
	var assault_profile: Dictionary = BotProfile.build("normal", "fixed", "assault", 12, "fight:T", [])
	var cautious_profile: Dictionary = BotProfile.build("normal", "fixed", "cautious", 12, "fight:T", [])
	var coop_profile: Dictionary = BotProfile.build("normal", "fixed", "cooperative", 12, "fight:T", [])
	var assault_ctx := far_ctx.duplicate(true)
	assault_ctx.merge({
		"aggression": assault_profile.aggression,
		"patience": assault_profile.patience,
		"teamwork": assault_profile.teamwork,
		"retreat_threshold": float(assault_profile.params.retreat_health_ratio),
	})
	var cautious_ctx := far_ctx.duplicate(true)
	cautious_ctx.merge({
		"aggression": cautious_profile.aggression,
		"patience": cautious_profile.patience,
		"teamwork": cautious_profile.teamwork,
		"retreat_threshold": float(cautious_profile.params.retreat_health_ratio),
	})
	_assert_equal(
		String(BotDecision.decide(assault_ctx, "", 0.0).action), "engage",
		"assault personality takes a distant fair fight"
	)
	_assert_equal(
		String(BotDecision.decide(cautious_ctx, "", 0.0).action), "objective",
		"cautious personality keeps the objective over a distant fight"
	)
	var support_ctx := {
		"objective_available": true, "support_available": true, "support_urgent": true,
		"ammo_ratio": 1.0, "reserve": 90, "health_ratio": 1.0,
	}
	var coop_support_eval := support_ctx.duplicate(true)
	coop_support_eval.merge({
		"aggression": coop_profile.aggression,
		"patience": coop_profile.patience,
		"teamwork": coop_profile.teamwork,
		"retreat_threshold": float(coop_profile.params.retreat_health_ratio),
	})
	_assert_equal(
		String(BotDecision.decide(coop_support_eval, "", 0.0).action), "support",
		"cooperative personality takes an available support task"
	)
	var assault_support_eval := support_ctx.duplicate(true)
	assault_support_eval.merge({
		"aggression": assault_profile.aggression,
		"patience": assault_profile.patience,
		"teamwork": assault_profile.teamwork,
		"retreat_threshold": float(assault_profile.params.retreat_health_ratio),
	})
	_assert_equal(
		String(BotDecision.decide(assault_support_eval, "", 0.0).action), "objective",
		"assault personality keeps pushing its own task"
	)
	# Patience controls the dwell window: the same close fight interrupts the
	# assault bot sooner than the cautious bot.
	var dwell_ctx := {
		"visible_target": true, "target_distance": 10.0, "objective_available": true,
		"ammo_ratio": 1.0, "reserve": 90, "health_ratio": 1.0,
	}
	var dwell_assault := dwell_ctx.duplicate(true)
	dwell_assault.merge({
		"aggression": assault_profile.aggression,
		"patience": assault_profile.patience,
		"teamwork": assault_profile.teamwork,
	})
	var dwell_cautious := dwell_ctx.duplicate(true)
	dwell_cautious.merge({
		"aggression": cautious_profile.aggression,
		"patience": cautious_profile.patience,
		"teamwork": cautious_profile.teamwork,
	})
	_assert_equal(
		String(BotDecision.decide(dwell_assault, "objective", 0.70).action), "engage",
		"impatient personality switches once its shorter dwell expires"
	)
	_assert_equal(
		String(BotDecision.decide(dwell_cautious, "objective", 0.70).action), "objective",
		"patient personality holds through the same dwell time"
	)
	# Brain integration: record difficulty/personality applies fields; explicit
	# record timing still wins over the profile; snapshot exposes the profile.
	var fixture := await _make_fixture()
	var actor: CharacterBody3D = fixture.actor
	actor.call(
		"configure_from_record",
		{
			"name": "档案测试", "team": "T", "aiEnabled": true, "aiCombatEnabled": false,
			"aiDifficulty": "hard", "aiPersonality": "assault", "aiProfileSeed": 77,
			"aiWeaponPreference": ["smg", "rifle"],
		}
	)
	var brain: Node = actor.get_node("TacticalBotBrain")
	_assert_true(is_equal_approx(float(brain.get("reaction_time")), 0.22), "hard profile lowers brain reaction time")
	_assert_true(is_equal_approx(float(brain.get("aim_acquisition_time")), 0.20), "hard profile lowers aim acquisition")
	_assert_equal(String((brain.get("bot_profile") as Dictionary).get("personality", "")), "assault", "brain applies personality")
	_assert_equal(
		(brain.call("get_snapshot") as Dictionary).get("profile", {}).get("difficulty", ""), "hard",
		"snapshot exposes the applied profile"
	)
	_assert_equal(Array(brain.get("weapon_preference")), ["smg", "rifle"], "brain keeps weapon preference")
	actor.call(
		"configure_from_record",
		{
			"name": "档案覆盖", "team": "T", "aiEnabled": true, "aiCombatEnabled": false,
			"aiDifficulty": "hard", "aiPersonality": "assault", "aiProfileSeed": 77,
			"aiReactionTime": 0.90,
		}
	)
	_assert_true(is_equal_approx(float(brain.get("reaction_time")), 0.90), "explicit record timing still overrides profile")
	_assert_true(is_equal_approx(float(brain.get("aim_acquisition_time")), 0.20), "non-overridden profile field remains")
	# Weapon preference changes an actual purchase; without preference the
	# existing role logic still chooses the rifle.
	actor.set_meta("squad_role_index", 0)
	actor.call(
		"configure_from_record",
		{
			"name": "武器偏好", "team": "T", "aiEnabled": true, "weapon": "pistol",
			"aiMoney": 2700, "aiGrenades": {},
			"aiDifficulty": "normal", "aiPersonalityMode": "off",
			"aiWeaponPreference": ["smg", "rifle"],
		}
	)
	brain.call("set_team_economy", 9000, 0)
	brain.call("_tick_freeze_purchase")
	_assert_equal(String(brain.get("_current_weapon_id")), "smg", "weapon preference buys the preferred primary")
	actor.call(
		"configure_from_record",
		{
			"name": "无偏好对照", "team": "T", "aiEnabled": true, "weapon": "pistol",
			"aiMoney": 2700, "aiGrenades": {},
			"aiDifficulty": "normal", "aiPersonalityMode": "off",
		}
	)
	brain.call("set_team_economy", 9000, 0)
	brain.call("_tick_freeze_purchase")
	_assert_equal(String(brain.get("_current_weapon_id")), "rifle", "no preference keeps the existing role purchase")
	# GameState difficulty must reach both sides even when the spawn record
	# carries no authored aiReactionTime (regression: CombatSandbox used to add
	# a synthetic 0.34 default for combatTargets).
	var previous_difficulty := String(GameState.bot_difficulty)
	var previous_personality_mode := String(GameState.bot_personality_mode)
	var previous_personality := String(GameState.bot_personality)
	GameState.bot_difficulty = "hard"
	GameState.bot_personality_mode = "off"
	for team_name in ["T", "CT"]:
		actor.set_meta("squad_role_index", 0)
		actor.call(
			"configure_from_record",
			{"name": "难度双方生效" + team_name, "team": team_name, "aiEnabled": true, "aiCombatEnabled": false}
		)
		_assert_true(
			is_equal_approx(float(brain.get("reaction_time")), 0.22),
			"GameState hard difficulty must apply to %s spawns without explicit timing" % team_name
		)
		_assert_true(
			is_equal_approx(float(brain.get("aim_acquisition_time")), 0.20),
			"GameState hard aim acquisition must apply to %s spawns" % team_name
		)
	GameState.bot_difficulty = previous_difficulty
	GameState.bot_personality_mode = previous_personality_mode
	GameState.bot_personality = previous_personality
	await _cleanup_fixture(fixture)


func _test_learned_move_policy() -> void:
	# Python/GDScript feature parity fixture (oracle intentionally omitted).
	var fixture_path := "res://tools/authoring/fixtures/learned_move_feature_parity.json"
	_assert_true(FileAccess.file_exists(fixture_path), "feature parity fixture must exist")
	if FileAccess.file_exists(fixture_path):
		var fixture_data: Dictionary = JSON.parse_string(
			FileAccess.get_file_as_string(fixture_path)
		) as Dictionary
		var legal: Dictionary = fixture_data.get("legal", {}) as Dictionary
		var features: Array = LearnedMovePolicyScript.extract_features(legal)
		var expected: Array = fixture_data.get("expected_features", []) as Array
		_assert_equal(features.size(), 94, "legal feature dimension matches training schema")
		_assert_equal(expected.size(), 94, "fixture expected feature length")
		var max_diff := 0.0
		for index in range(mini(features.size(), expected.size())):
			max_diff = maxf(max_diff, absf(float(features[index]) - float(expected[index])))
		_assert_true(max_diff < 0.0005, "GDScript and Python legal features match (max_diff=%.6f)" % max_diff)
		var fixture_intent: Dictionary = fixture_data.get("intent", {}) as Dictionary
		var raw_direction: Array = fixture_intent.get("raw_direction", [0.0, 0.0]) as Array
		var encoded: Dictionary = LearnedMovePolicyScript.encode_action(
			Vector3(float(raw_direction[0]), 0.0, float(raw_direction[1])),
			float(fixture_intent.get("raw_speed", 0.0)),
			float(fixture_intent.get("move_speed", 5.4)),
		)
		_assert_equal(int(encoded.get("action", -1)), int(fixture_data.get("expected_action", -2)), "action encoding matches fixture")
	for sector in range(16):
		var theta := TAU * float(sector) / 16.0
		var direction := Vector3(sin(theta), 0.0, cos(theta))
		var encoded_item: Dictionary = LearnedMovePolicyScript.encode_action(direction, 5.4, 5.4)
		_assert_equal(int(encoded_item.get("action", 0)), 1 + sector * 2 + 1, "16-direction slow/fast action encoding")
		var decoded: Dictionary = LearnedMovePolicyScript.decode_action(int(encoded_item.get("action", 0)))
		_assert_true(not bool(decoded.get("stay", true)) and int(decoded.get("sector", -1)) == sector, "decoded sector round-trips")
		_assert_true((decoded.get("direction", Vector3.ZERO) as Vector3).dot(direction) > 0.99, "decoded direction matches sector")
	_assert_equal(int(LearnedMovePolicyScript.encode_action(Vector3.ZERO, 0.0, 5.4).get("action", -1)), 0, "stay encodes to action 0")
	# Brain override: learned direction/speed replaces only the steering command;
	# stay triggers a no-progress fallback to the existing rule steering.
	var fixture := await _make_fixture()
	var actor: CharacterBody3D = fixture.actor
	GameState.player_team = "T"
	actor.call(
		"configure_from_record",
		{
			"name": "学习移动混合测试", "team": "T", "aiEnabled": true,
			"aiCombatEnabled": false,
			"navigationGraph": {
				"points": [[0, 1.15, 6], [0, 1.15, -6]],
				"links": [[0, 1]],
			},
		}
	)
	RoundManager.set_live()
	var brain: Node = actor.get_node("TacticalBotBrain")
	brain.call("configure_objective", "support", Vector3(0.0, 1.15, -3.0), "A")
	brain.set("learned_move_enabled", true)
	# Rule would move toward -Z; learned action sector 4 (+X), fast tier -> action 10.
	brain.call("set_learned_move_action", 1 + 4 * 2 + 1)
	for _frame in range(12):
		await get_tree().physics_frame
	var intent: Dictionary = brain.call("get_move_intent") as Dictionary
	var applied_direction: Vector3 = intent.get("direction", Vector3.ZERO) as Vector3
	_assert_true(applied_direction.x > 0.9, "learned action overrides steering direction (+X)")
	_assert_equal(String(intent.get("kind", "")), "learned_move", "intent records the learned command kind")
	_assert_true(float(intent.get("speed", 0.0)) > 4.0, "fast tier maps to near base move speed")
	_assert_equal(String((brain.call("get_snapshot") as Dictionary).get("state", "")), "OBJECTIVE", "task state is untouched by learned steering")
	# Stay command must not move the bot; after 0.75 s no progress, fall back.
	brain.call("set_learned_move_action", 0)
	for _frame in range(30):
		await get_tree().physics_frame
	_assert_true(int(brain.get("_learned_fallbacks")) == 0, "fallback has not triggered before the 0.75 s no-progress window")
	for _frame in range(35):
		await get_tree().physics_frame
	var snapshot: Dictionary = brain.call("get_snapshot") as Dictionary
	_assert_true(int(snapshot.get("learned_fallbacks", 0)) >= 1, "stay/no-progress triggers rule fallback")
	_assert_equal(String(brain.call("get_move_intent").get("kind", "")), "move", "fallback uses the rule movement command")
	_assert_true(actor.global_position.x > 0.2, "learned +X move actually displaced the actor")
	brain.set("learned_move_enabled", false)
	await _cleanup_fixture(fixture)


func _row_score(result: Dictionary, action: String) -> float:
	for row in result.get("candidates", []):
		if String(row.action) == action:
			return float(row.get("score", 0.0))
	return 0.0


func _test_schedule_emergency_and_timers() -> void:
	var fixture := await _make_fixture()
	var actor: CharacterBody3D = fixture.actor
	GameState.player_team = "T"
	var graph := {
		"points": [[0, 1.15, 6], [0, 1.15, 0], [0, 1.15, -6]],
		"links": [[0, 1], [1, 2]],
	}
	actor.set_meta("squad_role_index", 0)
	actor.call(
		"configure_from_record",
		{"team": "T", "aiEnabled": true, "aiCombatEnabled": false, "navigationGraph": graph}
	)
	RoundManager.set_live()
	var brain: Node = actor.get_node("TacticalBotBrain")
	brain.call("configure_objective", "support", Vector3(0, 1.15, -6), "A", false)
	brain.set("utility_decisions", true)
	for _frame in range(12):
		await get_tree().physics_frame
	# Emergency damage event: with the regular decision clock not due, a new
	# damage event still triggers a decision within a frame.
	brain.set("_decision_accum", 0.0)
	brain.set("_decision_force_cooldown", 0.0)
	var before_evals := int(brain.get("_decision_evaluations"))
	brain.call("notify_damage", actor.global_position, "T", Vector3.INF)
	await get_tree().physics_frame
	await get_tree().physics_frame
	_assert_true(
		int(brain.get("_decision_evaluations")) > before_evals,
		"new damage triggers an early personal decision"
	)
	# Plan change also requests an early decision.
	brain.set("_decision_accum", 0.0)
	brain.set("_decision_force_cooldown", 0.0)
	before_evals = int(brain.get("_decision_evaluations"))
	brain.call(
		"apply_team_order", "support_fight", "A", Vector3(0, 1.15, -6), 7, "test"
	)
	await get_tree().physics_frame
	await get_tree().physics_frame
	_assert_true(
		int(brain.get("_decision_evaluations")) > before_evals,
		"plan change triggers an early personal decision"
	)
	# Event cooldown: one damage event per frame must not evaluate every frame.
	brain.set("_decision_force_cooldown", 0.0)
	before_evals = int(brain.get("_decision_evaluations"))
	for _frame in range(20):
		brain.call("notify_damage", actor.global_position, "T", Vector3.INF)
		await get_tree().physics_frame
	var storm_evals := int(brain.get("_decision_evaluations")) - before_evals
	_assert_true(storm_evals >= 3, "damage still gets timely decisions during a burst")
	_assert_true(storm_evals <= 9, "event burst is coalesced instead of deciding every frame")
	# Real-time timers: the avoid window and dwell advance on elapsed physics
	# time even though decisions are only evaluated at 10 Hz.
	brain.set("_decision_avoid_seconds", 0.4)
	brain.set("_decision_avoid_key", "observe-timer")
	brain.set("_decision_dwell", 0.0)
	for _frame in range(28):
		await get_tree().physics_frame
	_assert_true(
		float(brain.get("_decision_avoid_seconds")) == 0.0,
		"decision avoid window expires in real elapsed time"
	)
	_assert_true(
		float(brain.get("_decision_dwell")) >= 0.4,
		"decision dwell tracks real elapsed time between 10 Hz decisions"
	)
	await _cleanup_fixture(fixture)


func _test_combat_executor_state() -> void:
	var profiles: Dictionary = preload("res://scripts/ai/TacticalBotBrain.gd").WEAPON_PROFILES
	var executor := BotCombatExecutor.new()
	executor.reset_inventory(profiles, "rifle", "pistol", true)
	_assert_equal(executor.current_weapon_id, "rifle", "inventory starts on the primary")
	_assert_equal(executor.ammo_in_mag, 30, "primary starts with a full magazine")
	_assert_true(not executor.switch_to("sniper", 0.6), "unowned weapon cannot be equipped")
	_assert_true(executor.switch_to("pistol", 0.26), "owned weapon can be equipped")
	_assert_true(executor.equip_seconds > 0.0, "switch starts the equip lock")
	executor.ammo_in_mag = 2
	executor.weapon_ammo["pistol"] = 2
	executor.start_reload(1.5)
	_assert_true(
		not executor.tick_reload(1.0, executor.current_profile(profiles)),
		"reload keeps ticking"
	)
	_assert_true(executor.tick_reload(0.6, executor.current_profile(profiles)), "reload completes")
	_assert_equal(executor.ammo_in_mag, 12, "reload fills from reserve")
	_assert_equal(int(executor.weapon_reserve.get("pistol", 0)), 14, "reload spends reserve")

func _run_test(test_name: String, callable: Callable) -> void:
	var before := _failures.size()
	await callable.call()
	if _failures.size() == before:
		_passes += 1
		print("[TacticalBotTests] PASS %s" % test_name)

func _test_team_brain() -> void:
	var TeamBrain = preload("res://scripts/ai/TeamBrain.gd")
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var sites := {"A": Vector3(0, 0, 10), "B": Vector3(0, 0, 90)}
	var close := TeamBrain.choose_attack_site(Vector3.ZERO, sites, rng)
	_assert_equal(close, "A", "with no enemy information the shorter approach wins")
	rng.seed = 11
	var pressured := TeamBrain.choose_attack_site(
		Vector3.ZERO, sites, rng, {"A": 4, "B": 0}
	)
	_assert_equal(pressured, "B", "a heavily known site is avoided")
	rng.seed = 11
	var one_site := TeamBrain.choose_attack_site(Vector3.ZERO, {"A": Vector3.ZERO}, rng)
	_assert_equal(one_site, "A", "single-site maps stay on that site")
	_assert_equal(TeamBrain.support_site("A"), "B", "the support pair widens to the other site")
	_assert_equal(TeamBrain.split_defenders(5, "A"), ["A", "B", "A", "B", "A"], "5 defenders keep both sites manned")
	_assert_equal(TeamBrain.split_defenders(4, "B"), ["B", "A", "B", "A"], "the focus site gets no more than one extra body")
	_assert_true(TeamBrain.split_defenders(0, "A").is_empty(), "no defenders means no assignments")
	_assert_true(TeamBrain.should_rotate("B", "A", 40.0, 8.0, false), "rotate when travel plus a full defuse fits")
	_assert_true(not TeamBrain.should_rotate("B", "A", 12.0, 8.0, false), "do not rotate when the defuse would not fit")
	_assert_true(not TeamBrain.should_rotate("B", "B", 40.0, 2.0, true), "no rotation to the site already held")
	_assert_true(TeamBrain.should_rotate("B", "A", 30.0, 8.0, true), "a kit shortens the requirement")
	var defenders := [
		{"id": 1, "site": "A", "travel": {"B": 12.0}},
		{"id": 2, "site": "A", "travel": {"B": 8.0}},
		{"id": 3, "site": "B", "travel": {"A": 20.0}},
	]
	_assert_true(TeamBrain.choose_reinforcement(defenders, {}).is_empty(), "no intel means no rotation")
	var one_report := TeamBrain.choose_reinforcement(defenders, {"B": 1})
	_assert_true(one_report.is_empty(), "a single report does not strip a site")
	var reinforce := TeamBrain.choose_reinforcement(defenders, {"B": 2})
	_assert_equal(int(reinforce.get("id", 0)), 2, "the donor with the shortest trip rotates")
	_assert_equal(String(reinforce.get("site", "")), "B", "the reinforcement goes where the contact is")
	var covered := TeamBrain.choose_reinforcement(
		[{"id": 4, "site": "B", "travel": {"A": 3.0}}, {"id": 5, "site": "B", "travel": {"A": 4.0}}],
		{"B": 3}
	)
	_assert_true(covered.is_empty(), "a site with enough defenders is not reinforced again")
	var last_defender := TeamBrain.choose_reinforcement(
		[{"id": 6, "site": "B", "travel": {"A": 3.0}}], {"A": 2}
	)
	_assert_true(last_defender.is_empty(), "the only defender of a site never leaves it")
	var tight := TeamBrain.plan_retake(
		[{"id": 1, "bomb_travel": 10.0, "has_kit": false},
		{"id": 2, "bomb_travel": 30.0, "has_kit": true}],
		20.0
	)
	_assert_true((tight["retake"] as Array).is_empty(), "no retake when the defuse cannot fit")
	_assert_equal(String(tight["reason"]), "clock", "a hopeless retake is reported as a clock problem")
	var roomy := TeamBrain.plan_retake(
		[{"id": 1, "bomb_travel": 10.0, "has_kit": false},
		{"id": 2, "bomb_travel": 30.0, "has_kit": true}],
		40.0
	)
	_assert_equal(roomy["retake"], [1, 2], "both defenders retake when the clock allows it")
	var partial := TeamBrain.plan_retake(
		[{"id": 1, "bomb_travel": 10.0, "has_kit": false},
		{"id": 2, "bomb_travel": 30.0, "has_kit": true}],
		25.0
	)
	_assert_equal(partial["retake"], [1], "only the defender who can make it retakes")
	_assert_equal(partial["save"], [2], "the other defender is told to save")

func _test_team_plan_authority() -> void:
	var TeamPlan = preload("res://scripts/ai/TeamPlan.gd")
	var TeamBrain = preload("res://scripts/ai/TeamBrain.gd")
	var plan = TeamPlan.new()
	plan.configure("CT")
	var members := [
		{"id": 1, "site": "A", "role": "defend_site"},
		{"id": 2, "site": "A", "role": "defend_site"},
		{"id": 3, "site": "B", "role": "defend_site"},
	]
	plan.register_initial(members)
	_assert_equal(plan.version, 1, "the initial split is plan version 1")
	var live_ctx := {
		"phase": "live",
		"seconds_left": 100.0,
		"members": [
			{"id": 1, "site": "A", "travel": {"A": 2.0, "B": 14.0}},
			{"id": 2, "site": "A", "travel": {"A": 3.0, "B": 8.0}},
			{"id": 3, "site": "B", "travel": {"A": 18.0, "B": 2.0}},
		],
	}
	var calm := plan.update(0.0, live_ctx)
	_assert_true(not bool(calm["changed"]), "no intel and no deaths means no replan")
	_assert_equal(plan.version, 1, "an unchanged plan does not bump its version")
	_assert_equal(plan.intel_count(0.0, "A"), 0, "fresh plan has no intel")
	plan.note_report("A", 0.0)
	_assert_equal(plan.intel_count(1.0, "A"), 1, "one report is one contact")
	plan.note_report("A", 20.0)
	_assert_equal(plan.intel_count(20.0, "A"), 1, "a report outside the memory window starts a new count")
	plan.note_report("B", 1.0)
	plan.note_report("B", 1.2)
	var rotated := plan.update(2.0, live_ctx)
	_assert_true(bool(rotated["changed"]), "two reports at B justify one reinforcement")
	_assert_equal(plan.version, 2, "an applied reinforcement bumps the version once")
	_assert_equal(String(rotated["orders"][2].get("site", "")), "B", "the closest A defender moves to B")
	_assert_equal(String(rotated["orders"][1].get("site", "")), "A", "the other A defender holds the site")
	plan.note_report("B", 2.1)
	plan.note_report("B", 2.2)
	var churn := plan.update(3.0, live_ctx)
	_assert_true(not bool(churn["changed"]), "the cooldown blocks a second swap on the same contact")
	_assert_equal(plan.version, 2, "a blocked swap does not bump the version")

	var retake_plan = TeamPlan.new()
	retake_plan.configure("CT")
	retake_plan.register_initial(members)
	var planted_ctx := {
		"phase": "planted",
		"seconds_left": 20.0,
		"bomb_site": "B",
		"members": [
			{"id": 1, "bomb_travel": 12.0, "has_kit": false},
			{"id": 2, "bomb_travel": 20.0, "has_kit": true},
			{"id": 3, "bomb_travel": 4.0, "has_kit": false},
		],
	}
	var planted := retake_plan.update(1.0, planted_ctx)
	_assert_true(bool(planted["changed"]), "the plant is an urgent replan, not a cooldown wait")
	_assert_equal(String(planted["orders"][3].get("role", "")), "retake", "the nearest defender retakes")
	_assert_equal(String(planted["orders"][1].get("role", "")), "save", "a defender who cannot arrive saves")
	_assert_equal(String(retake_plan.reason), "retake", "the plan reason names the retake")
	var short_clock := {
		"phase": "planted", "seconds_left": 6.0, "bomb_site": "B",
		"members": [
			{"id": 1, "bomb_travel": 12.0, "has_kit": false},
			{"id": 2, "bomb_travel": 20.0, "has_kit": true},
			{"id": 3, "bomb_travel": 4.0, "has_kit": false},
		],
	}
	retake_plan.update(20.0, short_clock)
	_assert_equal(String(retake_plan.reason), "clock", "too little time is reported as a clock problem, not a failed retake")

	# --- R59-B: temporary support task, then restore ---------------------
	var support_members := [
		{"id": 1, "site": "A", "role": "defend_site"},
		{"id": 2, "site": "A", "role": "defend_site"},
		{"id": 3, "site": "B", "role": "defend_site"},
		{"id": 4, "site": "B", "role": "defend_site"},
	]
	_assert_true(TeamBrain.choose_supporter([]).is_empty(), "no teammates means no support")
	var supporter := TeamBrain.choose_supporter([
		{"id": 1, "site": "A", "in_fight": false, "fight_travel": 6.0},
		{"id": 2, "site": "A", "in_fight": false, "fight_travel": 9.0},
		{"id": 3, "site": "B", "in_fight": true, "fight_travel": 0.0},
		{"id": 4, "site": "B", "in_fight": false, "fight_travel": 2.0},
	])
	_assert_equal(int(supporter.get("id", 0)), 4, "the closest non-fighter supports")
	var alone := TeamBrain.choose_supporter([
		{"id": 1, "site": "A", "in_fight": false, "fight_travel": 3.0},
		{"id": 2, "site": "B", "in_fight": true, "fight_travel": 0.0},
	])
	_assert_true(alone.is_empty(), "the only defender of a site never leaves it")
	var too_far := TeamBrain.choose_supporter([
		{"id": 1, "site": "A", "in_fight": false, "fight_travel": 40.0},
		{"id": 2, "site": "A", "in_fight": false, "fight_travel": 3.0},
		{"id": 3, "site": "B", "in_fight": true, "fight_travel": 0.0},
		{"id": 4, "site": "B", "in_fight": false, "fight_travel": 2.0},
	])
	_assert_equal(int(too_far.get("id", 0)), 4, "an unreachable support is not elected")
	var carrier_excluded := TeamBrain.choose_supporter([
		{"id": 5, "site": "A", "in_fight": false, "fight_travel": 1.0, "exclude": true},
		{"id": 6, "site": "A", "in_fight": false, "fight_travel": 4.0},
		{"id": 7, "site": "B", "in_fight": true, "fight_travel": 0.0},
		{"id": 8, "site": "B", "in_fight": false, "fight_travel": 2.0},
	])
	_assert_equal(int(carrier_excluded.get("id", 0)), 8, "the carrier is never elected as support")

	var support_plan = TeamPlan.new()
	support_plan.configure("CT")
	support_plan.register_initial(support_members)
	var fight_ctx := {
		"phase": "live", "seconds_left": 90.0,
		"members": [
			{"id": 1, "site": "A", "in_fight": false, "fight_travel": 6.0},
			{"id": 2, "site": "A", "in_fight": false, "fight_travel": 9.0},
			{"id": 3, "site": "B", "in_fight": true, "fight_travel": 0.0},
			{"id": 4, "site": "B", "in_fight": false, "fight_travel": 2.0},
		],
		"fight_position": Vector3(1.0, 0.0, 1.0),
	}
	var started := support_plan.update(10.0, fight_ctx)
	_assert_true(bool(started["changed"]), "an active fight starts one support task")
	_assert_equal(String(started["orders"][4].get("role", "")), "support_fight", "the supporter gets a temporary task")
	_assert_equal(support_plan.version, 2, "the support task bumps the plan version")
	var stable := support_plan.update(11.0, fight_ctx)
	_assert_true(not bool(stable["changed"]), "an active support task is not re-issued every tick")
	var expired := support_plan.update(19.0, fight_ctx)
	_assert_true(bool(expired["changed"]), "the support task expires")
	_assert_equal(String(expired["orders"][4].get("role", "")), "defend_site", "the original site order is restored")
	_assert_equal(String(support_plan.reason), "support_expired", "the plan reason records the expiry")
	var cooling := support_plan.update(21.0, fight_ctx)
	_assert_true(not bool(cooling["changed"]), "the cooldown blocks an immediate re-support")
	_assert_equal(support_plan.version, 3, "a blocked support does not bump the version")

	var t_support_plan = TeamPlan.new()
	t_support_plan.configure("T")
	t_support_plan.register_initial([
		{"id": 21, "site": "B", "role": "plant"},
		{"id": 22, "site": "B", "role": "support"},
		{"id": 23, "site": "A", "role": "diversion"},
		{"id": 24, "site": "A", "role": "diversion"},
	])
	var t_fight_ctx := {
		"phase": "live", "seconds_left": 90.0,
		"members": [
			{"id": 21, "site": "B", "carrier": true, "exclude": true, "in_fight": false, "fight_travel": 0.5},
			{"id": 22, "site": "B", "in_fight": true, "fight_travel": 0.0},
			{"id": 23, "site": "A", "in_fight": false, "fight_travel": 4.0},
			{"id": 24, "site": "A", "in_fight": false, "fight_travel": 6.0},
		],
		"fight_position": Vector3(2.0, 0.0, 2.0),
	}
	var t_support := t_support_plan.update(10.0, t_fight_ctx)
	_assert_true(bool(t_support["changed"]), "T support task is issued too")
	_assert_equal(String(t_support["orders"][23].get("role", "")), "support_fight", "T support goes to the closest non-carrier")
	var t_expired := t_support_plan.update(19.0, t_fight_ctx)
	_assert_equal(String(t_expired["orders"][23].get("role", "")), "diversion", "T support restores the diversion order")

	var previous_master := bool(GameState.get("team_brain_enabled"))
	var previous_t := bool(GameState.get("team_brain_t_enabled"))
	var previous_ct := bool(GameState.get("team_brain_ct_enabled"))
	GameState.set("team_brain_enabled", true)
	GameState.set("team_brain_t_enabled", false)
	GameState.set("team_brain_ct_enabled", true)
	_assert_true(not GameState.team_brain_for("T"), "the T side switch can be off independently")
	_assert_true(GameState.team_brain_for("CT"), "the CT side switch can stay on")
	GameState.set("team_brain_enabled", previous_master)
	GameState.set("team_brain_t_enabled", previous_t)
	GameState.set("team_brain_ct_enabled", previous_ct)

	var commit_plan = TeamPlan.new()
	commit_plan.configure("T")
	commit_plan.register_initial([
		{"id": 11, "site": "B", "role": "plant"},
		{"id": 12, "site": "B", "role": "support"},
		{"id": 13, "site": "A", "role": "diversion"},
	])
	var commit_ctx := {
		"phase": "live", "seconds_left": 80.0, "attack_site": "B",
		"members": [
			{"id": 11, "site": "B", "carrier": true, "travel": {"A": 12.0, "B": 4.0}},
			{"id": 12, "site": "B", "carrier": false, "travel": {"A": 10.0, "B": 5.0}},
			{"id": 13, "site": "A", "carrier": false, "travel": {"A": 4.0, "B": 14.0}},
		],
	}
	commit_plan.note_report("B", 1.0)
	commit_plan.note_report("B", 1.1)
	var committed := commit_plan.update(2.0, commit_ctx)
	_assert_true(not bool(committed["changed"]), "a carrier already close to B is not switched away")

	var missing_plan = TeamPlan.new()
	missing_plan.configure("T")
	missing_plan.register_initial([
		{"id": 11, "site": "B", "role": "plant"},
		{"id": 12, "site": "B", "role": "support"},
		{"id": 13, "site": "A", "role": "diversion"},
	])
	var missing_ctx := {
		"phase": "live", "seconds_left": 80.0, "attack_site": "B",
		"members": [
			{"id": 11, "site": "B", "carrier": true, "travel": {"A": 6.0}},
			{"id": 12, "site": "B", "carrier": false, "travel": {"A": 10.0, "B": 5.0}},
			{"id": 13, "site": "A", "carrier": false, "travel": {"A": 4.0, "B": 14.0}},
		],
	}
	missing_plan.note_report("B", 1.0)
	missing_plan.note_report("B", 1.1)
	var missing := missing_plan.update(2.0, missing_ctx)
	_assert_true(not bool(missing["changed"]), "missing current-site travel is not treated as unreachable")

	var t_plan = TeamPlan.new()
	t_plan.configure("T")
	t_plan.register_initial([
		{"id": 11, "site": "B", "role": "plant"},
		{"id": 12, "site": "B", "role": "support"},
		{"id": 13, "site": "A", "role": "diversion"},
	])
	var t_ctx := {
		"phase": "live", "seconds_left": 80.0, "attack_site": "B",
		"members": [
			{"id": 11, "site": "B", "carrier": true, "travel": {"A": 5.0, "B": 20.0}},
			{"id": 12, "site": "B", "carrier": false, "travel": {"A": 10.0, "B": 6.0}},
			{"id": 13, "site": "A", "carrier": false, "travel": {"A": 5.0, "B": 20.0}},
		],
	}
	t_plan.note_report("B", 1.0)
	t_plan.note_report("B", 1.1)
	var switched := t_plan.update(2.0, t_ctx)
	_assert_true(bool(switched["changed"]), "scouted pressure can change the T site")
	_assert_equal(String(switched["orders"][11].get("site", "")), "A", "the carrier moves to the un-scouted site")
	_assert_equal(String(switched["orders"][13].get("site", "")), "A", "the nearest teammate joins the carrier")
	_assert_equal(String(switched["orders"][12].get("site", "")), "B", "one attacker stays at the old site as the diversion")
	_assert_equal(String(t_plan.attack_site), "A", "the plan owns and updates the T attack site")
	t_plan.note_report("A", 3.0)
	t_plan.note_report("A", 3.1)
	var second_switch := t_plan.update(9.0, t_ctx)
	_assert_true(not bool(second_switch["changed"]), "only one scouted switch per round")


func _test_team_plan_post_plant_carrier_and_shared_orders() -> void:
	var TeamPlan = preload("res://scripts/ai/TeamPlan.gd")
	var t_plan = TeamPlan.new()
	t_plan.configure("T")
	t_plan.register_initial([
		{"id": 1, "site": "B", "role": "plant"},
		{"id": 2, "site": "B", "role": "support"},
		{"id": 3, "site": "A", "role": "diversion"},
		{"id": 4, "site": "A", "role": "diversion"},
	])
	_assert_equal(String(t_plan.attack_site), "B", "T plan owns its initial attack site")
	var live_members := [
		{"id": 1, "site": "B", "role": "plant", "carrier": true, "exclude": true, "in_fight": false, "travel": {"A": 12.0, "B": 4.0}},
		{"id": 2, "site": "B", "role": "support", "carrier": false, "in_fight": false, "travel": {"A": 10.0, "B": 5.0}},
		{"id": 3, "site": "A", "role": "diversion", "carrier": false, "in_fight": false, "fight_travel": 4.0, "travel": {"A": 4.0, "B": 14.0}},
		{"id": 4, "site": "A", "role": "diversion", "carrier": false, "in_fight": true, "fight_travel": 0.0, "travel": {"A": 5.0, "B": 15.0}},
	]
	var live_ctx := {
		"phase": "live", "seconds_left": 90.0, "attack_site": "B",
		"fight_position": Vector3(1.0, 0.0, 1.0), "members": live_members,
	}
	var support_started := t_plan.update(10.0, live_ctx)
	_assert_true(bool(support_started["changed"]), "pre-plant T fight can create one support task")
	_assert_equal(String(support_started["orders"][3].get("role", "")), "support_fight", "T closest non-carrier supports")
	var planted_ctx := {
		"phase": "planted", "seconds_left": 75.0, "attack_site": "B",
		"members": live_members.duplicate(true),
	}
	var planted := t_plan.update(11.0, planted_ctx)
	_assert_true(bool(planted["changed"]), "plant cancels the temporary T support task")
	_assert_equal(String(planted["orders"][3].get("role", "")), "diversion", "plant restores T diversion")
	var frozen_version := int(t_plan.version)
	t_plan.note_report("A", 12.0)
	t_plan.note_report("A", 12.1)
	var after_plant := t_plan.update(12.5, planted_ctx)
	_assert_true(not bool(after_plant["changed"]), "T plan is frozen after the plant")
	_assert_equal(int(t_plan.version), frozen_version, "post-plant intel does not churn the T plan")

	var carrier_plan = TeamPlan.new()
	carrier_plan.configure("T")
	carrier_plan.register_initial([
		{"id": 21, "site": "B", "role": "plant"},
		{"id": 22, "site": "B", "role": "support"},
		{"id": 23, "site": "A", "role": "diversion"},
	])
	var carrier_dead_ctx := {
		"phase": "live", "seconds_left": 80.0, "attack_site": "A",
		"members": [
			{"id": 22, "site": "B", "carrier": false, "travel": {"A": 10.0, "B": 5.0}},
			{"id": 23, "site": "A", "carrier": true, "travel": {"A": 4.0, "B": 14.0}},
		],
	}
	var reassigned := carrier_plan.update(1.0, carrier_dead_ctx)
	_assert_true(bool(reassigned["changed"]), "a new living carrier gets the plant order")
	_assert_equal(String(reassigned["orders"][23].get("role", "")), "plant", "new carrier becomes the plan carrier")
	_assert_equal(String(reassigned["orders"][23].get("site", "")), "B", "new carrier keeps the plan-owned attack site")
	_assert_true(not reassigned["orders"].has(21), "dead carrier order is pruned")
	var no_carrier_change_ctx := {
		"phase": "live", "seconds_left": 79.0, "attack_site": "B",
		"members": [
			{"id": 23, "site": "B", "carrier": true, "travel": {"A": 14.0, "B": 4.0}},
		],
	}
	var member_death := carrier_plan.update(2.0, no_carrier_change_ctx)
	_assert_true(not bool(member_death["changed"]), "a non-carrier death does not bump the T plan")

	var carrier_support_plan = TeamPlan.new()
	carrier_support_plan.configure("T")
	carrier_support_plan.register_initial([
		{"id": 41, "site": "B", "role": "plant"},
		{"id": 42, "site": "B", "role": "support"},
		{"id": 43, "site": "A", "role": "diversion"},
		{"id": 44, "site": "A", "role": "diversion"},
	])
	var cs_members := [
		{"id": 41, "site": "B", "carrier": true, "exclude": true, "in_fight": false, "travel": {"A": 12.0, "B": 4.0}},
		{"id": 42, "site": "B", "carrier": false, "in_fight": true, "fight_travel": 0.0, "travel": {"A": 10.0, "B": 5.0}},
		{"id": 43, "site": "A", "carrier": false, "in_fight": false, "fight_travel": 4.0, "travel": {"A": 4.0, "B": 14.0}},
		{"id": 44, "site": "A", "carrier": false, "in_fight": false, "fight_travel": 6.0, "travel": {"A": 5.0, "B": 15.0}},
	]
	var cs_started := carrier_support_plan.update(10.0, {
		"phase": "live", "seconds_left": 90.0, "attack_site": "B",
		"fight_position": Vector3(1.0, 0.0, 1.0), "members": cs_members,
	})
	_assert_equal(String(cs_started["orders"][43].get("role", "")), "support_fight", "carrier-to-be starts on support_fight")
	var cs_after_ctx := {
		"phase": "live", "seconds_left": 89.0, "attack_site": "B",
		"fight_position": Vector3(1.0, 0.0, 1.0),
		"members": [
			{"id": 42, "site": "B", "carrier": false, "in_fight": true, "fight_travel": 0.0, "travel": {"A": 10.0, "B": 5.0}},
			{"id": 43, "site": "A", "carrier": true, "in_fight": false, "travel": {"A": 4.0, "B": 14.0}},
			{"id": 44, "site": "A", "carrier": false, "in_fight": false, "fight_travel": 6.0, "travel": {"A": 5.0, "B": 15.0}},
		],
	}
	var cs_reassigned := carrier_support_plan.update(11.0, cs_after_ctx)
	_assert_equal(String(cs_reassigned["reason"]), "carrier_reassigned", "support carrier reassignment keeps its reason")
	_assert_equal(
		String(cs_reassigned["orders"][43].get("role", "")),
		"plant",
		"support_fight does not outrank the new carrier's plant order"
	)
	_assert_equal(String(cs_reassigned["orders"][43].get("site", "")), "B", "new carrier gets the plan site immediately")

	var support_plan = TeamPlan.new()
	support_plan.configure("CT")
	support_plan.register_initial([
		{"id": 31, "site": "A", "role": "defend_site"},
		{"id": 32, "site": "A", "role": "defend_site"},
		{"id": 33, "site": "B", "role": "defend_site"},
		{"id": 34, "site": "B", "role": "defend_site"},
	])
	var fight_members := [
		{"id": 31, "site": "A", "in_fight": false, "fight_travel": 6.0},
		{"id": 32, "site": "A", "in_fight": false, "fight_travel": 9.0},
		{"id": 33, "site": "B", "in_fight": true, "fight_travel": 0.0},
		{"id": 34, "site": "B", "in_fight": false, "fight_travel": 2.0},
	]
	var fight_ctx := {
		"phase": "live", "seconds_left": 90.0,
		"fight_position": Vector3(1.0, 0.0, 1.0), "members": fight_members,
	}
	var support := support_plan.update(10.0, fight_ctx)
	_assert_equal(String(support["orders"][34].get("role", "")), "support_fight", "support is assigned before its death")
	var support_dead_ctx := {
		"phase": "live", "seconds_left": 89.0,
		"fight_position": Vector3(1.0, 0.0, 1.0),
		"members": [
			{"id": 31, "site": "A", "in_fight": false, "fight_travel": 6.0},
			{"id": 32, "site": "A", "in_fight": false, "fight_travel": 9.0},
			{"id": 33, "site": "B", "in_fight": true, "fight_travel": 0.0},
		],
	}
	var cancelled := support_plan.update(11.0, support_dead_ctx)
	_assert_true(bool(cancelled["changed"]), "a dead supporter cancels the temporary task")
	_assert_equal(String(cancelled["reason"]), "support_cancelled", "dead supporter reason is recorded")
	_assert_equal(String(cancelled["orders"][34].get("role", "")), "defend_site", "base order is restored for the supporter")

	var fixture := await _make_fixture()
	var actor: CharacterBody3D = fixture.actor
	actor.call(
		"configure_from_record",
		{"team": "T", "aiEnabled": true, "aiCombatEnabled": false}
	)
	RoundManager.set_live()
	var brain: Node = actor.get_node("TacticalBotBrain")
	var target_a := Vector3(0.0, 1.15, -6.0)
	brain.call("apply_team_order", "defend_site", "A", target_a, 2, "initial")
	brain.set("team_navigation_blocked", true)
	brain.get("_navigation_state").set("blocked_total_seconds", 3.0)
	brain.call("apply_team_order", "defend_site", "A", target_a, 3, "other_member_changed")
	_assert_true(bool(brain.get("team_navigation_blocked")), "unchanged order keeps blocked report")
	_assert_true(
		is_equal_approx(float(brain.get("_navigation_state").get("blocked_total_seconds")), 3.0),
		"unchanged order keeps blocked timer"
	)
	brain.call("apply_team_order", "defend_site", "B", Vector3(0.0, 1.15, 6.0), 4, "changed")
	_assert_true(not bool(brain.get("team_navigation_blocked")), "changed order clears blocked report")
	_assert_true(
		is_equal_approx(float(brain.get("_navigation_state").get("blocked_total_seconds")), 0.0),
		"changed order resets blocked timer"
	)
	await _cleanup_fixture(fixture)

func _test_shared_movement() -> void:
	var result: Dictionary = await preload("res://scripts/tests/AISharedMovementTests.gd").run(self)
	for failure in result.failures:
		_assert_true(false, String(failure))
	print("AI_SHARED_MOVEMENT_CHECKS=", result.checks)

func _assert_true(condition: bool, message: String) -> void:
	if not condition:
		_failures.append(message)

func _assert_equal(actual: Variant, expected: Variant, message: String) -> void:
	if actual != expected:
		_failures.append("%s | expected=%s actual=%s" % [message, str(expected), str(actual)])

func _test_utility_support_executes_plan_target() -> void:
	var fixture := await _make_fixture()
	var actor: CharacterBody3D = fixture.actor
	actor.call(
		"configure_from_record",
		{
			"team": "T",
			"aiEnabled": true,
			"aiCombatEnabled": false,
			"navigationGraph": {
				"points": [[0, 1.15, 6], [0, 1.15, 0], [0, 1.15, -6]],
				"links": [[0, 1], [1, 2]],
			},
		}
	)
	RoundManager.set_live()
	var brain: Node = actor.get_node("TacticalBotBrain")
	brain.set("utility_decisions", true)
	brain.call("apply_team_order", "support_fight", "A", Vector3(0, 1.15, -6), 2, "support")
	brain.set("_decision_action", "support")
	brain.set("_decision_dwell", 1.0)
	var start := actor.global_position
	for _frame in range(150):
		await get_tree().physics_frame
	_assert_true(
		actor.global_position.z < start.z - 2.0,
		"utility support moves to the plan fight target instead of holding"
	)
	_assert_equal(String(brain.get("_executed_action")), "support", "execution records support")
	await _cleanup_fixture(fixture)


func _test_utility_hold_does_not_patrol() -> void:
	var fixture := await _make_fixture()
	var actor: CharacterBody3D = fixture.actor
	actor.call(
		"configure_from_record",
		{
			"team": "T",
			"aiEnabled": true,
			"aiCombatEnabled": false,
			"navigationGraph": {"points": [[0, 1.15, 6], [0, 1.15, 0]], "links": [[0, 1]]},
		}
	)
	RoundManager.set_live()
	var brain: Node = actor.get_node("TacticalBotBrain")
	brain.set("utility_decisions", true)
	brain.call("configure_objective", "", Vector3.INF)
	brain.set("_decision_action", "hold")
	brain.set("_decision_dwell", 1.0)
	var start := actor.global_position
	for _frame in range(90):
		await get_tree().physics_frame
	_assert_true(
		actor.global_position.distance_to(start) < 0.4,
		"utility hold stops instead of patrolling the route"
	)
	_assert_equal(String(brain.get("_executed_state")), "HOLD", "hold reports the HOLD state")
	await _cleanup_fixture(fixture)


func _test_team_order_blocks_route_rotation() -> void:
	var fixture := await _make_fixture()
	var actor: CharacterBody3D = fixture.actor
	actor.call(
		"configure_from_record",
		{
			"team": "T",
			"aiEnabled": true,
			"aiCombatEnabled": false,
			"navigationGraph": {
				"points": [[0, 1.15, 6], [0, 1.15, 0], [0, 1.15, -6]],
				"links": [[0, 1], [1, 2]],
			},
		}
	)
	RoundManager.set_live()
	var brain: Node = actor.get_node("TacticalBotBrain")
	brain.call("configure_objective", "plant", Vector3(0, 1.15, -6), "A", true)
	brain.set("alternate_site_target", Vector3(0, 1.15, 6))
	brain.set("alternate_site_label", "B")
	brain.set("team_order_active", true)
	brain.set("team_order_role", "plant")
	brain.set("team_order_target", Vector3(0, 1.15, -6))
	brain.get("_route_progress").set("attempts", 3)
	RoundManager.time_remaining = 60.0
	brain.call("_reselect_blocked_route", actor.global_position)
	_assert_true(bool(brain.get("team_navigation_blocked")), "plan-owned route reports the block")
	_assert_equal(
		brain.get("objective_target"), Vector3(0, 1.15, -6), "plan target is not rotated by the brain"
	)

	# Control: without an active plan the solo carrier may still rotate.
	brain.set("team_order_active", false)
	brain.set("team_navigation_blocked", false)
	brain.set("_rotated_site", false)
	brain.call("_reselect_blocked_route", actor.global_position)
	_assert_equal(
		brain.get("objective_target"), Vector3(0, 1.15, 6), "solo carrier rotates when blocked"
	)
	await _cleanup_fixture(fixture)


func _test_perception_snapshot_and_memory() -> void:
	var fixture := await _make_fixture()
	var actor: CharacterBody3D = fixture.actor
	actor.call(
		"configure_from_record", {"team": "T", "aiEnabled": true, "aiCombatEnabled": false}
	)
	RoundManager.set_live()
	var brain: Node = actor.get_node("TacticalBotBrain")
	brain.set("danger_memory_seconds", 2.5)
	brain.call("notify_sound", Vector3(4, 1, 2), 50.0, "CT")
	var snap: Dictionary = brain.get("_perception").snapshot()
	_assert_true(is_equal_approx(float(snap.heard_seconds), 0.0), "sound refreshes hearing memory")
	_assert_equal(snap.last_known_position, Vector3(4, 1, 2), "sound stores the last known position")
	var danger: Array = brain.get("_perception").danger_events
	_assert_true(
		not danger.is_empty() and is_equal_approx(float(danger[-1].get("remaining", 0.0)), 2.5),
		"danger memory follows its tunable"
	)
	brain.call("notify_damage", Vector3(1, 1, 1), "CT", Vector3(5, 1, 5))
	snap = brain.get("_perception").snapshot()
	_assert_equal(int(snap.damage_count), 1, "damage is recorded once")
	brain.call("notify_teammate_report", Vector3(2, 1, 2), "CT")
	_assert_equal(
		int(brain.get("_perception").snapshot().teammate_reports), 1, "report enters legal intel"
	)
	brain.call("_tick_teammate_reports", 5.0)
	_assert_equal(
		int(brain.get("_perception").snapshot().teammate_reports), 0, "expired report is dropped"
	)
	_assert_true(brain.get_snapshot().has("perception"), "public snapshot exposes perception")
	await _cleanup_fixture(fixture)


func _test_perception_hides_unseen_target() -> void:
	var fixture := await _make_fixture()
	var actor: CharacterBody3D = fixture.actor
	var player: CharacterBody3D = fixture.player
	GameState.player_team = "T"
	actor.call(
		"configure_from_record", {"team": "CT", "aiEnabled": true, "aiCombatEnabled": true}
	)
	RoundManager.set_live()
	var brain: Node = actor.get_node("TacticalBotBrain")
	var perception = brain.get("_perception")
	var config: Dictionary = brain.call("_perception_config")
	# Behind the bot, outside the view cone: tracked for legacy aiming, not seen.
	player.global_position = Vector3(0.0, 1.05, 14.0)
	await get_tree().physics_frame
	var tracked: CharacterBody3D = perception.scan(config)
	_assert_true(tracked == player, "unseen enemy stays tracked internally")
	var snap: Dictionary = perception.snapshot()
	_assert_equal(int(snap.target_id), 0, "unseen enemy identity is not legal intel")
	_assert_true(is_inf(float(snap.target_distance)), "unseen enemy distance is not legal intel")
	# In front of the bot: the same scan exposes live intel.
	player.global_position = Vector3(0.0, 1.05, 0.0)
	await get_tree().physics_frame
	perception.scan(config)
	snap = perception.snapshot()
	_assert_equal(int(snap.target_id), player.get_instance_id(), "visible enemy id is live intel")
	_assert_true(is_finite(float(snap.target_distance)), "visible enemy distance is live intel")
	# Target removed: no residual identity or distance.
	player.queue_free()
	await get_tree().process_frame
	await get_tree().physics_frame
	perception.scan(config)
	snap = perception.snapshot()
	_assert_true(perception.target == null, "gone enemy stops being tracked")
	_assert_equal(int(snap.target_id), 0, "gone enemy leaves no identity")
	_assert_true(is_inf(float(snap.target_distance)), "gone enemy leaves no distance")
	await _cleanup_fixture(fixture)


func _make_fixture() -> Dictionary:
	GameState.reset_runtime_state()
	GameState.player_team = "T"
	GameState.player_spawn = Vector3.ZERO
	RoundManager.set_warmup()
	var world := Node3D.new()
	add_child(world)
	var floor := StaticBody3D.new()
	floor.collision_layer = 1
	var floor_shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(40.0, 0.2, 40.0)
	floor_shape.shape = box
	floor.position = Vector3(0.0, -0.1, 0.0)
	floor.add_child(floor_shape)
	world.add_child(floor)
	var player := PLAYER_SCENE.instantiate() as CharacterBody3D
	player.position = Vector3(0.0, 1.05, 0.0)
	world.add_child(player)
	player.call("set_controls_enabled", false)
	var actor := ACTOR_SCENE.instantiate() as CharacterBody3D
	actor.position = Vector3(0.0, 1.15, 6.0)
	world.add_child(actor)
	await get_tree().physics_frame
	return {"world": world, "player": player, "actor": actor}

func _test_long_navigation_edge() -> void:
	var fixture := await _make_fixture()
	var actor: CharacterBody3D = fixture.actor
	actor.call("configure_from_record", {
		"name": "静止玩家路线回归", "team": "friendly", "aiEnabled": true,
		"aiCombatEnabled": false,
		"navigationGraph": {
			"points": [[0, 1.15, 6], [2, 1.15, 0], [0, 1.15, -6]],
			"links": [[0, 1], [1, 2]],
		},
	})
	RoundManager.set_live()
	var brain: Node = actor.get_node("TacticalBotBrain")
	brain.call("configure_objective", "support", Vector3(0, 1.15, -6))
	for _frame in range(360):
		await get_tree().physics_frame
	print("LONG_EDGE_REPRO=" + str(actor.global_position))
	_assert_true(actor.global_position.z < -4.0, "repath must not send a moving ally back to the nearest start node every 0.65s")
	await _cleanup_fixture(fixture)

func _cleanup_fixture(fixture: Dictionary) -> void:
	(fixture.world as Node).queue_free()
	await get_tree().physics_frame
	await get_tree().process_frame

func _test_teammate_yield() -> void:
	var fixture := await _make_fixture()
	fixture.player.position.x = 12.0
	var holder: CharacterBody3D = fixture.actor
	holder.global_position = Vector3(0, 1.0, 0)
	var graph := {"points": [[0, 1, 2], [0, 1, 0], [0, 1, -6]], "links": [[0, 1], [1, 2]]}
	holder.call("configure_from_record", {"team":"T", "aiEnabled":true, "aiCombatEnabled":false, "navigationGraph":graph})
	holder.get_node("TacticalBotBrain").call("configure_objective", "support", Vector3(0, 1, 0))
	var mover := ACTOR_SCENE.instantiate() as CharacterBody3D
	mover.position = Vector3(0, 1.0, 2)
	fixture.world.add_child(mover)
	mover.call("configure_from_record", {"team":"T", "aiEnabled":true, "aiCombatEnabled":false, "navigationGraph":graph})
	mover.get_node("TacticalBotBrain").call("configure_objective", "support", Vector3(0, 1, -6))
	RoundManager.bomb_carried = true
	RoundManager.set_live()
	for _frame in range(240):
		await get_tree().physics_frame
	_assert_true(absf(holder.global_position.x) > 0.3, "a holding ally must actively step aside from a teammate's different route")
	_assert_true(mover.global_position.z < -4.0, "passing teammate must clear the held point without permanent crowding")
	await _cleanup_fixture(fixture)

func _test_five_player_economy() -> void:
	var fixture := await _make_fixture()
	var brain: Node = fixture.actor.get_node("TacticalBotBrain")
	brain.call("set_team_economy", 7000, 0, 5)
	_assert_equal(brain.get("economy_mode"), "eco", "five-player economy should compare funds per participant")
	brain.call("set_team_economy", 10000, 0, 5)
	_assert_equal(brain.get("economy_mode"), "half", "10000 divided by five must not become a full buy")
	brain.call("set_team_economy", 15000, 0, 5)
	_assert_equal(brain.get("economy_mode"), "force", "five players with 3000 each should reach the same threshold as 3v3")
	await _cleanup_fixture(fixture)

func _test_walkable_ramp_is_not_a_wall() -> void:
	var fixture := await _make_fixture()
	var actor := fixture.actor as CharacterBody3D
	actor.get_node("TacticalBotBrain").set("enabled", false)
	actor.set_physics_process(false)
	var ramp := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(6.0, 0.2, 6.0)
	shape.shape = box
	ramp.add_child(shape)
	ramp.position = Vector3(0.0, 1.5, 12.0)
	ramp.rotation.x = deg_to_rad(-15.0)
	fixture.world.add_child(ramp)
	actor.global_position = Vector3(0.0, 2.54, 12.0)
	await get_tree().physics_frame
	_assert_true(actor.test_move(actor.global_transform, Vector3(0.0, 0.0, 0.45)), "fixture must actually contact the upward ramp")
	_assert_true(not bool(actor.call("ai_motion_blocked", Vector3(0.0, 0.0, 0.45))), "walkable upward floor normal must not trigger wall avoidance")
	var wall := StaticBody3D.new()
	var wall_shape := CollisionShape3D.new()
	var wall_box := BoxShape3D.new()
	wall_box.size = Vector3(2.0, 4.0, 0.2)
	wall_shape.shape = wall_box
	wall.add_child(wall_shape)
	wall.position = actor.global_position + Vector3(0.0, 0.0, -0.7)
	fixture.world.add_child(wall)
	await get_tree().physics_frame
	_assert_true(bool(actor.call("ai_motion_blocked", Vector3(0.0, 0.0, -0.45))), "vertical walls must still block navigation")
	await _cleanup_fixture(fixture)

func _test_ramp_entry() -> void:
	var fixture := await _make_fixture()
	fixture.player.position.x = 12.0
	var ramp := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	var wedge := ConcavePolygonShape3D.new()
	wedge.set_faces(PackedVector3Array([
		Vector3(-3, 0, 3), Vector3(3, 2.18, 0), Vector3(3, 0, 3),
		Vector3(-3, 0, 3), Vector3(-3, 2.18, 0), Vector3(3, 2.18, 0),
	]))
	shape.shape = wedge
	ramp.add_child(shape)
	fixture.world.add_child(ramp)
	var actor: CharacterBody3D = fixture.actor
	actor.call("configure_from_record", {
		"team": "friendly", "aiEnabled": true, "aiCombatEnabled": false,
		"navigationGraph": {"points": [[0, 0.96, 6], [0, 0.96, 3], [0, 3.14, 0]], "links": [[0, 1], [1, 2]]},
	})
	RoundManager.set_live()
	actor.get_node("TacticalBotBrain").call("configure_objective", "support", Vector3(0, 3.14, 0))
	for _frame in range(240):
		await get_tree().physics_frame
	print("RAMP_ENTRY=" + str(actor.global_position))
	_assert_true(actor.global_position.y > 2.25 and actor.global_position.z < 1.1, "a walkable 36-degree ramp must be climbed from flat ground without a recovery loop")
	await _cleanup_fixture(fixture)

func _test_bot_configuration_uses_route_and_classic_timing() -> void:
	var fixture := await _make_fixture()
	var actor := fixture.actor as CharacterBody3D
	actor.call("configure_from_record", {
		"name": "配置测试敌人", "team": "enemy", "aiEnabled": true,
		"aiReactionTime": 0.28, "aiAimAcquisitionTime": 0.24,
		"routePoints": [[0.0, 6.0], [4.0, 6.0], [8.0, 6.0]],
	})
	var ai := (actor.call("get_combat_snapshot") as Dictionary).get("ai", {}) as Dictionary
	_assert_true(bool(ai.get("enabled", false)), "authored enemy record should enable its bot brain")
	_assert_equal(int(ai.get("route_points", 0)), 3, "bot should parse authored route anchors into its navigation path")
	_assert_equal(String(ai.get("state", "")), "HOLD", "bot should remain held before live round state")
	await _cleanup_fixture(fixture)

func _test_low_steps() -> void:
	var fixture := await _make_fixture()
	fixture.player.position.x = 12.0
	for index in range(3):
		var height := float(index + 1) * 0.3
		_add_test_wall(fixture.world, Vector3(0, height * 0.5, -0.5 if index == 2 else 3.0 - index), Vector3(3, height, 4 if index == 2 else 1))
	var actor: CharacterBody3D = fixture.actor
	actor.call("configure_from_record", {"team": "T", "aiEnabled": true, "aiCombatEnabled": false})
	RoundManager.set_live()
	actor.get_node("TacticalBotBrain").call("configure_objective", "support", Vector3(0, 1.86, -1.0))
	for frame in range(240):
		await get_tree().physics_frame
	print("LOW_STEPS=" + str(actor.global_position))
	_assert_true(actor.global_position.z < 1.7 and actor.global_position.y > 1.65, "AI must climb three real 30 cm steps using collision sweeps")
	actor.get_node("TacticalBotBrain").set("enabled", false)
	actor.velocity = Vector3.ZERO
	_add_test_wall(fixture.world, actor.global_position + Vector3(0, 0, -0.7), Vector3(3, 2.0, 0.2))
	await get_tree().physics_frame
	_assert_true(actor.call("ai_motion_blocked", Vector3(0, 0, -0.8)), "tall cover must remain blocking rather than become a step")
	await _cleanup_fixture(fixture)

func _test_portal_arrival() -> void:
	var fixture := await _make_fixture()
	var actor: CharacterBody3D = fixture.actor
	actor.call("configure_from_record", {
		"team": "T", "aiEnabled": true, "aiCombatEnabled": false,
		"navigationGraph": {"points": [[0, 1.1, 6], [0, 1.1, 5.6], [4, 1.1, 5.6]], "links": [
			{"from": 0, "to": 1, "precise": true, "arrivalRadius": 0.22},
			{"from": 1, "to": 2, "precise": true, "arrivalRadius": 0.22},
		]},
	})
	var target: Vector3 = actor.get_node("TacticalBotBrain").call("_resolve_navigation_target", Vector3(4, 1.1, 5.6))
	_assert_true(target.distance_to(Vector3(0, 1.1, 5.6)) < 0.01, "dense corner portal must not be skipped by the old 55 cm radius")
	await _cleanup_fixture(fixture)

func _test_pistol_bot_buys_rifle_before_utility_once() -> void:
	for team in ["T", "CT"]:
		var fixture := await _make_fixture()
		var actor := fixture.actor as CharacterBody3D
		actor.call("configure_from_record", {"name": "购买回归", "team": team, "aiEnabled": true, "weapon": "pistol", "armor": 0, "aiMoney": 2700, "aiGrenades": {"he_grenade": 0, "flash_grenade": 0, "smoke_grenade": 0}})
		var brain := actor.get_node("TacticalBotBrain")
		brain.call("set_team_economy", 9000, 0)
		brain.call("_tick_freeze_purchase")
		_assert_equal(String(brain.get("_current_weapon_id")), "rifle", "both teams should buy and equip a rifle before utility")
		_assert_equal(int(brain.get("ai_money")), 0, "rifle should cost exactly 2700 without overdraft")
		_assert_equal(int(brain.get("ammo_in_mag")), 30, "purchased rifle must have its own full magazine")
		_assert_equal(int((brain.get("_weapon_reserve") as Dictionary).get("rifle", 0)), 90, "purchased rifle must have real reserve ammo")
		brain.call("_tick_freeze_purchase")
		_assert_equal(int(brain.get("ai_money")), 0, "freeze ticks must not purchase twice")
		actor.call("configure_from_record", {"name": "手枪局回归", "team": team, "aiEnabled": true, "weapon": "pistol", "aiMoney": 800})
		brain.call("set_team_economy", 2400, 0)
		brain.call("_tick_freeze_purchase")
		_assert_equal(String(brain.get("_current_weapon_id")), "pistol", "pistol rounds must remain symmetric eco rounds")
		_assert_equal(int(brain.get("ai_money")), 800, "eco must not grant free weapons or spend unavailable cash")
		await _cleanup_fixture(fixture)

func _test_visible_enemy_wins_over_nearer_occluded_enemy() -> void:
	var fixture := await _make_fixture()
	var world := fixture.world as Node3D
	var actor := fixture.actor as CharacterBody3D
	var player := fixture.player as CharacterBody3D
	actor.call("configure_from_record", {"name": "视线回归", "team": "CT", "aiEnabled": true})
	var visible_enemy := ACTOR_SCENE.instantiate() as CharacterBody3D
	visible_enemy.position = Vector3(4.0, 1.15, -2.0)
	world.add_child(visible_enemy)
	visible_enemy.call("configure_from_record", {"name": "可见敌人", "team": "T", "aiEnabled": false})
	var wall := StaticBody3D.new()
	wall.collision_layer = 1
	wall.position = Vector3(0.0, 1.5, 3.0)
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(1.0, 3.0, 0.4)
	shape.shape = box
	wall.add_child(shape)
	world.add_child(wall)
	await get_tree().physics_frame
	var brain := actor.get_node("TacticalBotBrain")
	_assert_true(not bool(brain.call("_can_see", player)), "nearer player must actually be hidden by collision")
	_assert_true(bool(brain.call("_can_see", visible_enemy)), "farther enemy must actually be visible")
	_assert_true(brain.call("_find_local_target") == visible_enemy, "occluded near enemy must not suppress visible enemy")
	visible_enemy.set("team", "CT")
	_assert_true(brain.call("_find_local_target") == player, "visible teammate must never be selected as enemy")
	await _cleanup_fixture(fixture)

func _test_freeze_holds_then_live_patrols() -> void:
	var fixture := await _make_fixture()
	var actor := fixture.actor as CharacterBody3D
	actor.global_position = Vector3(-6.0, 1.15, 5.0)
	actor.call("configure_from_record", {
		"name": "巡逻测试队友", "team": "friendly", "aiEnabled": true,
		"routePoints": [[-6.0, 5.0], [6.0, 5.0]],
	})
	RoundManager.start_round()
	var frozen_position := actor.global_position
	for _frame in range(12):
		await get_tree().physics_frame
	_assert_true(Vector2(actor.global_position.x - frozen_position.x, actor.global_position.z - frozen_position.z).length() < 0.05, "freeze time should hold bot horizontal movement")
	RoundManager.set_live()
	for _frame in range(30):
		await get_tree().physics_frame
	_assert_true(actor.global_position.distance_to(frozen_position) > 0.35, "live round should release the bot onto its route")
	await _cleanup_fixture(fixture)

func _test_opponent_sound_triggers_investigation() -> void:
	var fixture := await _make_fixture()
	var actor := fixture.actor as CharacterBody3D
	actor.global_position = Vector3(0.0, 1.15, 8.0)
	actor.rotation.y = PI
	actor.call("configure_from_record", {"name": "听觉测试敌人", "team": "enemy", "aiEnabled": true})
	RoundManager.set_live()
	var accepted := bool(actor.call("notify_ai_sound", Vector3(5.0, 1.0, 8.0), 12.0, "T"))
	for _frame in range(8):
		await get_tree().physics_frame
	var ai := (actor.call("get_combat_snapshot") as Dictionary).get("ai", {}) as Dictionary
	_assert_true(accepted, "enemy sound inside the audible radius should enter bot memory")
	_assert_equal(String(ai.get("state", "")), "INVESTIGATE", "heard opponent without vision should trigger investigate state")
	_assert_true(actor.global_position.x > 0.05, "investigating bot should move toward the remembered sound")
	await _cleanup_fixture(fixture)

func _test_investigation_uses_connected_navigation_graph() -> void:
	var fixture := await _make_fixture()
	var world := fixture.world as Node3D
	var player := fixture.player as CharacterBody3D
	var actor := fixture.actor as CharacterBody3D
	player.set("is_dead", true)
	var wall := StaticBody3D.new()
	wall.collision_layer = 1
	var wall_collision := CollisionShape3D.new()
	var wall_shape := BoxShape3D.new()
	wall_shape.size = Vector3(3.0, 3.0, 1.0)
	wall_collision.shape = wall_shape
	wall.add_child(wall_collision)
	wall.position = Vector3(0.0, 1.5, 0.0)
	world.add_child(wall)
	actor.global_position = Vector3(0.0, 1.15, 8.0)
	actor.call("configure_from_record", {
		"name": "导航测试敌人", "team": "enemy", "aiEnabled": true,
		"navigationGraph": {
			"points": [[0.0, 1.15, 8.0], [4.0, 1.15, 8.0], [4.0, 1.15, -8.0], [0.0, 1.15, -8.0]],
			"links": [[0, 1], [1, 2], [2, 3]],
		},
	})
	RoundManager.set_live()
	actor.call("notify_ai_sound", Vector3(0.0, 1.0, -8.0), 24.0, "T")
	for _frame in range(30):
		await get_tree().physics_frame
	var ai := (actor.call("get_combat_snapshot") as Dictionary).get("ai", {}) as Dictionary
	_assert_equal(int(ai.get("navigation_nodes", 0)), 4, "bot should retain the authored connected navigation graph")
	_assert_true(actor.global_position.x > 0.45, "investigation should follow the connected route around a blocking wall")
	await _cleanup_fixture(fixture)

func _test_navigation_attributes_prefer_cover_and_apply_crouch() -> void:
	var fixture := await _make_fixture()
	var player := fixture.player as CharacterBody3D
	var actor := fixture.actor as CharacterBody3D
	player.set("is_dead", true)
	actor.global_position = Vector3(0.0, 1.15, 8.0)
	actor.call("configure_from_record", {
		"name": "掩体路线测试敌人", "team": "enemy", "aiEnabled": true,
		"navigationGraph": {
			"points": [
				[0.0, 1.15, 8.0], [-4.0, 1.15, 4.0], [-4.0, 1.15, -4.0], [0.0, 1.15, -8.0],
				[4.0, 1.15, 4.0], [4.0, 1.15, -4.0],
			],
			"links": [
				{"from": 0, "to": 1, "route": "covered", "cover": 0.9, "precise": true, "crouch": true},
				{"from": 1, "to": 2, "route": "covered", "cover": 0.9, "precise": true},
				{"from": 2, "to": 3, "route": "covered", "cover": 0.7},
				{"from": 0, "to": 4, "route": "exposed", "danger": 1.0},
				{"from": 4, "to": 5, "route": "exposed", "danger": 1.0},
				{"from": 5, "to": 3, "route": "exposed", "danger": 1.0},
			],
		},
	})
	RoundManager.set_live()
	actor.call("notify_ai_sound", Vector3(0.0, 1.0, -8.0), 24.0, "T")
	for _frame in range(18):
		await get_tree().physics_frame
	var actor_snapshot := actor.call("get_combat_snapshot") as Dictionary
	var ai := actor_snapshot.get("ai", {}) as Dictionary
	var active_link := ai.get("active_navigation_link", {}) as Dictionary
	_assert_true(actor.global_position.x < -0.05, "danger-weighted A* should choose the safer covered branch")
	_assert_equal(String(active_link.get("route", "")), "covered", "active edge metadata should preserve its authored route")
	_assert_true(bool(actor_snapshot.get("crouching", false)), "crouch navigation edges should lower the tactical actor hull")
	_assert_equal(int(ai.get("navigation_links", 0)), 6, "bot should retain all attributed navigation links")
	var crouched_head_hit := actor.call("apply_hitscan_damage", 1, actor.global_position + Vector3.UP * 0.34, 1.0, false) as Dictionary
	_assert_equal(String(crouched_head_hit.get("hit_group", "")), "head", "crouched visual head position should retain head-hit semantics")
	await _cleanup_fixture(fixture)

func _test_navigation_model_preserves_weighted_path_choice() -> void:
	var navigation: BotNavigationModel = BotNavigationModel.new()
	navigation.configure({
		"points": [[0.0, 0.0], [-4.0, 4.0], [-4.0, 8.0], [0.0, 12.0], [4.0, 4.0], [4.0, 8.0]],
		"links": [
			{"from": 0, "to": 1, "route": "covered", "cover": 0.9},
			{"from": 1, "to": 2, "route": "covered", "cover": 0.9},
			{"from": 2, "to": 3, "route": "covered", "cover": 0.7},
			{"from": 0, "to": 4, "route": "exposed", "danger": 1.0},
			{"from": 4, "to": 5, "route": "exposed", "danger": 1.0},
			{"from": 5, "to": 3, "route": "exposed", "danger": 1.0},
		],
	})
	var danger_events: Array[Dictionary] = []
	var path := navigation.find_path(0, 3, danger_events)
	_assert_equal(path, [0, 1, 2, 3], "extracted model should preserve covered-route A* ordering and weights")
	_assert_equal(navigation.link_count, 6, "extracted model should count authored bidirectional edges once")
	var first_link := navigation.find_link(0, 1, danger_events)
	_assert_equal(String(first_link.get("route", "")), "covered", "extracted model should preserve active-edge metadata")

func _test_blocked_bot_detects_stall_and_recovers() -> void:
	var fixture := await _make_fixture()
	var world := fixture.world as Node3D
	var player := fixture.player as CharacterBody3D
	var actor := fixture.actor as CharacterBody3D
	player.set("is_dead", true)
	_add_test_wall(world, Vector3(0.0, 1.5, 7.2), Vector3(4.0, 3.0, 0.5))
	_add_test_wall(world, Vector3(-0.85, 1.5, 8.0), Vector3(0.3, 3.0, 2.0))
	_add_test_wall(world, Vector3(0.85, 1.5, 8.0), Vector3(0.3, 3.0, 2.0))
	actor.global_position = Vector3(0.0, 1.15, 8.0)
	actor.call("configure_from_record", {
		"name": "脱困测试敌人", "team": "enemy", "aiEnabled": true,
		"routePoints": [[0.0, 8.0], [0.0, 0.0]],
	})
	RoundManager.set_live()
	for _frame in range(100):
		await get_tree().physics_frame
	var ai := (actor.call("get_combat_snapshot") as Dictionary).get("ai", {}) as Dictionary
	_assert_true(int(ai.get("stuck_recoveries", 0)) >= 1, "bot should count a recovery after sustained navigation stall")
	_assert_true(actor.global_position.z > 8.15, "recovery steering should back the bot out of a three-sided obstruction")
	await _cleanup_fixture(fixture)

func _test_local_avoidance_modes() -> void:
	for mode in ["legacy", "improved"]:
		var fixture := await _make_fixture()
		var world := fixture.world as Node3D
		var player := fixture.player as CharacterBody3D
		var actor := fixture.actor as CharacterBody3D
		player.set("is_dead", true)
		_add_test_wall(world, Vector3(0.0, 1.5, 7.2), Vector3(4.0, 3.0, 0.5))
		_add_test_wall(world, Vector3(-0.85, 1.5, 8.0), Vector3(0.3, 3.0, 2.0))
		_add_test_wall(world, Vector3(0.85, 1.5, 8.0), Vector3(0.3, 3.0, 2.0))
		actor.global_position = Vector3(0.0, 1.15, 8.0)
		actor.call("configure_from_record", {
			"name": "避让模式测试_" + mode, "team": "enemy", "aiEnabled": true,
			"routePoints": [[0.0, 8.0], [0.0, 0.0]],
			"aiLocalAvoidance": mode,
		})
		RoundManager.set_live()
		for _frame in range(100):
			await get_tree().physics_frame
		var ai := (actor.call("get_combat_snapshot") as Dictionary).get("ai", {}) as Dictionary
		_assert_equal(String(ai.get("local_avoidance_mode", "")), String(mode), String(mode) + " local avoidance mode reported")
		_assert_true(int(ai.get("stuck_recoveries", 0)) >= 1, String(mode) + " counts a recovery")
		_assert_true(actor.global_position.z > 8.15, String(mode) + " backs out of three-sided obstruction")
		if String(mode) == "improved":
			_assert_true(int(ai.get("avoidance_activations", 0)) >= 1, "improved mode reports avoidance activations")
			_assert_true(String(ai.get("avoidance_maneuver", "")) != "", "improved mode reports maneuver")
		await _cleanup_fixture(fixture)


func _test_visible_enemy_is_acquired_then_burst_fired() -> void:
	var fixture := await _make_fixture()
	var player := fixture.player as CharacterBody3D
	var actor := fixture.actor as CharacterBody3D
	actor.call("configure_from_record", {
		"name": "射击测试敌人", "team": "enemy", "aiEnabled": true,
		"aiReactionTime": 0.05, "aiAimAcquisitionTime": 0.05, "aiDamage": 8,
	})
	RoundManager.set_live()
	for _frame in range(90):
		await get_tree().physics_frame
		if GameState.player_health < 100:
			break
	var ai := (actor.call("get_combat_snapshot") as Dictionary).get("ai", {}) as Dictionary
	_assert_true(int(ai.get("shots", 0)) > 0, "visible enemy should be acquired before the bot pulls the trigger")
	_assert_true(GameState.player_health < 100, "bot hitscan should use the shared player damage path")
	_assert_true(String(ai.get("state", "")) in ["ENGAGE", "ACQUIRE"], "combat bot should remain in a combat state while target is visible")
	await _cleanup_fixture(fixture)

func _test_bot_uses_ladder_and_water_semantics() -> void:
	var fixture := await _make_fixture()
	var world := fixture.world as Node3D
	var actor := fixture.actor as CharacterBody3D
	var geometry := Node3D.new()
	world.add_child(geometry)
	ShapeBuilder.build_into(geometry, {
		"arenaSize": 30,
		"ladders": [{"id": "ai-ladder", "x": 0.0, "z": 0.0, "sx": 1.2, "sz": 1.4, "h": 3.2, "bottomY": 0.1, "normal": [0, 1], "exitDirection": [0, -1]}],
		"waterVolumes": [{"id": "ai-water", "x": 8.0, "z": 0.0, "sx": 4.0, "sz": 4.0, "surfaceY": 2.1, "bottomY": 0.1}],
	})
	actor.global_position = Vector3(0.0, 1.15, 0.0)
	actor.call("configure_from_record", {
		"name": "通行测试队友", "team": "friendly", "aiEnabled": true,
		"routePoints": [[0.0, 1.15, 0.0], [0.0, 4.15, -2.5]],
	})
	RoundManager.set_live()
	for _frame in range(28):
		await get_tree().physics_frame
	_assert_true(actor.global_position.y > 1.35, "route point above a ladder should make the bot climb")
	actor.global_position = Vector3(8.0, 1.15, 0.0)
	actor.velocity = Vector3.ZERO
	for _frame in range(4):
		await get_tree().physics_frame
	var environment := actor.call("get_ai_environment_snapshot") as Dictionary
	_assert_true(bool(environment.get("in_water", false)), "bot environment sensor should enter authored water volumes")
	_assert_equal(float(environment.get("speed_multiplier", 1.0)), 0.52, "deep water should apply the shared deep-water speed tier")
	await _cleanup_fixture(fixture)

func _test_bot_reacts_to_damage_source() -> void:
	var fixture := await _make_fixture()
	var player := fixture.player as CharacterBody3D
	var actor := fixture.actor as CharacterBody3D
	player.set("is_dead", true)
	actor.global_position = Vector3(0.0, 1.15, 8.0)
	actor.rotation.y = PI
	actor.call("configure_from_record", {
		"name": "受击感知测试敌人", "team": "enemy", "aiEnabled": true,
		"routePoints": [[0.0, 8.0], [0.0, -8.0]],
	})
	RoundManager.set_live()
	actor.call("apply_hitscan_damage", 8, actor.global_position + Vector3.UP * 0.6, 1.0, false, "T", Vector3(5.0, 1.0, 8.0))
	for _frame in range(10):
		await get_tree().physics_frame
	var ai := (actor.call("get_combat_snapshot") as Dictionary).get("ai", {}) as Dictionary
	_assert_true(int(ai.get("damage_count", 0)) >= 1, "receiving a hit should record damage-source memory")
	_assert_true(String(ai.get("state", "")) in ["HOLD_ANGLE", "INVESTIGATE"], "damage without vision should turn the bot toward the source")
	_assert_true((ai.get("last_known_position", Vector3.ZERO) as Vector3).x > 3.0, "damage source position should become the last known enemy position")
	await _cleanup_fixture(fixture)

func _test_visual_actor_keeps_collision_and_hit_model_independent() -> void:
	var fixture := await _make_fixture()
	var actor := fixture.actor as CharacterBody3D
	var animation_player := actor.get_node("AnimationPlayer") as AnimationPlayer
	var visual := actor.get_node("ActorVisual") as Node3D
	_assert_true(visual.find_child("Vest_Mk1", true, false) != null, "shared visual GLB should expose the replaceable vest node")
	_assert_true(visual.find_child("Helmet_LowProfile", true, false) != null, "shared visual GLB should expose the optional helmet node")
	_assert_true(visual.find_child("WeaponSocket", true, false) != null, "shared visual GLB should expose the weapon mount socket")
	for animation_name in [&"tactical/idle", &"tactical/run", &"tactical/crouch", &"tactical/hit", &"tactical/death"]:
		_assert_true(animation_player.has_animation(animation_name), "AnimationPlayer should register %s" % animation_name)
	var skeleton: Skeleton3D
	for candidate in visual.find_children("*", "Skeleton3D", true, false):
		skeleton = candidate as Skeleton3D
		break
	_assert_true(skeleton != null, "shared visual GLB should import its Armature as a Skeleton3D")
	if skeleton != null:
		for bone_name in [&"root", &"hips", &"spine", &"chest", &"head", &"upper_arm_l", &"forearm_l", &"upper_arm_r", &"forearm_r", &"thigh_l", &"calf_l", &"thigh_r", &"calf_r"]:
			_assert_true(skeleton.find_bone(bone_name) >= 0, "imported skeleton should contain %s" % bone_name)
	var visual_snapshot := actor.call("get_visual_animation_snapshot") as Dictionary
	var imported_names := visual_snapshot.get("imported_names", []) as Array
	for clip_name in [&"idle", &"run", &"crouch", &"hit", &"death"]:
		_assert_true(imported_names.has(clip_name), "GLB should expose imported %s action" % clip_name)
	var capsule := actor.get_node("CollisionShape3D").shape as CapsuleShape3D
	_assert_true(is_equal_approx(capsule.height, 1.8), "visual asset should not replace the standing capsule hull")
	var zone_samples := {
		"head": Vector3(0.0, 0.66, 0.0), "chest": Vector3(0.0, 0.20, 0.0),
		"stomach": Vector3(0.0, -0.15, 0.0), "arms": Vector3(0.35, 0.10, 0.0),
		"legs": Vector3(0.0, -0.50, 0.0),
	}
	for expected_zone in zone_samples:
		var zone_hit := actor.call("apply_hitscan_damage", 1, actor.global_position + zone_samples[expected_zone], 1.0, false) as Dictionary
		_assert_equal(String(zone_hit.get("hit_group", "")), expected_zone, "visual asset should not replace %s hit resolution" % expected_zone)
	actor.call("set_ai_crouching", true)
	_assert_true(is_equal_approx(capsule.height, 1.2), "existing crouch collision behavior must remain authoritative over the visual")
	actor.call("apply_hitscan_damage", 500, actor.global_position + Vector3.UP * 0.66, 1.0, false)
	visual_snapshot = actor.call("get_visual_animation_snapshot") as Dictionary
	_assert_equal(visual_snapshot.get("active", &""), StringName("death"), "lethal damage should select the presentation-only death animation")
	_assert_true(bool(visual_snapshot.get("uses_imported", false)), "lethal damage should prefer the GLB-imported death action")
	_assert_true(not actor.is_queued_for_deletion(), "death animation should keep the non-colliding visual alive briefly")
	await _cleanup_fixture(fixture)

func _test_bot_records_dynamic_danger_and_reroutes() -> void:
	var fixture := await _make_fixture()
	var player := fixture.player as CharacterBody3D
	var actor := fixture.actor as CharacterBody3D
	player.set("is_dead", true)
	actor.global_position = Vector3(0.0, 1.15, 8.0)
	actor.call("configure_from_record", {
		"name": "动态危险测试敌人", "team": "enemy", "aiEnabled": true,
		"navigationGraph": {
			"points": [[0.0, 1.15, 8.0], [-4.0, 1.15, 4.0], [-4.0, 1.15, -4.0], [0.0, 1.15, -8.0], [4.0, 1.15, 4.0], [4.0, 1.15, -4.0]],
			"links": [[0, 1], [1, 2], [2, 3], [0, 4], [4, 5], [5, 3]],
		},
	})
	RoundManager.set_live()
	actor.call("record_ai_dynamic_danger", Vector3(4.0, 1.0, 0.0), 1.0)
	actor.call("notify_ai_sound", Vector3(0.0, 1.0, -8.0), 24.0, "T")
	for _frame in range(20):
		await get_tree().physics_frame
	var ai := (actor.call("get_combat_snapshot") as Dictionary).get("ai", {}) as Dictionary
	_assert_true(int(ai.get("danger_events", 0)) >= 1, "recorded danger events should remain in bot memory")
	_assert_true(actor.global_position.x < -0.05, "dynamic danger near the exposed branch should reroute the bot to cover")
	await _cleanup_fixture(fixture)

func _test_bot_switches_to_knife_at_close_range() -> void:
	var fixture := await _make_fixture()
	var actor := fixture.actor as CharacterBody3D
	actor.global_position = Vector3(0.0, 1.15, 2.0)
	actor.call("configure_from_record", {
		"name": "近战切枪测试敌人", "team": "enemy", "aiEnabled": true,
		"aiReactionTime": 0.05, "aiAimAcquisitionTime": 0.05, "aiDamage": 8,
	})
	RoundManager.set_live()
	for _frame in range(150):
		await get_tree().physics_frame
	var ai := (actor.call("get_combat_snapshot") as Dictionary).get("ai", {}) as Dictionary
	_assert_equal(String(ai.get("weapon_id", "")), "knife", "close-range healthy bot should switch to the knife")
	_assert_true(int(ai.get("shots", 0)) > 0 or GameState.player_health < 100, "knife switch should lead to a melee attack")
	await _cleanup_fixture(fixture)

func _test_bot_dodges_and_crouches_during_combat() -> void:
	var fixture := await _make_fixture()
	var actor := fixture.actor as CharacterBody3D
	actor.call("configure_from_record", {
		"name": "交火身法测试敌人", "team": "enemy", "aiEnabled": true,
		"aiReactionTime": 0.05, "aiAimAcquisitionTime": 0.05, "aiDamage": 8, "aiCrouchChance": 1.0,
	})
	GameState.player_health = 100000 # Keep the stationary observation target alive.
	RoundManager.set_live()
	for _frame in range(240):
		await get_tree().physics_frame
	var ai := (actor.call("get_combat_snapshot") as Dictionary).get("ai", {}) as Dictionary
	_assert_true(int(ai.get("dodges", 0)) > 0, "engaged bot should perform side-step dodges between bursts")
	_assert_true(int(ai.get("crouches", 0)) > 0, "engaged bot should occasionally crouch during combat")
	await _cleanup_fixture(fixture)

func _test_knife_pursuit() -> void:
	var fixture := await _make_fixture()
	var actor: CharacterBody3D = fixture.actor
	actor.global_position = Vector3(0, 1.15, 3.1)
	actor.call("configure_from_record", {
		"team": "enemy", "aiEnabled": true,
		"aiReactionTime": 0.05, "aiAimAcquisitionTime": 0.05,
	})
	actor.get_node("TacticalBotBrain").call("_switch_to_weapon", "knife")
	RoundManager.set_live()
	for _frame in range(70):
		await get_tree().physics_frame
	_assert_true(GameState.player_health < 100, "committed knife bot must close to real damage range rather than stop at 3.1m")
	await _cleanup_fixture(fixture)

func _test_blocked_side_step() -> void:
	var fixture := await _make_fixture()
	_add_test_wall(fixture.world, Vector3(0.72, 1.5, 6), Vector3(0.3, 3, 4))
	await get_tree().physics_frame
	await get_tree().physics_frame
	var brain: Node = fixture.actor.get_node("TacticalBotBrain")
	brain.set("_dodge_direction", Vector3.RIGHT)
	brain.set("_dodge_active", 0.22)
	brain.call("_strafe_dodge", 1.0 / 60.0)
	_assert_true(Vector2(fixture.actor.velocity.x, fixture.actor.velocity.z).length() < 0.1, "blocked dodge should brake instead of continuously driving into the wall")
	_assert_equal(brain.get("_dodge_active"), 0.0, "blocked dodge gives aiming and fire priority")
	await _cleanup_fixture(fixture)

func _test_bot_retreats_at_low_health() -> void:
	var fixture := await _make_fixture()
	var actor := fixture.actor as CharacterBody3D
	actor.call("configure_from_record", {
		"name": "撤退测试敌人", "team": "enemy", "aiEnabled": true,
		"aiReactionTime": 0.05, "aiAimAcquisitionTime": 0.05, "aiDamage": 8,
	})
	actor.set("current_health", 12)
	RoundManager.set_live()
	for _frame in range(60):
		await get_tree().physics_frame
	var ai := (actor.call("get_combat_snapshot") as Dictionary).get("ai", {}) as Dictionary
	_assert_equal(String(ai.get("state", "")), "RETREAT", "low-health bot should enter retreat instead of holding position")
	_assert_true(actor.global_position.z > 8.15, "retreat should move the bot away from the visible enemy")
	await _cleanup_fixture(fixture)

func _test_bot_spray_plan_scales_with_distance() -> void:
	var close_fixture := await _make_fixture()
	var close_actor := close_fixture.actor as CharacterBody3D
	close_actor.global_position = Vector3(0.0, 1.15, 4.0)
	close_actor.call("configure_from_record", {
		"name": "近距离火力测试敌人", "team": "enemy", "aiEnabled": true,
		"aiReactionTime": 0.05, "aiAimAcquisitionTime": 0.05,
	})
	RoundManager.set_live()
	for _frame in range(20):
		await get_tree().physics_frame
	var close_ai := (close_actor.call("get_combat_snapshot") as Dictionary).get("ai", {}) as Dictionary
	_assert_equal(String(close_ai.get("spray_decision", "")), "spray", "close range should choose a sustained spray plan")
	await _cleanup_fixture(close_fixture)

	var far_fixture := await _make_fixture()
	var far_actor := far_fixture.actor as CharacterBody3D
	far_actor.global_position = Vector3(0.0, 1.15, 28.0)
	far_actor.call("configure_from_record", {
		"name": "远距离火力测试敌人", "team": "enemy", "aiEnabled": true,
		"aiReactionTime": 0.05, "aiAimAcquisitionTime": 0.05,
	})
	RoundManager.set_live()
	for _frame in range(20):
		await get_tree().physics_frame
	var far_ai := (far_actor.call("get_combat_snapshot") as Dictionary).get("ai", {}) as Dictionary
	_assert_equal(String(far_ai.get("spray_decision", "")), "tap", "long range should choose single-shot taps")
	await _cleanup_fixture(far_fixture)

func _test_bot_strafes_without_orbiting_target() -> void:
	var fixture := await _make_fixture()
	var actor := fixture.actor as CharacterBody3D
	actor.global_position = Vector3(0.0, 1.15, 6.0)
	actor.call("configure_from_record", {
		"name": "绕圈回归测试敌人", "team": "enemy", "aiEnabled": true,
		"aiReactionTime": 0.05, "aiAimAcquisitionTime": 0.05, "aiDamage": 8,
	})
	GameState.player_health = 100000 # Observe the full strafe window, not target death.
	RoundManager.set_live()
	var previous_angle := INF
	var total_turn := 0.0
	var min_angle := INF
	var max_angle := -INF
	for _frame in range(300):
		await get_tree().physics_frame
		var angle := atan2(actor.global_position.x, actor.global_position.z)
		if previous_angle != INF:
			var step := absf(angle - previous_angle)
			if step > PI:
				step = TAU - step
			total_turn += step
		previous_angle = angle
		min_angle = minf(min_angle, angle)
		max_angle = maxf(max_angle, angle)
	var ai := (actor.call("get_combat_snapshot") as Dictionary).get("ai", {}) as Dictionary
	_assert_true(int(ai.get("dodges", 0)) > 0, "engaged bot should still perform bounded side-step dodges")
	_assert_true(total_turn < TAU * 0.75, "bounded strafes should not accumulate a full orbit around the target")
	await _cleanup_fixture(fixture)

func _test_bot_applies_recoil_compensation_during_spray() -> void:
	var fixture := await _make_fixture()
	var actor := fixture.actor as CharacterBody3D
	actor.global_position = Vector3(0.0, 1.15, 4.0)
	actor.call("configure_from_record", {
		"name": "压枪补偿测试敌人", "team": "enemy", "aiEnabled": true,
		"aiReactionTime": 0.05, "aiAimAcquisitionTime": 0.05, "aiDamage": 8,
	})
	RoundManager.set_live()
	for _frame in range(180):
		await get_tree().physics_frame
	var ai := (actor.call("get_combat_snapshot") as Dictionary).get("ai", {}) as Dictionary
	_assert_true(float(ai.get("recoil_compensation", 0.0)) > 0.0, "bot recoil compensation should be configured for spray control")
	_assert_true(int(ai.get("recoil_compensated_shots", 0)) > 0, "close-range spray should apply downward recoil compensation on later shots")
	await _cleanup_fixture(fixture)

func _add_test_wall(parent: Node3D, position: Vector3, size: Vector3) -> void:
	var wall := StaticBody3D.new()
	wall.collision_layer = 1
	var collision := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = size
	collision.shape = shape
	wall.add_child(collision)
	wall.position = position
	parent.add_child(wall)


func _test_character_rig() -> void:
	var Appearance = preload("res://scripts/characters/CharacterAppearance.gd")
	var fixture := await _make_fixture()
	var actor: CharacterBody3D = fixture.actor
	for team in ["CT", "T"]:
		for id in Appearance.PROFILES[team]:
			actor.call("configure_from_record", {"team": team, "appearance_id": id, "aiEnabled": false})
			var snapshot: Dictionary = actor.call("get_combat_snapshot")
			_assert_equal(snapshot.appearance, id, "explicit roster skin remains stable")
			_assert_equal(snapshot.native_appearance, Appearance.available(id), "native body uses installed assets with safe fallback")
			var capsule: CapsuleShape3D = actor.get_node("CollisionShape3D").shape
			_assert_true(is_equal_approx(capsule.height, 1.8), "detailed model must not change collision")
			if not Appearance.available(id):
				continue
			var native: Node3D = actor.get("_native_visual")
			_assert_true(not actor.get_node("ActorVisual/Model").visible, "prototype must not overlap the detailed model")
			var skeleton: Skeleton3D = Appearance.find_skeleton(native)
			_assert_true(skeleton.find_bone("hand_R") >= 0 and skeleton.find_bone("pelvis") >= 0, "all six rigs expose canonical bindings")
			for kind in ["rifle", "pistol", "knife"]:
				native.set_weapon(kind)
				for clip in [&"idle", &"run", &"crouch", &"hit", &"death"]:
					actor.call("_set_visual_animation", clip)
					var animation: AnimationPlayer = actor.get("_imported_animation_player")
					_assert_equal(animation.current_animation, native.clip_for(clip), "held weapon selects the matching imported motion")
			actor.call("set_ai_crouching", true)
			_assert_true(is_equal_approx(actor.get_node("ActorVisual").position.y, -0.9), "baked crouch must not receive a second root drop")
			actor.call("set_ai_crouching", false)
	actor.call("configure_from_record", {"team": "CT", "appearance_id": "prototype", "aiEnabled": false})
	_assert_true(actor.get_node("ActorVisual/Model").visible, "absent/disabled local model restores the original actor")
	_assert_true(actor.get("_native_visual") == null, "switching to fallback must release the native rig")
	await _cleanup_fixture(fixture)
