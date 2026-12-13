extends SceneTree
## R59-A dynamic plan probe: does the team plan actually re-assign targets?
##
## Boots a real match with `GameState.team_brain_enabled = true`, then drives
## three controlled events and records what the plan published:
##   1. initial split            -> every defender has a site order
##   2. two teammate reports     -> exactly one defender is reinforced
##   3. bomb planted at A        -> retake / save split by travel + defuse clock
## plus a short movement window proving the retaker walks toward the plant.
##
## Usage:
##   godot --headless --fixed-fps 60 --path <repo> \
##     --script tools/authoring/probe_team_plan_dynamic.gd -- <out.json> <level-id>

var _main: Node3D
var _sandbox: Node
var _round_manager: Node
var _samples: Array = []
var _marks: Array = []


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() < 2:
		push_error("usage: <out.json> <level-id>")
		quit(1)
		return
	var output: String = args[0]
	var level_id: String = args[1]
	Engine.physics_ticks_per_second = 60
	var game := root.get_node("GameState")
	game.set("team_brain_enabled", true)
	game.set("team_plan_version", 0)
	game.set("team_plan_snapshot", {})

	_main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(_main)
	current_scene = _main
	for _i in range(5):
		await physics_frame

	var option := {
		"id": level_id, "name": level_id, "preview": "",
		"description": "R59-A dynamic plan probe", "recommended_use": "plan comparison",
	}
	var options: Array = _main.get("level_options")
	options.append(option)
	_main.set("selected_level_index", options.size() - 1)
	_main.get_node("StartMenu").call("set_map_options", options, options.size() - 1)
	_main.call("_on_team_selected", "CT")
	await _main.call("_on_start_pressed")
	var deadline := Time.get_ticks_msec() + 180000
	while not game.match_active and Time.get_ticks_msec() < deadline:
		await process_frame
	if not game.match_active:
		push_error("match did not start")
		quit(1)
		return
	_sandbox = _main.get_node("CombatSandbox")
	_round_manager = root.get_node("RoundManager")
	_round_manager.call("set_live")
	await _advance(20)

	var ct_actors := _team_actors("CT")
	var site_targets := _site_targets(ct_actors)
	# Controlled baseline: re-seed the plan so an earlier real firefight report
	# cannot be credited to the injected intel below. This is a fixture reset,
	# not a production path.
	var plan: RefCounted = _sandbox.get("_ct_plan")
	var baseline_version := 1
	if plan != null:
		var members: Array = []
		for index in range(ct_actors.size()):
			var actor: CharacterBody3D = ct_actors[index]
			var actor_brain: Node = actor.get_node_or_null("TacticalBotBrain")
			members.append({
				"id": actor.get_instance_id(),
				# Controlled uneven split (3/1 for four bots) so the reinforcement
				# rule has a genuine gap to close; production uses the alternating
				# split from TeamBrain.
				"site": "A" if index < ct_actors.size() - 1 else "B",
				"role": "defend_site",
			})
		plan.call("configure", "CT")
		var seed_orders: Dictionary = plan.call("register_initial", members)
		_sandbox.call("_apply_plan_orders", "CT", {
			"orders": seed_orders, "version": baseline_version, "reason": "initial", "phase": "live",
		})
	var initial := _snapshot("initial")
	var initial_orders: Dictionary = initial.get("orders", {}) as Dictionary
	var counts := _site_counts(initial_orders)
	_mark("initial_assignment", initial, {"site_counts": counts})

	# --- 2. reinforcement on two genuine-shaped reports ---------------------
	var report_site := "A" if int(counts.get("A", 0)) <= int(counts.get("B", 0)) else "B"
	var report_target: Vector3 = site_targets.get(report_site, Vector3.ZERO)
	var spotter := _first_actor(ct_actors)
	if spotter != null:
		_sandbox.call("_on_actor_ai_spot", report_target + Vector3(0.5, 0.0, 0.5), "T", spotter)
		_sandbox.call("_on_actor_ai_spot", report_target + Vector3(1.0, 0.0, 0.0), "T", spotter)
	await _advance(90)
	var reinforced := _snapshot("reinforced")
	var reinforce_counts := _site_counts(reinforced.get("orders", {}) as Dictionary)
	_mark("reinforcement", reinforced, {
		"report_site": report_site,
		"site_counts": reinforce_counts,
		"orders_moved": _moved_orders(initial_orders, reinforced.get("orders", {}) as Dictionary),
		"version_delta": int(reinforced.get("version", 0)) - baseline_version,
	})

	# --- 3. plant: retake / save split by the clock -------------------------
	var bomb_target: Vector3 = site_targets.get("A", Vector3.ZERO)
	_round_manager.set("bomb_carried", true)
	_round_manager.call("plant_bomb", "A")
	var c4 := _main.get_node("C4Device")
	c4.call("plant_at", bomb_target, "A")
	_round_manager.set("time_remaining", 30.0)
	await _advance(60)
	var planted := _snapshot("planted")
	var orders: Dictionary = planted.get("orders", {}) as Dictionary
	var retake_ids: Array = []
	var save_ids: Array = []
	for id in orders:
		var role := String((orders[id] as Dictionary).get("role", ""))
		if role == "retake":
			retake_ids.append(int(id))
		elif role == "save":
			save_ids.append(int(id))
	_mark("planted", planted, {
		"retake_count": retake_ids.size(),
		"save_count": save_ids.size(),
		"retake_ids": retake_ids,
		"save_ids": save_ids,
	})

	# --- 4. movement: the retaker must actually close on the plant ----------
	var movement: Array = []
	var retaker: CharacterBody3D = null
	for actor in ct_actors:
		if is_instance_valid(actor) and int(actor.get_instance_id()) in retake_ids:
			retaker = actor
			break
	var start_distance := -1.0
	if retaker != null:
		start_distance = retaker.global_position.distance_to(bomb_target)
		for step in range(6):
			await _advance(60)
			if not is_instance_valid(retaker) or bool(retaker.get("is_dead")):
				break
			movement.append({
				"step": step,
				"distance": snappedf(retaker.global_position.distance_to(bomb_target), 0.01),
				"state": int(retaker.get_node("TacticalBotBrain").get("state")),
				"order": String(retaker.get_node("TacticalBotBrain").get("team_order_role")),
			})

	var report := {
		"schema": 1,
		"kind": "team_plan_dynamic",
		"level": level_id,
		"initial": initial,
		"reinforced": reinforced,
		"planted": planted,
		"marks": _marks,
		"movement": movement,
		"retaker_start_distance": snappedf(start_distance, 0.01),
		"plan_events": _samples.duplicate(true),
	}
	var file := FileAccess.open(output, FileAccess.WRITE)
	if file == null:
		push_error("cannot write " + output)
		quit(1)
		return
	file.store_string(JSON.stringify(report, "\t"))
	file.close()
	print(
		"TEAM_PLAN_DYNAMIC_OK initial_v=", initial.get("version", 0),
		" reinforced_v=", reinforced.get("version", 0),
		" planted_v=", planted.get("version", 0),
		" retake=", retake_ids.size(), " save=", save_ids.size(),
		" start_distance=", report["retaker_start_distance"],
		" end_distance=", (movement[-1]["distance"] if not movement.is_empty() else -1.0)
	)
	quit(0)


func _advance(frames: int) -> void:
	for _i in range(frames):
		await physics_frame


func _team_actors(team_name: String) -> Array:
	var out: Array = []
	for child in _sandbox.get_children():
		if child is CharacterBody3D and not bool(child.get("is_dead")):
			if String(child.get("team")) == team_name:
				out.append(child)
	return out


func _site_targets(ct_actors: Array) -> Dictionary:
	var out := {}
	for actor in ct_actors:
		var brain: Node = actor.get_node_or_null("TacticalBotBrain")
		if brain == null:
			continue
		var label := String(brain.get("plant_site_label"))
		if label in ["A", "B"] and not out.has(label):
			out[label] = brain.get("objective_target")
	if out.size() < 2:
		# Single-site maps and any missed label still give one usable target.
		for actor in ct_actors:
			var brain: Node = actor.get_node_or_null("TacticalBotBrain")
			if brain == null:
				continue
			var target: Vector3 = brain.get("objective_target")
			if target.is_finite():
				out["A" if not out.has("A") else "B"] = target
			if out.size() >= 2:
				break
	return out


func _first_actor(actors: Array) -> CharacterBody3D:
	for actor in actors:
		if is_instance_valid(actor):
			return actor
	return null


func _snapshot(tag: String) -> Dictionary:
	var snapshot: Dictionary = (root.get_node("GameState").get("team_plan_snapshot") as Dictionary).duplicate(true)
	var orders: Dictionary = snapshot.get("orders", {}) as Dictionary
	var rows := {}
	for child in _sandbox.get_children():
		if not child is CharacterBody3D or String(child.get("team")) != "CT":
			continue
		if bool(child.get("is_dead")):
			continue
		var brain: Node = child.get_node_or_null("TacticalBotBrain")
		if brain == null:
			continue
		rows[str(child.get_instance_id())] = {
			"site": String(brain.get("plant_site_label")),
			"target": var_to_str(brain.get("objective_target")),
			"order_role": String(brain.get("team_order_role")),
			"order_active": bool(brain.get("team_order_active")),
			"order_version": int(brain.get("team_order_version")),
			"objective_role": String(brain.get("objective_role")),
			"alive": true,
		}
	_samples.append({"tag": tag, "version": int(snapshot.get("version", 0)), "reason": String(snapshot.get("reason", ""))})
	snapshot["tag"] = tag
	snapshot["actors"] = rows
	return snapshot


func _site_counts(orders: Dictionary) -> Dictionary:
	var counts := {"A": 0, "B": 0}
	for id in orders:
		var site := String((orders[id] as Dictionary).get("site", ""))
		if counts.has(site):
			counts[site] += 1
	return counts


func _moved_orders(before: Dictionary, after: Dictionary) -> Array:
	var moved: Array = []
	for id in after:
		var was := String((before.get(id, {}) as Dictionary).get("site", ""))
		var now := String((after[id] as Dictionary).get("site", ""))
		if was != now:
			moved.append({"id": int(id), "from": was, "to": now})
	return moved


func _mark(tag: String, snapshot: Dictionary, extra: Dictionary) -> void:
	var row := {
		"tag": tag,
		"version": int(snapshot.get("version", 0)),
		"reason": String(snapshot.get("reason", "")),
		"phase": String(snapshot.get("phase", "")),
	}
	row.merge(extra, true)
	_marks.append(row)
	print("PLAN_MARK ", JSON.stringify(row))
