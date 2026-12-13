extends SceneTree
## R58 retake reproduction probe.
##
## Rebuilds the *actual* post-plant situation recorded in the R57 full-match
## traces (bomb position, surviving CT positions, surviving T positions) on the
## real map, reusing the match's own actors so their navigation graph, roles and
## brain configuration stay exactly as the game builds them.
##
## Arms:
##   solo          -> the same CT positions, T players removed
##   with_enemies  -> the historical survivors including the T players
## A failure in `solo` means the approach itself is broken; a success in `solo`
## and failure with enemies means the gate is combat.
##
## Usage:
##   godot --headless --path <repo> --script tools/authoring/probe_retake.gd \
##     -- <output.json> <level-id> <arm> <bomb> <ct1> [<ct2>...] --t <t1> [<t2>...]

const FRAMES := 40 * 60

var _main: Node3D
var _samples: Array = []
var _c4: Node3D


func _initialize() -> void:
	_run.call_deferred()


func _vec(args: Array, index: int) -> Vector3:
	return Vector3(float(args[index]), float(args[index + 1]), float(args[index + 2]))


func _triples(args: Array) -> Array:
	var out: Array = []
	for i in range(0, args.size() - 2, 3):
		out.append(_vec(args, i))
	return out


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	var output: String = args[0]
	var level_id: String = args[1]
	var arm: String = args[2]
	var split := args.find("--t")
	var ct_args: Array = args.slice(3, split) if split >= 0 else args.slice(3)
	var t_args: Array = args.slice(split + 1) if split >= 0 else []
	var ct_targets := _triples(ct_args)
	var t_targets := _triples(t_args)
	if ct_targets.is_empty():
		push_error("need at least one CT position")
		quit(1)
		return
	var bomb: Vector3 = ct_targets[0]
	var ct_positions: Array = ct_targets.slice(1)

	Engine.physics_ticks_per_second = 60
	_main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(_main)
	current_scene = _main
	for _i in range(5):
		await physics_frame

	var game := root.get_node("GameState")
	var option := {
		"id": level_id, "name": level_id, "preview": "",
		"description": "R58 retake reproduction", "recommended_use": "retake probe",
	}
	var options: Array = _main.get("level_options")
	options.append(option)
	_main.set("selected_level_index", options.size() - 1)
	_main.get_node("StartMenu").call("set_map_options", options, options.size() - 1)
	_main.call("_on_team_selected", "CT")
	await _main.call("_on_start_pressed")
	var deadline := Time.get_ticks_msec() + 180000
	while not game.match_active and Time.get_ticks_msec() < deadline:
		await process_frame
	if not game.match_active:
		push_error("match did not start")
		quit(1)
		return

	var sandbox: Node = _main.get_node("CombatSandbox")
	var ct_actors: Array = []
	var t_actors: Array = []
	for child in sandbox.get_children():
		if not child is CharacterBody3D or not child.has_node("TacticalBotBrain"):
			continue
		if String(child.get("team")) == "CT":
			ct_actors.append(child)
		elif String(child.get("team")) == "T":
			t_actors.append(child)

	# The live local player is not part of the reconstructed survivor roster: it
	# would be an extra CT for Main._check_team_elimination and a target for
	# TacticalBotBrain._find_local_target, both of which would change the arm.
	var player := _main.get_node_or_null("Player") as CharacterBody3D
	if player != null:
		player.set("is_dead", true)
		player.set_physics_process(false)
		player.set_process(false)
		player.set_process_input(false)
		player.hide()

	# Trim to the historical survivor count, then move them to the recorded spots.
	while ct_actors.size() > ct_positions.size():
		var extra: Node = ct_actors.pop_back()
		extra.queue_free()
	for index in range(ct_actors.size()):
		var actor: CharacterBody3D = ct_actors[index]
		actor.global_position = ct_positions[index]
		actor.velocity = Vector3.ZERO
	if arm == "solo":
		for actor in t_actors:
			(actor as Node).queue_free()
		t_actors = []
	else:
		while t_actors.size() > t_targets.size():
			var extra: Node = t_actors.pop_back()
			extra.queue_free()
		for index in range(t_actors.size()):
			var actor: CharacterBody3D = t_actors[index]
			actor.global_position = t_targets[index]
			actor.velocity = Vector3.ZERO
	await physics_frame

	_c4 = _main.get_node("C4Device") as Node3D
	var round_manager := root.get_node("RoundManager")
	round_manager.call("set_live")
	round_manager.set("bomb_carried", true)
	round_manager.call("plant_bomb", "A")
	_c4.call("plant_at", bomb, "A")
	for actor in ct_actors:
		var brain: Node = actor.get_node("TacticalBotBrain")
		brain.call("set_c4_device", _c4)
		brain.call("configure_objective", "defend_site", bomb, "A", false)
	for actor in t_actors:
		actor.get_node("TacticalBotBrain").call("set_c4_device", _c4)
	await physics_frame

	var initial: Array = []
	for actor in ct_actors:
		initial.append(snappedf(actor.global_position.distance_to(bomb), 0.01))

	for frame in range(FRAMES):
		await physics_frame
		if frame % 10 == 0:
			var rows: Array = []
			var alive_ct := 0
			for actor in ct_actors:
				if not is_instance_valid(actor) or bool(actor.get("is_dead")):
					continue
				alive_ct += 1
				var brain: Node = actor.get_node("TacticalBotBrain")
				var path: Array = brain.get("_navigation_path")
				rows.append({
					"d": snappedf(actor.global_position.distance_to(bomb), 0.01),
					"state": int(brain.get("state")),
					"blocked_s": snappedf(float(brain.get("_route_blocked_seconds")), 0.01),
					"unreachable": bool(brain.get("_navigation_unreachable")),
					"path": path.size(),
					"path_index": int(brain.get("_navigation_path_index")),
					"speed": snappedf(Vector2(actor.velocity.x, actor.velocity.z).length(), 0.01),
				})
			var alive_t := 0
			for actor in t_actors:
				if is_instance_valid(actor) and not bool(actor.get("is_dead")):
					alive_t += 1
			_samples.append({
				"frame": frame,
				"clock": snappedf(float(round_manager.get("time_remaining")), 0.1),
				"alive_ct": alive_ct,
				"alive_t": alive_t,
				"cts": rows,
				"interaction": String(round_manager.get("interaction_type")),
				"round_state": String(round_manager.call("get_state_name")),
			})
		if String(round_manager.call("get_state_name")) == "Round End":
			break

	var best := 999.0
	for row in _samples:
		for ct in row["cts"]:
			best = minf(best, float(ct["d"]))
	var report := {
		"schema": 1, "kind": "retake_reproduction", "arm": arm, "level": level_id,
		"bomb": [bomb.x, bomb.y, bomb.z],
		"initial_ct_distance": initial,
		"ct_count": ct_actors.size(),
		"t_count": t_actors.size(),
		"final_state": String(round_manager.call("get_state_name")),
		"final_winner": String(round_manager.get("round_winner")),
		"min_ct_distance": snappedf(best, 0.01),
		"defuse_started": _samples.any(func(r): return String(r["interaction"]) == "defuse"),
		"samples": _samples,
	}
	report["local_player_excluded"] = is_instance_valid(player) and bool(player.get("is_dead"))
	var file := FileAccess.open(output, FileAccess.WRITE)
	if file == null:
		push_error("cannot write " + output)
		quit(1)
		return
	file.store_string(JSON.stringify(report, "\t"))
	file.close()
	print("RETAKE_PROBE_OK arm=", arm, " winner=", report["final_winner"],
		" min_ct_distance=", report["min_ct_distance"], " defuse=", report["defuse_started"])
	quit(0)
