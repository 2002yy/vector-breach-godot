extends SceneTree
## Probe real-map collision-cache + navigation-graph setup cost without Main/presentation.
## Usage: godot --headless --fixed-fps 60 --path <repo> --script ... -- <out.json> <map_id>

const LevelDataLoader = preload("res://scripts/level/LevelDataLoader.gd")
const ClassicMatchLayout = preload("res://scripts/level/ClassicMatchLayout.gd")
const CollisionCache = preload("res://scripts/level/SourceCollisionCache.gd")
const Navigation = preload("res://scripts/ai/BotNavigationModel.gd")


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() < 2:
		push_error("usage: <out.json> <level_id>")
		quit(1)
		return
	var out_path := String(args[0])
	var level_id := String(args[1])
	var report := {"level_id": level_id}
	var began := Time.get_ticks_usec()
	var level_data := LevelDataLoader.load_level(level_id)
	report["level_json_ms"] = snappedf(float(Time.get_ticks_usec() - began) / 1000.0, 0.01)
	if level_data.is_empty():
		report["error"] = "missing level"
		_write(out_path, report)
		quit(1)
		return
	var layout: Dictionary = {}
	if level_data.has("match_manifest"):
		var l_began := Time.get_ticks_usec()
		layout = ClassicMatchLayout.load_authored(level_data)
		report["layout_ms"] = snappedf(float(Time.get_ticks_usec() - l_began) / 1000.0, 0.01)
		report["layout_ok"] = not layout.is_empty()
	var graph: Dictionary = layout.get("navigationGraph", {}) as Dictionary
	if graph.is_empty():
		var g_began := Time.get_ticks_usec()
		graph = _build_graph_from_routes(level_data)
		report["graph_from_routes_ms"] = snappedf(float(Time.get_ticks_usec() - g_began) / 1000.0, 0.01)
	report["nav_points"] = (graph.get("points", []) as Array).size()
	report["nav_links"] = (graph.get("links", []) as Array).size()
	var n_began := Time.get_ticks_usec()
	var nav_model := Navigation.prepare(graph)
	report["nav_prepare_ms"] = snappedf(float(Time.get_ticks_usec() - n_began) / 1000.0, 0.01)
	report["nav_ready"] = nav_model != null and not nav_model.points.is_empty()
	var collision_source := String(level_data.get("runtime_collision_scene", ""))
	if collision_source.is_empty():
		collision_source = String(level_data.get("visual_scene", ""))
	if not ResourceLoader.exists(collision_source, "PackedScene"):
		report["collision_source"] = collision_source
		report["collision_error"] = "missing PackedScene"
		report["physics_ready"] = false
		_write(out_path, report)
		quit(0)
		return
	var load_began := Time.get_ticks_usec()
	var scene_resource := load(collision_source) as PackedScene
	report["collision_load_ms"] = snappedf(float(Time.get_ticks_usec() - load_began) / 1000.0, 0.01)
	if scene_resource == null:
		report["collision_error"] = "load failed"
		report["physics_ready"] = false
		_write(out_path, report)
		quit(0)
		return
	var inst_began := Time.get_ticks_usec()
	var root_node := scene_resource.instantiate() as Node3D
	report["collision_instantiate_ms"] = snappedf(float(Time.get_ticks_usec() - inst_began) / 1000.0, 0.01)
	if root_node == null:
		report["collision_error"] = "instantiate failed"
		report["physics_ready"] = false
		_write(out_path, report)
		quit(0)
		return
	root.add_child(root_node)
	# Build collision from existing SourceCollisionCache shapes, same path keys
	# and transforms as GrayboxLevel's runtime collision builder.
	var cache_began := Time.get_ticks_usec()
	var proof := CollisionCache.verify_files(collision_source)
	report["cache_verify_status"] = String(proof.get("status", ""))
	var receipt := {}
	var cached: Dictionary = CollisionCache.load_shapes(root_node, collision_source, receipt, CollisionCache.DIRECTORY, proof)
	report["cache_receipt"] = receipt
	var mesh_count := 0
	var attached := 0
	var mesh_nodes := CollisionCache.meshes(root_node)
	for path_key in mesh_nodes:
		mesh_count += 1
		var mesh_instance := mesh_nodes[path_key] as MeshInstance3D
		if mesh_instance == null:
			continue
		var shape: Shape3D = cached.get(String(path_key)) if not cached.is_empty() else null
		if shape == null and mesh_instance.mesh != null:
			shape = mesh_instance.mesh.create_trimesh_shape()
		if shape == null:
			continue
		var body := StaticBody3D.new()
		body.name = "RuntimeCollision"
		body.collision_layer = 1
		body.collision_mask = 1
		var shape_node := CollisionShape3D.new()
		shape_node.name = "CollisionShape3D"
		shape_node.shape = shape
		body.add_child(shape_node)
		mesh_instance.add_child(body)
		attached += 1
	report["collision_cache_ms"] = snappedf(float(Time.get_ticks_usec() - cache_began) / 1000.0, 0.01)
	report["collision_meshes"] = mesh_count
	report["collision_attached"] = attached
	report["physics_ready"] = attached > 0
	# Let physics register shapes; sample one physics frame cost.
	var frame_began := Time.get_ticks_usec()
	await physics_frame
	await process_frame
	report["settle_ms"] = snappedf(float(Time.get_ticks_usec() - frame_began) / 1000.0, 0.01)
	report["total_setup_ms"] = snappedf(float(Time.get_ticks_usec() - began) / 1000.0, 0.01)
	_write(out_path, report)
	quit(0)


func _build_graph_from_routes(level_data: Dictionary) -> Dictionary:
	var points: Array = []
	var links: Array = []
	var point_indices: Dictionary = {}
	var link_keys: Dictionary = {}
	var route_profiles: Dictionary = level_data.get("aiRouteProfiles", {}) as Dictionary
	var route_sources: Array = [level_data.get("routes", {}), level_data.get("aiRoutes", {})]
	for source_variant in route_sources:
		if not source_variant is Dictionary:
			continue
		var source := source_variant as Dictionary
		for route_name_variant in source.keys():
			var route_name := String(route_name_variant)
			var route_variant: Variant = source.get(route_name, [])
			if not route_variant is Array:
				continue
			var route := route_variant as Array
			if route.is_empty() or not route[0] is Array:
				continue
			var profile: Dictionary = route_profiles.get(route_name, {}) as Dictionary
			var previous_index := -1
			for point_variant in route:
				if not point_variant is Array:
					continue
				var point_array := point_variant as Array
				if point_array.size() < 2:
					continue
				var point := Vector3(
					float(point_array[0]),
					float(point_array[1]) if point_array.size() >= 3 else 1.0,
					float(point_array[2]) if point_array.size() >= 3 else float(point_array[1])
				)
				var point_key := "%d|%d|%d" % [
					roundi(point.x * 4.0), roundi(point.y * 4.0), roundi(point.z * 4.0)
				]
				var point_index := -1
				if point_indices.has(point_key):
					point_index = int(point_indices[point_key])
				else:
					point_index = points.size()
					point_indices[point_key] = point_index
					points.append([point.x, point.y, point.z])
				if previous_index >= 0 and previous_index != point_index:
					var low := mini(previous_index, point_index)
					var high := maxi(previous_index, point_index)
					var link := {
						"from": low, "to": high, "route": route_name,
						"danger": clampf(float(profile.get("danger", 0.0)), 0.0, 1.0),
						"cover": clampf(float(profile.get("cover", 0.0)), 0.0, 1.0),
						"costMultiplier": clampf(float(profile.get("costMultiplier", 1.0)), 0.25, 4.0),
						"precise": bool(profile.get("precise", false)),
						"crouch": bool(profile.get("crouch", false)),
						"ladder": bool(profile.get("ladder", false)),
					}
					var link_key := "%d|%d|%s" % [low, high, JSON.stringify(link)]
					if not link_keys.has(link_key):
						link_keys[link_key] = true
						links.append(link)
				previous_index = point_index
	return {"points": points, "links": links}


func _write(path: String, payload: Dictionary) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		push_error("cannot write " + path)
		return
	file.store_string(JSON.stringify(payload, "\t"))
	file.close()
	print("REAL_MAP_SETUP_OK ", JSON.stringify(payload))
