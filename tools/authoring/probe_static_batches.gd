extends SceneTree
## R57 static-batch experiment probe.
##
## Boots a real classic match, disables the manifest-driven batching at load, then
## applies and reverts `SourceStaticBatches._batch` in-process so every cell size
## sees the exact same camera, scene, materials and AI state. This avoids running
## the whole export/load pipeline once per cell size and keeps the comparison
## interleaved (A/B/A/B) so thermal drift cannot masquerade as a batching gain.
##
## Usage:
##   godot --path <repo> --script tools/authoring/probe_static_batches.gd -- \
##       <config.json> <output.json>
##
## config.json:
##   {
##     "level_id": "inferno-classic-local",
##     "cells": [0, 8, 16, 32],
##     "reps": 3,
##     "warmup_frames": 40,
##     "sample_frames": 240,
##     "viewpoints": [{"name": "spawn", "x": 0, "y": 0, "z": 0, "yaw": 0}],
##     "screenshots": true
##   }
##
## The probe disables the built-in production batch cells in-process, then applies
## and reverts `SourceStaticBatches._batch` so every cell size sees an unbatched
## scene. It no longer needs the caller to rewrite asset manifests.

const WINDOW_SIZE := Vector2i(1600, 900)
const Batcher = preload("res://scripts/level/SourceStaticBatches.gd")


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	assert(args.size() >= 2, "need config and output paths")
	var config: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(args[0]))
	assert(config is Dictionary and not config.is_empty(), "bad config")
	var output := args[1]

	DisplayServer.window_set_size(WINDOW_SIZE)
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = 0
	Engine.physics_ticks_per_second = 60

	var level_id := String(config.get("level_id", ""))
	var cells: Array = config.get("cells", [0, 16])
	var reps := int(config.get("reps", 1))
	var warmup_frames := int(config.get("warmup_frames", 40))
	var sample_frames := int(config.get("sample_frames", 240))
	var viewpoints: Array = config.get("viewpoints", [])
	var take_screenshots := bool(config.get("screenshots", false))
	var prewarm_frames := int(config.get("prewarm_frames", 45))

	var game := root.get_node("GameState")
	var round_manager := root.get_node("RoundManager")
	# Load with production batching off so every measured cell starts from the
	# same unbatched scene.
	OS.set_environment(Batcher.ENV_DISABLE, "0")
	var main: Node3D = load("res://scenes/Main.tscn").instantiate()
	root.add_child(main)
	current_scene = main
	for _i in range(5):
		await physics_frame

	var option := {
		"id": level_id,
		"name": level_id,
		"preview": "",
		"description": "R57 static batch probe",
		"recommended_use": "batch experiment",
	}
	var options: Array = main.get("level_options")
	options.append(option)
	main.set("selected_level_index", options.size() - 1)
	main.get_node("StartMenu").call("set_map_options", options, options.size() - 1)
	main.call("_on_team_selected", "CT")
	var load_started := Time.get_ticks_msec()
	await main.call("_on_start_pressed")
	main.call("_open_menu", false)
	var deadline := Time.get_ticks_msec() + 120000
	while not game.match_active and Time.get_ticks_msec() < deadline:
		await process_frame
	assert(game.match_active, "match did not start")
	var load_ms := Time.get_ticks_msec() - load_started

	var player: Node3D = main.get_node("Player")
	var level_node := main.get_node("Level")
	var visual_root := main.get_node_or_null("Level/VisualRoot/LevelVisual") as Node3D
	assert(visual_root != null, "missing LevelVisual")
	var load_timings: Dictionary = level_node.get("last_load_timings")
	var production_batches: Dictionary = {}
	if visual_root.has_meta("source_static_batches"):
		production_batches = visual_root.get_meta("source_static_batches")

	var freeze_deadline := Time.get_ticks_msec() + 30000
	while round_manager.state != round_manager.RoundState.FREEZE:
		await process_frame
		if Time.get_ticks_msec() > freeze_deadline:
			break
	# Stop the freeze clock so every A/B window lives in the same round phase.
	round_manager.set_process(false)
	await process_frame
	round_manager.time_remaining = 1.0e9
	# Pin the player. Different cells spend different amounts of time building
	# batches; with gravity running, the camera would drift between windows and
	# the screenshots would no longer be comparable.
	player.set_physics_process(false)

	var inventory := _inventory(visual_root)
	var windows: Array = []
	var shots: Array = []

	for viewpoint in viewpoints:
		var name := String(viewpoint.get("name", "view"))
		# "spawn" keeps the live player pose the game itself chose. Teleporting to
		# the level's generic `start` point is a different place and a different
		# view, which would silently invalidate the comparison with earlier runs.
		if not bool(viewpoint.get("spawn", false)):
			var position := Vector3(float(viewpoint.get("x", 0.0)), float(viewpoint.get("y", 0.0)), float(viewpoint.get("z", 0.0)))
			var yaw := float(viewpoint.get("yaw", 0.0))
			_place(player, position, yaw)
		for _i in range(20):
			await physics_frame
		for _i in range(10):
			await process_frame
		# Warm the render pipeline for every configuration before the first
		# measured window. The first window of a run otherwise pays lazy
		# shader/pipeline compilation; that once made cell 16 look ~70 FPS slower
		# than cell 32 only because cell 16 happened to run first.
		if not cells.is_empty():
			for cell in cells:
				var warm := _snapshot_visibility(visual_root)
				_apply(visual_root, float(cell), warm)
				for _i in range(prewarm_frames):
					await process_frame
				_revert(visual_root, warm)
				for _i in range(3):
					await process_frame

		if cells.is_empty():
			# Production mode: sample the scene exactly as the game built it at
			# load, without touching batching at all. This is the number that has
			# to match a real match, not a probe-applied approximation.
			var base := output.get_basename() + "." + name + ".base.png"
			var base_row: Dictionary = await _measure(
				name, 0.0, 0, 0, sample_frames, shots, take_screenshots, base
			)
			base_row["batch"] = {}
			windows.append(base_row)
			print("R57_WINDOW=" + JSON.stringify(base_row))
			continue

		for rep in range(reps):
			# Rotate the cell order every rep so ordering/thermal drift cannot be
			# mistaken for a batching effect; `order_index` records the position.
			var order := _rotate(cells, rep)
			for index in range(order.size()):
				var cell := float(order[index])
				var snapshot := _snapshot_visibility(visual_root)
				var batch := _apply(visual_root, cell, snapshot)
				var shot := ""
				if take_screenshots and rep == 0:
					shot = output.get_basename() + "." + name + ".c" + str(int(cell)) + ".png"
				var row: Dictionary = await _measure(
					name, cell, rep, warmup_frames, sample_frames, shots, shot != "", shot
				)
				row["batch"] = batch
				row["order_index"] = index
				windows.append(row)
				print("R57_WINDOW=" + JSON.stringify(row))
				_revert(visual_root, snapshot)
				await process_frame

	var payload := {
		"probe": "r57-static-batches",
		"level": level_id,
		"window": [WINDOW_SIZE.x, WINDOW_SIZE.y],
		"vsync": "disabled",
		"max_fps": 0,
		"module": "SourceStaticBatches._batch",
		"mode": "production" if cells.is_empty() else "cells",
		"cells": cells,
		"reps": reps,
		"prewarm_frames": prewarm_frames,
		"production_manifest_batches": production_batches,
		"load_ms_total": load_ms,
		"load_timings": load_timings,
		"inventory": inventory,
		"screenshots": shots,
		"windows": windows,
	}
	var file := FileAccess.open(output, FileAccess.WRITE)
	file.store_string(JSON.stringify(payload, "  "))
	file.close()
	print("R57_DONE=" + output)
	quit()


func _place(player: Node3D, position: Vector3, yaw: float) -> void:
	player.global_position = position + Vector3(0.0, 0.05, 0.0)
	player.set("velocity", Vector3.ZERO)
	player.rotation.y = deg_to_rad(yaw)


func _rotate(cells: Array, rep: int) -> Array:
	if cells.is_empty():
		return cells
	var offset := rep % cells.size()
	return cells.slice(offset) + cells.slice(0, offset)


func _measure(
	name: String,
	cell: float,
	rep: int,
	warmup_frames: int,
	sample_frames: int,
	shots: Array,
	capture: bool,
	shot_path: String
) -> Dictionary:
	for _i in range(warmup_frames):
		await process_frame
	if capture:
		await RenderingServer.frame_post_draw
		var image: Image = root.get_texture().get_image()
		image.save_png(shot_path)
		shots.append(shot_path)
	var frames: Array[float] = []
	var previous := Time.get_ticks_usec()
	for _i in range(sample_frames):
		await process_frame
		var tick := Time.get_ticks_usec()
		frames.append(float(tick - previous) / 1000.0)
		previous = tick
	return {
		"viewpoint": name,
		"cell": cell,
		"rep": rep,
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
		"mesh_instances_visible": _visible_mesh_count(current_scene.get_node("Level/VisualRoot/LevelVisual")),
	}


func _visible_mesh_count(root: Node) -> int:
	var count := 0
	for candidate in root.find_children("*", "MeshInstance3D", true, false):
		if (candidate as MeshInstance3D).is_visible_in_tree():
			count += 1
	return count


func _snapshot_visibility(root: Node) -> Dictionary:
	var snapshot := {}
	for candidate in root.find_children("*", "MeshInstance3D", true, false):
		var node := candidate as MeshInstance3D
		snapshot[node.get_instance_id()] = {"node": node, "visible": node.visible}
	return snapshot


func _apply(root: Node3D, cell: float, snapshot: Dictionary) -> Dictionary:
	if cell <= 0.0:
		return {"groups": 0, "source_instances": 0, "build_ms": 0.0, "cell_size": 0.0, "hidden_sources": 0}
	var began := Time.get_ticks_usec()
	var result: Dictionary = Batcher._batch(root, cell)
	result["build_ms"] = float(Time.get_ticks_usec() - began) / 1000.0
	var hidden := 0
	for entry in snapshot.values():
		var candidate: Variant = entry["node"]
		if is_instance_valid(candidate) and entry["visible"] and not candidate.visible:
			hidden += 1
	result["hidden_sources"] = hidden
	return result


func _revert(root: Node3D, snapshot: Dictionary) -> void:
	var batches: Array[Node] = []
	for child in root.get_children():
		if String(child.name).begins_with("StaticBatch"):
			batches.append(child)
	for batch in batches:
		root.remove_child(batch)
		batch.free()
	for entry in snapshot.values():
		var candidate: Variant = entry["node"]
		if is_instance_valid(candidate):
			candidate.visible = entry["visible"]


## Coarse census of what the batcher can and cannot touch. Diagnostic only; the
## authoritative selection logic lives in SourceStaticBatches.
func _inventory(root: Node3D) -> Dictionary:
	var total := 0
	var single_surface := 0
	var multi_surface := 0
	var has_children := 0
	var skinned := 0
	var blend_shapes := 0
	var transparent_material := 0
	var no_standard_material := 0
	var overlay_material := 0
	var too_big_for_16 := 0
	var unsupported_custom := 0
	var batchable_16 := 0
	for candidate in root.find_children("*", "MeshInstance3D", true, false):
		var node := candidate as MeshInstance3D
		total += 1
		if not node.mesh is ArrayMesh:
			continue
		var mesh := node.mesh as ArrayMesh
		if mesh.get_surface_count() != 1:
			multi_surface += 1
			continue
		single_surface += 1
		if node.get_child_count() != 0:
			has_children += 1
			continue
		if node.skin != null:
			skinned += 1
			continue
		if mesh.get_blend_shape_count() != 0:
			blend_shapes += 1
			continue
		var material := node.get_active_material(0) as StandardMaterial3D
		if material == null:
			no_standard_material += 1
			continue
		if material.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED:
			transparent_material += 1
			continue
		if node.material_overlay != null:
			overlay_material += 1
			continue
		if not Batcher._supported_custom_channels(mesh.surface_get_format(0)):
			unsupported_custom += 1
			continue
		var box: AABB = node.global_transform * mesh.get_aabb()
		if box.size.length() > 32.0:
			too_big_for_16 += 1
			continue
		batchable_16 += 1
	return {
		"mesh_instances_total": total,
		"single_surface": single_surface,
		"multi_surface": multi_surface,
		"has_children": has_children,
		"skinned": skinned,
		"blend_shapes": blend_shapes,
		"transparent_material": transparent_material,
		"no_standard_material": no_standard_material,
		"overlay_material": overlay_material,
		"unsupported_custom_channels": unsupported_custom,
		"bigger_than_32m_diagonal": too_big_for_16,
		"candidate_for_16m": batchable_16,
	}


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
	return 1000.0 / frame_ms if frame_ms > 0.0 else 0.0
