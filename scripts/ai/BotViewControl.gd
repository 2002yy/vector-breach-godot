class_name BotViewControl
extends RefCounted
## Independent view direction for one bot.
##
## Movement is applied from the navigation direction and never reads the view.
## The view is a separate intent: combat aims at a target, watching aims at the
## last known point, travel looks along the route with periodic shoulder checks
## so a flanking enemy can enter the legal FOV without stopping the bot.

const AiProfile = preload("res://scripts/ai/AiProfile.gd")

var actor: CharacterBody3D
var yaw := 0.0
var mode := "idle"
var scan_enabled := true
## Shoulder-check amplitude in radians. Kept below half the FOV so the route
## ahead stays visible while the view sweeps to the sides.
var scan_amplitude := 0.70
var scan_rate := 1.6
var _scan_time := 0.0
var _watch_time := 0.0


func configure(owner_actor: CharacterBody3D) -> void:
	actor = owner_actor
	reset(owner_actor.rotation.y if owner_actor != null else 0.0)


func reset(initial_yaw: float = 0.0) -> void:
	yaw = initial_yaw
	mode = "idle"
	_scan_time = 0.0
	_watch_time = 0.0
	if actor != null:
		actor.rotation.y = yaw


## Combat or an explicit look-at: turn toward the point as fast as the given
## duration allows. The caller still owns when this intent wins.
func look_at(point: Vector3, delta: float, duration: float) -> void:
	var profile_began := Time.get_ticks_usec() if AiProfile.enabled else 0
	_look_at_impl(point, delta, duration)
	if AiProfile.enabled:
		AiProfile.count("view.look_calls")
		AiProfile.add_usec("view.look_usec", Time.get_ticks_usec() - profile_began)


func _look_at_impl(point: Vector3, delta: float, duration: float) -> void:
	if actor == null:
		return
	var direction := point - actor.global_position
	direction.y = 0.0
	if direction.length_squared() <= 0.001:
		return
	mode = "combat"
	_apply_yaw(atan2(-direction.x, -direction.z), delta, duration)


## Travel: face the route with a shoulder-check sweep. Spatial context adjusts
## the sweep width (narrow corridors keep more forward vision, open spaces and
## junctions sweep wider); legal intel biases the view toward the known point.
func travel(direction: Vector3, delta: float, context: Dictionary = {}) -> void:
	var profile_began := Time.get_ticks_usec() if AiProfile.enabled else 0
	_travel_impl(direction, delta, context)
	if AiProfile.enabled:
		AiProfile.count("view.travel_calls")
		AiProfile.add_usec("view.travel_usec", Time.get_ticks_usec() - profile_began)


func _travel_impl(direction: Vector3, delta: float, context: Dictionary = {}) -> void:
	if actor == null:
		return
	var flat := Vector3(direction.x, 0.0, direction.z)
	if flat.length_squared() <= 0.001:
		return
	var base := atan2(-flat.x, -flat.z)
	var center := base
	var amplitude := scan_amplitude
	var space: Dictionary = context.get("space", {}) as Dictionary
	if not space.is_empty():
		match String(space.get("space_class", "room")):
			"corridor":
				amplitude = 0.42
			"open":
				amplitude = 0.85
			_:
				amplitude = 0.62 if bool(space.get("junction", false)) else 0.70
	var attention: Variant = context.get("attention_point", null)
	if attention is Vector3 and (attention as Vector3).is_finite():
		var to_point := (attention as Vector3) - actor.global_position
		to_point.y = 0.0
		if to_point.length_squared() > 0.04:
			var attention_yaw := atan2(-to_point.x, -to_point.z)
			center = base + clampf(wrapf(attention_yaw - base, -PI, PI), -0.95, 0.95)
			amplitude = minf(amplitude, 0.35)
	var offset := 0.0
	if scan_enabled:
		_scan_time += delta
		offset = sin(_scan_time * scan_rate) * amplitude
	else:
		_scan_time = 0.0
	mode = "travel"
	_apply_yaw(center + offset, delta, 0.16)


## Hold: keep a small scan around the last facing while stopped.
func idle(base_yaw: float, delta: float) -> void:
	var profile_began := Time.get_ticks_usec() if AiProfile.enabled else 0
	_idle_impl(base_yaw, delta)
	if AiProfile.enabled:
		AiProfile.count("view.idle_calls")
		AiProfile.add_usec("view.idle_usec", Time.get_ticks_usec() - profile_began)


func _idle_impl(base_yaw: float, delta: float) -> void:
	if actor == null:
		return
	mode = "idle"
	_watch_time += delta
	_apply_yaw(base_yaw + sin(_watch_time * 0.7) * 0.65, delta, 0.5)


func _apply_yaw(desired: float, delta: float, duration: float) -> void:
	var rate := clampf(delta / maxf(duration, 0.01), 0.0, 1.0)
	yaw = lerp_angle(yaw, desired, rate)
	actor.rotation.y = yaw
