extends SceneTree
## R58 teammate-support latency probe.
##
## Places the T carrier and its support teammate at known offsets from one CT
## enemy, then measures how long after the carrier opens fire the support
## actually joins: first shot attributed by shooter_name, plus distance and
## line-of-sight samples.
##
## Usage:
##   godot --headless --fixed-fps 60 --path <repo> \
##     --script tools/authoring/probe_support_latency.gd -- <out.json> <level-id>

const FRAMES := 8 * 60

var _main: Node3D
var _sandbox: Node
var _round_manager: Node
var _enemy: CharacterBody3D
var _carrier: CharacterBody3D
var _support: CharacterBody3D
var _first_shot := {}
var _samples: Array = []
var _carrier_name := ""
var _support_name := ""
var _enemy_name := ""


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
	var angle_deg: float = float(args[2]) if args.size() > 2 else 0.0
	var mode: String = args[3] if args.size() > 3 else "base"
	Engine.physics_ticks_per_second = 60
	var game := root.get_node("GameState")
	# `plan` measures the R59-B temporary support task; `base` measures the
	# pre-R59-B behaviour for comparison.
	game.set("team_brain_enabled", mode == "plan")

	_main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(_main)
	current_scene = _main
	for _i in range(5):
		await physics_frame

	var option := {
		"id": level_id, "name": level_id, "preview": "",
		"description": "R58 support latency probe", "recommended_use": "support latency",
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

	var player := _main.get_node_or_null("Player") as CharacterBody3D
	if player != null:
		player.set("is_dead", true)
		player.set_physics_process(false)
		player.set_process(false)
		player.set_process_input(false)
		player.hide()

	var t_actors := _team_actors("T")
	var ct_actors := _team_actors("CT")
	if t_actors.is_empty() or ct_actors.size() < 2:
		push_error("need one T bot and two CT bots")
		quit(1)
		return
	_enemy = t_actors[0]
	var pair: Array = []
	if mode == "plan":
		# Two defenders on the same assigned site: the plan can spare one.
		var by_site := {}
		for actor_variant in ct_actors:
			var brain: Node = actor_variant.get_node_or_null("TacticalBotBrain")
			var label := String(brain.get("plant_site_label")) if brain != null else ""
			by_site[label] = (by_site.get(label, []) as Array) + [actor_variant]
		for label in by_site:
			if (by_site[label] as Array).size() >= 2:
				pair = by_site[label]
				break
	else:
		pair = ct_actors
	if pair.size() < 2:
		push_error("no two defenders share a site")
		quit(1)
		return
	_carrier = pair[0]
	_support = pair[1]
	_carrier_name = String(_carrier.get("display_name"))
	_support_name = String(_support.get("display_name"))
	_enemy_name = String(_enemy.get("display_name"))

	var anchor: Vector3 = _enemy.global_position
	if mode == "plan":
		# Snap the anchor to the floor: the T actor can already be airborne at
		# probe time, and placing everyone next to it made both CTs free-fall.
		var space := _enemy.get_world_3d().direct_space_state
		var query := PhysicsRayQueryParameters3D.create(
			anchor + Vector3.UP * 2.0, anchor + Vector3.DOWN * 80.0
		)
		var hit: Dictionary = space.intersect_ray(query)
		if not hit.is_empty():
			anchor = hit["position"]
	else:
		var enemy_brain: Node = _enemy.get_node_or_null("TacticalBotBrain")
		if enemy_brain != null:
			var target: Variant = enemy_brain.get("objective_target")
			if target is Vector3 and (target as Vector3).is_finite():
				anchor = target
	_enemy.global_position = anchor + Vector3(0.0, 0.1, 0.0)
	_carrier.global_position = anchor + Vector3(12.0, 0.1, 0.0)
	var radius := 6.0 if mode == "plan" else 20.0
	if mode == "plan":
		# Stationary target: a fleeing enemy made the distance samples meaningless,
		# so the plan-mode arm freezes the enemy brain and body.
		var enemy_brain_node: Node = _enemy.get_node_or_null("TacticalBotBrain")
		if enemy_brain_node != null:
			enemy_brain_node.set("enabled", false)
		_enemy.set_physics_process(false)
		_support.global_position = (
			_carrier.global_position
			+ Vector3(0.1, 0.0, radius).rotated(Vector3.UP, deg_to_rad(angle_deg))
		)
	else:
		_support.global_position = anchor + Vector3(radius, 0.1, 0.0).rotated(Vector3.UP, deg_to_rad(angle_deg))
	for actor in [_enemy, _carrier, _support]:
		(actor as CharacterBody3D).velocity = Vector3.ZERO
	await _advance(20)

	for frame in range(FRAMES):
		await physics_frame
		if (
			not is_instance_valid(_carrier)
			or not is_instance_valid(_support)
			or not is_instance_valid(_enemy)
		):
			break
		if String(_round_manager.call("get_state_name")) == "Round End":
			break
		if frame % 15 == 0:
			_samples.append({
				"frame": frame,
				"carrier_d": snappedf(_carrier.global_position.distance_to(_enemy.global_position), 0.01),
				"support_d": snappedf(_support.global_position.distance_to(_enemy.global_position), 0.01),
				"support_sees": bool(_support.get_node("TacticalBotBrain").call("_can_see", _enemy)),
				"carrier_state": int(_carrier.get_node("TacticalBotBrain").get("state")),
				"support_state": int(_support.get_node("TacticalBotBrain").get("state")),
				"carrier_order": String(_carrier.get_node("TacticalBotBrain").get("team_order_role")),
				"support_order": String(_support.get_node("TacticalBotBrain").get("team_order_role")),
				"plan_version": int(root.get_node("GameState").get("team_plan_version")),
				"plan_reason": String((root.get_node("GameState").get("team_plan_snapshot") as Dictionary).get("reason", "")),
				"carrier_alive": not bool(_carrier.get("is_dead")),
				"support_alive": not bool(_support.get("is_dead")),
				"shots": _first_shot.duplicate(),
			})

	var carrier_shot := float(_first_shot.get(_carrier_name, -1.0))
	var support_shot := float(_first_shot.get(_support_name, -1.0))
	var recipient_name := ""
	for row in _samples:
		if String(row.get("carrier_order", "")) == "support_fight":
			recipient_name = _carrier_name
			break
		if String(row.get("support_order", "")) == "support_fight":
			recipient_name = _support_name
			break
	var fighter_name := ""
	if recipient_name == _carrier_name:
		fighter_name = _support_name
	elif recipient_name == _support_name:
		fighter_name = _carrier_name
	var recipient_shot := float(_first_shot.get(recipient_name, -1.0)) if not recipient_name.is_empty() else -1.0
	var fighter_shot := float(_first_shot.get(fighter_name, -1.0)) if not fighter_name.is_empty() else -1.0
	var report := {
		"schema": 1,
		"kind": "support_latency",
		"level": level_id,
		"mode": mode,
		"support_angle_deg": angle_deg,
		"carrier": _carrier_name,
		"support": _support_name,
		"enemy": _enemy_name,
		"support_recipient": recipient_name,
		"fighter": fighter_name,
		"carrier_first_shot_frame": carrier_shot,
		"support_first_shot_frame": support_shot,
		"recipient_first_shot_frame": recipient_shot,
		"fighter_first_shot_frame": fighter_shot,
		"recipient_latency_seconds": (
			snappedf((recipient_shot - fighter_shot) / 60.0, 0.01)
			if recipient_shot >= 0.0 and fighter_shot >= 0.0
			else -1.0
		),
		"support_joined": support_shot >= 0.0,
		"support_order_seen": not recipient_name.is_empty(),
		"plan_versions": _samples.map(func(row): return int(row.get("plan_version", 0))),
		"final_state": String(_round_manager.call("get_state_name")),
		"final_winner": String(_round_manager.get("round_winner")),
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
		"SUPPORT_LATENCY_OK mode=", mode,
		" recipient=", recipient_name, " fighter=", fighter_name,
		" recipient_latency=", report["recipient_latency_seconds"],
		" order_seen=", report["support_order_seen"],
		" winner=", report["final_winner"]
	)
	quit(0)


func _advance(frames: int) -> void:
	for _i in range(frames):
		await physics_frame


func _team_actors(team_name: String) -> Array:
	var out: Array = []
	for child in _sandbox.get_children():
		if not child is CharacterBody3D or not child.has_node("TacticalBotBrain"):
			continue
		if String(child.get("team")) == team_name and not bool(child.get("is_dead")):
			out.append(child as CharacterBody3D)
	return out


func _on_ai_shot(result: Dictionary, _world_position: Vector3) -> void:
	var shooter := String(result.get("shooter_name", ""))
	if shooter.is_empty() or _first_shot.has(shooter):
		return
	_first_shot[shooter] = Engine.get_physics_frames()
