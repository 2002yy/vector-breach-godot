extends Node

signal settings_changed(snapshot: Dictionary)

const Appearance = preload("res://scripts/characters/CharacterAppearance.gd")
var ct_appearance := "ct-st6"
var t_appearance := "t-phoenix"

const SETTINGS_PATH := "user://settings.cfg"

var mouse_sensitivity_multiplier: float = 1.0
var master_volume: float = 0.8
var crosshair_gap: float = 7.0
var crosshair_size: float = 6.0
var dynamic_crosshair: bool = true
var radar_range: float = 24.0
var radar_rotates: bool = true
var friendly_fire: bool = false
## R61-D player AI configuration. "classic" keeps the original fixed AI
## switches off; new modes opt into TeamBrain and/or BotDecision explicitly.
const AI_MODES := ["classic", "team_brain", "bot_decision", "full"]
const BOT_DIFFICULTIES := ["easy", "normal", "hard"]
const BOT_PERSONALITY_MODES := ["off", "fixed", "mixed"]
const BOT_PERSONALITIES := ["assault", "cautious", "cooperative"]
const BOT_OBSERVATION_MODES := ["off", "auto", "calm", "balanced", "vigilant"]
var ai_mode: String = "classic"
var bot_difficulty: String = "normal"
var bot_personality_mode: String = "off"
var bot_personality: String = "assault"
var bot_observation_mode: String = "off"

func _ready() -> void:
	load_settings()
	apply_audio_volume()
	apply_bot_settings_to_game_state()

func apply_bot_settings_to_game_state() -> void:
	GameState.team_brain_enabled = ai_mode in ["team_brain", "full"]
	GameState.team_brain_t_enabled = ai_mode in ["team_brain", "full"]
	GameState.team_brain_ct_enabled = ai_mode in ["team_brain", "full"]
	GameState.bot_decision_enabled = ai_mode in ["bot_decision", "full"]
	GameState.bot_difficulty = bot_difficulty
	GameState.bot_personality_mode = bot_personality_mode
	GameState.bot_personality = bot_personality
	GameState.bot_observation_mode = bot_observation_mode

func get_snapshot() -> Dictionary:
	return {
		"mouse_sensitivity_multiplier": mouse_sensitivity_multiplier,
		"master_volume": master_volume,
		"crosshair_gap": crosshair_gap,
		"crosshair_size": crosshair_size,
		"dynamic_crosshair": dynamic_crosshair,
		"radar_range": radar_range,
		"radar_rotates": radar_rotates,
		"friendly_fire": friendly_fire,
		"ct_appearance": ct_appearance,
		"t_appearance": t_appearance,
		"ai_mode": ai_mode,
		"bot_difficulty": bot_difficulty,
		"bot_personality_mode": bot_personality_mode,
		"bot_personality": bot_personality,
		"bot_observation_mode": bot_observation_mode,
	}

func apply_snapshot(snapshot: Dictionary, persist: bool = true) -> void:
	mouse_sensitivity_multiplier = clampf(float(snapshot.get("mouse_sensitivity_multiplier", mouse_sensitivity_multiplier)), 0.35, 3.0)
	master_volume = clampf(float(snapshot.get("master_volume", master_volume)), 0.0, 1.0)
	crosshair_gap = clampf(float(snapshot.get("crosshair_gap", crosshair_gap)), 2.0, 16.0)
	crosshair_size = clampf(float(snapshot.get("crosshair_size", crosshair_size)), 2.0, 14.0)
	dynamic_crosshair = bool(snapshot.get("dynamic_crosshair", dynamic_crosshair))
	radar_range = clampf(float(snapshot.get("radar_range", radar_range)), 16.0, 40.0)
	radar_rotates = bool(snapshot.get("radar_rotates", radar_rotates))
	friendly_fire = bool(snapshot.get("friendly_fire", friendly_fire))
	ct_appearance = Appearance.sanitize(String(snapshot.get("ct_appearance", ct_appearance)), "CT")
	t_appearance = Appearance.sanitize(String(snapshot.get("t_appearance", t_appearance)), "T")
	if snapshot.has("ai_mode"):
		var requested_ai := String(snapshot.get("ai_mode", ai_mode))
		ai_mode = requested_ai if requested_ai in AI_MODES else "classic"
	if snapshot.has("bot_difficulty"):
		var requested_difficulty := String(snapshot.get("bot_difficulty", bot_difficulty))
		bot_difficulty = requested_difficulty if requested_difficulty in BOT_DIFFICULTIES else "normal"
	if snapshot.has("bot_personality_mode"):
		var requested_mode := String(snapshot.get("bot_personality_mode", bot_personality_mode))
		bot_personality_mode = requested_mode if requested_mode in BOT_PERSONALITY_MODES else "off"
	if snapshot.has("bot_personality"):
		var requested_personality := String(snapshot.get("bot_personality", bot_personality))
		bot_personality = requested_personality if requested_personality in BOT_PERSONALITIES else "assault"
	if snapshot.has("bot_observation_mode"):
		var requested_observation := String(snapshot.get("bot_observation_mode", bot_observation_mode))
		bot_observation_mode = requested_observation if requested_observation in BOT_OBSERVATION_MODES else "off"
	apply_audio_volume()
	if persist:
		save_settings()
	settings_changed.emit(get_snapshot())

func apply_audio_volume() -> void:
	var bus_index := AudioServer.get_bus_index("Master")
	if bus_index >= 0:
		AudioServer.set_bus_volume_db(bus_index, linear_to_db(maxf(master_volume, 0.0001)))
		AudioServer.set_bus_mute(bus_index, master_volume <= 0.001)

func load_settings(path: String = SETTINGS_PATH) -> void:
	var config := ConfigFile.new()
	if config.load(path) != OK:
		return
	apply_snapshot({
		"mouse_sensitivity_multiplier": config.get_value("controls", "mouse_sensitivity_multiplier", mouse_sensitivity_multiplier),
		"master_volume": config.get_value("audio", "master_volume", master_volume),
		"crosshair_gap": config.get_value("crosshair", "gap", crosshair_gap),
		"crosshair_size": config.get_value("crosshair", "size", crosshair_size),
		"dynamic_crosshair": config.get_value("crosshair", "dynamic", dynamic_crosshair),
		"radar_range": config.get_value("radar", "range", radar_range),
		"radar_rotates": config.get_value("radar", "rotates", radar_rotates),
		"friendly_fire": config.get_value("match", "friendly_fire", friendly_fire),
		"ct_appearance": config.get_value("appearance", "CT", ct_appearance),
		"t_appearance": config.get_value("appearance", "T", t_appearance),
		"ai_mode": config.get_value("ai", "mode", ai_mode),
		"bot_difficulty": config.get_value("ai", "difficulty", bot_difficulty),
		"bot_personality_mode": config.get_value("ai", "personality_mode", bot_personality_mode),
		"bot_personality": config.get_value("ai", "personality", bot_personality),
		"bot_observation_mode": config.get_value("ai", "observation_mode", bot_observation_mode),
	}, false)

func save_settings(path: String = SETTINGS_PATH) -> void:
	var config := ConfigFile.new()
	config.set_value("controls", "mouse_sensitivity_multiplier", mouse_sensitivity_multiplier)
	config.set_value("audio", "master_volume", master_volume)
	config.set_value("crosshair", "gap", crosshair_gap)
	config.set_value("crosshair", "size", crosshair_size)
	config.set_value("crosshair", "dynamic", dynamic_crosshair)
	config.set_value("radar", "range", radar_range)
	config.set_value("radar", "rotates", radar_rotates)
	config.set_value("match", "friendly_fire", friendly_fire)
	config.set_value("appearance", "CT", ct_appearance)
	config.set_value("appearance", "T", t_appearance)
	config.set_value("ai", "mode", ai_mode)
	config.set_value("ai", "difficulty", bot_difficulty)
	config.set_value("ai", "personality_mode", bot_personality_mode)
	config.set_value("ai", "personality", bot_personality)
	config.set_value("ai", "observation_mode", bot_observation_mode)
	config.save(path)
