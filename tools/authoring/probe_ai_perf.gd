extends SceneTree
## P2 AI performance / behaviour probe.
##
## Runs the same real match as probe_match_rounds with AiProfile enabled and
## records per round:
##   * module timers/counters (brain tick, perception, decision, navigation,
##     map semantics, combat, team plan) and path/ray/probe query counts
##   * per-physics-frame wall time P50/P95/P99/max (ms)
##   * acquisition-to-shot, damage-to-decision and plan-to-decision latency
##     measured in simulation time
##   * decision switches, execution failures, plan_stale, task successes and
##     blocked-point lock/clear/repeat counters
##
## Usage:
##   godot --headless --fixed-fps 60 --path <repo> \
##     --script tools/authoring/probe_ai_perf.gd -- \
##     <out.json> <level-id> <t_on|t_off> <ct_on|ct_off> <seed> <rounds> [decision_on] [difficulty] [personality_mode] [personality] [weapon_preference] [local_avoidance_mode] [observation_mode]

const AiProfile = preload("res://scripts/ai/AiProfile.gd")
const MAX_WALL_SECONDS := 1100

var _main: Node3D
var _sandbox: Node
var _round_manager: Node
var _game: Node
var _rounds: Array = []
var _current: Dictionary = {}
var _last_frame_usec := 0
var _frame_usecs: Array[int] = []
var _started := 0
var _view_sample_counter := 0
var _view_trackers: Dictionary = {}
var _view_totals: Dictionary = {}
var _team_sample_counter := 0
var _team_clock := 0.0
var _team_diag: Dictionary = {}
var _team_plan_prev: Dictionary = {}
var _team_bot_stats: Dictionary = {}


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() < 6:
		push_error("usage: <out.json> <level-id> <t_on|t_off> <ct_on|ct_off> <seed> <rounds> [decision_on]")
		quit(1)
		return
	var output: String = args[0]
	var level_id: String = args[1]
	var t_on: bool = args[2] == "t_on"
	var ct_on: bool = args[3] == "ct_on"
	var seed: int = int(args[4])
	var max_rounds: int = maxi(1, int(args[5]))
	var decision_on: bool = args.size() > 6 and args[6] == "decision_on"
	var difficulty: String = args[7] if args.size() > 7 else "normal"
	var personality_mode: String = args[8] if args.size() > 8 else "off"
	var personality: String = args[9] if args.size() > 9 else "assault"
	var weapon_preference: Array = []
	if args.size() > 10 and not String(args[10]).is_empty():
		weapon_preference = Array(String(args[10]).split(",", false))
	var local_avoidance_mode: String = args[11] if args.size() > 11 else "improved"
	var observation_mode: String = args[12] if args.size() > 12 else "off"
	Engine.physics_ticks_per_second = 60
	_started = Time.get_ticks_msec()
	_game = root.get_node("GameState")
	_game.set("match_serial", seed - 1)
	_game.set("team_brain_enabled", t_on or ct_on)
	_game.set("team_brain_t_enabled", t_on)
	_game.set("team_brain_ct_enabled", ct_on)
	_game.set("bot_decision_enabled", decision_on)
	_game.set("bot_difficulty", difficulty)
	_game.set("bot_personality_mode", personality_mode)
	_game.set("bot_personality", personality)
	_game.set("bot_weapon_preference", weapon_preference)
	_game.set("local_avoidance_mode", local_avoidance_mode)
	_game.set("bot_observation_mode", observation_mode)
	AiProfile.enabled = true
	AiProfile.reset()

	_main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(_main)
	current_scene = _main
	for _i in range(5):
		await physics_frame

	var option := {
		"id": level_id, "name": level_id, "preview": "",
		"description": "P2 AI performance probe", "recommended_use": "scheduling comparison",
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
	if _sandbox.has_signal("ai_shot"):
		_sandbox.connect("ai_shot", _on_ai_shot)
	_round_manager = root.get_node("RoundManager")
	_round_manager.connect("round_ended", _on_round_ended)
	_begin_round_record()
	await _advance(10)

	var last_serial := int(_round_manager.get("round_serial"))
	while _rounds.size() < max_rounds:
		await physics_frame
		var now := Time.get_ticks_usec()
		if _last_frame_usec > 0:
			var delta_usec := now - _last_frame_usec
			if not _current.is_empty():
				_frame_usecs.append(delta_usec)
		_last_frame_usec = now
		_sample_view_tracking(1.0 / 60.0)
		_sample_team_diagnostics()
		if Time.get_ticks_msec() - _started > MAX_WALL_SECONDS * 1000:
			_current["stopped_by_wall_limit"] = true
			break
		if not _game.match_active:
			break
		var serial := int(_round_manager.get("round_serial"))
		if serial != last_serial:
			last_serial = serial
			_begin_round_record()

	var report := {
		"schema": 1,
		"kind": "ai_perf",
		"level": level_id,
		"t_on": t_on,
		"ct_on": ct_on,
		"seed": seed,
		"decision_on": decision_on,
		"difficulty": difficulty,
		"personality_mode": personality_mode,
		"personality": personality,
		"weapon_preference": weapon_preference,
		"local_avoidance_mode": local_avoidance_mode,
		"observation_mode": observation_mode,
		"rounds_requested": max_rounds,
		"rounds": _rounds,
	}
	var file := FileAccess.open(output, FileAccess.WRITE)
	if file == null:
		push_error("cannot write " + output)
		quit(1)
		return
	file.store_string(JSON.stringify(report, "\t"))
	file.close()
	print("AI_PERF_OK rounds=", _rounds.size(), " decision_on=", decision_on)
	quit(0)


func _advance(frames: int) -> void:
	for _i in range(frames):
		await physics_frame


func _begin_round_record() -> void:
	AiProfile.reset()
	_frame_usecs.clear()
	_last_frame_usec = 0
	_view_sample_counter = 0
	_view_trackers.clear()
	_view_totals = {
		"samples": 0,
		"abs_rate_sum": 0.0,
		"max_abs_rate": 0.0,
		"fixation_samples": 0,
		"reversals": 0,
		"mode_counts": {},
		"target_counts": {},
		"style_samples": {},
	}
	_team_sample_counter = 0
	_team_clock = 0.0
	_team_plan_prev = {}
	_team_bot_stats = {}
	_team_diag = {
		"samples": 0,
		"order_active_samples": 0,
		"order_inactive_samples": 0,
		"order_unsynced_samples": 0,
		"order_role_mismatch_samples": 0,
		"order_site_mismatch_samples": 0,
		"order_target_mismatch_samples": 0,
		"order_conflict_samples": 0,
		"carrier_conflict_samples": 0,
		"carrier_without_plant_order_samples": 0,
		"support_fight_samples": 0,
		"roles_seen": {},
		"plans": {
			"T": _new_team_plan_diag(),
			"CT": _new_team_plan_diag(),
		},
		"plant_transition": {
			"planted": false,
			"plant_at": -1.0,
			"plant_site": "",
			"ct_first_retake_at": -1.0,
			"ct_retake_count": 0,
			"ct_save_count": 0,
		},
	}
	_current = {
		"serial": int(_round_manager.get("round_serial")),
		"frame_count": 0,
		"combat": {
			"shots": 0, "hitting_shots": 0, "hits": 0, "damage": 0,
			"kills": 0, "headshots": 0,
			"by_team": {"T": {}, "CT": {}},
			"by_shooter": {},
		},
	}


func _sample_view_tracking(_physics_delta: float) -> void:
	if _current.is_empty():
		return
	_view_sample_counter += 1
	if _view_sample_counter % 6 != 0:
		return
	var sample_dt := 0.1
	for node in get_nodes_in_group("combat_actors"):
		var brain := node.get_node_or_null("TacticalBotBrain")
		if brain == null or not bool(brain.get("enabled")) or bool(node.get("is_dead")):
			continue
		var view: Variant = brain.get("_view")
		if view == null:
			continue
		var actor_id := node.get_instance_id()
		var yaw := float(view.yaw)
		var mode := String(view.mode)
		var target := String(view.attention_target)
		var style := String(view.observation_style)
		if style.is_empty():
			style = "classic"
		if not _view_trackers.has(actor_id):
			_view_trackers[actor_id] = {
				"prev_yaw": yaw,
				"last_sign": 0,
				"fixation_streak": 0,
				"samples": 0,
			}
			continue
		var mode_counts: Dictionary = _view_totals["mode_counts"] as Dictionary
		mode_counts[mode] = int(mode_counts.get(mode, 0)) + 1
		var target_counts: Dictionary = _view_totals["target_counts"] as Dictionary
		var target_key := target if not target.is_empty() else mode
		target_counts[target_key] = int(target_counts.get(target_key, 0)) + 1
		var style_samples: Dictionary = _view_totals["style_samples"] as Dictionary
		style_samples[style] = int(style_samples.get(style, 0)) + 1
		var tracker: Dictionary = _view_trackers[actor_id] as Dictionary
		var previous_yaw := float(tracker.get("prev_yaw", yaw))
		var change := wrapf(yaw - previous_yaw, -PI, PI)
		var abs_rate := absf(change) / sample_dt
		tracker["prev_yaw"] = yaw
		tracker["samples"] = int(tracker.get("samples", 0)) + 1
		_view_totals["samples"] = int(_view_totals.get("samples", 0)) + 1
		_view_totals["abs_rate_sum"] = float(_view_totals.get("abs_rate_sum", 0.0)) + abs_rate
		_view_totals["max_abs_rate"] = maxf(
			float(_view_totals.get("max_abs_rate", 0.0)), abs_rate
		)
		var sign_value := 0
		if abs_rate > 0.05:
			sign_value = 1 if change > 0.0 else -1
		if sign_value != 0:
			var last_sign := int(tracker.get("last_sign", 0))
			if last_sign != 0 and sign_value != last_sign:
				_view_totals["reversals"] = int(_view_totals.get("reversals", 0)) + 1
			tracker["last_sign"] = sign_value
		if abs_rate < 0.08:
			_view_totals["fixation_samples"] = int(_view_totals.get("fixation_samples", 0)) + 1
			tracker["fixation_streak"] = int(tracker.get("fixation_streak", 0)) + 1
		elif int(tracker.get("fixation_streak", 0)) > 0:
			_close_fixation_segment(tracker)
	# Open fixation segments are closed when the round summary is built.


func _close_fixation_segment(tracker: Dictionary) -> void:
	var streak := int(tracker.get("fixation_streak", 0))
	if streak <= 0:
		return
	tracker["fixation_streak"] = 0
	var segments: Array = _view_totals.get("fixation_segment_seconds", []) as Array
	segments.append(float(streak) * 0.1)
	_view_totals["fixation_segment_seconds"] = segments


func _view_continuity_summary() -> Dictionary:
	for tracker_variant in _view_trackers.values():
		_close_fixation_segment(tracker_variant as Dictionary)
	var segments: Array = _view_totals.get("fixation_segment_seconds", []) as Array
	var segment_total := 0.0
	var longest := 0.0
	for value in segments:
		segment_total += float(value)
		longest = maxf(longest, float(value))
	var samples := int(_view_totals.get("samples", 0))
	var duration := float(samples) * 0.1
	var mode_fraction := {}
	var mode_counts: Dictionary = _view_totals.get("mode_counts", {}) as Dictionary
	for key in mode_counts:
		mode_fraction[key] = snappedf(float(mode_counts[key]) / maxf(1.0, float(samples)), 0.001)
	var target_fraction := {}
	var target_counts: Dictionary = _view_totals.get("target_counts", {}) as Dictionary
	for key in target_counts:
		target_fraction[key] = snappedf(float(target_counts[key]) / maxf(1.0, float(samples)), 0.001)
	return {
		"bots": _view_trackers.size(),
		"samples": samples,
		"sample_hz": 10.0,
		"mean_abs_turn_rate": snappedf(
			float(_view_totals.get("abs_rate_sum", 0.0)) / maxf(1.0, float(samples)), 0.001
		),
		"max_abs_turn_rate": snappedf(float(_view_totals.get("max_abs_rate", 0.0)), 0.001),
		"fixation_fraction": snappedf(
			float(_view_totals.get("fixation_samples", 0)) / maxf(1.0, float(samples)), 0.001
		),
		"fixation_segments": segments.size(),
		"mean_fixation_seconds": snappedf(
			segment_total / maxf(1.0, float(segments.size())), 0.001
		),
		"longest_fixation_seconds": snappedf(longest, 0.001),
		"direction_reversals_per_second": snappedf(
			float(_view_totals.get("reversals", 0)) / maxf(0.1, duration), 0.001
		),
		"mode_fraction": mode_fraction,
		"target_fraction": target_fraction,
		"style_samples": (_view_totals.get("style_samples", {}) as Dictionary).duplicate(true),
	}


func _new_team_plan_diag() -> Dictionary:
	return {
		"initial_version": 0,
		"initial_reason": "",
		"initial_orders": {},
		"version_changes": 0,
		"changes_after_plant": 0,
		"min_change_interval": -1.0,
		"last_at": -1.0,
		"reason_counts": {},
		"changes": [],
	}


func _team_profile_summary(brain: Node) -> Dictionary:
	var profile: Dictionary = brain.get("bot_profile") as Dictionary
	return {
		"difficulty": String(profile.get("difficulty", "")),
		"personality": String(profile.get("personality", "neutral")),
		"personality_mode": String(profile.get("personality_mode", "off")),
		"aggression": float(profile.get("aggression", 0.5)),
		"patience": float(profile.get("patience", 0.5)),
		"teamwork": float(profile.get("teamwork", 0.5)),
		"observation_style": String(profile.get("observation_style", "")),
	}


func _compact_orders(orders: Dictionary) -> Dictionary:
	var out := {}
	for id in orders:
		var order: Dictionary = orders[id] as Dictionary
		out[str(int(id))] = {
			"role": String(order.get("role", "")),
			"site": String(order.get("site", "")),
		}
	return out


func _sample_team_diagnostics() -> void:
	if _current.is_empty():
		return
	_team_sample_counter += 1
	if _team_sample_counter % 6 != 0:
		return
	if not bool(_game.get("team_brain_enabled")):
		return
	_team_clock += 0.1
	_team_diag["samples"] = int(_team_diag.get("samples", 0)) + 1
	var planted := String(_round_manager.call("get_state_name")) == "Bomb Planted"
	var transition: Dictionary = _team_diag["plant_transition"] as Dictionary
	if planted and not bool(transition.get("planted", false)):
		transition["planted"] = true
		transition["plant_at"] = snappedf(_team_clock, 0.1)
		transition["plant_site"] = String(_round_manager.get("bomb_site"))
	var alive_by_team := {"T": {}, "CT": {}}
	var alive_carriers := {"T": [], "CT": []}
	var actor_rows: Array = []
	for node in get_nodes_in_group("combat_actors"):
		if not node is CharacterBody3D:
			continue
		var brain := node.get_node_or_null("TacticalBotBrain")
		if brain == null or not bool(brain.get("enabled")) or bool(node.get("is_dead")):
			continue
		var team := String(node.get("team"))
		if not alive_by_team.has(team):
			continue
		var actor_id := node.get_instance_id()
		(alive_by_team[team] as Dictionary)[actor_id] = true
		if bool(brain.get("bomb_carrier")):
			(alive_carriers[team] as Array).append(actor_id)
		actor_rows.append({
			"node": node,
			"brain": brain,
			"team": team,
			"id": actor_id,
		})
	var plan_snapshots := {}
	for team in ["T", "CT"]:
		var plan: Variant = _sandbox.get("_t_plan" if team == "T" else "_ct_plan")
		if plan == null:
			continue
		var snap: Dictionary = plan.call("snapshot")
		plan_snapshots[team] = snap
		var pd: Dictionary = (_team_diag["plans"] as Dictionary)[team] as Dictionary
		var version := int(snap.get("version", 0))
		var reason := String(snap.get("reason", ""))
		var orders: Dictionary = snap.get("orders", {}) as Dictionary
		var previous: Dictionary = _team_plan_prev.get(team, {}) as Dictionary
		var prev_version := int(previous.get("version", 0))
		if prev_version == 0:
			pd["initial_version"] = version
			pd["initial_reason"] = reason
			pd["initial_orders"] = _compact_orders(orders)
			_team_plan_prev[team] = {"version": version}
		elif version != prev_version:
			var delta := version - prev_version
			pd["version_changes"] = int(pd.get("version_changes", 0)) + delta
			var reasons: Dictionary = pd["reason_counts"] as Dictionary
			reasons[reason] = int(reasons.get(reason, 0)) + 1
			if bool(transition.get("planted", false)):
				pd["changes_after_plant"] = int(pd.get("changes_after_plant", 0)) + delta
			var last_at := float(pd.get("last_at", -1.0))
			if last_at >= 0.0:
				var interval := _team_clock - last_at
				var current_min := float(pd.get("min_change_interval", -1.0))
				if current_min < 0.0 or interval < current_min:
					pd["min_change_interval"] = snappedf(interval, 0.01)
			pd["last_at"] = _team_clock
			var alive_rows: Array = []
			for row in actor_rows:
				if String(row["team"]) != team:
					continue
				var row_node: CharacterBody3D = row["node"] as CharacterBody3D
				var row_brain: Node = row["brain"] as Node
				alive_rows.append({
					"name": String(row_node.get("display_name")),
					"state": str(row_brain.get("state")),
					"objective_role": String(row_brain.get("objective_role")),
					"plant_site": String(row_brain.get("plant_site_label")),
					"carrier": bool(row_brain.get("bomb_carrier")),
				})
			var change_log: Array = pd["changes"] as Array
			change_log.append({
				"at": snappedf(_team_clock, 0.1),
				"version": version,
				"delta": delta,
				"reason": reason,
				"phase": "planted" if planted else "live",
				"orders": _compact_orders(orders),
				"alive": alive_rows,
			})
			pd["changes"] = change_log
			_team_plan_prev[team] = {"version": version}
			if team == "CT" and planted and float(transition.get("ct_first_retake_at", -1.0)) < 0.0:
				var retake_count := 0
				var save_count := 0
				for id in orders:
					var order: Dictionary = orders[id] as Dictionary
					var order_role := String(order.get("role", ""))
					if order_role == "retake":
						retake_count += 1
					elif order_role == "save":
						save_count += 1
				if retake_count + save_count > 0:
					transition["ct_first_retake_at"] = snappedf(_team_clock, 0.1)
					transition["ct_retake_count"] = retake_count
					transition["ct_save_count"] = save_count
		if team == "T":
			var carrier_missing_plant_order := false
			for carrier_id in alive_carriers["T"] as Array:
				var carrier_order: Dictionary = orders.get(int(carrier_id), {}) as Dictionary
				if String(carrier_order.get("role", "")) != "plant":
					carrier_missing_plant_order = true
					break
			if carrier_missing_plant_order:
				_team_diag["carrier_without_plant_order_samples"] = (
					int(_team_diag.get("carrier_without_plant_order_samples", 0)) + 1
				)
	for row in actor_rows:
		var node: CharacterBody3D = row["node"] as CharacterBody3D
		var brain: Node = row["brain"] as Node
		var team := String(row["team"])
		if not plan_snapshots.has(team):
			continue
		var plan_version := int((plan_snapshots[team] as Dictionary).get("version", 0))
		var actor_id := int(row["id"])
		var stats: Dictionary = _team_bot_stats.get(actor_id, {}) as Dictionary
		if stats.is_empty():
			stats = {
				"team": team,
				"name": String(node.get("display_name")),
				"profile": _team_profile_summary(brain),
				"samples": 0,
				"order_active_samples": 0,
				"order_inactive_samples": 0,
				"order_unsynced_samples": 0,
				"order_role_mismatch_samples": 0,
				"order_site_mismatch_samples": 0,
				"order_target_mismatch_samples": 0,
				"order_conflict_samples": 0,
				"carrier_conflict_samples": 0,
				"roles_seen": {},
			}
			_team_bot_stats[actor_id] = stats
		stats["samples"] = int(stats.get("samples", 0)) + 1
		if not bool(brain.get("team_order_active")):
			stats["order_inactive_samples"] = int(stats.get("order_inactive_samples", 0)) + 1
			_team_diag["order_inactive_samples"] = int(_team_diag.get("order_inactive_samples", 0)) + 1
			continue
		stats["order_active_samples"] = int(stats.get("order_active_samples", 0)) + 1
		_team_diag["order_active_samples"] = int(_team_diag.get("order_active_samples", 0)) + 1
		var order_role := String(brain.get("team_order_role"))
		var order_site := String(brain.get("team_order_site"))
		var order_version := int(brain.get("team_order_version"))
		var objective_role := String(brain.get("objective_role"))
		var plant_site := String(brain.get("plant_site_label"))
		var roles_seen: Dictionary = stats["roles_seen"] as Dictionary
		roles_seen[order_role] = int(roles_seen.get(order_role, 0)) + 1
		stats["roles_seen"] = roles_seen
		var diag_roles: Dictionary = _team_diag["roles_seen"] as Dictionary
		diag_roles[order_role] = int(diag_roles.get(order_role, 0)) + 1
		_team_diag["roles_seen"] = diag_roles
		if order_role == "support_fight":
			_team_diag["support_fight_samples"] = int(_team_diag.get("support_fight_samples", 0)) + 1
		var unsynced := order_version != plan_version
		if unsynced:
			stats["order_unsynced_samples"] = int(stats.get("order_unsynced_samples", 0)) + 1
			_team_diag["order_unsynced_samples"] = int(_team_diag.get("order_unsynced_samples", 0)) + 1
		var expected_role := order_role
		if order_role == "save" or order_role == "reinforce":
			expected_role = "defend_site"
		elif order_role == "support_fight":
			expected_role = "support" if team == "T" else "defend_site"
		var role_mismatch := objective_role != expected_role
		if role_mismatch:
			stats["order_role_mismatch_samples"] = int(stats.get("order_role_mismatch_samples", 0)) + 1
			_team_diag["order_role_mismatch_samples"] = int(_team_diag.get("order_role_mismatch_samples", 0)) + 1
		var site_mismatch := (
			order_role in ["plant", "support", "diversion", "defend_site", "retake"]
			and order_site != ""
			and plant_site != order_site
		)
		if site_mismatch:
			stats["order_site_mismatch_samples"] = int(stats.get("order_site_mismatch_samples", 0)) + 1
			_team_diag["order_site_mismatch_samples"] = int(_team_diag.get("order_site_mismatch_samples", 0)) + 1
		var target_mismatch := false
		if order_role != "save":
			var order_target_value: Variant = brain.get("team_order_target")
			var objective_target_value: Variant = brain.get("objective_target")
			if order_target_value is Vector3 and objective_target_value is Vector3:
				var order_target := order_target_value as Vector3
				var objective_target := objective_target_value as Vector3
				if (
					order_target.is_finite()
					and objective_target.is_finite()
					and order_target.distance_to(objective_target) > 1.0
				):
					target_mismatch = true
		if target_mismatch:
			stats["order_target_mismatch_samples"] = int(stats.get("order_target_mismatch_samples", 0)) + 1
			_team_diag["order_target_mismatch_samples"] = int(_team_diag.get("order_target_mismatch_samples", 0)) + 1
		if unsynced or role_mismatch or site_mismatch or target_mismatch:
			stats["order_conflict_samples"] = int(stats.get("order_conflict_samples", 0)) + 1
			_team_diag["order_conflict_samples"] = int(_team_diag.get("order_conflict_samples", 0)) + 1
		if team == "T" and bool(brain.get("bomb_carrier")) and order_role != "plant":
			stats["carrier_conflict_samples"] = int(stats.get("carrier_conflict_samples", 0)) + 1
			_team_diag["carrier_conflict_samples"] = int(_team_diag.get("carrier_conflict_samples", 0)) + 1


func _new_combat_row() -> Dictionary:
	return {
		"shots": 0, "hitting_shots": 0, "hits": 0, "damage": 0,
		"kills": 0, "headshots": 0,
	}


func _add_combat_shot(row: Dictionary, result: Dictionary) -> void:
	row["shots"] = int(row.get("shots", 0)) + 1
	var damage_events: Array = result.get("damage_events", []) as Array
	if damage_events.is_empty():
		var single: Dictionary = result.get("damage_result", {}) as Dictionary
		if not single.is_empty():
			damage_events = [single]
	var hit_any := false
	for damage_variant in damage_events:
		var damage := damage_variant as Dictionary
		if not bool(damage.get("hit", false)):
			continue
		hit_any = true
		row["hits"] = int(row.get("hits", 0)) + 1
		row["damage"] = int(row.get("damage", 0)) + int(damage.get("damage", 0))
		if bool(damage.get("headshot", false)):
			row["headshots"] = int(row.get("headshots", 0)) + 1
		if bool(damage.get("killed", false)) and String(damage.get("target_team", "")) != String(result.get("shooter_team", "")):
			row["kills"] = int(row.get("kills", 0)) + 1
	if hit_any:
		row["hitting_shots"] = int(row.get("hitting_shots", 0)) + 1


func _on_ai_shot(result: Dictionary, _world_position: Vector3) -> void:
	if _current.is_empty():
		return
	var combat: Dictionary = _current["combat"] as Dictionary
	_add_combat_shot(combat, result)
	var team := String(result.get("shooter_team", ""))
	if team in ["T", "CT"]:
		var by_team: Dictionary = combat["by_team"] as Dictionary
		if not by_team.has(team):
			by_team[team] = _new_combat_row()
		_add_combat_shot(by_team[team] as Dictionary, result)
	var shooter_name := String(result.get("shooter_name", "Bot"))
	var shooter_key := "%s|%s" % [shooter_name, team]
	var by_shooter: Dictionary = combat["by_shooter"] as Dictionary
	if not by_shooter.has(shooter_key):
		by_shooter[shooter_key] = _new_combat_row()
	_add_combat_shot(by_shooter[shooter_key] as Dictionary, result)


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


func _on_round_ended(winner: String, reason: String) -> void:
	if _current.is_empty():
		return
	var ai_profile := AiProfile.snapshot()
	var timers: Dictionary = ai_profile.get("timers_usec", {}) as Dictionary
	var timers_ms := {}
	for key in timers:
		timers_ms[key] = snappedf(float(timers[key]) / 1000.0, 0.001)
	_current["winner"] = winner
	_current["reason"] = reason
	_current["planted"] = (
		String(_round_manager.call("get_state_name")) == "Bomb Planted"
		or reason in ["BOMB EXPLODED", "BOMB DEFUSED"]
		or bool(
			(_team_diag.get("plant_transition", {}) as Dictionary).get("planted", false)
		)
	)
	_current["bomb_site"] = String(_round_manager.get("bomb_site"))
	_current["time_left"] = snappedf(float(_round_manager.get("time_remaining")), 0.1)
	_current["frame_stats"] = _frame_stats()
	_current["view_continuity"] = _view_continuity_summary()
	_current["ai_counters"] = ai_profile.get("counters", {})
	_current["ai_timers_ms"] = timers_ms
	_current["ai_samples"] = ai_profile.get("samples", {})
	_current["team_diagnostics"] = _team_diag.duplicate(true)
	var combat_by_shooter: Dictionary = (_current.get("combat", {}) as Dictionary).get("by_shooter", {}) as Dictionary
	var bots: Array = []
	var emitted_stat_ids := {}
	for node in get_nodes_in_group("combat_actors"):
		var brain := node.get_node_or_null("TacticalBotBrain")
		if brain == null or not bool(brain.get("enabled")):
			continue
		var snap: Dictionary = brain.call("get_snapshot")
		var bot_name := String(node.get("display_name"))
		var bot_team := String(node.get("team"))
		var bot_combat: Dictionary = combat_by_shooter.get("%s|%s" % [bot_name, bot_team], {}) as Dictionary
		var actor_id := node.get_instance_id()
		var team_stats: Dictionary = _team_bot_stats.get(actor_id, {}) as Dictionary
		if not team_stats.is_empty():
			emitted_stat_ids[actor_id] = true
		bots.append({
			"name": bot_name,
			"team": bot_team,
			"alive": not bool(node.get("is_dead")),
			"state": String(snap.get("state", "")),
			"decision_switches": int(snap.get("decision_switches", 0)),
			"behavior_switches": int(snap.get("behavior_switches", 0)),
			"decision_actions": snap.get("decision_action", ""),
			"execution_failures": snap.get("execution_failures", {}).duplicate(true),
			"execution_successes": int(snap.get("execution_successes", 0)),
			"profile": snap.get("profile", {}),
			"actual_reaction_time": float(brain.get("reaction_time")),
			"actual_aim_acquisition_time": float(brain.get("aim_acquisition_time")),
			"actual_aim_tracking_time": float(brain.get("aim_tracking_time")),
			"actual_recoil_compensation": float(brain.get("recoil_compensation")),
			"observation_style": String(snap.get("observation_style", "")),
			"attention_target": String(snap.get("attention_target", "")),
			"view_mode": String(snap.get("view_mode", "")),
			"plan_stale_count": int(snap.get("plan_stale_count", 0)),
			"blocked_point_marks": int(snap.get("blocked_point_marks", 0)),
			"blocked_point_expiries": int(snap.get("blocked_point_expiries", 0)),
			"blocked_point_clears": int(snap.get("blocked_point_clears", 0)),
			"blocked_repeat_cycles": int(snap.get("blocked_repeat_cycles", 0)),
			"shots": int(snap.get("shots", 0)),
			"combat": bot_combat.duplicate(true),
			"perception_scans": int(snap.get("perception_scans", 0)),
			"decision_evaluations": int(snap.get("decision_evaluations", 0)),
			"route_replans": int(snap.get("route_replans", 0)),
			"team_order_role": String(brain.get("team_order_role")),
			"team_order_site": String(brain.get("team_order_site")),
			"team_order_version": int(brain.get("team_order_version")),
			"objective_role": String(brain.get("objective_role")),
			"plant_site_label": String(brain.get("plant_site_label")),
			"team_order_samples": int(team_stats.get("samples", 0)),
			"team_order_active_samples": int(team_stats.get("order_active_samples", 0)),
			"team_order_inactive_samples": int(team_stats.get("order_inactive_samples", 0)),
			"team_order_unsynced_samples": int(team_stats.get("order_unsynced_samples", 0)),
			"order_role_mismatch_samples": int(team_stats.get("order_role_mismatch_samples", 0)),
			"order_site_mismatch_samples": int(team_stats.get("order_site_mismatch_samples", 0)),
			"order_target_mismatch_samples": int(team_stats.get("order_target_mismatch_samples", 0)),
			"order_conflict_samples": int(team_stats.get("order_conflict_samples", 0)),
			"carrier_conflict_samples": int(team_stats.get("carrier_conflict_samples", 0)),
			"team_order_roles_seen": (team_stats.get("roles_seen", {}) as Dictionary).duplicate(true),
		})
	# Dead bots are released 0.8 s after death and leave the combat_actors
	# group; keep their accumulated order diagnostics instead of dropping
	# about a third of the samples from per-personality/team aggregation.
	for actor_id in _team_bot_stats:
		if emitted_stat_ids.has(int(actor_id)):
			continue
		var dead_stats: Dictionary = _team_bot_stats[actor_id] as Dictionary
		var dead_profile: Dictionary = dead_stats.get("profile", {}) as Dictionary
		var dead_name := String(dead_stats.get("name", ""))
		var dead_team := String(dead_stats.get("team", ""))
		var dead_combat: Dictionary = combat_by_shooter.get(
			"%s|%s" % [dead_name, dead_team], {}
		) as Dictionary
		bots.append({
			"name": dead_name,
			"team": dead_team,
			"alive": false,
			"state": "DEAD",
			"decision_switches": 0,
			"behavior_switches": 0,
			"decision_actions": "",
			"execution_failures": {},
			"execution_successes": 0,
			"profile": dead_profile.duplicate(true),
			"observation_style": String(dead_profile.get("observation_style", "")),
			"shots": int(dead_combat.get("shots", 0)),
			"combat": dead_combat.duplicate(true),
			"team_order_role": "",
			"team_order_site": "",
			"team_order_version": 0,
			"objective_role": "",
			"plant_site_label": "",
			"team_order_samples": int(dead_stats.get("samples", 0)),
			"team_order_active_samples": int(dead_stats.get("order_active_samples", 0)),
			"team_order_inactive_samples": int(dead_stats.get("order_inactive_samples", 0)),
			"team_order_unsynced_samples": int(dead_stats.get("order_unsynced_samples", 0)),
			"order_role_mismatch_samples": int(dead_stats.get("order_role_mismatch_samples", 0)),
			"order_site_mismatch_samples": int(dead_stats.get("order_site_mismatch_samples", 0)),
			"order_target_mismatch_samples": int(dead_stats.get("order_target_mismatch_samples", 0)),
			"order_conflict_samples": int(dead_stats.get("order_conflict_samples", 0)),
			"carrier_conflict_samples": int(dead_stats.get("carrier_conflict_samples", 0)),
			"team_order_roles_seen": (dead_stats.get("roles_seen", {}) as Dictionary).duplicate(true),
		})
	_current["bots"] = bots
	_rounds.append(_current.duplicate(true))
	_current = {}
