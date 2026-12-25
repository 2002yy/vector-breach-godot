extends Node3D
## R62-G P2 limited non-full-match behavior-selection environment.
##
## A single T bot with real TacticalBotBrain ticks in a small arena against one
## scripted enemy bot. The experiment does NOT learn movement, aiming or
## navigation: it only selects among the existing legal BotDecision candidates
## (objective / engage / support / reload / retreat / save / investigate / hold).
## TeamBrain pure functions supply the plan site/support role, BotDecision
## supplies legality and the rule baseline, TaskExecutor runs inside the brain,
## BotNavigationModel + real TacticalActor physics execute movement, and
## BotCombatExecutor executes fighting. No full match / round economy / C4 mode.
##
## A high-level step is 30 physics frames (0.5 s sim). The external selector
## picks an action index (or -1 for the existing rule decision); the brain still
## re-evaluates at 10 Hz, but any legal override enforces the chosen candidate.

const ACTION_COUNT := 8
const ACTION_NAMES := [
	"objective", "engage", "support", "reload", "retreat", "save", "investigate", "hold"
]
const FEATURE_DIM := 40
const HISTORY_DIM := 8
const HIGH_LEVEL_FRAMES := 30
const MAX_EPISODE_STEPS := 20
const REACH_RADIUS := 2.0
const SUPPORT_REACH_RADIUS := 2.0
const INVESTIGATE_REACH_RADIUS := 2.0
const ARENA_MAPS := ["arena_a", "arena_b", "arena_c", "arena_d"]
const SUPPORTED_SCENARIOS := [
	"open_objective",
	"engage_dilemma",
	"retreat_low_health",
	"reload_window",
	"hidden_report",
	"support_fight",
	"save_gun",
	"task_interrupt",
	"intel_change",
	"dynamic_mix",
]
const ARENA_COVERS := {
	"arena_a": [],
	"arena_b": [
		[1.5, 0.9, 1.5, 2.0, 1.8, 2.0],
		[-1.5, 0.9, -2.0, 1.6, 1.8, 1.6],
	],
	"arena_c": [
		[2.5, 0.9, -1.5, 1.8, 1.8, 2.4],
		[0.0, 0.9, 2.5, 1.6, 1.8, 1.6],
		[-7.5, 0.9, 1.0, 1.4, 1.8, 2.0],
	],
	"arena_d": [
		[-2.0, 0.9, 1.0, 1.2, 1.8, 2.4],
		[1.0, 0.9, 4.5, 2.0, 1.8, 2.0],
		[-6.8, 0.9, 4.5, 1.6, 1.8, 1.8],
		[3.5, 0.9, -2.5, 1.8, 1.8, 2.0],
	],
}

const TeamBrain = preload("res://scripts/ai/TeamBrain.gd")


class FrameNotifier:
	extends Node
	signal physics_done
	var armed := false

	func _physics_process(_delta: float) -> void:
		if armed:
			armed = false
			physics_done.emit()


var _actor_scene: PackedScene
var _bot: CharacterBody3D
var _enemy: CharacterBody3D
var _bot_brain: Node
var _enemy_brain: Node
var _frame_notifier: FrameNotifier
var _game: Node
var _round_manager: Node
var _combat_events: Node
var _setup_ready := false
var _grid_graph: Dictionary = {}
var _objective_target := Vector3.ZERO
var _objective_start_distance := 1.0
var _prev_objective_distance := 1.0
var _prev_bot_health := 100.0
var _prev_enemy_health := 100.0
var _initial_bot_health := 100.0
var _initial_enemy_health := 100.0
var _seed := 0
var _episode_step := 0
var _sim_time := 0.0
var _done := false
var _plan_site := "A"
var _plan_role := "plant"
var _plan_support_selected := false
var _enemy_initially_alive := true
var _enemy_kill_seen := false
var _report_seeded := false
var _last_plan_version := 1
var _scenario := ""
var _arena_map := "arena_a"
var _cover_bodies: Array = []
var _support_target := Vector3.ZERO
var _economy_eco := false
var _timed_event_type := ""
var _timed_event_step := -1
var _timed_event_position := Vector3.ZERO
var _timed_event_done := true
var _forward_dir := Vector3(0.0, 0.0, 1.0)
# R63-C sequential task/history state (all derived from legal observations).
var _task_mode := "objective"
var _task_type := "objective"
var _investigate_target := Vector3.ZERO
var _task_target_known := true
var _task_start_distance := 1.0
var _prev_task_distance := 1.0
var _task_reached := false
var _task_success := false
var _last_chosen_action := ""
var _consecutive_chosen_steps := 0
var _consecutive_hold_steps := 0
var _hold_steps_total := 0
var _total_chosen_steps := 0
var _last_progress_step := 0
var _last_intel_step := -999
var _intel_seen := false
var _enemy_damage := 4
var _enemy_reaction := 0.65
var _enemy_aim := 0.70
var _enemy_weapon := "rifle"
var _enemy_combat_enabled := true


func _ready() -> void:
	_game = get_node("/root/GameState")
	_round_manager = get_node("/root/RoundManager")
	_combat_events = get_node("/root/CombatEvents")
	_actor_scene = load("res://scenes/combat/TacticalActor.tscn") as PackedScene
	_build_arena()
	_build_grid_graph()
	_frame_notifier = FrameNotifier.new()
	_frame_notifier.name = "FrameNotifier"
	_frame_notifier.process_physics_priority = 1000000
	add_child(_frame_notifier)
	_spawn_fresh_actors()
	_setup_ready = true
	set_idle_frozen(true)


func _spawn_fresh_actors() -> void:
	# R62-G P2 uses fresh actors per episode so death-release timers and combat
	# state cannot leak between episodes; this fragment is not a full match.
	if _bot != null and is_instance_valid(_bot):
		_bot.process_mode = Node.PROCESS_MODE_DISABLED
		_bot.queue_free()
	if _enemy != null and is_instance_valid(_enemy):
		_enemy.process_mode = Node.PROCESS_MODE_DISABLED
		_enemy.queue_free()
	_bot = _actor_scene.instantiate() as CharacterBody3D
	_bot.name = "BehaviorBotNode"
	add_child(_bot)
	_bot_brain = _bot.get_node("TacticalBotBrain")
	_enemy = _actor_scene.instantiate() as CharacterBody3D
	_enemy.name = "BehaviorEnemyNode"
	add_child(_enemy)
	_enemy_brain = _enemy.get_node("TacticalBotBrain")


func _build_arena() -> void:
	var floor_body := StaticBody3D.new()
	floor_body.name = "ArenaFloor"
	floor_body.collision_layer = 1
	floor_body.collision_mask = 1
	var floor_shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(48.0, 0.2, 48.0)
	floor_shape.shape = box
	floor_shape.position = Vector3(0.0, -0.1, 0.0)
	floor_body.add_child(floor_shape)
	add_child(floor_body)
	# Low boundary walls keep actors inside the fragment.
	for side in range(4):
		var wall := StaticBody3D.new()
		wall.collision_layer = 1
		var shape_node := CollisionShape3D.new()
		var wall_box := BoxShape3D.new()
		wall_box.size = Vector3(48.0, 3.0, 0.4) if side < 2 else Vector3(0.4, 3.0, 48.0)
		shape_node.shape = wall_box
		wall.add_child(shape_node)
		wall.position = (
			Vector3(0.0, 1.5, -24.0 if side == 0 else 24.0)
			if side < 2
			else Vector3(-24.0 if side == 2 else 24.0, 1.5, 0.0)
		)
		add_child(wall)
	for map_name in ARENA_MAPS:
		for cover_variant in (ARENA_COVERS.get(map_name, []) as Array):
			var cover := cover_variant as Array
			var body := StaticBody3D.new()
			body.collision_layer = 0
			body.collision_mask = 1
			var shape_node := CollisionShape3D.new()
			var shape := BoxShape3D.new()
			shape.size = Vector3(
				float(cover[3]), float(cover[4]), float(cover[5])
			)
			shape_node.shape = shape
			body.add_child(shape_node)
			body.position = Vector3(float(cover[0]), float(cover[1]), float(cover[2]))
			add_child(body)
			_cover_bodies.append({"map": String(map_name), "body": body})


func _apply_arena_map(map_id_in: String) -> void:
	_arena_map = map_id_in.strip_edges().to_lower()
	if not ARENA_MAPS.has(_arena_map):
		_arena_map = "arena_a"
	for entry_variant in _cover_bodies:
		var entry := entry_variant as Dictionary
		var body := entry.get("body") as StaticBody3D
		if body != null and is_instance_valid(body):
			body.collision_layer = 1 if String(entry.get("map", "")) == _arena_map else 0


func _build_grid_graph() -> void:
	var points: Array = []
	var index_of := {}
	var coords: Array = [-8.0, -4.0, 0.0, 4.0, 8.0]
	for z in coords:
		for x in coords:
			index_of["%s:%s" % [x, z]] = points.size()
			points.append([float(x), 1.15, float(z)])
	var links: Array = []
	for zi in range(coords.size()):
		for xi in range(coords.size()):
			var here := int(index_of["%s:%s" % [coords[xi], coords[zi]]])
			if xi + 1 < coords.size():
				links.append([here, int(index_of["%s:%s" % [coords[xi + 1], coords[zi]]])])
			if zi + 1 < coords.size():
				links.append([here, int(index_of["%s:%s" % [coords[xi], coords[zi + 1]]])])
	_grid_graph = {"points": points, "links": links}


func _await_physics_done() -> void:
	_frame_notifier.armed = true
	await _frame_notifier.physics_done


func set_idle_frozen(frozen: bool) -> void:
	var mode := Node.PROCESS_MODE_DISABLED if frozen else Node.PROCESS_MODE_INHERIT
	if _bot != null and is_instance_valid(_bot):
		_bot.process_mode = mode
	if _enemy != null and is_instance_valid(_enemy):
		_enemy.process_mode = mode


func _objective_distance() -> float:
	if _bot == null or not is_instance_valid(_bot):
		return 0.0
	var offset := _objective_target - _bot.global_position
	offset.y = 0.0
	return offset.length()


func _configure_bot(
	start: Vector3, yaw: float, health: float, magazine: int, reserve: int, seed_value: int
) -> void:
	_bot.global_position = start
	_bot.rotation.y = yaw
	_bot.velocity = Vector3.ZERO
	var rng := _bot_brain.get("_rng") as RandomNumberGenerator
	if rng != null:
		rng.seed = seed_value * 7919 + 13
	_bot.call(
		"configure_from_record",
		{
			"name": "BehaviorBot",
			"team": "T",
			"aiEnabled": true,
			"aiCombatEnabled": true,
			"weapon": "rifle",
			"health": 100,
			"armor": 0,
			"aiMoveSpeed": 5.0,
			"aiViewDistance": 34.0,
			"aiFovDegrees": 110.0,
			"aiReactionTime": 0.25,
			"aiAimAcquisitionTime": 0.25,
			"aiSelfDefenseRange": 0.0 if not _scenario.is_empty() else 20.0,
			"aiLocalAvoidance": "legacy",
			"aiDecisionHz": 10.0,
			"aiPerceptionHz": 20.0,
			"weaponAmmoMag": magazine,
			"weaponAmmoReserve": reserve,
			"navigationGraph": _grid_graph,
		}
	)
	_bot.global_position = start
	_bot.rotation.y = yaw
	_bot.set("current_health", float(health))
	_bot.set("max_health", 100.0)
	_bot.velocity = Vector3.ZERO
	_bot_brain.call("configure_objective", "plant", _objective_target, _plan_site, false)
	if _plan_role == "support_fight":
		var support_destination := (
			_support_target if _support_target != Vector3.ZERO else _objective_target
		)
		_bot_brain.call(
			"apply_team_order",
			"support_fight",
			_plan_site,
			support_destination,
			_last_plan_version,
			"TeamBrain: support_fighter",
		)
		# Support action follows team_order_target; objective keeps the plant target.
		_bot_brain.set("objective_target", _objective_target)
	else:
		_bot_brain.call(
			"apply_team_order",
			"plant",
			_plan_site,
			_objective_target,
			_last_plan_version,
			"TeamBrain: attack_site",
		)
	_bot_brain.set("utility_decisions", true)
	if _economy_eco:
		_bot_brain.set("economy_mode", "eco")
		_bot_brain.set("save_gun_enabled", true)


func _configure_enemy(
	start: Vector3, yaw: float, health: float, seed_value: int
) -> void:
	_enemy.global_position = start
	_enemy.rotation.y = yaw
	_enemy.velocity = Vector3.ZERO
	var rng := _enemy_brain.get("_rng") as RandomNumberGenerator
	if rng != null:
		rng.seed = seed_value * 7919 + 97
	_enemy.call(
		"configure_from_record",
		{
			"name": "BehaviorEnemy",
			"team": "CT",
			"aiEnabled": true,
			"aiCombatEnabled": _enemy_combat_enabled,
			"weapon": _enemy_weapon,
			"health": 100,
			"armor": 0,
			"aiMoveSpeed": 4.0,
			"aiViewDistance": 30.0,
			"aiFovDegrees": 110.0,
			"aiReactionTime": _enemy_reaction,
			"aiAimAcquisitionTime": _enemy_aim,
			"aiAimTrackingTime": 0.25,
			"aiDamage": _enemy_damage,
			"aiLocalAvoidance": "legacy",
			"aiDecisionHz": 10.0,
			"aiPerceptionHz": 20.0,
			"navigationGraph": _grid_graph,
		}
	)
	_enemy.global_position = start
	_enemy.rotation.y = yaw
	_enemy.set("current_health", float(health))
	_enemy.set("max_health", 100.0)
	_enemy.velocity = Vector3.ZERO
	_enemy_brain.set("utility_decisions", false)


func reset(
	seed_value: int = 0, scenario: String = "", map_id: String = "", task_mode: String = ""
) -> Dictionary:
	if not _setup_ready:
		await get_tree().process_frame
	var requested_scenario := scenario.strip_edges().to_lower()
	var requested_task_mode := task_mode.strip_edges().to_lower()
	if not requested_task_mode.is_empty() and requested_task_mode not in ["objective", "scenario"]:
		return {"error": "unsupported_task_mode:" + requested_task_mode}
	if not requested_scenario.is_empty() and requested_scenario not in SUPPORTED_SCENARIOS:
		return {"error": "unsupported_scenario:" + requested_scenario}
	var chosen_map := map_id.strip_edges().to_lower()
	if not chosen_map.is_empty() and chosen_map not in ARENA_MAPS:
		return {"error": "unsupported_map:" + chosen_map}
	_seed = seed_value
	_scenario = requested_scenario
	_task_mode = requested_task_mode if requested_task_mode == "scenario" else "objective"
	if chosen_map.is_empty():
		if _scenario == "dynamic_mix":
			chosen_map = String(ARENA_MAPS[absi(seed_value * 37 + 5) % ARENA_MAPS.size()])
		else:
			chosen_map = "arena_a"
	_apply_arena_map(chosen_map)
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value * 2654435761 + 17
	var bot_start := Vector3(rng.randf_range(-6.0, 6.0), 1.15, rng.randf_range(-6.0, 6.0))
	var objective_angle := rng.randf_range(0.0, TAU)
	var objective_distance := rng.randf_range(9.0, 15.0)
	_objective_target = bot_start + Vector3(
		sin(objective_angle) * objective_distance, 0.0, cos(objective_angle) * objective_distance
	)
	_objective_target = Vector3(
		clampf(_objective_target.x, -16.0, 16.0), 1.15, clampf(_objective_target.z, -16.0, 16.0)
	)
	# Face the objective so visible/invisible enemy scenarios have a stable frame.
	var to_objective := _objective_target - bot_start
	to_objective.y = 0.0
	var bot_yaw := atan2(-to_objective.x, -to_objective.z)
	var enemy_visible_scenario := int((seed_value * 37 + 11) % 2) == 0
	var enemy_angle := bot_yaw + (
		rng.randf_range(-0.65, 0.65) if enemy_visible_scenario else rng.randf_range(2.2, 4.1)
	)
	var enemy_distance := rng.randf_range(7.0, 12.0)
	var enemy_start := bot_start + Vector3(
		sin(enemy_angle) * enemy_distance, 0.0, cos(enemy_angle) * enemy_distance
	)
	enemy_start = Vector3(
		clampf(enemy_start.x, -18.0, 18.0), 1.15, clampf(enemy_start.z, -18.0, 18.0)
	)
	var enemy_to_bot := bot_start - enemy_start
	enemy_to_bot.y = 0.0
	var enemy_yaw := atan2(-enemy_to_bot.x, -enemy_to_bot.z)
	var initial_health_choices := [35.0, 55.0, 80.0, 100.0]
	var initial_health: float = float(initial_health_choices[int(rng.randi() % 4)])
	var magazine_choices := [4, 10, 20, 30]
	var magazine: int = int(magazine_choices[int(rng.randi() % 4)])
	var reserve_choices := [0, 30, 60, 90]
	var reserve: int = int(reserve_choices[int(rng.randi() % 4)])
	var enemy_health_choices := [30.0, 45.0, 60.0]
	var enemy_health: float = float(enemy_health_choices[int(rng.randi() % 3)])
	var notify_damage := false
	var force_report := false
	var force_support := false
	var economy_eco := false
	var support_target := Vector3.ZERO
	var timed_event_type := ""
	var timed_event_step := -1
	var timed_event_position := Vector3.ZERO
	_forward_dir = (
		to_objective.normalized() if to_objective.length_squared() > 0.01 else Vector3(0.0, 0.0, 1.0)
	)
	if _scenario == "dynamic_mix":
		# Dynamic random combination: randomized threat/ammo/health/save/support
		# and occasional timed intel events instead of replaying one fixed scene.
		if rng.randf() < 0.35:
			economy_eco = true
			initial_health = float([25.0, 35.0, 45.0][int(rng.randi() % 3)])
		if rng.randf() < 0.45:
			force_support = true
			support_target = (
				bot_start + _forward_dir * rng.randf_range(3.0, 6.0)
				+ Vector3(rng.randf_range(-2.0, 2.0), 0.0, 0.0)
			)
		if rng.randf() < 0.35:
			timed_event_type = ["report", "damage"][int(rng.randi() % 2)]
			timed_event_step = 1 + int(rng.randi() % 2)
			timed_event_position = enemy_start
		if not enemy_visible_scenario and rng.randf() < 0.45:
			force_report = true
	elif not _scenario.is_empty():
		# Controlled counterfactual scenarios: fixed roles with seed jitter so
		# different legal candidates are expected to have different value.
		bot_start = Vector3(
			-4.0 + rng.randf_range(-0.4, 0.4), 1.15, -4.0 + rng.randf_range(-0.4, 0.4)
		)
		var forward_dir := Vector3(sin(rng.randf_range(-0.08, 0.08)), 0.0, 1.0).normalized()
		var scenario_distance := 12.0
		var scenario_known := true
		match _scenario:
			"open_objective":
				scenario_distance = rng.randf_range(10.0, 13.0)
				enemy_visible_scenario = false
				initial_health = 100.0
				magazine = 30
				reserve = 90
				enemy_health = 30.0
				enemy_start = bot_start - forward_dir * rng.randf_range(11.0, 14.0) + Vector3(2.5, 0.0, 0.0)
			"engage_dilemma":
				scenario_distance = rng.randf_range(13.0, 15.0)
				enemy_visible_scenario = true
				initial_health = 100.0 if int(seed_value) % 2 == 0 else 55.0
				magazine = 30
				reserve = 90
				enemy_health = 45.0
				enemy_start = bot_start + forward_dir * rng.randf_range(7.0, 8.5)
			"retreat_low_health":
				scenario_distance = rng.randf_range(11.0, 13.0)
				enemy_visible_scenario = true
				initial_health = 30.0
				magazine = 30
				reserve = 90
				enemy_health = 60.0
				enemy_start = (
					bot_start + forward_dir * rng.randf_range(6.0, 7.5) + Vector3(0.8, 0.0, 0.0)
				)
				notify_damage = true
			"reload_window":
				scenario_distance = 14.0
				enemy_visible_scenario = true
				initial_health = 80.0
				magazine = 3
				reserve = 60
				enemy_health = 60.0
				enemy_start = bot_start + forward_dir * 16.0 + Vector3(1.0, 0.0, 0.0)
			"hidden_report":
				scenario_distance = 12.0
				enemy_visible_scenario = false
				initial_health = 80.0
				magazine = 30
				reserve = 90
				enemy_health = 45.0
				enemy_start = bot_start - forward_dir * 8.0
				force_report = true
			"support_fight":
				scenario_distance = rng.randf_range(13.0, 15.0)
				enemy_visible_scenario = false
				initial_health = 80.0
				magazine = 30
				reserve = 90
				enemy_health = 45.0
				enemy_start = bot_start - forward_dir * 10.0 + Vector3(2.0, 0.0, 0.0)
				force_support = true
				support_target = (
					bot_start + forward_dir * rng.randf_range(4.5, 6.5)
					+ Vector3(rng.randf_range(1.2, 2.4), 0.0, 0.0)
				)
			"save_gun":
				scenario_distance = rng.randf_range(11.0, 13.0)
				enemy_visible_scenario = true
				initial_health = 30.0
				magazine = 30
				reserve = 90
				enemy_health = 60.0
				enemy_start = (
					bot_start + forward_dir * rng.randf_range(6.5, 8.0) + Vector3(0.8, 0.0, 0.0)
				)
				notify_damage = true
				economy_eco = true
			"task_interrupt":
				scenario_distance = rng.randf_range(13.0, 15.0)
				enemy_visible_scenario = true
				initial_health = 55.0
				magazine = 20
				reserve = 60
				enemy_health = 45.0
				enemy_start = (
					bot_start + forward_dir * rng.randf_range(13.0, 14.5) + Vector3(1.0, 0.0, 0.0)
				)
			"intel_change":
				scenario_distance = 12.0
				enemy_visible_scenario = false
				initial_health = 70.0
				magazine = 30
				reserve = 90
				enemy_health = 45.0
				var intel_offset := 5.0 if _task_mode == "scenario" else 9.0
				var intel_side := 1.0 if _task_mode == "scenario" else 2.0
				enemy_start = (
					bot_start - forward_dir * intel_offset + Vector3(intel_side, 0.0, 0.0)
				)
				timed_event_type = "report" if int(seed_value) % 2 == 0 else "damage"
				timed_event_step = 1
				timed_event_position = enemy_start
			_:
				scenario_known = false
		if scenario_known:
			_forward_dir = forward_dir
			_objective_target = bot_start + forward_dir * scenario_distance
			_objective_target = Vector3(
				clampf(_objective_target.x, -16.0, 16.0),
				1.15,
				clampf(_objective_target.z, -16.0, 16.0),
			)
			var controlled_to_objective := _objective_target - bot_start
			controlled_to_objective.y = 0.0
			bot_yaw = atan2(-controlled_to_objective.x, -controlled_to_objective.z)
			enemy_start = Vector3(
				clampf(enemy_start.x, -18.0, 18.0), 1.15, clampf(enemy_start.z, -18.0, 18.0)
			)
			var controlled_enemy_to_bot := bot_start - enemy_start
			controlled_enemy_to_bot.y = 0.0
			enemy_yaw = atan2(-controlled_enemy_to_bot.x, -controlled_enemy_to_bot.z)
		else:
			_scenario = ""
	# Reuse TeamBrain pure planning for site and support role.
	var costs := {
		"A": rng.randf_range(6.0, 14.0), "B": rng.randf_range(6.0, 14.0)
	}
	var pressure := {
		"A": float((seed_value + 1) % 3), "B": float((seed_value + 2) % 2)
	}
	_plan_site = TeamBrain.choose_attack_site_by_cost(costs, rng, pressure)
	var members: Array = [
		{"id": 1, "site": "A", "in_fight": enemy_visible_scenario, "fight_travel": 4.0, "exclude": false},
		{"id": 2, "site": "B", "in_fight": false, "fight_travel": rng.randf_range(2.0, 8.0), "exclude": false},
		{"id": 3, "site": "A", "in_fight": false, "fight_travel": rng.randf_range(2.0, 8.0), "exclude": false},
	]
	var supporter: Dictionary = TeamBrain.choose_supporter(members)
	_plan_support_selected = not supporter.is_empty() and int(supporter.get("id", 0)) == 2
	_plan_role = "support_fight" if _plan_support_selected else "plant"
	if force_support:
		var support_members: Array = [
			{"id": 1, "site": "A", "in_fight": true, "fight_travel": 4.0, "exclude": false},
			{"id": 2, "site": "A", "in_fight": false, "fight_travel": 1.5, "exclude": false},
			{"id": 3, "site": "A", "in_fight": false, "fight_travel": 6.0, "exclude": false},
		]
		var urgent_supporter: Dictionary = TeamBrain.choose_supporter(support_members)
		_plan_support_selected = (
			not urgent_supporter.is_empty() and int(urgent_supporter.get("id", 0)) == 2
		)
		_plan_role = "support_fight" if _plan_support_selected else "plant"
	_support_target = support_target
	_economy_eco = economy_eco
	_timed_event_type = timed_event_type
	_timed_event_step = timed_event_step
	_timed_event_position = timed_event_position
	_timed_event_done = timed_event_type.is_empty()
	_last_plan_version = 1 + int(seed_value % 5)
	_report_seeded = false
	_initial_bot_health = initial_health
	_initial_enemy_health = enemy_health
	_game.set("player_team", "T")
	_game.set("team_brain_enabled", false)
	_game.set("bot_decision_enabled", true)
	_round_manager.call("set_live")
	_round_manager.set("time_remaining", 115.0)
	_combat_events.call("begin_round")
	_spawn_fresh_actors()
	set_idle_frozen(false)
	_enemy_damage = 4
	_enemy_reaction = 0.65
	_enemy_aim = 0.70
	_enemy_weapon = "rifle"
	_enemy_combat_enabled = true
	if _task_mode == "scenario":
		# Task-aware scenarios need attainable task outcomes: support/investigate
		# need time to reach their target, and save_gun must allow survival
		# decisions rather than guaranteed death in ~1 s. Keep the same enemy
		# actor/brain, only use the slower pistol profile and longer reaction;
		# intel_change uses a non-firing enemy so newly reported intel can be
		# investigated without a lethal race in the tiny arena.
		match _scenario:
			"support_fight", "hidden_report":
				_enemy_damage = 4
				_enemy_reaction = 1.3
				_enemy_aim = 1.3
				_enemy_weapon = "pistol"
			"intel_change":
				_enemy_damage = 4
				_enemy_reaction = 1.3
				_enemy_aim = 1.3
				_enemy_weapon = "pistol"
				_enemy_combat_enabled = false
			"save_gun":
				_enemy_damage = 4
				_enemy_reaction = 1.6
				_enemy_aim = 1.6
				_enemy_weapon = "pistol"
	_configure_bot(bot_start, bot_yaw, initial_health, magazine, reserve, seed_value)
	_configure_enemy(enemy_start, enemy_yaw, enemy_health, seed_value)
	# Let the physics server register the new actor transforms/collision shapes
	# while actor logic is paused via physics_process (process_mode stays active
	# so the physics bodies sync), then refresh legal perception once.
	_bot.set_physics_process(false)
	_enemy.set_physics_process(false)
	await _await_physics_done()
	await _await_physics_done()
	_bot.set_physics_process(true)
	_enemy.set_physics_process(true)
	if _bot_brain != null and is_instance_valid(_bot_brain):
		var perception = _bot_brain.get("_perception")
		if perception != null:
			var scanned_target = perception.call(
				"scan", _bot_brain.call("_perception_config")
			)
			_bot_brain.set("_target", scanned_target)
	if notify_damage:
		_bot_brain.call("notify_damage", enemy_start, "CT", enemy_start)
	# Hidden-enemy seeds sometimes get a legal teammate report for investigate.
	var should_report := force_report or (
		_scenario.is_empty() and not enemy_visible_scenario and (int(seed_value) % 3 != 0)
	)
	if should_report:
		_bot_brain.call("notify_teammate_report", enemy_start, "CT")
		_report_seeded = true
	_episode_step = 0
	_sim_time = 0.0
	_done = false
	_objective_start_distance = maxf(_objective_distance(), 0.01)
	_prev_objective_distance = _objective_distance()
	_prev_bot_health = float(_bot.get("current_health"))
	_prev_enemy_health = float(_enemy.get("current_health"))
	_enemy_initially_alive = not bool(_enemy.get("is_dead"))
	_enemy_kill_seen = false
	_reset_history_and_task(enemy_start, notify_damage, should_report)
	# Put actors to sleep with zero velocity before the first request.
	_bot.velocity = Vector3.ZERO
	_enemy.velocity = Vector3.ZERO
	_round_manager.set("time_remaining", 115.0)
	var observation := _observation_bundle()
	set_idle_frozen(true)
	return {
		"observation": observation,
		"info": {
			"seed": seed_value,
			"scenario": _scenario,
			"map_id": _arena_map,
			"support_target": _array3(_support_target),
			"economy_eco": _economy_eco,
			"timed_event_type": _timed_event_type,
			"timed_event_step": _timed_event_step,
			"feature_dim": FEATURE_DIM,
			"history_dim": HISTORY_DIM,
			"task_mode": _task_mode,
			"task_type": _task_type,
			"task_target": _array3(_investigate_target if _task_type == "investigate" else (
				_support_target if _task_type == "support" else _objective_target
			)),
			"task_target_known": _task_target_known,
			"task_start_distance": snappedf(_task_start_distance, 0.001),
			"action_names": ACTION_NAMES,
			"plan_site": _plan_site,
			"plan_role": _plan_role,
			"team_brain_support_selected": _plan_support_selected,
			"report_seeded": _report_seeded,
			"enemy_visible_scenario": enemy_visible_scenario,
			"initial_bot_health": initial_health,
			"initial_enemy_health": enemy_health,
			"initial_magazine": magazine,
			"initial_reserve": reserve,
			"objective_start_distance": snappedf(_objective_start_distance, 0.001),
		},
	}


func _reset_history_and_task(
	enemy_start: Vector3, notify_damage: bool, should_report: bool
) -> void:
	if _task_mode == "scenario":
		match _scenario:
			"support_fight":
				_task_type = "support"
			"save_gun":
				_task_type = "save"
			"hidden_report", "intel_change":
				_task_type = "investigate"
			_:
				_task_type = "objective"
	else:
		_task_type = "objective"
	_investigate_target = Vector3.ZERO
	_task_target_known = true
	if _task_type == "investigate":
		if should_report or notify_damage:
			# Report/damage gives a legal last-known position in controlled scenes.
			if _scenario == "intel_change" and _timed_event_type != "":
				_investigate_target = _timed_event_position
			else:
				_investigate_target = enemy_start
			_task_target_known = true
		else:
			# intel_change starts without any legal report; target becomes known
			# only after the timed legal intel event fires in step().
			_task_target_known = false
	_task_reached = false
	_task_success = false
	_last_chosen_action = ""
	_consecutive_chosen_steps = 0
	_consecutive_hold_steps = 0
	_hold_steps_total = 0
	_total_chosen_steps = 0
	_last_progress_step = 0
	_intel_seen = notify_damage or should_report
	_last_intel_step = 0 if _intel_seen else -999
	if _task_type == "save":
		_task_start_distance = 1.0
	else:
		_task_start_distance = maxf(_task_distance(), 0.01)
	_prev_task_distance = _task_distance()


func _distance_to(point: Vector3) -> float:
	if _bot == null or not is_instance_valid(_bot):
		return 0.0
	var offset := point - _bot.global_position
	offset.y = 0.0
	return offset.length()


func _task_distance() -> float:
	if _task_type == "save":
		return 0.0
	if _task_type == "support":
		var support_target := (
			_support_target if _support_target != Vector3.ZERO else _objective_target
		)
		return _distance_to(support_target)
	if _task_type == "investigate":
		if not _task_target_known or _investigate_target == Vector3.ZERO:
			return _objective_distance()
		return _distance_to(_investigate_target)
	return _objective_distance()


func _task_progress_ratio() -> float:
	if _task_type == "save":
		return clampf(float(_episode_step) / float(MAX_EPISODE_STEPS), 0.0, 1.0)
	if _task_type == "investigate" and not _task_target_known:
		return 0.0
	return clampf(
		(_task_start_distance - _task_distance()) / maxf(_task_start_distance, 0.01),
		-1.0,
		1.0,
	)


func _history_features() -> Array:
	var task_distance := _task_distance()
	var since_progress := 0.0
	if _task_type != "save":
		since_progress = clampf(
			float(_episode_step - _last_progress_step) / float(MAX_EPISODE_STEPS),
			0.0,
			1.0,
		)
	var intel_freshness := 0.0
	if _intel_seen:
		intel_freshness = clampf(
			1.0 - float(_episode_step - _last_intel_step) / 5.0, 0.0, 1.0
		)
	return [
		snappedf(clampf(float(_episode_step) / float(MAX_EPISODE_STEPS), 0.0, 1.0), 0.001),
		snappedf(clampf(task_distance / 30.0, 0.0, 1.0), 0.001),
		snappedf(_task_progress_ratio(), 0.001),
		snappedf(since_progress, 0.001),
		snappedf(
			clampf(float(_hold_steps_total) / float(MAX_EPISODE_STEPS), 0.0, 1.0), 0.001
		),
		snappedf(
			clampf(float(_consecutive_chosen_steps) / float(MAX_EPISODE_STEPS), 0.0, 1.0),
			0.001,
		),
		snappedf(intel_freshness, 0.001),
		snappedf(
			clampf(float(_consecutive_hold_steps) / float(MAX_EPISODE_STEPS), 0.0, 1.0),
			0.001,
		),
	]


func _allowed_and_candidates() -> Dictionary:
	if _bot_brain == null or not is_instance_valid(_bot_brain):
		return {
			"visible": false,
			"context": {},
			"candidates": [],
			"allowed": [false, false, false, false, false, false, false, true],
			"rule_action": "hold",
			"rule_action_index": ACTION_COUNT - 1,
		}
	var preview: Dictionary = _bot_brain.call("preview_behavior")
	var decision: Dictionary = preview.get("decision", {}) as Dictionary
	var rows: Array = decision.get("candidates", []) as Array
	var by_name := {}
	var compact: Array = []
	for row_variant in rows:
		var row := row_variant as Dictionary
		var name := String(row.get("action", ""))
		by_name[name] = bool(row.get("allowed", false))
		compact.append({
			"action": name,
			"allowed": bool(row.get("allowed", false)),
			"score": snappedf(float(row.get("score", 0.0)), 0.01),
		})
	var allowed: Array = []
	for name in ACTION_NAMES:
		allowed.append(bool(by_name.get(String(name), false)))
	var rule_action := String(decision.get("action", "hold"))
	return {
		"visible": bool(preview.get("visible", false)),
		"context": preview.get("context", {}) as Dictionary,
		"candidates": compact,
		"allowed": allowed,
		"rule_action": rule_action,
		"rule_action_index": ACTION_NAMES.find(rule_action),
	}


func _observation_bundle() -> Dictionary:
	var data := _allowed_and_candidates()
	# Feature layout documented in tools/ai/behavior_value.py:
	# 0 visible, 10 support_available, 13 save_gun, 14 report_available, etc.
	var context: Dictionary = data.get("context", {}) as Dictionary
	var allowed: Array = data.get("allowed", []) as Array
	var bot_valid := _bot_brain != null and is_instance_valid(_bot_brain)
	var bot_snapshot: Dictionary = (
		_bot_brain.call("get_snapshot") as Dictionary if bot_valid else {}
	)
	var bot_health := (
		clampf(float(_bot.get("current_health")) / 100.0, 0.0, 1.0)
		if _bot != null and is_instance_valid(_bot)
		else 0.0
	)
	var objective_distance := _objective_distance()
	var target_distance := float(context.get("target_distance", INF))
	if not is_finite(target_distance):
		target_distance = 99.0
	var features: Array = [
		float(1.0 if bool(context.get("visible_target", false)) else 0.0),
		snappedf(clampf(target_distance / 40.0, 0.0, 1.0), 0.001),
		snappedf(clampf(float(context.get("ammo_ratio", 1.0)), 0.0, 1.0), 0.001),
		snappedf(clampf(float(context.get("reserve", 0)) / 90.0, 0.0, 1.0), 0.001),
		snappedf(clampf(float(context.get("health_ratio", 1.0)), 0.0, 1.0), 0.001),
		float(1.0 if float(context.get("damage_seconds", 99.0)) < 2.0 else 0.0),
		float(1.0 if bool(context.get("bomb_planted", false)) else 0.0),
		snappedf(clampf(float(context.get("bomb_seconds", 0.0)) / 115.0, 0.0, 1.0), 0.001),
		float(1.0 if bool(context.get("must_defuse", false)) else 0.0),
		float(1.0 if bool(context.get("objective_available", false)) else 0.0),
		float(1.0 if bool(context.get("support_available", false)) else 0.0),
		float(1.0 if bool(context.get("site_anchor", false)) else 0.0),
		float(1.0 if bool(context.get("bomb_carrier", false)) else 0.0),
		float(1.0 if bool(context.get("save_gun", false)) else 0.0),
		float(1.0 if bool(context.get("report_available", false)) else 0.0),
		snappedf(clampf(float(context.get("route_blocked_seconds", 0.0)) / 4.0, 0.0, 1.0), 0.001),
		float(1.0 if bool(context.get("navigation_unreachable", false)) else 0.0),
		snappedf(clampf(float(context.get("aggression", 0.5)), 0.0, 1.0), 0.001),
		snappedf(clampf(float(context.get("patience", 0.5)), 0.0, 1.0), 0.001),
		snappedf(clampf(float(context.get("teamwork", 0.5)), 0.0, 1.0), 0.001),
		snappedf(clampf(float(context.get("retreat_threshold", 0.35)), 0.0, 1.0), 0.001),
		snappedf(clampf(objective_distance / 30.0, 0.0, 1.0), 0.001),
		float(1.0 if bot_health < 0.35 else 0.0),
		snappedf(bot_health, 0.001),
	]
	for row_index in range(ACTION_COUNT):
		features.append(1.0 if (row_index < allowed.size() and bool(allowed[row_index])) else 0.0)
	var current_action := String(bot_snapshot.get("decision_action", ""))
	for name in ACTION_NAMES:
		features.append(1.0 if current_action == String(name) else 0.0)
	while features.size() < FEATURE_DIM:
		features.append(0.0)
	return {
		"features": features,
		"feature_dim": FEATURE_DIM,
		"history_features": _history_features(),
		"history_dim": HISTORY_DIM,
		"task_mode": _task_mode,
		"task_type": _task_type,
		"map_id": _arena_map,
		"allowed": allowed,
		"candidates": data.get("candidates", []),
		"rule_action": data.get("rule_action", "hold"),
		"rule_action_index": int(data.get("rule_action_index", ACTION_COUNT - 1)),
		"visible": bool(data.get("visible", false)),
		"objective_distance": snappedf(objective_distance, 0.001),
		"objective_start_distance": snappedf(_objective_start_distance, 0.001),
		"bot_health": snappedf(
			float(_bot.get("current_health")) if _bot != null and is_instance_valid(_bot) else 0.0,
			0.01,
		),
		"current_action": current_action,
		"executed_action": String(bot_snapshot.get("executed_action", "")),
		"decision_evaluations": int(bot_snapshot.get("decision_evaluations", 0)),
		"plan_site": _plan_site,
		"plan_role": _plan_role,
	}


func step(action_index: int = -1) -> Dictionary:
	if not _setup_ready:
		await get_tree().process_frame
	if _done:
		return _episode_result(_observation_bundle(), 0.0, false, false, {})
	# The env owns freeze/unfreeze so reset/first physics cannot drift.
	set_idle_frozen(false)
	# RoundManager ticks in _process while the server idles between requests;
	# pin it to deterministic simulated time for replayable sequential states.
	_round_manager.set("time_remaining", maxf(0.0, 115.0 - _sim_time))
	var before := _allowed_and_candidates()
	var allowed: Array = before.get("allowed", []) as Array
	var rule_action := String(before.get("rule_action", "hold"))
	var chosen_name := rule_action
	var chosen_index := ACTION_NAMES.find(rule_action)
	var illegal_action := false
	var override_requested := int(action_index) >= 0
	if override_requested:
		var index := int(action_index)
		if index >= 0 and index < ACTION_COUNT and index < allowed.size() and bool(allowed[index]):
			chosen_index = index
			chosen_name = String(ACTION_NAMES[index])
			_bot_brain.call("set_behavior_override", true, chosen_name)
		else:
			illegal_action = true
			_bot_brain.call("set_behavior_override", false)
	else:
		_bot_brain.call("set_behavior_override", false)
	var reward_before_objective := _prev_objective_distance
	var task_before := _task_distance()
	var task_known_before := _task_target_known
	for _frame in range(HIGH_LEVEL_FRAMES):
		await _await_physics_done()
		_sim_time += 1.0 / 60.0
	# Freeze before returning so the next request gap cannot tick physics.
	set_idle_frozen(true)
	_round_manager.set("time_remaining", maxf(0.0, 115.0 - _sim_time))
	var bot_valid := _bot_brain != null and is_instance_valid(_bot_brain)
	var bot_snapshot: Dictionary = (
		_bot_brain.call("get_snapshot") as Dictionary if bot_valid else {}
	)
	var executed_action := String(bot_snapshot.get("executed_action", ""))
	var decision: Dictionary = bot_snapshot.get("decision", {}) as Dictionary
	var objective_distance := _objective_distance()
	var objective_progress := reward_before_objective - objective_distance
	var bot_health := (
		float(_bot.get("current_health")) if _bot != null and is_instance_valid(_bot) else 0.0
	)
	var enemy_valid := _enemy != null and is_instance_valid(_enemy)
	var enemy_health := float(_enemy.get("current_health")) if enemy_valid else 0.0
	var enemy_alive := enemy_valid and not bool(_enemy.get("is_dead"))
	var bot_dead := (not (_bot != null and is_instance_valid(_bot))) or bool(_bot.get("is_dead"))
	var objective_reached := objective_distance <= REACH_RADIUS
	var damage_taken := maxf(0.0, _prev_bot_health - bot_health)
	var damage_dealt := 0.0
	if _enemy_initially_alive and _prev_enemy_health > 0.0:
		damage_dealt = maxf(0.0, _prev_enemy_health - maxf(0.0, enemy_health))
	var enemy_now_dead := _enemy_initially_alive and not enemy_alive
	var enemy_killed_now := enemy_now_dead and not _enemy_kill_seen
	if enemy_now_dead:
		_enemy_kill_seen = true
	_episode_step += 1
	_apply_timed_event_if_due()
	var task_distance_after := _task_distance()
	var task_progress_delta := 0.0
	if _task_type == "save":
		task_progress_delta = 0.0
	elif _task_type == "investigate" and not task_known_before:
		task_progress_delta = 0.0
	else:
		task_progress_delta = task_before - task_distance_after
	if damage_taken > 0.0:
		_intel_seen = true
		_last_intel_step = _episode_step
	var task_reached := false
	var task_success := false
	var terminated := false
	var truncated := false
	var reward_components := {
		"progress": 0.0,
		"step_penalty": 0.0,
		"damage_dealt": 0.0,
		"damage_taken": 0.0,
		"illegal": 0.0,
		"task_bonus": 0.0,
		"kill_bonus": 0.0,
		"death_penalty": 0.0,
		"survival": 0.0,
	}
	if _task_type == "save":
		var save_survived_horizon := (not bot_dead) and _episode_step >= MAX_EPISODE_STEPS
		task_reached = (not bot_dead) and (enemy_now_dead or save_survived_horizon)
		task_success = task_reached
		terminated = bot_dead or enemy_now_dead
		truncated = (not terminated) and _episode_step >= MAX_EPISODE_STEPS
		reward_components["survival"] = snappedf(0.08 if not bot_dead else 0.0, 0.001)
		reward_components["step_penalty"] = -0.02
		reward_components["damage_taken"] = snappedf(-damage_taken * 0.05, 0.0001)
		reward_components["illegal"] = -0.5 if illegal_action else 0.0
		reward_components["task_bonus"] = 5.0 if task_success else 0.0
		reward_components["kill_bonus"] = 2.0 if enemy_killed_now else 0.0
		reward_components["death_penalty"] = -4.0 if bot_dead else 0.0
	else:
		if _task_type == "support":
			task_reached = (
				_support_target != Vector3.ZERO
				and _distance_to(_support_target) <= SUPPORT_REACH_RADIUS
			)
			task_success = task_reached and not bot_dead
			terminated = bot_dead or task_reached
		elif _task_type == "investigate":
			task_reached = (
				_task_target_known
				and _investigate_target != Vector3.ZERO
				and _distance_to(_investigate_target) <= INVESTIGATE_REACH_RADIUS
			)
			task_success = task_reached and not bot_dead
			terminated = bot_dead or task_reached
		else:
			task_reached = objective_reached
			task_success = objective_reached
			terminated = bot_dead or objective_reached
		truncated = (not terminated) and _episode_step >= MAX_EPISODE_STEPS
		reward_components["progress"] = snappedf(task_progress_delta, 0.001)
		reward_components["step_penalty"] = -0.02
		reward_components["damage_dealt"] = snappedf(damage_dealt * 0.01, 0.0001)
		reward_components["damage_taken"] = snappedf(-damage_taken * 0.03, 0.0001)
		reward_components["illegal"] = -0.5 if illegal_action else 0.0
		var success_for_bonus := (
			objective_reached if _task_type == "objective" else task_success
		)
		reward_components["task_bonus"] = 5.0 if success_for_bonus else 0.0
		reward_components["kill_bonus"] = 3.0 if enemy_killed_now else 0.0
		reward_components["death_penalty"] = -4.0 if bot_dead else 0.0
	var reward := 0.0
	for component_key in reward_components:
		reward += float(reward_components[component_key])
	_done = terminated or truncated
	if _last_chosen_action == chosen_name:
		_consecutive_chosen_steps += 1
	else:
		_consecutive_chosen_steps = 1
	_last_chosen_action = chosen_name
	if chosen_name == "hold":
		_consecutive_hold_steps += 1
		_hold_steps_total += 1
	else:
		_consecutive_hold_steps = 0
	_total_chosen_steps += 1
	if _task_type == "save":
		if not bot_dead:
			_last_progress_step = _episode_step
	elif task_progress_delta > 0.01 or task_reached:
		_last_progress_step = _episode_step
	_prev_objective_distance = objective_distance
	_prev_task_distance = task_distance_after
	_prev_bot_health = bot_health
	_prev_enemy_health = enemy_health
	_task_reached = task_reached
	_task_success = task_success
	_bot_brain.call("set_behavior_override", false)
	var observation := _observation_bundle()
	var history_after := _history_features()
	var info := {
		"seed": _seed,
		"scenario": _scenario,
		"map_id": _arena_map,
		"task_mode": _task_mode,
		"task_type": _task_type,
		"task_reached": task_reached,
		"task_success": task_success,
		"terminated": terminated,
		"truncated": truncated,
		"task_target_known": _task_target_known,
		"task_target_distance": snappedf(task_distance_after, 0.001),
		"task_start_distance": snappedf(_task_start_distance, 0.001),
		"task_progress": snappedf(_task_progress_ratio(), 0.001),
		"task_progress_delta": snappedf(task_progress_delta, 0.001),
		"objective_progress": snappedf(objective_progress, 0.001),
		"intel_freshness": float(history_after[6]),
		"history_features": history_after,
		"episode_step": _episode_step,
		"sim_time": snappedf(_sim_time, 0.001),
		"action_index": chosen_index,
		"action_name": chosen_name,
		"rule_action": rule_action,
		"rule_action_index": int(before.get("rule_action_index", ACTION_COUNT - 1)),
		"override_requested": override_requested,
		"override_applied": bool(decision.get("override_applied", false)),
		"override_rejected": bool(decision.get("override_rejected", false)),
		"illegal_action": illegal_action,
		"executed_action": executed_action,
		"executed_state": String(bot_snapshot.get("executed_state", "")),
		"decision_action": String(decision.get("action", "")),
		"decision_switches": int(bot_snapshot.get("decision_switches", 0)),
		"objective_distance": snappedf(objective_distance, 0.001),
		"objective_start_distance": snappedf(_objective_start_distance, 0.001),
		"objective_reached": objective_reached,
		"bot_health": snappedf(bot_health, 0.01),
		"enemy_health": snappedf(enemy_health, 0.01),
		"enemy_alive": enemy_alive,
		"enemy_killed": _enemy_kill_seen,
		"bot_dead": bot_dead,
		"damage_taken": snappedf(damage_taken, 0.01),
		"damage_dealt": snappedf(damage_dealt, 0.01),
		"reward_progress": snappedf(task_progress_delta, 0.001),
		"reward_components": reward_components,
		"plan_site": _plan_site,
		"plan_role": _plan_role,
		"plan_source": "TeamBrain",
		"task_executor": (bot_snapshot.get("execution", {}) as Dictionary).duplicate(true),
		"navigation_nodes": int(bot_snapshot.get("navigation_nodes", 0)),
		"perception_scans": int(bot_snapshot.get("perception_scans", 0)),
		"execution_failures": (bot_snapshot.get("execution_failures", {}) as Dictionary).duplicate(true),
	}
	return _episode_result(observation, reward, terminated, truncated, info)


func _apply_timed_event_if_due() -> void:
	if _timed_event_done or _timed_event_step < 0 or _episode_step < _timed_event_step:
		return
	_timed_event_done = true
	if _bot_brain == null or not is_instance_valid(_bot_brain):
		return
	_intel_seen = true
	_last_intel_step = _episode_step
	match _timed_event_type:
		"report":
			_bot_brain.call("notify_teammate_report", _timed_event_position, "CT")
			_report_seeded = true
		"damage":
			_bot_brain.call(
				"notify_damage", _timed_event_position, "CT", _timed_event_position
			)
	if _task_type == "investigate":
		_investigate_target = _timed_event_position
		_task_target_known = true
		_task_start_distance = maxf(_task_distance(), 0.01)
		_prev_task_distance = _task_distance()
		_last_progress_step = _episode_step


func _array3(value: Vector3) -> Array:
	return [
		snappedf(value.x, 0.001),
		snappedf(value.y, 0.001),
		snappedf(value.z, 0.001),
	]


func _episode_result(
	observation: Dictionary, reward: float, terminated: bool, truncated: bool, info: Dictionary
) -> Dictionary:
	return {
		"observation": observation,
		"reward": snappedf(reward, 0.0001),
		"terminated": terminated,
		"truncated": truncated,
		"info": info,
	}


func snapshot() -> Dictionary:
	if not _setup_ready:
		return {}
	var bot_valid := _bot != null and is_instance_valid(_bot)
	var enemy_valid := _enemy != null and is_instance_valid(_enemy)
	var bot_pos := Vector3.ZERO
	if bot_valid:
		bot_pos = _bot.global_position
	var enemy_pos := Vector3.ZERO
	if enemy_valid:
		enemy_pos = _enemy.global_position
	return {
		"seed": _seed,
		"map_id": _arena_map,
		"episode_step": _episode_step,
		"sim_time": _sim_time,
		"objective_target": [_objective_target.x, _objective_target.y, _objective_target.z],
		"bot_position": [bot_pos.x, bot_pos.y, bot_pos.z],
		"enemy_position": [enemy_pos.x, enemy_pos.y, enemy_pos.z],
		"bot_health": float(_bot.get("current_health")) if bot_valid else 0.0,
		"enemy_health": float(_enemy.get("current_health")) if enemy_valid else 0.0,
		"bot_dead": (not bot_valid) or bool(_bot.get("is_dead")),
		"enemy_dead": (not enemy_valid) or bool(_enemy.get("is_dead")),
		"objective_distance": snappedf(_objective_distance(), 0.001),
		"task_mode": _task_mode,
		"task_type": _task_type,
		"task_target_known": _task_target_known,
		"task_target_distance": snappedf(_task_distance(), 0.001),
		"task_progress": snappedf(_task_progress_ratio(), 0.001),
		"task_reached": _task_reached,
		"task_success": _task_success,
		"history_features": _history_features(),
		"intel_freshness": float(_history_features()[6]),
		"plan_site": _plan_site,
		"plan_role": _plan_role,
		"plan_source": "TeamBrain",
	}
