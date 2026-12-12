extends SceneTree
## R58 production batch lifecycle probe.
##
## Loads maps through the real start path (Start menu -> `_on_start_pressed` ->
## match active) with the overlay manifests **as installed**, so the numbers are
## the shipping configuration, not an experiment override. Between maps it uses
## the game's own "open menu -> return to map selection" flow.
##
## Records per load: batch groups, merged source instances, build time, number of
## `StaticBatch*` nodes, and whether the previous map's batch nodes are gone.
##
## Usage:
##   godot --headless --path <repo> --script tools/authoring/probe_production_batches.gd \
##     -- <output.json> <map-id> [<map-id> ...]

const WINDOW_SIZE := Vector2i(1600, 900)


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() < 2:
		push_error("usage: <output.json> <map-id> [<map-id>...]")
		quit(1)
		return
	var output := args[0]
	var maps: Array = []
	for index in range(1, args.size()):
		maps.append(args[index])

	DisplayServer.window_set_size(WINDOW_SIZE)
	Engine.physics_ticks_per_second = 60

	var game := root.get_node("GameState")
	var main: Node3D = load("res://scenes/Main.tscn").instantiate()
	root.add_child(main)
	current_scene = main
	for _i in range(5):
		await physics_frame

	var results: Array = []
	var previous_ids: Array = []
	for index in range(maps.size()):
		var map_id := String(maps[index])
		var option := {
			"id": map_id,
			"name": map_id,
			"preview": "",
			"description": "R58 production batch probe",
			"recommended_use": "batch lifecycle",
		}
		var options: Array = main.get("level_options")
		options.append(option)
		main.set("selected_level_index", options.size() - 1)
		main.get_node("StartMenu").call("set_map_options", options, options.size() - 1)
		main.call("_on_team_selected", "CT")
		var started := Time.get_ticks_msec()
		await main.call("_on_start_pressed")
		var deadline := Time.get_ticks_msec() + 180000
		while not game.match_active and Time.get_ticks_msec() < deadline:
			await process_frame
		var wall_ms := Time.get_ticks_msec() - started
		for _i in range(3):
			await physics_frame

		var level: Node = main.get_node("Level")
		var visual := main.get_node_or_null("Level/VisualRoot/LevelVisual") as Node3D
		var batches: Array = []
		if visual != null:
			for child in visual.find_children("StaticBatch*", "MeshInstance3D", true, false):
				batches.append(child)
		var meta: Dictionary = {}
		if visual != null and visual.has_meta("source_static_batches"):
			meta = visual.get_meta("source_static_batches")
		var timings: Dictionary = level.get("last_load_timings")
		var phases: Dictionary = timings.get("visual_phases_ms", {}) if timings else {}
		var leaked := 0
		for id in previous_ids:
			var node := instance_from_id(int(id))
			if node != null and is_instance_valid(node) and (node as Node).is_inside_tree():
				leaked += 1
		var vertex_points := 0
		for batch in batches:
			var mesh := (batch as MeshInstance3D).mesh
			if mesh is ArrayMesh and mesh.get_surface_count() > 0:
				vertex_points += (mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
		results.append(
			{
				"map": map_id,
				"match_active": bool(game.match_active),
				"wall_ms": wall_ms,
				"level_ms": timings.get("level_ms", 0.0) if timings else 0.0,
				"batch_phase_ms": phases.get("static_batches", 0.0),
				"groups": meta.get("groups", 0),
				"source_instances": meta.get("source_instances", 0),
				"build_ms": meta.get("build_ms", 0.0),
				"cell_size": meta.get("cell_size", 0.0),
				"skipped": meta.get("skipped", {}),
				"batch_nodes": batches.size(),
				"batch_vertex_points": vertex_points,
				"previous_batches_leaked": leaked,
			}
		)
		previous_ids = []
		for batch in batches:
			previous_ids.append(batch.get_instance_id())
		if index < maps.size() - 1:
			main.call("_open_menu", true)
			await process_frame
			await process_frame
			main.call("_return_to_map_selection")
			for _i in range(10):
				await process_frame

	var report := {
		"schema": 1,
		"kind": "production_batch_lifecycle",
		"engine_version": Engine.get_version_info().string,
		"maps": maps,
		"results": results,
	}
	var file := FileAccess.open(output, FileAccess.WRITE)
	if file == null:
		push_error("cannot write " + output)
		quit(1)
		return
	file.store_string(JSON.stringify(report, "\t"))
	file.close()
	print("PRODUCTION_BATCHES_OK loads=", results.size())
	quit(0)
