extends SceneTree
## R62-C movement training environment contract test (fast reset parity,
## actions, termination/truncation, legal observation keys).

const EnvScript = preload("res://scripts/training/MovementTrainingEnv.gd")

var _checks := 0
var _failures: Array[String] = []


func _assert(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures.append(message)


func _initialize() -> void:
	_run.call_deferred()


func _sequence(env: Node, seed_value: int, mode: String) -> Array:
	return await _sequence_level(env, seed_value, mode, "r62c")


func _sequence_level(env: Node, seed_value: int, mode: String, level: String) -> Array:
	await env.call("reset", seed_value, mode, level)
	var rows: Array = []
	for action in [17, 17, 5, 22, 0, 17, -1]:
		var result: Dictionary = await env.call("step", action, 8)
		var info: Dictionary = result.get("info", {}) as Dictionary
		rows.append({
			"position": info.get("position", []),
			"reward": result.get("reward", 0.0),
			"terminated": result.get("terminated", false),
			"truncated": result.get("truncated", false),
			"success": info.get("success", false),
			"distance": info.get("distance", 0.0),
		})
		if bool(result.get("terminated", false)) or bool(result.get("truncated", false)):
			break
	return rows


func _run() -> void:
	var env: Node3D = EnvScript.new()
	root.add_child(env)
	await process_frame
	await physics_frame
	await process_frame
	var first: Dictionary = await env.call("reset", 11, "fast")
	var second: Dictionary = await env.call("reset", 11, "fast")
	_assert(
		JSON.stringify(first.get("observation", {})) == JSON.stringify(second.get("observation", {})),
		"same seed fast reset is deterministic"
	)
	var obs: Dictionary = first.get("observation", {}) as Dictionary
	var keys: Array = obs.keys()
	keys.sort()
	_assert(
		keys == ["map_id", "map_semantics", "obstacle_probes", "perception", "self", "task", "teammates"],
		"legal observation keys whitelist"
	)
	_assert(not obs.has("oracle") and not obs.has("enemies"), "no hidden enemy/oracle keys in observation")
	_assert(String(obs.get("map_id", "")) == "movement-arena", "arena map id")
	# R62-D: per-direction obstacle probe distances are preserved in the legal observation.
	var probes: Array = obs.get("obstacle_probes", []) as Array
	_assert(probes.size() == 8, "obstacle_probes has 8 directional distances")
	var probes_valid := true
	for probe_variant in probes:
		var probe := float(probe_variant)
		if probe < 0.0 or probe > 3.0:
			probes_valid = false
	_assert(probes_valid, "obstacle_probes values are within [0, 3]")
	# Curriculum levels: obstacle counts, determinism and rule solvability.
	var level_expectations := {"L0": 0, "L1": 1, "L2": 4, "L3": 1}
	for level_name in ["L0", "L1", "L2", "L3"]:
		var level_reset: Dictionary = await env.call("reset", 11, "fast", level_name)
		var level_info: Dictionary = level_reset.get("info", {}) as Dictionary
		_assert(String(level_info.get("level", "")) == String(level_name), "level reported for " + String(level_name))
		var count := int(level_info.get("obstacle_count", -1))
		if String(level_name) == "L3":
			_assert(count >= 1, "L3 has real-map local obstacles")
		else:
			_assert(count == int(level_expectations[level_name]), String(level_name) + " obstacle count")
		var level_second: Dictionary = await env.call("reset", 11, "fast", level_name)
		_assert(
			JSON.stringify(level_reset.get("observation", {})) == JSON.stringify(level_second.get("observation", {})),
			String(level_name) + " deterministic layout/observation for same seed"
		)
		await env.call("reset", 5, "fast", level_name)
		var level_done := false
		var level_success := false
		var level_steps := 0
		while not level_done and level_steps < 150:
			var level_step: Dictionary = await env.call("step", -1, 8)
			level_done = bool(level_step.get("terminated", false)) or bool(level_step.get("truncated", false))
			level_success = bool((level_step.get("info", {}) as Dictionary).get("success", false))
			level_steps += 1
		_assert(level_done and level_success, String(level_name) + " rule policy reaches the goal on seed 5")
	# Stay keeps the actor effectively still.
	await env.call("reset", 7, "fast")
	var before: Dictionary = env.call("snapshot") as Dictionary
	var stay: Dictionary = await env.call("step", 0, 8)
	var after: Dictionary = env.call("snapshot") as Dictionary
	var before_pos: Array = before.get("position", []) as Array
	var after_pos: Array = after.get("position", []) as Array
	var stay_move := Vector2(float(after_pos[0]) - float(before_pos[0]), float(after_pos[2]) - float(before_pos[2])).length()
	_assert(stay_move < 0.05, "stay action keeps the actor still")
	_assert(float(stay.get("reward", 0.0)) < 0.0, "stay incurs step penalty")
	# Rule polling reaches the goal.
	await env.call("reset", 5, "fast")
	var done := false
	var steps := 0
	var success := false
	while not done and steps < 150:
		var result: Dictionary = await env.call("step", -1, 8)
		done = bool(result.get("terminated", false)) or bool(result.get("truncated", false))
		success = bool((result.get("info", {}) as Dictionary).get("success", false))
		steps += 1
	_assert(done and success, "rule policy reaches the goal")
	# Stay for max episode steps triggers truncation.
	await env.call("reset", 2, "fast")
	var truncated := false
	for _index in range(125):
		var result: Dictionary = await env.call("step", 0, 8)
		if bool(result.get("truncated", false)):
			truncated = true
			_assert(not bool(result.get("terminated", false)), "truncation is distinct from termination")
			break
	_assert(truncated, "max steps produce truncated")
	# Fast reuse vs reload reset parity under the same action sequence.
	var fast_rows: Array = await _sequence(env, 3, "fast")
	var reload_rows: Array = await _sequence(env, 3, "reload")
	_assert(fast_rows.size() == reload_rows.size(), "fast/reload same step count")
	var max_position_diff := 0.0
	var max_reward_diff := 0.0
	for index in range(mini(fast_rows.size(), reload_rows.size())):
		var fast_row: Dictionary = fast_rows[index] as Dictionary
		var reload_row: Dictionary = reload_rows[index] as Dictionary
		var fp: Array = fast_row.get("position", []) as Array
		var rp: Array = reload_row.get("position", []) as Array
		for axis in range(3):
			max_position_diff = maxf(max_position_diff, absf(float(fp[axis]) - float(rp[axis])))
		max_reward_diff = maxf(max_reward_diff, absf(float(fast_row.get("reward", 0.0)) - float(reload_row.get("reward", 0.0))))
		_assert(bool(fast_row.get("success", false)) == bool(reload_row.get("success", false)), "fast/reload same task outcome at step %d" % index)
	_assert(max_position_diff < 0.01, "fast/reload physics position parity (diff=%.4f)" % max_position_diff)
	_assert(max_reward_diff < 0.06, "fast/reload reward parity (diff=%.4f)" % max_reward_diff)
	# Fast/reload parity also holds for a randomized curriculum layout (L2).
	var layout_fast: Array = await _sequence_level(env, 3, "fast", "L2")
	var layout_reload: Array = await _sequence_level(env, 3, "reload", "L2")
	var layout_max_position := 0.0
	for index in range(mini(layout_fast.size(), layout_reload.size())):
		var lf: Array = (layout_fast[index] as Dictionary).get("position", []) as Array
		var lr: Array = (layout_reload[index] as Dictionary).get("position", []) as Array
		for axis in range(3):
			layout_max_position = maxf(layout_max_position, absf(float(lf[axis]) - float(lr[axis])))
	_assert(layout_fast.size() == layout_reload.size(), "L2 fast/reload same step count")
	_assert(layout_max_position < 0.01, "L2 fast/reload physics position parity (diff=%.4f)" % layout_max_position)
	# R62-G P0: fixed 8-frame accounting and idle freeze contract.
	await env.call("reset", 7, "fast")
	var frame_step: Dictionary = await env.call("step", 17, 8)
	var frame_info: Dictionary = frame_step.get("info", {}) as Dictionary
	_assert(absf(float(frame_info.get("sim_time", 0.0)) - 8.0 / 60.0) < 0.002, "8-frame step advances sim_time by exactly 8/60")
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
	_assert(frozen_delta < 0.0001, "idle-frozen actor does not drift (delta=%.5f)" % frozen_delta)
	env.call("set_idle_frozen", false)
	var resumed: Dictionary = await env.call("step", 17, 8)
	var resumed_info: Dictionary = resumed.get("info", {}) as Dictionary
	_assert(absf(float(resumed_info.get("sim_time", 0.0)) - 16.0 / 60.0) < 0.002, "resumed step continues fixed frame count")
	env.queue_free()
	print("MOVEMENT_ENV_TEST_OK checks=", _checks, " failures=", _failures.size())
	for failure in _failures:
		print("  FAIL ", failure)
	quit(0 if _failures.is_empty() else 1)
