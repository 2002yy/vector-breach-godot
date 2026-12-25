extends RefCounted
## Perception and legal-intel memory for one bot.
##
## Owns the visible-target scan and the read-only snapshot the decision,
## navigation and combat layers consume. Nothing else in the brain should query
## enemies or keep a second copy of these memories.

const AiProfile = preload("res://scripts/ai/AiProfile.gd")
const SIGHT_CLEARANCE := 0.75

var actor: CharacterBody3D
var target: CharacterBody3D
var visible := false
var target_distance := INF
var acquired_target_id := 0
var spot_emitted_target := 0
var visible_seconds := 0.0
var lost_sight_seconds := 999.0
var last_known_position := Vector3.ZERO
var heard_seconds := 999.0
var damage_seconds := 999.0
var damage_count := 0
var damage_position := Vector3.ZERO
## True only when the latest damage came from a legal enemy source that
## refreshed `last_known_position`; source-less/environment or friendly damage
## must not turn stale memory into a fresh attention point.
var damage_source_legal := false
var danger_events: Array[Dictionary] = []
var teammate_reports: Array[Dictionary] = []
## Lifetime of a danger event; the brain syncs its tunable before ticking.
var danger_memory_seconds := 5.0


func configure(owner_actor: CharacterBody3D) -> void:
	actor = owner_actor
	reset()


func reset() -> void:
	target = null
	visible = false
	target_distance = INF
	acquired_target_id = 0
	spot_emitted_target = 0
	visible_seconds = 0.0
	lost_sight_seconds = 999.0
	last_known_position = actor.global_position if actor != null else Vector3.ZERO
	heard_seconds = 999.0
	damage_seconds = 999.0
	damage_count = 0
	damage_position = Vector3.ZERO
	damage_source_legal = false
	danger_events.clear()
	teammate_reports.clear()


func tick(delta: float) -> void:
	heard_seconds += delta
	damage_seconds += delta
	lost_sight_seconds += delta
	var retained_danger: Array[Dictionary] = []
	for event_variant in danger_events:
		var event := event_variant.duplicate(true)
		event["remaining"] = float(event.get("remaining", 0.0)) - delta
		if float(event.get("remaining", 0.0)) > 0.0:
			retained_danger.append(event)
	danger_events = retained_danger
	var retained_reports: Array[Dictionary] = []
	for report_variant in teammate_reports:
		var report := report_variant.duplicate(true)
		report["remaining"] = float(report.get("remaining", 0.0)) - delta
		if float(report.get("remaining", 0.0)) > 0.0:
			retained_reports.append(report)
	teammate_reports = retained_reports


func tick_reports(delta: float) -> void:
	var retained: Array[Dictionary] = []
	for report_variant in teammate_reports:
		var report := report_variant.duplicate(true)
		report["remaining"] = float(report.get("remaining", 0.0)) - delta
		if float(report.get("remaining", 0.0)) > 0.0:
			retained.append(report)
	teammate_reports = retained


func scan(config: Dictionary) -> CharacterBody3D:
	var profile_began := Time.get_ticks_usec() if AiProfile.enabled else 0
	var result := _scan_impl(config)
	if AiProfile.enabled:
		AiProfile.count("perception.scans")
		AiProfile.add_usec("perception.scan_usec", Time.get_ticks_usec() - profile_began)
	return result


func _scan_impl(config: Dictionary) -> CharacterBody3D:
	if actor == null or not bool(config.get("combat_enabled", true)):
		target = null
		visible = false
		target_distance = INF
		return null
	var next := _find_target(config)
	var next_id := next.get_instance_id() if next != null else 0
	if next_id != acquired_target_id:
		visible_seconds = 0.0
		acquired_target_id = next_id
	visible = next != null and _can_see(next, config)
	target = next
	# Live distance belongs to the current target only. Without a target the old
	# value must not linger as if it were still observable intel.
	target_distance = INF
	if next != null:
		target_distance = actor.global_position.distance_to(next.global_position)
	if visible:
		lost_sight_seconds = 0.0
		last_known_position = next.global_position
	return next


func hear(world_position: Vector3, audible_radius: float, source_team: String, own_team: String) -> bool:
	if actor == null or source_team == own_team:
		return false
	if actor.global_position.distance_to(world_position) > audible_radius:
		return false
	last_known_position = world_position
	heard_seconds = 0.0
	record_danger(world_position, 0.55, 9.0, danger_memory_seconds)
	return true


func note_damage(hit_position: Vector3, source_team: String, source_position: Vector3, own_team: String) -> bool:
	if actor == null:
		return false
	damage_count += 1
	damage_seconds = 0.0
	damage_position = hit_position
	damage_source_legal = false
	if source_team.is_empty() or source_team == own_team:
		return false
	last_known_position = source_position if source_position.is_finite() else hit_position
	heard_seconds = 0.0
	damage_source_legal = true
	record_danger(last_known_position, 0.9, 9.0, danger_memory_seconds)
	return true


func report(world_position: Vector3, enemy_team: String, own_team: String) -> bool:
	if actor == null or enemy_team.is_empty() or enemy_team == own_team:
		return false
	teammate_reports.append({"position": world_position, "remaining": 4.5})
	if teammate_reports.size() > 6:
		teammate_reports.pop_front()
	return true


func record_danger(
	world_position: Vector3,
	intensity: float,
	radius: float = 9.0,
	memory_seconds: float = 5.0
) -> void:
	if actor == null:
		return
	danger_events.append(
		{
			"position": world_position,
			"intensity": clampf(intensity, 0.0, 1.0),
			"radius": radius,
			"remaining": memory_seconds,
		}
	)
	if danger_events.size() > 8:
		danger_events.pop_front()


func nearest_report() -> Vector3:
	var best_position := last_known_position
	var best_distance := INF
	for report_variant in teammate_reports:
		var report_data := report_variant as Dictionary
		var report_position := report_data.get("position", Vector3.ZERO) as Vector3
		var distance := actor.global_position.distance_squared_to(report_position)
		if distance < best_distance:
			best_distance = distance
			best_position = report_position
	return best_position


func snapshot() -> Dictionary:
	# Only a currently visible enemy counts as live legal intel. A tracked but
	# unseen body must not leak its identity or exact distance to consumers.
	var live_target := visible and target != null and is_instance_valid(target)
	return {
		"visible": visible,
		"target_id": acquired_target_id if live_target else 0,
		"target_distance": target_distance if live_target else INF,
		"visible_seconds": visible_seconds,
		"lost_sight_seconds": lost_sight_seconds,
		"last_known_position": last_known_position,
		"heard_seconds": heard_seconds,
		"damage_seconds": damage_seconds,
		"damage_count": damage_count,
		"damage_position": damage_position,
		"danger_events": danger_events.size(),
		"teammate_reports": teammate_reports.size(),
	}


func _find_target(config: Dictionary) -> CharacterBody3D:
	var my_team := String(config.get("own_team", ""))
	var best_target: CharacterBody3D = null
	var best_distance := INF
	var visible_target: CharacterBody3D = null
	var visible_distance := INF
	var candidate := actor.get_tree().get_first_node_in_group("local_player")
	if (
		candidate is CharacterBody3D
		and not bool(candidate.get("is_dead"))
		and my_team != String(config.get("player_team", ""))
	):
		best_target = candidate as CharacterBody3D
		best_distance = actor.global_position.distance_squared_to(candidate.global_position)
		if _can_see(best_target, config):
			visible_target = best_target
			visible_distance = best_distance
	for candidate_variant in actor.get_tree().get_nodes_in_group("combat_actors"):
		if not candidate_variant is CharacterBody3D:
			continue
		var combatant := candidate_variant as CharacterBody3D
		if combatant == actor or bool(combatant.get("is_dead")):
			continue
		if String(combatant.get("team")) == my_team:
			continue
		if AiProfile.enabled:
			AiProfile.count("perception.candidates")
		var distance := actor.global_position.distance_squared_to(combatant.global_position)
		if distance < visible_distance and _can_see(combatant, config):
			visible_target = combatant
			visible_distance = distance
		if distance < best_distance:
			best_target = combatant
			best_distance = distance
	return visible_target if visible_target != null else best_target


func _can_see(candidate: CharacterBody3D, config: Dictionary) -> bool:
	if AiProfile.enabled:
		AiProfile.count("perception.sight_checks")
	if float(actor.call("get_flash_intensity")) > 0.05:
		return false
	var eye := actor.call("get_eye_position") as Vector3
	var target_point := candidate.global_position + Vector3.UP * 0.18
	var delta := target_point - eye
	if delta.length() > float(config.get("view_distance", 34.0)):
		return false
	if delta.length_squared() <= 0.001:
		return false
	var forward := -actor.global_transform.basis.z
	var half_fov := float(config.get("field_of_view_degrees", 110.0)) * 0.5
	if forward.dot(delta.normalized()) < cos(deg_to_rad(half_fov)):
		return false
	if _blocked_by_smoke(eye, target_point):
		return false
	# Cast slightly through the target. Godot can omit a body when the ray ends
	# inside its collision shape, which made close-range visibility unreliable.
	var query := PhysicsRayQueryParameters3D.create(
		eye, target_point + delta.normalized() * SIGHT_CLEARANCE, 1
	)
	query.exclude = [actor.get_rid()]
	if AiProfile.enabled:
		AiProfile.count("perception.rays")
	var hit := actor.get_world_3d().direct_space_state.intersect_ray(query)
	return not hit.is_empty() and hit.get("collider", null) == candidate


func _blocked_by_smoke(from: Vector3, to: Vector3) -> bool:
	var segment := to - from
	var length_squared := segment.length_squared()
	if length_squared <= 0.001:
		return false
	var smoke_nodes := actor.get_tree().get_nodes_in_group("smoke_volumes")
	if AiProfile.enabled:
		AiProfile.count("perception.smoke_checks", smoke_nodes.size())
	for smoke in smoke_nodes:
		if smoke is Node3D:
			var t := clampf(
				((smoke as Node3D).global_position - from).dot(segment) / length_squared, 0.0, 1.0
			)
			if (from + segment * t).distance_to((smoke as Node3D).global_position) <= 3.1:
				return true
	return false
