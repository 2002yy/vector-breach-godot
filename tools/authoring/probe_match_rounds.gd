extends SceneTree
## R59-C multi-round probe with independent T/CT team-brain switches.
##
## Runs a real match with an idle human on CT and records every round: winner,
## reason, plant site, plan versions/reasons, support tasks and defuse state.
## It stops after N rounds instead of playing a full regulation match, so the
## A/B/C/D arms stay affordable.
##
## Usage:
##   godot --headless --fixed-fps 60 --path <repo> \
##     --script tools/authoring/probe_match_rounds.gd -- \
##     <out.json> <level-id> <t_on|t_off> <ct_on|ct_off> <seed> <rounds> [decision_on]

const MAX_WALL_SECONDS := 900

var _main: Node3D
var _sandbox: Node
var _round_manager: Node
var _game: Node
var _rounds: Array = []
var _plan_events: Array = []
var _current: Dictionary = {}
var _started := 0
var _last_reason := ""


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() < 6:
		push_error("usage: <out.json> <level-id> <t_on|t_off> <ct_on|ct_off> <seed> <rounds>")
		quit(1)
		return
	var output: String = args[0]
	var level_id: String = args[1]
	var t_on: bool = args[2] == "t_on"
	var ct_on: bool = args[3] == "ct_on"
	var seed: int = int(args[4])
	var max_rounds: int = maxi(1, int(args[5]))
	var decision_on: bool = args.size() > 6 and args[6] == "decision_on"
	Engine.physics_ticks_per_second = 60
	_started = Time.get_ticks_msec()
	_game = root.get_node("GameState")
	_game.set("match_serial", seed - 1)
	_game.set("team_brain_enabled", t_on or ct_on)
	_game.set("team_brain_t_enabled", t_on)
	_game.set("team_brain_ct_enabled", ct_on)
	_game.set("bot_decision_enabled", decision_on)

	_main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(_main)
	current_scene = _main
	for _i in range(5):
		await physics_frame

	var option := {
		"id": level_id, "name": level_id, "preview": "",
		"description": "R59-C multi-round probe", "recommended_use": "arm comparison",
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
	_sandbox = _main.get_node("CombatSandbox")
	_round_manager = root.get_node("RoundManager")
	_round_manager.connect("round_ended", _on_round_ended)
	_begin_round_record()
	await _advance(10)

	var last_serial := int(_round_manager.get("round_serial"))
	var frame := 0
	while _rounds.size() < max_rounds:
		await physics_frame
		frame += 1
		if Time.get_ticks_msec() - _started > MAX_WALL_SECONDS * 1000:
			break
		if not _game.match_active:
			break
		if frame % 30 == 0:
			_sample_plan()
		var serial := int(_round_manager.get("round_serial"))
		if serial != last_serial:
			last_serial = serial
			_begin_round_record()

	var report := {
		"schema": 1,
		"kind": "match_rounds",
		"level": level_id,
		"t_on": t_on,
		"ct_on": ct_on,
		"seed": seed,
		"rounds_requested": max_rounds,
		"rounds": _rounds,
		"plan_events": _plan_events,
		"final_phase": String(_game.get("match_phase")),
	}
	var file := FileAccess.open(output, FileAccess.WRITE)
	if file == null:
		push_error("cannot write " + output)
		quit(1)
		return
	file.store_string(JSON.stringify(report, "\t"))
	file.close()
	print(
		"MATCH_ROUNDS_OK t_on=", t_on, " ct_on=", ct_on,
		" rounds=", _rounds.size(), " events=", _plan_events.size(),
		" decision_on=", decision_on
	)
	quit(0)


func _advance(frames: int) -> void:
	for _i in range(frames):
		await physics_frame


func _begin_round_record() -> void:
	_current = {
		"serial": int(_round_manager.get("round_serial")),
		"plant_site": "",
		"plan_versions": [],
		"support_tasks": 0,
		"defuse_seen": false,
		"planted": false,
	}
	_last_reason = ""


func _sample_plan() -> void:
	if _current.is_empty():
		return
	var snapshot: Dictionary = (_game.get("team_plan_snapshot") as Dictionary).duplicate(true)
	var version := int(snapshot.get("version", 0))
	var reason := String(snapshot.get("reason", ""))
	if version > 0 and not (_current["plan_versions"] as Array).has(version):
		(_current["plan_versions"] as Array).append(version)
		_plan_events.append({
			"round": int(_current["serial"]),
			"version": version,
			"reason": reason,
			"team": String(snapshot.get("team", "")),
		})
	if reason != _last_reason:
		if reason == "support_fight":
			_current["support_tasks"] = int(_current["support_tasks"]) + 1
		_last_reason = reason
	if String(_round_manager.call("get_state_name")) == "Bomb Planted":
		_current["planted"] = true
		_current["plant_site"] = String(_round_manager.get("bomb_site"))
	if String(_round_manager.get("interaction_type")) == "defuse":
		_current["defuse_seen"] = true


func _on_round_ended(winner: String, reason: String) -> void:
	if _current.is_empty():
		return
	_sample_plan()
	var switches := 0
	var actions := {}
	var behavior := 0
	var executed := {}
	var failures := {}
	var plan_stale := 0
	var successes := 0
	var interruptions := 0
	var resumes := 0
	for node in get_nodes_in_group("combat_actors"):
		var brain := node.get_node_or_null("TacticalBotBrain")
		if brain == null:
			continue
		switches += int(brain.get("_decision_switches"))
		var action := String(brain.get("_decision_action"))
		if not action.is_empty():
			actions[action] = int(actions.get(action, 0)) + 1
		behavior += int(brain.get("_behavior_switches"))
		var done := String(brain.get("_executed_action"))
		if not done.is_empty():
			executed[done] = int(executed.get(done, 0)) + 1
		successes += int(brain.get("_execution_successes"))
		plan_stale += int(brain.get("_plan_stale_count"))
		var executor = brain.get("_executor")
		if executor != null:
			interruptions += int(executor.get("interruptions"))
			resumes += int(executor.get("resumes"))
		var reasons: Dictionary = brain.get("_execution_failures")
		for key in reasons.keys():
			failures[key] = int(failures.get(key, 0)) + int(reasons[key])
	_current["decision_switches"] = switches
	_current["decision_actions"] = actions
	_current["behavior_switches"] = behavior
	_current["executed_actions"] = executed
	_current["execution_failures"] = failures
	_current["plan_stale"] = plan_stale
	_current["execution_successes"] = successes
	_current["interruptions"] = interruptions
	_current["resumes"] = resumes
	_current["winner"] = winner
	_current["reason"] = reason
	_current["time_left"] = snappedf(float(_round_manager.get("time_remaining")), 0.1)
	_current["bomb_site"] = String(_round_manager.get("bomb_site"))
	_rounds.append(_current.duplicate(true))
	_current = {}
