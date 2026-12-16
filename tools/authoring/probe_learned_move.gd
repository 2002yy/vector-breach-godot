extends SceneTree
## R62-B one-bot closed-loop hybrid probe (experiment only).
##
## Runs a real Gatehouse match with both new-AI switches on for the rule
## teacher/team layer. Every 8 Hz (7.5 frames at 60 Hz) it builds legal
## observations for all live bots, runs one batched GDScript MLP inference
## (LearnedMovePolicy), and feeds only the predicted action of one chosen T bot
## into TacticalBotBrain's opt-in learned steering hook. The rule brain keeps
## team strategy, task selection, combat/aim, navigation/collision guards and
## automatically falls back to rule steering after 0.75 s of no progress.
##
## `mode=rule` runs the identical match/probe without applying the model, as
## the paired control. Team strategy/rules/legal info remain unchanged.
##
## Usage:
##   godot --headless --fixed-fps 60 --path <repo> \
##     --script tools/authoring/probe_learned_move.gd -- \
##     <out.json> <model.json> <level-id> <seed> <rounds> <learned|rule> \
##     [max_wall_seconds]

const BotMoveObservationScript = preload("res://scripts/ai/BotMoveObservation.gd")
const LearnedMovePolicyScript = preload("res://scripts/ai/LearnedMovePolicy.gd")
const AiProfile = preload("res://scripts/ai/AiProfile.gd")
const SAMPLE_FRAMES := 7.5

var _main: Node3D
var _sandbox: Node
var _round_manager: Node
var _game: Node
var _level_id := ""
var _seed := 1
var _max_rounds := 1
var _mode := "rule"
var _max_wall_seconds := 420.0
var _policy: LearnedMovePolicyScript
var _model_path := ""
var _started_ms := 0
var _sim_time := 0.0
var _sample_accum := 0.0
var _frame_usecs: Array[int] = []
var _last_frame_usec := 0
var _rounds: Array = []
var _current: Dictionary = {}
var _learned_name := ""
var _learned_distance := 0.0
var _last_learned_position: Vector3 = Vector3.INF
var _pending_batch_usecs: Array[float] = []
var _fixture_prediction := {}


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() < 6:
		push_error("usage: <out.json> <model.json> <level-id> <seed> <rounds> <learned|rule> [max_wall_seconds]")
		quit(1)
		return
	var output: String = args[0]
	_model_path = args[1]
	_level_id = args[2]
	_seed = int(args[3])
	_max_rounds = maxi(1, int(args[4]))
	_mode = args[5]
	if args.size() > 6:
		_max_wall_seconds = maxf(30.0, float(args[6]))
	_policy = LearnedMovePolicyScript.new()
	if not _policy.load_from_json(_model_path):
		push_error("cannot load model " + _model_path)
		quit(1)
		return
	# Fixture parity check inside Godot for the evidence report.
	var fixture_path := "res://tools/authoring/fixtures/learned_move_feature_parity.json"
	if FileAccess.file_exists(fixture_path):
		var fixture_data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(fixture_path)) as Dictionary
		var fixture_features: Array = _policy.extract_features(fixture_data.get("legal", {}) as Dictionary)
		var fixture_probs: Array = _policy.predict_from_features(fixture_features)
		var best_index := 0
		for index in range(fixture_probs.size()):
			if float(fixture_probs[index]) > float(fixture_probs[best_index]):
				best_index = index
		_fixture_prediction = {
			"top_action": best_index,
			"top_probability": snappedf(float(fixture_probs[best_index]), 0.0001),
			"expected_action": int(fixture_data.get("expected_action", -1)),
		}
	Engine.physics_ticks_per_second = 60
	_started_ms = Time.get_ticks_msec()
	_game = root.get_node("GameState")
	_game.set("match_serial", _seed - 1)
	_game.set("team_brain_enabled", true)
	_game.set("team_brain_t_enabled", true)
	_game.set("team_brain_ct_enabled", true)
	_game.set("bot_decision_enabled", true)
	_game.set("bot_difficulty", "normal")
	_game.set("bot_personality_mode", "mixed")
	_game.set("bot_personality", "assault")
	_game.set("bot_weapon_preference", [])
	AiProfile.enabled = true
	AiProfile.reset()
	_main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(_main)
	current_scene = _main
	for _i in range(5):
		await physics_frame
	var option := {
		"id": _level_id, "name": _level_id, "preview": "",
		"description": "R62-B learned move probe", "recommended_use": "closed-loop hybrid",
	}
	var options: Array = _main.get("level_options")
	options.append(option)
	_main.set("selected_level_index", options.size() - 1)
	_main.get_node("StartMenu").call("set_map_options", options, options.size() - 1)
	_main.call("_on_team_selected", "CT")
	await _main.call("_on_start_pressed")
	var deadline := Time.get_ticks_msec() + 180000
	while not _game.match_active and Time.get_ticks_msec() < deadline:
		await process_frame
	if not _game.match_active:
		push_error("match did not start")
		quit(1)
		return
	_sandbox = _main.get_node("CombatSandbox")
	_round_manager = root.get_node("RoundManager")
	_round_manager.connect("round_ended", _on_round_ended)
	_begin_round_record()
	await _advance(10)

	var last_serial := int(_round_manager.get("round_serial"))
	while _rounds.size() < _max_rounds:
		await physics_frame
		var now := Time.get_ticks_usec()
		if _last_frame_usec > 0 and not _current.is_empty():
			_frame_usecs.append(now - _last_frame_usec)
		_last_frame_usec = now
		if Time.get_ticks_msec() - _started_ms > int(_max_wall_seconds * 1000.0):
			_current["stopped_by_wall_limit"] = true
			break
		if not _game.match_active:
			break
		var serial := int(_round_manager.get("round_serial"))
		if serial != last_serial:
			last_serial = serial
			_begin_round_record()
		_sim_time += 1.0 / 60.0
		_track_learned_distance()
		var round_state := int(_round_manager.get("state"))
		if round_state != 2 and round_state != 3:
			# Freeze/warmup/round-end: no movement behavior; skip inference too.
			_sample_accum = 0.0
			continue
		_sample_accum += 1.0
		if _sample_accum >= SAMPLE_FRAMES:
			_sample_accum -= SAMPLE_FRAMES
			_batch_inference_tick()

	var report := {
		"schema": 1, "kind": "learned_move_closed_loop",
		"level": _level_id, "seed": _seed,
		"mode": _mode, "rounds_requested": _max_rounds,
		"model_path": _model_path,
		"learned_bot_name": _learned_name,
		"fixture_prediction": _fixture_prediction,
		"sample_hz": 8.0,
		"rounds": _rounds,
	}
	var file := FileAccess.open(output, FileAccess.WRITE)
	if file == null:
		push_error("cannot write " + output)
		quit(1)
		return
	file.store_string(JSON.stringify(report, "\t"))
	file.close()
	print("LEARNED_MOVE_PROBE_OK mode=", _mode, " rounds=", _rounds.size())
	quit(0)


func _advance(frames: int) -> void:
	for _i in range(frames):
		await physics_frame


func _begin_round_record() -> void:
	AiProfile.reset()
	_frame_usecs.clear()
	_last_frame_usec = 0
	_pending_batch_usecs.clear()
	_learned_distance = 0.0
	_last_learned_position = Vector3.INF
	_current = {
		"serial": int(_round_manager.get("round_serial")),
		"batch_inference_count": 0,
		"predicted_actions": {},
	}


func _live_bots() -> Array:
	var bots: Array = []
	for node in get_nodes_in_group("combat_actors"):
		if not node is CharacterBody3D:
			continue
		var actor := node as CharacterBody3D
		var brain := actor.get_node_or_null("TacticalBotBrain")
		if brain == null or not bool(brain.get("enabled")) or bool(actor.get("is_dead")):
			continue
		bots.append({"actor": actor, "brain": brain})
	bots.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return String((a["actor"] as Node).get("display_name")) < String((b["actor"] as Node).get("display_name"))
	)
	return bots


func _learned_bot(bots: Array) -> Dictionary:
	if _learned_name.is_empty():
		for entry in bots:
			var actor: CharacterBody3D = entry["actor"] as CharacterBody3D
			if String(actor.get("team")) == "T":
				_learned_name = String(actor.get("display_name"))
				break
	if _learned_name.is_empty():
		return {}
	for entry in bots:
		var actor: CharacterBody3D = entry["actor"] as CharacterBody3D
		if String(actor.get("display_name")) == _learned_name:
			return entry
	return {}


func _track_learned_distance() -> void:
	var bot := _learned_bot(_live_bots())
	if bot.is_empty():
		_last_learned_position = Vector3.INF
		return
	var actor: CharacterBody3D = bot["actor"] as CharacterBody3D
	var position_now := actor.global_position
	if _last_learned_position != Vector3.INF:
		_learned_distance += Vector2(
			position_now.x - _last_learned_position.x,
			position_now.z - _last_learned_position.z
		).length()
	_last_learned_position = position_now


func _batch_inference_tick() -> void:
	var bots := _live_bots()
	if bots.is_empty():
		return
	var legal_rows: Array = []
	var feature_rows: Array = []
	for entry in bots:
		var actor: CharacterBody3D = entry["actor"] as CharacterBody3D
		var brain: Node = entry["brain"] as Node
		var legal: Dictionary = BotMoveObservationScript.build_legal(brain, actor, _level_id)
		legal_rows.append(legal)
		feature_rows.append(_policy.extract_features(legal))
	var began := Time.get_ticks_usec()
	var predictions: Array = _policy.predict_batch(feature_rows)
	var elapsed_usec := float(Time.get_ticks_usec() - began)
	if not _current.is_empty():
		_current["batch_inference_count"] = int(_current.get("batch_inference_count", 0)) + 1
		_current["batch_size"] = bots.size()
		_pending_batch_usecs.append(elapsed_usec)
	if _mode != "learned":
		return
	var bot := _learned_bot(bots)
	if bot.is_empty():
		return
	var learned_actor: CharacterBody3D = bot["actor"] as CharacterBody3D
	var bot_index := -1
	for index in range(bots.size()):
		if (bots[index]["actor"] as Node) == learned_actor:
			bot_index = index
			break
	if bot_index < 0 or bot_index >= predictions.size():
		return
	var probabilities: Array = predictions[bot_index] as Array
	var best_action := 0
	for index in range(probabilities.size()):
		if float(probabilities[index]) > float(probabilities[best_action]):
			best_action = index
	var brain: Node = bot["brain"] as Node
	brain.set("learned_move_enabled", true)
	brain.call("set_learned_move_action", best_action)
	if not _current.is_empty():
		var actions: Dictionary = _current["predicted_actions"] as Dictionary
		var key := str(best_action)
		actions[key] = int(actions.get(key, 0)) + 1


func _percentile(sorted_values: Array, fraction: float) -> float:
	if sorted_values.is_empty():
		return 0.0
	var index := clampi(int(float(sorted_values.size() - 1) * fraction), 0, sorted_values.size() - 1)
	return float(sorted_values[index])


func _frame_stats() -> Dictionary:
	var values := _frame_usecs.duplicate()
	values.sort()
	var total := 0
	for value in values:
		total += int(value)
	var count := maxi(1, values.size())
	return {
		"frames": values.size(),
		"mean_ms": snappedf(float(total) / float(count) / 1000.0, 0.001),
		"p50_ms": snappedf(_percentile(values, 0.50) / 1000.0, 0.001),
		"p95_ms": snappedf(_percentile(values, 0.95) / 1000.0, 0.001),
		"p99_ms": snappedf(_percentile(values, 0.99) / 1000.0, 0.001),
		"max_ms": snappedf(_percentile(values, 1.0) / 1000.0, 0.001),
	}


func _batch_stats(samples_usec: Array) -> Dictionary:
	var values: Array = samples_usec.duplicate()
	values.sort()
	if values.is_empty():
		return {"calls": 0}
	var total := 0.0
	for value in values:
		total += float(value)
	return {
		"calls": values.size(),
		"mean_ms": snappedf(total / float(values.size()) / 1000.0, 0.004),
		"p50_ms": snappedf(_percentile(values, 0.50) / 1000.0, 0.004),
		"p95_ms": snappedf(_percentile(values, 0.95) / 1000.0, 0.004),
		"max_ms": snappedf(_percentile(values, 1.0) / 1000.0, 0.004),
	}


func _on_round_ended(winner: String, reason: String) -> void:
	if _current.is_empty():
		return
	var ai_profile: Dictionary = AiProfile.snapshot()
	var timers: Dictionary = ai_profile.get("timers_usec", {}) as Dictionary
	var timers_ms := {}
	for key in timers:
		timers_ms[key] = snappedf(float(timers[key]) / 1000.0, 0.001)
	_current["winner"] = winner
	_current["reason"] = reason
	_current["planted"] = (
		String(_round_manager.call("get_state_name")) == "Bomb Planted"
		or reason in ["BOMB EXPLODED", "BOMB DEFUSED"]
	)
	_current["bomb_site"] = String(_round_manager.get("bomb_site"))
	_current["time_left"] = snappedf(float(_round_manager.get("time_remaining")), 0.1)
	_current["frame_stats"] = _frame_stats()
	_current["batch_inference_ms"] = _batch_stats(_pending_batch_usecs)
	_current["learned_distance_m"] = snappedf(_learned_distance, 0.01)
	_current["ai_counters"] = ai_profile.get("counters", {})
	_current["ai_timers_ms"] = timers_ms
	var bots: Array = []
	for node in get_nodes_in_group("combat_actors"):
		var brain := node.get_node_or_null("TacticalBotBrain")
		if brain == null or not bool(brain.get("enabled")):
			continue
		var snap: Dictionary = brain.call("get_snapshot")
		var entry := {
			"name": String(node.get("display_name")),
			"team": String(node.get("team")),
			"alive": not bool(node.get("is_dead")),
			"state": String(snap.get("state", "")),
			"decision_switches": int(snap.get("decision_switches", 0)),
			"behavior_switches": int(snap.get("behavior_switches", 0)),
			"execution_failures": snap.get("execution_failures", {}).duplicate(true),
			"execution_successes": int(snap.get("execution_successes", 0)),
			"learned_move_enabled": bool(snap.get("learned_move_enabled", false)),
			"learned_actions_applied": int(snap.get("learned_actions_applied", 0)),
			"learned_fallbacks": int(snap.get("learned_fallbacks", 0)),
			"plan_stale_count": int(snap.get("plan_stale_count", 0)),
			"blocked_repeat_cycles": int(snap.get("blocked_repeat_cycles", 0)),
			"shots": int(snap.get("shots", 0)),
		}
		if String(node.get("display_name")) == _learned_name:
			entry["is_learned_target"] = true
		bots.append(entry)
	_current["bots"] = bots
	_rounds.append(_current.duplicate(true))
	_current = {}
