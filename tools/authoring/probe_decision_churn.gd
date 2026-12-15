extends SceneTree
## P0 close-out diagnostic: why does the combined arm churn?
##
## Boots a real match with TeamBrain + BotDecision on and records, per round:
##   * every decision switch (from/to, interval, reason, task key, executor and
##     navigation state, health/ammo, distance to objective)
##   * every new executor failure (reason, task key, attempts, nav state)
##   * per-bot switch interval stats and failure counts
##
## Usage:
##   godot --headless --fixed-fps 60 --path <repo> \
##     --script tools/authoring/probe_decision_churn.gd -- \
##     <out.json> <level-id> <seed> <rounds>

const MAX_WALL_SECONDS := 900

var _main: Node3D
var _game: Node
var _round_manager: Node
var _rounds: Array = []
var _events: Array = []
var _current: Dictionary = {}
var _last_action: Dictionary = {}
var _last_switch_at: Dictionary = {}
var _last_failures: Dictionary = {}
var _last_plan_stale: Dictionary = {}
var _round_events: Array = []
var _frame := 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() < 4:
		push_error("usage: <out.json> <level-id> <seed> <rounds>")
		quit(1)
		return
	var output: String = args[0]
	var level_id: String = args[1]
	var seed: int = int(args[2])
	var max_rounds: int = maxi(1, int(args[3]))
	var started := Time.get_ticks_msec()
	Engine.physics_ticks_per_second = 60
	_game = root.get_node("GameState")
	_game.set("match_serial", seed - 1)
	_game.set("team_brain_enabled", true)
	_game.set("team_brain_t_enabled", true)
	_game.set("team_brain_ct_enabled", true)
	_game.set("bot_decision_enabled", true)

	_main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(_main)
	current_scene = _main
	for _i in range(5):
		await physics_frame

	var option := {
		"id": level_id, "name": level_id, "preview": "",
		"description": "P0 decision churn probe", "recommended_use": "shared intel",
	}
	var options: Array = _main.get("level_options")
	options.append(option)
	_main.set("selected_level_index", options.size() - 1)
	_main.get_node("StartMenu").call("set_map_options", options, options.size() - 1)
	_main.call("_on_team_selected", "CT")
	await _main.call("_on_start_pressed")
	var deadline := Time.get_ticks_msec() + 180000
	while not _game.match_active and Time.get_ticks_msec() < deadline:
		await process_frame
	if not _game.match_active:
		push_error("match did not start")
		quit(1)
		return
	_round_manager = root.get_node("RoundManager")
	_round_manager.connect("round_ended", _on_round_ended)
	_begin_round()
	await _advance(10)

	var last_serial := int(_round_manager.get("round_serial"))
	while _rounds.size() < max_rounds:
		await physics_frame
		_frame += 1
		if Time.get_ticks_msec() - started > MAX_WALL_SECONDS * 1000:
			break
		if not _game.match_active:
			break
		_observe()
		var serial := int(_round_manager.get("round_serial"))
		if serial != last_serial:
			last_serial = serial
			_begin_round()

	var report := {
		"schema": 1,
		"kind": "decision_churn",
		"level": level_id,
		"seed": seed,
		"rounds_requested": max_rounds,
		"rounds": _rounds,
		"events": _events,
	}
	var file := FileAccess.open(output, FileAccess.WRITE)
	if file == null:
		push_error("cannot write " + output)
		quit(1)
		return
	file.store_string(JSON.stringify(report, "\t"))
	file.close()
	print("DECISION_CHURN_OK rounds=", _rounds.size(), " events=", _events.size())
	quit(0)


func _advance(frames: int) -> void:
	for _i in range(frames):
		await physics_frame


func _begin_round() -> void:
	_round_events = []
	_last_action.clear()
	_last_switch_at.clear()
	_last_failures.clear()
	_last_plan_stale.clear()
	_current = {
		"serial": int(_round_manager.get("round_serial")),
		"bots": {},
		"switches": 0,
		"failure_events": 0,
	}


func _observe() -> void:
	if _current.is_empty():
		return
	var now := float(_round_manager.get("time_remaining"))
	for node in get_nodes_in_group("combat_actors"):
		if bool(node.get("is_dead")):
			continue
		var brain := node.get_node_or_null("TacticalBotBrain")
		if brain == null or not bool(brain.get("enabled")):
			continue
		var bot_id := node.get_instance_id()
		var bot_name := String(node.get("display_name"))
		var action := String(brain.get("_decision_action"))
		var serial := int(_current.get("serial", 0))
		var key := str(bot_id)
		var executor = brain.get("_executor")
		if _last_action.has(bot_id) and String(_last_action[bot_id]) != action:
			_record_switch(serial, now, bot_id, bot_name, String(_last_action[bot_id]), action, brain, executor, node)
		_last_action[bot_id] = action
		var failures: Dictionary = (brain.get("_execution_failures") as Dictionary).duplicate(true)
		var previous: Dictionary = _last_failures.get(bot_id, {}) as Dictionary
		for reason in failures.keys():
			var count := int(failures.get(reason, 0))
			if count > int(previous.get(reason, 0)):
				_record_failure(serial, now, bot_id, bot_name, String(reason), brain, executor, node)
		_last_failures[bot_id] = failures
		var stale_count := int(brain.get("_plan_stale_count"))
		if stale_count > int(_last_plan_stale.get(bot_id, 0)):
			_record_plan_stale(serial, now, bot_id, bot_name, brain, executor, node)
		_last_plan_stale[bot_id] = stale_count
		if not (_current["bots"] as Dictionary).has(key):
			(_current["bots"] as Dictionary)[key] = {
				"name": bot_name,
				"switches": 0,
				"intervals": [],
				"last_action": action,
				"economy": String(brain.get("economy_mode")),
				"team_money": int(brain.get("team_money")),
				"weapon": String(brain.get("_current_weapon_id")),
			}
		((_current["bots"] as Dictionary)[key] as Dictionary)["last_action"] = action


func _record_switch(
	serial: int,
	now: float,
	bot_id: int,
	bot_name: String,
	from_action: String,
	to_action: String,
	brain: Node,
	executor: Object,
	node: Node
) -> void:
	var elapsed := float(_last_switch_at.get(bot_id, 0.0))
	var interval := elapsed - now if elapsed > 0.0 else -1.0
	_last_switch_at[bot_id] = now
	var last_decision: Dictionary = brain.get("_last_decision")
	var event := {
		"round": serial,
		"time_left": snappedf(now, 0.1),
		"bot": bot_name,
		"from": from_action,
		"to": to_action,
		"interval": snappedf(interval, 0.01) if interval >= 0.0 else -1.0,
		"reason": String(last_decision.get("reason", "")),
		"task_key": String(executor.get("task_key")) if executor != null else "",
		"exec_action": String(executor.get("action")) if executor != null else "",
		"exec_status": String(executor.get("status")) if executor != null else "",
		"exec_failure": String(executor.get("failure_reason")) if executor != null else "",
		"avoid_key": String(brain.get("_decision_avoid_key")),
		"avoid_seconds": snappedf(float(brain.get("_decision_avoid_seconds")), 0.1),
		"nav_unreachable": bool((brain.get("_navigation_state") as Object).get("unreachable")),
		"nav_blocked": bool((brain.get("_navigation_state") as Object).call("is_blocked")),
		"blocked_total": snappedf(float((brain.get("_navigation_state") as Object).get("blocked_total_seconds")), 0.1),
		"path_nodes": (brain.get("_navigation_path") as Array).size(),
		"health": int(node.get("current_health")),
		"ammo": int(brain.get("ammo_in_mag")),
		"objective_role": String(brain.get("objective_role")),
		"objective_target": _flat(brain.get("objective_target")),
	}
	_round_events.append(event)
	_events.append(event)
	_current["switches"] = int(_current.get("switches", 0)) + 1
	var bot: Dictionary = (_current["bots"] as Dictionary).get(str(bot_id), {})
	if not bot.is_empty():
		bot["switches"] = int(bot.get("switches", 0)) + 1
		if interval >= 0.0:
			(bot["intervals"] as Array).append(snappedf(interval, 0.01))


func _record_plan_stale(
	serial: int,
	now: float,
	bot_id: int,
	bot_name: String,
	brain: Node,
	executor: Object,
	node: Node
) -> void:
	var event := {
		"round": serial,
		"time_left": snappedf(now, 0.1),
		"bot": bot_name,
		"type": "plan_stale",
		"reason": "plan_stale",
		"task_key": String(executor.get("task_key")) if executor != null else "",
		"exec_action": String(executor.get("action")) if executor != null else "",
		"attempts": int(executor.get("attempts")) if executor != null else 0,
		"nav_unreachable": bool((brain.get("_navigation_state") as Object).get("unreachable")),
		"nav_blocked": bool((brain.get("_navigation_state") as Object).call("is_blocked")),
		"path_nodes": (brain.get("_navigation_path") as Array).size(),
		"objective_target": _flat(brain.get("objective_target")),
		"distance": snappedf(
			(node as CharacterBody3D).global_position.distance_to(brain.get("objective_target")), 0.1
		),
	}
	_round_events.append(event)
	_events.append(event)


func _record_failure(
	serial: int,
	now: float,
	bot_id: int,
	bot_name: String,
	reason: String,
	brain: Node,
	executor: Object,
	node: Node
) -> void:
	var result: Dictionary = brain.get("_last_execution_result")
	var nav_model = brain.get("_navigation")
	var body := node as CharacterBody3D
	var start_index := int(nav_model.nearest_index(body.global_position))
	var objective: Vector3 = brain.get("objective_target")
	var goal_index := -1
	var replay_path := 0
	var danger: Array[Dictionary] = []
	for danger_variant in (brain.get("_perception").get("danger_events") as Array):
		danger.append(danger_variant as Dictionary)
	if objective.is_finite():
		goal_index = int(nav_model.nearest_index(objective))
		replay_path = (nav_model.find_path(start_index, goal_index, danger) as Array).size()
	var event := {
		"round": serial,
		"time_left": snappedf(now, 0.1),
		"bot": bot_name,
		"type": "failure",
		"result_action": String(result.get("action", "")),
		"result_key": String(result.get("task_key", "")),
		"result_attempts": int(result.get("attempts", 0)),
		"unreachable_reason": String((brain.get("_navigation_state") as Object).get("last_unreachable_reason")),
		"start_index": start_index,
		"goal_index": goal_index,
		"uniform_search": nav_model.get("_uniform_search") != null,
		"danger_count": danger.size(),
		"replay_path": replay_path,
		"actor_pos": [snappedf(body.global_position.x, 0.1), snappedf(body.global_position.y, 0.1), snappedf(body.global_position.z, 0.1)],
		"start_blocked": nav_model.call("is_point_blocked", start_index),
		"goal_blocked": nav_model.call("is_point_blocked", goal_index),
		"nav_points": (nav_model.get("points") as Array).size(),
		"nav_link_count": int(nav_model.get("link_count")),
		"uniform_eligible": bool(nav_model.get("_uniform_eligible")),
		"blocked_point_count": (nav_model.get("_blocked_points") as Dictionary).size(),
		"start_links": (nav_model.call("links_at", start_index) as Array).size(),
		"start_conn": (nav_model.get("_uniform_search") as AStar3D).get_point_connections(start_index).size() if nav_model.get("_uniform_search") != null else -1,
		"reason": reason,
		"task_key": String(executor.get("task_key")) if executor != null else "",
		"exec_action": String(executor.get("action")) if executor != null else "",
		"attempts": int(executor.get("attempts")) if executor != null else 0,
		"nav_unreachable": bool((brain.get("_navigation_state") as Object).get("unreachable")),
		"nav_blocked": bool((brain.get("_navigation_state") as Object).call("is_blocked")),
		"blocked_total": snappedf(float((brain.get("_navigation_state") as Object).get("blocked_total_seconds")), 0.1),
		"path_nodes": (brain.get("_navigation_path") as Array).size(),
		"economy": String(brain.get("economy_mode")),
		"objective_target": _flat(brain.get("objective_target")),
		"distance": snappedf(
			(node as CharacterBody3D).global_position.distance_to(brain.get("objective_target")), 0.1
		),
	}
	_round_events.append(event)
	_events.append(event)
	_current["failure_events"] = int(_current.get("failure_events", 0)) + 1



func _flat(value: Variant) -> Array:
	if value is Vector3 and (value as Vector3).is_finite():
		var point := value as Vector3
		return [snappedf(point.x, 0.1), snappedf(point.z, 0.1)]
	return []


func _on_round_ended(winner: String, reason: String) -> void:
	if _current.is_empty():
		return
	_current["winner"] = winner
	_current["reason"] = reason
	_current["planted"] = String(_round_manager.call("get_state_name")) == "Bomb Planted"
	_current["events"] = _round_events
	_rounds.append(_current.duplicate(true))
	_current = {}
