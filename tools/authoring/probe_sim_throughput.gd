extends SceneTree
## R62-C P0 simulation throughput probe.
##
## Modes:
##   env       - small controlled movement scene (MovementTrainingEnv)
##   gatehouse - real Main.tscn + Gatehouse 3v3 match (headless fixed-fps 60)
##   inferno   - real Main.tscn + Inferno classic full map (headless fixed-fps 60)
##
## Reports sim_seconds / real_second, physics frames / real second, 8 Hz
## training steps / real second, scene load / reset timings and frame stats.
##
## Usage:
##   godot --headless --fixed-fps 60 --path <repo> \
##     --script tools/authoring/probe_sim_throughput.gd -- \
##     <out.json> <env|gatehouse|inferno> [seed] [frames]

const EnvScript = preload("res://scripts/training/MovementTrainingEnv.gd")
const AiProfile = preload("res://scripts/ai/AiProfile.gd")

var _game: Node
var _round_manager: Node
var _main: Node3D
var _mode := "env"
var _output := ""
var _seed := 1


func _initialize() -> void:
	_run.call_deferred()


func _percentile(sorted_values: Array, fraction: float) -> float:
	if sorted_values.is_empty():
		return 0.0
	var index := clampi(int(float(sorted_values.size() - 1) * fraction), 0, sorted_values.size() - 1)
	return float(sorted_values[index])


func _frame_stats(values: Array) -> Dictionary:
	var sorted: Array = values.duplicate()
	sorted.sort()
	var total := 0.0
	for value in sorted:
		total += float(value)
	var count := maxi(1, sorted.size())
	return {
		"frames": sorted.size(),
		"mean_ms": snappedf(total / float(count) / 1000.0, 0.004),
		"p50_ms": snappedf(_percentile(sorted, 0.5) / 1000.0, 0.004),
		"p95_ms": snappedf(_percentile(sorted, 0.95) / 1000.0, 0.004),
		"p99_ms": snappedf(_percentile(sorted, 0.99) / 1000.0, 0.004),
		"max_ms": snappedf(_percentile(sorted, 1.0) / 1000.0, 0.004),
	}


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() < 2:
		push_error("usage: <out.json> <env|gatehouse|inferno> [seed] [frames]")
		quit(1)
		return
	_output = args[0]
	_mode = args[1]
	if args.size() > 2:
		_seed = int(args[2])
	var frames := int(args[3]) if args.size() > 3 else 600
	_game = root.get_node("GameState")
	_round_manager = root.get_node("RoundManager")
	var report: Dictionary = {
		"schema": 1, "kind": "sim_throughput", "mode": _mode,
		"seed": _seed, "frames_requested": frames,
		"engine_version": Engine.get_version_info().string,
		"physics_ticks_per_second": Engine.physics_ticks_per_second,
	}
	if _mode == "env":
		report["controlled"] = await _measure_controlled(frames)
	else:
		report["main_match"] = await _measure_main_match(frames)
	var file := FileAccess.open(_output, FileAccess.WRITE)
	if file == null:
		push_error("cannot write " + _output)
		quit(1)
		return
	file.store_string(JSON.stringify(report, "\t"))
	file.close()
	print("SIM_THROUGHPUT_OK mode=", _mode)
	quit(0)


func _measure_controlled(frames: int) -> Dictionary:
	var setup_began := Time.get_ticks_usec()
	var env: Node3D = EnvScript.new()
	root.add_child(env)
	await process_frame
	await physics_frame
	await process_frame
	var reset_result: Dictionary = await env.call("reset", _seed, "fast")
	var setup_ms := float(Time.get_ticks_usec() - setup_began) / 1000.0
	# Measure fast resets (reuse loaded scene/actor).
	var fast_began := Time.get_ticks_usec()
	var fast_count := 100
	for index in range(fast_count):
		await env.call("reset", _seed + index, "fast")
	var fast_reset_ms := float(Time.get_ticks_usec() - fast_began) / 1000.0 / float(fast_count)
	# Measure reload resets (recreate actor) as normal-mode comparison.
	var reload_began := Time.get_ticks_usec()
	var reload_count := 5
	for index in range(reload_count):
		await env.call("reset", _seed + index, "reload")
	var reload_reset_ms := float(Time.get_ticks_usec() - reload_began) / 1000.0 / float(reload_count)
	await env.call("reset", _seed, "fast")
	# Run frames in 8-frame steps with the rule action.
	var steps := maxi(1, int(ceil(float(frames) / 8.0)))
	var frame_usecs: Array[int] = []
	var last_usec := Time.get_ticks_usec()
	var run_began := Time.get_ticks_usec()
	var sim_seconds := 0.0
	var timeouts := 0
	var last_info: Dictionary = {}
	for _step_index in range(steps):
		var result: Dictionary = await env.call("step", -1, 8)
		last_info = result.get("info", {}) as Dictionary
		sim_seconds += 8.0 / 60.0
		var now := Time.get_ticks_usec()
		frame_usecs.append((now - last_usec) / 8)
		last_usec = now
		if bool(result.get("terminated", false)) or bool(result.get("truncated", false)):
			await env.call("reset", _seed + _step_index + 1, "fast")
	var run_wall := float(Time.get_ticks_usec() - run_began) / 1_000_000.0
	var measured_frames := steps * 8
	var reset_result_info: Dictionary = reset_result.get("info", {}) as Dictionary
	if env.has_method("queue_free"):
		env.queue_free()
	return {
		"setup_load_ms": snappedf(setup_ms, 0.01),
		"fast_reset_ms": snappedf(fast_reset_ms, 0.01),
		"reload_reset_ms": snappedf(reload_reset_ms, 0.01),
		"fast_reset_samples": fast_count,
		"reload_reset_samples": reload_count,
		"wall_seconds": snappedf(run_wall, 0.001),
		"sim_seconds": snappedf(sim_seconds, 0.001),
		"physics_frames": measured_frames,
		"physics_frames_per_real_second": snappedf(float(measured_frames) / maxf(run_wall, 0.0001), 0.1),
		"sim_seconds_per_real_second": snappedf(sim_seconds / maxf(run_wall, 0.0001), 0.01),
		"training_steps_8hz_per_real_second": snappedf(float(steps) / maxf(run_wall, 0.0001), 0.1),
		"training_steps_8hz_per_sim_second": 7.5,
		"frame_step_stats": _frame_stats(frame_usecs),
		"last_info": last_info,
		"sample_start": reset_result_info.get("start", []),
		"sample_goal": reset_result_info.get("goal", []),
	}


func _measure_main_match(frames: int) -> Dictionary:
	var level_id := "gatehouse" if _mode == "gatehouse" else "inferno-classic-local"
	# Initialize AI profile for module bottleneck timings.
	AiProfile.enabled = true
	AiProfile.reset()
	_main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(_main)
	current_scene = _main
	for _i in range(5):
		await physics_frame
	var options: Array = _main.get("level_options")
	var index := -1
	for candidate in range(options.size()):
		if String((options[candidate] as Dictionary).get("id", "")) == level_id:
			index = candidate
			break
	if index < 0:
		var option := {
			"id": level_id, "name": level_id, "preview": "",
			"description": "throughput probe", "recommended_use": "throughput",
		}
		options.append(option)
		index = options.size() - 1
		_main.get_node("StartMenu").call("set_map_options", options, index)
	_main.set("selected_level_index", index)
	_main.call("_on_map_selected", index)
	_main.call("_on_team_selected", "CT")
	var load_began := Time.get_ticks_usec()
	await _main.call("_on_start_pressed")
	var deadline := Time.get_ticks_usec() + 120_000_000
	while not bool(_game.get("match_active")) and Time.get_ticks_usec() < deadline:
		await process_frame
	var load_ms := float(Time.get_ticks_usec() - load_began) / 1000.0
	# Skip freeze time so the sample is live simulation throughput.
	_round_manager.call("set_live")
	await physics_frame
	AiProfile.reset()
	var frame_usecs: Array[int] = []
	var last_usec := Time.get_ticks_usec()
	var wall_began := Time.get_ticks_usec()
	for frame_index in range(frames):
		await physics_frame
		var now := Time.get_ticks_usec()
		frame_usecs.append(now - last_usec)
		last_usec = now
		if not bool(_game.get("match_active")):
			break
	var wall_seconds := float(Time.get_ticks_usec() - wall_began) / 1_000_000.0
	var measured_frames := frame_usecs.size()
	var profile_snapshot: Dictionary = AiProfile.snapshot()
	var timers: Dictionary = profile_snapshot.get("timers_usec", {}) as Dictionary
	var timers_ms := {}
	for key in timers:
		if String(key) in ["brain.tick_usec", "perception.scan_usec", "perception.tick_usec", "decision.decide_usec", "navigation.resolve_usec", "view.travel_usec", "view.look_usec", "executor.tick_usec", "movement.move_usec", "plan.tick_usec", "semantics.sample_usec"]:
			timers_ms[key] = snappedf(float(timers[key]) / 1000.0, 0.01)
	# Measure a round end/restart on the real Main path.
	var reset_began := Time.get_ticks_usec()
	var serial_before := int(_round_manager.get("round_serial"))
	_round_manager.call("end_round", "T", "ELIMINATION")
	var reset_deadline := Time.get_ticks_usec() + 30_000_000
	var restarted := false
	while Time.get_ticks_usec() < reset_deadline:
		await physics_frame
		if int(_round_manager.get("round_serial")) != serial_before and int(_round_manager.get("round_serial")) > serial_before:
			restarted = true
			break
	var round_reset_ms := float(Time.get_ticks_usec() - reset_began) / 1000.0
	return {
		"level": level_id,
		"load_ms": snappedf(load_ms, 0.01),
		"wall_seconds": snappedf(wall_seconds, 0.001),
		"sim_seconds": snappedf(float(measured_frames) / 60.0, 0.001),
		"physics_frames": measured_frames,
		"physics_frames_per_real_second": snappedf(float(measured_frames) / maxf(wall_seconds, 0.0001), 0.1),
		"sim_seconds_per_real_second": snappedf(float(measured_frames) / 60.0 / maxf(wall_seconds, 0.0001), 0.01),
		"training_steps_8hz_per_real_second": snappedf(float(measured_frames) / 7.5 / maxf(wall_seconds, 0.0001), 0.1),
		"frame_stats": _frame_stats(frame_usecs),
		"round_restart_measured": restarted,
		"round_restart_ms": snappedf(round_reset_ms, 0.01),
		"ai_timers_ms": timers_ms,
		"ai_counters_subset": _counter_subset(profile_snapshot.get("counters", {}) as Dictionary),
	}

func _counter_subset(counters: Dictionary) -> Dictionary:
	var out := {}
	for key in ["brain.ticks", "perception.scans", "decision.calls", "nav.path_queries", "nav.link_queries", "combat.shots", "semantics.probes", "plan.changes"]:
		out[key] = int(counters.get(key, 0))
	return out
