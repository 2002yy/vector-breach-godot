class_name BotCombatExecutor
extends RefCounted
## Execution state for one bot's weapons: inventory, magazine, equip and burst
## clocks, plus the two firing routines.
##
## The brain decides when to engage, which weapon it wants, when to reload and
## when to save. This class only performs those actions. It never touches the
## strategic objective, team order or navigation destination, so a combat
## execution can never silently rewrite a plan.

const Catalog = preload("res://scripts/combat/WeaponCatalog.gd")
const MeleeRules = preload("res://scripts/combat/MeleeRules.gd")
const AiProfile = preload("res://scripts/ai/AiProfile.gd")

const RECOIL_COMPENSATION_PATTERN := [
	0.0, 0.004, 0.009, 0.015, 0.022, 0.03, 0.038, 0.046, 0.052, 0.056,
	0.058, 0.058, 0.057, 0.055, 0.052, 0.049, 0.046, 0.043, 0.041, 0.04,
]

var current_weapon_id := "rifle"
var ammo_in_mag := 0
var weapon_ammo: Dictionary = {}
var weapon_reserve: Dictionary = {}
var weapon_owned: Dictionary = {}
var equip_seconds := 0.0
var reload_seconds := 0.0
var shot_cooldown := 0.0
var burst_pause := 0.0
var shots_in_burst := 0
var burst_size := 3
var next_burst_pause := 0.45
var shot_count := 0
var recoil_compensated_shots := 0


## Clear per-round timers without touching the inventory.
func reset_runtime() -> void:
	shot_cooldown = 0.0
	burst_pause = 0.0
	shots_in_burst = 0
	reload_seconds = 0.0
	equip_seconds = 0.0
	burst_size = 3
	recoil_compensated_shots = 0


func reset_inventory(
	profiles: Dictionary, primary: String, secondary: String, has_knife: bool
) -> void:
	weapon_ammo.clear()
	weapon_reserve.clear()
	weapon_owned.clear()
	for weapon_id in profiles:
		var profile: Dictionary = profiles[weapon_id]
		var magazine := int(profile.get("magazine", 30))
		weapon_ammo[weapon_id] = magazine if magazine >= 0 else -1
		weapon_reserve[weapon_id] = int(profile.get("reserve", 0))
		weapon_owned[weapon_id] = (
			weapon_id in [primary, secondary] or (weapon_id == "knife" and has_knife)
		)
	current_weapon_id = (
		primary if is_owned(primary) else (secondary if is_owned(secondary) else "knife")
	)
	ammo_in_mag = int(weapon_ammo.get(current_weapon_id, 0))
	equip_seconds = 0.0


func tick(delta: float) -> void:
	shot_cooldown = maxf(0.0, shot_cooldown - delta)
	burst_pause = maxf(0.0, burst_pause - delta)


func is_owned(weapon_id: String) -> bool:
	return bool(weapon_owned.get(weapon_id, false))


func has_ammo(weapon_id: String) -> bool:
	if not is_owned(weapon_id):
		return false
	return int(weapon_ammo.get(weapon_id, 0)) > 0 or weapon_id == "knife"


func has_supply(weapon_id: String) -> bool:
	return has_ammo(weapon_id) or (
		is_owned(weapon_id) and int(weapon_reserve.get(weapon_id, 0)) > 0
	)


func current_profile(profiles: Dictionary) -> Dictionary:
	return profiles.get(current_weapon_id, profiles.get("rifle", {}))


## Apply a weapon change. The brain decides the target weapon; this only
## performs the switch and its equip lock.
func switch_to(weapon_id: String, equip: float) -> bool:
	if not is_owned(weapon_id) or weapon_id == current_weapon_id:
		return false
	current_weapon_id = weapon_id
	ammo_in_mag = int(weapon_ammo.get(weapon_id, 0))
	shots_in_burst = 0
	burst_pause = maxf(burst_pause, 0.12)
	equip_seconds = equip
	return true


func start_reload(reload: float) -> void:
	reload_seconds = reload


## Returns true when the reload just finished and the magazine was refilled.
func tick_reload(delta: float, profile: Dictionary, fallback_magazine: int = 30) -> bool:
	reload_seconds = maxf(0.0, reload_seconds - delta)
	if reload_seconds > 0.0:
		return false
	var magazine := int(profile.get("magazine", fallback_magazine))
	var reserve := int(weapon_reserve.get(current_weapon_id, 0))
	var loaded := mini(magazine - ammo_in_mag, reserve)
	ammo_in_mag += maxi(0, loaded)
	weapon_reserve[current_weapon_id] = maxi(0, reserve - loaded)
	weapon_ammo[current_weapon_id] = ammo_in_mag
	return true


## Fire one shot (or one knife swing) and return the event the brain emits.
## The brain owns perception-side danger recording, so this stays a pure
## execution step over the actor's world state.
func fire(
	actor: CharacterBody3D,
	target_point: Vector3,
	profile: Dictionary,
	max_range: float,
	recoil_compensation: float,
	rng: RandomNumberGenerator,
	default_damage: int,
	weapon_name: String,
	weapon_slot: int
) -> Dictionary:
	if current_weapon_id == "knife":
		return _fire_melee(actor, target_point, profile, weapon_name, weapon_slot)
	ammo_in_mag = maxi(0, ammo_in_mag - 1)
	weapon_ammo[current_weapon_id] = ammo_in_mag
	shot_count += 1
	shots_in_burst += 1
	shot_cooldown = float(profile.get("fire_interval", 0.095))
	var origin := actor.call("get_eye_position") as Vector3
	var direction := (target_point - origin).normalized()
	var right := direction.cross(Vector3.UP).normalized()
	var up := right.cross(direction).normalized()
	if recoil_compensation > 0.0 and shots_in_burst > 1:
		var pattern_index := mini(shots_in_burst - 1, RECOIL_COMPENSATION_PATTERN.size() - 1)
		var compensation_drop: float = (
			float(RECOIL_COMPENSATION_PATTERN[pattern_index]) * (recoil_compensation / 0.006)
		)
		direction = (direction + Vector3.DOWN * compensation_drop).normalized()
		recoil_compensated_shots += 1
	var error_scale := 0.0045 + float(shots_in_burst - 1) * 0.0025
	direction = (
		direction
		+ right * rng.randf_range(-error_scale, error_scale)
		+ up * rng.randf_range(-error_scale, error_scale)
	).normalized()
	var shot := _resolve_weapon_rays(
		actor, origin, direction, max_range, profile, default_damage
	)
	shot.merge(
		{
			"weapon_slot": weapon_slot,
			"weapon_name": weapon_name,
			"shooter_name": String(actor.get("display_name")),
			"shooter_team": String(actor.get("team")),
		}
	)
	_end_burst_if_done()
	return {"origin": origin, "shot": shot, "record_danger": true}


func _fire_melee(
	actor: CharacterBody3D,
	target_point: Vector3,
	profile: Dictionary,
	weapon_name: String,
	weapon_slot: int
) -> Dictionary:
	shot_count += 1
	shots_in_burst += 1
	shot_cooldown = float(profile.get("fire_interval", 0.42))
	var origin := actor.call("get_eye_position") as Vector3
	var direction := (target_point - origin).normalized()
	var query := PhysicsRayQueryParameters3D.create(
		origin, origin + direction * float(profile.get("max_range", 2.4)), 1
	)
	query.exclude = [actor.get_rid()]
	if AiProfile.enabled:
		AiProfile.count("combat.rays")
	var hit := actor.get_world_3d().direct_space_state.intersect_ray(query)
	var damage_result: Dictionary = {}
	if not hit.is_empty():
		var collider: Variant = hit.get("collider", null)
		if collider != null and collider.has_method("apply_hitscan_damage"):
			var collider_team := ""
			if collider is Node and (collider as Node).is_in_group("combat_actors"):
				collider_team = String((collider as Node).get("team"))
			elif collider is Node and (collider as Node).is_in_group("local_player"):
				collider_team = GameState.player_team
			if (
				collider_team.is_empty()
				or collider_team != String(actor.get("team"))
				or CombatEvents.friendly_fire
			):
				damage_result = CombatEvents.apply_damage(
					collider,
					"apply_hitscan_damage",
					[
						MeleeRules.damage(int(profile.get("damage", 55)), actor, collider),
						hit.get("position", Vector3.ZERO),
						1.0,
						false,
						String(actor.get("team")),
						origin
					],
					CombatEvents.actor_source(actor, "knife", "melee")
				)
	_end_burst_if_done()
	return {
		"origin": origin,
		"shot": {
			"hit": bool(damage_result.get("hit", false)),
			"position": hit.get("position", origin + direction * 2.4),
			"damage_result": damage_result,
			"weapon_slot": weapon_slot,
			"weapon_name": weapon_name,
			"shooter_name": String(actor.get("display_name")),
			"shooter_team": String(actor.get("team")),
		},
		"record_danger": false,
	}


func _end_burst_if_done() -> void:
	if shots_in_burst >= burst_size:
		shots_in_burst = 0
		burst_pause = next_burst_pause


func _resolve_weapon_rays(
	actor: CharacterBody3D,
	origin: Vector3,
	direction: Vector3,
	max_range: float,
	profile: Dictionary,
	default_damage: int
) -> Dictionary:
	var count := int(profile.get("pellets", 1))
	var events := {}
	var point := origin + direction * max_range
	for pellet in range(count):
		var ray := Catalog.pellet_direction(
			direction, pellet, count, float(profile.get("pellet_spread", 0.0))
		)
		var query := PhysicsRayQueryParameters3D.create(origin, origin + ray * max_range, 1)
		query.exclude = [actor.get_rid()]
		if AiProfile.enabled:
			AiProfile.count("combat.rays")
		var hit := actor.get_world_3d().direct_space_state.intersect_ray(query)
		if hit.is_empty():
			continue
		point = hit.position
		var collider: Node = hit.get("collider") as Node
		if collider == null or not collider.has_method("apply_hitscan_damage"):
			continue
		var team := (
			GameState.player_team
			if collider.is_in_group("local_player")
			else String(collider.get("team"))
		)
		if team == String(actor.get("team")) and not CombatEvents.friendly_fire:
			continue
		var falloff := pow(
			float(profile.get("range_modifier", 1.0)), origin.distance_to(point) / 10.0
		)
		var damage: Dictionary = CombatEvents.apply_damage(
			collider,
			"apply_hitscan_damage",
			[
				maxi(1, roundi(float(profile.get("damage", default_damage)) * falloff)),
				point,
				float(profile.get("armor_penetration", 0.77)),
				false,
				String(actor.get("team")),
				origin
			],
			CombatEvents.actor_source(actor, current_weapon_id)
		)
		if not bool(damage.get("hit", false)):
			continue
		var key := collider.get_instance_id()
		if events.has(key):
			events[key].damage += int(damage.get("damage", 0))
			events[key].killed = bool(events[key].killed) or bool(damage.killed)
		else:
			events[key] = damage
	return {
		"hit": not events.is_empty(),
		"position": point,
		"damage_events": events.values(),
		"damage_result": events.values()[0] if not events.is_empty() else {}
	}
