extends SceneTree
## R62-B 8 Hz movement trajectory collector.
##
## Runs a real Gatehouse/real-map match with the current rule AI (both new-AI
## switches enabled for this feasibility dataset) and records one JSONL row
## per live bot per 8 Hz sample:
##   * legal: own state, same-team actors, BotPerception legal memory,
##     BotMapSemantics static space, current task/plan context
##   * intent: the actual movement command issued by TacticalBotBrain
##     (16 directions x slow/fast + stay; blocked motion never changes the
##     intent label)
##   * motion: actual displacement/velocity over the next 8 Hz interval plus
##     collision/wall/slide results, kept separate from intent
##   * audit: hidden-enemy count; oracle is a clearly separated top-level
##     audit-only field that feature extraction never reads
##
## Usage:
##   godot --headless --fixed-fps 60 --path <repo> \
##     --script tools/authoring/probe_move_dataset.gd -- \
##     <out.jsonl> <level-id> <seed> <rounds> [max_wall_seconds]

const BotMoveObservationScript = preload("res://scripts/ai/BotMoveObservation.gd")
const LearnedMovePolicyScript = preload("res://scripts/ai/LearnedMovePolicy.gd")
const MAX_DEFAULT_WALL_SECONDS := 420.0
const SAMPLE_FRAMES := 7.5  # 60 Hz / 8 Hz

var _main: Node3D
var _round_manager: Node
var _game: Node
var _level_id := ""
var _seed := 1
var _max_rounds := 1
var _max_wall_seconds := MAX_DEFAULT_WALL_SECONDS
var _started_ms := 0
var _sim_time := 0.0
var _frame := 0
var _sample_accum := 0.0
var _step := 0
var _rounds_completed := 0
var _records_written := 0
var _finished := false
var _output_path := ""
var _file: FileAccess
var _pending: Dictionary = {}
var _collision_accum: Dictionary = {}
var _action_counts: Dictionary = {}
var _kind_counts: Dictionary = {}
var _round_serial := 0
var _meta := {}


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() < 4:
		push_error("usage: <out.jsonl> <level-id> <seed> <rounds> [max_wall_seconds]")
		quit(1)
		return
	_output_path = args[0]
	_level_id = args[1]
	_seed = int(args[2])
	_max_rounds = maxi(1, int(args[3]))
	if args.size() > 4:
		_max_wall_seconds = maxf(30.0, float(args[4]))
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
	_main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(_main)
	current_scene = _main
	for _i in range(5):
		await physics_frame
	var option := {
		"id": _level_id, "name": _level_id, "preview": "",
		"description": "R62-B move dataset", "recommended_use": "trajectory collection",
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
	_file = FileAccess.open(_output_path, FileAccess.WRITE)
	if _file == null:
		push_error("cannot write " + _output_path)
		quit(1)
		return
	_round_manager = root.get_node("RoundManager")
	_round_manager.connect("round_ended", _on_round_ended)
	_round_serial = int(_round_manager.get("round_serial"))
	_meta = {
		"schema": 1, "kind": "move_dataset",
		"level": _level_id, "seed": _seed,
		"match_id": "%s-seed%d" % [_level_id, _seed],
		"rounds_requested": _max_rounds,
		"sample_hz": 8.0, "sample_frames": SAMPLE_FRAMES,
		"engine_version": Engine.get_version_info().string,
		"teacher": "rule_ai(both switches, normal difficulty, mixed personalities)",
		"feature_dim": LearnedMovePolicyScript.FEATURE_DIM,
		"action_count": LearnedMovePolicyScript.ACTION_COUNT,
	}
	await _physics_step(10)
	while not _finished:
		await physics_frame
		_physics_step_once()
		if Time.get_ticks_msec() - _started_ms > int(_max_wall_seconds * 1000.0):
			_finished = true
			_meta["stopped_by_wall_limit"] = true
			break
		if not _game.match_active:
			_finished = true
			break
	if _file != null:
		_file.close()
	_meta["records"] = _records_written
	_meta["rounds_completed"] = _rounds_completed
	_meta["steps"] = _step
	_meta["action_counts"] = _action_counts
	_meta["kind_counts"] = _kind_counts
	_meta["wall_s"] = snappedf(float(Time.get_ticks_msec() - _started_ms) / 1000.0, 0.01)
	var meta_file := FileAccess.open(_output_path + ".meta.json", FileAccess.WRITE)
	if meta_file != null:
		meta_file.store_string(JSON.stringify(_meta, "\t"))
		meta_file.close()
	print("MOVE_DATASET_OK records=", _records_written, " rounds=", _rounds_completed)
	quit(0)


func _physics_step(frames: int) -> void:
	for _i in range(frames):
		await physics_frame
		_physics_step_once()


func _physics_step_once() -> void:
	if _finished:
		return
	_sim_time += 1.0 / 60.0
	_frame += 1
	var live_phase := _round_is_live()
	if not live_phase:
		# Freeze/warmup/round-end stand-still frames are not movement behavior.
		_pending.clear()
		_collision_accum.clear()
		return
	_accumulate_collisions()
	var serial := int(_round_manager.get("round_serial"))
	if serial != _round_serial:
		_round_serial = serial
		_pending.clear()
		_collision_accum.clear()
	_sample_accum += 1.0
	if _sample_accum >= SAMPLE_FRAMES:
		_sample_accum -= SAMPLE_FRAMES
		_capture_sample()


func _round_is_live() -> bool:
	if _round_manager == null:
		return false
	var state_value := int(_round_manager.get("state"))
	# RoundState.LIVE == 2, RoundState.BOMB_PLANTED == 3.
	return state_value == 2 or state_value == 3


func _accumulate_collisions() -> void:
	for node in get_nodes_in_group("combat_actors"):
		if not node is CharacterBody3D:
			continue
		var actor := node as CharacterBody3D
		var brain := actor.get_node_or_null("TacticalBotBrain")
		if brain == null or not bool(brain.get("enabled")) or bool(actor.get("is_dead")):
			continue
		var id := actor.get_instance_id()
		if not _collision_accum.has(id):
			_collision_accum[id] = {
				"wall_frames": 0, "slide_events": 0, "max_slide_collisions": 0,
			}
		var entry: Dictionary = _collision_accum[id] as Dictionary
		entry["ended_on_wall"] = actor.is_on_wall()
		if actor.is_on_wall():
			entry["wall_frames"] = int(entry.get("wall_frames", 0)) + 1
		var slide_count := actor.get_slide_collision_count() if actor.has_method("get_slide_collision_count") else 0
		if slide_count > 0:
			entry["slide_events"] = int(entry.get("slide_events", 0)) + 1
			entry["max_slide_collisions"] = maxi(int(entry.get("max_slide_collisions", 0)), slide_count)


func _capture_sample() -> void:
	var live: Dictionary = {}
	for node in get_nodes_in_group("combat_actors"):
		if not node is CharacterBody3D:
			continue
		var actor := node as CharacterBody3D
		var brain := actor.get_node_or_null("TacticalBotBrain")
		if brain == null or not bool(brain.get("enabled")) or bool(actor.get("is_dead")):
			continue
		live[actor.get_instance_id()] = {"actor": actor, "brain": brain}
	# Flush the previous sample for bots still alive with a valid interval.
	for id_variant in _pending.keys():
		var id := int(id_variant)
		if not live.has(id):
			_pending.erase(id_variant)
			continue
		var pending: Dictionary = _pending[id_variant] as Dictionary
		var actor: CharacterBody3D = (live[id] as Dictionary)["actor"] as CharacterBody3D
		var dt := _sim_time - float(pending.get("time", _sim_time))
		if dt <= 0.001:
			continue
		var from_pos: Vector3 = pending.get("position", actor.global_position) as Vector3
		var to_pos := actor.global_position
		var record: Dictionary = pending.get("record", {}) as Dictionary
		record["motion"] = _finalize_motion(pending, from_pos, to_pos, dt)
		_record_write(record)
		_pending.erase(id_variant)
	# Capture the new sample state for each live bot.
	for id_variant in live.keys():
		var id := int(id_variant)
		var info: Dictionary = live[id] as Dictionary
		var actor: CharacterBody3D = info["actor"] as CharacterBody3D
		var brain: Node = info["brain"] as Node
		var legal: Dictionary = BotMoveObservationScript.build_legal(brain, actor, _level_id)
		var oracle: Dictionary = BotMoveObservationScript.build_oracle(actor)
		var audit: Dictionary = BotMoveObservationScript.count_hidden_enemies(brain, actor)
		audit["oracle_actor_count"] = (oracle.get("actors", []) as Array).size()
		audit["legal_teammate_count"] = (legal.get("teammates", []) as Array).size()
		var raw_intent: Dictionary = brain.call("get_move_intent") as Dictionary
		var raw_direction: Vector3 = raw_intent.get("direction", Vector3.ZERO) as Vector3
		var raw_speed := float(raw_intent.get("speed", 0.0))
		var move_speed := float(brain.get("move_speed"))
		var encoded: Dictionary = LearnedMovePolicyScript.encode_action(raw_direction, raw_speed, move_speed)
		encoded["kind"] = String(raw_intent.get("kind", "stay"))
		encoded["crouching"] = bool(raw_intent.get("crouching", false))
		encoded["walking"] = bool(raw_intent.get("walking", false))
		encoded["raw_direction"] = [snappedf(raw_direction.x, 0.001), snappedf(raw_direction.z, 0.001)]
		encoded["raw_speed"] = snappedf(raw_speed, 0.001)
		encoded["move_speed"] = snappedf(move_speed, 0.001)
		var record := {
			"schema": 1,
			"match_id": "%s-seed%d" % [_level_id, _seed],
			"seed": _seed,
			"round": int(_round_manager.get("round_serial")),
			"step": _step,
			"frame": _frame,
			"sim_time": snappedf(_sim_time, 0.001),
			"sample_hz": 8.0,
			"level": _level_id,
			"actor_name": String(actor.get("display_name")),
			"actor_team": String(actor.get("team")),
			"legal": legal,
			"intent": encoded,
			"audit": audit,
			"oracle": oracle,
		}
		_pending[id] = {
			"record": record,
			"position": actor.global_position,
			"time": _sim_time,
			"intent": encoded,
			"actor_id": id,
		}
	_step += 1
	_collision_accum.clear()


func _finalize_motion(pending: Dictionary, from_pos: Vector3, to_pos: Vector3, dt: float) -> Dictionary:
	var intent: Dictionary = pending.get("intent", {}) as Dictionary
	var stay := bool(intent.get("stay", true))
	var speed := float(intent.get("speed", 0.0))
	var delta := to_pos - from_pos
	var horizontal := Vector2(delta.x, delta.z).length()
	var expected := 0.0 if stay else speed * dt
	var progress_ratio: Variant = snappedf(horizontal / maxf(expected, 0.001), 0.001) if expected > 0.05 else null
	var blocked := (not stay) and expected > 0.05 and float(progress_ratio) < 0.35
	var actor_id := int(pending.get("actor_id", 0))
	var collisions: Dictionary = _collision_accum.get(actor_id, {}) as Dictionary
	return {
		"from": [snappedf(from_pos.x, 0.001), snappedf(from_pos.y, 0.001), snappedf(from_pos.z, 0.001)],
		"to": [snappedf(to_pos.x, 0.001), snappedf(to_pos.y, 0.001), snappedf(to_pos.z, 0.001)],
		"dt": snappedf(dt, 0.001),
		"displacement": [snappedf(delta.x, 0.001), snappedf(delta.y, 0.001), snappedf(delta.z, 0.001)],
		"displacement_horizontal": snappedf(horizontal, 0.001),
		"displacement_3d": snappedf(delta.length(), 0.001),
		"average_speed": snappedf(horizontal / maxf(dt, 0.001), 0.001),
		"expected_distance": snappedf(expected, 0.001),
		"progress_ratio": progress_ratio,
		"collision": {
			"wall_frames": int(collisions.get("wall_frames", 0)),
			"slide_events": int(collisions.get("slide_events", 0)),
			"max_slide_collisions": int(collisions.get("max_slide_collisions", 0)),
			"ended_on_wall": bool(collisions.get("ended_on_wall", false)),
			"blocked": blocked,
		},
	}


func _record_write(record: Dictionary) -> void:
	if _file == null:
		return
	_file.store_line(JSON.stringify(record))
	_records_written += 1
	var action := str(int((record.get("intent", {}) as Dictionary).get("action", 0)))
	_action_counts[action] = int(_action_counts.get(action, 0)) + 1
	var kind := String((record.get("intent", {}) as Dictionary).get("kind", "stay"))
	_kind_counts[kind] = int(_kind_counts.get(kind, 0)) + 1


func _on_round_ended(_winner: String, _reason: String) -> void:
	_rounds_completed += 1
	_pending.clear()
	_collision_accum.clear()
	if _rounds_completed >= _max_rounds:
		_finished = true
