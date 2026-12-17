extends SceneTree
## Probe RealMapTrainingEnv rule/random baselines and stepping throughput (R62-F).
## Usage: godot --headless --fixed-fps 60 --path <repo> --script ... -- <out.json> [maps...]

const EnvScript = preload("res://scripts/training/RealMapTrainingEnv.gd")


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	var out_path := String(args[0]) if args.size() > 0 else ""
	var env: Node3D = EnvScript.new()
	env.name = "RealMapTrainingEnv"
	root.add_child(env)
	await process_frame
	await physics_frame
	await process_frame
	var report := {"kind": "real_map_env_probe", "cases": [], "errors": []}
	var cases := [
		{"level": "L4", "map": "gatehouse", "nav_mode": "rule", "seeds": [50000, 50001, 50002]},
		{"level": "L5", "map": "mirage-classic-local", "nav_mode": "rule", "seeds": [50000, 50001, 50002]},
		{"level": "L6", "map": "mirage-classic-local", "nav_mode": "rule", "seeds": [50000, 50001, 50002]},
		{"level": "L7", "map": "gatehouse", "nav_mode": "rule", "seeds": [50000, 50001]},
		{"level": "L7", "map": "mirage-classic-local", "nav_mode": "rule", "seeds": [50000, 50001]},
		{"level": "L7", "map": "dustline-depths", "nav_mode": "rule", "seeds": [50000, 50001]},
		{"level": "L7", "map": "inferno-classic-local", "nav_mode": "rule", "seeds": [50000, 50001]},
	]
	if args.size() > 1:
		cases = []
		for index in range(1, args.size(), 3):
			var map_id := String(args[index])
			var level := String(args[index + 1]) if index + 1 < args.size() else "L5"
			var nav_mode := String(args[index + 2]) if index + 2 < args.size() else "rule"
			cases.append({"level": level, "map": map_id, "nav_mode": nav_mode, "seeds": [50000, 50001]})
	for case in cases:
		var level := String(case.get("level", "L5"))
		var map_id := String(case.get("map", "mirage-classic-local"))
		var nav_mode := String(case.get("nav_mode", "rule"))
		var seeds: Array = case.get("seeds", [50000]) as Array
		for seed_value in seeds:
			var began := Time.get_ticks_usec()
			var reset_result: Dictionary = await env.call("reset", int(seed_value), "fast", level, map_id, nav_mode)
			var reset_ms := float(Time.get_ticks_usec() - began) / 1000.0
			var info: Dictionary = reset_result.get("info", {}) as Dictionary
			var done := false
			var success := false
			var steps := 0
			var blocked := 0
			var collisions := 0
			var total_reward := 0.0
			var step_info: Dictionary = {}
			var step_began := Time.get_ticks_usec()
			while not done and steps < 700:
				var result: Dictionary = await env.call("step", -1, 8)
				step_info = result.get("info", {}) as Dictionary
				total_reward += float(result.get("reward", 0.0))
				steps += 1
				blocked += 1 if step_info.get("blocked", false) else 0
				collisions += 1 if step_info.get("collision", false) else 0
				done = bool(result.get("terminated", false)) or bool(result.get("truncated", false))
				success = bool(result.get("terminated", false))
			var step_ms := float(Time.get_ticks_usec() - step_began) / 1000.0
			var row := {
				"level": level, "map_id": map_id, "nav_mode": nav_mode,
				"seed": int(seed_value), "reset_ms": snappedf(reset_ms, 0.01),
				"map_load_ms": float(info.get("map_load_ms", 0.0)),
				"start": info.get("start", []), "goal": info.get("goal", []),
				"nav_path_length": info.get("nav_path_length", 0.0),
				"path_y_span": info.get("path_y_span", 0.0),
				"waypoints_total": info.get("waypoints_total", 0),
				"success": success, "steps": steps, "sim_seconds": steps * 8.0 / 60.0,
				"blocked_steps": blocked, "collision_steps": collisions,
				"total_reward": snappedf(total_reward, 0.001),
				"final_distance_to_goal": float(step_info.get("distance_to_goal", -1.0)),
				"waypoint_index": int(step_info.get("waypoint_index", -1)),
				"step_wall_ms": snappedf(step_ms, 0.01),
				"steps_per_real_second": snappedf(float(steps) / maxf(step_ms / 1000.0, 1e-6), 1),
			}
			report.cases.append(row)
			print("CASE ", JSON.stringify(row))
	if out_path != "":
		var file := FileAccess.open(out_path, FileAccess.WRITE)
		if file != null:
			file.store_string(JSON.stringify(report, "\t"))
			file.close()
	print("REAL_MAP_ENV_PROBE_DONE")
	quit(0)
