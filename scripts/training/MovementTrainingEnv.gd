extends Node3D
## Lightweight movement-control training environment (R62-C).
##
## Reuses the real TacticalActor physics/movement rules and shared movement
## policy, but skips Main menu/presentation/debug panels. Static world floor and
## a few boxes are built once; reset(mode="fast") reuses the loaded scene and
## actor, reset(mode="reload") recreates the actor for parity comparison.
## Legal observation only: own state, static goal/progress and static ray-based
## map semantics; no hidden enemies exist in this task.

const ACTION_COUNT := 33
const DIRECTION_BINS := 16
const DEFAULT_STEP_FRAMES := 8
const MAX_EPISODE_STEPS := 120
const REACH_RADIUS := 0.9
const ARENA_HALF := 10.0
const MOVE_SPEED := 5.4
const SLOW_SPEED_SCALE := 0.6
const REWARD_PROGRESS_SCALE := 2.0
const REWARD_STEP_PENALTY := 0.01
const REWARD_BLOCKED_PENALTY := 0.05
const REWARD_REACH_BONUS := 5.0

const OBSTACLES := [
	{"center": [-3.0, 1.0, 0.0], "size": [2.0, 2.0, 4.0]},
	{"center": [3.0, 1.0, -3.0], "size": [2.0, 2.0, 3.5]},
	{"center": [0.0, 1.0, 4.5], "size": [4.5, 2.0, 2.0]},
	{"center": [-6.5, 1.0, -5.5], "size": [2.5, 2.0, 2.5]},
]

const GRID_POINTS := [
	Vector3(-8, 0, -8), Vector3(-8, 0, 0), Vector3(-8, 0, 8),
	Vector3(-4, 0, -8), Vector3(-4, 0, 8), Vector3(0, 0, -8),
	Vector3(0, 0, 0), Vector3(0, 0, 8), Vector3(4, 0, -8),
	Vector3(4, 0, 0), Vector3(4, 0, 8), Vector3(8, 0, -8),
	Vector3(8, 0, 0), Vector3(8, 0, 8), Vector3(-1, 0, -3),
	Vector3(1, 0, 1), Vector3(6, 0, -1), Vector3(-6, 0, 3),
]

var actor: CharacterBody3D
var _actor_scene: PackedScene
var _world_root: Node3D
var _goal := Vector3.ZERO
var _start := Vector3.ZERO
var _rng := RandomNumberGenerator.new()
var _steps := 0
var _distance := 0.0
var _path_length := 0.0
var _last_position := Vector3.ZERO
var _action_counts := {}
var _collision_frames := 0
var _blocked_steps := 0
var _episode_reward := 0.0
var _sim_time := 0.0
var _last_action := 0
var _last_rule_action := 0
var _setup_ready := false


func _ready() -> void:
	_actor_scene = load("res://scenes/combat/TacticalActor.tscn") as PackedScene
	_build_world()
	_spawn_actor()
	_setup_ready = true


func _build_world() -> void:
	_world_root = Node3D.new()
	_world_root.name = "TrainingWorld"
	add_child(_world_root)
	var floor_body := StaticBody3D.new()
	floor_body.name = "Floor"
	floor_body.collision_layer = 1
	floor_body.collision_mask = 1
	var floor_shape := CollisionShape3D.new()
	var floor_box := BoxShape3D.new()
	floor_box.size = Vector3(24.0, 0.2, 24.0)
	floor_shape.shape = floor_box
	floor_shape.position = Vector3(0.0, -0.1, 0.0)
	floor_body.add_child(floor_shape)
	_world_root.add_child(floor_body)
	for index in range(OBSTACLES.size()):
		var spec: Dictionary = OBSTACLES[index] as Dictionary
		var body := StaticBody3D.new()
		body.name = "Obstacle%d" % index
		body.collision_layer = 1
		body.collision_mask = 1
		var shape := CollisionShape3D.new()
		var box := BoxShape3D.new()
		var size_spec: Array = spec["size"] as Array
		box.size = Vector3(float(size_spec[0]), float(size_spec[1]), float(size_spec[2]))
		shape.shape = box
		var center: Array = spec["center"] as Array
		shape.position = Vector3(float(center[0]), float(center[1]), float(center[2]))
		body.add_child(shape)
		_world_root.add_child(body)
	# Arena boundary walls keep episodes bounded without teleporting agents.
	for wall in [
		[Vector3(0.0, 1.5, -ARENA_HALF - 0.5), Vector3(22.0, 3.0, 0.5)],
		[Vector3(0.0, 1.5, ARENA_HALF + 0.5), Vector3(22.0, 3.0, 0.5)],
		[Vector3(-ARENA_HALF - 0.5, 1.5, 0.0), Vector3(0.5, 3.0, 22.0)],
		[Vector3(ARENA_HALF + 0.5, 1.5, 0.0), Vector3(0.5, 3.0, 22.0)],
	]:
		var wall_body := StaticBody3D.new()
		wall_body.collision_layer = 1
		wall_body.collision_mask = 1
		var wall_shape := CollisionShape3D.new()
		var wall_box := BoxShape3D.new()
		wall_box.size = wall[1]
		wall_shape.shape = wall_box
		wall_body.position = wall[0]
		wall_body.add_child(wall_shape)
		_world_root.add_child(wall_body)


func _spawn_actor() -> void:
	actor = _actor_scene.instantiate() as CharacterBody3D
	actor.name = "TrainingActor"
	actor.position = Vector3(0.0, 1.0, 0.0)
	_world_root.add_child(actor)
	actor.call(
		"configure_from_record",
		{
			"name": "RLMover", "team": "T", "aiEnabled": false, "aiCombatEnabled": false,
			"weapon": "pistol", "health": 100, "armor": 0, "aiMoveSpeed": MOVE_SPEED,
		}
	)
	actor.velocity = Vector3.ZERO


func _pick_start_goal(seed_value: int) -> void:
	_rng.seed = seed_value
	var valid: Array = []
	for point_variant in GRID_POINTS:
		var point := point_variant as Vector3
		if _point_clear(point):
			valid.append(point)
	if valid.size() < 2:
		valid = [Vector3(-8, 0, -8), Vector3(8, 0, 8)]
	var start := valid[_rng.randi_range(0, valid.size() - 1)] as Vector3
	var goal := start
	for _attempt in range(40):
		var candidate := valid[_rng.randi_range(0, valid.size() - 1)] as Vector3
		if candidate.distance_to(start) >= 6.0:
			goal = candidate
			break
	_start = start
	_goal = goal


func _point_clear(point: Vector3) -> bool:
	for spec_variant in OBSTACLES:
		var spec := spec_variant as Dictionary
		var center: Array = spec["center"] as Array
		var size: Array = spec["size"] as Array
		var margin := 0.9
		if (
			absf(point.x - float(center[0])) <= float(size[0]) * 0.5 + margin
			and absf(point.z - float(center[2])) <= float(size[2]) * 0.5 + margin
		):
			return false
	var limit := ARENA_HALF - 1.0
	return absf(point.x) <= limit and absf(point.z) <= limit


func _reset_actor_at_start() -> void:
	# Use the actor's own round reset (shared runtime state) so fast reuse and
	# reload both start from the exact same spawn/rotation/internal state.
	actor.set("spawn_position", Vector3(_start.x, 1.0, _start.z))
	actor.set("spawn_yaw", 0.0)
	actor.call("reset_actor")
	actor.velocity = Vector3.ZERO
	await get_tree().physics_frame
	await get_tree().physics_frame
	actor.velocity = Vector3.ZERO
	actor.global_position = Vector3(_start.x, 0.901, _start.z)


func reset(seed_value: int = 0, mode: String = "fast") -> Dictionary:
	if not _setup_ready:
		await get_tree().process_frame
	_pick_start_goal(seed_value)
	if mode == "reload":
		if actor != null and is_instance_valid(actor):
			actor.queue_free()
			await get_tree().physics_frame
			await get_tree().process_frame
		_spawn_actor()
		await _reset_actor_at_start()
	else:
		await _reset_actor_at_start()
	_steps = 0
	_distance = _horizontal_distance(actor.global_position, _goal)
	_path_length = 0.0
	_last_position = actor.global_position
	_action_counts = {}
	_collision_frames = 0
	_blocked_steps = 0
	_episode_reward = 0.0
	_sim_time = 0.0
	_last_action = 0
	_last_rule_action = 0
	return {
		"observation": observe(),
		"info": {
			"seed": seed_value,
			"mode": mode,
			"start": _array3(actor.global_position),
			"goal": _array3(_goal),
			"distance": snappedf(_distance, 0.001),
			"steps": 0,
		},
	}


func step(action: int = 0, frames: int = DEFAULT_STEP_FRAMES) -> Dictionary:
	if not _setup_ready:
		await get_tree().process_frame
	var action_used := int(action)
	var effective := action_used
	if action_used < 0:
		effective = _rule_action()
		_last_rule_action = effective
	_last_action = effective
	var before := _distance
	var moving := effective > 0
	var course := _action_direction_speed(effective)
	for _frame in range(maxi(1, frames)):
		_apply_command(course["direction"] as Vector3, float(course["speed"]))
		await get_tree().physics_frame
		_sim_time += 1.0 / 60.0
		if actor.is_on_wall() or actor.get_slide_collision_count() > 0:
			_collision_frames += 1
	var position := actor.global_position
	var horizontal_move := Vector2(position.x - _last_position.x, position.z - _last_position.z).length()
	_path_length += horizontal_move
	_last_position = position
	_distance = _horizontal_distance(position, _goal)
	var progress := before - _distance
	var reached := _distance <= REACH_RADIUS
	var episode_progress := before - _distance
	var collision := _collision_frames > 0
	var blocked := moving and horizontal_move < 0.1
	if blocked:
		_blocked_steps += 1
	var reward := episode_progress * REWARD_PROGRESS_SCALE - REWARD_STEP_PENALTY
	if collision or blocked:
		reward -= REWARD_BLOCKED_PENALTY
	if reached:
		reward += REWARD_REACH_BONUS
	_steps += 1
	_episode_reward += reward
	_collision_frames = 0
	_action_counts[str(effective)] = int(_action_counts.get(str(effective), 0)) + 1
	var truncated := (not reached) and _steps >= MAX_EPISODE_STEPS
	var terminated := reached
	return {
		"observation": observe(),
		"reward": snappedf(reward, 0.0001),
		"terminated": terminated,
		"truncated": truncated,
		"info": {
			"steps": _steps,
			"distance": snappedf(_distance, 0.001),
			"progress": snappedf(progress, 0.001),
			"success": reached,
			"blocked": blocked,
			"collision": collision,
			"horizontal_move": snappedf(horizontal_move, 0.001),
			"path_length": snappedf(_path_length, 0.001),
			"episode_reward": snappedf(_episode_reward, 0.001),
			"action": effective,
			"rule_action": _last_rule_action if action_used < 0 else effective,
			"sim_time": snappedf(_sim_time, 0.001),
			"position": _array3(actor.global_position),
			"goal": _array3(_goal),
		},
	}


func _apply_command(direction: Vector3, speed: float) -> void:
	var delta := 1.0 / 60.0
	var planar := Vector3(direction.x, 0.0, direction.z)
	actor.call("apply_ai_navigation", planar, speed, actor.global_position.y, delta)


func _action_direction_speed(action: int) -> Dictionary:
	if action <= 0 or action >= ACTION_COUNT:
		return {"direction": Vector3.ZERO, "speed": 0.0}
	var index := action - 1
	var sector := int(index / 2)
	var tier := index % 2
	var theta := TAU * float(sector) / float(DIRECTION_BINS)
	return {
		"direction": Vector3(sin(theta), 0.0, cos(theta)),
		"speed": MOVE_SPEED * (SLOW_SPEED_SCALE if tier == 0 else 1.0),
	}


func _rule_action() -> int:
	var desired := _goal - actor.global_position
	desired.y = 0.0
	if desired.length_squared() < 0.001:
		return 0
	var direction := desired.normalized()
	if bool(actor.call("ai_motion_blocked", direction * 0.45)):
		var left := direction.rotated(Vector3.UP, PI * 0.5)
		var right := direction.rotated(Vector3.UP, -PI * 0.5)
		if not bool(actor.call("ai_motion_blocked", left * 0.45)):
			direction = left
		elif not bool(actor.call("ai_motion_blocked", right * 0.45)):
			direction = right
	var angle := atan2(direction.x, direction.z)
	if angle < 0.0:
		angle += TAU
	var sector := int(floor(angle / (TAU / float(DIRECTION_BINS)) + 0.5)) % DIRECTION_BINS
	return 1 + sector * 2 + 1


func observe() -> Dictionary:
	var position := actor.global_position
	var semantics := _sample_semantics(position)
	var task_target := _array3(_goal)
	return {
		"map_id": "movement-arena",
		"self": {
			"team": "T",
			"alive": true,
			"position": _array3(position),
			"velocity": _array3(actor.velocity),
			"yaw": snappedf(float(actor.rotation.y), 0.001),
			"health": 100,
			"max_health": 100,
			"crouching": bool(actor.get("ai_crouching")),
			"walking": bool(actor.get("ai_walking")),
			"weapon_id": "pistol",
			"ammo_ratio": 1.0,
			"reserve_ratio": 1.0,
			"bomb_carrier": false,
			"defuse_kit": false,
		},
		"teammates": [],
		"perception": {
			"visible": false,
			"enemy_visible_position": null,
			"target_distance": null,
			"visible_seconds": 0.0,
			"lost_sight_seconds": 999.0,
			"has_last_known": false,
			"last_known_position": null,
			"heard_seconds": 999.0,
			"damage_seconds": 999.0,
			"damage_position": null,
			"danger_events": [],
			"teammate_reports": [],
		},
		"map_semantics": semantics,
		"task": {
			"state": "OBJECTIVE",
			"objective_role": "move_to_goal",
			"objective_target": task_target,
			"bomb_carrier": false,
			"decision_action": "objective",
			"decision_intent": "objective",
			"executed_action": "objective",
			"utility_decisions": true,
			"team_order_active": true,
			"team_order_role": "move_to_goal",
			"team_order_site": "A",
			"team_order_target": task_target,
			"team_order_version": 1,
		},
	}


func _sample_semantics(position: Vector3) -> Dictionary:
	var space := actor.get_world_3d().direct_space_state
	var exclude: Array[RID] = [actor.get_rid()]
	var distances: Array[float] = []
	var origin := position + Vector3.UP * 0.5
	for index in range(8):
		var angle := TAU * float(index) / 8.0
		var direction := Vector3(cos(angle), 0.0, sin(angle))
		var query := PhysicsRayQueryParameters3D.create(origin, origin + direction * 3.0, 1, exclude)
		var hit := space.intersect_ray(query)
		distances.append(float(origin.distance_to(hit.position)) if not hit.is_empty() else 3.0)
	var total := 0.0
	var widest := 0
	var max_distance := -1.0
	for index in range(8):
		total += distances[index]
		if distances[index] > max_distance:
			max_distance = distances[index]
			widest = index
	var narrowest := 6.0
	for index in range(4):
		narrowest = minf(narrowest, distances[index] + distances[index + 4])
	var openness := clampf(total / (3.0 * 8.0), 0.0, 1.0)
	var space_class := "room"
	if narrowest <= 2.4:
		space_class = "corridor"
	elif narrowest >= 4.5 and openness >= 0.85:
		space_class = "open"
	var look_angle := TAU * float(widest) / 8.0
	var look_direction := Vector3(cos(look_angle), 0.0, sin(look_angle))
	var nav_degree := 0
	if openness > 0.6:
		nav_degree = 3 if narrowest >= 4.5 else 2
	elif openness > 0.3:
		nav_degree = 2
	else:
		nav_degree = 1
	return {
		"space_class": space_class,
		"openness": snappedf(openness, 0.001),
		"width": snappedf(narrowest, 0.001),
		"nav_degree": nav_degree,
		"junction": nav_degree >= 3,
		"look_yaw": snappedf(atan2(-look_direction.x, -look_direction.z), 0.001),
		"cover_near": false,
		"transitioned": false,
	}


func _horizontal_distance(a: Vector3, b: Vector3) -> float:
	return Vector2(a.x - b.x, a.z - b.z).length()


func _array3(value: Vector3) -> Array:
	return [snappedf(value.x, 0.001), snappedf(value.y, 0.001), snappedf(value.z, 0.001)]


func snapshot() -> Dictionary:
	return {
		"steps": _steps,
		"distance": _distance,
		"goal": _array3(_goal),
		"position": _array3(actor.global_position) if actor != null else [0.0, 0.0, 0.0],
		"sim_time": _sim_time,
		"last_action": _last_action,
		"path_length": _path_length,
		"blocked_steps": _blocked_steps,
		"collision_frames": _collision_frames,
	}
