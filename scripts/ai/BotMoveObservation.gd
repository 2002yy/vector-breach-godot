extends RefCounted
class_name BotMoveObservation
## Read-only legal observation builder for R62-B movement datasets and probes.
##
## `build_legal()` only reads the bot's own state, same-team actors, the
## BotPerception legal-intelligence memory (visible target / last-known /
## hearing / damage / reports), static map semantics and its own task context.
## `build_oracle()` is deliberately separate and MUST only be used for leakage
## audit; training/feature extraction never reads it.

const AMMO_REFERENCE_RESERVE := 120.0


static func _arr3(value: Vector3) -> Array:
	return [snappedf(value.x, 0.001), snappedf(value.y, 0.001), snappedf(value.z, 0.001)]


static func _optional_point(value: Vector3) -> Variant:
	return _arr3(value) if value.is_finite() else null


static func _player_team() -> String:
	var loop := Engine.get_main_loop()
	if loop is SceneTree:
		var game := (loop as SceneTree).root.get_node_or_null("GameState")
		if game != null:
			return String(game.get("player_team"))
	return "T"


static func _node_team(node: Node) -> String:
	if node.is_in_group("local_player"):
		return _player_team()
	return String(node.get("team"))


static func _is_dead(node: Node) -> bool:
	return bool(node.get("is_dead")) if node != null else true


static func build_legal(brain: Node, actor: CharacterBody3D, level_id: String) -> Dictionary:
	var own_position := actor.global_position
	var self_data := {
		"team": String(actor.get("team")),
		"alive": not _is_dead(actor),
		"position": _arr3(own_position),
		"velocity": _arr3(actor.velocity),
		"yaw": snappedf(float(actor.rotation.y), 0.001),
		"health": int(actor.get("current_health")),
		"max_health": int(actor.get("max_health")),
		"crouching": bool(actor.get("ai_crouching")),
		"walking": bool(actor.get("ai_walking")),
		"weapon_id": String(brain.get("_current_weapon_id")),
		"ammo_ratio": 0.0,
		"reserve_ratio": 0.0,
		"bomb_carrier": bool(brain.get("bomb_carrier")),
		"defuse_kit": bool(brain.get("has_defuse_kit")),
	}
	var magazine := int(brain.get("magazine_size"))
	var ammo := int(brain.get("ammo_in_mag"))
	if magazine > 0:
		self_data["ammo_ratio"] = snappedf(clampf(float(ammo) / float(magazine), 0.0, 1.0), 0.001)
	else:
		self_data["ammo_ratio"] = 1.0
	var reserves: Dictionary = brain.get("_weapon_reserve") as Dictionary
	var reserve := int(reserves.get(String(self_data["weapon_id"]), 0))
	self_data["reserve_ratio"] = snappedf(clampf(float(reserve) / AMMO_REFERENCE_RESERVE, 0.0, 1.0), 0.001)
	# Same-team actors are legal team information; enemies never appear here.
	var my_team := String(self_data["team"])
	var teammates: Array = []
	for group in ["combat_actors", "local_player"]:
		for node_variant in actor.get_tree().get_nodes_in_group(group):
			if not node_variant is Node3D:
				continue
			var node := node_variant as Node3D
			if node == actor or _is_dead(node) or _node_team(node) != my_team:
				continue
			var velocity := Vector3.ZERO
			if node is CharacterBody3D:
				velocity = (node as CharacterBody3D).velocity
			teammates.append({
				"name": String(node.name),
				"position": _arr3(node.global_position),
				"velocity": _arr3(velocity),
				"yaw": snappedf(float(node.rotation.y), 0.001),
				"alive": true,
				"distance": snappedf(own_position.distance_to(node.global_position), 0.001),
			})
	teammates.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return float(a.get("distance", 0.0)) < float(b.get("distance", 0.0))
	)
	for mate_variant in teammates:
		(mate_variant as Dictionary).erase("distance")
	# Legal perception memory only.
	var perception_data := {}
	var perception: Variant = brain.get("_perception")
	var target: Variant = brain.get("_target")
	if perception != null:
		var visible := bool(perception.get("visible"))
		var target_valid := (
			target != null and is_instance_valid(target) and not _is_dead(target as Node)
		)
		visible = visible and target_valid
		var target_distance: Variant = null
		var enemy_position: Variant = null
		if visible:
			enemy_position = _arr3((target as Node3D).global_position)
			var raw_distance := float(perception.get("target_distance"))
			target_distance = snappedf(raw_distance, 0.001) if is_finite(raw_distance) else null
		var last_known: Vector3 = perception.get("last_known_position") as Vector3
		var heard_seconds := float(perception.get("heard_seconds"))
		var damage_seconds := float(perception.get("damage_seconds"))
		var hearing_memory := float(brain.get("hearing_memory_seconds"))
		var damage_memory := float(brain.get("damage_memory_seconds"))
		var has_last_known := (
			visible or heard_seconds < hearing_memory or damage_seconds < damage_memory
			or last_known.distance_to(own_position) > 0.5
		)
		var danger_events: Array = []
		for event_variant in (perception.get("danger_events") as Array):
			var event := event_variant as Dictionary
			danger_events.append({
				"position": _arr3(event.get("position", Vector3.ZERO) as Vector3),
				"intensity": snappedf(float(event.get("intensity", 0.0)), 0.001),
				"radius": snappedf(float(event.get("radius", 0.0)), 0.001),
				"remaining": snappedf(float(event.get("remaining", 0.0)), 0.001),
			})
		var reports: Array = []
		for report_variant in (perception.get("teammate_reports") as Array):
			var report := report_variant as Dictionary
			reports.append({
				"position": _arr3(report.get("position", Vector3.ZERO) as Vector3),
				"remaining": snappedf(float(report.get("remaining", 0.0)), 0.001),
			})
		perception_data = {
			"visible": visible,
			"enemy_visible_position": enemy_position,
			"target_distance": target_distance,
			"visible_seconds": snappedf(float(perception.get("visible_seconds")), 0.001),
			"lost_sight_seconds": snappedf(float(perception.get("lost_sight_seconds")), 0.001),
			"has_last_known": has_last_known,
			"last_known_position": _arr3(last_known) if has_last_known else null,
			"heard_seconds": snappedf(heard_seconds, 0.001),
			"damage_seconds": snappedf(damage_seconds, 0.001),
			"damage_position": (
				_arr3(perception.get("damage_position") as Vector3)
				if damage_seconds < damage_memory else null
			),
			"danger_events": danger_events,
			"teammate_reports": reports,
		}
	var semantics_data := {
		"space_class": "room", "openness": 0.0, "width": 0.0, "nav_degree": 0,
		"junction": false, "look_yaw": 0.0, "cover_near": false, "transitioned": false,
	}
	var semantics: Variant = brain.get("_map_semantics")
	if semantics != null and semantics.has_method("sample"):
		var sample: Dictionary = semantics.call("sample", own_position) as Dictionary
		semantics_data = {
			"space_class": String(sample.get("space_class", "room")),
			"openness": snappedf(float(sample.get("openness", 0.0)), 0.001),
			"width": snappedf(float(sample.get("width", 0.0)), 0.001),
			"nav_degree": int(sample.get("nav_degree", 0)),
			"junction": bool(sample.get("junction", false)),
			"look_yaw": snappedf(float(sample.get("look_yaw", 0.0)), 0.001),
			"cover_near": bool(sample.get("cover_near", false)),
			"transitioned": bool(sample.get("transitioned", false)),
		}
	var objective_target: Variant = _optional_point(brain.get("objective_target") as Vector3)
	var team_order_target: Variant = _optional_point(brain.get("team_order_target") as Vector3)
	var task_data := {
		"state": String(brain.get("_executed_state")),
		"objective_role": String(brain.get("objective_role")),
		"objective_target": objective_target,
		"bomb_carrier": bool(brain.get("bomb_carrier")),
		"decision_action": String(brain.get("_decision_action")),
		"decision_intent": String(brain.get("_decision_intent")),
		"executed_action": String(brain.get("_executed_action")),
		"utility_decisions": bool(brain.get("utility_decisions")),
		"team_order_active": bool(brain.get("team_order_active")),
		"team_order_role": String(brain.get("team_order_role")),
		"team_order_site": String(brain.get("team_order_site")),
		"team_order_target": team_order_target,
		"team_order_version": int(brain.get("team_order_version")),
	}
	return {
		"map_id": level_id,
		"self": self_data,
		"teammates": teammates,
		"perception": perception_data,
		"map_semantics": semantics_data,
		"task": task_data,
	}


static func build_oracle(actor: CharacterBody3D) -> Dictionary:
	# Audit-only omniscient snapshot; never passed to feature extraction.
	var actors: Array = []
	for group in ["combat_actors", "local_player"]:
		for node_variant in actor.get_tree().get_nodes_in_group(group):
			if not node_variant is Node3D:
				continue
			var node := node_variant as Node3D
			if _is_dead(node):
				continue
			actors.append({
				"name": String(node.name),
				"team": _node_team(node),
				"alive": true,
				"position": _arr3(node.global_position),
			})
	return {"actors": actors}


static func count_hidden_enemies(brain: Node, actor: CharacterBody3D) -> Dictionary:
	var my_team := String(actor.get("team"))
	var perception: Variant = brain.get("_perception")
	var target: Variant = brain.get("_target")
	var visible := (
		perception != null and bool(perception.get("visible"))
		and target != null and is_instance_valid(target) and not _is_dead(target as Node)
	)
	var alive_enemies := 0
	for group in ["combat_actors", "local_player"]:
		for node_variant in actor.get_tree().get_nodes_in_group(group):
			if not node_variant is Node3D:
				continue
			var node := node_variant as Node3D
			if node == actor or _is_dead(node) or _node_team(node) == my_team:
				continue
			alive_enemies += 1
	return {
		"visible_enemy": visible,
		"alive_enemy_count": alive_enemies,
		"hidden_enemy_count": maxi(0, alive_enemies - (1 if visible else 0)),
	}
