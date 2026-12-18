class_name ObservationAttentionController
extends RefCounted
## R64-A P1 rule-side natural observation controller.
##
## Three separate layers:
## 1) attention target: picks route, flank, legal-memory, junction or rear
##    glance targets from legal context (no hidden threats, no scenario label);
## 2) attention scheduling: non-fixed dwell/glance intervals, event-driven
##    preemption (intel report, new detection, path turn), route recovery and
##    personality-specific habits;
## 3) view execution: acceleration/rate-limited smooth yaw with settled holds
##    instead of a fixed sine sweep.
##
## The controller only consumes legal bot-visible context and is deterministic
## for a given (profile, seed, salt).

const PROFILES := {
	"calm": {
		"flank_angle_corridor": 0.86,
		"flank_angle_open": 0.82,
		"flank_angle_room": 0.86,
		"junction_angle": 1.0,
		"rear_angle": 2.55,
		"route_weight": 2.6,
		"flank_weight": 0.95,
		"junction_weight": 1.8,
		"rear_weight": 1.0,
		"memory_priority": 4.4,
		"memory_decay_power": 0.45,
		"memory_recheck_min": 0.4,
		"memory_recheck_max": 0.8,
		"memory_recheck_floor": 0.12,
		"return_route_bonus": 0.9,
		"flank_repeat_penalty": 0.12,
		"side_alternate_bonus": 1.35,
		"side_pressure": 0.9,
		"idle_dwell_scale": 0.6,
		"route_dwell_min": 0.25,
		"route_dwell_max": 0.5,
		"flank_dwell_min": 0.32,
		"flank_dwell_max": 0.6,
		"memory_dwell_min": 0.4,
		"memory_dwell_max": 0.7,
		"junction_dwell_min": 0.26,
		"junction_dwell_max": 0.48,
		"rear_dwell_min": 0.35,
		"rear_dwell_max": 0.65,
		"confirm_dwell_min": 0.28,
		"confirm_dwell_max": 0.5,
		"reaction_delay_min": 0.06,
		"reaction_delay_max": 0.15,
		"rear_initial_min": 1.2,
		"rear_initial_max": 2.0,
		"rear_interval_min": 3.0,
		"rear_interval_max": 5.0,
		"max_turn_rate": 2.7,
		"saccade_base": 0.18,
		"saccade_speed": 2.2,
		"saccade_min": 0.28,
		"saccade_max": 2.8,
	},
	"balanced": {
		"flank_angle_corridor": 0.86,
		"flank_angle_open": 0.88,
		"flank_angle_room": 0.84,
		"junction_angle": 1.08,
		"rear_angle": 2.55,
		"route_weight": 2.1,
		"flank_weight": 1.15,
		"junction_weight": 1.8,
		"rear_weight": 1.0,
		"memory_priority": 4.4,
		"memory_decay_power": 0.5,
		"memory_recheck_min": 0.35,
		"memory_recheck_max": 0.7,
		"memory_recheck_floor": 0.15,
		"return_route_bonus": 0.8,
		"flank_repeat_penalty": 0.1,
		"side_alternate_bonus": 1.35,
		"side_pressure": 0.95,
		"idle_dwell_scale": 0.65,
		"route_dwell_min": 0.18,
		"route_dwell_max": 0.38,
		"flank_dwell_min": 0.38,
		"flank_dwell_max": 0.72,
		"memory_dwell_min": 0.35,
		"memory_dwell_max": 0.65,
		"junction_dwell_min": 0.3,
		"junction_dwell_max": 0.55,
		"rear_dwell_min": 0.28,
		"rear_dwell_max": 0.5,
		"confirm_dwell_min": 0.3,
		"confirm_dwell_max": 0.55,
		"reaction_delay_min": 0.04,
		"reaction_delay_max": 0.11,
		"rear_initial_min": 0.9,
		"rear_initial_max": 1.6,
		"rear_interval_min": 2.2,
		"rear_interval_max": 3.8,
		"max_turn_rate": 3.6,
		"saccade_base": 0.14,
		"saccade_speed": 3.0,
		"saccade_min": 0.22,
		"saccade_max": 2.0,
	},
	"vigilant": {
		"flank_angle_corridor": 0.86,
		"flank_angle_open": 0.92,
		"flank_angle_room": 0.82,
		"junction_angle": 1.05,
		"rear_angle": 2.55,
		"route_weight": 1.8,
		"flank_weight": 1.35,
		"junction_weight": 2.0,
		"rear_weight": 1.4,
		"memory_priority": 4.6,
		"memory_decay_power": 0.6,
		"memory_recheck_min": 0.25,
		"memory_recheck_max": 0.55,
		"memory_recheck_floor": 0.18,
		"return_route_bonus": 0.7,
		"flank_repeat_penalty": 0.1,
		"side_alternate_bonus": 1.4,
		"side_pressure": 1.0,
		"idle_dwell_scale": 0.52,
		"route_dwell_min": 0.22,
		"route_dwell_max": 0.45,
		"flank_dwell_min": 0.26,
		"flank_dwell_max": 0.52,
		"memory_dwell_min": 0.3,
		"memory_dwell_max": 0.58,
		"junction_dwell_min": 0.22,
		"junction_dwell_max": 0.42,
		"rear_dwell_min": 0.24,
		"rear_dwell_max": 0.42,
		"confirm_dwell_min": 0.24,
		"confirm_dwell_max": 0.44,
		"reaction_delay_min": 0.02,
		"reaction_delay_max": 0.07,
		"rear_initial_min": 0.55,
		"rear_initial_max": 1.05,
		"rear_interval_min": 1.5,
		"rear_interval_max": 2.6,
		"max_turn_rate": 4.2,
		"saccade_base": 0.11,
		"saccade_speed": 3.4,
		"saccade_min": 0.2,
		"saccade_max": 1.7,
	},
}

var profile_name := "balanced"
var yaw := 0.0
var yaw_velocity := 0.0
var target_yaw := 0.0
var target_kind := "route"
var switch_count := 0

var _profile: Dictionary = {}
var _rng := RandomNumberGenerator.new()
var _time := 0.0
var _dwell_remaining := 0.0
var _time_since_switch := 0.0
var _rear_due := 0.0
var _rear_overdue := 0.0
var _rear_side := 1.0
var _target_side := 0.0
var _last_glance_side := 0.0
var _side_elapsed_left := 0.0
var _side_elapsed_right := 0.0
var _idle_mode := false
var _memory_active_now := false
var _junction_pending: Array = []
var _prev_junction := false
var _prev_memory_active := false
var _prev_detected_count := 0
var _prev_path_yaw := 0.0
var _has_context := false
var _pending_intel := false
var _pending_intel_timer := 0.0
var _memory_recheck_due := 0.0
var _saccade_active := false
var _saccade_from := 0.0
var _saccade_to := 0.0
var _saccade_time := 0.0
var _saccade_duration := 0.0


func configure(next_profile: String, seed_value: int, salt: int = 0) -> void:
	var normalized := next_profile.strip_edges().to_lower()
	if not PROFILES.has(normalized):
		normalized = "balanced"
	profile_name = normalized
	_profile = (PROFILES[profile_name] as Dictionary).duplicate(true)
	_rng.seed = int(seed_value) * 2654435761 + int(salt) * 40503 + 97


func reset(initial_yaw: float = 0.0) -> void:
	yaw = initial_yaw
	yaw_velocity = 0.0
	_saccade_active = false
	_saccade_from = initial_yaw
	_saccade_to = initial_yaw
	_saccade_time = 0.0
	_saccade_duration = 0.0
	target_yaw = initial_yaw
	target_kind = "route"
	switch_count = 0
	_time = 0.0
	_time_since_switch = 0.0
	_rear_due = _rand_range("rear_initial_min", "rear_initial_max")
	_rear_overdue = 0.0
	_last_glance_side = 0.0
	_side_elapsed_left = 0.0
	_side_elapsed_right = 0.0
	_idle_mode = false
	_prev_memory_active = false
	_prev_detected_count = 0
	_prev_path_yaw = initial_yaw
	_has_context = false
	_pending_intel = false
	_pending_intel_timer = 0.0
	_memory_recheck_due = 0.0
	_dwell_remaining = _sample_dwell("route")


func update(delta: float, context: Dictionary) -> Dictionary:
	if _profile.is_empty():
		configure("balanced", 0)
	var dt := maxf(delta, 0.001)
	_time += dt
	_time_since_switch += dt
	var path_yaw := float(context.get("path_yaw", yaw))
	var space: Dictionary = context.get("space", {}) as Dictionary
	var space_class := String(space.get("space_class", "room"))
	var junction := bool(space.get("junction", false))
	var idle := bool(context.get("idle", false))
	var memory_active := bool(context.get("memory_active", false))
	var age_ratio := clampf(float(context.get("memory_age_ratio", 1.0)), 0.0, 1.0)
	var bot_position: Vector3 = context.get("bot_position", Vector3.ZERO) as Vector3
	var memory_point: Vector3 = context.get("memory_point", Vector3.ZERO) as Vector3
	var detected_count := int(context.get("detected_count", 0))
	_idle_mode = idle
	_memory_active_now = memory_active
	if junction and not _prev_junction:
		var first_side := 1.0 if _rng.randf() < 0.5 else -1.0
		_junction_pending = [first_side, -first_side]
	elif not junction:
		_junction_pending.clear()
	_prev_junction = junction
	_side_elapsed_left += dt
	_side_elapsed_right += dt

	if not _has_context:
		_has_context = true
		_prev_path_yaw = path_yaw
		_prev_memory_active = memory_active
		_prev_detected_count = detected_count
	else:
		if absf(wrapf(path_yaw - _prev_path_yaw, -PI, PI)) > 0.45 and not idle:
			var memory_fresh := (
				memory_active
				and float(age_ratio) <= 0.45
				and target_kind == "memory"
			)
			if not memory_fresh:
				_set_target("route", path_yaw, _sample_dwell("route") * 0.7, 0.0)
		if memory_active and not _prev_memory_active:
			_pending_intel = true
			_pending_intel_timer = _rand_range("reaction_delay_min", "reaction_delay_max")
		if not memory_active:
			_pending_intel = false
		if detected_count > _prev_detected_count:
			if target_kind != "memory" and target_kind != "confirm":
				_set_target("confirm", yaw, _sample_dwell("confirm"), 0.0)
		_prev_path_yaw = path_yaw
		_prev_memory_active = memory_active
		_prev_detected_count = detected_count

	if _pending_intel:
		_pending_intel_timer -= dt
		if memory_active and _pending_intel_timer <= 0.0 and target_kind != "memory":
			_set_target(
				"memory",
				_bearing_to(memory_point, bot_position, path_yaw),
				_sample_dwell("memory"),
				0.0
			)
			_pending_intel = false
		elif not memory_active:
			_pending_intel = false

	if memory_active and target_kind != "memory":
		_memory_recheck_due = maxf(0.0, _memory_recheck_due - dt)
		if (
			_memory_recheck_due <= 0.0
			and target_kind != "confirm"
			and _time_since_switch >= 0.35
		):
			var recheck_freshness := pow(
				clampf(1.0 - age_ratio, 0.0, 1.0),
				float(_profile.get("memory_decay_power", 1.0))
			)
			if recheck_freshness > float(_profile.get("memory_recheck_floor", 0.15)):
				_set_target(
					"memory",
					_bearing_to(memory_point, bot_position, path_yaw),
					_sample_dwell("memory"),
					0.0
				)
	elif not memory_active:
		_memory_recheck_due = 0.0

	if space_class == "open":
		if _rear_due > 0.0:
			_rear_due = maxf(0.0, _rear_due - dt)
		elif target_kind != "rear":
			_rear_overdue += dt
	else:
		_rear_overdue = 0.0

	if target_kind == "memory":
		if memory_active:
			_set_gaze_target(_bearing_to(memory_point, bot_position, path_yaw))
		else:
			_set_target("route", path_yaw, _sample_dwell("route"), 0.0)
	elif target_kind == "route":
		_set_gaze_target(path_yaw)
	if target_kind == "flank_left" or target_kind == "flank_right":
		if not idle:
			_set_gaze_target(
				path_yaw + _target_side * _flank_angle(space_class, junction)
			)

	if not _saccade_active or target_kind == "memory":
		_dwell_remaining -= dt
	if _dwell_remaining <= 0.0 and (target_kind == "memory" or _arrived()):
		_choose_next(
			path_yaw,
			space_class,
			junction,
			idle,
			memory_active,
			age_ratio,
			bot_position,
			memory_point,
			float(context.get("memory_distance", 99.0))
		)

	_apply_motion(dt)
	return {
		"yaw": yaw,
		"yaw_velocity": yaw_velocity,
		"target_yaw": target_yaw,
		"target_kind": target_kind,
		"switch_count": switch_count,
	}


func _choose_next(
	path_yaw: float,
	space_class: String,
	junction: bool,
	_idle: bool,
	memory_active: bool,
	age_ratio: float,
	bot_position: Vector3,
	memory_point: Vector3,
	context_memory_distance: float = 99.0
) -> void:
	var memory_freshness := 0.0
	if memory_active:
		memory_freshness = pow(
			clampf(1.0 - age_ratio, 0.0, 1.0),
			float(_profile.get("memory_decay_power", 1.0))
		)
		if (
			target_kind != "memory"
			and _memory_recheck_due <= 0.0
			and memory_freshness > float(_profile.get("memory_recheck_floor", 0.15))
		):
			_set_target(
				"memory",
				_bearing_to(memory_point, bot_position, path_yaw),
				_sample_dwell("memory"),
				0.0
			)
			return
	if junction and not _junction_pending.is_empty():
		var sweep_side := float(_junction_pending.pop_front())
		var sweep_angle := _flank_angle(space_class, true)
		_set_target(
			"flank_left" if sweep_side > 0.0 else "flank_right",
			path_yaw + sweep_side * sweep_angle,
			_sample_dwell("junction"),
			sweep_side
		)
		return
	if (
		_rear_due <= 0.0
		and space_class == "open"
		and target_kind != "rear"
		and not (memory_active and age_ratio < 0.2)
	):
		_begin_rear(path_yaw)
		return
	var candidates: Array = []
	var route_weight := float(_profile.get("route_weight", 2.0))
	if target_kind != "route" and target_kind != "confirm":
		route_weight *= 1.0 + float(_profile.get("return_route_bonus", 1.0))
	elif target_kind == "route":
		route_weight *= 0.28
	candidates.append(
		{
			"kind": "route",
			"yaw": path_yaw,
			"weight": route_weight,
			"dwell_kind": "route",
			"side": 0.0,
		}
	)
	var flank := _flank_angle(space_class, junction)
	var pressure := float(_profile.get("side_pressure", 1.0))
	for side_variant in [1.0, -1.0]:
		var side := float(side_variant)
		var kind := "flank_left" if side > 0.0 else "flank_right"
		var weight := float(_profile.get("flank_weight", 1.0))
		if junction:
			weight += float(_profile.get("junction_weight", 1.0))
		var elapsed := _side_elapsed_left if side > 0.0 else _side_elapsed_right
		weight *= 1.0 + minf(1.5, elapsed / 1.2) * pressure
		if _last_glance_side == side:
			weight *= float(_profile.get("flank_repeat_penalty", 0.2))
		elif _last_glance_side != 0.0:
			weight *= float(_profile.get("side_alternate_bonus", 1.2))
		if target_kind == kind:
			weight *= 0.2
		candidates.append(
			{
				"kind": kind,
				"yaw": path_yaw + side * flank,
				"weight": weight,
				"dwell_kind": "junction" if junction else "flank",
				"side": side,
			}
		)
	if memory_active:
		var freshness := memory_freshness
		if freshness > 0.04:
			var memory_weight := float(_profile.get("memory_priority", 2.0)) * freshness
			var memory_distance := float(context_memory_distance)
			memory_weight *= 1.0 + 0.5 * (1.0 - clampf(memory_distance / 12.0, 0.0, 1.0))
			if age_ratio < 0.2:
				memory_weight *= 1.3
			if target_kind == "memory":
				memory_weight *= 0.3
			candidates.append(
				{
					"kind": "memory",
					"yaw": _bearing_to(memory_point, bot_position, path_yaw),
					"weight": memory_weight,
					"dwell_kind": "memory",
					"side": 0.0,
				}
			)
	if (
		_rear_due <= 0.0
		and space_class == "open"
		and target_kind != "rear"
	):
		var rear_weight := float(_profile.get("rear_weight", 1.0))
		rear_weight *= 1.0 + minf(2.0, _rear_overdue / 1.2)
		candidates.append(
			{
				"kind": "rear",
				"yaw": path_yaw + _rear_side * float(_profile.get("rear_angle", 2.55)),
				"weight": rear_weight,
				"dwell_kind": "rear",
				"side": 0.0,
			}
		)
	var total := 0.0
	for candidate_variant in candidates:
		total += maxf(0.0, float((candidate_variant as Dictionary).get("weight", 0.0)))
	if total <= 0.0001:
		_set_target("route", path_yaw, _sample_dwell("route"), 0.0)
		return
	var pick := _rng.randf() * total
	var chosen: Dictionary = candidates[0] as Dictionary
	for candidate_variant in candidates:
		var candidate := candidate_variant as Dictionary
		pick -= maxf(0.0, float(candidate.get("weight", 0.0)))
		if pick <= 0.0:
			chosen = candidate
			break
	var kind := String(chosen.get("kind", "route"))
	var dwell_kind := String(chosen.get("dwell_kind", "route"))
	_set_target(
		kind,
		float(chosen.get("yaw", path_yaw)),
		_sample_dwell(dwell_kind),
		float(chosen.get("side", 0.0))
	)
	if kind == "rear":
		_rear_due = _rand_range("rear_interval_min", "rear_interval_max")
		_rear_overdue = 0.0
		_rear_side = -_rear_side


func _begin_rear(path_yaw: float) -> void:
	_set_target(
		"rear",
		path_yaw + _rear_side * float(_profile.get("rear_angle", 2.55)),
		_sample_dwell("rear"),
		0.0
	)
	_rear_due = _rand_range("rear_interval_min", "rear_interval_max")
	_rear_overdue = 0.0
	_rear_side = -_rear_side

func _set_target(kind: String, next_yaw: float, dwell: float, side: float) -> void:
	var previous_kind := target_kind
	target_kind = kind
	if kind == "confirm":
		_saccade_active = false
		_saccade_from = yaw
		_saccade_to = yaw
		_saccade_time = 0.0
		_saccade_duration = 0.0
		target_yaw = yaw
	else:
		if _saccade_active:
			_saccade_active = false
			_saccade_from = yaw
			_saccade_to = yaw
			target_yaw = yaw
		_set_gaze_target(next_yaw)
	_dwell_remaining = maxf(dwell, 0.05)
	_time_since_switch = 0.0
	switch_count += 1
	if kind == "memory":
		_memory_recheck_due = 0.0
	elif previous_kind == "memory" and _memory_active_now:
		_memory_recheck_due = _rand_range(
			"memory_recheck_min", "memory_recheck_max"
		)
	if kind == "flank_left" or kind == "flank_right":
		_target_side = side
		_last_glance_side = side
		if side > 0.0:
			_side_elapsed_left = 0.0
		else:
			_side_elapsed_right = 0.0
	elif kind == "rear":
		_last_glance_side = _rear_side

func _flank_angle(space_class: String, junction: bool) -> float:
	var angle := float(_profile.get("flank_angle_room", 0.7))
	match space_class:
		"corridor":
			angle = float(_profile.get("flank_angle_corridor", 0.5))
		"open":
			angle = float(_profile.get("flank_angle_open", 0.85))
		_:
			angle = float(_profile.get("flank_angle_room", 0.7))
	if junction:
		angle = maxf(angle, float(_profile.get("junction_angle", 0.9)))
	return angle


func _bearing_to(point: Vector3, bot_position: Vector3, fallback_yaw: float) -> float:
	var offset := point - bot_position
	offset.y = 0.0
	if offset.length_squared() <= 0.0001:
		return fallback_yaw
	return atan2(-offset.x, -offset.z)


func _sample_dwell(kind: String) -> float:
	var value := _rand_range("%s_dwell_min" % kind, "%s_dwell_max" % kind)
	if _idle_mode:
		value *= float(_profile.get("idle_dwell_scale", 0.7))
	return value


func _rand_range(min_key: String, max_key: String) -> float:
	var minimum := float(_profile.get(min_key, 0.5))
	var maximum := maxf(float(_profile.get(max_key, minimum)), minimum)
	return _rng.randf_range(minimum, maximum)


func _arrived() -> bool:
	return not _saccade_active


func _set_gaze_target(next_yaw: float) -> void:
	var delta := wrapf(next_yaw - target_yaw, -PI, PI)
	target_yaw = next_yaw
	if _saccade_active:
		_saccade_to = next_yaw
		return
	if absf(wrapf(next_yaw - yaw, -PI, PI)) > 0.008:
		_start_saccade(next_yaw)


func _start_saccade(next_yaw: float) -> void:
	var distance := absf(wrapf(next_yaw - yaw, -PI, PI))
	if distance < 0.006:
		yaw = wrapf(next_yaw, -PI, PI)
		_saccade_active = false
		return
	var max_rate := float(_profile.get("max_turn_rate", 2.5))
	var base_duration := float(_profile.get("saccade_base", 0.16))
	var speed := float(_profile.get("saccade_speed", 2.4))
	var minimum := float(_profile.get("saccade_min", 0.22))
	var maximum := float(_profile.get("saccade_max", 2.0))
	var speed_bound := 1.875 * distance / maxf(max_rate, 0.1)
	var profile_bound := base_duration + distance / maxf(speed, 0.1)
	_saccade_from = yaw
	_saccade_to = next_yaw
	_saccade_time = 0.0
	_saccade_duration = clampf(
		maxf(speed_bound, profile_bound), minimum, maximum
	)
	_saccade_active = true


func _apply_motion(dt: float) -> void:
	var previous_yaw := yaw
	if _saccade_active:
		_saccade_time = minf(_saccade_time + dt, _saccade_duration)
		var u := _saccade_time / maxf(_saccade_duration, 0.01)
		var eased := u * u * u * (u * (u * 6.0 - 15.0) + 10.0)
		var travel := wrapf(_saccade_to - _saccade_from, -PI, PI)
		yaw = wrapf(_saccade_from + travel * eased, -PI, PI)
		if u >= 1.0:
			yaw = wrapf(_saccade_to, -PI, PI)
			_saccade_active = false
		yaw_velocity = wrapf(yaw - previous_yaw, -PI, PI) / maxf(dt, 0.001)
		return
	if absf(wrapf(target_yaw - yaw, -PI, PI)) > 0.008:
		_start_saccade(target_yaw)
		yaw_velocity = wrapf(yaw - previous_yaw, -PI, PI) / maxf(dt, 0.001)
		return
	yaw_velocity = wrapf(yaw - previous_yaw, -PI, PI) / maxf(dt, 0.001)
