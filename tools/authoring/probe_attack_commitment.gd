extends SceneTree
## R61-A diagnostic probe: trace the C4 carrier's decisions near the objective.
##
## Boots a real match with TeamBrain + per-bot decisions on and records, at a low
## rate, what the T-side carrier is doing: position relative to the objective,
## personal action/state, the decision reason, executor status/failure, ammo and
## health. A plant attempt or an interruption while close to the site is what
## this run is looking for.
##
## Usage:
##   godot --headless --fixed-fps 60 --path <repo> \
##     --script tools/authoring/probe_attack_commitment.gd -- \
##     <out.json> <level-id> <seed> <rounds>

const MAX_WALL_SECONDS := 900
const SAMPLE_FRAMES := 15

var _main: Node3D
var _sandbox: Node
var _round_manager: Node
var _game: Node
var _rounds: Array = []
var _current: Dictionary = {}
var _last_signature := ""
var _frame := 0
var _last_carrier_id := 0
var _last_carrier_position := Vector3.ZERO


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
		"description": "R61-A attack commitment probe", "recommended_use": "shared intel",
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
	root.get_node("CombatEvents").connect("death_reported", _on_death)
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
		if _frame % SAMPLE_FRAMES == 0:
			_sample_carrier()
		var serial := int(_round_manager.get("round_serial"))
		if serial != last_serial:
			last_serial = serial
			_begin_round()

	var report := {
		"schema": 1,
		"kind": "attack_commitment",
		"level": level_id,
		"seed": seed,
		"rounds_requested": max_rounds,
		"rounds": _rounds,
		"final_phase": String(_game.get("match_phase")),
	}
	var file := FileAccess.open(output, FileAccess.WRITE)
	if file == null:
		push_error("cannot write " + output)
		quit(1)
		return
	file.store_string(JSON.stringify(report, "\t"))
	file.close()
	print("ATTACK_COMMITMENT_OK rounds=", _rounds.size(), " seed=", seed)
	quit(0)


func _advance(frames: int) -> void:
	for _i in range(frames):
		await physics_frame


func _begin_round() -> void:
	_current = {
		"serial": int(_round_manager.get("round_serial")),
		"samples": [],
		"near_site_interruptions": 0,
		"plant_attempts": 0,
		"planted": false,
		"plant_site": "",
		"deaths": [],
	}
	_last_signature = ""
	_last_carrier_id = 0


func _sample_carrier() -> void:
	if _current.is_empty():
		return
	var carrier: Node = null
	for node in get_nodes_in_group("combat_actors"):
		if String(node.get("team")) != "T" or bool(node.get("is_dead")):
			continue
		var brain := node.get_node_or_null("TacticalBotBrain")
		if brain != null and bool(brain.get("bomb_carrier")):
			carrier = node
			break
	if carrier == null:
		return
	var brain := carrier.get_node("TacticalBotBrain")
	var body := carrier as CharacterBody3D
	var position: Vector3 = body.global_position
	_last_carrier_id = carrier.get_instance_id()
	_last_carrier_position = position
	var objective: Vector3 = brain.get("objective_target")
	var distance: float = position.distance_to(objective) if objective.is_finite() else INF
	var perception = brain.get("_perception")
	var visible_target: Node = brain.get("_target")
	var target_distance := INF
	if visible_target != null and is_instance_valid(visible_target):
		target_distance = position.distance_to((visible_target as Node3D).global_position)
	var action := String(brain.get("_decision_action"))
	var state := String(brain.get("_executed_state"))
	var role := String(brain.get("team_order_role"))
	var executor = brain.get("_executor")
	var executor_status := String(executor.status) if executor != null else ""
	var failure := String(executor.failure_reason) if executor != null else ""
	var signature := "%s|%s|%s|%s|%s|%s" % [
		action, state, role, executor_status, failure, str(bool(perception.visible))
	]
	var near: bool = distance <= 12.0
	if near and signature != _last_signature and action not in ["objective", "engage", "support"]:
		_current["near_site_interruptions"] = int(_current["near_site_interruptions"]) + 1
	if _current["samples"].size() < 400 and (signature != _last_signature or _frame % 60 == 0):
		_last_signature = signature
		var last_decision: Dictionary = brain.get("_last_decision")
		var rows: Array = []
		for row_variant in (last_decision.get("candidates", []) as Array):
			var row := row_variant as Dictionary
			if not bool(row.get("allowed", false)):
				continue
			rows.append([String(row.get("action", "")), snappedf(float(row.get("score", 0.0)), 0.1)])
		(_current["samples"] as Array).append({
			"time_left": snappedf(float(_round_manager.get("time_remaining")), 0.1),
			"pos": [snappedf(position.x, 0.1), snappedf(position.y, 0.1), snappedf(position.z, 0.1)],
			"objective": [snappedf(objective.x, 0.1), snappedf(objective.y, 0.1), snappedf(objective.z, 0.1)] if objective.is_finite() else [],
			"path_index": int(brain.get("_navigation_path_index")),
			"path_nodes": (brain.get("_navigation_path") as Array).size(),
			"nav_blocked": bool((brain.get("_navigation_state") as Object).call("is_blocked")),
			"unreachable": bool(brain.get("_navigation_state").get("unreachable")),
			"dist": snappedf(distance, 0.1),
			"visible": bool(perception.visible),
			"target_dist": snappedf(target_distance, 0.1) if is_finite(target_distance) else -1.0,
			"action": action,
			"executed": String(brain.get("_executed_action")),
			"state": state,
			"role": role,
			"order": String(brain.get("team_order_site")),
			"reason": String(brain.get("tactical_reason")),
			"decision_reason": String(last_decision.get("reason", "")),
			"executor": executor_status,
			"failure": failure,
			"ammo": int(brain.get("ammo_in_mag")),
			"health": int(carrier.get("current_health")),
			"candidates": rows,
		})
	if String(_round_manager.get("interaction_type")) == "plant":
		_current["plant_attempts"] = int(_current["plant_attempts"]) + 1
	if String(_round_manager.call("get_state_name")) == "Bomb Planted":
		_current["planted"] = true
		_current["plant_site"] = String(_round_manager.get("bomb_site"))


func _on_death(event: Dictionary) -> void:
	if _current.is_empty() or String(event.get("victim_team", "")) != "T":
		return
	var killer_position: Array = []
	var killer_distance := -1.0
	var killer_id := int(event.get("killer_id", 0))
	if killer_id != 0:
		var killer := instance_from_id(killer_id) as Node3D
		if killer != null:
			killer_position = [snappedf(killer.global_position.x, 0.1), snappedf(killer.global_position.z, 0.1)]
			killer_distance = snappedf(
				_last_carrier_position.distance_to(killer.global_position), 0.1
			)
	(_current["deaths"] as Array).append({
		"time_left": snappedf(float(_round_manager.get("time_remaining")), 0.1),
		"victim_id": int(event.get("victim_id", 0)),
		"carrier": int(event.get("victim_id", 0)) == _last_carrier_id,
		"killer_team": String(event.get("killer_team", "")),
		"weapon": String(event.get("weapon_id", "")),
		"headshot": bool(event.get("headshot", false)),
		"penetrated": bool(event.get("penetrated", false)),
		"killer_pos": killer_position,
		"distance": killer_distance,
	})


func _on_round_ended(winner: String, reason: String) -> void:
	if _current.is_empty():
		return
	_sample_carrier()
	_current["winner"] = winner
	_current["reason"] = reason
	(_current["samples"] as Array).append({
		"time_left": snappedf(float(_round_manager.get("time_remaining")), 0.1),
		"event": "round_end",
		"winner": winner,
		"reason": reason,
	})
	_rounds.append(_current.duplicate(true))
	_current = {}
