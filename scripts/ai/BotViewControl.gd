class_name BotViewControl
extends RefCounted
## Independent view direction for one bot.
##
## Movement is applied from the navigation direction and never reads the view.
## The view is a separate intent: combat aims at a target, watching aims at the
## last known point, travel looks along the route with periodic shoulder checks
## so a flanking enemy can enter the legal FOV without stopping the bot.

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
	if actor == null:
		return
	var direction := point - actor.global_position
	direction.y = 0.0
	if direction.length_squared() <= 0.001:
		return
	mode = "combat"
	_apply_yaw(atan2(-direction.x, -direction.z), delta, duration)


## Travel: face the route with a slow shoulder-check sweep. The sweep is small
## enough that the movement direction stays inside the view cone.
func travel(direction: Vector3, delta: float, scan: bool = true) -> void:
	if actor == null:
		return
	var flat := Vector3(direction.x, 0.0, direction.z)
	if flat.length_squared() <= 0.001:
		return
	var base := atan2(-flat.x, -flat.z)
	var offset := 0.0
	if scan and scan_enabled:
		_scan_time += delta
		offset = sin(_scan_time * scan_rate) * scan_amplitude
	else:
		_scan_time = 0.0
	mode = "travel"
	_apply_yaw(base + offset, delta, 0.16)


## Hold: keep a small scan around the last facing while stopped.
func idle(base_yaw: float, delta: float) -> void:
	if actor == null:
		return
	mode = "idle"
	_watch_time += delta
	_apply_yaw(base_yaw + sin(_watch_time * 0.7) * 0.65, delta, 0.5)


func _apply_yaw(desired: float, delta: float, duration: float) -> void:
	var rate := clampf(delta / maxf(duration, 0.01), 0.0, 1.0)
	yaw = lerp_angle(yaw, desired, rate)
	actor.rotation.y = yaw
