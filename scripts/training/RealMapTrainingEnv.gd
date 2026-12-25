extends Node3D
## Real-map navigation training/eval environment (R62-F L4-L7).


class FrameNotifier:
	extends Node
	signal physics_done
	var armed := false

	func _physics_process(_delta: float) -> void:
		if armed:
			armed = false
			physics_done.emit()
##
## Reuses real map collision (existing collision cache/shapes or Gatehouse box
## geometry), real authored navigation graphs (classic manifest graph or
## Gatehouse route graph), and the real TacticalActor physics + shared
## MovementPolicy. Presentation/Main menus are skipped; maps are loaded lazily,
## cached in-process and made active/inactive by collision layer so reset is
## cheap. Legal observation matches the R62-D 102-dim training schema:
## own state, navigation target (current global-path waypoint or final goal),
## local 8-ray obstacle probes and static map semantics; no hidden actors.
##
## Levels:
##   L4 - Gatehouse connected multi-region routes
##   L5 - classic map local region (curved/multi-level/complex links)
##   L6 - local region with dynamic obstacles and coexisting actors
##   L7 - full-map single-bot route (spawn/objective or cross-map waypoints)
## nav_mode:
##   hybrid - global authored path + current waypoint target (policy local move)
##   direct - final goal target only (no global path)
##   rule   - global path + rule steering (also action=-1 uses rule steering)

const ACTION_COUNT := 33
const DIRECTION_BINS := 16
const DEFAULT_STEP_FRAMES := 8
const MAX_EPISODE_STEPS := 650
const REACH_RADIUS := 1.2
const WAYPOINT_RADIUS := 1.0
const MOVE_SPEED := 5.4
const SLOW_SPEED_SCALE := 0.6
const REWARD_PROGRESS_SCALE := 2.0
const REWARD_STEP_PENALTY := 0.01
const REWARD_BLOCKED_PENALTY := 0.05
const REWARD_WAYPOINT_BONUS := 5.0
const PROBE_DIRECTIONS := 8
const PROBE_RANGE := 3.0
const LOCAL_CELL := 10.0
const LEVELS := ["L4", "L5", "L6", "L7"]
const MAPS := {
	"gatehouse": "res://data/levels/gatehouse.json",
	"mirage-classic-local": "res://data/levels/mirage-classic-local.json",
	"inferno-classic-local": "res://data/levels/inferno-classic-local.json",
	"dustline-depths": "res://data/levels/dustline-depths.json",
}
const CLASSIC_MANIFESTS := {
	"mirage-classic-local": "res://data/levels/match-local/mirage-classic-local.json",
	"inferno-classic-local": "res://data/levels/match-local/inferno-classic-local.json",
	"dustline-depths": "res://data/levels/match-local/dustline.json",
}
const LEVEL_DEFAULT_MAP := {
	"L4": "gatehouse",
	"L5": "mirage-classic-local",
	"L6": "mirage-classic-local",
	"L7": "mirage-classic-local",
}

const LevelDataLoader = preload("res://scripts/level/LevelDataLoader.gd")
const ClassicMatchLayout = preload("res://scripts/level/ClassicMatchLayout.gd")
const CollisionCache = preload("res://scripts/level/SourceCollisionCache.gd")
const Navigation = preload("res://scripts/ai/BotNavigationModel.gd")

var actor: CharacterBody3D
var _actor_scene: PackedScene
var _goal := Vector3.ZERO
var _start := Vector3.ZERO
var _target := Vector3.ZERO
var _waypoints: Array[Vector3] = []
var _waypoint_index := 0
var _nav_path_indices: Array[int] = []
var _nav_path_length := 0.0
var _path_y_span := 0.0
var _sim_time := 0.0
var _rng := RandomNumberGenerator.new()
var _steps := 0
var _path_length := 0.0
var _last_position := Vector3.ZERO
var _action_counts := {}
var _collision_frames := 0
var _blocked_steps := 0
var _episode_reward := 0.0
var _last_action := 0
var _last_rule_action := 0
var _setup_ready := false
var _setup_error := ""
var _level := "L5"
var _map_id := "mirage-classic-local"
var _nav_mode := "hybrid"
var _reach_radius := REACH_RADIUS
var _waypoint_radius := WAYPOINT_RADIUS
var _seed := 0
var _waypoints_reached := 0
var _maps: Dictionary = {}
var _task_cache: Dictionary = {}
var _active_map_id := ""
var _nav_model: BotNavigationModel
var _other_actors: Array = []
var _dynamic_bodies: Array = []
var _dynamic_specs: Array = []
var _companion_specs: Array = []
var _dynamic_enabled := false
var _layout := "legacy"
var _rule_mode := "legacy"
var _dynamic_scenario := ""
var _env_time := 0.0
var _frame_notifier: FrameNotifier
var _rule_stuck_steps := 0
var _rule_side_sign := 1
var _rule_side_hold := 0
var _rule_last_pos := Vector3.ZERO
var _rule_maneuver := "direct"


func _ready() -> void:
	_actor_scene = load("res://scenes/combat/TacticalActor.tscn") as PackedScene
	# High physics priority so the signal fires after all actor physics steps in
	# this frame; awaiting it gives exact fixed-frame stepping even when the
	# server freezes the env between requests.
	_frame_notifier = FrameNotifier.new()
	_frame_notifier.name = "FrameNotifier"
	_frame_notifier.process_physics_priority = 1000000
	add_child(_frame_notifier)
	_spawn_actor()
	_spawn_companions()
	_spawn_dynamic_boxes()
	_setup_ready = true


func _spawn_actor() -> void:
	actor = _actor_scene.instantiate() as CharacterBody3D
	actor.name = "RealMapActor"
	actor.position = Vector3(0.0, 1.0, 0.0)
	add_child(actor)
	actor.call(
		"configure_from_record",
		{
			"name": "RLRealMap", "team": "T", "aiEnabled": false, "aiCombatEnabled": false,
			"weapon": "pistol", "health": 100, "armor": 0, "aiMoveSpeed": MOVE_SPEED,
		}
	)
	actor.velocity = Vector3.ZERO


func _spawn_companions() -> void:
	for index in range(4):
		var companion := _actor_scene.instantiate() as CharacterBody3D
		companion.name = "Companion%d" % index
		companion.position = Vector3(0.0, -100.0, 0.0)
		add_child(companion)
		companion.call(
			"configure_from_record",
			{
				"name": "RLCompanion%d" % index, "team": "T", "aiEnabled": false,
				"aiCombatEnabled": false, "weapon": "pistol", "health": 100,
				"armor": 0, "aiMoveSpeed": 2.4,
			}
		)
		companion.collision_layer = 0
		companion.collision_mask = 1
		companion.set_physics_process(false)
		_other_actors.append(companion)


func _spawn_dynamic_boxes() -> void:
	for index in range(4):
		var body := StaticBody3D.new()
		body.name = "DynamicObstacle%d" % index
		body.collision_layer = 0
		body.collision_mask = 1
		var shape_node := CollisionShape3D.new()
		var box := BoxShape3D.new()
		box.size = Vector3(1.6, 1.8, 1.6)
		shape_node.shape = box
		body.add_child(shape_node)
		body.position = Vector3(0.0, -100.0, 0.0)
		add_child(body)
		_dynamic_bodies.append(body)


func _map_manifest_path(map_id: String) -> String:
	return String(CLASSIC_MANIFESTS.get(map_id, ""))


func _load_map(map_id: String) -> Dictionary:
	if _maps.has(map_id):
		return _maps[map_id] as Dictionary
	if not MAPS.has(map_id):
		push_error("unknown map: " + map_id)
		return {}
	var level_data := LevelDataLoader.load_level(map_id, false)
	if level_data.is_empty():
		return {}
	var root_node := Node3D.new()
	root_node.name = "Map_" + map_id
	add_child(root_node)
	var static_bodies: Array = []
	var info := {
		"map_id": map_id, "root": root_node, "bodies": static_bodies,
		"nav_points": [], "nav_links": [], "graph": {}, "layout": {},
		"spawns": {}, "objectives": [], "grid": {}, "load_timings": {},
		"generation": 0,
	}
	var began := Time.get_ticks_usec()
	var loaded := true
	if map_id == "gatehouse":
		_build_gatehouse_collision(level_data, root_node, static_bodies, info)
		_build_gatehouse_graph(info)
	else:
		loaded = _load_classic_map(level_data, map_id, root_node, static_bodies, info)
	info.load_timings["total_ms"] = snappedf(float(Time.get_ticks_usec() - began) / 1000.0, 0.01)
	if not loaded:
		info["ready"] = false
		info["setup_error"] = String(info.get("setup_error", "load_failed:" + map_id))
		root_node.queue_free()
		return info
	info["nav_model"] = Navigation.prepare(info["graph"])
	_build_grid(info)
	info["ready"] = true
	_maps[map_id] = info
	return info


func _build_gatehouse_collision(
	level_data: Dictionary, root_node: Node3D, static_bodies: Array, info: Dictionary
) -> void:
	# Floor + generous boundary keep the real Gatehouse box layout bounded.
	var floor_body := StaticBody3D.new()
	floor_body.name = "GatehouseFloor"
	floor_body.collision_layer = 1
	floor_body.collision_mask = 1
	var floor_shape := CollisionShape3D.new()
	var floor_box := BoxShape3D.new()
	floor_box.size = Vector3(84.0, 0.2, 124.0)
	floor_shape.shape = floor_box
	floor_shape.position = Vector3(0.0, -0.1, -3.0)
	floor_body.add_child(floor_shape)
	root_node.add_child(floor_body)
	static_bodies.append(floor_body)
	for wall in [
		[Vector3(0.0, 1.5, -61.0), Vector3(84.0, 3.0, 0.5)],
		[Vector3(0.0, 1.5, 55.0), Vector3(84.0, 3.0, 0.5)],
		[Vector3(-40.0, 1.5, -3.0), Vector3(0.5, 3.0, 124.0)],
		[Vector3(40.0, 1.5, -3.0), Vector3(0.5, 3.0, 124.0)],
	]:
		var wall_body := StaticBody3D.new()
		wall_body.name = "GatehouseBoundary"
		wall_body.collision_layer = 1
		wall_body.collision_mask = 1
		var wall_shape := CollisionShape3D.new()
		var wall_box := BoxShape3D.new()
		wall_box.size = wall[1] as Vector3
		wall_shape.shape = wall_box
		wall_body.position = wall[0] as Vector3
		wall_body.add_child(wall_shape)
		root_node.add_child(wall_body)
		static_bodies.append(wall_body)
	var seen := {}
	for group_name in ["walls", "covers", "obstacles", "floors", "stairs"]:
		var entries: Variant = level_data.get(group_name, [])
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
			var width := float(entry["sx"])
			var depth := float(entry["sz"])
			var height := float(entry.get("h", 2.0))
			var body := StaticBody3D.new()
			body.name = "GatehouseBox"
			body.collision_layer = 1
			body.collision_mask = 1
			var shape_node := CollisionShape3D.new()
			var box := BoxShape3D.new()
			box.size = Vector3(width, height, depth)
			shape_node.shape = box
			body.position = Vector3(float(entry["x"]), height * 0.5, float(entry["z"]))
			body.add_child(shape_node)
			root_node.add_child(body)
			static_bodies.append(body)
	info.layout = level_data


func _build_gatehouse_graph(info: Dictionary) -> void:
	# Same route-graph construction as CombatSandbox._build_navigation_graph,
	# with a common standing height so 2D route points are usable waypoints.
	var level_data: Dictionary = info.layout as Dictionary
	var points: Array = []
	var links: Array = []
	var point_indices: Dictionary = {}
	var link_keys: Dictionary = {}
	var route_profiles: Dictionary = level_data.get("aiRouteProfiles", {}) as Dictionary
	var height := 0.901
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
					height,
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
	info.nav_points = points
	info.nav_links = links
	info.graph = {"points": points, "links": links}
	var spawns := {}
	var routes: Dictionary = level_data.get("routes", {}) as Dictionary
	for spawn_name in ["attackerSpawn", "defenderSpawn", "siteA", "siteB"]:
		var point_variant: Variant = routes.get(spawn_name, [])
		if point_variant is Array and (point_variant as Array).size() >= 2 and not (point_variant as Array)[0] is Array:
			var arr := point_variant as Array
			spawns[spawn_name] = Vector3(float(arr[0]), height, float(arr[1]))
	info.spawns = spawns
	var objectives: Array = []
	for site_name in ["siteA", "siteB"]:
		if spawns.has(site_name):
			var site: Vector3 = spawns[site_name] as Vector3
			objectives.append({"id": String(site_name), "x": site.x, "y": site.y, "z": site.z})
	info.objectives = objectives


func _load_classic_map(
	level_data: Dictionary, map_id: String, root_node: Node3D,
	static_bodies: Array, info: Dictionary
) -> bool:
	# Authored layout/navigation graph from the frozen local manifest, always
	# through the same validation gate as the product loader.
	var manifest_path := _map_manifest_path(map_id)
	var manifest: Dictionary = {}
	if FileAccess.file_exists(manifest_path):
		var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(manifest_path))
		if parsed is Dictionary:
			manifest = parsed as Dictionary
	var layout: Dictionary = ClassicMatchLayout.load_authored(level_data, manifest_path)
	if layout.is_empty():
		info["setup_error"] = "missing_classic_layout:" + map_id
		push_error("missing verified layout for " + map_id)
		return false
	info.layout = layout
	var graph: Dictionary = layout.get("navigationGraph", {}) as Dictionary
	info.graph = graph
	info.nav_points = graph.get("points", [])
	info.nav_links = graph.get("links", [])
	info.spawns = layout.get("matchSpawns", {})
	info.objectives = layout.get("objectives", [])
	# Real collision: instantiate the collision scene, attach verified cached
	# trimesh shapes per COLLISION_* mesh exactly like GrayboxLevel, fallback to
	# mesh.create_trimesh_shape() when a cache receipt is stale/invalid.
	var source := String(level_data.get("runtime_collision_scene", ""))
	if source.is_empty():
		source = String(level_data.get("visual_scene", ""))
	if source.is_empty():
		source = String(manifest.get("collision_path", ""))
	var load_began := Time.get_ticks_usec()
	var scene_resource := load(source) as PackedScene if ResourceLoader.exists(source, "PackedScene") else null
	info.load_timings["collision_load_ms"] = snappedf(float(Time.get_ticks_usec() - load_began) / 1000.0, 0.01)
	if scene_resource == null:
		info["setup_error"] = "missing_collision_scene:" + source
		push_error("cannot load collision source: " + source)
		return false
	var collision_root := scene_resource.instantiate() as Node3D
	if collision_root == null:
		info["setup_error"] = "invalid_collision_scene:" + source
		push_error("cannot instantiate collision source: " + source)
		return false
	root_node.add_child(collision_root)
	var proof := CollisionCache.verify_files(source)
	info["cache_status"] = String(proof.get("status", ""))
	var receipt := {}
	var cached: Dictionary = CollisionCache.load_shapes(
		collision_root, source, receipt, CollisionCache.DIRECTORY, proof
	)
	info["collision_receipt"] = receipt
	var mesh_nodes := CollisionCache.meshes(collision_root)
	var attached := 0
	var fallback_meshes := 0
	for path_key in mesh_nodes:
		var mesh_instance := mesh_nodes[path_key] as MeshInstance3D
		if mesh_instance == null:
			continue
		var shape: Shape3D = cached.get(String(path_key)) if not cached.is_empty() else null
		if shape == null and mesh_instance.mesh != null:
			shape = mesh_instance.mesh.create_trimesh_shape()
			fallback_meshes += 1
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
		static_bodies.append(body)
		attached += 1
	info["collision_meshes"] = mesh_nodes.size()
	info["collision_attached"] = attached
	info["collision_fallback_meshes"] = fallback_meshes
	if attached <= 0:
		info["setup_error"] = "no_collision_shapes:" + map_id
		push_error("classic map has no collision shapes: " + map_id)
		return false
	# Hide imported render meshes; headless training only consumes collision.
	for node in root_node.find_children("*", "MeshInstance3D", true, false):
		var mi := node as MeshInstance3D
		if mi != null:
			mi.visible = false
	return true


func _build_grid(info: Dictionary) -> void:
	var grid := {}
	var points: Array = info.nav_points as Array
	for index in range(points.size()):
		var p_array: Array = points[index] as Array
		var key := "%d|%d" % [
			int(floor(float(p_array[0]) / LOCAL_CELL)),
			int(floor(float(p_array[2]) / LOCAL_CELL)),
		]
		if not grid.has(key):
			grid[key] = []
		(grid[key] as Array).append(index)
	info.grid = grid


func _set_map_active(map_id: String) -> void:
	if _active_map_id == map_id:
		return
	for other_id_variant in _maps.keys():
		var other_id := String(other_id_variant)
		var data: Dictionary = _maps[other_id] as Dictionary
		var layer := 1 if other_id == map_id else 0
		for body_variant in data.bodies as Array:
			var body := body_variant as StaticBody3D
			if body != null:
				body.collision_layer = layer
				body.collision_mask = 1
	_active_map_id = map_id
	var active: Dictionary = _maps[map_id] as Dictionary
	_nav_model = active.nav_model as BotNavigationModel


func _point_from_nav(info: Dictionary, index: int) -> Vector3:
	var points: Array = info.nav_points as Array
	if index < 0 or index >= points.size():
		return Vector3.ZERO
	var arr: Array = points[index] as Array
	return Vector3(float(arr[0]), float(arr[1]), float(arr[2]))


func _nearest_nav(info: Dictionary, point: Vector3) -> int:
	if _nav_model == null:
		return -1
	return _nav_model.nearest_index(Vector3(point.x, point.y, point.z))


func _find_nav_path(start_idx: int, goal_idx: int) -> Array[int]:
	if _nav_model == null:
		return []
	var danger: Array[Dictionary] = []
	return _nav_model.find_path(start_idx, goal_idx, danger)


func _path_length_for(path: Array[int], info: Dictionary) -> float:
	var total := 0.0
	for index in range(1, path.size()):
		total += _point_from_nav(info, path[index - 1]).distance_to(_point_from_nav(info, path[index]))
	return total


func _path_y_span_for(path: Array[int], info: Dictionary) -> float:
	if path.is_empty():
		return 0.0
	var min_y := INF
	var max_y := -INF
	for index in path:
		var y := _point_from_nav(info, index).y
		min_y = minf(min_y, y)
		max_y = maxf(max_y, y)
	return max_y - min_y


func _pick_pair_generic(info: Dictionary, seed_value: int, min_dist: float, max_dist: float, min_path: float, max_path: float) -> Dictionary:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value * 2654435761 + 97
	var points: Array = info.nav_points as Array
	var count := points.size()
	if count < 2:
		return {}
	var start_idx := rng.randi_range(0, count - 1)
	for _attempt in range(24):
		var candidate := rng.randi_range(0, count - 1)
		if candidate == start_idx:
			continue
		var a := _point_from_nav(info, start_idx)
		var b := _point_from_nav(info, candidate)
		var horizontal := Vector2(a.x - b.x, a.z - b.z).length()
		if horizontal < min_dist or horizontal > max_dist:
			continue
		var path := _find_nav_path(start_idx, candidate)
		if path.is_empty():
			continue
		var length := _path_length_for(path, info)
		if length < min_path or length > max_path:
			continue
		return {"start_index": start_idx, "goal_index": candidate, "path": path, "path_length": length}
	# Relaxed fallback: random pair with any connected route.
	for _attempt in range(40):
		var other := rng.randi_range(0, count - 1)
		if other == start_idx:
			continue
		var path2 := _find_nav_path(start_idx, other)
		if path2.is_empty():
			continue
		return {
			"start_index": start_idx, "goal_index": other, "path": path2,
			"path_length": _path_length_for(path2, info),
		}
	return {}


func _pick_pair_local(info: Dictionary, seed_value: int) -> Dictionary:
	# Prefer a multi-level local route when one is found within the budget.
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value * 2246822519 + 131
	var points: Array = info.nav_points as Array
	var count := points.size()
	if count < 2:
		return {}
	var start_idx := rng.randi_range(0, count - 1)
	var start_point := _point_from_nav(info, start_idx)
	var grid: Dictionary = info.grid as Dictionary
	var radius_cells := int(ceil(42.0 / LOCAL_CELL))
	var candidates: Array[int] = []
	var gx := int(floor(start_point.x / LOCAL_CELL))
	var gz := int(floor(start_point.z / LOCAL_CELL))
	for dx in range(-radius_cells, radius_cells + 1):
		for dz in range(-radius_cells, radius_cells + 1):
			var key := "%d|%d" % [gx + dx, gz + dz]
			if grid.has(key):
				for index_variant in grid[key] as Array:
					var candidate := int(index_variant)
					if candidate != start_idx:
						candidates.append(candidate)
	# Sample at most 16 candidates per reset; AStar queries on dense classic
	# graphs are the dominant reset cost, so keep the budget bounded.
	var attempts := mini(16, candidates.size())
	var best := {}
	for _attempt in range(attempts):
		var candidate := candidates[rng.randi_range(0, candidates.size() - 1)]
		var goal_point := _point_from_nav(info, candidate)
		var horizontal := Vector2(start_point.x - goal_point.x, start_point.z - goal_point.z).length()
		if horizontal < 12.0 or horizontal > 40.0:
			continue
		var path := _find_nav_path(start_idx, candidate)
		if path.is_empty():
			continue
		var length := _path_length_for(path, info)
		if length < 10.0 or length > 75.0:
			continue
		var y_span := _path_y_span_for(path, info)
		var row := {
			"start_index": start_idx, "goal_index": candidate, "path": path,
			"path_length": length, "y_span": y_span,
		}
		if y_span >= 1.2:
			return row
		if best.is_empty():
			best = row
	if not best.is_empty():
		return best
	return _pick_pair_generic(info, seed_value, 8.0, 60.0, 8.0, 90.0)


func _pick_pair_gatehouse(info: Dictionary, level: String, seed_value: int) -> Dictionary:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value * 3266489917 + 31337
	var spawns: Dictionary = info.spawns as Dictionary
	var sites: Array = []
	for site_name in ["siteA", "siteB"]:
		if spawns.has(site_name):
			sites.append(spawns[site_name])
	if level == "L7" and spawns.has("attackerSpawn") and not sites.is_empty():
		var start_idx := _nearest_nav(info, spawns["attackerSpawn"] as Vector3)
		var chosen_site := sites[rng.randi_range(0, sites.size() - 1)] as Vector3
		var goal_idx := _nearest_nav(info, chosen_site)
		var path := _find_nav_path(start_idx, goal_idx)
		if not path.is_empty():
			return {
				"start_index": start_idx, "goal_index": goal_idx, "path": path,
				"path_length": _path_length_for(path, info),
				"y_span": _path_y_span_for(path, info),
			}
	return _pick_pair_generic(info, seed_value, 12.0, 80.0, 12.0, 120.0)


func _pick_pair_classic_full(info: Dictionary, seed_value: int) -> Dictionary:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value * 374761393 + 733
	var graph: Dictionary = info.layout.get("matchSpawns", {}) as Dictionary
	var spawns := graph
	var t_spawns: Array = spawns.get("T", []) if spawns.has("T") else spawns.get("CT", [])
	var objectives: Array = info.objectives as Array
	if t_spawns.is_empty() or objectives.is_empty():
		return _pick_pair_generic(info, seed_value, 10.0, 120.0, 20.0, 300.0)
	var spawn_variant: Variant = t_spawns[rng.randi_range(0, t_spawns.size() - 1)]
	var spawn_point := _array_to_vec3(spawn_variant)
	var objective_variant: Variant = objectives[rng.randi_range(0, objectives.size() - 1)]
	var obj := objective_variant as Dictionary
	var objective_point := Vector3(float(obj.get("x", 0.0)), float(obj.get("y", 0.0)), float(obj.get("z", 0.0)))
	var start_idx := _nearest_nav(info, spawn_point)
	var goal_idx := _nearest_nav(info, objective_point)
	var path := _find_nav_path(start_idx, goal_idx)
	if path.is_empty():
		return _pick_pair_generic(info, seed_value, 10.0, 120.0, 20.0, 300.0)
	# Remember actual nearest-node goal so arrival is checked on the graph goal.
	return {
		"start_index": start_idx, "goal_index": goal_idx, "path": path,
		"path_length": _path_length_for(path, info),
		"y_span": _path_y_span_for(path, info),
	}


func _array_to_vec3(value: Variant) -> Vector3:
	if value is Array and (value as Array).size() >= 3:
		var arr := value as Array
		return Vector3(float(arr[0]), float(arr[1]), float(arr[2]))
	return Vector3.ZERO


func _pick_task(map_id: String, level: String, seed_value: int, nav_mode: String) -> Dictionary:
	var cache_key := "%s|%s|%d" % [map_id, level, seed_value]
	if not _task_cache.has(cache_key):
		var info: Dictionary = _maps[map_id] as Dictionary
		var picked: Dictionary = {}
		if map_id == "gatehouse":
			picked = _pick_pair_gatehouse(info, level, seed_value)
		elif level == "L7":
			picked = _pick_pair_classic_full(info, seed_value)
		else:
			picked = _pick_pair_local(info, seed_value)
		if picked.is_empty():
			picked = _pick_pair_generic(info, seed_value, 5.0, 200.0, 5.0, 400.0)
		if picked.is_empty():
			return {}
		var path: Array[int] = picked.path as Array[int]
		var start_idx := int(picked.start_index)
		var goal_idx := int(picked.goal_index)
		var path_points: Array[Vector3] = []
		for idx in path:
			path_points.append(_point_from_nav(info, int(idx)))
		if path_points.is_empty():
			path_points.append(_point_from_nav(info, goal_idx))
		if _task_cache.size() >= 4096:
			_task_cache.clear()
		_task_cache[cache_key] = {
			"start_point": _point_from_nav(info, start_idx),
			"goal_point": _point_from_nav(info, goal_idx),
			"path_points": path_points,
			"path_indices": path,
			"path_length": float(picked.path_length),
			"y_span": float(picked.get("y_span", _path_y_span_for(path, info))),
			"start_index": start_idx,
			"goal_index": goal_idx,
		}
	var cached: Dictionary = _task_cache[cache_key] as Dictionary
	var waypoints: Array[Vector3] = []
	var target_view: Array[Vector3] = []
	if nav_mode == "direct":
		waypoints.append(cached["goal_point"] as Vector3)
		target_view.append(cached["goal_point"] as Vector3)
	else:
		waypoints = (cached["path_points"] as Array[Vector3]).duplicate()
		target_view = (cached["path_points"] as Array[Vector3]).duplicate()
	return {
		"start_point": cached["start_point"],
		"goal_point": cached["goal_point"],
		"waypoints": waypoints,
		"target_view": target_view,
		"path_indices": cached["path_indices"],
		"path_length": cached["path_length"],
		"y_span": cached["y_span"],
		"start_index": cached["start_index"],
		"goal_index": cached["goal_index"],
	}


func _waypoint_at_fraction(waypoints: Array[Vector3], fraction: float) -> Vector3:
	if waypoints.is_empty():
		return Vector3.ZERO
	if waypoints.size() == 1:
		return waypoints[0]
	var scaled := clampf(fraction, 0.0, 1.0) * float(waypoints.size() - 1)
	var index := int(floor(scaled))
	var next_index := mini(index + 1, waypoints.size() - 1)
	var alpha := scaled - float(index)
	return (waypoints[index] as Vector3).lerp(waypoints[next_index] as Vector3, alpha)


func _route_dir_at_fraction(waypoints: Array[Vector3], fraction: float) -> Vector3:
	var a := _waypoint_at_fraction(waypoints, clampf(fraction, 0.0, 1.0))
	var lo := maxf(0.0, fraction - 0.08)
	var hi := minf(1.0, fraction + 0.08)
	var b := _waypoint_at_fraction(waypoints, hi)
	if hi - lo < 0.02:
		b = _waypoint_at_fraction(waypoints, maxf(0.0, fraction - 0.08))
	var direction := b - a
	direction.y = 0.0
	if direction.length_squared() < 0.01:
		direction = Vector3(1.0, 0.0, 0.0)
	return direction.normalized()


func _place_dynamic_box(index: int, base: Vector3, axis: Vector3, amplitude: float, speed: float, phase: float) -> void:
	if index >= _dynamic_bodies.size():
		return
	var box := _dynamic_bodies[index] as StaticBody3D
	box.collision_layer = 1
	var center := Vector3(base.x, base.y + 0.05, base.z)
	box.position = center
	_dynamic_specs.append({
		"base": center,
		"axis": axis.normalized(),
		"amplitude": amplitude,
		"angular_speed": speed,
		"phase": phase,
	})


func _place_dynamic_companion(index: int, base: Vector3, axis: Vector3, amplitude: float, speed: float, phase: float) -> void:
	if index >= _other_actors.size():
		return
	var companion := _other_actors[index] as CharacterBody3D
	companion.collision_layer = 1
	companion.spawn_position = base
	companion.spawn_yaw = 0.0
	companion.call("reset_actor")
	companion.global_position = base
	companion.velocity = Vector3.ZERO
	companion.set_physics_process(true)
	_companion_specs.append({
		"base": base,
		"axis": axis.normalized(),
		"amplitude": amplitude,
		"angular_speed": speed,
		"phase": phase,
	})


func _configure_dynamic_for_task(
	map_id: String, level: String, task: Dictionary, layout_in: String = "legacy"
) -> void:
	_dynamic_enabled = level == "L6"
	_layout = layout_in.strip_edges().to_lower()
	if _layout.is_empty():
		_layout = "legacy"
	_dynamic_scenario = ""
	_dynamic_specs.clear()
	_companion_specs.clear()
	for body_variant in _dynamic_bodies:
		var body := body_variant as StaticBody3D
		body.collision_layer = 0
		body.position = Vector3(0.0, -100.0, 0.0)
	for companion_variant in _other_actors:
		var companion := companion_variant as CharacterBody3D
		companion.collision_layer = 0
		companion.global_position = Vector3(0.0, -100.0, 0.0)
		companion.velocity = Vector3.ZERO
		companion.set_physics_process(false)
	if not _dynamic_enabled:
		return
	var waypoints: Array[Vector3] = task.waypoints as Array[Vector3]
	var info: Dictionary = _maps[map_id] as Dictionary
	if waypoints.is_empty():
		_dynamic_scenario = "empty"
		return
	var route_dir := _route_dir_at_fraction(waypoints, 0.55)
	var perp := Vector3(-route_dir.z, 0.0, route_dir.x).normalized()
	if _layout == "legacy":
		# Exact R62-F L6 layout (kept for historical reproduction).
		_dynamic_scenario = "legacy"
		var mid_idx := clampi(int(float(waypoints.size()) * 0.45), 0, waypoints.size() - 1)
		var late_idx := clampi(int(float(waypoints.size()) * 0.7), 0, waypoints.size() - 1)
		var mid_point := waypoints[mid_idx]
		var late_point := waypoints[late_idx]
		var legacy_dir := late_point - mid_point
		legacy_dir.y = 0.0
		if legacy_dir.length_squared() < 0.01:
			legacy_dir = Vector3(1.0, 0.0, 0.0)
		legacy_dir = legacy_dir.normalized()
		var legacy_perp := Vector3(-legacy_dir.z, 0.0, legacy_dir.x)
		for index in range(2):
			var base := mid_point if index == 0 else late_point
			_place_dynamic_box(
				index,
				base,
				legacy_perp if index == 0 else Vector3(legacy_dir.z, 0.0, -legacy_dir.x).normalized(),
				1.8 if index == 0 else 1.4,
				1.1 + 0.25 * float(index),
				0.0 if index == 0 else PI * 0.6,
			)
		for index in range(2):
			var idx := clampi(
				int(float(waypoints.size()) * (0.30 if index == 0 else 0.62)),
				0, waypoints.size() - 1
			)
			_place_dynamic_companion(
				index,
				waypoints[idx],
				legacy_dir,
				1.8 if index == 0 else 2.2,
				0.7 + 0.2 * float(index),
				PI * 0.5 * float(index),
			)
		return
	var families := ["corridor_blocker", "waypoint_oscillator", "crossing_pair", "headon_companions"]
	var seed_hash := absi(_seed * 1103515245 + 12345)
	var scenario := _layout
	if scenario == "varied":
		scenario = String(families[seed_hash % families.size()])
	if scenario != "mixed" and not scenario in families:
		scenario = "corridor_blocker"
	_dynamic_scenario = scenario
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_hash + 7919
	var jitter := func(amount: float) -> float:
		return rng.randf_range(-amount, amount)
	match scenario:
		"corridor_blocker":
			var fractions := [0.38, 0.50, 0.62]
			for index in range(3):
				var fraction := clampf(float(fractions[index]) + float(jitter.call(0.04)), 0.25, 0.78)
				var base := _waypoint_at_fraction(waypoints, fraction)
				var local_dir := _route_dir_at_fraction(waypoints, fraction)
				var local_perp := Vector3(-local_dir.z, 0.0, local_dir.x).normalized()
				var axis := local_perp.rotated(Vector3.UP, rng.randf_range(-0.35, 0.35)).normalized()
				_place_dynamic_box(
					index,
					base,
					axis,
					rng.randf_range(1.2, 2.2),
					rng.randf_range(0.7, 1.4),
					float(jitter.call(PI)),
				)
			for index in range(2):
				var fraction := 0.25 if index == 0 else 0.75
				var base := _waypoint_at_fraction(waypoints, fraction)
				var local_dir := _route_dir_at_fraction(waypoints, fraction)
				_place_dynamic_companion(
					index,
					base,
					local_dir,
					rng.randf_range(1.2, 2.2),
					rng.randf_range(0.5, 1.0),
					float(jitter.call(PI)),
				)
		"waypoint_oscillator":
			for index in range(2):
				var fraction := (0.45 if index == 0 else 0.70) + float(jitter.call(0.04))
				var base := _waypoint_at_fraction(waypoints, clampf(fraction, 0.25, 0.80))
				var local_dir := _route_dir_at_fraction(waypoints, fraction)
				var local_perp := Vector3(-local_dir.z, 0.0, local_dir.x).normalized()
				_place_dynamic_box(
					index,
					base,
					local_perp,
					rng.randf_range(1.5, 2.5),
					rng.randf_range(0.8, 1.4),
					float(jitter.call(PI)),
				)
			for index in range(2):
				var fraction := 0.30 if index == 0 else 0.62
				var base := _waypoint_at_fraction(waypoints, fraction)
				var local_dir := _route_dir_at_fraction(waypoints, fraction)
				_place_dynamic_companion(
					index,
					base,
					local_dir,
					rng.randf_range(1.4, 2.4),
					rng.randf_range(0.55, 1.0),
					float(jitter.call(PI)),
				)
		"crossing_pair":
			for index in range(2):
				var fraction := (0.42 if index == 0 else 0.64) + float(jitter.call(0.05))
				var base := _waypoint_at_fraction(waypoints, clampf(fraction, 0.25, 0.80))
				var local_dir := _route_dir_at_fraction(waypoints, fraction)
				var local_perp := Vector3(-local_dir.z, 0.0, local_dir.x).normalized()
				var axis := local_perp.rotated(Vector3.UP, rng.randf_range(-0.4, 0.4)).normalized()
				_place_dynamic_box(
					index,
					base,
					axis,
					rng.randf_range(1.9, 2.9),
					rng.randf_range(0.75, 1.35),
					float(jitter.call(PI)),
				)
			for index in range(2):
				var fraction := 0.32 if index == 0 else 0.56
				var base := _waypoint_at_fraction(waypoints, fraction)
				var local_dir := _route_dir_at_fraction(waypoints, fraction)
				var local_perp := Vector3(-local_dir.z, 0.0, local_dir.x).normalized()
				_place_dynamic_companion(
					index,
					base,
					local_perp.rotated(Vector3.UP, rng.randf_range(-0.5, 0.5)).normalized(),
					rng.randf_range(1.4, 2.4),
					rng.randf_range(0.5, 0.95),
					float(jitter.call(PI)),
				)
		"headon_companions":
			var box_base := _waypoint_at_fraction(waypoints, clampf(0.5 + float(jitter.call(0.04)), 0.3, 0.72))
			var box_dir := _route_dir_at_fraction(waypoints, 0.5)
			_place_dynamic_box(
				0,
				box_base,
				Vector3(-box_dir.z, 0.0, box_dir.x).normalized(),
				rng.randf_range(1.4, 2.2),
				rng.randf_range(0.8, 1.3),
				float(jitter.call(PI)),
			)
			var fractions := [0.22, 0.40, 0.60, 0.78]
			for index in range(4):
				var fraction := clampf(float(fractions[index]) + float(jitter.call(0.03)), 0.16, 0.86)
				var base := _waypoint_at_fraction(waypoints, fraction)
				var local_dir := _route_dir_at_fraction(waypoints, fraction)
				_place_dynamic_companion(
					index,
					base,
					local_dir,
					rng.randf_range(1.4, 2.4),
					rng.randf_range(0.55, 1.05),
					float(jitter.call(PI)),
				)
		_:
			# mixed: 3 oscillating boxes and 3 companions with mixed axes
			for index in range(3):
				var fraction := float([0.34, 0.52, 0.68][index]) + float(jitter.call(0.04))
				var base := _waypoint_at_fraction(waypoints, clampf(fraction, 0.25, 0.80))
				var local_dir := _route_dir_at_fraction(waypoints, fraction)
				var local_perp := Vector3(-local_dir.z, 0.0, local_dir.x).normalized()
				var axis := local_perp if index % 2 == 0 else local_dir
				axis = axis.rotated(Vector3.UP, rng.randf_range(-0.4, 0.4)).normalized()
				_place_dynamic_box(
					index,
					base,
					axis,
					rng.randf_range(1.4, 2.5),
					rng.randf_range(0.7, 1.35),
					float(jitter.call(PI)),
				)
			for index in range(3):
				var fraction := float([0.24, 0.50, 0.76][index]) + float(jitter.call(0.04))
				var base := _waypoint_at_fraction(waypoints, clampf(fraction, 0.16, 0.86))
				var local_dir := _route_dir_at_fraction(waypoints, fraction)
				var local_perp := Vector3(-local_dir.z, 0.0, local_dir.x).normalized()
				var axis := local_dir if index % 2 == 0 else local_perp
				axis = axis.rotated(Vector3.UP, rng.randf_range(-0.4, 0.4)).normalized()
				_place_dynamic_companion(
					index,
					base,
					axis,
					rng.randf_range(1.3, 2.3),
					rng.randf_range(0.55, 1.05),
					float(jitter.call(PI)),
				)
	return


func reset(
	seed_value: int = 0,
	mode: String = "fast",
	level: String = "L5",
	map_id: String = "",
	nav_mode: String = "hybrid",
	layout: String = "legacy",
	rule_mode: String = "legacy",
) -> Dictionary:
	if not _setup_ready:
		await get_tree().process_frame
	_step_setup(seed_value, level, map_id, nav_mode, layout, rule_mode)
	if mode == "reload":
		if actor != null and is_instance_valid(actor):
			actor.queue_free()
			await get_tree().physics_frame
			await get_tree().process_frame
		_spawn_actor()
	await _reset_actor_at_start()
	_sim_time = 0.0
	_env_time = 0.0
	_episode_reward = 0.0
	_waypoints_reached = 0
	var goal := _goal
	var start_pos := _start
	return {
		"observation": observe(),
		"info": {
			"seed": seed_value,
			"mode": mode,
			"level": _level,
			"map_id": _map_id,
			"nav_mode": _nav_mode,
			"layout": _layout,
			"rule_mode": _rule_mode,
			"map_ready": _setup_error.is_empty(),
			"setup_error": _setup_error,
			"dynamic_scenario": _dynamic_scenario,
			"dynamic_boxes": _dynamic_specs.size(),
			"dynamic_companions": _companion_specs.size(),
			"start": _array3(start_pos),
			"goal": _array3(goal),
			"target": _array3(_target),
			"waypoint_index": _waypoint_index,
			"waypoints_total": _waypoints.size(),
			"nav_path_length": snappedf(_nav_path_length, 0.01),
			"path_y_span": snappedf(_path_y_span, 0.01),
			"distance": snappedf(_distance_to_target(), 0.001),
			"distance_to_goal": snappedf(_distance_to_goal(), 0.001),
			"steps": 0,
			"map_load_ms": snappedf(float(_map_load_ms), 0.01),
		},
	}


var _map_load_ms := 0.0


func _clear_dynamic_for_error() -> void:
	_dynamic_enabled = false
	_dynamic_scenario = ""
	_dynamic_specs.clear()
	_companion_specs.clear()
	for body_variant in _dynamic_bodies:
		var body := body_variant as StaticBody3D
		body.collision_layer = 0
		body.position = Vector3(0.0, -100.0, 0.0)
	for companion_variant in _other_actors:
		var companion := companion_variant as CharacterBody3D
		companion.collision_layer = 0
		companion.global_position = Vector3(0.0, -100.0, 0.0)
		companion.velocity = Vector3.ZERO
		companion.set_physics_process(false)


func _clear_task_for_error(error: String) -> void:
	_setup_error = error
	_start = Vector3.ZERO
	_goal = Vector3.ZERO
	_waypoints = []
	_target = Vector3.ZERO
	_waypoint_index = 0
	_nav_path_indices = []
	_nav_path_length = 0.0
	_path_y_span = 0.0
	_steps = 0
	_path_length = 0.0
	_action_counts = {}
	_collision_frames = 0
	_blocked_steps = 0
	_last_action = 0
	_last_rule_action = 0
	_clear_dynamic_for_error()


func _step_setup(
	seed_value: int,
	level_in: String,
	map_in: String,
	nav_mode_in: String,
	layout_in: String = "legacy",
	rule_mode_in: String = "legacy",
) -> void:
	_seed = seed_value
	_setup_error = ""
	var lvl := level_in.strip_edges().to_upper()
	if not LEVELS.has(lvl):
		lvl = "L5"
	_level = lvl
	var map_id := map_in.strip_edges()
	if map_id.is_empty():
		map_id = String(LEVEL_DEFAULT_MAP.get(lvl, "mirage-classic-local"))
	_map_id = map_id
	_nav_mode = nav_mode_in if nav_mode_in in ["hybrid", "direct", "rule"] else "hybrid"
	_rule_mode = rule_mode_in if rule_mode_in in ["legacy", "improved"] else "legacy"
	_layout = layout_in.strip_edges().to_lower()
	if _layout.is_empty():
		_layout = "legacy"
	if not MAPS.has(map_id):
		_clear_task_for_error("unknown_map:" + map_id)
		return
	var load_began := Time.get_ticks_usec()
	var info := _load_map(map_id)
	_map_load_ms = float(Time.get_ticks_usec() - load_began) / 1000.0
	if info.is_empty() or not bool(info.get("ready", false)):
		var setup_error := String(info.get("setup_error", ""))
		_clear_task_for_error(setup_error if not setup_error.is_empty() else "missing_map_data:" + map_id)
		return
	_set_map_active(map_id)
	var task := _pick_task(map_id, _level, seed_value, _nav_mode)
	_rng.seed = seed_value
	if task.is_empty():
		_clear_task_for_error("no_task:" + map_id + ":" + _level)
		return
	_start = task.start_point as Vector3
	_goal = task.goal_point as Vector3
	_waypoints = task.waypoints as Array[Vector3]
	_waypoint_index = 0
	if _nav_mode != "direct" and _waypoints.size() > 1:
		# Start at the nearest forward waypoint; skip the start node itself.
		while (
			_waypoint_index < _waypoints.size() - 1
			and _start.distance_to(_waypoints[_waypoint_index]) <= WAYPOINT_RADIUS
		):
			_waypoint_index += 1
	_target = _waypoints[_waypoint_index] if _waypoint_index < _waypoints.size() else _goal
	_nav_path_indices = task.path_indices as Array[int]
	_nav_path_length = float(task.path_length)
	_path_y_span = float(task.y_span)
	_steps = 0
	_path_length = 0.0
	_action_counts = {}
	_collision_frames = 0
	_blocked_steps = 0
	_last_action = 0
	_last_rule_action = 0
	_configure_dynamic_for_task(map_id, _level, {
		"waypoints": _waypoints, "goal_point": _goal, "start_point": _start,
	}, layout_in)
	_rule_stuck_steps = 0
	_rule_side_sign = 1
	_rule_side_hold = 0
	_rule_last_pos = _start
	_rule_maneuver = "direct"


func _await_physics_done() -> void:
	_frame_notifier.armed = true
	await _frame_notifier.physics_done


func set_idle_frozen(frozen: bool) -> void:
	var mode := Node.PROCESS_MODE_DISABLED if frozen else Node.PROCESS_MODE_INHERIT
	if actor != null and is_instance_valid(actor):
		actor.process_mode = mode
	for companion_variant in _other_actors:
		var companion := companion_variant as CharacterBody3D
		if companion != null and is_instance_valid(companion):
			companion.process_mode = mode


func _reset_actor_at_start() -> void:
	actor.set("spawn_position", _start)
	actor.set("spawn_yaw", 0.0)
	actor.call("reset_actor")
	actor.velocity = Vector3.ZERO
	await _await_physics_done()
	await _await_physics_done()
	actor.velocity = Vector3.ZERO
	actor.global_position = _start
	_last_position = actor.global_position
	_rule_last_pos = _start
	_rule_stuck_steps = 0
	_rule_side_hold = 0
	_rule_maneuver = "direct"


func _failed_step_result(action: int) -> Dictionary:
	_steps += 1
	var position := actor.global_position if actor != null and is_instance_valid(actor) else Vector3.ZERO
	return {
		"observation": observe(),
		"reward": 0.0,
		"terminated": false,
		"truncated": true,
		"info": {
			"steps": _steps,
			"level": _level,
			"map_id": _map_id,
			"nav_mode": _nav_mode,
			"layout": _layout,
			"rule_mode": _rule_mode,
			"map_ready": false,
			"setup_error": _setup_error,
			"success": false,
			"distance": 0.0,
			"distance_to_goal": 0.0,
			"progress": 0.0,
			"blocked": false,
			"collision": false,
			"horizontal_move": 0.0,
			"path_length": 0.0,
			"episode_reward": 0.0,
			"action": 0,
			"rule_action": 0 if action < 0 else int(action),
			"rule_maneuver": "error",
			"waypoint_index": 0,
			"waypoints_total": 0,
			"waypoints_reached": 0,
			"target": _array3(_target),
			"goal": _array3(_goal),
			"sim_time": 0.0,
			"position": _array3(position),
		},
	}


func step(action: int = 0, frames: int = DEFAULT_STEP_FRAMES) -> Dictionary:
	if not _setup_ready:
		await get_tree().process_frame
	if not _setup_error.is_empty():
		return _failed_step_result(int(action))
	var action_used := int(action)
	var effective := action_used
	if action_used < 0:
		effective = _rule_action_for_mode(_target)
		_last_rule_action = effective
	_last_action = effective
	var course := _action_direction_speed(effective)
	var before := _distance_to_target()
	var moving := effective > 0
	var frame_dt := 1.0 / 60.0
	for _frame in range(maxi(1, frames)):
		_apply_command(course["direction"] as Vector3, float(course["speed"]))
		if _dynamic_enabled:
			_update_dynamic_frame(frame_dt)
		await _await_physics_done()
		_sim_time += frame_dt
		_env_time += frame_dt
		if actor.is_on_wall() or actor.get_slide_collision_count() > 0:
			_collision_frames += 1
	var position := actor.global_position
	var horizontal_move := Vector2(position.x - _last_position.x, position.z - _last_position.z).length()
	_path_length += horizontal_move
	_last_position = position
	var after := _distance_to_target()
	var progress := before - after
	var blocked := moving and horizontal_move < 0.1
	if blocked:
		_blocked_steps += 1
	# Waypoint advancement (hybrid/rule) or direct goal arrival.
	var waypoint_bonus := 0.0
	if _nav_mode == "direct":
		if _distance_to_goal() <= _reach_radius:
			waypoint_bonus += REWARD_WAYPOINT_BONUS
			_waypoints_reached += 1
	else:
		while _waypoint_index < _waypoints.size():
			var wp := _waypoints[_waypoint_index]
			var is_last := _waypoint_index == _waypoints.size() - 1
			if _horizontal_distance_3d(position, wp) <= (REACH_RADIUS if is_last else WAYPOINT_RADIUS):
				_waypoints_reached += 1
				waypoint_bonus += REWARD_WAYPOINT_BONUS
				if is_last:
					break
				_waypoint_index += 1
			else:
				break
		_target = _waypoints[_waypoint_index] if _waypoint_index < _waypoints.size() else _goal
	var success := false
	if _nav_mode == "direct":
		success = _distance_to_goal() <= _reach_radius
	else:
		var last_wp := _waypoints[_waypoints.size() - 1] if not _waypoints.is_empty() else _goal
		success = _distance_to_goal() <= _reach_radius and _waypoint_index >= _waypoints.size() - 1 and _horizontal_distance_3d(position, last_wp) <= _reach_radius
	var collision := _collision_frames > 0
	var reward := progress * REWARD_PROGRESS_SCALE - REWARD_STEP_PENALTY + waypoint_bonus
	if collision or blocked:
		reward -= REWARD_BLOCKED_PENALTY
	_steps += 1
	_episode_reward += reward
	_collision_frames = 0
	_action_counts[str(effective)] = int(_action_counts.get(str(effective), 0)) + 1
	var truncated := (not success) and _steps >= MAX_EPISODE_STEPS
	return {
		"observation": observe(),
		"reward": snappedf(reward, 0.0001),
		"terminated": success,
		"truncated": truncated,
		"info": {
			"steps": _steps,
			"level": _level,
			"map_id": _map_id,
			"nav_mode": _nav_mode,
			"layout": _layout,
			"rule_mode": _rule_mode,
			"rule_maneuver": _rule_maneuver,
			"dynamic_scenario": _dynamic_scenario,
			"success": success,
			"distance": snappedf(_distance_to_target(), 0.001),
			"distance_to_goal": snappedf(_distance_to_goal(), 0.001),
			"progress": snappedf(progress, 0.001),
			"blocked": blocked,
			"collision": collision,
			"horizontal_move": snappedf(horizontal_move, 0.001),
			"path_length": snappedf(_path_length, 0.001),
			"episode_reward": snappedf(_episode_reward, 0.001),
			"action": effective,
			"rule_action": _last_rule_action if action_used < 0 else effective,
			"waypoint_index": _waypoint_index,
			"waypoints_total": _waypoints.size(),
			"waypoints_reached": _waypoints_reached,
			"target": _array3(_target),
			"goal": _array3(_goal),
			"sim_time": snappedf(_sim_time, 0.001),
			"position": _array3(position),
		},
	}


func _update_dynamic_frame(dt: float) -> void:
	for index in range(mini(_dynamic_bodies.size(), _dynamic_specs.size())):
		var spec: Dictionary = _dynamic_specs[index] as Dictionary
		var body := _dynamic_bodies[index] as StaticBody3D
		var base: Vector3 = spec.base as Vector3
		var axis: Vector3 = spec.axis as Vector3
		var offset := sin(_env_time * float(spec.angular_speed) + float(spec.phase)) * float(spec.amplitude)
		body.position = base + axis * offset
	for index in range(mini(_other_actors.size(), _companion_specs.size())):
		var spec: Dictionary = _companion_specs[index] as Dictionary
		var companion := _other_actors[index] as CharacterBody3D
		if not is_instance_valid(companion):
			continue
		var base: Vector3 = spec.base as Vector3
		var axis: Vector3 = spec.axis as Vector3
		var offset := sin(_env_time * float(spec.angular_speed) + float(spec.phase)) * float(spec.amplitude)
		var target_pos := base + axis * offset
		var delta := target_pos - companion.global_position
		delta.y = 0.0
		if delta.length() > 0.05:
			companion.call(
				"apply_ai_navigation", delta.normalized(), 2.4,
				companion.global_position.y, dt
			)
		else:
			companion.call("apply_ai_navigation", Vector3.ZERO, 0.0, companion.global_position.y, dt)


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


func _rule_action(target: Vector3) -> int:
	var desired := target - actor.global_position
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


func _rule_sector_for_direction(direction: Vector3) -> int:
	var angle := atan2(direction.x, direction.z)
	if angle < 0.0:
		angle += TAU
	return int(floor(angle / (TAU / float(DIRECTION_BINS)) + 0.5)) % DIRECTION_BINS


func _rule_direction_clear(direction: Vector3, distance: float) -> bool:
	return not bool(actor.call("ai_motion_blocked", direction * distance))


func _rule_action_for_mode(target: Vector3) -> int:
	if _rule_mode == "improved":
		return _improved_rule_action(target)
	_rule_maneuver = "legacy"
	return _rule_action(target)


func _improved_rule_action(target: Vector3) -> int:
	# R62-G P1 deterministic improved local recovery: all-direction clearance
	# check on the 16-bin action lattice, persistent side preference to avoid
	# left/right oscillation, slow sidestep/detour, and wait when fully boxed.
	var position := actor.global_position
	var desired := target - position
	desired.y = 0.0
	if desired.length_squared() < 0.001:
		_rule_maneuver = "arrived"
		return 0
	var desired_dir := desired.normalized()
	var moved := Vector2(position.x - _rule_last_pos.x, position.z - _rule_last_pos.z).length()
	_rule_last_pos = position
	if moved < 0.10:
		_rule_stuck_steps = mini(_rule_stuck_steps + 1, 99)
	else:
		_rule_stuck_steps = maxi(0, _rule_stuck_steps - 1)
	if _rule_side_hold > 0:
		_rule_side_hold -= 1
	var direct_clear := (
		_rule_direction_clear(desired_dir, 0.55)
		and _rule_direction_clear(desired_dir, 0.95)
	)
	if direct_clear and _rule_stuck_steps < 2:
		_rule_maneuver = "direct"
		return 1 + _rule_sector_for_direction(desired_dir) * 2 + 1
	var best_score := -INF
	var best_dir := Vector3.ZERO
	var best_side := 0
	for clearance in [0.55, 0.30]:
		best_score = -INF
		for sector in range(DIRECTION_BINS):
			var theta := TAU * float(sector) / float(DIRECTION_BINS)
			var dir := Vector3(sin(theta), 0.0, cos(theta))
			if not _rule_direction_clear(dir, float(clearance)):
				continue
			var forward := dir.dot(desired_dir)
			var cross_y := desired_dir.x * dir.z - desired_dir.z * dir.x
			var side := 1 if cross_y > 0.05 else (-1 if cross_y < -0.05 else 0)
			var score := forward
			if _rule_direction_clear(dir, 0.95):
				score += 0.25
			if _rule_stuck_steps >= 1:
				if forward < -0.1:
					score -= 0.85
				if side != 0 and side == _rule_side_sign:
					score += 0.50
				if absf(forward) <= 0.55:
					score += 0.25
				if _rule_side_hold > 0 and side != 0 and side == _rule_side_sign:
					score += 0.20
			else:
				if side != 0 and side == _rule_side_sign and _rule_side_hold > 0:
					score += 0.35
				if forward <= 0.0:
					score -= 0.45
			if side != 0 and _rule_side_sign == 0:
				# Choose a consistent initial side when otherwise tied.
				score += 0.02 if side > 0 else 0.01
			if score > best_score:
				best_score = score
				best_dir = dir
				best_side = side
		if best_score > -INF:
			break
	if best_score <= -INF or best_dir.length_squared() < 0.001:
		_rule_maneuver = "wait"
		return 0
	if best_side != 0 and _rule_stuck_steps >= 1:
		if _rule_side_hold <= 0 or _rule_side_sign == 0:
			_rule_side_sign = best_side
		_rule_side_hold = maxi(_rule_side_hold, 5)
	var sector := _rule_sector_for_direction(best_dir)
	var forward_best := best_dir.dot(desired_dir)
	if sector == _rule_sector_for_direction(desired_dir) and direct_clear and _rule_stuck_steps < 2:
		_rule_maneuver = "direct"
		return 1 + sector * 2 + 1
	if best_side != 0:
		_rule_maneuver = "sidestep_right" if best_side > 0 else "sidestep_left"
	elif forward_best < -0.2:
		_rule_maneuver = "backtrack"
	else:
		_rule_maneuver = "detour"
	# Slow tier for recovery maneuvers; direct steering stays full speed.
	return 1 + sector * 2


func _distance_to_target() -> float:
	if _nav_mode == "direct" or _waypoints.is_empty():
		return _distance_to_goal()
	return _horizontal_distance_3d(actor.global_position, _target)


func _distance_to_goal() -> float:
	return _horizontal_distance_3d(actor.global_position, _goal)


func _horizontal_distance_3d(a: Vector3, b: Vector3) -> float:
	# 3D distance keeps multi-floor paths honest (same x/z on another level is
	# not treated as arrival).
	return a.distance_to(b)


func observe() -> Dictionary:
	var position := actor.global_position
	var probes := _sample_probe_distances(position)
	var semantics := _semantics_from_probes(probes)
	var objective := _target
	return {
		"map_id": _map_id,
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
			"objective_role": "navigate_waypoint" if _nav_mode != "direct" else "move_to_goal",
			"objective_target": _array3(objective),
			"bomb_carrier": false,
			"decision_action": "objective",
			"decision_intent": "objective",
			"executed_action": "objective",
			"utility_decisions": true,
			"team_order_active": true,
			"team_order_role": "navigate_waypoint" if _nav_mode != "direct" else "move_to_goal",
			"team_order_site": "A",
			"team_order_target": _array3(objective),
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


func _array3(value: Vector3) -> Array:
	return [snappedf(value.x, 0.001), snappedf(value.y, 0.001), snappedf(value.z, 0.001)]


func snapshot() -> Dictionary:
	return {
		"level": _level,
		"map_id": _map_id,
		"nav_mode": _nav_mode,
		"setup_error": _setup_error,
		"map_ready": _setup_error.is_empty(),
		"steps": _steps,
		"distance": snappedf(_distance_to_target(), 0.001),
		"distance_to_goal": snappedf(_distance_to_goal(), 0.001),
		"goal": _array3(_goal),
		"target": _array3(_target),
		"waypoint_index": _waypoint_index,
		"waypoints_total": _waypoints.size(),
		"position": _array3(actor.global_position) if actor != null else [0.0, 0.0, 0.0],
		"sim_time": _sim_time,
		"last_action": _last_action,
		"path_length": _path_length,
		"blocked_steps": _blocked_steps,
		"collision_frames": _collision_frames,
	}
