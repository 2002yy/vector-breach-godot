extends SceneTree
## R58 firefight retake probe: the missing arm of B1.
##
## Rebuilds a post-plant retake but leaves two attackers alive on the site, so
## the CT approach must actually cross the site instead of walking into an empty
## room. Counts shots and damage from the sandbox signals, then reports whether
## contact happened, who won, and whether a defuse started.
##
## Usage:
##   godot --headless --fixed-fps 60 --path <repo> \
##     --script tools/authoring/probe_retake_firefight.gd -- <out.json> <level-id> [near|far]
##
## `far` starts the defenders at the other site (the historical geometry);
## `near` starts them 18 m from the plant so the retake actually reaches
## contact range instead of being decided by travel time alone.

const FRAMES := 45 * 60

var _main: Node3D
var _sandbox: Node
var _round_manager: Node
var _shots: Array = []
var _damage: Array = []
var _samples: Array = []
var _bomb := Vector3.ZERO
var _ct_actors: Array = []
var _t_actors: Array = []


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
	var arm: String = args[2] if args.size() > 2 else "near"
	Engine.physics_ticks_per_second = 60
	var game := root.get_node("GameState")
	game.set("team_brain_enabled", true)
	game.set("team_plan_snapshot", {})

	_main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(_main)
	current_scene = _main
	for _i in range(5):
		await physics_frame

	var option := {
		"id": level_id, "name": level_id, "preview": "",
		"description": "R58 firefight retake probe", "recommended_use": "contact retake",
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
	_sandbox.connect("ai_shot", _on_ai_shot)
	_round_manager.call("set_live")
	await _advance(20)

	# The live local player is not part of the reconstructed roster.
	var player := _main.get_node_or_null("Player") as CharacterBody3D
	if player != null:
		player.set("is_dead", true)
		player.set_physics_process(false)
		player.set_process(false)
		player.set_process_input(false)
		player.hide()

	_collect_actors()
	for actor in _ct_actors + _t_actors:
		if is_instance_valid(actor) and (actor as Node).has_signal("ai_damaged"):
			(actor as Node).connect("ai_damaged", _on_ai_damaged.bind(actor))
	var sites := _site_targets()
	var bomb_site := "A" if sites.has("A") else "B"
	_bomb = sites.get(bomb_site, Vector3.ZERO)
	var other_target: Vector3 = sites.get("B" if bomb_site == "A" else "A", _bomb + Vector3(20, 0, 0))

	# Two attackers hold the site; two defenders start either at the other site
	# (historical geometry) or 18 m out (contact-range arm).
	var approach := other_target - _bomb
	approach.y = 0.0
	if approach.length() < 0.1:
		approach = Vector3(1, 0, 0)
	approach = approach.normalized() * 18.0
	var start_target := _bomb + approach if arm == "near" else other_target

	# Two attackers hold the site; two defenders start from the far site.
	while _t_actors.size() > 2:
		(_t_actors.pop_back() as Node).queue_free()
	while _ct_actors.size() > 2:
		(_ct_actors.pop_back() as Node).queue_free()
	for index in range(_t_actors.size()):
		var attacker: CharacterBody3D = _t_actors[index]
		attacker.global_position = _bomb + Vector3(1.5 + index * 1.5, 0.0, 1.5)
		attacker.velocity = Vector3.ZERO
	for index in range(_ct_actors.size()):
		var defender: CharacterBody3D = _ct_actors[index]
		defender.global_position = start_target + Vector3(index * 2.0, 0.0, index * 2.0)
		defender.velocity = Vector3.ZERO
	await physics_frame

	_round_manager.set("bomb_carried", true)
	_round_manager.call("plant_bomb", bomb_site)
	var c4 := _main.get_node("C4Device")
	c4.call("plant_at", _bomb, bomb_site)
	_round_manager.set("time_remaining", 50.0)
	for actor in _ct_actors:
		(actor.get_node("TacticalBotBrain") as Node).call("set_c4_device", c4)
	for actor in _t_actors:
		(actor.get_node("TacticalBotBrain") as Node).call("set_c4_device", c4)
	await _advance(10)

	var initial_plan: Dictionary = (game.get("team_plan_snapshot") as Dictionary).duplicate(true)
	for frame in range(FRAMES):
		await physics_frame
		if frame % 30 == 0:
			var rows: Array = []
			for actor_variant in _ct_actors:
				if not is_instance_valid(actor_variant):
					continue
				var actor := actor_variant as CharacterBody3D
				if bool(actor.get("is_dead")):
					continue
				var brain: Node = actor.get_node("TacticalBotBrain")
				rows.append({
					"d": snappedf(actor.global_position.distance_to(_bomb), 0.01),
					"state": int(brain.get("state")),
					"order": String(brain.get("team_order_role")),
					"health": int(actor.get("current_health")),
				})
			var alive_t := 0
			for actor_variant in _t_actors:
				if not is_instance_valid(actor_variant):
					continue
				var actor := actor_variant as CharacterBody3D
				if not bool(actor.get("is_dead")):
					alive_t += 1
			_samples.append({
				"frame": frame,
				"clock": snappedf(float(_round_manager.get("time_remaining")), 0.1),
				"alive_t": alive_t,
				"alive_ct": rows.size(),
				"cts": rows,
				"shots": _shots.size(),
				"damage": _damage.size(),
				"interaction": String(_round_manager.get("interaction_type")),
				"state": String(_round_manager.call("get_state_name")),
			})
		if String(_round_manager.call("get_state_name")) == "Round End":
			break

	var min_distance := 999.0
	var contact_frame := -1
	for row in _samples:
		for ct in row["cts"]:
			min_distance = minf(min_distance, float(ct["d"]))
		if contact_frame < 0 and (int(row["shots"]) > 0 or int(row["damage"]) > 0):
			contact_frame = int(row["frame"])
	var report := {
		"schema": 1,
		"kind": "retake_firefight",
		"level": level_id,
		"arm": arm,
		"bomb_site": bomb_site,
		"bomb": [_bomb.x, _bomb.y, _bomb.z],
		"plan": initial_plan,
		"shots": _shots.size(),
		"damage_events": _damage.size(),
		"contact_frame": contact_frame,
		"min_ct_distance": snappedf(min_distance, 0.01),
		"defuse_started": _samples.any(func(r): return String(r["interaction"]) == "defuse"),
		"final_state": String(_round_manager.call("get_state_name")),
		"final_winner": String(_round_manager.get("round_winner")),
		"final_reason": String(_round_manager.get("round_reason")),
		"samples": _samples,
	}
	var file := FileAccess.open(output, FileAccess.WRITE)
	if file == null:
		push_error("cannot write " + output)
		quit(1)
		return
	file.store_string(JSON.stringify(report, "\t"))
	file.close()
	print(
		"RETAKE_FIREFIGHT_OK shots=", report["shots"], " damage=", report["damage_events"],
		" contact_frame=", contact_frame, " min_d=", report["min_ct_distance"],
		" defuse=", report["defuse_started"], " winner=", report["final_winner"],
		" reason=", report["final_reason"]
	)
	quit(0)


func _advance(frames: int) -> void:
	for _i in range(frames):
		await physics_frame


func _collect_actors() -> void:
	_ct_actors.clear()
	_t_actors.clear()
	for child in _sandbox.get_children():
		if not child is CharacterBody3D or not child.has_node("TacticalBotBrain"):
			continue
		if String(child.get("team")) == "CT":
			_ct_actors.append(child)
		elif String(child.get("team")) == "T":
			_t_actors.append(child)


func _site_targets() -> Dictionary:
	var out := {}
	for actor in _ct_actors:
		var brain: Node = actor.get_node_or_null("TacticalBotBrain")
		if brain == null:
			continue
		var label := String(brain.get("plant_site_label"))
		var target: Vector3 = brain.get("objective_target")
		if label in ["A", "B"] and target.is_finite() and not out.has(label):
			out[label] = target
	return out


func _on_ai_shot(result: Dictionary, world_position: Vector3) -> void:
	var damage: Array = result.get("damage_events", []) as Array
	_shots.append({
		"t": snappedf(float(Time.get_ticks_msec()) / 1000.0, 0.01),
		"pos": [world_position.x, world_position.y, world_position.z],
		"hits": damage.size(),
	})


func _on_ai_damaged(world_position: Vector3, source_team: String, _actor: Node) -> void:
	_damage.append({
		"pos": [world_position.x, world_position.y, world_position.z],
		"source": source_team,
	})
