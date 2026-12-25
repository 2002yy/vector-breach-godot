extends SceneTree
## R62-G P2 BehaviorSelectionEnv contract test: feature/mask schema, rule legality,
## deterministic reset, real component reuse (TeamBrain/TaskExecutor/navigation),
## high-level step timing and idle freeze.

const EnvScript = preload("res://scripts/training/BehaviorSelectionEnv.gd")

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
	await physics_frame
	await process_frame
	var first: Dictionary = await env.call("reset", 11)
	var second: Dictionary = await env.call("reset", 11)
	var obs: Dictionary = first.get("observation", {}) as Dictionary
	var allowed: Array = obs.get("allowed", []) as Array
	var features: Array = obs.get("features", []) as Array
	_assert(int(obs.get("feature_dim", 0)) == 40, "feature dim is 40")
	_assert(features.size() == 40, "feature vector has 40 values")
	_assert(allowed.size() == 8, "allowed mask covers 8 actions")
	_assert(int(obs.get("rule_action_index", -1)) >= 0 and int(obs.get("rule_action_index", -1)) < 8, "rule action index is valid")
	var rule_index := int(obs.get("rule_action_index", -1))
	_assert(rule_index >= 0 and bool(allowed[rule_index]), "rule action is legal")
	var any_allowed := false
	for value in allowed:
		if bool(value):
			any_allowed = true
	_assert(any_allowed, "at least one legal candidate exists")
	var candidates: Array = obs.get("candidates", []) as Array
	_assert(candidates.size() == 8, "all candidate rows are exposed")
	var hidden_review_obs: Dictionary = {}
	for hidden_seed in range(1, 13):
		var hidden_review_reset: Dictionary = await env.call("reset", hidden_seed)
		var probe_obs: Dictionary = hidden_review_reset.get("observation", {}) as Dictionary
		if not bool(probe_obs.get("visible", true)):
			hidden_review_obs = probe_obs
			break
	_assert(not hidden_review_obs.is_empty(), "a sampled seed hides its enemy")
	if not hidden_review_obs.is_empty():
		var hidden_review_features: Array = hidden_review_obs.get("features", []) as Array
		_assert(
			hidden_review_features.size() > 1
			and absf(float(hidden_review_features[1]) - 1.0) < 0.001,
			"hidden enemy distance feature is masked"
		)
	var invalid_scenario: Dictionary = await env.call("reset", 2000, "reload_windw", "arena_a")
	_assert(invalid_scenario.has("error"), "unknown scenario is rejected instead of falling back")
	var invalid_map: Dictionary = await env.call("reset", 2000, "", "arena_x")
	_assert(invalid_map.has("error"), "unknown arena map is rejected instead of falling back")
	await env.call("reset", 11)
	_assert(
		JSON.stringify(first.get("observation", {})) == JSON.stringify(second.get("observation", {})),
		"same seed reset is deterministic"
	)
	var info: Dictionary = first.get("info", {}) as Dictionary
	_assert(String(info.get("plan_source", "")) != "" or String(info.get("plan_role", "")) != "", "plan role reported")
	var initial_snapshot: Dictionary = env.call("snapshot") as Dictionary
	_assert(String(initial_snapshot.get("plan_source", "")) == "TeamBrain", "TeamBrain supplies plan context")
	_assert(int(String(initial_snapshot.get("plan_site", "")).length()) == 1, "TeamBrain site is A/B")
	# Rule step uses existing BotDecision and existing brain execution.
	var reset_step: Dictionary = await env.call("reset", 11)
	var before_snap: Dictionary = env.call("snapshot") as Dictionary
	var step_result: Dictionary = await env.call("step", -1)
	var step_info: Dictionary = step_result.get("info", {}) as Dictionary
	var after_snap: Dictionary = env.call("snapshot") as Dictionary
	_assert(absf(float(step_info.get("sim_time", 0.0)) - 0.5) < 0.002, "high-level step is 0.5 s sim")
	_assert(int(step_info.get("navigation_nodes", 0)) == 25, "real BotNavigationModel consumed grid graph")
	_assert(int(step_info.get("perception_scans", 0)) > 0, "real TacticalBotBrain perception ticks")
	_assert(step_info.has("task_executor"), "TaskExecutor snapshot present")
	_assert(String(step_info.get("plan_source", "")) == "TeamBrain", "plan source recorded")
	_assert(is_finite(float(step_result.get("reward", NAN))), "step reward is finite")
	_assert(
		float(step_info.get("objective_distance", 0.0)) >= 0.0
		and float(step_info.get("bot_health", 0.0)) >= 0.0,
		"step info carries objective/health metrics"
	)
	var feature_step: Dictionary = await env.call("step", 7)
	var feature_info: Dictionary = feature_step.get("info", {}) as Dictionary
	_assert(bool(feature_info.get("override_requested", false)), "override request recorded for hold")
	_assert(not bool(feature_info.get("illegal_action", true)), "hold is always legal")
	# Idle freeze: actors do not move between requests.
	env.call("set_idle_frozen", true)
	var frozen_before: Dictionary = env.call("snapshot") as Dictionary
	for _i in range(20):
		await physics_frame
	var frozen_after: Dictionary = env.call("snapshot") as Dictionary
	var idle_delta := 0.0
	for key in ["bot_position", "enemy_position"]:
		var a: Array = frozen_before.get(key, []) as Array
		var b: Array = frozen_after.get(key, []) as Array
		for axis in range(3):
			idle_delta = maxf(idle_delta, absf(float(a[axis]) - float(b[axis])))
	_assert(idle_delta < 0.0001, "idle freeze keeps actors still (delta=%.5f)" % idle_delta)
	env.call("set_idle_frozen", false)
	# Same seed + same action sequence repeats with identical observations.
	var run_a: Array = await _trajectory(env, 11, [-1, 7, -1])
	var run_b: Array = await _trajectory(env, 11, [-1, 7, -1])
	_assert(run_a.size() == run_b.size() and run_a.size() == 3, "trajectory length matches")
	var max_diff := 0.0
	for index in range(mini(run_a.size(), run_b.size())):
		var fa: Array = (run_a[index] as Dictionary).get("features", []) as Array
		var fb: Array = (run_b[index] as Dictionary).get("features", []) as Array
		for axis in range(mini(fa.size(), fb.size())):
			max_diff = maxf(max_diff, absf(float(fa[axis]) - float(fb[axis])))
	_assert(max_diff < 0.01, "same seed/action trajectory deterministic (diff=%.4f)" % max_diff)
	# R63-A P2: controlled scenarios seed initial legal perception and candidate masks.
	var engage_first: Dictionary = await env.call("reset", 2000, "engage_dilemma")
	var engage_obs: Dictionary = engage_first.get("observation", {}) as Dictionary
	_assert(bool(engage_obs.get("visible", false)), "controlled engage scenario sees initial enemy")
	var engage_allowed: Array = engage_obs.get("allowed", []) as Array
	_assert(bool(engage_allowed[1]), "controlled engage scenario exposes engage candidate")
	var reload_first: Dictionary = await env.call("reset", 2000, "reload_window")
	var reload_obs: Dictionary = reload_first.get("observation", {}) as Dictionary
	var reload_allowed: Array = reload_obs.get("allowed", []) as Array
	_assert(bool(reload_allowed[3]), "controlled reload scenario exposes reload candidate")
	var engage_repeat: Dictionary = await env.call("reset", 2000, "engage_dilemma")
	_assert(
		JSON.stringify(engage_first.get("observation", {})) == JSON.stringify(engage_repeat.get("observation", {})),
		"controlled scenario reset/observation deterministic"
	)
	# R63-B: support, save, task interruption, intel change and map coverage.
	var support_reset: Dictionary = await env.call("reset", 2000, "support_fight", "arena_a")
	var support_obs: Dictionary = support_reset.get("observation", {}) as Dictionary
	var support_allowed: Array = support_obs.get("allowed", []) as Array
	var support_info: Dictionary = support_reset.get("info", {}) as Dictionary
	_assert(bool(support_allowed[2]), "support scenario exposes support candidate")
	_assert(String(support_info.get("plan_role", "")) == "support_fight", "support scenario uses TeamBrain support order")
	_assert(float((support_obs.get("features", []) as Array)[10]) > 0.5, "support context flag matches formal BotDecision support_available")
	var save_reset: Dictionary = await env.call("reset", 2000, "save_gun", "arena_a")
	var save_obs: Dictionary = save_reset.get("observation", {}) as Dictionary
	var save_allowed: Array = save_obs.get("allowed", []) as Array
	_assert(bool(save_allowed[5]), "save scenario exposes save candidate")
	_assert(float((save_obs.get("features", []) as Array)[13]) > 0.5, "save context flag matches formal BotDecision save_gun")
	var intel_first: Dictionary = await env.call("reset", 2000, "intel_change", "arena_a")
	var intel_obs: Dictionary = intel_first.get("observation", {}) as Dictionary
	_assert(not bool((intel_obs.get("allowed", []) as Array)[6]), "intel_change starts without investigate intel")
	await env.call("step", -1)
	var intel_after: Dictionary = env.call("snapshot") as Dictionary
	var intel_step: Dictionary = await env.call("step", -1)
	var intel_step_info: Dictionary = intel_step.get("info", {}) as Dictionary
	_assert(intel_after.has("episode_step"), "intel_change episode advances")
	var intel_next_obs: Dictionary = intel_step.get("observation", {}) as Dictionary
	_assert(bool((intel_next_obs.get("allowed", []) as Array)[6]), "intel_change timed event exposes investigate candidate")
	_assert(bool(intel_step_info.has("task_executor")), "intel_change keeps TaskExecutor visibility")
	var interrupt_reset: Dictionary = await env.call("reset", 2000, "task_interrupt", "arena_a")
	_assert(String((interrupt_reset.get("info", {}) as Dictionary).get("scenario", "")) == "task_interrupt", "task_interrupt scenario reported")
	var interrupt_seen := false
	for _step_index in range(4):
		var interrupt_step: Dictionary = await env.call("step", -1)
		var executor: Dictionary = (interrupt_step.get("info", {}) as Dictionary).get("task_executor", {}) as Dictionary
		if int(int(executor.get("interruptions", 0)) >= 1):
			interrupt_seen = true
			break
	_assert(interrupt_seen, "task_interrupt records TaskExecutor objective interruption")
	var arena_reset: Dictionary = await env.call("reset", 2000, "dynamic_mix", "arena_c")
	var arena_info: Dictionary = arena_reset.get("info", {}) as Dictionary
	_assert(String(arena_info.get("map_id", "")) == "arena_c", "arena map id reported")
	var arena_repeat: Dictionary = await env.call("reset", 2000, "dynamic_mix", "arena_c")
	_assert(
		JSON.stringify(arena_reset.get("observation", {})) == JSON.stringify(arena_repeat.get("observation", {})),
		"dynamic_mix map reset deterministic"
	)
	# Formal self-defense coverage stays active in the default natural mode
	# (controlled scenarios deliberately set aiSelfDefenseRange=0 for execution clarity).
	var self_defense_seed := -1
	for probe_seed in range(1000, 1020):
		var probe_reset: Dictionary = await env.call("reset", probe_seed, "", "arena_a")
		var probe_obs: Dictionary = probe_reset.get("observation", {}) as Dictionary
		if bool(probe_obs.get("visible", false)):
			self_defense_seed = probe_seed
			break
	_assert(self_defense_seed >= 0, "default random mode has a visible-enemy seed")
	if self_defense_seed >= 0:
		await env.call("reset", self_defense_seed, "", "arena_a")
		var self_step: Dictionary = await env.call("step", 0)
		var self_info: Dictionary = self_step.get("info", {}) as Dictionary
		var self_executed := String(self_info.get("executed_action", ""))
		var self_state := String(self_info.get("executed_state", ""))
		_assert(
			self_executed == "engage" or self_state in ["ENGAGE", "RETREAT"],
			"default self-defense overrides forced objective under visible threat"
		)
	# R63-C: history features, task-specific success/reward, task_mode compatibility.
	var history_reset: Dictionary = await env.call("reset", 2000, "open_objective", "arena_a", "scenario")
	var history_obs: Dictionary = history_reset.get("observation", {}) as Dictionary
	var history_values: Array = history_obs.get("history_features", []) as Array
	_assert(int(history_obs.get("history_dim", 0)) == 8, "history dim is 8")
	_assert(history_values.size() == 8, "history vector has 8 values")
	_assert(String(history_obs.get("task_type", "")) == "objective", "open_objective task type objective")
	for _hold_index in range(2):
		var hold_step: Dictionary = await env.call("step", 7)
		var hold_obs: Dictionary = hold_step.get("observation", {}) as Dictionary
		history_values = hold_obs.get("history_features", []) as Array
	_assert(absf(float(history_values[0]) - 0.1) < 0.002, "elapsed history matches 2/20 steps")
	_assert(float(history_values[7]) >= 0.099, "consecutive hold history counts repeated holds")
	_assert(float(history_values[4]) >= 0.099, "total hold history accumulates holds")
	# Task-specific success criteria in scenario task mode.
	var support_reset_c: Dictionary = await env.call("reset", 2000, "support_fight", "arena_a", "scenario")
	var support_obs_s: Dictionary = support_reset_c.get("observation", {}) as Dictionary
	var support_info_s: Dictionary = support_reset_c.get("info", {}) as Dictionary
	_assert(String(support_info_s.get("task_type", "")) == "support", "support_fight task type support in scenario mode")
	_assert(String(support_obs_s.get("task_type", "")) == "support", "observation exposes task type")
	var support_start := float(support_info_s.get("task_start_distance", 0.0))
	var support_progress_step: Dictionary = await env.call("step", 2)
	var support_step_info: Dictionary = support_progress_step.get("info", {}) as Dictionary
	_assert(float(support_step_info.get("task_target_distance", 99.0)) < support_start, "support action reduces support task distance")
	var support_success_seen := bool(support_step_info.get("task_success", false))
	for _support_index in range(8):
		if support_success_seen:
			break
		var support_next: Dictionary = await env.call("step", 2)
		support_step_info = support_next.get("info", {}) as Dictionary
		support_success_seen = bool(support_step_info.get("task_success", false))
	_assert(support_success_seen, "support task succeeds on reaching support target")
	var save_reset_c: Dictionary = await env.call("reset", 2000, "save_gun", "arena_a", "scenario")
	var save_info_s: Dictionary = save_reset_c.get("info", {}) as Dictionary
	_assert(String(save_info_s.get("task_type", "")) == "save", "save_gun task type save in scenario mode")
	var save_step_a: Dictionary = await env.call("step", 5)
	var save_step_info_a: Dictionary = save_step_a.get("info", {}) as Dictionary
	var save_components: Dictionary = save_step_info_a.get("reward_components", {}) as Dictionary
	_assert(float(save_components.get("survival", 0.0)) > 0.0, "save task rewards alive survival tick")
	_assert(absf(float(save_step_info_a.get("task_progress", 0.0)) - 0.05) < 0.002, "save task progress tracks survival horizon")
	var hidden_reset: Dictionary = await env.call("reset", 2000, "hidden_report", "arena_a", "scenario")
	var hidden_info_s: Dictionary = hidden_reset.get("info", {}) as Dictionary
	_assert(String(hidden_info_s.get("task_type", "")) == "investigate", "hidden_report task type investigate")
	_assert(bool(hidden_info_s.get("task_target_known", false)), "hidden_report legal report gives known investigate target")
	var hidden_obs_s: Dictionary = hidden_reset.get("observation", {}) as Dictionary
	var hidden_allowed: Array = hidden_obs_s.get("allowed", []) as Array
	_assert(bool(hidden_allowed[6]), "hidden_report exposes investigate candidate")
	var hidden_step: Dictionary = await env.call("step", 6)
	var hidden_step_info: Dictionary = hidden_step.get("info", {}) as Dictionary
	_assert(
		float(hidden_step_info.get("task_target_distance", 99.0)) < float(hidden_info_s.get("task_start_distance", 0.0)),
		"investigate action reduces investigate task distance"
	)
	var intel_s_reset: Dictionary = await env.call("reset", 2000, "intel_change", "arena_a", "scenario")
	var intel_s_info: Dictionary = intel_s_reset.get("info", {}) as Dictionary
	_assert(not bool(intel_s_info.get("task_target_known", true)), "intel_change starts without a known investigate target")
	await env.call("step", -1)
	var intel_s_second: Dictionary = await env.call("step", -1)
	var intel_s_obs: Dictionary = intel_s_second.get("observation", {}) as Dictionary
	var intel_s_values: Array = intel_s_obs.get("history_features", []) as Array
	_assert(float(intel_s_values[6]) > 0.0, "intel_change legal event raises intel freshness")
	_assert(bool(intel_s_second.get("info", {}).get("task_target_known", false)), "intel_change legal event reveals investigate target")
	# Legacy objective task mode stays backward compatible.
	var legacy_reset: Dictionary = await env.call("reset", 2000, "save_gun", "arena_a")
	_assert(String((legacy_reset.get("info", {}) as Dictionary).get("task_mode", "")) == "objective", "default task mode is legacy objective")
	_assert(String((legacy_reset.get("info", {}) as Dictionary).get("task_type", "")) == "objective", "legacy task mode keeps objective success/reward")
	# Intermediate-state replay reproduces base + history features (DAgger guarantee).
	var replay_first: Dictionary = await env.call("reset", 2000, "dynamic_mix", "arena_b", "scenario")
	await env.call("step", -1)
	await env.call("step", 0)
	var replay_obs: Dictionary = (replay_first.get("observation", {}) as Dictionary).duplicate(true)
	var replay_a1: Dictionary = await env.call("step", -1)
	var replay_a2: Dictionary = await env.call("step", 0)
	var replay_obs_a: Dictionary = replay_a2.get("observation", {}) as Dictionary
	await env.call("reset", 2000, "dynamic_mix", "arena_b", "scenario")
	await env.call("step", -1)
	var replay_b2: Dictionary = await env.call("step", 0)
	var replay_obs_b: Dictionary = replay_b2.get("observation", {}) as Dictionary
	_assert(
		JSON.stringify(replay_obs_a) == JSON.stringify(replay_obs_b),
		"intermediate-state replay reproduces base and history features"
	)
	_assert(replay_a1.has("observation") and replay_obs.has("allowed"), "replay steps return observations")
	env.queue_free()
	print("BEHAVIOR_ENV_TEST_OK checks=", _checks, " failures=", _failures.size())
	for failure in _failures:
		print("  FAIL ", failure)
	quit(0 if _failures.is_empty() else 1)


func _trajectory(env: Node, seed_value: int, actions: Array) -> Array:
	await env.call("reset", seed_value)
	var rows: Array = []
	for action in actions:
		var result: Dictionary = await env.call("step", int(action))
		rows.append(result.get("observation", {}) as Dictionary)
	return rows
