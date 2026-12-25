extends SceneTree
## Fixed-view FPS baseline on the actual packaged PCK (R67 performance slice).
##
## Measures the scene exactly as the shipped package loads it, including the
## production static batching configuration (Inferno/Mirage 32 m, Dustline 16 m).
## Usage:
##   godot --main-pack <candidate/VectorBreach.pck> \
##     --script <repo>/tools/authoring/probe_pack_fixed_view.gd -- \
##     <config.json> <output.json>
##
## config.json:
##   {
##     "level_id": "inferno-classic-local",
##     "sidecar": "D:/.../VectorBreach-radar.pck",
##     "warmup_frames": 60,
##     "sample_frames": 300,
##     "viewpoints": [{"name": "spawn", "spawn": true, "x": 0, "y": 0, "z": 0, "yaw": 0}],
##     "screenshots": true
##   }

const WINDOW_SIZE := Vector2i(1600, 900)


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	assert(args.size() >= 2, "need config and output paths")
	var config: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(args[0]))
	assert(config is Dictionary and not config.is_empty(), "bad config")
	var output := args[1]
	var sidecar := String(config.get("sidecar", ""))
	if not sidecar.is_empty():
		assert(ProjectSettings.load_resource_pack(sidecar, false), "sidecar mount failed")
	DisplayServer.window_set_size(WINDOW_SIZE)
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = 0
	Engine.physics_ticks_per_second = 60
	var level_id := String(config.get("level_id", ""))
	var warmup_frames := int(config.get("warmup_frames", 60))
	var sample_frames := int(config.get("sample_frames", 300))
	var viewpoints: Array = config.get("viewpoints", [])
	var take_screenshots := bool(config.get("screenshots", false))

	var game := root.get_node("GameState")
	var round_manager := root.get_node("RoundManager")
	var main: Node3D = load("res://scenes/Main.tscn").instantiate()
	root.add_child(main)
	current_scene = main
	for _i in range(5):
		await physics_frame
	var option := {
		"id": level_id,
		"name": level_id,
		"preview": "",
		"description": "R67 packaged fixed-view performance probe",
		"recommended_use": "fixed view baseline",
	}
	var options: Array = main.get("level_options")
	options.append(option)
	main.set("selected_level_index", options.size() - 1)
	main.get_node("StartMenu").call("set_map_options", options, options.size() - 1)
	main.call("_on_team_selected", "CT")
	var load_started := Time.get_ticks_msec()
	await main.call("_on_start_pressed")
	var deadline := Time.get_ticks_msec() + 180000
	while not game.match_active and Time.get_ticks_msec() < deadline:
		await process_frame
	assert(game.match_active, "match did not start")
	var load_ms := Time.get_ticks_msec() - load_started
	main.call("_open_menu", false)
	main.call("_set_buy_menu", false)
	var player: Node3D = main.get_node("Player")
	var level_node := main.get_node("Level")
	var visual_root := main.get_node_or_null("Level/VisualRoot/LevelVisual") as Node3D
	assert(visual_root != null, "missing LevelVisual")
	var production_batches: Dictionary = {}
	if visual_root.has_meta("source_static_batches"):
		production_batches = visual_root.get_meta("source_static_batches")
	var load_timings: Dictionary = level_node.get("last_load_timings")
	var freeze_deadline := Time.get_ticks_msec() + 30000
	while round_manager.state != round_manager.RoundState.FREEZE:
		await process_frame
		if Time.get_ticks_msec() > freeze_deadline:
			break
	round_manager.set_process(false)
	await process_frame
	round_manager.time_remaining = 1.0e9
	player.set_physics_process(false)
	var spawn_position := player.global_position
	var spawn_rotation := player.rotation.y

	var windows: Array = []
	var shots: Array = []
	for viewpoint in viewpoints:
		var view_name := String(viewpoint.get("name", "view"))
		if bool(viewpoint.get("spawn", false)):
			player.global_position = spawn_position
			player.set("velocity", Vector3.ZERO)
			player.rotation.y = spawn_rotation
		else:
			var position := Vector3(
				float(viewpoint.get("x", 0.0)),
				float(viewpoint.get("y", 0.0)),
				float(viewpoint.get("z", 0.0))
			)
			var yaw := float(viewpoint.get("yaw", 0.0))
			_place(player, position, yaw)
		for _i in range(20):
			await physics_frame
		for _i in range(10):
			await process_frame
		for _i in range(warmup_frames):
			await process_frame
		var shot := ""
		if take_screenshots:
			shot = output.get_basename() + "." + view_name + ".png"
			await RenderingServer.frame_post_draw
			var image: Image = root.get_texture().get_image()
			image.save_png(shot)
			shots.append(shot)
		var frames: Array[float] = []
		var previous := Time.get_ticks_usec()
		for _i in range(sample_frames):
			await process_frame
			var tick := Time.get_ticks_usec()
			frames.append(float(tick - previous) / 1000.0)
			previous = tick
		var row := {
			"viewpoint": view_name,
			"average_fps": _fps(_average(frames)),
			"median_fps": _fps(_percentile(frames, 0.50)),
			"p50_ms": _percentile(frames, 0.50),
			"p95_ms": _percentile(frames, 0.95),
			"p99_ms": _percentile(frames, 0.99),
			"low_1pct_fps": _fps(_mean_slowest(frames, 0.01)),
			"draw_calls": RenderingServer.get_rendering_info(
				RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME
			),
			"objects": RenderingServer.get_rendering_info(
				RenderingServer.RENDERING_INFO_TOTAL_OBJECTS_IN_FRAME
			),
			"primitives": RenderingServer.get_rendering_info(
				RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME
			),
			"texture_mem_bytes": RenderingServer.get_rendering_info(
				RenderingServer.RENDERING_INFO_TEXTURE_MEM_USED
			),
			"buffer_mem_bytes": RenderingServer.get_rendering_info(
				RenderingServer.RENDERING_INFO_BUFFER_MEM_USED
			),
			"video_mem_bytes": int(Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED)),
			"mesh_instances_visible": _visible_mesh_count(visual_root),
			"camera_position": _vec(_camera_position(player)),
			"player_position": _vec(player.global_position),
			"player_yaw": rad_to_deg(player.rotation.y),
		}
		windows.append(row)
		print("FIXED_VIEW_WINDOW=" + JSON.stringify(row))
	var payload := {
		"schema": 1,
		"probe": "r67-pack-fixed-view",
		"level": level_id,
		"window": [WINDOW_SIZE.x, WINDOW_SIZE.y],
		"vsync": "disabled",
		"max_fps": 0,
		"physics_hz": 60,
		"packaged": true,
		"sidecar": sidecar,
		"warmup_frames": warmup_frames,
		"sample_frames": sample_frames,
		"load_ms_total": load_ms,
		"load_timings": load_timings,
		"production_batches": production_batches,
		"screenshots": shots,
		"windows": windows,
	}
	var file := FileAccess.open(output, FileAccess.WRITE)
	file.store_string(JSON.stringify(payload, "  "))
	file.close()
	print("FIXED_VIEW_PERF_DONE=" + output)
	quit()


func _place(player: Node3D, position: Vector3, yaw: float) -> void:
	player.global_position = position + Vector3(0.0, 0.05, 0.0)
	player.set("velocity", Vector3.ZERO)
	player.rotation.y = deg_to_rad(yaw)


func _vec(value: Vector3) -> Array:
	return [value.x, value.y, value.z]


func _camera_position(player: Node3D) -> Vector3:
	var camera := player.call("get_camera_node") as Camera3D if player.has_method("get_camera_node") else null
	return camera.global_position if camera != null else player.global_position


func _visible_mesh_count(target: Node) -> int:
	var count := 0
	for candidate in target.find_children("*", "MeshInstance3D", true, false):
		if (candidate as MeshInstance3D).is_visible_in_tree():
			count += 1
	return count


func _average(values: Array[float]) -> float:
	if values.is_empty():
		return 0.0
	var total := 0.0
	for value in values:
		total += value
	return total / float(values.size())


func _percentile(values: Array[float], fraction: float) -> float:
	if values.is_empty():
		return 0.0
	var sorted := values.duplicate()
	sorted.sort()
	var index := clampi(int(ceil(fraction * float(sorted.size()))) - 1, 0, sorted.size() - 1)
	return sorted[index]


func _mean_slowest(values: Array[float], fraction: float) -> float:
	if values.is_empty():
		return 0.0
	var sorted := values.duplicate()
	sorted.sort()
	var count := maxi(1, int(ceil(fraction * float(sorted.size()))))
	var total := 0.0
	for index in range(sorted.size() - count, sorted.size()):
		total += sorted[index]
	return total / float(count)


func _fps(frame_ms: float) -> float:
	return 1000.0 / maxf(frame_ms, 0.001)
