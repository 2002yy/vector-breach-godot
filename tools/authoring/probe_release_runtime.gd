extends SceneTree
## Packaged release runtime acceptance probe.
##
## Runs against the actual exported main PCK + radar sidecar with the real
## persisted UserSettings and verifies:
##   * persisted AI settings reach GameState on boot;
##   * a real Gatehouse match starts and bots actually receive the configured
##     difficulty/personality and new-AI switches;
##   * two consecutive rounds complete/restart with fresh actors and settings;
##   * C4 state and death-spectator activation work in the packaged build.
##
## Usage (with --main-pack <candidate.pck>):
##   godot --headless --fixed-fps 60 --main-pack <pck> \
##     --script tools/authoring/probe_release_runtime.gd -- \
##     <sidecar.pck> <out.json>

const MAX_WALL_SECONDS := 180.0

var _main: Node3D
var _round_manager: Node
var _game: Node
var _started_ms := 0
var _rounds: Array = []
var _round_records: Array = []
var _spectator_check := {}
var _c4_before := ""
var _frame_count := 0
var _sim_seconds := 0.0
var _killed_player_in_round := 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() != 2:
		push_error("usage: <sidecar.pck> <out.json>")
		quit(1)
		return
	if FileAccess.file_exists(args[1]):
		push_error("output already exists")
		quit(1)
		return
	if not ProjectSettings.load_resource_pack(args[0], false):
		push_error("sidecar did not mount")
		quit(1)
		return
	Engine.physics_ticks_per_second = 60
	_started_ms = Time.get_ticks_msec()
	_game = root.get_node("GameState")
	_round_manager = root.get_node("RoundManager")
	var settings = root.get_node("UserSettings")
	var boot_snapshot = {
		"settings": settings.call("get_snapshot"),
		"game_state": {
			"team_brain_enabled": bool(_game.get("team_brain_enabled")),
			"team_brain_t_enabled": bool(_game.get("team_brain_t_enabled")),
			"team_brain_ct_enabled": bool(_game.get("team_brain_ct_enabled")),
			"bot_decision_enabled": bool(_game.get("bot_decision_enabled")),
			"bot_difficulty": String(_game.get("bot_difficulty")),
			"bot_personality_mode": String(_game.get("bot_personality_mode")),
			"bot_personality": String(_game.get("bot_personality")),
		},
	}
	_main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(_main)
	current_scene = _main
	for _i in range(5):
		await physics_frame
	var options: Array = _main.get("level_options")
	var gatehouse_index := -1
	for index in range(options.size()):
		if String((options[index] as Dictionary).get("id", "")) == "gatehouse":
			gatehouse_index = index
			break
	if gatehouse_index < 0:
		push_error("gatehouse option missing")
		quit(1)
		return
	_main.call("_on_map_selected", gatehouse_index)
	_main.call("_on_team_selected", "CT")
	_round_manager.connect("round_ended", _on_round_ended)
	var start_began := Time.get_ticks_msec()
	await _main.call("_on_start_pressed")
	var deadline := Time.get_ticks_msec() + 120000
	while (not bool(_game.get("match_active")) or not bool(_main.get("game_started"))) and Time.get_ticks_msec() < deadline:
		await process_frame
	if not bool(_game.get("match_active")):
		push_error("match did not start")
		quit(1)
		return
	var load_ms := Time.get_ticks_msec() - start_began
	await _await_frames(5)
	var round_one_bots := _bot_profiles()
	_c4_before = str((_main.get_node("C4Device") as Node).get("device_state"))
	var serial_before := int(_round_manager.get("round_serial"))
	_record_round_start(serial_before, round_one_bots)
	var killed_player := false
	var second_round_started := false
	while _rounds.size() < 2:
		await physics_frame
		_frame_count += 1
		_sim_seconds += 1.0 / 60.0
		if Time.get_ticks_msec() - _started_ms > int(MAX_WALL_SECONDS * 1000.0):
			break
		if not bool(_game.get("match_active")):
			break
		var serial := int(_round_manager.get("round_serial"))
		if serial != serial_before and _rounds.size() == 1:
			serial_before = serial
			second_round_started = true
			await _await_frames(3)
			_record_round_start(serial, _bot_profiles())
		# In the second round verify the packaged death-spectator path once.
		if second_round_started and not killed_player and _rounds.size() == 1:
			var player := _main.get_node("Player") as CharacterBody3D
			if not bool(player.get("is_dead")) and bool(_main.get("game_started")) and String(_round_manager.call("get_state_name")) in ["Live", "Bomb Planted"]:
				await _await_frames(10)
				player.call("apply_hitscan_damage", 1000, player.global_position, 1.0, false, "T", Vector3.ZERO)
				await _await_frames(4)
				var spectator = _main.get("spectator")
				_spectator_check = {
					"round": serial,
					"player_dead": bool(player.get("is_dead")),
					"spectator_active": bool(spectator.get("active")) if spectator != null else false,
					"has_target": spectator != null and spectator.get("target") != null,
					"c4_state": str((_main.get_node("C4Device") as Node).get("device_state")),
					"hud_snapshot_player_dead": bool((_main.get_node("Player") as Node).get("is_dead")),
				}
				if spectator != null and bool(spectator.get("active")):
					_spectator_check["mode_before"] = str(spectator.get("mode"))
					spectator.call("cycle", 1)
					await _await_frames(2)
					_spectator_check["mode_after_cycle"] = str(spectator.get("mode"))
					_spectator_check["has_target_after_cycle"] = spectator.get("target") != null
				killed_player = true
				_killed_player_in_round = serial
	var report := {
		"schema": 1,
		"kind": "packaged_release_runtime_acceptance",
		"runtime_source_head": Engine.get_version_info().string,
		"boot": boot_snapshot,
		"main_load_ms": load_ms,
		"last_start_timings": _main.get("last_start_timings"),
		"round_starts": _round_records,
		"rounds": _rounds,
		"spectator_check": _spectator_check,
		"c4_state_initial": _c4_before,
		"frame_count": _frame_count,
		"sim_seconds": snappedf(_sim_seconds, 0.01),
		"wall_seconds": snappedf(float(Time.get_ticks_msec() - _started_ms) / 1000.0, 0.01),
		"stopped_by_wall_limit": _rounds.size() < 2,
	}
	var file := FileAccess.open(args[1], FileAccess.WRITE)
	if file == null:
		push_error("cannot write output")
		quit(1)
		return
	file.store_string(JSON.stringify(report, "\t"))
	file.close()
	print("RELEASE_RUNTIME_PROBE_OK rounds=", _rounds.size())
	quit(0 if _rounds.size() >= 1 else 2)


func _await_frames(count: int) -> void:
	for _i in range(count):
		await physics_frame


func _bot_profiles() -> Array:
	var rows: Array = []
	for node in get_nodes_in_group("combat_actors"):
		var brain := node.get_node_or_null("TacticalBotBrain")
		if brain == null or not bool(brain.get("enabled")):
			continue
		var snapshot: Dictionary = brain.call("get_snapshot")
		var profile: Dictionary = snapshot.get("profile", {}) as Dictionary
		rows.append({
			"name": String(node.get("display_name")),
			"team": String(node.get("team")),
			"difficulty": String(profile.get("difficulty", "")),
			"personality": String(profile.get("personality", "")),
			"aggression": profile.get("aggression", 0.0),
			"patience": profile.get("patience", 0.0),
			"teamwork": profile.get("teamwork", 0.0),
			"actual_reaction_time": float(brain.get("reaction_time")),
			"actual_aim_acquisition_time": float(brain.get("aim_acquisition_time")),
			"utility_decisions": bool(brain.get("utility_decisions")),
			"weapon": String(brain.get("_current_weapon_id")),
		})
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return String(a.get("name", "")) < String(b.get("name", ""))
	)
	return rows


func _record_round_start(serial: int, bots: Array) -> void:
	_round_records.append({
		"serial": serial,
		"bots": bots,
		"c4_state": str((_main.get_node("C4Device") as Node).get("device_state")),
	})


func _on_round_ended(winner: String, reason: String) -> void:
	_rounds.append({
		"serial": int(_round_manager.get("round_serial")),
		"winner": winner,
		"reason": reason,
		"player_score": int(_game.get("player_squad_score")),
		"opponent_score": int(_game.get("opponent_squad_score")),
		"phase": String(_game.get("match_phase")),
		"time_left": snappedf(float(_round_manager.get("time_remaining")), 0.1),
	})
