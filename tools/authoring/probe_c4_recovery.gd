extends SceneTree
## R58 C4 drop-recovery probe: make the event actually fire in a live match.
##
## Kills the carrier with a real hitscan damage call, verifies the device really
## enters `dropped`, then measures whether another T bot picks it up and how long
## that takes.
##
## Usage:
##   godot --headless --fixed-fps 60 --path <repo> \
##     --script tools/authoring/probe_c4_recovery.gd -- <out.json> <level-id>

const MAX_FRAMES := 60 * 60

var _main: Node3D
var _sandbox: Node
var _round_manager: Node
var _c4: Node3D
var _samples: Array = []


var _drop_state := ""
var _drop_carrier_id := -1
var _drop_frame := -1
var _run_frame := 0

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

	_main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(_main)
	current_scene = _main
	for _i in range(5):
		await physics_frame

	var option := {
		"id": level_id, "name": level_id, "preview": "",
		"description": "R58 C4 recovery probe", "recommended_use": "drop recovery",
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
	_c4 = _main.get_node("C4Device") as Node3D
	_round_manager.call("set_live")
	await _advance(30)

	var carrier := _find_carrier()
	if carrier == null:
		push_error("no T carrier was assigned")
		quit(1)
		return
	var carrier_id := carrier.get_instance_id()
	var t_actors := _team_actors("T")
	var c4_carrier_before := int(_c4.get("carrier_id"))
	var c4_is_carried_by := bool(_c4.call("is_carried_by", carrier))
	# Isolate the drop: the carrier moves 20 m toward the site while the rest of
	# the squad is still at spawn, so recovery costs a real walk instead of one
	# frame, but not a full map crossing.
	var drop_site := _site_target()
	var carrier_position := carrier.global_position
	if drop_site.is_finite():
		var direction := drop_site - carrier.global_position
		direction.y = 0.0
		if direction.length() < 0.1:
			direction = Vector3(1.0, 0.0, 0.0)
		var wanted := carrier.global_position + direction.normalized() * 20.0
		var drop_point := _nearest_navigation_point(carrier, wanted)
		if not drop_point.is_finite():
			drop_point = wanted
		carrier.global_position = drop_point + Vector3(0.0, 0.1, 0.0)
		carrier.velocity = Vector3.ZERO
		carrier_position = carrier.global_position
	await _advance(30)
	carrier.connect("actor_killed", _on_carrier_killed)
	var dropped_frame := -1
	var recovered_frame := -1
	var recovered_by := 0
	var new_carrier_name := ""

	var damage_result: Dictionary = carrier.call(
		"apply_hitscan_damage",
		500,
		carrier.global_position + Vector3.UP,
		1.0,
		false,
		"CT",
		carrier.global_position + Vector3(4.0, 0.0, 0.0)
	)
	await _advance(2)
	var dropped_immediately := _drop_state == "dropped" or String(_c4.get("device_state")) == "dropped"

	for frame in range(MAX_FRAMES):
		_run_frame = frame
		await physics_frame
		var state := String(_c4.get("device_state"))
		if dropped_frame < 0 and (_drop_state == "dropped" or state == "dropped"):
			dropped_frame = frame if _drop_frame < 0 else _drop_frame
		if dropped_frame >= 0 and state == "carried":
			var current_carrier := int(_c4.get("carrier_id"))
			if current_carrier != carrier_id:
				recovered_frame = frame
				recovered_by = current_carrier
				for actor in t_actors:
					if is_instance_valid(actor) and actor.get_instance_id() == recovered_by:
						new_carrier_name = String(actor.get("display_name"))
				break
		if frame % 60 == 0:
			var rows: Array = []
			for actor in t_actors:
				if not is_instance_valid(actor) or bool(actor.get("is_dead")):
					continue
				var brain: Node = actor.get_node_or_null("TacticalBotBrain")
				rows.append({
					"id": actor.get_instance_id(),
					"role": String(brain.get("objective_role")) if brain != null else "",
					"d": snappedf(actor.global_position.distance_to(_c4.global_position), 0.01),
					"state": int(brain.get("state")) if brain != null else -1,
				})
			_samples.append({
				"frame": frame,
				"state": state,
				"carried": bool(_round_manager.get("bomb_carried")),
				"carrier_id": int(_c4.get("carrier_id")),
				"t": rows,
			})

	var recovered_actor_alive := false
	var new_carrier_alive := false
	for actor in t_actors:
		if not is_instance_valid(actor):
			continue
		if actor.get_instance_id() == carrier_id:
			recovered_actor_alive = not bool(actor.get("is_dead"))
		if actor.get_instance_id() == recovered_by:
			new_carrier_alive = not bool(actor.get("is_dead"))
	var report := {
		"schema": 1,
		"kind": "c4_drop_recovery",
		"level": level_id,
		"carrier_killed": carrier_id,
		"carrier_position": [carrier_position.x, carrier_position.y, carrier_position.z],
		"c4_carrier_before": c4_carrier_before,
		"c4_is_carried_by_carrier": c4_is_carried_by,
		"damage_result": damage_result,
		"dropped_immediately": dropped_immediately,
		"dropped_frame": dropped_frame,
		"recovered_frame": recovered_frame,
		"recovery_seconds": (
			snappedf(float(recovered_frame - dropped_frame) / 60.0, 0.01)
			if dropped_frame >= 0 and recovered_frame >= 0
			else -1.0
		),
		"recovered_by": recovered_by,
		"recovered_by_name": new_carrier_name,
		"recovered_by_is_new_carrier": recovered_by != 0 and recovered_by != carrier_id,
		"new_carrier_alive": new_carrier_alive,
		"bomb_carried": bool(_round_manager.get("bomb_carried")),
		"final_state": String(_c4.get("device_state")),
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
		"C4_RECOVERY_OK dropped_immediately=", dropped_immediately,
		" dropped_frame=", dropped_frame, " recovered_frame=", recovered_frame,
		" seconds=", report["recovery_seconds"], " new_carrier=", report["recovered_by_is_new_carrier"],
		" carrier=", new_carrier_name
	)
	quit(0)


func _advance(frames: int) -> void:
	for _i in range(frames):
		await physics_frame


func _find_carrier() -> CharacterBody3D:
	var service: Variant = _sandbox.get("_bomb_carrier_actor")
	if is_instance_valid(service) and service is CharacterBody3D:
		return service as CharacterBody3D
	for child in _sandbox.get_children():
		if not child is CharacterBody3D:
			continue
		var brain: Node = child.get_node_or_null("TacticalBotBrain")
		if brain != null and bool(brain.get("bomb_carrier")):
			return child as CharacterBody3D
	return null


func _team_actors(team_name: String) -> Array:
	var out: Array = []
	for child in _sandbox.get_children():
		if child is CharacterBody3D and String(child.get("team")) == team_name:
			out.append(child)
	return out


func _site_target() -> Vector3:
	for child in _sandbox.get_children():
		if not child is CharacterBody3D or String(child.get("team")) != "CT":
			continue
		var brain: Node = child.get_node_or_null("TacticalBotBrain")
		if brain == null:
			continue
		var target: Vector3 = brain.get("objective_target")
		if target.is_finite():
			return target
	return Vector3.INF


func _on_carrier_killed(_actor_name: String, _team: String) -> void:
	_drop_state = String(_c4.get("device_state"))
	_drop_carrier_id = int(_c4.get("carrier_id"))
	_drop_frame = _run_frame


func _nearest_navigation_point(actor: Node, world_position: Vector3) -> Vector3:
	# Drop on a navigation node so the recovery route is a real walkable target,
	# not a teleported point inside geometry.
	var brain: Node = actor.get_node_or_null("TacticalBotBrain")
	if brain == null:
		return Vector3.INF
	var navigation: Variant = brain.get("_navigation")
	if navigation == null:
		return Vector3.INF
	var points: Array = navigation.get("points") as Array
	var best := Vector3.INF
	var best_distance := INF
	for point in points:
		var candidate: Vector3 = point
		var distance := candidate.distance_squared_to(world_position)
		if distance < best_distance:
			best_distance = distance
			best = candidate
	return best
