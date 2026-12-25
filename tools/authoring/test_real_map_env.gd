extends SceneTree
## R62-F real-map env contract test: legal observation/probes, deterministic
## reset, authored nav targets/waypoints, rule reach on L4/L5/L6/L7, direct mode,
## and fast/reload actor parity.

const EnvScript = preload("res://scripts/training/RealMapTrainingEnv.gd")

var _checks := 0
var _failures: Array[String] = []


func _assert(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures.append(message)


func _initialize() -> void:
	_run.call_deferred()


func _rule_run(
	env: Node,
	level: String,
	map_id: String,
	seed_value: int,
	nav_mode: String = "rule",
	layout: String = "legacy",
	rule_mode: String = "legacy"
) -> Dictionary:
	var reset_result: Dictionary = await env.call(
		"reset", seed_value, "fast", level, map_id, nav_mode, layout, rule_mode
	)
	var steps := 0
	var done := false
	var success := false
	var last_info: Dictionary = {}
	while not done and steps < 700:
		var result: Dictionary = await env.call("step", -1, 8)
		last_info = result.get("info", {}) as Dictionary
		steps += 1
		done = bool(result.get("terminated", false)) or bool(result.get("truncated", false))
		success = bool(result.get("terminated", false))
	return {
		"reset": reset_result,
		"steps": steps,
		"success": success,
		"last_info": last_info,
	}


func _run() -> void:
	var env: Node3D = EnvScript.new()
	root.add_child(env)
	await process_frame
	await physics_frame
	await process_frame
	# Legal observation & deterministic layout/navigation task.
	var first: Dictionary = await env.call("reset", 11, "fast", "L4", "gatehouse", "hybrid")
	var second: Dictionary = await env.call("reset", 11, "fast", "L4", "gatehouse", "hybrid")
	var obs: Dictionary = first.get("observation", {}) as Dictionary
	var keys: Array = obs.keys()
	keys.sort()
	_assert(
		keys == ["map_id", "map_semantics", "obstacle_probes", "perception", "self", "task", "teammates"],
		"real-map legal observation keys whitelist"
	)
	_assert(String(obs.get("map_id", "")) == "gatehouse", "real-map observation map_id")
	var probes: Array = obs.get("obstacle_probes", []) as Array
	_assert(probes.size() == 8, "real-map obstacle_probes size 8")
	var probes_valid := true
	for probe in probes:
		if float(probe) < 0.0 or float(probe) > 3.0:
			probes_valid = false
	_assert(probes_valid, "real-map obstacle_probes range")
	_assert(
		JSON.stringify(first.get("observation", {})) == JSON.stringify(second.get("observation", {})),
		"same seed real-map reset deterministic"
	)
	var info: Dictionary = first.get("info", {}) as Dictionary
	_assert(String(info.get("level", "")) == "L4", "info reports L4")
	_assert(float(info.get("nav_path_length", 0.0)) > 0.0, "L4 has authored nav path")
	_assert(int(info.get("waypoints_total", 0)) > 1, "hybrid L4 has waypoints")
	# Missing/unknown map data must fail cleanly instead of fabricating a fake
	# zero-length task that immediately reports success.
	var missing_reset: Dictionary = await env.call(
		"reset", 50000, "fast", "L5", "__missing_map__", "hybrid"
	)
	var missing_info: Dictionary = missing_reset.get("info", {}) as Dictionary
	_assert(not bool(missing_info.get("map_ready", true)), "missing map reports map_ready false")
	_assert(
		String(missing_info.get("setup_error", "")).begins_with("unknown_map"),
		"missing map reports setup_error"
	)
	var missing_step: Dictionary = await env.call("step", -1, 8)
	_assert(
		bool(missing_step.get("truncated", false))
		and not bool(missing_step.get("terminated", true))
		and not bool((missing_step.get("info", {}) as Dictionary).get("success", true)),
		"missing map step fails safely instead of false success"
	)
	# Rule navigation reaches on Gatehouse L4/L7 and (when the gitignored
	# classic-local level data is present) Mirage L5/L6.
	var gate_l4: Dictionary = await _rule_run(env, "L4", "gatehouse", 50000)
	_assert(bool(gate_l4.success), "rule reaches Gatehouse L4")
	var mirage_available := FileAccess.file_exists("res://data/levels/mirage-classic-local.json")
	if mirage_available:
		var mirage_l5: Dictionary = await _rule_run(env, "L5", "mirage-classic-local", 50000)
		_assert(bool(mirage_l5.success), "rule reaches Mirage local L5")
		var l5_info: Dictionary = mirage_l5.last_info as Dictionary
		_assert(String(l5_info.get("map_id", "")) == "mirage-classic-local", "L5 map is Mirage")
		var mirage_l6: Dictionary = await _rule_run(env, "L6", "mirage-classic-local", 50000)
		_assert(bool(mirage_l6.success), "rule reaches Mirage dynamic L6")
	else:
		# CI without gitignored classic-local level data: the same reset must
		# fail cleanly with missing_map_data instead of a fake success.
		var unavailable_reset: Dictionary = await env.call(
			"reset", 50000, "fast", "L5", "mirage-classic-local", "hybrid"
		)
		var unavailable_info: Dictionary = unavailable_reset.get("info", {}) as Dictionary
		_assert(
			not bool(unavailable_info.get("map_ready", true))
			and String(unavailable_info.get("setup_error", "")).begins_with("missing_map_data"),
			"unavailable classic map reports missing_map_data"
		)
		var unavailable_step: Dictionary = await env.call("step", -1, 8)
		_assert(
			bool(unavailable_step.get("truncated", false))
			and not bool(unavailable_step.get("terminated", true)),
			"unavailable classic map step does not report false success"
		)
	var gate_l7: Dictionary = await _rule_run(env, "L7", "gatehouse", 50000)
	_assert(bool(gate_l7.success), "rule reaches Gatehouse full L7")
	# Direct mode target equals final goal (no global waypoint path).
	var direct: Dictionary = await env.call("reset", 50000, "fast", "L4", "gatehouse", "direct")
	var direct_info: Dictionary = direct.get("info", {}) as Dictionary
	_assert(int(direct_info.get("waypoints_total", 0)) == 1, "direct mode has single goal target")
	_assert(
		float(direct_info.get("distance", -1.0)) == float(direct_info.get("distance_to_goal", -2.0)),
		"direct target distance equals goal distance"
	)
	# Fast/reload actor parity on the same real map/task.
	var fast_rows: Array = []
	var reload_rows: Array = []
	for mode in ["fast", "reload"]:
		var reset_result: Dictionary = await env.call("reset", 50000, mode, "L4", "gatehouse", "hybrid")
		var positions: Array = []
		for _step in range(8):
			var result: Dictionary = await env.call("step", 17, 8)
			var step_info: Dictionary = result.get("info", {}) as Dictionary
			positions.append(step_info.get("position", []))
			if bool(result.get("terminated", false)) or bool(result.get("truncated", false)):
				break
		if mode == "fast":
			fast_rows = positions
		else:
			reload_rows = positions
	_assert(
		fast_rows.size() == reload_rows.size() and not fast_rows.is_empty(),
		"real-map fast/reload same step count"
	)
	var max_diff := 0.0
	for index in range(mini(fast_rows.size(), reload_rows.size())):
		var a: Array = fast_rows[index] as Array
		var b: Array = reload_rows[index] as Array
		for axis in range(3):
			max_diff = maxf(max_diff, absf(float(a[axis]) - float(b[axis])))
	_assert(max_diff < 0.1, "real-map fast/reload position parity (diff=%.4f)" % max_diff)
	# R62-G P0: fixed 8-frame accounting and idle freeze contract.
	await env.call("reset", 50000, "fast", "L4", "gatehouse", "hybrid")
	var frame_step: Dictionary = await env.call("step", 17, 8)
	var frame_info: Dictionary = frame_step.get("info", {}) as Dictionary
	_assert(absf(float(frame_info.get("sim_time", 0.0)) - 8.0 / 60.0) < 0.002, "real-map 8-frame step advances sim_time exactly 8/60")
	env.call("set_idle_frozen", true)
	var frozen_before: Dictionary = env.call("snapshot") as Dictionary
	for _i in range(20):
		await physics_frame
	var frozen_after: Dictionary = env.call("snapshot") as Dictionary
	var frozen_delta := 0.0
	for axis in range(3):
		frozen_delta = maxf(
			frozen_delta,
			absf(
				float((frozen_before.get("position", []) as Array)[axis])
				- float((frozen_after.get("position", []) as Array)[axis])
			)
		)
	_assert(frozen_delta < 0.0001, "real-map idle-frozen actor does not drift (delta=%.5f)" % frozen_delta)
	env.call("set_idle_frozen", false)
	# R62-G P1: improved rule reaches the same tasks, and varied L6 layouts spawn dynamically.
	var improved_l4: Dictionary = await _rule_run(env, "L4", "gatehouse", 50000, "rule", "legacy", "improved")
	_assert(bool(improved_l4.success), "improved rule reaches Gatehouse L4")
	if mirage_available:
		var improved_l5: Dictionary = await _rule_run(env, "L5", "mirage-classic-local", 50000, "rule", "legacy", "improved")
		_assert(bool(improved_l5.success), "improved rule reaches Mirage L5")
	# Varied L6 dynamic layout contract uses tracked Gatehouse data so it runs in
	# every CI environment; seed/action determinism is independent of platform.
	var varied_reset: Dictionary = await env.call(
		"reset", 50001, "fast", "L6", "gatehouse", "rule", "varied", "improved"
	)
	var varied_info: Dictionary = varied_reset.get("info", {}) as Dictionary
	_assert(String(varied_info.get("dynamic_scenario", "")) != "", "varied L6 reports a dynamic scenario")
	_assert(int(varied_info.get("dynamic_boxes", 0)) >= 1, "varied L6 spawns dynamic boxes")
	var varied_repeat: Dictionary = await env.call(
		"reset", 50001, "fast", "L6", "gatehouse", "rule", "varied", "improved"
	)
	_assert(
		JSON.stringify(varied_reset.get("observation", {})) == JSON.stringify(varied_repeat.get("observation", {})),
		"varied L6 layout/observation deterministic for same seed"
	)
	var mixed_reset: Dictionary = await env.call(
		"reset", 50002, "fast", "L6", "gatehouse", "rule", "mixed", "improved"
	)
	var mixed_info: Dictionary = mixed_reset.get("info", {}) as Dictionary
	_assert(
		String(mixed_info.get("dynamic_scenario", "")) == "mixed",
		"explicit mixed L6 layout keeps the mixed scenario"
	)
	_assert(
		int(mixed_info.get("dynamic_boxes", 0)) == 3
		and int(mixed_info.get("dynamic_companions", 0)) == 3,
		"mixed L6 spawns 3 boxes and 3 companions"
	)
	env.queue_free()
	print("REAL_MAP_ENV_TEST_OK checks=", _checks, " failures=", _failures.size())
	for failure in _failures:
		print("  FAIL ", failure)
	quit(0 if _failures.is_empty() else 1)
