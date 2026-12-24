extends RefCounted
## R61-B/C unified AI profile: difficulty x personality x independent weapon
## preference. Pure and deterministic; it never changes health, damage,
## movement physics or legal perception (view distance/FOV/LOS).
##
## `normal` + neutral personality reproduces the current base parameters
## exactly. Explicit record fields (e.g. aiReactionTime) still override the
## profile so existing tests/probes keep their exact controls.

const Catalog = preload("res://scripts/combat/WeaponCatalog.gd")

const DIFFICULTY_ORDER := ["easy", "normal", "hard"]
const PERSONALITIES := ["assault", "cautious", "cooperative"]
const OBSERVATION_MODES := ["off", "auto", "calm", "balanced", "vigilant"]
const OBSERVATION_STYLES := ["calm", "balanced", "vigilant"]
const NEUTRAL := 0.5

## Normal equals the pre-R61 base values. Easy/hard only touch reaction,
## aiming speed, compensation and combat posture -- never information legality,
## health, damage or movement speed.
const DIFFICULTY_PARAMS := {
	"easy": {
		"reaction_time": 0.55,
		"aim_acquisition_time": 0.48,
		"aim_tracking_time": 0.24,
		"recoil_compensation": 0.0,
		"crouch_during_combat_chance": 0.20,
		"dodge_interval": 2.3,
	},
	"normal": {
		"reaction_time": 0.34,
		"aim_acquisition_time": 0.30,
		"aim_tracking_time": 0.16,
		"recoil_compensation": 0.006,
		"crouch_during_combat_chance": 0.34,
		"dodge_interval": 1.8,
	},
	"hard": {
		"reaction_time": 0.22,
		"aim_acquisition_time": 0.20,
		"aim_tracking_time": 0.12,
		"recoil_compensation": 0.012,
		"crouch_during_combat_chance": 0.44,
		"dodge_interval": 1.5,
	},
}

const BASE_DERIVED := {
	"self_defense_range_meters": 20.0,
	"retreat_health_ratio": 0.35,
	"hold_angle_seconds": 1.25,
}

## Continuous behaviour bands per personality archetype:
## {aggression, patience, teamwork} in 0..1. Individual values are sampled
## deterministically inside the band from (seed, actor key), independent of
## difficulty.
const PERSONALITY_BANDS := {
	"assault": {
		"aggression": [0.72, 0.94],
		"patience": [0.12, 0.32],
		"teamwork": [0.22, 0.44],
	},
	"cautious": {
		"aggression": [0.12, 0.34],
		"patience": [0.68, 0.92],
		"teamwork": [0.30, 0.55],
	},
	"cooperative": {
		"aggression": [0.38, 0.60],
		"patience": [0.42, 0.66],
		"teamwork": [0.75, 0.95],
	},
}


static func normalize_difficulty(value: Variant) -> String:
	var text := String(value).to_lower()
	return text if text in DIFFICULTY_ORDER else "normal"


static func normalize_personality(value: Variant) -> String:
	var text := String(value).to_lower()
	return text if text in PERSONALITIES else ""


static func normalize_observation_mode(value: Variant) -> String:
	var text := String(value).strip_edges().to_lower()
	if text == "classic" or text.is_empty():
		return "off"
	return text if text in OBSERVATION_MODES else "off"


## Observation style is derived from the existing personality when the mode is
## "auto" (cautious -> calm, assault -> vigilant, cooperative/neutral ->
## balanced), so users do not need to duplicate personality configuration.
static func resolve_observation_style(
	personality: String, observation_mode: Variant
) -> String:
	var mode := normalize_observation_mode(observation_mode)
	if mode == "off":
		return "classic"
	if mode in OBSERVATION_STYLES:
		return mode
	match personality:
		"cautious":
			return "calm"
		"assault":
			return "vigilant"
		_:
			return "balanced"


static func normalize_weapon_preference(value: Variant) -> Array[String]:
	var out: Array[String] = []
	var items: Array = []
	if value is Array:
		items = value as Array
	elif value is String:
		items = (value as String).split(",", false)
	for item in items:
		var weapon := String(item).strip_edges().to_lower()
		if weapon in Catalog.PRIMARY and not out.has(weapon):
			out.append(weapon)
	return out


static func build(
	difficulty: Variant = "normal",
	personality_mode: Variant = "off",
	fixed_personality: Variant = "assault",
	seed_value: int = 0,
	actor_key: String = "",
	weapon_preference: Variant = [],
	observation_mode: Variant = "off"
) -> Dictionary:
	var resolved_difficulty := normalize_difficulty(difficulty)
	var mode := String(personality_mode).to_lower()
	if mode not in ["off", "fixed", "mixed"]:
		var direct := normalize_personality(mode)
		if not direct.is_empty():
			fixed_personality = direct
			mode = "fixed"
		else:
			mode = "off"
	var resolved_personality := "neutral"
	if mode == "fixed":
		resolved_personality = normalize_personality(fixed_personality)
		if resolved_personality.is_empty():
			resolved_personality = "neutral"
			mode = "off"
	elif mode == "mixed":
		resolved_personality = _mixed_personality(seed_value, actor_key)
	var aggression := NEUTRAL
	var patience := NEUTRAL
	var teamwork := NEUTRAL
	if resolved_personality in PERSONALITIES:
		var bands: Dictionary = PERSONALITY_BANDS[resolved_personality] as Dictionary
		var rng := _rng_for(seed_value, actor_key)
		aggression = snappedf(rng.randf_range(
			float(bands["aggression"][0]), float(bands["aggression"][1])
		), 0.01)
		patience = snappedf(rng.randf_range(
			float(bands["patience"][0]), float(bands["patience"][1])
		), 0.01)
		teamwork = snappedf(rng.randf_range(
			float(bands["teamwork"][0]), float(bands["teamwork"][1])
		), 0.01)
	var resolved_observation_mode := normalize_observation_mode(observation_mode)
	var base: Dictionary = DIFFICULTY_PARAMS[resolved_difficulty] as Dictionary
	var params := {
		"reaction_time": float(base["reaction_time"]),
		"aim_acquisition_time": float(base["aim_acquisition_time"]),
		"aim_tracking_time": float(base["aim_tracking_time"]),
		"recoil_compensation": float(base["recoil_compensation"]),
		"crouch_during_combat_chance": float(base["crouch_during_combat_chance"]),
		"dodge_interval": float(base["dodge_interval"]),
		"self_defense_range_meters": clampf(
			float(BASE_DERIVED["self_defense_range_meters"]) * (0.7 + 0.6 * aggression),
			8.0,
			45.0
		),
		"retreat_health_ratio": clampf(
			float(BASE_DERIVED["retreat_health_ratio"])
			- 0.20 * (aggression - NEUTRAL)
			- 0.10 * (patience - NEUTRAL),
			0.1,
			0.9
		),
		"hold_angle_seconds": clampf(
			float(BASE_DERIVED["hold_angle_seconds"]) + 1.0 * (patience - NEUTRAL),
			0.2,
			5.0
		),
	}
	return {
		"difficulty": resolved_difficulty,
		"personality": resolved_personality,
		"personality_mode": mode,
		"aggression": aggression,
		"patience": patience,
		"teamwork": teamwork,
		"weapon_preference": normalize_weapon_preference(weapon_preference),
		"observation_mode": resolved_observation_mode,
		"observation_style": resolve_observation_style(
			resolved_personality, resolved_observation_mode
		),
		"params": params,
		"seed": seed_value,
		"actor_key": actor_key,
	}


static func _mixed_personality(seed_value: int, actor_key: String) -> String:
	var index := posmod(
		_text_hash("%d|%s|personality" % [seed_value, actor_key]), PERSONALITIES.size()
	)
	return String(PERSONALITIES[index])


static func _rng_for(seed_value: int, actor_key: String) -> RandomNumberGenerator:
	var rng := RandomNumberGenerator.new()
	rng.seed = int(
		posmod(_text_hash("%d|%s" % [seed_value, actor_key]), 2147483647)
	) + 1
	return rng


static func _text_hash(text: String) -> int:
	var value := 2166136261
	for index in range(text.length()):
		value = ((value ^ text.unicode_at(index)) * 16777619) % 2147483647
	return value
