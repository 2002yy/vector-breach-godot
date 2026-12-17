extends Node3D
## Lightweight movement-control training environment (R62-C/R62-D).


class FrameNotifier:
	extends Node
	signal physics_done
	var armed := false

	func _physics_process(_delta: float) -> void:
		if armed:
			armed = false
			physics_done.emit()
##
## Reuses the real TacticalActor physics/movement rules and shared movement
## policy, but skips Main menu/presentation/debug panels. Static world floor,
## boundary walls and a pooled set of box obstacles are built once;
## reset(mode="fast") reuses the loaded scene and actor, reset(mode="reload")
## recreates the actor for parity comparison.
## Legal observation only: own state, static goal/progress, static ray-based
## map semantics and per-direction obstacle probe distances; no hidden enemies
## exist in this task.
##
## Levels (R62-D curriculum, selected via reset(seed, mode, level)):
##   r62c - legacy R62-C fixed 4-obstacle arena (default, old evidence control)
##   L0   - no interior obstacles
##   L1   - one deterministic-per-seed obstacle
##   L2   - randomized obstacle set per seed
##   L3   - local crop of real Gatehouse box geometry (level JSON)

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
const PROBE_DIRECTIONS := 8
const PROBE_RANGE := 3.0
const MAX_OBSTACLE_SLOTS := 14
const LEVEL_LEGACY := "r62c"
const LEVELS := ["r62c", "L0", "L1", "L2", "L3"]
const L3_CROP_HALF := 10.5
const L3_CROP_CENTERS := [
	Vector2(0.0, -4.0), Vector2(-4.0, -6.0), Vector2(4.0, 4.0),
]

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
var _level := LEVEL_LEGACY
var _level_tag := LEVEL_LEGACY
var _obstacle_layout: Array = []
var _obstacle_bodies: Array[StaticBody3D] = []
var _obstacle_shapes: Array[CollisionShape3D] = []
var _obstacle_boxes: Array[BoxShape3D] = []
var _gatehouse_boxes: Array = []
var _gatehouse_loaded := false
var _frame_notifier: FrameNotifier


func _ready() -> void:
	_actor_scene = load("res://scenes/combat/TacticalActor.tscn") as PackedScene
	_frame_notifier = FrameNotifier.new()
	_frame_notifier.name = "FrameNotifier"
	_frame_notifier.process_physics_priority = 1000000
	add_child(_frame_notifier)
	_build_world()
	_spawn_actor()
	_apply_layout(OBSTACLES)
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
	# Pooled box obstacles: layouts swap sizes/positions without rebuilding the
	# scene or recreating the actor, so fast reset stays cheap on every level.
	for index in range(MAX_OBSTACLE_SLOTS):
		var body := StaticBody3D.new()
		body.name = "Obstacle%d" % index
		body.collision_layer = 1
		body.collision_mask = 1
		var shape := CollisionShape3D.new()
		var box := BoxShape3D.new()
		box.size = Vector3(0.05, 0.05, 0.05)
		shape.shape = box
		body.add_child(shape)
		body.position = Vector3(0.0, -100.0, 0.0)
		_world_root.add_child(body)
		_obstacle_bodies.append(body)
		_obstacle_shapes.append(shape)
		_obstacle_boxes.append(box)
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


func _normalize_level(level: String) -> String:
	var cleaned := level.strip_edges()
	if cleaned == LEVEL_LEGACY or cleaned.to_upper() == "R62C":
		return LEVEL_LEGACY
	var upper := cleaned.to_upper()
	if LEVELS.has(upper):
		return upper
	return LEVEL_LEGACY


func _apply_layout(layout: Array) -> void:
	_obstacle_layout = layout
	for index in range(_obstacle_bodies.size()):
		var body := _obstacle_bodies[index]
		var box := _obstacle_boxes[index]
		if index < layout.size():
			var spec := layout[index] as Dictionary
			var center: Array = spec["center"] as Array
			var size: Array = spec["size"] as Array
			box.size = Vector3(float(size[0]), float(size[1]), float(size[2]))
			body.position = Vector3(float(center[0]), float(center[1]), float(center[2]))
		else:
			box.size = Vector3(0.05, 0.05, 0.05)
			body.position = Vector3(0.0, -100.0, 0.0)


func _build_layout(seed_value: int, level: String) -> Array:
	match level:
		"L0":
			return []
		"L1":
			return _random_layout(seed_value, 1)
		"L2":
			return _random_layout(seed_value, 4)
		"L3":
			return _gatehouse_local_layout(seed_value)
		_:
			return OBSTACLES.duplicate(true)


func _random_layout(seed_value: int, count: int) -> Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value * 2654435761 + (1 if count == 1 else 2) * 7919
	var layout: Array = []
	var attempts := 0
	while layout.size() < count and attempts < 120:
		attempts += 1
		var range_limit := 3.2 if count == 1 else 6.0
		var sx := rng.randf_range(1.5, 3.2 if count == 1 else 2.8)
		var sz := rng.randf_range(1.5, 3.2 if count == 1 else 2.8)
		var cx := rng.randf_range(-range_limit, range_limit)
		var cz := rng.randf_range(-range_limit, range_limit)
		var overlaps := false
		for existing_variant in layout:
			var existing := existing_variant as Dictionary
			var ec: Array = existing["center"] as Array
			var es: Array = existing["size"] as Array
			if (
				absf(cx - float(ec[0])) <= (sx + float(es[0])) * 0.5 + 0.9
				and absf(cz - float(ec[2])) <= (sz + float(es[2])) * 0.5 + 0.9
			):
				overlaps = true
				break
		if overlaps:
			continue
		var height := rng.randf_range(1.6, 2.4)
		layout.append({
			"center": [cx, height * 0.5, cz],
			"size": [sx, height, sz],
		})
	return layout


func _load_gatehouse_boxes() -> void:
	if _gatehouse_loaded:
		return
	_gatehouse_loaded = true
	var file := FileAccess.open("res://data/levels/gatehouse.json", FileAccess.READ)
	if file == null:
		return
	var parsed: Variant = JSON.parse_string(file.get_as_text())
	file.close()
	if not parsed is Dictionary:
		return
	var data := parsed as Dictionary
	var seen := {}
	for group_name in ["walls", "covers", "obstacles", "floors", "stairs"]:
		var entries: Variant = data.get(group_name, [])
		if not entries is Array:
			continue
		for entry_variant in entries as Array:
			if not entry_variant is Dictionary:
				continue
			var entry := entry_variant as Dictionary
			if not entry.has("x") or not entry.has("z") or not entry.has("sx") or not entry.has("sz"):
				continue
			var key := "%s|%s|%s|%s" % [entry["x"], entry["z"], entry["sx"], entry["sz"]]
			if seen.has(key):
				continue
			seen[key] = true
			_gatehouse_boxes.append({
				"x": float(entry["x"]), "z": float(entry["z"]),
				"sx": float(entry["sx"]), "sz": float(entry["sz"]),
				"h": float(entry.get("h", 2.0)),
			})


func _gatehouse_local_layout(seed_value: int) -> Array:
	_load_gatehouse_boxes()
	if _gatehouse_boxes.is_empty():
		return OBSTACLES.duplicate(true)
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value * 2246822519 + 31337
	var crop_index := rng.randi_range(0, L3_CROP_CENTERS.size() - 1)
	var center: Vector2 = L3_CROP_CENTERS[crop_index] as Vector2
	_level_tag = "L3:gatehouse:%d" % crop_index
	var half := L3_CROP_HALF
	var x_min := center.x - half
	var x_max := center.x + half
	var z_min := center.y - half
	var z_max := center.y + half
	var layout: Array = []
	for box_variant in _gatehouse_boxes:
		var source := box_variant as Dictionary
		var bx := float(source["x"])
		var bz := float(source["z"])
		var bsx := float(source["sx"])
		var bsz := float(source["sz"])
		var bh := float(source["h"])
		var left := maxf(bx - bsx * 0.5, x_min)
		var right := minf(bx + bsx * 0.5, x_max)
		var back := maxf(bz - bsz * 0.5, z_min)
		var front := minf(bz + bsz * 0.5, z_max)
		var clipped_sx := right - left
		var clipped_sz := front - back
		if clipped_sx < 0.4 or clipped_sz < 0.4:
			continue
		# Keep real Gatehouse heights; clip boxes at the local-crop boundary.
		var cx := (left + right) * 0.5 - center.x
		var cz := (back + front) * 0.5 - center.y
		layout.append({
			"center": [cx, bh * 0.5, cz],
			"size": [clipped_sx, bh, clipped_sz],
		})
		if layout.size() >= MAX_OBSTACLE_SLOTS:
			break
	return layout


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
	for _attempt in range(60):
		var candidate := valid[_rng.randi_range(0, valid.size() - 1)] as Vector3
		if candidate.distance_to(start) >= 6.0:
			goal = candidate
			break
	if goal == start and valid.size() >= 2:
		for candidate_variant in valid:
			var candidate := candidate_variant as Vector3
			if candidate != start and candidate.distance_to(start) >= 3.0:
				goal = candidate
				break
	_start = start
	_goal = goal


func _point_clear(point: Vector3) -> bool:
	for spec_variant in _obstacle_layout:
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


func _await_physics_done() -> void:
	_frame_notifier.armed = true
	await _frame_notifier.physics_done


func set_idle_frozen(frozen: bool) -> void:
	if actor != null and is_instance_valid(actor):
		actor.process_mode = (
			Node.PROCESS_MODE_DISABLED if frozen else Node.PROCESS_MODE_INHERIT
		)


func _reset_actor_at_start() -> void:
	# Use the actor's own round reset (shared runtime state) so fast reuse and
	# reload both start from the exact same spawn/rotation/internal state.
	actor.set("spawn_position", Vector3(_start.x, 1.0, _start.z))
	actor.set("spawn_yaw", 0.0)
	actor.call("reset_actor")
	actor.velocity = Vector3.ZERO
	await _await_physics_done()
	await _await_physics_done()
	actor.velocity = Vector3.ZERO
	actor.global_position = Vector3(_start.x, 0.901, _start.z)


func reset(seed_value: int = 0, mode: String = "fast", level: String = LEVEL_LEGACY) -> Dictionary:
	if not _setup_ready:
		await get_tree().process_frame
	_level = _normalize_level(level)
	_level_tag = _level
	_apply_layout(_build_layout(seed_value, _level))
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
			"level": _level,
			"level_tag": _level_tag,
			"obstacle_count": _obstacle_layout.size(),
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
		await _await_physics_done()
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
	var probes := _sample_probe_distances(position)
	var semantics := _semantics_from_probes(probes)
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
		"obstacle_probes": probes,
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


func _sample_probe_distances(position: Vector3) -> Array:
	var space := actor.get_world_3d().direct_space_state
	var exclude: Array[RID] = [actor.get_rid()]
	var distances: Array = []
	var origin := position + Vector3.UP * 0.5
	for index in range(PROBE_DIRECTIONS):
		var angle := TAU * float(index) / float(PROBE_DIRECTIONS)
		var direction := Vector3(cos(angle), 0.0, sin(angle))
		var query := PhysicsRayQueryParameters3D.create(
			origin, origin + direction * PROBE_RANGE, 1, exclude
		)
		query.collide_with_areas = false
		var hit := space.intersect_ray(query)
		var distance := PROBE_RANGE
		if not hit.is_empty():
			distance = clampf(float(origin.distance_to(hit.position)), 0.0, PROBE_RANGE)
		distances.append(snappedf(distance, 0.001))
	return distances


func _semantics_from_probes(distances: Array) -> Dictionary:
	var total := 0.0
	var widest := 0
	var max_distance := -1.0
	var count := distances.size()
	for index in range(count):
		var value := float(distances[index])
		total += value
		if value > max_distance:
			max_distance = value
			widest = index
	var narrowest := PROBE_RANGE * 2.0
	var half := int(count / 2)
	for index in range(mini(half, count - half)):
		narrowest = minf(narrowest, float(distances[index]) + float(distances[index + half]))
	var openness := clampf(total / (PROBE_RANGE * float(maxi(1, count))), 0.0, 1.0)
	var space_class := "room"
	if narrowest <= 2.4:
		space_class = "corridor"
	elif narrowest >= 4.5 and openness >= 0.85:
		space_class = "open"
	var look_angle := TAU * float(widest) / float(maxi(1, count))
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
		"level": _level,
		"level_tag": _level_tag,
		"obstacle_count": _obstacle_layout.size(),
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
