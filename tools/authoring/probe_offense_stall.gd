extends SceneTree
## R59-C offense-stall probe: why does the T side fail to plant on a map?
##
## Runs one round with the team plan on and samples the carrier every second:
## distance to its objective, state machine state, blocked/unreachable flags and
## the round clock. It does not change any rule.
##
## Usage:
##   godot --headless --fixed-fps 60 --path <repo> \
##     --script tools/authoring/probe_offense_stall.gd -- <out.json> <level-id> <seed>

var _main: Node3D
var _sandbox: Node
var _round_manager: Node
var _game: Node
var _samples: Array = []


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() < 3:
		push_error("usage: <out.json> <level-id> <seed>")
		quit(1)
		return
	var output: String = args[0]
	var level_id: String = args[1]
	var seed: int = int(args[2])
	Engine.physics_ticks_per_second = 60
	_game = root.get_node("GameState")
	_game.set("match_serial", seed - 1)
	_game.set("team_brain_enabled", true)
	_game.set("team_brain_t_enabled", true)
	_game.set("team_brain_ct_enabled", false)

	_main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(_main)
	current_scene = _main
	for _i in range(5):
		await physics_frame
	var option := {
		"id": level_id, "name": level_id, "preview": "",
		"description": "R59-C offense stall", "recommended_use": "stall diagnosis",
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
	await _advance(30)

	var frame := 0
	while frame < 140 * 60:
		await physics_frame
		frame += 1
		if frame % 60 == 0:
			var carrier := _carrier()
			if carrier == null:
				continue
			var brain: Node = carrier.get_node("TacticalBotBrain")
			var target: Vector3 = brain.get("objective_target")
			var path: Array = brain.get("_navigation_path")
			_samples.append({
				"frame": frame,
				"clock": snappedf(float(_round_manager.get("time_remaining")), 0.1),
				"distance": snappedf(carrier.global_position.distance_to(target), 0.01) if target.is_finite() else -1.0,
				"state": int(brain.get("state")),
				"site": String(brain.get("plant_site_label")),
				"blocked_s": snappedf(float(brain.get("_route_blocked_seconds")), 0.01),
				"unreachable": bool(brain.get("_navigation_unreachable")),
				"path": path.size(),
				"carrier_alive": not bool(carrier.get("is_dead")),
				"round_state": String(_round_manager.call("get_state_name")),
			})
		if String(_round_manager.call("get_state_name")) == "Round End":
			break

	var report := {
		"schema": 1,
		"kind": "offense_stall",
		"level": level_id,
		"seed": seed,
		"round_state": String(_round_manager.call("get_state_name")),
		"winner": String(_round_manager.get("round_winner")),
		"reason": String(_round_manager.get("round_reason")),
		"bomb_site": String(_round_manager.get("bomb_site")),
		"samples": _samples,
	}
	var file := FileAccess.open(output, FileAccess.WRITE)
	if file == null:
		push_error("cannot write " + output)
		quit(1)
		return
	file.store_string(JSON.stringify(report, "\t"))
	file.close()
	print(
		"OFFENSE_STALL_OK level=", level_id, " state=", report["round_state"],
		" winner=", report["winner"], " reason=", report["reason"],
		" samples=", _samples.size()
	)
	quit(0)


func _advance(frames: int) -> void:
	for _i in range(frames):
		await physics_frame


func _carrier() -> CharacterBody3D:
	for child in _sandbox.get_children():
		if not child is CharacterBody3D or bool(child.get("is_dead")):
			continue
		if String(child.get("team")) != "T":
			continue
		var brain: Node = child.get_node_or_null("TacticalBotBrain")
		if brain != null and bool(brain.get("bomb_carrier")):
			return child as CharacterBody3D
	return null
