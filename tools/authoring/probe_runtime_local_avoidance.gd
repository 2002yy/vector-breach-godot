extends SceneTree
## R63-A P1 controlled runtime local-avoidance probe.
##
## Real TacticalActor + TacticalBotBrain move through a narrow corridor while a
## scripted teammate crosses the route. Compares legacy vs improved runtime
## avoidance across several crossing phases, recording arrival, blocked frames,
## avoidance activations/maneuvers and per-frame wall cost.
##
## Usage:
##   godot --headless --fixed-fps 60 --path <repo> \
##     --script tools/authoring/probe_runtime_local_avoidance.gd -- <out.json>

var _actor_scene: PackedScene
const MAX_FRAMES := 420
const CROSS_Z := 5.5
const GOAL_Z := 9.0

var _failures: Array[String] = []


func _initialize() -> void:
	_run.call_deferred()


func _add_box(parent: Node3D, position: Vector3, size: Vector3) -> StaticBody3D:
	var body := StaticBody3D.new()
	body.collision_layer = 1
	body.collision_mask = 1
	var shape_node := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = size
	shape_node.shape = box
	body.add_child(shape_node)
	body.position = position
	parent.add_child(body)
	return body


func _run_case(mode: String, phase: float) -> Dictionary:
	var game := root.get_node("GameState")
	var round_manager := root.get_node("RoundManager")
	game.call("reset_runtime_state")
	game.set("player_team", "T")
	game.set("team_brain_enabled", false)
	game.set("bot_decision_enabled", false)
	game.set("local_avoidance_mode", mode)
	round_manager.call("set_warmup")
	var world := Node3D.new()
	root.add_child(world)
	_add_box(world, Vector3(0.0, -0.1, 6.0), Vector3(40.0, 0.2, 40.0))
	# Narrow corridor around the teammate crossing at z=5.5.
	_add_box(world, Vector3(-1.25, 1.5, 5.5), Vector3(0.3, 3.0, 11.0))
	_add_box(world, Vector3(1.25, 1.5, 5.5), Vector3(0.3, 3.0, 11.0))
	var bot := _actor_scene.instantiate() as CharacterBody3D
	bot.position = Vector3(0.0, 1.15, 0.0)
	world.add_child(bot)
	await process_frame
	bot.call("configure_from_record", {
		"name": "RuntimeAvoidanceBot",
		"team": "T",
		"aiEnabled": true,
		"aiCombatEnabled": false,
		"aiMoveSpeed": 5.4,
		"aiLocalAvoidance": mode,
		"routePoints": [[0.0, 1.15, 0.0], [0.0, 1.15, 10.0]],
	})
	var teammate := _actor_scene.instantiate() as CharacterBody3D
	teammate.position = Vector3(0.0, 1.15, CROSS_Z)
	world.add_child(teammate)
	await process_frame
	teammate.call("configure_from_record", {
		"name": "RuntimeAvoidanceTeammate",
		"team": "T",
		"aiEnabled": false,
		"aiCombatEnabled": false,
		"aiMoveSpeed": 2.4,
	})
	teammate.collision_layer = 1
	teammate.collision_mask = 1
	round_manager.call("set_live")
	await physics_frame
	await physics_frame
	var brain: Node = bot.get_node("TacticalBotBrain")
	var frame_usecs: Array[int] = []
	var blocked_frames := 0
	var crossed_frames := -1
	var started := Time.get_ticks_usec()
	var last_position := bot.global_position
	var last_frame_usec := Time.get_ticks_usec()
	var max_abs_x := 0.0
	for frame in range(MAX_FRAMES):
		var t := float(frame) / 60.0
		var target_x := sin(t * 2.2 + phase) * 1.25
		var to_target := Vector3(target_x - teammate.global_position.x, 0.0, 0.0)
		var direction := to_target.normalized() if to_target.length() > 0.05 else Vector3.ZERO
		teammate.call(
			"apply_ai_navigation",
			direction,
			2.2 if direction.length_squared() > 0.0 else 0.0,
			teammate.global_position.y,
			1.0 / 60.0,
		)
		await physics_frame
		var now := Time.get_ticks_usec()
		frame_usecs.append(now - last_frame_usec)
		last_frame_usec = now
		var moved := Vector2(
			bot.global_position.x - last_position.x,
			bot.global_position.z - last_position.z
		).length()
		if moved < 0.015 and bot.global_position.z < GOAL_Z:
			blocked_frames += 1
		last_position = bot.global_position
		max_abs_x = maxf(max_abs_x, absf(bot.global_position.x))
		if crossed_frames < 0 and bot.global_position.z >= GOAL_Z:
			crossed_frames = frame + 1
			break
	var ai := (bot.call("get_combat_snapshot") as Dictionary).get("ai", {}) as Dictionary
	var sorted_usecs := frame_usecs.duplicate()
	sorted_usecs.sort()
	var mean_usec := 0.0
	for value in frame_usecs:
		mean_usec += float(value)
	if not frame_usecs.is_empty():
		mean_usec /= float(frame_usecs.size())
	var p95_index := clampi(int(float(sorted_usecs.size()) * 0.95), 0, maxi(0, sorted_usecs.size() - 1))
	var row := {
		"mode": mode,
		"phase": phase,
		"completed": crossed_frames >= 0,
		"frames": crossed_frames if crossed_frames >= 0 else MAX_FRAMES,
		"wall_seconds": snappedf(float(Time.get_ticks_usec() - started) / 1000000.0, 3),
		"blocked_frames": blocked_frames,
		"final_z": snappedf(bot.global_position.z, 3),
		"max_abs_x": snappedf(max_abs_x, 3),
		"stuck_recoveries": int(ai.get("stuck_recoveries", 0)),
		"avoidance_activations": int(ai.get("avoidance_activations", 0)),
		"avoidance_maneuver": String(ai.get("avoidance_maneuver", "")),
		"local_avoidance_mode": String(ai.get("local_avoidance_mode", "")),
		"frame_mean_us": snappedf(mean_usec, 2),
		"frame_p95_us": float(sorted_usecs[p95_index]) if not sorted_usecs.is_empty() else 0.0,
	}
	world.queue_free()
	await physics_frame
	await process_frame
	return row


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() < 1:
		push_error("usage: <out.json>")
		quit(1)
		return
	var output := String(args[0])
	_actor_scene = load("res://scenes/combat/TacticalActor.tscn") as PackedScene
	var rows: Array = []
	for mode in ["legacy", "improved"]:
		for phase in [0.0, 1.0, 2.0, 3.0]:
			rows.append(await _run_case(mode, phase))
	var summary: Dictionary = {}
	for mode in ["legacy", "improved"]:
		var subset: Array = []
		for row in rows:
			if String((row as Dictionary).get("mode", "")) == String(mode):
				subset.append(row)
		var completed := 0
		var frames := 0
		var blocked := 0
		var activations := 0
		var mean_us := 0.0
		var p95_us := 0.0
		for row_variant in subset:
			var row := row_variant as Dictionary
			completed += 1 if bool(row.get("completed", false)) else 0
			frames += int(row.get("frames", 0))
			blocked += int(row.get("blocked_frames", 0))
			activations += int(row.get("avoidance_activations", 0))
			mean_us += float(row.get("frame_mean_us", 0.0))
			p95_us += float(row.get("frame_p95_us", 0.0))
		var count := maxi(1, subset.size())
		summary[mode] = {
			"cases": subset.size(),
			"completed": completed,
			"mean_frames": snappedf(float(frames) / float(count), 2),
			"mean_blocked_frames": snappedf(float(blocked) / float(count), 2),
			"mean_avoidance_activations": snappedf(float(activations) / float(count), 2),
			"mean_frame_us": snappedf(mean_us / float(count), 2),
			"mean_frame_p95_us": snappedf(p95_us / float(count), 2),
		}
	var report := {
		"schema": 1,
		"kind": "r63a_runtime_local_avoidance",
		"engine_version": Engine.get_version_info().string,
		"summary": summary,
		"rows": rows,
	}
	var file := FileAccess.open(output, FileAccess.WRITE)
	if file == null:
		push_error("cannot write " + output)
		quit(1)
		return
	file.store_string(JSON.stringify(report, "\t"))
	file.close()
	print("RUNTIME_AVOIDANCE_PROBE_OK legacy=", summary.get("legacy", {}), " improved=", summary.get("improved", {}))
	quit(0)
