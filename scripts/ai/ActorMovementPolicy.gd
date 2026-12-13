extends RefCounted
## Share weapon/stance/tag/water limits without replacing navigation steering.

const Rules = preload("res://scripts/player/ClassicMovementRules.gd")
const PlayerDefinition = preload("res://scripts/player/PlayerController.gd")
static var _cached_defaults: Dictionary = {}


static func current_defaults() -> Dictionary:
	# `Script.get_property_default_value()` returns null for exported properties in
	# an exported build (the editor keeps that metadata, the shipped `.gdc` does
	# not). Reading it there made every AI navigation tick fail with "Nil to
	# float". Instantiate the script instead: exported defaults are applied on
	# instantiation in both editor and shipped builds, and the sample is freed
	# immediately. Values stay derived from PlayerController, never a copy.
	if _cached_defaults.is_empty():
		var definition: Script = PlayerDefinition
		var sample = definition.new()
		_cached_defaults = {
			"run": float(sample.run_speed),
			"walk": float(sample.quiet_walk_speed),
			"crouch": float(sample.crouch_speed),
			"water_shallow": float(sample.shallow_water_speed_multiplier),
			"water_deep": float(sample.deep_water_speed_multiplier),
		}
		sample.free()
	return _cached_defaults.duplicate()


static func water_multiplier(depth: float, in_water: bool) -> float:
	if not in_water:
		return 1.0
	var defaults := current_defaults()
	return float(defaults.water_deep if depth >= 1.2 else defaults.water_shallow)


static func navigation_limit(scheme: String, state: Dictionary, navigation_cap: float) -> float:
	var before_actor := state.duplicate()
	before_actor.tagging = 1.0
	before_actor.water = 1.0
	var defaults := current_defaults()
	var weapon_pose_limit: float = Rules.speed_limit(scheme, before_actor, defaults)
	if weapon_pose_limit <= 0.0:
		return 0.0
	var actor_limit: float = Rules.speed_limit(scheme, state, defaults)
	# Tag/water apply after the navigation cap too, so precise/slow routes cannot
	# bypass damage slowdown. Their factors come from the shared rules, not a copy.
	return minf(maxf(navigation_cap, 0.0), weapon_pose_limit) * actor_limit / weapon_pose_limit
