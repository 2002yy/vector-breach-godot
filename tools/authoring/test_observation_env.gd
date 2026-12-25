extends SceneTree
## R64-A ObservationBehaviorEnv contract test: feature/observation schema,
## deterministic rule baseline, memory freshness gating, LOS/FOV detection,
## no-scan control sensitivity, optional manual yaw override and P1 natural
## attention candidates (determinism, profile habits, bounded smooth turns,
## reset isolation and rate-bounded retargeting).

const EnvScript = preload("res://scripts/training/ObservationBehaviorEnv.gd")
const ControllerScript = preload("res://scripts/ai/ObservationAttentionController.gd")

var _checks := 0
var _failures: Array[String] = []


func _assert(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures.append(message)


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var env: Node3D = EnvScript.new()
	root.add_child(env)
	await process_frame
	var first: Dictionary = env.call("reset", 64000, "corridor_flank", "rule_default")
	var second: Dictionary = env.call("reset", 64000, "corridor_flank", "rule_default")
	var obs: Dictionary = first.get("observation", {}) as Dictionary
	var info: Dictionary = first.get("info", {}) as Dictionary
	var features: Array = obs.get("features", []) as Array
	_assert(int(obs.get("feature_dim", 0)) == 24, "feature dim is 24")
	_assert(features.size() == 24, "feature vector has 24 values")
	_assert(not obs.has("threats"), "observation does not expose hidden threat list")
	_assert(obs.has("memory_active"), "observation exposes memory activity")
	_assert(not obs.has("scenario"), "observation does not expose scenario label")
	_assert(not obs.has("control"), "observation does not expose control label")
	_assert(String(info.get("scenario", "")) == "corridor_flank", "scenario in info")
	_assert(String(info.get("control", "")) == "rule_default", "control in info")
	var bad_scenario: Dictionary = env.call("reset", 64000, "not_a_scenario", "rule_default")
	_assert(
		String(bad_scenario.get("error", "")) == "unsupported_scenario",
		"invalid scenario is rejected"
	)
	var bad_control: Dictionary = env.call("reset", 64000, "corridor_flank", "not_a_control")
	_assert(
		String(bad_control.get("error", "")) == "unsupported_control",
		"invalid control is rejected"
	)
	_assert(
		JSON.stringify(first.get("observation", {})) == JSON.stringify(second.get("observation", {})),
		"same seed reset is deterministic"
	)
	_assert(int(info.get("active_threat_count", -1)) == 0, "threat inactive before active_time")
	var yaws_a: Array = await _trajectory_yaws(env, 64000, "corridor_flank", "rule_default")
	var yaws_b: Array = await _trajectory_yaws(env, 64000, "corridor_flank", "rule_default")
	_assert(yaws_a.size() > 10, "rule baseline produces a yaw trajectory")
	var max_yaw_diff := 0.0
	for index in range(mini(yaws_a.size(), yaws_b.size())):
		max_yaw_diff = maxf(max_yaw_diff, absf(float(yaws_a[index]) - float(yaws_b[index])))
	_assert(max_yaw_diff < 0.0001, "same seed trajectory deterministic (diff=%.5f)" % max_yaw_diff)
	var no_scan_yaws: Array = await _trajectory_yaws(env, 64000, "open_flank", "rule_no_scan")
	var scan_yaws: Array = await _trajectory_yaws(env, 64000, "open_flank", "rule_default")
	_assert(no_scan_yaws.size() > 10 and scan_yaws.size() > 10, "scan control trajectories exist")
	var scan_diff := 0.0
	for index in range(mini(no_scan_yaws.size(), scan_yaws.size())):
		scan_diff = maxf(scan_diff, absf(float(no_scan_yaws[index]) - float(scan_yaws[index])))
	_assert(scan_diff > 0.01, "no-scan control changes view trajectory")
	var fresh_reset: Dictionary = env.call("reset", 64000, "memory_fresh", "rule_default")
	_assert(
		not bool((fresh_reset.get("info", {}) as Dictionary).get("memory_active", true)),
		"memory_fresh event not active before its time"
	)
	var fresh_info: Dictionary = {}
	for _step_index in range(4):
		var fresh_step: Dictionary = env.call("step")
		fresh_info = fresh_step.get("info", {}) as Dictionary
	_assert(bool(fresh_info.get("memory_active", false)), "memory_fresh exposes active memory after event time")
	var stale_reset: Dictionary = env.call("reset", 64000, "memory_stale", "rule_default")
	var stale_step: Dictionary = env.call("step")
	var stale_info: Dictionary = stale_step.get("info", {}) as Dictionary
	_assert(not bool(stale_info.get("memory_active", true)), "memory_stale memory already expired")
	var idle_reset: Dictionary = env.call("reset", 64000, "idle_watch", "rule_default")
	_assert(bool((idle_reset.get("info", {}) as Dictionary).get("idle", false)), "idle_watch holds position")
	var override_step: Dictionary = env.call("step", 1.2)
	var override_info: Dictionary = override_step.get("info", {}) as Dictionary
	_assert(absf(float(override_info.get("yaw", 0.0)) - 1.2) < 0.0002, "manual yaw override applies")
	_assert(is_finite(float(override_info.get("yaw_rate", NAN))), "yaw rate finite under override")
	# Corridor run should terminate at the configured duration and report threats.
	await env.call("reset", 64000, "corridor_flank", "rule_default")
	var final_info: Dictionary = {}
	var terminated := false
	for _step_index in range(80):
		var result: Dictionary = env.call("step")
		final_info = result.get("info", {}) as Dictionary
		if bool(result.get("terminated", false)):
			terminated = true
			break
	_assert(terminated, "episode terminates at configured duration")
	_assert(
		absf(float(final_info.get("sim_time", 0.0)) - 6.0) < 0.05,
		"episode duration is 6.0 s"
	)
	var final_threats: Array = final_info.get("threats", []) as Array
	_assert(final_threats.size() == 1, "threat list exposed in env info")
	_assert(
		final_threats.size() == 1 and bool((final_threats[0] as Dictionary).get("active", false)),
		"threat is active by episode end"
	)
	# R64-A P1 natural attention candidates.
	var natural_reset: Dictionary = env.call("reset", 64000, "corridor_flank", "natural_balanced")
	var natural_obs: Dictionary = natural_reset.get("observation", {}) as Dictionary
	var natural_info: Dictionary = natural_reset.get("info", {}) as Dictionary
	_assert(not natural_obs.has("scenario"), "natural observation hides scenario label")
	_assert(not natural_obs.has("control"), "natural observation hides control label")
	_assert(
		String(natural_info.get("attention_target", "")) == "route",
		"natural starts on route attention"
	)
	var natural_a: Array = await _trajectory_yaws(env, 64000, "corridor_flank", "natural_balanced")
	var natural_b: Array = await _trajectory_yaws(env, 64000, "corridor_flank", "natural_balanced")
	var natural_diff := 0.0
	for index in range(mini(natural_a.size(), natural_b.size())):
		natural_diff = maxf(
			natural_diff, absf(float(natural_a[index]) - float(natural_b[index]))
		)
	_assert(
		natural_a.size() > 10 and natural_diff < 0.0001,
		"natural trajectory deterministic (diff=%.5f)" % natural_diff
	)
	var natural_vs_rule := 0.0
	for index in range(mini(natural_a.size(), yaws_a.size())):
		natural_vs_rule = maxf(
			natural_vs_rule, absf(float(natural_a[index]) - float(yaws_a[index]))
		)
	_assert(natural_vs_rule > 0.05, "natural attention differs from fixed sine baseline")
	var natural_override_reset: Dictionary = env.call(
		"reset", 64000, "corridor_flank", "natural_balanced"
	)
	var natural_override_before := (
		(natural_override_reset.get("info", {}) as Dictionary).get("bot_position", []) as Array
	)
	var natural_override_step: Dictionary = env.call("step", 1.2)
	var natural_override_info: Dictionary = natural_override_step.get("info", {}) as Dictionary
	_assert(
		absf(float(natural_override_info.get("yaw", 0.0)) - 1.2) < 0.0002,
		"natural manual yaw override applies"
	)
	_assert(
		absf(float(natural_override_info.get("yaw_rate", 99.0))) < 0.001,
		"natural manual yaw override does not report an artificial turn rate"
	)
	var natural_override_after := natural_override_info.get("bot_position", []) as Array
	var override_move := 0.0
	for axis in range(2):
		override_move = maxf(
			override_move,
			absf(float(natural_override_after[axis]) - float(natural_override_before[axis]))
		)
	_assert(override_move > 0.01, "manual yaw override still advances scripted movement")
	var natural_after_override: Dictionary = env.call("step")
	var natural_after_info: Dictionary = natural_after_override.get("info", {}) as Dictionary
	_assert(
		absf(float(natural_after_info.get("yaw_rate", 99.0))) <= 3.6 + 0.01,
		"natural controller resumes from the overridden yaw within its rate cap"
	)
	var calm_run: Dictionary = await _trajectory_details(
		env, 64000, "corridor_flank", "natural_calm"
	)
	var vigilant_run: Dictionary = await _trajectory_details(
		env, 64000, "corridor_flank", "natural_vigilant"
	)
	var calm_yaws: Array = calm_run.get("yaws", []) as Array
	var vigilant_yaws: Array = vigilant_run.get("yaws", []) as Array
	var profile_diff := 0.0
	for index in range(mini(calm_yaws.size(), vigilant_yaws.size())):
		profile_diff = maxf(
			profile_diff, absf(float(calm_yaws[index]) - float(vigilant_yaws[index]))
		)
	_assert(profile_diff > 0.05, "calm and vigilant habits differ")
	_assert(
		float(calm_run.get("max_abs_rate", 99.0)) <= 2.8,
		"calm turn rate stays bounded"
	)
	_assert(
		float(vigilant_run.get("max_abs_rate", 99.0)) <= 4.3,
		"vigilant turn rate stays bounded"
	)
	var memory_infos: Array = await _trajectory_infos(
		env, 64000, "memory_fresh", "natural_balanced"
	)
	var saw_memory_attention := false
	var legal_targets := ["route", "flank_left", "flank_right", "memory", "rear", "confirm"]
	var targets_legal := true
	for info_variant in memory_infos:
		var row := info_variant as Dictionary
		var target := String(row.get("attention_target", ""))
		if not legal_targets.has(target):
			targets_legal = false
		if target == "memory":
			saw_memory_attention = true
	_assert(targets_legal, "attention targets use legal set")
	_assert(saw_memory_attention, "fresh memory drives an attention target")
	var stale_infos: Array = await _trajectory_infos(
		env, 64000, "memory_stale", "natural_balanced"
	)
	var stale_memory := false
	for info_variant in stale_infos:
		if String((info_variant as Dictionary).get("attention_target", "")) == "memory":
			stale_memory = true
	_assert(not stale_memory, "expired memory does not create attention target")
	# Reset isolation: repeated junction/open episodes must not depend on the
	# previous scenario left in the reused environment/controller.
	var junction_first: Array = await _trajectory_infos(
		env, 64000, "junction_cross", "natural_balanced"
	)
	await _trajectory_infos(env, 64001, "open_flank", "natural_balanced")
	var junction_again: Array = await _trajectory_infos(
		env, 64000, "junction_cross", "natural_balanced"
	)
	_assert(
		JSON.stringify(junction_first) == JSON.stringify(junction_again),
		"repeated junction episode resets attention state"
	)
	var open_first: Array = await _trajectory_infos(
		env, 64000, "open_flank", "natural_balanced"
	)
	await _trajectory_infos(env, 64000, "junction_cross", "natural_balanced")
	var open_again: Array = await _trajectory_infos(
		env, 64000, "open_flank", "natural_balanced"
	)
	_assert(
		JSON.stringify(open_first) == JSON.stringify(open_again),
		"open rear-check episode resets attention state"
	)
	# Moving-target retargeting during an active saccade must stay within the
	# profile peak turn-rate bound (no endpoint jump on heading change).
	for profile_name in ["calm", "balanced", "vigilant"]:
		var cap := float(
			(ControllerScript.PROFILES[profile_name] as Dictionary).get(
				"max_turn_rate", 2.5
			)
		)
		var controller: RefCounted = ControllerScript.new()
		controller.configure(profile_name, 7)
		controller.reset(0.0)
		var previous_yaw := 0.0
		var peak_rate := 0.0
		for step_index in range(8):
			var heading := 0.2 if step_index == 0 else 0.6
			var controller_result: Dictionary = controller.update(
				0.1,
				{
					"path_yaw": heading,
					"space": {"space_class": "open", "junction": false},
					"idle": false,
					"memory_active": false,
					"memory_age_ratio": 1.0,
					"memory_point": Vector3.ZERO,
					"memory_distance": 99.0,
					"bot_position": Vector3.ZERO,
					"detected_count": 0,
				}
			)
			var next_yaw := float(controller_result.get("yaw", 0.0))
			peak_rate = maxf(
				peak_rate, absf(wrapf(next_yaw - previous_yaw, -PI, PI)) / 0.1
			)
			previous_yaw = next_yaw
		_assert(
			peak_rate <= cap + 0.0001,
			"%s retargeting respects turn-rate cap (%.3f <= %.3f)"
			% [profile_name, peak_rate, cap]
		)
	env.queue_free()
	print("OBSERVATION_ENV_TEST_OK checks=", _checks, " failures=", _failures.size())
	for failure in _failures:
		print("  FAIL ", failure)
	quit(0 if _failures.is_empty() else 1)


func _trajectory_details(env: Node3D, seed_value: int, scenario: String, control: String) -> Dictionary:
	await env.call("reset", seed_value, scenario, control)
	var yaws: Array = []
	var max_abs_rate := 0.0
	for _step_index in range(60):
		var result: Dictionary = env.call("step")
		var info: Dictionary = result.get("info", {}) as Dictionary
		yaws.append(float(info.get("yaw", 0.0)))
		max_abs_rate = maxf(max_abs_rate, absf(float(info.get("yaw_rate", 0.0))))
		if bool(result.get("terminated", false)):
			break
	return {"yaws": yaws, "max_abs_rate": max_abs_rate}


func _trajectory_infos(env: Node3D, seed_value: int, scenario: String, control: String) -> Array:
	await env.call("reset", seed_value, scenario, control)
	var infos: Array = []
	for _step_index in range(60):
		var result: Dictionary = env.call("step")
		infos.append(result.get("info", {}) as Dictionary)
		if bool(result.get("terminated", false)):
			break
	return infos


func _trajectory_yaws(env: Node3D, seed_value: int, scenario: String, control: String) -> Array:
	await env.call("reset", seed_value, scenario, control)
	var yaws: Array = []
	for _step_index in range(60):
		var result: Dictionary = env.call("step")
		var info: Dictionary = result.get("info", {}) as Dictionary
		yaws.append(float(info.get("yaw", 0.0)))
		if bool(result.get("terminated", false)):
			break
	return yaws
