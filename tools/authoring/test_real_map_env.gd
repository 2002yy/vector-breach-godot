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


func _rule_run(env: Node, level: String, map_id: String, seed_value: int, nav_mode: String = "rule") -> Dictionary:
	var reset_result: Dictionary = await env.call("reset", seed_value, "fast", level, map_id, nav_mode)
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
	# Rule navigation reaches on Gatehouse L4 and Mirage L5/L6/L7.
	var gate_l4: Dictionary = await _rule_run(env, "L4", "gatehouse", 50000)
	_assert(bool(gate_l4.success), "rule reaches Gatehouse L4")
	var mirage_l5: Dictionary = await _rule_run(env, "L5", "mirage-classic-local", 50000)
	_assert(bool(mirage_l5.success), "rule reaches Mirage local L5")
	var l5_info: Dictionary = mirage_l5.last_info as Dictionary
	_assert(String(l5_info.get("map_id", "")) == "mirage-classic-local", "L5 map is Mirage")
	var mirage_l6: Dictionary = await _rule_run(env, "L6", "mirage-classic-local", 50000)
	_assert(bool(mirage_l6.success), "rule reaches Mirage dynamic L6")
	var gate_l7: Dictionary = await _rule_run(env, "L7", "gatehouse", 50000)
	_assert(bool(gate_l7.success), "rule reaches Gatehouse full L7")
	# Direct mode target equals final goal (no global waypoint path).
	var direct: Dictionary = await env.call("reset", 50000, "fast", "L5", "mirage-classic-local", "direct")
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
		var reset_result: Dictionary = await env.call("reset", 50000, mode, "L5", "mirage-classic-local", "hybrid")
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
	env.queue_free()
	print("REAL_MAP_ENV_TEST_OK checks=", _checks, " failures=", _failures.size())
	for failure in _failures:
		print("  FAIL ", failure)
	quit(0 if _failures.is_empty() else 1)
