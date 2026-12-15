class_name BotMapSemantics
extends RefCounted
## Lightweight spatial semantics derived from the existing navigation graph and
## short probes against the world geometry. It never replaces navigation and
## keeps no hand-authored labels: a cell is classified on first use and cached.
##
## The cache stores static world semantics only: the key includes the floor
## bucket (X/Y/Z), every dynamic character is excluded from the probes, and
## bots share one cache per World3D. Personal transition state stays per bot.

const AiProfile = preload("res://scripts/ai/AiProfile.gd")
const PROBE_RANGE := 3.0
const PROBE_DIRECTIONS := 8
const CACHE_CELL := 1.5
const FLOOR_CELL := 2.0
const MAX_CACHE := 2048

static var _shared_cache: Dictionary = {}

var model: BotNavigationModel
var actor: CharacterBody3D
var probe_count := 0
var _last_class: Dictionary = {}


static func clear_shared_cache() -> void:
	_shared_cache.clear()


func configure(navigation: BotNavigationModel, owner_actor: CharacterBody3D) -> void:
	model = navigation
	actor = owner_actor
	_last_class.clear()


func reset() -> void:
	_last_class.clear()


## Classify the space around a position:
##   space_class: corridor / room / open
##   openness: 0..1 from eight horizontal probe distances
##   width: narrowest opposite-pair width (meters)
##   nav_degree: number of navigation links at the nearest node
##   junction: nav_degree >= 3
##   look_yaw: yaw of the most open probe direction
##   cover_near: a linked navigation edge offers cover
##   transitioned: space_class changed since the previous sample
func sample(position: Vector3) -> Dictionary:
	var profile_began := Time.get_ticks_usec() if AiProfile.enabled else 0
	var result := _sample_impl(position)
	if AiProfile.enabled:
		AiProfile.count("semantics.samples")
		AiProfile.add_usec("semantics.sample_usec", Time.get_ticks_usec() - profile_began)
	return result


func _sample_impl(position: Vector3) -> Dictionary:
	if actor == null:
		return {
			"space_class": "room",
			"openness": 0.5,
			"width": PROBE_RANGE * 2.0,
			"nav_degree": 0,
			"junction": false,
			"look_yaw": 0.0,
			"cover_near": false,
			"transitioned": false,
		}
	var world := actor.get_world_3d() if actor.is_inside_tree() else null
	var world_id := world.get_instance_id() if world != null else 0
	var key := Vector3i(
		roundi(position.x / CACHE_CELL),
		roundi(position.y / FLOOR_CELL),
		roundi(position.z / CACHE_CELL)
	)
	var world_cache: Dictionary = _shared_cache.get(world_id, {}) as Dictionary
	if world_cache.has(key):
		if AiProfile.enabled:
			AiProfile.count("semantics.cache_hits")
		var cached: Dictionary = (world_cache[key] as Dictionary).duplicate(true)
		cached["transitioned"] = _track_transition(String(cached.get("space_class", "room")))
		return cached
	if AiProfile.enabled:
		AiProfile.count("semantics.cache_misses")
	var exclude := _dynamic_exclude()
	var distances: Array[float] = []
	for index in range(PROBE_DIRECTIONS):
		var angle := TAU * float(index) / float(PROBE_DIRECTIONS)
		var direction := Vector3(cos(angle), 0.0, sin(angle))
		distances.append(_probe_distance(position, direction, exclude))
	var total := 0.0
	var widest_dir := 0
	var max_distance := 0.0
	for index in range(PROBE_DIRECTIONS):
		total += distances[index]
		if distances[index] > max_distance:
			max_distance = distances[index]
			widest_dir = index
	var narrowest := PROBE_RANGE * 2.0
	for index in range(4):
		narrowest = minf(narrowest, distances[index] + distances[index + 4])
	var openness := clampf(total / (PROBE_RANGE * float(PROBE_DIRECTIONS)), 0.0, 1.0)
	var space_class := "room"
	if narrowest <= 2.4:
		space_class = "corridor"
	elif narrowest >= 4.5 and openness >= 0.85:
		space_class = "open"
	var degree := 0
	var cover_near := false
	if model != null and not model.points.is_empty():
		var node := model.nearest_index(position)
		if node >= 0:
			for link_variant in model.links_at(node):
				var link := link_variant as Dictionary
				var neighbor := int(link.get("to", -1))
				if neighbor < 0 or neighbor >= model.points.size():
					continue
				degree += 1
				if float(link.get("cover", 0.0)) > 0.0:
					cover_near = true
	var angle_dir := TAU * float(widest_dir) / float(PROBE_DIRECTIONS)
	var look_dir := Vector3(cos(angle_dir), 0.0, sin(angle_dir))
	var data := {
		"space_class": space_class,
		"openness": openness,
		"width": narrowest,
		"nav_degree": degree,
		"junction": degree >= 3,
		"look_yaw": atan2(-look_dir.x, -look_dir.z),
		"cover_near": cover_near,
		"transitioned": false,
	}
	var changed := _track_transition(space_class)
	if world_cache.size() >= MAX_CACHE:
		world_cache.clear()
	world_cache[key] = data.duplicate(true)
	_shared_cache[world_id] = world_cache
	var result := data.duplicate(true)
	result["transitioned"] = changed
	return result


## Preferred shoulder-check amplitude for the current space: narrower spaces
## keep more forward vision, open spaces and junctions sweep wider.
func sweep_amplitude(space: Dictionary) -> float:
	match String(space.get("space_class", "room")):
		"corridor":
			return 0.42
		"open":
			return 0.85
		_:
			return 0.62 if bool(space.get("junction", false)) else 0.70


func _track_transition(space_class: String) -> bool:
	var previous := String(_last_class.get("value", ""))
	_last_class["value"] = space_class
	return not previous.is_empty() and previous != space_class


## Characters are dynamic: they must never be cached as walls or corridors.
func _dynamic_exclude() -> Array[RID]:
	var exclude: Array[RID] = []
	if actor == null or not actor.is_inside_tree():
		return exclude
	if not exclude.has(actor.get_rid()):
		exclude.append(actor.get_rid())
	for group in ["combat_actors", "local_player"]:
		for node in actor.get_tree().get_nodes_in_group(group):
			if node is CollisionObject3D:
				var rid := (node as CollisionObject3D).get_rid()
				if not exclude.has(rid):
					exclude.append(rid)
	return exclude


func _probe_distance(origin: Vector3, direction: Vector3, exclude: Array[RID]) -> float:
	probe_count += 1
	if AiProfile.enabled:
		AiProfile.count("semantics.probes")
	if actor == null or not actor.is_inside_tree():
		return PROBE_RANGE
	var world := actor.get_world_3d()
	if world == null:
		return PROBE_RANGE
	var from := origin + Vector3.UP * 0.9
	var query := PhysicsRayQueryParameters3D.create(
		from, from + direction * PROBE_RANGE, 1, exclude
	)
	query.collide_with_areas = false
	var hit := world.direct_space_state.intersect_ray(query)
	if hit.is_empty():
		return PROBE_RANGE
	return minf(PROBE_RANGE, from.distance_to(hit.get("position", from)))
