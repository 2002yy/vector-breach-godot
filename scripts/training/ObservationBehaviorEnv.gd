extends Node3D
## R64-A P0 observation-behavior evaluation environment.
##
## Lightweight deterministic 2D/3D arena driven by the formal production
## BotViewControl rule as the baseline observer. The environment only evaluates
## legal observation behavior: view yaw trajectories, shoulder-check attention,
## memory freshness reactions and threat detection under FOV/LOS limits. It does
## not train or integrate a neural network yet.

const BotViewControlScript = preload("res://scripts/ai/BotViewControl.gd")
const AttentionControllerScript = preload("res://scripts/ai/ObservationAttentionController.gd")

const STEP_SECONDS := 0.1
const DEFAULT_DURATION := 6.0
const DEFAULT_SPEED := 3.4
const VIEW_DISTANCE := 34.0
const FOV_DEGREES := 110.0
const FOV_HALF_RADIANS := 0.959931
const FEATURE_DIM := 24
const OBSERVATION_CONTROLS := [
	"rule_default",
	"rule_no_scan",
	"rule_calm",
	"rule_alert",
	"natural_calm",
	"natural_balanced",
	"natural_vigilant",
]
const OBSERVATION_SCENARIOS := [
	"corridor_flank",
	"open_flank",
	"junction_cross",
	"memory_fresh",
	"memory_stale",
	"rear_flank",
	"idle_watch",
	"cover_peek",
	"random_mix",
]

var _view: RefCounted = BotViewControlScript.new()
var _attention: RefCounted
var _natural_control := false
var _last_attention_target := ""
var _bot: CharacterBody3D
var _ready_done := false
var _seed := 0
var _scenario := "corridor_flank"
var _control := "rule_default"
var _sim_time := 0.0
var _step_index := 0
var _duration := DEFAULT_DURATION
var _speed := DEFAULT_SPEED
var _idle := false
var _space_class := "room"
var _junction := false
var _waypoints: Array = []
var _waypoint_index := 1
var _path_heading := Vector3(0.0, 0.0, -1.0)
var _path_yaw := 0.0
var _base_yaw := 0.0
var _covers: Array = []
var _threats: Array = []
var _intel_events: Array = []
var _done := false
var _last_yaw_rate := 0.0
var _last_newly_detected: Array = []


func _ready() -> void:
	_ensure_bot()
	_ready_done = true


func _ensure_bot() -> void:
	if _bot != null and is_instance_valid(_bot):
		return
	_bot = CharacterBody3D.new()
	_bot.name = "ObservationBot"
	_bot.collision_layer = 0
	_bot.collision_mask = 0
	add_child(_bot)


func _yaw_from_direction(direction: Vector3) -> float:
	var flat := Vector3(direction.x, 0.0, direction.z)
	if flat.length_squared() <= 0.000001:
		return 0.0
	return atan2(-flat.x, -flat.z)


func _direction_from_yaw(yaw: float) -> Vector3:
	return Vector3(-sin(yaw), 0.0, -cos(yaw))


func _setup_path(points: Array, initial_idle: bool = false) -> void:
	_waypoints.clear()
	for point_variant in points:
		var point := point_variant as Vector3
		_waypoints.append(Vector3(point.x, 0.0, point.z))
	_waypoint_index = 1 if _waypoints.size() > 1 else 0
	_idle = initial_idle
	if _waypoints.size() > 1:
		var delta: Vector3 = _waypoints[1] - _waypoints[0]
		delta.y = 0.0
		if delta.length_squared() > 0.000001:
			_path_heading = delta.normalized()
		else:
			_path_heading = Vector3(0.0, 0.0, -1.0)
	else:
		_path_heading = Vector3(0.0, 0.0, -1.0)
	_path_yaw = _yaw_from_direction(_path_heading)
	_base_yaw = _path_yaw
	if _waypoints.is_empty():
		_waypoints.append(Vector3.ZERO)


func _add_threat(seed_value: int, position: Vector3, active_time: float, speed: float, alert_distance: float) -> void:
	_threats.append(
		{
			"id": _threats.size(),
			"spawn": Vector3(position.x, 0.0, position.z),
			"position": Vector3(position.x, 0.0, position.z),
			"active_time": active_time,
			"speed": speed,
			"alert_distance": alert_distance,
			"alert_entry_time": -1.0,
			"alert_exposure": 0.0,
			"first_detection_time": -1.0,
			"detected": false,
			"seed_offset": seed_value,
		}
	)


func _add_intel_event(time: float, position: Vector3, ttl: float) -> void:
	_intel_events.append(
		{
			"id": _intel_events.size(),
			"time": time,
			"position": Vector3(position.x, 0.0, position.z),
			"ttl": ttl,
		}
	)


func _add_cover(center_x: float, center_z: float, half_x: float, half_z: float) -> void:
	_covers.append(
		{
			"center": Vector2(center_x, center_z),
			"half": Vector2(half_x, half_z),
		}
	)


func _configure_scenario(rng: RandomNumberGenerator) -> void:
	_threats.clear()
	_intel_events.clear()
	_covers.clear()
	_space_class = "room"
	_junction = false
	_speed = DEFAULT_SPEED
	_duration = DEFAULT_DURATION
	_idle = false
	var jitter := rng.randf_range(-0.25, 0.25)
	var jitter_z := rng.randf_range(-0.25, 0.25)
	match _scenario:
		"corridor_flank":
			_space_class = "corridor"
			_speed = 3.0
			_setup_path(
				[Vector3(jitter, 0.0, 8.0), Vector3(jitter, 0.0, -8.0)],
				false
			)
			_add_threat(
				1,
				Vector3(-4.8 + jitter * 0.4, 0.0, 0.5 + jitter_z),
				1.5,
				0.5,
				3.6
			)
		"open_flank":
			_space_class = "open"
			_speed = 3.4
			_setup_path(
				[Vector3(jitter, 0.0, 8.0), Vector3(jitter, 0.0, -8.0)],
				false
			)
			_add_threat(
				1,
				Vector3(-6.8 + jitter * 0.4, 0.0, 1.0 + jitter_z),
				1.5,
				0.8,
				3.8
			)
		"junction_cross":
			_space_class = "room"
			_junction = true
			_speed = 3.2
			_setup_path(
				[Vector3(jitter, 0.0, 8.0), Vector3(jitter, 0.0, -1.0), Vector3(jitter + 5.5, 0.0, -1.0)],
				false
			)
			_add_threat(
				1,
				Vector3(-5.0 + jitter * 0.4, 0.0, 0.4 + jitter_z),
				1.2,
				0.7,
				3.8
			)
			_add_threat(
				2,
				Vector3(5.2 + jitter * 0.4, 0.0, -0.6 + jitter_z),
				2.6,
				0.7,
				3.8
			)
		"memory_fresh":
			_space_class = "corridor"
			_speed = 3.3
			_setup_path(
				[Vector3(jitter, 0.0, 8.0), Vector3(jitter, 0.0, -8.0)],
				false
			)
			var fresh_pos := Vector3(-5.5 + jitter * 0.4, 0.0, 0.5 + jitter_z)
			_add_intel_event(0.2, fresh_pos, 4.0)
			_add_threat(1, fresh_pos, 2.4, 0.4, 3.8)
		"memory_stale":
			_space_class = "corridor"
			_speed = 3.3
			_setup_path(
				[Vector3(jitter, 0.0, 8.0), Vector3(jitter, 0.0, -8.0)],
				false
			)
			var stale_pos := Vector3(-5.5 + jitter * 0.4, 0.0, 0.5 + jitter_z)
			# Report was already old when this evaluation window opened.
			_add_intel_event(-1.6, stale_pos, 1.2)
			_add_threat(1, stale_pos, 2.4, 0.4, 3.8)
		"rear_flank":
			_space_class = "open"
			_speed = 3.2
			_setup_path(
				[Vector3(jitter, 0.0, 4.0), Vector3(jitter, 0.0, -6.0)],
				false
			)
			_add_threat(
				1,
				Vector3(0.6 + jitter * 0.4, 0.0, 9.0 + jitter_z),
				1.0,
				0.75,
				4.0
			)
		"idle_watch":
			_space_class = "room"
			_speed = 0.0
			_setup_path([Vector3(jitter, 0.0, 0.0)], true)
			_add_threat(
				1,
				Vector3(-5.6 + jitter * 0.4, 0.0, -1.2 + jitter_z),
				0.5,
				0.55,
				3.6
			)
		"cover_peek":
			_space_class = "room"
			_speed = 3.2
			_setup_path(
				[Vector3(jitter, 0.0, 8.0), Vector3(jitter, 0.0, -6.0)],
				false
			)
			_add_cover(-1.5, 1.0, 0.9, 1.2)
			_add_threat(
				1,
				Vector3(-4.5 + jitter * 0.4, 0.0, -4.0 + jitter_z),
				0.5,
				0.5,
				3.5
			)
		"random_mix":
			var classes := ["corridor", "open", "room"]
			_space_class = String(classes[int(rng.randi() % classes.size())])
			_junction = bool(rng.randf() < 0.35)
			_speed = rng.randf_range(2.8, 3.5)
			_duration = 6.0
			_setup_path(
				[Vector3(jitter, 0.0, 8.0), Vector3(jitter, 0.0, -8.0)],
				false
			)
			var threat_count := 1 + int(rng.randi() % 2)
			for index in range(threat_count):
				var side := -1.0 if rng.randf() < 0.5 else 1.0
				var lateral := rng.randf_range(3.8, 6.8)
				var z_offset := rng.randf_range(-2.0, 2.0)
				_add_threat(
					index + 1,
					Vector3(side * lateral, 0.0, z_offset),
					rng.randf_range(0.7, 1.8),
					rng.randf_range(0.5, 1.0),
					rng.randf_range(3.4, 4.4)
				)
			if rng.randf() < 0.35:
				var stale := bool(rng.randf() < 0.5)
				var event_pos := Vector3(
					(-1.0 if rng.randf() < 0.5 else 1.0) * rng.randf_range(4.0, 6.5),
					0.0,
					rng.randf_range(-2.0, 1.0)
				)
				if stale:
					_add_intel_event(-1.8, event_pos, 1.2)
				else:
					_add_intel_event(rng.randf_range(0.2, 0.8), event_pos, 3.5)
			if _space_class == "room" and rng.randf() < 0.5:
				var cover_x := (-1.0 if rng.randf() < 0.5 else 1.0) * rng.randf_range(2.2, 3.4)
				_add_cover(cover_x, rng.randf_range(-1.0, 1.0), 0.9, 1.4)


func reset(seed_value: int = 0, scenario: String = "", control: String = "rule_default") -> Dictionary:
	if not _ready_done:
		_ensure_bot()
		_ready_done = true
	_seed = int(seed_value)
	_last_attention_target = ""
	_natural_control = false
	_scenario = scenario.strip_edges().to_lower()
	if _scenario.is_empty():
		_scenario = "corridor_flank"
	if not OBSERVATION_SCENARIOS.has(_scenario):
		return {"error": "unsupported_scenario", "scenario": _scenario}
	_control = control.strip_edges().to_lower()
	if _control.is_empty():
		_control = "rule_default"
	if not OBSERVATION_CONTROLS.has(_control):
		return {"error": "unsupported_control", "control": _control}
	var rng := RandomNumberGenerator.new()
	rng.seed = _seed * 2654435761 + 73
	_configure_scenario(rng)
	_sim_time = 0.0
	_step_index = 0
	_done = false
	_last_yaw_rate = 0.0
	_last_newly_detected.clear()
	_bot.global_position = _waypoints[0]
	_bot.rotation.y = _base_yaw
	_bot.velocity = Vector3.ZERO
	_view.configure(_bot)
	_view.scan_enabled = true
	_view.scan_amplitude = 0.70
	_view.scan_rate = 1.6
	match _control:
		"rule_no_scan":
			_view.scan_enabled = false
		"rule_calm":
			_view.scan_amplitude = 0.45
			_view.scan_rate = 0.95
		"rule_alert":
			_view.scan_amplitude = 0.95
			_view.scan_rate = 2.15
		_:
			pass
	_view.reset(_base_yaw)
	if _control.begins_with("natural_"):
		_natural_control = true
		if _attention == null:
			_attention = AttentionControllerScript.new()
		_attention.configure(_control.trim_prefix("natural_"), _seed)
		_attention.reset(_base_yaw)
		_view.yaw = float(_attention.yaw)
		_view.mode = "natural_route"
		_last_attention_target = "route"
	_bot.global_position = _waypoints[0]
	_bot.rotation.y = _view.yaw if _natural_control else _base_yaw
	if not _natural_control:
		_view.yaw = _base_yaw
	return {
		"observation": _observation(),
		"info": _info(0.0),
	}


func step(override_yaw: float = NAN) -> Dictionary:
	if not _ready_done:
		_ensure_bot()
		_ready_done = true
	if _done:
		return {
			"observation": _observation(),
			"reward": 0.0,
			"terminated": false,
			"truncated": true,
			"info": _info(0.0),
		}
	var dt := STEP_SECONDS
	var yaw_before: float = _view.yaw
	var step_time := _sim_time + dt
	var newly_detected: Array = []
	var manual_yaw_override := is_finite(override_yaw)
	if manual_yaw_override:
		_view.yaw = override_yaw
		_bot.rotation.y = _view.yaw
		if _natural_control and _attention != null:
			_attention.sync_yaw(override_yaw)
			_last_attention_target = "route"
		# A manual yaw override is an instantaneous evaluation control, not a
		# natural turn; do not report it as a huge natural-turn rate.
		yaw_before = override_yaw
	# The scripted route still advances on a manual view override; only the
	# view update is replaced by the explicit yaw.
	var move_direction := Vector3.ZERO
	if not _idle:
		move_direction = _update_bot_movement(dt)
		if move_direction.length_squared() < 0.0001:
			move_direction = _path_heading
	if not manual_yaw_override:
		if _idle:
			if _natural_control:
				_update_natural_view(dt)
			else:
				_view.idle(_base_yaw, dt)
		elif _natural_control:
			_update_natural_view(dt)
		else:
			_view.travel(move_direction, dt, _view_context())
	_bot.rotation.y = _view.yaw
	_last_yaw_rate = wrapf(_view.yaw - yaw_before, -PI, PI) / dt
	_sim_time = step_time
	_step_index += 1
	newly_detected = _update_threats(dt)
	_last_newly_detected = newly_detected
	_done = _sim_time >= _duration - 0.0001
	return {
		"observation": _observation(),
		"reward": 0.0,
		"terminated": _done,
		"truncated": false,
		"info": _info(_last_yaw_rate, newly_detected),
	}


func _update_bot_movement(dt: float) -> Vector3:
	if _waypoint_index >= _waypoints.size():
		return Vector3.ZERO
	var target: Vector3 = _waypoints[_waypoint_index]
	var to_target := target - _bot.global_position
	to_target.y = 0.0
	var distance := to_target.length()
	if distance <= 0.0001:
		_waypoint_index += 1
		if _waypoint_index >= _waypoints.size():
			return Vector3.ZERO
		return _update_bot_movement(dt)
	var direction := to_target / distance
	var step_distance := _speed * dt
	if step_distance >= distance:
		_bot.global_position = target
		_waypoint_index += 1
	else:
		_bot.global_position += direction * step_distance
	_bot.global_position.y = 0.0
	_path_heading = direction
	_path_yaw = _yaw_from_direction(direction)
	return direction


func _active_memory() -> Dictionary:
	var best: Dictionary = {}
	var best_distance := INF
	for event_variant in _intel_events:
		var event := event_variant as Dictionary
		var age := _sim_time - float(event.get("time", 0.0))
		if age < 0.0 or age > float(event.get("ttl", 0.0)):
			continue
		var position := event.get("position", Vector3.ZERO) as Vector3
		var distance := _bot.global_position.distance_squared_to(position)
		if distance < best_distance:
			best_distance = distance
			best = {
				"id": int(event.get("id", 0)),
				"position": position,
				"age": age,
				"ttl": float(event.get("ttl", 0.0)),
			}
	return best


func _update_natural_view(dt: float) -> void:
	var memory := _active_memory()
	var memory_active := not memory.is_empty()
	var age_ratio := 1.0
	var memory_point := Vector3.ZERO
	var memory_distance := 99.0
	if memory_active:
		memory_point = memory.get("position", Vector3.ZERO) as Vector3
		var ttl := maxf(float(memory.get("ttl", 1.0)), 0.1)
		age_ratio = clampf(float(memory.get("age", 0.0)) / ttl, 0.0, 1.0)
		memory_distance = _bot.global_position.distance_to(memory_point)
	var context := {
		"path_yaw": _base_yaw if _idle else _path_yaw,
		"space": {"space_class": _space_class, "junction": _junction},
		"idle": _idle,
		"memory_active": memory_active,
		"memory_age_ratio": age_ratio,
		"memory_point": memory_point,
		"memory_distance": memory_distance,
		"bot_position": _bot.global_position,
		"detected_count": _detected_count(),
	}
	var result: Dictionary = _attention.update(dt, context)
	_view.yaw = float(result.get("yaw", _view.yaw))
	_last_attention_target = String(result.get("target_kind", "route"))
	_view.mode = "natural_" + _last_attention_target


func _view_context() -> Dictionary:
	var context := {
		"space": {"space_class": _space_class, "junction": _junction},
	}
	var memory := _active_memory()
	if not memory.is_empty():
		context["attention_point"] = memory["position"]
	return context


func _segment_blocks(start_2d: Vector2, end_2d: Vector2) -> bool:
	var direction := end_2d - start_2d
	for cover_variant in _covers:
		var cover := cover_variant as Dictionary
		var center: Vector2 = cover["center"]
		var half: Vector2 = cover["half"]
		var t_min := 0.0
		var t_max := 1.0
		var blocked := true
		for axis in range(2):
			var origin: float = start_2d.x if axis == 0 else start_2d.y
			var dir: float = direction.x if axis == 0 else direction.y
			var min_bound: float = (
				center.x - half.x if axis == 0 else center.y - half.y
			)
			var max_bound: float = (
				center.x + half.x if axis == 0 else center.y + half.y
			)
			if absf(dir) < 0.000001:
				if origin < min_bound or origin > max_bound:
					blocked = false
					break
			else:
				var t1 := (min_bound - origin) / dir
				var t2 := (max_bound - origin) / dir
				var t_low := minf(t1, t2)
				var t_high := maxf(t1, t2)
				t_min = maxf(t_min, t_low)
				t_max = minf(t_max, t_high)
				if t_min > t_max:
					blocked = false
					break
		if blocked:
			return true
	return false


func _update_threats(dt: float) -> Array:
	var newly_detected: Array = []
	var bot_position := _bot.global_position
	var forward := _direction_from_yaw(_view.yaw)
	var fov_half := FOV_HALF_RADIANS
	for index in range(_threats.size()):
		var threat := _threats[index] as Dictionary
		var active := _sim_time >= float(threat.get("active_time", 0.0))
		if not active:
			_threats[index] = threat
			continue
		var position := threat.get("position", Vector3.ZERO) as Vector3
		var speed := float(threat.get("speed", 0.0))
		var to_bot := bot_position - position
		to_bot.y = 0.0
		var distance_to_bot := to_bot.length()
		if speed > 0.0 and distance_to_bot > 1.2:
			var advance := minf(speed * dt, distance_to_bot - 1.2)
			position += to_bot / maxf(distance_to_bot, 0.0001) * advance
			position.y = 0.0
			threat["position"] = position
		var offset := position - bot_position
		offset.y = 0.0
		var distance := offset.length()
		var direction := offset / distance if distance > 0.0001 else forward
		var in_fov := (
			distance <= VIEW_DISTANCE and forward.dot(direction) >= cos(fov_half)
		)
		var los_clear := not _segment_blocks(
			Vector2(bot_position.x, bot_position.z), Vector2(position.x, position.z)
		)
		var visible_now := in_fov and los_clear
		if visible_now and not bool(threat.get("detected", false)):
			threat["detected"] = true
			threat["first_detection_time"] = _sim_time
			newly_detected.append(int(threat.get("id", index)))
		if distance <= float(threat.get("alert_distance", 3.0)):
			if float(threat.get("alert_entry_time", -1.0)) < 0.0:
				threat["alert_entry_time"] = _sim_time
			if not bool(threat.get("detected", false)):
				threat["alert_exposure"] = float(threat.get("alert_exposure", 0.0)) + dt
		threat["last_visible_now"] = visible_now
		threat["last_in_fov"] = in_fov
		threat["last_los_clear"] = los_clear
		threat["last_distance"] = distance
		_threats[index] = threat
	return newly_detected


func _threat_info(threat: Dictionary) -> Dictionary:
	var bot_position := _bot.global_position
	var position := threat.get("position", Vector3.ZERO) as Vector3
	var offset := position - bot_position
	offset.y = 0.0
	var distance := offset.length()
	var forward := _direction_from_yaw(_view.yaw)
	var direction := offset / distance if distance > 0.0001 else forward
	var bearing_relative := wrapf(
		atan2(-offset.x, -offset.z) - _view.yaw, -PI, PI
	) if distance > 0.0001 else 0.0
	var in_fov := (
		distance <= VIEW_DISTANCE and forward.dot(direction) >= cos(FOV_HALF_RADIANS)
	)
	var los_clear := not _segment_blocks(
		Vector2(bot_position.x, bot_position.z), Vector2(position.x, position.z)
	)
	return {
		"id": int(threat.get("id", 0)),
		"position": [snappedf(position.x, 0.001), snappedf(position.z, 0.001)],
		"active": _sim_time >= float(threat.get("active_time", 0.0)),
		"detected": bool(threat.get("detected", false)),
		"first_detection_time": (
			snappedf(float(threat.get("first_detection_time", -1.0)), 0.001)
		),
		"active_time": snappedf(float(threat.get("active_time", 0.0)), 0.001),
		"alert_distance": snappedf(float(threat.get("alert_distance", 3.0)), 0.001),
		"alert_entry_time": snappedf(float(threat.get("alert_entry_time", -1.0)), 0.001),
		"alert_exposure": snappedf(float(threat.get("alert_exposure", 0.0)), 0.001),
		"distance": snappedf(distance, 0.001),
		"bearing_relative": snappedf(bearing_relative, 0.001),
		"in_fov": in_fov,
		"los_clear": los_clear,
		"visible_now": in_fov and los_clear,
		"waiting_alert": distance <= float(threat.get("alert_distance", 3.0)),
	}


func _observation() -> Dictionary:
	# Policy observations contain only legal bot-visible state. Experiment
	# metadata (scenario/control labels) stays in info so a learned policy cannot
	# infer hidden threat layouts from the evaluation case name.
	var memory := _active_memory()
	var features := _features()
	return {
		"features": features,
		"feature_dim": FEATURE_DIM,
		"space": {"space_class": _space_class, "junction": _junction},
		"bot_position": [
			snappedf(_bot.global_position.x, 0.001),
			snappedf(_bot.global_position.z, 0.001),
		],
		"yaw": snappedf(_view.yaw, 0.0001),
		"path_yaw": snappedf(_path_yaw, 0.0001),
		"path_heading": [
			snappedf(_path_heading.x, 0.001),
			snappedf(_path_heading.z, 0.001),
		],
		"waypoint_index": _waypoint_index,
		"idle": _idle,
		"sim_time": snappedf(_sim_time, 0.001),
		"memory_active": not memory.is_empty(),
		"memory": (
			{
				"age": snappedf(float(memory.get("age", 0.0)), 0.001),
				"ttl": snappedf(float(memory.get("ttl", 0.0)), 0.001),
				"bearing_relative": snappedf(
					_relative_bearing(memory.get("position", Vector3.ZERO) as Vector3),
					0.001,
				),
			}
			if not memory.is_empty()
			else null
		),
		"detected_count": _detected_count(),
	}


func _features() -> Array:
	var memory := _active_memory()
	var memory_active := 0.0 if memory.is_empty() else 1.0
	var memory_bearing := 0.0
	var memory_ratio := 0.0
	var memory_distance := 0.0
	if not memory.is_empty():
		var memory_position := memory.get("position", Vector3.ZERO) as Vector3
		memory_bearing = clampf(_relative_bearing(memory_position) / PI, -1.0, 1.0)
		var ttl := maxf(float(memory.get("ttl", 1.0)), 0.1)
		memory_ratio = clampf(float(memory.get("age", 0.0)) / ttl, 0.0, 1.0)
		memory_distance = clampf(
			_bot.global_position.distance_to(memory_position) / 30.0, 0.0, 1.0
		)
	var space_flags := [
		1.0 if _space_class == "corridor" else 0.0,
		1.0 if _space_class == "open" else 0.0,
		1.0 if _space_class == "room" else 0.0,
		1.0 if _junction else 0.0,
	]
	var features: Array = [
		snappedf(clampf(wrapf(_view.yaw - _path_yaw, -PI, PI) / PI, -1.0, 1.0), 0.001),
		snappedf(clampf(_last_yaw_rate / 3.0, -1.0, 1.0), 0.001),
		snappedf(sin(_view.yaw), 0.001),
		snappedf(cos(_view.yaw), 0.001),
		snappedf(sin(_path_yaw), 0.001),
		snappedf(cos(_path_yaw), 0.001),
		space_flags[0],
		space_flags[1],
		space_flags[2],
		space_flags[3],
		1.0 if _idle else 0.0,
		memory_active,
		snappedf(memory_bearing, 0.001),
		snappedf(memory_ratio, 0.001),
		snappedf(memory_distance, 0.001),
		snappedf(clampf(float(_detected_count()) / 4.0, 0.0, 1.0), 0.001),
		snappedf(clampf(_sim_time / maxf(_duration, 0.1), 0.0, 1.0), 0.001),
		snappedf(clampf(_speed / 5.0, 0.0, 1.0), 0.001),
		snappedf(
			clampf(float(_waypoint_index) / maxf(float(_waypoints.size() - 1), 1.0), 0.0, 1.0),
			0.001
		),
		snappedf(clampf(absf(_last_yaw_rate) / 3.0, 0.0, 1.0), 0.001),
		0.0,
		0.0,
		0.0,
		0.0,
	]
	while features.size() < FEATURE_DIM:
		features.append(0.0)
	return features


func _relative_bearing(point: Vector3) -> float:
	var offset := point - _bot.global_position
	offset.y = 0.0
	if offset.length_squared() <= 0.0001:
		return 0.0
	return wrapf(atan2(-offset.x, -offset.z) - _view.yaw, -PI, PI)


func _detected_count() -> int:
	var count := 0
	for threat_variant in _threats:
		var threat := threat_variant as Dictionary
		if bool(threat.get("detected", false)):
			count += 1
	return count


func _info(yaw_rate: float, newly_detected: Array = []) -> Dictionary:
	var memory := _active_memory()
	var threats: Array = []
	var active_count := 0
	var detected_count := 0
	for threat_variant in _threats:
		var threat := threat_variant as Dictionary
		var threat_info := _threat_info(threat)
		threats.append(threat_info)
		if bool(threat_info["active"]):
			active_count += 1
		if bool(threat_info["detected"]):
			detected_count += 1
	var memory_info: Variant = null
	if not memory.is_empty():
		var memory_position := memory.get("position", Vector3.ZERO) as Vector3
		memory_info = {
			"id": int(memory.get("id", 0)),
			"position": [
				snappedf(memory_position.x, 0.001),
				snappedf(memory_position.z, 0.001),
			],
			"age": snappedf(float(memory.get("age", 0.0)), 0.001),
			"ttl": snappedf(float(memory.get("ttl", 0.0)), 0.001),
			"remaining": snappedf(
				float(memory.get("ttl", 0.0)) - float(memory.get("age", 0.0)), 0.001
			),
			"bearing_relative": snappedf(_relative_bearing(memory_position), 0.001),
			"distance": snappedf(
				_bot.global_position.distance_to(memory_position), 0.001
			),
		}
	return {
		"seed": _seed,
		"scenario": _scenario,
		"control": _control,
		"space_class": _space_class,
		"junction": _junction,
		"episode_step": _step_index,
		"sim_time": snappedf(_sim_time, 0.001),
		"duration": _duration,
		"bot_position": [
			snappedf(_bot.global_position.x, 0.001),
			snappedf(_bot.global_position.z, 0.001),
		],
		"yaw": snappedf(_view.yaw, 0.0001),
		"yaw_rate": snappedf(yaw_rate, 0.0001),
		"yaw_relative_to_path": snappedf(
			wrapf(_view.yaw - _path_yaw, -PI, PI), 0.0001
		),
		"path_yaw": snappedf(_path_yaw, 0.0001),
		"path_heading": [
			snappedf(_path_heading.x, 0.001),
			snappedf(_path_heading.z, 0.001),
		],
		"waypoint_index": _waypoint_index,
		"idle": _idle,
		"view_mode": String(_view.mode),
		"attention_target": _last_attention_target,
		"scan_enabled": bool(_view.scan_enabled),
		"memory_active": not memory.is_empty(),
		"memory": memory_info,
		"threats": threats,
		"active_threat_count": active_count,
		"detected_count": detected_count,
		"newly_detected": newly_detected.duplicate(),
		"done": _done,
	}


func snapshot() -> Dictionary:
	if not _ready_done:
		return {}
	return {
		"scenario": _scenario,
		"control": _control,
		"seed": _seed,
		"sim_time": _sim_time,
		"episode_step": _step_index,
		"done": _done,
		"observation": _observation(),
		"info": _info(_last_yaw_rate, _last_newly_detected),
	}
