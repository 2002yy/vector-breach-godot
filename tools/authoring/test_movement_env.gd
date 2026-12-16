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
	await env.call("reset", seed_value, mode)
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
	_assert(keys == ["map_id", "map_semantics", "perception", "self", "task", "teammates"], "legal observation keys whitelist")
	_assert(not obs.has("oracle") and not obs.has("enemies"), "no hidden enemy/oracle keys in observation")
	_assert(String(obs.get("map_id", "")) == "movement-arena", "arena map id")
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
	env.queue_free()
	print("MOVEMENT_ENV_TEST_OK checks=", _checks, " failures=", _failures.size())
	for failure in _failures:
		print("  FAIL ", failure)
	quit(0 if _failures.is_empty() else 1)
