extends Node
## Short real-game visual probe for R64-A P1 natural attention observation.
## Loads the real Foundry Reforged map, walks the player camera along a route
## from the level data and drives the view with either the fixed sine baseline
## or the natural attention controller. Intended for --write-movie evidence
## capture only; it does not change production AI defaults.

const MAIN_SCENE = preload("res://scenes/Main.tscn")
const AttentionController = preload("res://scripts/ai/ObservationAttentionController.gd")
const ViewControl = preload("res://scripts/ai/BotViewControl.gd")
const TARGET_LEVEL_ID := "foundry-reforged"
const DURATION := 6.0
const WALK_SPEED := 3.3

var _main: Node3D
var _player: CharacterBody3D
var _camera_pivot: Node3D
var _weapon_system: Node
var _controller: RefCounted
var _view: RefCounted
var _elapsed := 0.0
var _mode := "natural_balanced"
var _space_class := "room"
var _route_name := "mid"
var _route_points: Array = []
var _route_length := 0.0
var _switches := 0
var _last_target := ""
var _last_yaw := 0.0
var _peak_rate := 0.0


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	for index in range(args.size() - 1):
		if String(args[index]) == "--mode":
			_mode = String(args[index + 1])
		if String(args[index]) == "--space":
			_space_class = String(args[index + 1])
		if String(args[index]) == "--route":
			_route_name = String(args[index + 1])
	_main = MAIN_SCENE.instantiate()
	add_child(_main)
	await get_tree().physics_frame
	await get_tree().process_frame
	var level_index := int(_main.call("find_level_option_index", TARGET_LEVEL_ID))
	if level_index < 0:
		push_error("Natural attention capture could not find Foundry Reforged")
		get_tree().quit(1)
		return
	_main.call("_on_map_selected", level_index)
	_main.call("_on_start_pressed")
	for _frame in range(8):
		await get_tree().physics_frame
	_player = _main.get_node("Player") as CharacterBody3D
	_camera_pivot = _player.get_node("CameraPivot") as Node3D
	_weapon_system = _main.get_node("WeaponSystem")
	_player.call("set_controls_enabled", false)
	_player.set_physics_process(false)
	_load_route()
	if _route_points.size() < 2:
		push_error("Natural attention capture route unavailable: %s" % _route_name)
		get_tree().quit(1)
		return
	_player.global_position = _sample_route(0.0, 1.05)
	var heading := _route_heading(0.0)
	_last_yaw = atan2(-heading.x, -heading.z)
	_player.rotation.y = _last_yaw
	if _mode.begins_with("natural_"):
		_controller = AttentionController.new()
		_controller.configure(_mode.trim_prefix("natural_"), 4242)
		_controller.reset(_last_yaw)
	else:
		_view = ViewControl.new()
		_view.configure(_player)
		_view.reset(_last_yaw)


func _load_route() -> void:
	_route_points.clear()
	_route_length = 0.0
	var level := _main.get_node_or_null("Level")
	if level == null:
		return
	var data: Dictionary = level.call("get_current_level_data") as Dictionary
	var routes: Dictionary = data.get("routes", {}) as Dictionary
	var raw_points: Array = routes.get(_route_name, []) as Array
	for point_variant in raw_points:
		if point_variant is Array and (point_variant as Array).size() >= 2:
			var point := point_variant as Array
			_route_points.append(Vector2(float(point[0]), float(point[1])))
	for index in range(_route_points.size() - 1):
		_route_length += (_route_points[index + 1] as Vector2).distance_to(
			_route_points[index] as Vector2
		)


func _process(delta: float) -> void:
	if _player == null or _route_points.size() < 2:
		return
	_elapsed += delta
	var travelled := clampf((_elapsed - 0.25) * WALK_SPEED, 0.0, _route_length - 0.6)
	_player.global_position = _sample_route(travelled, 1.05)
	var heading := _route_heading(travelled)
	var path_yaw := atan2(-heading.x, -heading.z)
	if _controller != null:
		var context := {
			"path_yaw": path_yaw,
			"space": {"space_class": _space_class, "junction": false},
			"idle": false,
			"memory_active": false,
			"memory_age_ratio": 1.0,
			"memory_point": Vector3.ZERO,
			"memory_distance": 99.0,
			"bot_position": _player.global_position,
			"detected_count": 0,
		}
		var result: Dictionary = _controller.update(delta, context)
		var next_yaw := float(result.get("yaw", _last_yaw))
		_peak_rate = maxf(
			_peak_rate, absf(wrapf(next_yaw - _last_yaw, -PI, PI)) / maxf(delta, 0.001)
		)
		_last_yaw = next_yaw
		_player.rotation.y = next_yaw
		var target := String(result.get("target_kind", "route"))
		if target != _last_target:
			_last_target = target
			_switches += 1
	else:
		_view.travel(heading, delta, {"space": {"space_class": _space_class, "junction": false}})
		_player.rotation.y = float(_view.yaw)
	_weapon_system.call("tick", delta, false, false, _player)
	if _elapsed >= DURATION:
		print(
			"NATURAL_ATTENTION_CAPTURE_OK mode=%s route=%s space=%s duration=%.2f switches=%d peak_rate=%.2f"
			% [_mode, _route_name, _space_class, _elapsed, _switches, _peak_rate]
		)
		get_tree().quit(0)


func _sample_route(distance: float, height: float) -> Vector3:
	var remaining := clampf(distance, 0.0, _route_length)
	for index in range(_route_points.size() - 1):
		var from_point := _route_points[index] as Vector2
		var to_point := _route_points[index + 1] as Vector2
		var segment := from_point.distance_to(to_point)
		if remaining <= segment or index == _route_points.size() - 2:
			var ratio := clampf(remaining / maxf(segment, 0.001), 0.0, 1.0)
			var point := from_point.lerp(to_point, ratio)
			return Vector3(point.x, height, point.y)
		remaining -= segment
	return Vector3.ZERO


func _route_heading(distance: float) -> Vector3:
	var target := _sample_route(minf(_route_length, distance + 1.2), 1.05)
	var position := _sample_route(distance, 1.05)
	var heading := target - position
	heading.y = 0.0
	if heading.length_squared() <= 0.001:
		return Vector3(0.0, 0.0, -1.0)
	return heading.normalized()
