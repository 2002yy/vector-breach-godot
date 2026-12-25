extends Node

const GrenadeProjectile = preload("res://scripts/combat/GrenadeProjectile.gd")
const AiProfile = preload("res://scripts/ai/AiProfile.gd")
const BotProfile = preload("res://scripts/ai/BotProfile.gd")
const BotNavigationModel = preload("res://scripts/ai/BotNavigationModel.gd")
const BotNavigationState = preload("res://scripts/ai/BotNavigationState.gd")
const BotCombatExecutor = preload("res://scripts/ai/BotCombatExecutor.gd")
const BotViewControl = preload("res://scripts/ai/BotViewControl.gd")
const BotMapSemantics = preload("res://scripts/ai/BotMapSemantics.gd")
const Catalog = preload("res://scripts/combat/WeaponCatalog.gd")
const BotDecision = preload("res://scripts/ai/BotDecision.gd")
const TaskExecutor = preload("res://scripts/ai/TaskExecutor.gd")
const BotPerception = preload("res://scripts/ai/BotPerception.gd")
const LearnedMovePolicyScript = preload("res://scripts/ai/LearnedMovePolicy.gd")

enum State {
	HOLD,
	PATROL,
	INVESTIGATE,
	ACQUIRE,
	ENGAGE,
	RELOAD,
	OBJECTIVE,
	HOLD_ANGLE,
	RETREAT,
}

const WEAPON_PROFILES := {
	"sniper": {"label": "狙击枪", "slot": 0, "damage": 110, "magazine": 5, "reserve": 20,
		"fire_interval": 1.3, "reload": 3.4, "burst": 1, "max_spray": 1,
		"max_range": 250.0, "melee_range": 0.0, "equip": 0.6, "armor_penetration": 0.85},
	"smg": {"label": "冲锋枪", "slot": 0, "damage": 24, "magazine": 30, "reserve": 120,
		"fire_interval": 0.075, "reload": 2.0, "burst": 5, "max_spray": 10,
		"max_range": 90.0, "melee_range": 0.0, "equip": 0.3, "range_modifier": 0.90,
		"armor_penetration": 0.55},
	"shotgun": {"label": "霰弹枪", "slot": 0, "damage": 9, "magazine": 8, "reserve": 32,
		"fire_interval": 0.85, "reload": 3.0, "burst": 1, "max_spray": 1,
		"max_range": 35.0, "melee_range": 0.0, "equip": 0.45, "range_modifier": 0.75,
		"armor_penetration": 0.55, "pellets": 7, "pellet_spread": 3.0},
	"rifle": {
		"label": "步枪",
		"slot": 0,
		"damage": 18,
		"magazine": 30,
		"reserve": 90,
		"fire_interval": 0.095,
		"reload": 2.35,
		"burst": 3,
		"max_spray": 8,
		"max_range": 180.0,
		"melee_range": 0.0,
		"equip": 0.34,
	},
	"pistol": {
		"label": "手枪",
		"slot": 1,
		"damage": 12,
		"magazine": 12,
		"reserve": 24,
		"fire_interval": 0.18,
		"reload": 1.5,
		"burst": 1,
		"max_spray": 2,
		"max_range": 48.0,
		"melee_range": 0.0,
		"equip": 0.26,
	},
	"knife": {
		"label": "战术刀",
		"slot": 2,
		"damage": 55,
		"magazine": -1,
		"reserve": 0,
		"fire_interval": 0.42,
		"reload": 0.0,
		"burst": 1,
		"max_spray": 1,
		"max_range": 2.4,
		"melee_range": 2.4,
		"equip": 0.22,
	},
}

var actor: CharacterBody3D
var enabled: bool = false
var state: State = State.HOLD
var move_speed: float = 5.4
var view_distance: float = 34.0
## A visible enemy inside this range interrupts movement for self-defence,
## even when the utility layer wants to keep the current task.
var self_defense_range_meters: float = 20.0
## A bomb carrier inside this range of the plant target keeps the direct route
## instead of detouring around every gunshot.
var commitment_range_meters: float = 35.0
var field_of_view_degrees: float = 110.0
var reaction_time: float = 0.34
## Brief occlusion does not restart target acquisition; only a real loss of
## sight beyond this grace clears the reaction timer.
var sight_grace_seconds: float = 0.25
var aim_acquisition_time: float = 0.30
var aim_tracking_time: float = 0.16
var hearing_memory_seconds: float = 4.0
var magazine_size: int = 30
var reload_duration: float = 2.35
var rifle_damage: int = 18
var burst_size: int = 3
var shot_interval: float = 0.095
var burst_cooldown: float = 0.45
var primary_weapon_id: String = "rifle"
var secondary_weapon_id: String = "pistol"
var has_knife: bool = true
var retreat_health_ratio: float = 0.35
var hold_angle_seconds: float = 1.25
var dodge_interval: float = 1.8
var dodge_duration: float = 0.22
var crouch_during_combat_chance: float = 0.34
var tap_range_meters: float = 22.0
var spray_range_meters: float = 8.0
var melee_switch_range_meters: float = 2.4
var melee_commit_range_meters: float = 3.4
var dodge_min_range_meters: float = 3.5
var dodge_max_range_meters: float = 18.0
var damage_memory_seconds: float = 3.2
var danger_memory_seconds: float = 5.0
var ai_money: int = 800
var recoil_compensation: float = 0.006
var grenade_counts: Dictionary = {
	"he_grenade": 0, "flash_grenade": 0, "smoke_grenade": 0, "fire_grenade": 0
}
var purchase_reason := "等待队伍预算"
var tactical_reason := "执行出生分工"
var alternate_site_target := Vector3.INF
var alternate_site_label := ""
var purchase_receipt: Array[Dictionary] = []
var economy_mode: String = "force"
var save_gun_enabled: bool = true
## R60-A experiment switch: false keeps the legacy fixed-priority chain.
var utility_decisions: bool = false
## R62-G P2 experiment hook: when enabled, the existing legal candidate list is
## kept but the selected candidate may be supplied by an external behavior
## selector. Default off; no effect on the formal AI when unused.
var behavior_override_enabled: bool = false
var _behavior_override_action := ""
var _decision_action := ""
var _decision_intent := ""
var _decision_dwell := 0.0
var _decision_switches := 0
var _decision_avoid_key := ""
var _decision_avoid_seconds := 0.0
var _last_decision: Dictionary = {}
var _executed_action := ""
var _executed_state := "HOLD"
var _behavior_switches := 0
var _unreachable_seconds := 0.0
var _executor = TaskExecutor.new()
var _execution_failures: Dictionary = {}
var _plan_stale_count := 0
var _last_execution_result: Dictionary = {}
var _execution_successes := 0
var team_money: int = -1
var _economy_team_size: int = 3
var team_loss_streak: int = 0
var _rotated_site := false
## R59-A plan authority: the team plan owns the strategic target. The brain may
## still fight, reload and disengage, but it never rewrites the target that an
## active order set.
var team_order_active: bool = false
## Set when a plan-owned route is blocked: the team layer decides whether to
## rotate; the brain never rewrites the strategic target on its own.
var team_navigation_blocked: bool = false
var team_order_role: String = ""
var team_order_site: String = ""
var team_order_target: Vector3 = Vector3.INF
var team_order_version: int = 0
var team_order_reason: String = ""
var save_order_active: bool = false

var _route_points: Array[Vector3] = []
var _route_index: int = 0
var _route_direction: int = 1
var _navigation: BotNavigationModel = BotNavigationModel.new()
var _navigation_path: Array[int] = []
var _navigation_path_index: int = 0
var _navigation_destination: Vector3 = Vector3.INF
var _repath_seconds: float = 0.0
var _active_navigation_link: Dictionary = {}
var _last_progress_position: Vector3 = Vector3.ZERO
var _no_progress_seconds: float = 0.0
var _recovery_seconds: float = 0.0
var _recovery_direction: Vector3 = Vector3.ZERO
var _recovery_flip: bool = false
var _stuck_recoveries: int = 0
## R63-A runtime local avoidance state (all-direction clearance + side
## hysteresis + slow detour/wait); mirrors the validated R62-G rule.
const AVOIDANCE_SIDE_HOLD_TICKS := 40
const AVOIDANCE_STUCK_MOVE_METERS := 0.015
var local_avoidance_mode: String = "improved"
var _avoidance_stuck_ticks: int = 0
var _avoidance_side_sign: int = 0
var _avoidance_side_hold: int = 0
var _avoidance_last_position := Vector3.INF
var _avoidance_maneuver: String = "direct"
var _avoidance_activations: int = 0
const AVOIDANCE_CACHE_TICKS := 3
const AVOIDANCE_MAX_STUCK_TICKS := 120
var _avoidance_cached_direction := Vector3.ZERO
var _avoidance_cached_speed_scale: float = 1.0
var _avoidance_cached_wait: bool = false
var _avoidance_cached_desired_sector: int = -1
var _avoidance_cache_ticks: int = 0
var _navigation_state := BotNavigationState.new()
# Compatibility shims: tests and authoring probes still read/write these names.
# The navigation state remains the single owner of the values.
var _route_progress:
	get:
		return _navigation_state.progress
	set(value):
		_navigation_state.progress = value
var _route_blocked_seconds: float:
	get:
		return _navigation_state.blocked_seconds
	set(value):
		_navigation_state.blocked_seconds = value
var _navigation_unreachable: bool:
	get:
		return _navigation_state.unreachable
	set(value):
		_navigation_state.unreachable = value
var _target: CharacterBody3D
var _perception = BotPerception.new()
var _combat := BotCombatExecutor.new()
var _view := BotViewControl.new()
var _view_combat_priority := false
var _view_updated_this_tick := false
var _view_seed := 0
var _map_semantics := BotMapSemantics.new()
var _watch_yaw := 0.0
var _watch_time := 0.0
# Simulation-time latency hooks (only recorded while AiProfile.enabled).
var _sim_time := 0.0
var _acquire_started_at := -1.0
var _damage_response_at := -1.0
var _plan_change_at := -1.0
## P2 multi-rate scheduling. Movement, view and combat execution stay on the
## physics frame; perception and personal decisions run on real-time clocks with
## a deterministic per-bot phase offset. Key events can request an early
## decision under a short cooldown so events cannot storm.
const FORCE_DECISION_COOLDOWN_S := 0.05
const DECISION_TRAVEL_CACHE_SECONDS := 0.5
const DECISION_TRAVEL_CACHE_MOVE_METERS := 1.0
var perception_hz: float = 20.0
var decision_hz: float = 10.0
var _perception_interval := 0.05
var _decision_interval := 0.1
var _perception_accum := 0.0
var _decision_accum := 0.0
var _schedule_initialized := false
var _perception_phase := 0.0
var _decision_phase := 0.0
var _decision_force_pending := false
var _decision_force_cooldown := 0.0
var _last_damage_count := 0
var _last_plan_version_seen := 0
var _decision_last_visible_target := 0
var _perception_scans := 0
var _decision_evaluations := 0
## R62-B experiment-only movement-intent observation and opt-in learned move
## override. Default off; no strategy, task or legal-info boundary changes.
var _move_intent: Dictionary = {"kind": "stay", "direction": Vector3.ZERO, "speed": 0.0, "active": false}
var learned_move_enabled: bool = false
var _learned_action: int = -1
var _learned_fallback_seconds: float = 0.0
var _learned_no_progress_seconds: float = 0.0
var _learned_last_position: Vector3 = Vector3.INF
var _learned_fallbacks: int = 0
var _learned_actions_applied: int = 0
const LEARNED_FALLBACK_SECONDS := 0.75
const LEARNED_NO_PROGRESS_LIMIT := 0.75
var _decision_travel_origin := Vector3.INF
var _decision_travel_position := Vector3.INF
var _decision_travel_until := -1.0
var _decision_travel_seconds := INF
## R61-B/C unified difficulty/personality profile.
var bot_profile: Dictionary = {}
var weapon_preference: Array[String] = []
var _profile_aggression := 0.5
var _profile_patience := 0.5
var _profile_teamwork := 0.5
var _spray_decision: String = "burst"
# Compatibility shims: tests and authoring probes still read/write the old
# combat names. BotCombatExecutor remains the single owner of the values.
var ammo_in_mag: int:
	get:
		return _combat.ammo_in_mag
	set(value):
		_combat.ammo_in_mag = value
var _shot_cooldown: float:
	get:
		return _combat.shot_cooldown
	set(value):
		_combat.shot_cooldown = value
var _burst_pause: float:
	get:
		return _combat.burst_pause
	set(value):
		_combat.burst_pause = value
var _shots_in_burst: int:
	get:
		return _combat.shots_in_burst
	set(value):
		_combat.shots_in_burst = value
var _shot_count: int:
	get:
		return _combat.shot_count
	set(value):
		_combat.shot_count = value
var _weapon_ammo: Dictionary:
	get:
		return _combat.weapon_ammo
	set(value):
		_combat.weapon_ammo = value
var _weapon_reserve: Dictionary:
	get:
		return _combat.weapon_reserve
	set(value):
		_combat.weapon_reserve = value
var _weapon_owned: Dictionary:
	get:
		return _combat.weapon_owned
	set(value):
		_combat.weapon_owned = value
var _current_weapon_id: String:
	get:
		return _combat.current_weapon_id
	set(value):
		_combat.current_weapon_id = value
var _equip_seconds: float:
	get:
		return _combat.equip_seconds
	set(value):
		_combat.equip_seconds = value
var _burst_size: int:
	get:
		return _combat.burst_size
	set(value):
		_combat.burst_size = value
var _next_burst_pause: float:
	get:
		return _combat.next_burst_pause
	set(value):
		_combat.next_burst_pause = value
var _recoil_compensated_shots: int:
	get:
		return _combat.recoil_compensated_shots
	set(value):
		_combat.recoil_compensated_shots = value
var _rng := RandomNumberGenerator.new()
var _dodge_timer: float = 0.0
var _dodge_active: float = 0.0
var _dodge_direction: Vector3 = Vector3.ZERO
var _dodge_count: int = 0
var _dodge_flip: bool = false
var _crouch_timer: float = 0.0
var _crouch_active: float = 0.0
var _crouch_count: int = 0
var _hold_angle_timer: float = 0.0
var _retreat_seconds: float = 0.0
var _retreat_target: Vector3 = Vector3.ZERO
var objective_role: String = ""
var objective_target: Vector3 = Vector3.INF
var plant_site_label: String = ""
var bomb_carrier: bool = false
var _c4_direct_seconds := 0.0
var _c4_direct_allowed := false
var _c4_direct_target := Vector3.INF
var _c4_direct_start := Vector3.INF
var has_defuse_kit: bool = false
var combat_enabled: bool = true
var plant_radius_meters: float = 3.0
var defuse_radius_meters: float = 2.0
var _c4_device: Node3D
var _c4_known_position: Vector3 = Vector3.INF
var _c4_known_state: String = ""
var _bomb_interacting: bool = false
var _bomb_interaction_type: String = ""
var _grenade_cooldown: float = 0.0
var _purchased_this_round: bool = false
var _smoke_thrown_for_objective: bool = false
var _flash_thrown_for_target: int = 0
var _he_thrown_for_target: int = 0
var save_gun_active: bool = false

func setup(owner_actor: CharacterBody3D) -> void:
	actor = owner_actor
	_rng.seed = owner_actor.get_instance_id()
	_perception.configure(owner_actor)
	_perception.danger_memory_seconds = danger_memory_seconds
	_view.configure(owner_actor)
	_navigation_state.configure(_navigation)
	_map_semantics.configure(_navigation, owner_actor)

func configure(record: Dictionary) -> void:
	enabled = bool(record.get("aiEnabled", false))
	_apply_bot_profile(record)
	move_speed = clampf(float(record.get("aiMoveSpeed", move_speed)), 1.5, 6.2)
	view_distance = clampf(float(record.get("aiViewDistance", view_distance)), 8.0, 60.0)
	field_of_view_degrees = clampf(float(record.get("aiFovDegrees", field_of_view_degrees)), 40.0, 180.0)
	reaction_time = clampf(float(record.get("aiReactionTime", reaction_time)), 0.05, 1.5)
	sight_grace_seconds = clampf(float(record.get("aiSightGraceSeconds", sight_grace_seconds)), 0.0, 1.0)
	self_defense_range_meters = clampf(
		float(record.get("aiSelfDefenseRange", self_defense_range_meters)), 0.0, 60.0
	)
	commitment_range_meters = clampf(
		float(record.get("aiCommitmentRange", commitment_range_meters)), 0.0, 80.0
	)
	_view.scan_enabled = bool(record.get("aiViewScan", _view.scan_enabled))
	_view.scan_amplitude = clampf(
		float(record.get("aiViewScanAmplitude", _view.scan_amplitude)), 0.0, 1.4
	)
	_view.scan_rate = clampf(float(record.get("aiViewScanRate", _view.scan_rate)), 0.2, 6.0)
	_view_seed = absi(
		int(record.get("aiProfileSeed", GameState.match_serial)) * 131
		+ String(record.get("name", actor.name if actor != null else "bot")).hash()
	)
	_view.set_observation_style(
		String(bot_profile.get("observation_style", "classic")), _view_seed
	)
	aim_acquisition_time = clampf(float(record.get("aiAimAcquisitionTime", aim_acquisition_time)), 0.05, 1.2)
	rifle_damage = clampi(int(record.get("aiDamage", rifle_damage)), 1, 100)
	primary_weapon_id = String(record.get("aiPrimaryWeapon", record.get("weapon", "rifle")))
	secondary_weapon_id = String(record.get("aiSecondaryWeapon", "pistol"))
	has_knife = bool(record.get("aiHasKnife", has_knife))
	retreat_health_ratio = clampf(float(record.get("aiRetreatHealthRatio", retreat_health_ratio)), 0.1, 0.9)
	hold_angle_seconds = clampf(float(record.get("aiHoldAngleSeconds", hold_angle_seconds)), 0.2, 5.0)
	damage_memory_seconds = clampf(float(record.get("aiDamageMemorySeconds", damage_memory_seconds)), 0.5, 8.0)
	crouch_during_combat_chance = clampf(float(record.get("aiCrouchChance", crouch_during_combat_chance)), 0.0, 1.0)
	has_defuse_kit = bool(record.get("defuseKit", has_defuse_kit))
	combat_enabled = bool(record.get("aiCombatEnabled", combat_enabled))
	learned_move_enabled = bool(record.get("aiLearnedMove", false))
	var requested_avoidance := String(
		record.get("aiLocalAvoidance", GameState.local_avoidance_mode)
	)
	local_avoidance_mode = (
		requested_avoidance if requested_avoidance in ["legacy", "improved"] else "improved"
	)
	perception_hz = clampf(float(record.get("aiPerceptionHz", perception_hz)), 5.0, 60.0)
	decision_hz = clampf(float(record.get("aiDecisionHz", decision_hz)), 2.0, 60.0)
	ai_money = clampi(int(record.get("aiMoney", ai_money)), 0, 16000)
	recoil_compensation = clampf(float(record.get("aiRecoilCompensation", recoil_compensation)), 0.0, 0.05)
	_route_points = BotNavigationModel.parse_points(record.get("routePoints", []))
	var prepared: Variant = record.get("navigationTemplate")
	_navigation.configure(
		prepared if prepared is BotNavigationModel else record.get("navigationGraph", {})
	)
	_map_semantics.configure(_navigation, actor)
	_route_index = _nearest_route_index()
	_route_direction = -1 if String(actor.get("team")) == "CT" else 1
	_reset_weapon_ammo()
	_reset_runtime()
	_apply_configured_grenades(record)
	var saved_mag := int(record.get("weaponAmmoMag", -1))
	var saved_reserve := int(record.get("weaponAmmoReserve", -1))
	if saved_mag >= 0 and _weapon_ammo.has(primary_weapon_id):
		_weapon_ammo[primary_weapon_id] = clampi(saved_mag, 0, int(WEAPON_PROFILES[primary_weapon_id].get("magazine", 30)))
		if _current_weapon_id == primary_weapon_id:
			ammo_in_mag = int(_weapon_ammo[primary_weapon_id])
	if saved_reserve >= 0 and _weapon_reserve.has(primary_weapon_id):
		_weapon_reserve[primary_weapon_id] = maxi(0, saved_reserve)
	var saved_inventory: Dictionary = record.get("weaponInventory", {})
	for key in (saved_inventory.get("owned", {}) as Dictionary):
		if not WEAPON_PROFILES.has(key):
			continue
		_weapon_owned[key] = bool(saved_inventory.owned[key])
		_weapon_ammo[key] = clampi(int(saved_inventory.get("ammo", {}).get(key, 0)),
			-1 if key == "knife" else 0, int(WEAPON_PROFILES[key].magazine))
		_weapon_reserve[key] = maxi(0, int(saved_inventory.get("reserve", {}).get(key, 0)))
	ammo_in_mag = int(_weapon_ammo.get(_current_weapon_id, 0))

func _apply_bot_profile(record: Dictionary) -> void:
	var difficulty: Variant = record.get("aiDifficulty", GameState.bot_difficulty)
	var mode: Variant = record.get("aiPersonalityMode", GameState.bot_personality_mode)
	var personality: Variant = record.get("aiPersonality", GameState.bot_personality)
	var observation_mode: Variant = record.get(
		"aiObservationMode", GameState.bot_observation_mode
	)
	if record.has("aiPersonality") and not record.has("aiPersonalityMode"):
		mode = "fixed"
	var preference: Variant = record.get("aiWeaponPreference", GameState.bot_weapon_preference)
	var seed_value := int(record.get("aiProfileSeed", GameState.match_serial))
	var actor_name := String(record.get("name", actor.get("display_name") if actor != null else "bot"))
	var team_name := String(record.get("team", actor.get("team") if actor != null else ""))
	var actor_key := "%s:%s" % [actor_name, team_name]
	var requested := (
		record.has("aiDifficulty")
		or record.has("aiPersonality")
		or record.has("aiPersonalityMode")
		or record.has("aiWeaponPreference")
		or record.has("aiProfileSeed")
		or record.has("aiObservationMode")
		or GameState.bot_difficulty != "normal"
		or GameState.bot_personality_mode != "off"
		or not GameState.bot_weapon_preference.is_empty()
		or BotProfile.normalize_observation_mode(observation_mode) != "off"
	)
	if not requested:
		bot_profile = BotProfile.build(
			"normal", "off", "assault", seed_value, actor_key, [], "off"
		)
		weapon_preference.clear()
		_profile_aggression = 0.5
		_profile_patience = 0.5
		_profile_teamwork = 0.5
		return
	bot_profile = BotProfile.build(
		difficulty, mode, personality, seed_value, actor_key, preference, observation_mode
	)
	var params: Dictionary = bot_profile.get("params", {}) as Dictionary
	reaction_time = float(params.get("reaction_time", reaction_time))
	aim_acquisition_time = float(params.get("aim_acquisition_time", aim_acquisition_time))
	aim_tracking_time = float(params.get("aim_tracking_time", aim_tracking_time))
	recoil_compensation = float(params.get("recoil_compensation", recoil_compensation))
	crouch_during_combat_chance = float(
		params.get("crouch_during_combat_chance", crouch_during_combat_chance)
	)
	dodge_interval = float(params.get("dodge_interval", dodge_interval))
	self_defense_range_meters = float(
		params.get("self_defense_range_meters", self_defense_range_meters)
	)
	retreat_health_ratio = float(params.get("retreat_health_ratio", retreat_health_ratio))
	hold_angle_seconds = float(params.get("hold_angle_seconds", hold_angle_seconds))
	_profile_aggression = float(bot_profile.get("aggression", 0.5))
	_profile_patience = float(bot_profile.get("patience", 0.5))
	_profile_teamwork = float(bot_profile.get("teamwork", 0.5))
	weapon_preference.clear()
	for weapon_variant in bot_profile.get("weapon_preference", []) as Array:
		weapon_preference.append(String(weapon_variant))


func tick(delta: float) -> void:
	var profile_began := Time.get_ticks_usec() if AiProfile.enabled else 0
	var before_state := state
	_view_updated_this_tick = false
	_move_intent = {
		"kind": "stay", "direction": Vector3.ZERO, "speed": 0.0, "active": false,
		"crouching": bool(actor.get("ai_crouching")) if actor != null else false,
		"walking": bool(actor.get("ai_walking")) if actor != null else false,
	}
	_tick_internal(delta)
	if (
		_view.observation_style != ""
		and not _view_updated_this_tick
		and not _view_combat_priority
		and enabled
		and actor != null
		and not bool(actor.get("is_dead"))
		and RoundManager.can_player_move()
	):
		_view.idle(_watch_yaw, delta, _view_context())
	if actor != null:
		_move_intent["crouching"] = bool(actor.get("ai_crouching"))
		_move_intent["walking"] = bool(actor.get("ai_walking"))
	_executed_state = String(State.keys()[state])
	if state != before_state:
		_behavior_switches += 1
	if not utility_decisions:
		_executed_action = _state_action()
	if AiProfile.enabled:
		AiProfile.count("brain.ticks")
		AiProfile.add_usec("brain.tick_usec", Time.get_ticks_usec() - profile_began)


func get_move_intent() -> Dictionary:
	return _move_intent.duplicate(true)


func set_learned_move_action(action: int) -> void:
	_learned_action = action


func _issue_ai_navigation(direction: Vector3, speed: float, target_y: float, delta: float, kind: String) -> void:
	var planar := Vector3(direction.x, 0.0, direction.z)
	var normalized := planar.normalized() if planar.length_squared() > 0.0001 else Vector3.ZERO
	_move_intent = {
		"kind": kind if normalized.length_squared() > 0.0001 and speed >= 0.05 else "stay",
		"direction": normalized,
		"speed": speed if normalized.length_squared() > 0.0001 else 0.0,
		"active": normalized.length_squared() > 0.0001 and speed >= 0.05,
		"crouching": bool(actor.get("ai_crouching")) if actor != null else false,
		"walking": bool(actor.get("ai_walking")) if actor != null else false,
	}
	actor.call("apply_ai_navigation", direction, speed, target_y, delta)


func _tick_internal(delta: float) -> void:
	if actor == null:
		return
	_sim_time += delta
	_view_combat_priority = false
	# Scope is an active AI aiming state, never inferred from merely owning AWP.
	actor.call("set_ai_scoped", false)
	if not enabled or bool(actor.get("is_dead")):
		_cancel_owned_objective()
		return
	if utility_decisions:
		_decision_dwell += delta
	_decision_avoid_seconds = maxf(0.0, _decision_avoid_seconds - delta)
	if _decision_avoid_seconds == 0.0:
		_decision_avoid_key = ""
	var profile_began := Time.get_ticks_usec() if AiProfile.enabled else 0
	_combat.tick(delta)
	if AiProfile.enabled:
		AiProfile.count("combat.ticks")
		AiProfile.add_usec("combat.tick_usec", Time.get_ticks_usec() - profile_began)
	_grenade_cooldown = maxf(0.0, _grenade_cooldown - delta)
	_repath_seconds = maxf(0.0, _repath_seconds - delta)
	_c4_direct_seconds = maxf(0.0, _c4_direct_seconds - delta)
	_perception.danger_memory_seconds = danger_memory_seconds
	profile_began = Time.get_ticks_usec() if AiProfile.enabled else 0
	_perception.tick(delta)
	if AiProfile.enabled:
		AiProfile.count("perception.ticks")
		AiProfile.add_usec("perception.tick_usec", Time.get_ticks_usec() - profile_began)
	profile_began = Time.get_ticks_usec() if AiProfile.enabled else 0
	_tick_blocked_navigation(delta)
	if AiProfile.enabled:
		AiProfile.add_usec("brain.blocked_nav_usec", Time.get_ticks_usec() - profile_began)
	if _navigation_state.unreachable:
		_unreachable_seconds += delta
	else:
		_unreachable_seconds = 0.0
	profile_began = Time.get_ticks_usec() if AiProfile.enabled else 0
	_refresh_c4_knowledge()
	if AiProfile.enabled:
		AiProfile.add_usec("brain.c4_knowledge_usec", Time.get_ticks_usec() - profile_began)
	if not RoundManager.can_player_move():
		if RoundManager.can_buy():
			_tick_freeze_purchase()
		state = State.HOLD
		_stop(delta)
		# Freeze time is not an event response latency measurement window.
		_plan_change_at = -1.0
		_damage_response_at = -1.0
		return
	if utility_decisions:
		_executor.observe_plan(team_order_version, _task_key(_executor.action))
		if _executor.status == "running":
			profile_began = Time.get_ticks_usec() if AiProfile.enabled else 0
			_executor.tick(delta, _task_observation(String(_executor.action)))
			if AiProfile.enabled:
				AiProfile.count("executor.ticks")
				AiProfile.add_usec("executor.tick_usec", Time.get_ticks_usec() - profile_began)
		var outcome: Dictionary = _executor.consume_result()
		if not outcome.is_empty():
			_last_execution_result = outcome.duplicate(true)
			if String(outcome.get("status", "")) == "failed":
				var failure := String(outcome.get("failure_reason", ""))
				if failure == "plan_stale":
					# A plan change rebuilt the task; it says nothing about how
					# the bot executed it, so keep it out of the failure counts.
					_plan_stale_count += 1
				else:
					_execution_failures[failure] = int(_execution_failures.get(failure, 0)) + 1
					# Real execution failures back off so the same task key is
					# not retried every few seconds.
					_decision_avoid_key = String(outcome.get("task_key", ""))
					var attempts := int(outcome.get("attempts", 0))
					_decision_avoid_seconds = 4.0 + 4.0 * float(attempts)
					if attempts >= 3:
						_decision_avoid_seconds = 30.0
				_decision_action = ""
			else:
				_execution_successes += 1
				_decision_action = ""
				_decision_dwell = 0.0
				_navigation_state.blocked_total_seconds = 0.0
			_decision_force_pending = true
	profile_began = Time.get_ticks_usec() if AiProfile.enabled else 0
	_try_pickup_weapon_nearby()
	if AiProfile.enabled:
		AiProfile.add_usec("brain.pickup_usec", Time.get_ticks_usec() - profile_began)
	_schedule_tick(delta)
	if state == State.RELOAD:
		_cancel_owned_objective()
		_tick_reload(delta)
		return
	if state == State.RETREAT:
		_cancel_owned_objective()
		_tick_retreat(delta)
		return
	if _bomb_interacting:
		_tick_bomb_interaction(delta)
		return

	var scan_due := _perception_accum >= _perception_interval - 0.0001
	if scan_due:
		_perception_accum = 0.0
		_perception_scans += 1
		var previous_target_id: int = (
			int(_perception.acquired_target_id) if _perception.visible else 0
		)
		profile_began = Time.get_ticks_usec() if AiProfile.enabled else 0
		_target = _perception.scan(_perception_config())
		if AiProfile.enabled:
			AiProfile.add_usec("brain.scan_call_usec", Time.get_ticks_usec() - profile_began)
			if _perception.visible and _perception.acquired_target_id != previous_target_id:
				_acquire_started_at = _sim_time
	var visible: bool = _perception.visible
	if visible and (
		_target == null or not is_instance_valid(_target) or bool(_target.get("is_dead"))
	):
		visible = false
	if visible:
		if AiProfile.enabled and _acquire_started_at < 0.0:
			_acquire_started_at = _sim_time
		_perception.lost_sight_seconds = 0.0
		_perception.last_known_position = _target.global_position
		_perception.visible_seconds += delta
		_hold_angle_timer = hold_angle_seconds
		if (
			_target != null
			and _perception.visible_seconds >= reaction_time
			and _perception.spot_emitted_target != _target.get_instance_id()
		):
			_perception.spot_emitted_target = _target.get_instance_id()
			var enemy_team := GameState.player_team
			if _target.is_in_group("combat_actors"):
				enemy_team = String(_target.get("team"))
			actor.call("emit_ai_spot", _target.global_position, enemy_team)
		if _perception.visible_seconds < reaction_time:
			state = State.ACQUIRE
			_aim_at(_target.global_position + Vector3.UP * 0.18, delta, aim_acquisition_time)
			_stop(delta)
			return
		if utility_decisions:
			var decision := _scheduled_decision(delta, true)
			var action := String(decision.get("action", "engage"))
			if action != "engage" and action in ["objective", "support", "investigate"] and _should_self_defend():
				# Keep the task (the executor key does not change) but fight a
				# visible close threat instead of walking past it. Necessary
				# self-defence is not a task switch.
				_executed_action = "engage"
				state = State.ENGAGE
				_tick_engage(delta)
				return
			if action != "engage":
				_tick_utility_action(delta, decision)
				return
		state = State.ENGAGE
		_tick_engage(delta)
		return
	if _perception.lost_sight_seconds >= sight_grace_seconds:
		# A single occluded frame must not restart the reaction timer: a target
		# behind cover would otherwise hold the bot in ACQUIRE forever.
		_perception.visible_seconds = 0.0
		_perception.spot_emitted_target = 0
		_acquire_started_at = -1.0
	if _hold_angle_timer > 0.0:
		state = State.HOLD_ANGLE
		_tick_hold_angle(delta)
		return

	if utility_decisions:
		_tick_utility_action(delta, _scheduled_decision(delta, false))
		return

	if _should_run_bomb_objective():
		state = State.OBJECTIVE
		if _tick_team_support(delta):
			return
		_tick_bomb_objective(delta)
		return

	if _should_save_gun():
		_begin_save_gun(delta)
		return

	if not _perception.teammate_reports.is_empty() and _perception.heard_seconds > hearing_memory_seconds:
		state = State.INVESTIGATE
		var report_position := _perception.nearest_report()
		if actor.global_position.distance_to(report_position) <= 1.0:
			_stop(delta)
		else:
			_move_toward(report_position, delta)
		return

	if _perception.heard_seconds <= hearing_memory_seconds:
		state = State.INVESTIGATE
		if actor.global_position.distance_to(_perception.last_known_position) <= 1.0:
			_stop(delta)
		else:
			_move_toward(_perception.last_known_position, delta)
		return
	state = State.PATROL if not _route_points.is_empty() else State.HOLD
	if state == State.PATROL:
		_tick_patrol(delta)
	else:
		_stop(delta)


func _decision_context(visible: bool) -> Dictionary:
	var max_health := maxf(1.0, float(actor.get("max_health")))
	var health_ratio := clampf(float(actor.get("current_health")) / max_health, 0.0, 1.0)
	var ammo_ratio := 1.0
	if magazine_size > 0:
		ammo_ratio = clampf(float(ammo_in_mag) / float(magazine_size), 0.0, 1.0)
	var target_distance := INF
	if visible and _target != null and is_instance_valid(_target) and not bool(_target.get("is_dead")):
		target_distance = actor.global_position.distance_to(_target.global_position)
	var bomb_planted := RoundManager.state == RoundManager.RoundState.BOMB_PLANTED
	var support_order := team_order_active and team_order_role == "support_fight"
	# The defuse clock gate only feeds `must_defuse`; attackers and CT roles
	# that are not retaking/defusing never need the path estimate.
	var needs_defuse_gate := (
		String(actor.get("team")) == "CT"
		and bomb_planted
		and objective_role in ["defuse", "retake"]
	)
	var travel_seconds := INF
	if needs_defuse_gate:
		var bomb_position := _c4_known_position
		if not bomb_position.is_finite() and objective_target.is_finite():
			bomb_position = objective_target
		if bomb_position.is_finite():
			travel_seconds = _decision_defuse_travel_seconds(bomb_position)
	var defuse_seconds := 5.0 if has_defuse_kit else 10.0
	var defuse_possible := (
		needs_defuse_gate and RoundManager.time_remaining > defuse_seconds + travel_seconds + 1.5
	)
	var must_defuse := needs_defuse_gate and defuse_possible
	return {
		"visible_target": visible,
		"target_distance": target_distance,
		"ammo_ratio": ammo_ratio,
		"reserve": int(_weapon_reserve.get(_current_weapon_id, 0)),
		"health_ratio": health_ratio,
		"bomb_planted": bomb_planted,
		"bomb_seconds": RoundManager.time_remaining,
		"defuse_seconds": defuse_seconds,
		"defuse_travel_seconds": travel_seconds,
		"defuse_possible": defuse_possible,
		"must_defuse": must_defuse,
		"objective_available": _should_run_bomb_objective(),
		"support_available": support_order,
		"support_urgent": support_order,
		"site_anchor": team_order_active and team_order_role == "defend_site" and not bomb_carrier,
		"bomb_carrier": bomb_carrier,
		"save_gun": _should_save_gun(),
		"report_available": not _perception.teammate_reports.is_empty(),
		"route_blocked_seconds": _navigation_state.blocked_total_seconds,
		"route_blocked_cooldown": _navigation_state.blocked_seconds,
		"navigation_unreachable": _navigation_state.unreachable,
		"navigation_unreachable_reason": _navigation_state.last_unreachable_reason,
		"damage_seconds": _perception.damage_seconds,
		"aggression": _profile_aggression,
		"patience": _profile_patience,
		"teamwork": _profile_teamwork,
		"retreat_threshold": retreat_health_ratio,
		"team_order_active": team_order_active,
		"avoid_key": _decision_avoid_key,
		"avoid_seconds": _decision_avoid_seconds,
		"avoid_attempts": _executor.attempts,
		"action_keys": _action_keys(),
	}


## The defuse-window travel estimate is only needed after the plant. It used to
## be recomputed by every decision tick (60 Hz) even before the bomb was
## planted, which made the full navigation path the dominant AI cost. Cache it
## briefly and refresh when the bot or bomb moves; the direct
## `_c4_recovery_cost()` API used for C4 recovery is unchanged.
func _decision_defuse_travel_seconds(bomb_position: Vector3) -> float:
	var needs_refresh := (
		_sim_time >= _decision_travel_until
		or not _decision_travel_origin.is_finite()
		or _decision_travel_origin.distance_to(actor.global_position)
		> DECISION_TRAVEL_CACHE_MOVE_METERS
		or _decision_travel_position.distance_to(bomb_position) > 0.5
	)
	if needs_refresh:
		_decision_travel_origin = actor.global_position
		_decision_travel_position = bomb_position
		_decision_travel_until = _sim_time + DECISION_TRAVEL_CACHE_SECONDS
		_decision_travel_seconds = _c4_recovery_cost(bomb_position) / maxf(1.0, move_speed)
	return _decision_travel_seconds


func _phase_ratio(interval: float, ordinal: int) -> float:
	var cycles := maxi(
		1, roundi(interval * float(maxi(1, Engine.physics_ticks_per_second)))
	)
	var team_offset := 0
	if String(actor.get("team")) == "CT":
		# Half a decision cycle keeps both squads from sharing the same frame.
		team_offset = maxi(1, cycles / 2)
	return float(posmod(ordinal + team_offset, cycles)) / float(cycles)


func _bot_phase_ordinal() -> int:
	if actor == null:
		return 0
	var role_index := int(actor.get_meta("squad_role_index", -1))
	if role_index >= 0:
		return role_index
	var key := String(actor.get("team")) + ":" + String(actor.get("display_name"))
	var value := 0
	for index in range(key.length()):
		value = (value * 31 + key.unicode_at(index)) % 9973
	return value


func _schedule_tick(delta: float) -> void:
	if not _schedule_initialized:
		_schedule_initialized = true
		_perception_interval = 1.0 / maxf(1.0, perception_hz)
		_decision_interval = 1.0 / maxf(1.0, decision_hz)
		var ordinal := _bot_phase_ordinal()
		_perception_phase = _phase_ratio(_perception_interval, ordinal)
		_decision_phase = _phase_ratio(_decision_interval, ordinal)
		_perception_accum = _perception_phase * _perception_interval
		_decision_accum = _decision_phase * _decision_interval
	_perception_accum += delta
	_decision_accum += delta
	_decision_force_cooldown = maxf(0.0, _decision_force_cooldown - delta)
	if not utility_decisions:
		return
	if _perception.damage_count != _last_damage_count:
		_last_damage_count = _perception.damage_count
		_decision_force_pending = true
	if team_order_version != _last_plan_version_seen:
		_last_plan_version_seen = team_order_version
		_decision_force_pending = true


func _cached_decision() -> Dictionary:
	if (
		not _last_decision.is_empty()
		and String(_last_decision.get("action", "")) == _decision_action
	):
		return _last_decision
	return {
		"action": _decision_action,
		"score": 0.0,
		"reason": "缓存决策",
		"switched": false,
		"emergency": "",
		"replan": false,
		"candidates": [],
	}


func _scheduled_decision(delta: float, visible: bool) -> Dictionary:
	if not utility_decisions:
		return _decide(delta, visible)
	if visible:
		if (
			_perception.visible_seconds >= reaction_time
			and _decision_last_visible_target != _perception.acquired_target_id
		):
			_decision_force_pending = true
	elif _decision_last_visible_target != 0:
		_decision_force_pending = true
	var due := _decision_accum >= _decision_interval - 0.0001
	# A cached engage must never outlive the visibility that justified it, even
	# inside the event cooldown. Any other event keeps the short cooldown so a
	# burst of damage/report events cannot trigger a decision every frame.
	var lost_engage := not visible and _decision_action == "engage"
	var empty_action := _decision_action.is_empty()
	var immediate := lost_engage or empty_action
	var forced := (
		(_decision_force_pending or immediate)
		and (_decision_force_cooldown <= 0.0 or immediate)
	)
	if not due and not forced:
		return _cached_decision()
	_decision_force_pending = false
	_decision_force_cooldown = FORCE_DECISION_COOLDOWN_S
	_decision_accum = 0.0
	_decision_evaluations += 1
	var result := _decide(delta, visible)
	_decision_last_visible_target = (
		_perception.acquired_target_id if visible else 0
	)
	return result


func set_behavior_override(enabled_flag: bool, action_name: String = "") -> void:
	behavior_override_enabled = enabled_flag
	_behavior_override_action = action_name if enabled_flag else ""


func preview_behavior() -> Dictionary:
	var visible := bool(_perception.visible)
	var context := _decision_context(visible)
	var decision := BotDecision.decide(context, _decision_action, _decision_dwell)
	return {"visible": visible, "context": context, "decision": decision}


func _decide(delta: float, visible: bool) -> Dictionary:
	var profile_began := Time.get_ticks_usec() if AiProfile.enabled else 0
	var result := BotDecision.decide(_decision_context(visible), _decision_action, _decision_dwell)
	if behavior_override_enabled and not _behavior_override_action.is_empty():
		var chosen: Dictionary = {}
		for row_variant in (result.get("candidates", []) as Array):
			var row := row_variant as Dictionary
			if (
				String(row.get("action", "")) == _behavior_override_action
				and bool(row.get("allowed", false))
			):
				chosen = row
				break
		var adjusted := result.duplicate(true)
		if not chosen.is_empty():
			adjusted["action"] = String(chosen.get("action", ""))
			adjusted["score"] = float(chosen.get("score", 0.0))
			adjusted["reason"] = "行为选择器：" + String(chosen.get("reason", ""))
			adjusted["switched"] = String(chosen.get("action", "")) != _decision_action
			adjusted["override_applied"] = true
		else:
			adjusted["override_rejected"] = true
		result = adjusted
	if AiProfile.enabled:
		AiProfile.count("decision.calls")
		AiProfile.add_usec("decision.decide_usec", Time.get_ticks_usec() - profile_began)
		if _damage_response_at >= 0.0:
			AiProfile.add_sample(
				"decision.damage_to_decision_seconds", maxf(0.0, _sim_time - _damage_response_at)
			)
			_damage_response_at = -1.0
		if _plan_change_at >= 0.0:
			AiProfile.add_sample(
				"decision.plan_to_decision_seconds", maxf(0.0, _sim_time - _plan_change_at)
			)
			_plan_change_at = -1.0
	if bool(result.get("switched", false)):
		_decision_switches += 1
		_decision_dwell = 0.0
		tactical_reason = "个人决策：%s（%s）" % [String(result.action), String(result.reason)]
	_decision_action = String(result.action)
	_decision_intent = _decision_action
	_last_decision = result
	if (
		_decision_action != _executor.action
		or _task_key(_decision_action) != _executor.task_key
		or _executor.status != "running"
	):
		_executor.begin(
			_decision_action,
			team_order_version,
			_task_key(_decision_action),
			_task_timeout(_decision_action)
		)
	return result


func _tick_utility_action(delta: float, decision: Dictionary) -> void:
	var action := String(decision.get("action", "hold"))
	var executed := action
	match action:
		"engage":
			state = State.ENGAGE
			_tick_engage(delta)
		"reload":
			state = State.RELOAD
			_combat.start_reload(float(_current_profile().get("reload", reload_duration)))
		"retreat":
			state = State.RETREAT
			_retreat_seconds = maxf(_retreat_seconds, 2.0)
			if (
				not _retreat_target.is_finite()
				or actor.global_position.distance_to(_retreat_target) <= 1.5
			):
				_retreat_target = _pick_save_gun_target()
			_tick_retreat(delta)
		"save":
			_begin_save_gun(delta)
		"support":
			if not _tick_utility_support(delta):
				executed = "hold"
				_hold_utility_tick(delta)
		"investigate":
			_tick_utility_investigate(delta)
		"objective":
			if _should_run_bomb_objective():
				state = State.OBJECTIVE
				_tick_bomb_objective(delta)
			else:
				executed = "hold"
				_hold_utility_tick(delta)
		_:
			executed = "hold"
			_hold_utility_tick(delta)
	_executed_action = executed


func _tick_utility_support(delta: float) -> bool:
	# `support_fight` is executed by the plan's target: the old support helper
	# deliberately refuses it to avoid a second writer, so the utility layer must
	# move to the plan destination itself instead of falling back to hold.
	if team_order_active and team_order_role == "support_fight" and team_order_target.is_finite():
		state = State.OBJECTIVE
		tactical_reason = "个人决策：支援交火"
		_move_to_or_hold(delta, team_order_target, true)
		return true
	return _tick_team_support(delta)


func _hold_utility_tick(delta: float) -> void:
	state = State.HOLD
	_stop(delta)


func _task_observation(action: String) -> Dictionary:
	match action:
		"objective":
			return {
				"invalid": not _should_run_bomb_objective(),
				"unreachable": _unreachable_seconds >= 1.0,
				"blocked_seconds": _navigation_state.blocked_total_seconds,
			}
		"support":
			if not team_order_active:
				return {"invalid": true}
			var target := team_order_target if team_order_target.is_finite() else objective_target
			return {
				"reached": target.is_finite() and actor.global_position.distance_to(target) <= 1.8,
				"unreachable": _navigation_state.unreachable,
				"blocked_seconds": _navigation_state.blocked_total_seconds,
			}
		"reload":
			return {"reached": state != State.RELOAD}
		"retreat", "save":
			return {"reached": _retreat_seconds <= 0.0}
		"engage":
			return {"reached": _target == null or not is_instance_valid(_target)}
		"investigate":
			return {"reached": actor.global_position.distance_to(_perception.last_known_position) <= 1.2}
		_:
			return {}


func _task_key(action: String) -> String:
	var target := ""
	match action:
		"objective":
			if objective_target.is_finite():
				target = "%d,%d" % [int(objective_target.x), int(objective_target.z)]
		"support":
			var support_target := (
				team_order_target if team_order_target.is_finite() else objective_target
			)
			if support_target.is_finite():
				target = "%d,%d" % [int(support_target.x), int(support_target.z)]
		"investigate":
			if _perception.last_known_position.is_finite():
				target = "%d,%d" % [int(_perception.last_known_position.x), int(_perception.last_known_position.z)]
		"engage":
			if _target != null and is_instance_valid(_target):
				target = str(_target.get_instance_id())
	return action + "|" + target


func _action_keys() -> Dictionary:
	return {
		"objective": _task_key("objective"),
		"support": _task_key("support"),
		"investigate": _task_key("investigate"),
		"engage": _task_key("engage"),
		"reload": _task_key("reload"),
		"retreat": _task_key("retreat"),
		"save": _task_key("save"),
	}


func _task_timeout(action: String) -> float:
	match action:
		"objective":
			return 180.0
		"support":
			return 60.0
		"investigate":
			return 60.0
		"engage":
			return 45.0
		"reload":
			return 20.0
		"retreat", "save":
			return 30.0
		_:
			return 0.0


func _state_action() -> String:
	match state:
		State.ENGAGE, State.ACQUIRE:
			return "engage"
		State.RELOAD:
			return "reload"
		State.RETREAT:
			return "retreat"
		State.OBJECTIVE:
			return "objective"
		State.INVESTIGATE:
			return "investigate"
		State.PATROL:
			return "patrol"
		_:
			return "hold"


func _perception_config() -> Dictionary:
	return {
		"combat_enabled": combat_enabled,
		"view_distance": view_distance,
		"field_of_view_degrees": field_of_view_degrees,
		"own_team": String(actor.get("team")),
		"player_team": GameState.player_team,
	}


func _can_see(candidate: CharacterBody3D) -> bool:
	return _perception._can_see(candidate, _perception_config())


func _find_local_target() -> CharacterBody3D:
	return _perception.scan(_perception_config())


func _tick_teammate_reports(delta: float) -> void:
	_perception.tick_reports(delta)


func _tick_utility_investigate(delta: float) -> void:
	state = State.INVESTIGATE
	var destination: Vector3 = _perception.last_known_position
	if not _perception.teammate_reports.is_empty() and _perception.heard_seconds > hearing_memory_seconds:
		destination = _perception.nearest_report()
	if actor.global_position.distance_to(destination) <= 1.0:
		_stop(delta)
	else:
		_move_toward(destination, delta)


func notify_sound(world_position: Vector3, audible_radius: float, source_team: String) -> bool:
	if not enabled:
		return false
	_perception.danger_memory_seconds = danger_memory_seconds
	return _perception.hear(
		world_position, audible_radius, source_team, String(actor.get("team"))
	)

func notify_damage(hit_position: Vector3, source_team: String, source_position: Vector3 = Vector3.INF) -> void:
	if actor == null or not enabled:
		return
	_perception.danger_memory_seconds = danger_memory_seconds
	if AiProfile.enabled:
		_damage_response_at = _sim_time
	if _perception.note_damage(
		hit_position, source_team, source_position, String(actor.get("team"))
	):
		_hold_angle_timer = maxf(_hold_angle_timer, hold_angle_seconds)

func record_dynamic_danger(world_position: Vector3, intensity: float = 0.7) -> void:
	if actor == null:
		return
	_perception.record_danger(world_position, intensity, 9.0, danger_memory_seconds)

func configure_objective(role: String, target: Vector3, site_label: String = "", carrier: bool = false) -> void:
	objective_role = role
	objective_target = target
	plant_site_label = site_label
	bomb_carrier = carrier
	utility_decisions = GameState.bot_decision_enabled
	_navigation_state.blocked_total_seconds = 0.0
	_unreachable_seconds = 0.0
	team_navigation_blocked = false
	_executor.reset()


func apply_team_order(
	role: String, site: String, target: Vector3, plan_version: int, order_reason: String = ""
) -> void:
	"""Accept the plan's strategic target and stop owning the objective myself.

	`retake` sends the bot to the plant; `save` retreats; anything else is a
	site order (`defend_site`, `reinforce`, `plant`, `support`, `diversion`).
	Local reactions (engage, reload, retreat from damage) still run first.
	"""
	var order_changed := (
		not team_order_active
		or role != team_order_role
		or site != team_order_site
		or target.is_finite() != team_order_target.is_finite()
		or (
			target.is_finite()
			and team_order_target.is_finite()
			and target.distance_to(team_order_target) > 0.5
		)
	)
	if AiProfile.enabled and plan_version != team_order_version and order_changed:
		_plan_change_at = _sim_time
	team_order_active = true
	team_order_role = role
	team_order_site = site
	team_order_version = plan_version
	team_order_reason = order_reason
	save_order_active = role == "save"
	if order_changed:
		# Plan versions also bump for another member's task; an unchanged bot
		# must keep its blocked-route evidence and recovery timer.
		_navigation_state.blocked_total_seconds = 0.0
		team_navigation_blocked = false
		_reset_avoidance_transient()
	if role == "save":
		team_order_target = target
		objective_role = "defend_site"
		return
	team_order_target = target
	if not target.is_finite():
		return
	objective_target = target
	if site not in ["", "A", "B"]:
		return
	match role:
		"retake":
			objective_role = "retake"
			plant_site_label = site
		"plant":
			objective_role = "plant"
			plant_site_label = site
		"support":
			objective_role = "support"
			plant_site_label = site
		"diversion":
			objective_role = "diversion"
			plant_site_label = site
		"support_fight":
			# Temporary tactical task: the site label stays for restore, the
			# target is the teammate's fight. T keeps a role its objective gate
			# accepts; CT keeps the defend role.
			objective_role = "support" if String(actor.get("team")) == "T" else "defend_site"
		_:
			objective_role = "defend_site"
			plant_site_label = site
	tactical_reason = "团队计划 v%d：%s" % [plan_version, role]

func set_team_economy(team_money_value: int, loss_streak_value: int, team_size_value: int = 3) -> void:
	team_money = maxi(0, team_money_value)
	_economy_team_size = clampi(team_size_value, 3, 5)
	team_loss_streak = maxi(0, loss_streak_value)
	if team_money >= 3000 * _economy_team_size:
		economy_mode = "force"
	elif team_money >= 1500 * _economy_team_size:
		economy_mode = "half"
	else:
		economy_mode = "eco"

func set_c4_device(device: Node3D) -> void:
	_c4_device = device
	_refresh_c4_knowledge()

func set_defuse_kit(has_kit: bool) -> void:
	has_defuse_kit = has_kit

func set_ai_combat_enabled(enabled_combat: bool) -> void:
	combat_enabled = enabled_combat
	if not enabled_combat and actor != null:
		actor.call("set_ai_scoped", false)

func notify_teammate_report(world_position: Vector3, enemy_team: String) -> void:
	if actor == null or not enabled:
		return
	_perception.report(world_position, enemy_team, String(actor.get("team")))

func get_objective_snapshot() -> Dictionary:
	return {
		"role": objective_role,
		"target": objective_target,
		"site": plant_site_label,
		"carrier": bomb_carrier,
		"interacting": _bomb_interacting,
		"interaction_type": _bomb_interaction_type,
		"defuse_kit": has_defuse_kit,
		"teammate_reports": _perception.teammate_reports.size(),
	}

func get_weapon_pickup_record(prefer_primary: bool = false) -> Dictionary:
	var selected := _current_weapon_id
	if prefer_primary:
		selected = primary_weapon_id if _weapon_is_owned(primary_weapon_id) else secondary_weapon_id
		if selected == "knife" or not _weapon_is_owned(selected):
			return {}
	return {
		"weapon_id": selected,
		"slot_index": int(WEAPON_PROFILES.get(selected, {}).get("slot", 0)),
		"ammo_in_mag":
		ammo_in_mag if selected == _current_weapon_id else int(_weapon_ammo.get(selected, 0)),
		"ammo_reserve": int(_weapon_reserve.get(selected, 0)),
	}

func export_weapon_inventory() -> Dictionary:
	var ammo := _weapon_ammo.duplicate()
	ammo[_current_weapon_id] = ammo_in_mag
	return {"owned": _weapon_owned.duplicate(), "ammo": ammo, "reserve": _weapon_reserve.duplicate()}

func get_snapshot() -> Dictionary:
	return {
		"enabled": enabled,
		"state": State.keys()[state],
		"ammo": ammo_in_mag,
		"ammo_reserve": int(_weapon_reserve.get(_current_weapon_id, 0)),
		"shots": _shot_count,
		"weapon_id": _current_weapon_id,
		"scoped": bool(actor.get("ai_scoped")) if actor != null else false,
		"inventory": export_weapon_inventory(),
		"weapon_slot": int(WEAPON_PROFILES.get(_current_weapon_id, {}).get("slot", 0)),
		"burst_size": _burst_size,
		"spray_decision": _spray_decision,
		"view_mode": _view.mode,
		"view_yaw": _view.yaw,
		"view_scan": _view.scan_enabled,
		"observation_style": _view.observation_style,
		"attention_target": _view.attention_target,
		"space_class": (
			String(_map_semantics.sample(actor.global_position).get("space_class", "room"))
			if actor != null else "room"
		),
		"route_points": _route_points.size(),
		"navigation_nodes": _navigation.points.size(),
		"navigation_links": _navigation.link_count,
		"navigation_path_nodes": maxi(0, _navigation_path.size() - _navigation_path_index),
		"active_navigation_link": _active_navigation_link.duplicate(true),
		"stuck_seconds": _no_progress_seconds,
		"stuck_recoveries": _stuck_recoveries,
		"local_avoidance_mode": local_avoidance_mode,
		"avoidance_maneuver": _avoidance_maneuver,
		"avoidance_activations": _avoidance_activations,
		"route_replans": _navigation_state.replans,
		"route_attempts": _navigation_state.progress.attempts,
		"route_stalled_seconds": _navigation_state.progress.stalled_seconds,
		"route_blocked": _navigation_state.is_blocked(),
		"navigation_destination": _navigation_destination,
		"recovering": _recovery_seconds > 0.0,
		"last_known_position": _perception.last_known_position,
		"heard_seconds": _perception.heard_seconds,
		"target_visible_seconds": _perception.visible_seconds,
		"damage_count": _perception.damage_count,
		"damage_seconds": _perception.damage_seconds,
		"damage_position": _perception.damage_position,
		"perception": _perception.snapshot(),
		"hold_angle_seconds": _hold_angle_timer,
		"dodges": _dodge_count,
		"crouches": _crouch_count,
		"retreating": _retreat_seconds > 0.0,
		"danger_events": _perception.danger_events.size(),
		"equip_seconds": _equip_seconds,
		"objective_role": objective_role,
		"objective_target": objective_target,
		"bomb_carrier": bomb_carrier,
		"defuse_kit": has_defuse_kit,
		"bomb_interacting": _bomb_interacting,
		"teammate_reports": _perception.teammate_reports.size(),
		"money": ai_money,
		"grenades": grenade_counts.duplicate(true),
		"recoil_compensation": recoil_compensation,
		"recoil_compensated_shots": _recoil_compensated_shots,
		"grenade_cooldown": _grenade_cooldown,
		"economy_mode": economy_mode,
		"purchase_reason": purchase_reason,
		"tactical_reason": tactical_reason,
		"purchases": purchase_receipt.duplicate(true),
		"saving_gun": save_gun_active,
		"team_money": team_money,
		"team_loss_streak": team_loss_streak,
		"utility_decisions": utility_decisions,
		"decision_action": _decision_action,
		"decision_intent": _decision_intent,
		"decision_dwell": _decision_dwell,
		"decision_switches": _decision_switches,
		"profile": bot_profile.duplicate(true),
		"weapon_preference": weapon_preference.duplicate(),
		"perception_scans": _perception_scans,
		"decision_evaluations": _decision_evaluations,
		"perception_hz": perception_hz,
		"decision_hz": decision_hz,
		"executed_action": _executed_action,
		"executed_state": _executed_state,
		"behavior_switches": _behavior_switches,
		"blocked_total_seconds": _navigation_state.blocked_total_seconds,
		"blocked_point_marks": _navigation_state.blocked_point_marks,
		"blocked_point_expiries": _navigation_state.blocked_point_expiries,
		"blocked_point_clears": _navigation_state.blocked_point_clears,
		"blocked_repeat_cycles": _navigation_state.blocked_repeat_cycles,
		"team_navigation_blocked": team_navigation_blocked,
		"execution": _executor.snapshot(),
		"execution_failures": _execution_failures.duplicate(true),
		"plan_stale_count": _plan_stale_count,
		"last_execution_result": _last_execution_result.duplicate(true),
		"execution_successes": _execution_successes,
		"decision": _last_decision,
		"learned_move_enabled": learned_move_enabled,
		"learned_fallbacks": _learned_fallbacks,
		"learned_actions_applied": _learned_actions_applied,
		"learned_fallback_seconds": _learned_fallback_seconds,
		"move_intent": _move_intent.duplicate(true),
	}

func reset_runtime() -> void:
	ammo_in_mag = magazine_size
	_reset_runtime()

func _reset_runtime() -> void:
	_sim_time = 0.0
	_view_combat_priority = false
	_acquire_started_at = -1.0
	_damage_response_at = -1.0
	_plan_change_at = -1.0
	_perception_accum = 0.0
	_decision_accum = 0.0
	_schedule_initialized = false
	_perception_phase = 0.0
	_decision_phase = 0.0
	_decision_force_pending = false
	_decision_force_cooldown = 0.0
	_last_damage_count = 0
	_last_plan_version_seen = 0
	_decision_last_visible_target = 0
	_perception_scans = 0
	_decision_evaluations = 0
	_decision_travel_origin = Vector3.INF
	_decision_travel_position = Vector3.INF
	_decision_travel_until = -1.0
	_decision_travel_seconds = INF
	_decision_action = ""
	_decision_intent = ""
	behavior_override_enabled = false
	_behavior_override_action = ""
	_decision_dwell = 0.0
	_decision_switches = 0
	_decision_avoid_key = ""
	_decision_avoid_seconds = 0.0
	_last_decision = {}
	_executed_action = ""
	_executed_state = "HOLD"
	_behavior_switches = 0
	_navigation_state.blocked_total_seconds = 0.0
	_unreachable_seconds = 0.0
	team_navigation_blocked = false
	_executor.reset()
	_execution_failures.clear()
	_plan_stale_count = 0
	_last_execution_result.clear()
	_execution_successes = 0
	_learned_action = -1
	_learned_fallback_seconds = 0.0
	_learned_no_progress_seconds = 0.0
	_learned_last_position = Vector3.INF
	_learned_fallbacks = 0
	_learned_actions_applied = 0
	_move_intent = {"kind": "stay", "direction": Vector3.ZERO, "speed": 0.0, "active": false}
	_c4_direct_seconds = 0.0
	_c4_direct_allowed = false
	_c4_direct_target = Vector3.INF
	_c4_direct_start = Vector3.INF
	if actor != null:
		actor.call("set_ai_scoped", false)
		actor.call("set_ai_walking", false)
	purchase_receipt.clear()
	purchase_reason = "等待队伍预算"
	state = State.HOLD
	_target = null
	_perception.reset()
	_watch_time = 0.0
	_watch_yaw = actor.rotation.y if actor != null else 0.0
	if actor != null:
		_view.reset(_watch_yaw)
	_map_semantics.reset()
	_combat.reset_runtime()
	_navigation_path.clear()
	_navigation_path_index = 0
	_navigation_destination = Vector3.INF
	_repath_seconds = 0.0
	_active_navigation_link.clear()
	_last_progress_position = actor.global_position if actor != null else Vector3.ZERO
	_no_progress_seconds = 0.0
	_recovery_seconds = 0.0
	_recovery_direction = Vector3.ZERO
	_recovery_flip = false
	_stuck_recoveries = 0
	_avoidance_stuck_ticks = 0
	_avoidance_side_sign = 0
	_avoidance_side_hold = 0
	_avoidance_last_position = actor.global_position if actor != null else Vector3.INF
	_avoidance_maneuver = "direct"
	_avoidance_activations = 0
	_avoidance_cached_direction = Vector3.ZERO
	_avoidance_cached_speed_scale = 1.0
	_avoidance_cached_wait = false
	_avoidance_cached_desired_sector = -1
	_avoidance_cache_ticks = 0
	_navigation_state.reset()
	_rotated_site = false
	tactical_reason = "执行出生分工"
	_reset_weapon_ammo()
	_spray_decision = "burst"
	_dodge_timer = _rng.randf_range(dodge_interval * 0.5, dodge_interval)
	_dodge_active = 0.0
	_dodge_direction = Vector3.ZERO
	_dodge_count = 0
	_dodge_flip = false
	_crouch_timer = 0.0
	_crouch_active = 0.0
	_crouch_count = 0
	_hold_angle_timer = 0.0
	_retreat_seconds = 0.0
	_retreat_target = Vector3.ZERO
	objective_role = ""
	objective_target = Vector3.INF
	plant_site_label = ""
	bomb_carrier = false
	team_order_active = false
	team_order_role = ""
	team_order_site = ""
	team_order_target = Vector3.INF
	team_order_version = 0
	team_order_reason = ""
	save_order_active = false
	_c4_known_position = Vector3.INF
	_c4_known_state = ""
	_bomb_interacting = false
	_bomb_interaction_type = ""
	grenade_counts = {"he_grenade": 0, "flash_grenade": 0, "smoke_grenade": 0, "fire_grenade": 0}
	_grenade_cooldown = 0.0
	_purchased_this_round = false
	_smoke_thrown_for_objective = false
	_flash_thrown_for_target = 0
	_he_thrown_for_target = 0
	economy_mode = "force"
	save_gun_active = false
	team_money = -1
	team_loss_streak = 0


func _should_self_defend() -> bool:
	if _target == null or not is_instance_valid(_target):
		return false
	if actor.global_position.distance_to(_target.global_position) > self_defense_range_meters:
		return false
	if _current_weapon_id == "knife":
		return true
	return ammo_in_mag > 0 or int(_weapon_reserve.get(_current_weapon_id, 0)) > 0


func _tick_engage(delta: float) -> void:
	var profile_began := Time.get_ticks_usec() if AiProfile.enabled else 0
	_tick_engage_impl(delta)
	if AiProfile.enabled:
		AiProfile.count("combat.engage_calls")
		AiProfile.add_usec("combat.engage_usec", Time.get_ticks_usec() - profile_began)


func _tick_engage_impl(delta: float) -> void:
	# Quiet belongs to the navigation edge, not a persistent combat posture.
	# Combat strafe/knife pursuit can bypass _stop(), so clear it on transition.
	actor.call("set_ai_walking", false)
	if _target == null:
		return
	var health_ratio := float(int(actor.get("current_health"))) / maxf(float(int(actor.get("max_health"))), 1.0)
	if health_ratio <= retreat_health_ratio:
		state = State.RETREAT
		_retreat_seconds = 1.2
		_retreat_target = _pick_retreat_target(_target.global_position)
		return
	var target_point: Vector3 = _target.global_position + Vector3.UP * 0.18
	var distance := actor.global_position.distance_to(_target.global_position)
	_aim_at(target_point, delta, aim_tracking_time)
	var plan := _resolve_combat_plan(distance)
	_burst_size = int(plan.get("size", 3))
	_next_burst_pause = float(plan.get("pause", 0.45))
	_update_combat_stance(delta)
	# Replace the route posture before any strafe/pursuit speed is resolved.
	# The combat timer still owns an explicitly chosen combat crouch.
	actor.call("set_ai_crouching", _crouch_active > 0.0)
	_update_dodge(delta)
	_update_weapon_selection(distance)
	actor.call("set_ai_scoped", _current_weapon_id == "sniper")
	_maybe_throw_combat_grenade(_target)
	if _current_weapon_id == "knife":
		_dodge_active = 0.0
		_dodge_timer = maxf(_dodge_timer, dodge_interval + _rng.randf_range(0.0, 0.55))
		if distance > 1.8:
			var approach := _target.global_position - actor.global_position
			approach.y = 0.0
			_issue_ai_navigation(approach.normalized(), move_speed * 0.7, actor.global_position.y, delta, "knife_approach")
		else:
			_stop(delta)
		actor.call("set_ai_crouching", _crouch_active > 0.0)
	else:
		if _dodge_active > 0.0:
			_strafe_dodge(delta)
		else:
			_stop(delta)
			actor.call("set_ai_crouching", _crouch_active > 0.0)
	if _equip_seconds > 0.0:
		_equip_seconds = maxf(0.0, _equip_seconds - delta)
		return
	if Vector2(actor.velocity.x, actor.velocity.z).length() > 0.42:
		return
	if _current_weapon_id != "knife" and ammo_in_mag <= 0:
		# Weapon selection already handled the secondary/knife fallback. Here the
		# only legal outcomes are a reload or the safety exit.
		if int(_weapon_reserve.get(_current_weapon_id, 0)) <= 0:
			tactical_reason = "弹药耗尽，使用战术刀或寻找可用掉落武器"
			if has_knife:
				_switch_to_weapon("knife")
			else:
				_begin_save_gun(delta)
			return
		state = State.RELOAD
		_combat.start_reload(float(_current_profile().get("reload", reload_duration)))
		return
	var forward: Vector3 = -actor.global_transform.basis.z
	var eye_position := actor.call("get_eye_position") as Vector3
	var aim_direction: Vector3 = (target_point - eye_position).normalized()
	var planar_aim := Vector3(aim_direction.x, 0.0, aim_direction.z).normalized()
	if forward.dot(planar_aim) < cos(deg_to_rad(3.2)):
		return
	if _shot_cooldown > 0.0 or _burst_pause > 0.0:
		return
	_fire_shot(target_point)

func _fire_shot(target_point: Vector3) -> void:
	if float(actor.call("get_flash_intensity")) > 0.05:
		return
	var profile := _current_profile()
	var profile_began := Time.get_ticks_usec() if AiProfile.enabled else 0
	var event := _combat.fire(
		actor,
		target_point,
		profile,
		float(profile.get("max_range", view_distance)),
		recoil_compensation,
		_rng,
		rifle_damage,
		String(profile.get("label", "AI步枪")),
		int(profile.get("slot", 0))
	)
	if AiProfile.enabled:
		AiProfile.count("combat.shots")
		AiProfile.add_usec("combat.fire_usec", Time.get_ticks_usec() - profile_began)
	if event.is_empty():
		return
	if AiProfile.enabled and _acquire_started_at >= 0.0:
		AiProfile.add_sample("combat.acquire_to_shot_seconds", maxf(0.0, _sim_time - _acquire_started_at))
		_acquire_started_at = -1.0
	actor.call("emit_ai_shot", event.get("shot", {}), event.get("origin", Vector3.ZERO))
	if bool(event.get("record_danger", false)):
		record_dynamic_danger(event.get("origin", Vector3.ZERO), 0.4)

func _tick_reload(delta: float) -> void:
	_stop(delta)
	if _combat.tick_reload(delta, _current_profile(), magazine_size):
		state = State.ACQUIRE

func _tick_hold_angle(delta: float) -> void:
	_stop(delta)
	_aim_at(_perception.last_known_position, delta, aim_tracking_time)
	_hold_angle_timer = maxf(0.0, _hold_angle_timer - delta)
	if _hold_angle_timer <= 0.0:
		state = State.HOLD

func _tick_retreat(delta: float) -> void:
	_retreat_seconds = maxf(0.0, _retreat_seconds - delta)
	if _target != null:
		var aim_point: Vector3 = _perception.last_known_position
		if float(actor.call("get_flash_intensity")) <= 0.05:
			aim_point = _target.global_position
		_aim_at(aim_point + Vector3.UP * 0.18, delta, aim_tracking_time)
	if _retreat_seconds <= 0.0:
		state = State.HOLD
		_stop(delta)
		return
	if actor.global_position.distance_to(_retreat_target) <= 1.2:
		_stop(delta)
	else:
		_move_toward(_retreat_target, delta)
	if (
		_target != null
		and ammo_in_mag > 0
		and _shot_cooldown <= 0.0
		and _burst_pause <= 0.0
		and Vector2(actor.velocity.x, actor.velocity.z).length() <= 0.42
	):
		_fire_shot(_target.global_position + Vector3.UP * 0.18)

func _should_save_gun() -> bool:
	if not save_gun_enabled or economy_mode != "eco" or RoundManager.state != RoundManager.RoundState.LIVE:
		return false
	if int(actor.get("current_health")) > 45:
		return false
	var team_name := String(actor.get("team"))
	if team_name == "T" and bomb_carrier:
		return false
	if team_name == "CT" and RoundManager.state == RoundManager.RoundState.BOMB_PLANTED:
		return false
	return true

func _begin_save_gun(delta: float) -> void:
	save_gun_active = true
	state = State.RETREAT
	_retreat_seconds = maxf(_retreat_seconds, 2.0)
	if not _retreat_target.is_finite() or actor.global_position.distance_to(_retreat_target) <= 1.5:
		_retreat_target = _pick_save_gun_target()
	_tick_retreat(delta)

func _pick_save_gun_target() -> Vector3:
	var backward := actor.global_transform.basis.z * 5.0
	backward.y = 0.0
	return actor.global_position + backward

func _should_run_bomb_objective() -> bool:
	if objective_role.is_empty() or not objective_target.is_finite():
		return false
	var team_name := String(actor.get("team"))
	if team_name == "T":
		return (
			(
				RoundManager.state
				in [RoundManager.RoundState.LIVE, RoundManager.RoundState.BOMB_PLANTED]
			)
			and objective_role in ["plant", "support", "diversion"]
		)
	if team_name == "CT":
		return RoundManager.state in [RoundManager.RoundState.LIVE, RoundManager.RoundState.BOMB_PLANTED] and objective_role in ["defend_site", "retake", "defuse"]
	return false

func _tick_bomb_objective(delta: float) -> void:
	var team_name := String(actor.get("team"))
	if team_name == "T":
		_tick_t_side_objective(delta)
	else:
		_tick_ct_side_objective(delta)

func _tick_t_side_objective(delta: float) -> void:
	if RoundManager.state == RoundManager.RoundState.BOMB_PLANTED:
		tactical_reason = "炸弹已安装，守住爆点"
		_move_to_or_hold(
			delta, _c4_known_position if _c4_known_position.is_finite() else objective_target, true
		)
		return
	if not bomb_carrier and RoundManager.bomb_carried == false and _try_pick_up_c4():
		bomb_carrier = true
		RoundManager.bomb_carried = true
	_maybe_throw_objective_smoke()
	if not bomb_carrier:
		if not RoundManager.bomb_carried and _c4_known_state == "dropped" and _is_c4_recoverer():
			tactical_reason = "回收掉落的C4"
			_move_to_or_hold(delta, _c4_known_position + Vector3.UP * 0.82, false, true)
			return
		_move_to_or_hold(delta, objective_target, true)
		return
	if not objective_target.is_finite():
		_stop(delta)
		return
	if (
		not team_order_active
		and not _rotated_site
		and alternate_site_target.is_finite()
		and RoundManager.time_remaining > 40.0
	):
		for report in _perception.teammate_reports:
			if (
				(report.position as Vector3).distance_to(objective_target) < 10.0
				and actor.global_position.distance_to(objective_target) > 12.0
			):
				objective_target = alternate_site_target
				plant_site_label = alternate_site_label
				_rotated_site = true
				tactical_reason = "目标爆点收到敌情，携弹转点"
				break
	_move_to_or_hold(delta, objective_target)
	if (
		actor.global_position.distance_to(objective_target) <= plant_radius_meters
		and not RoundManager.is_objective_interacting()
		and RoundManager.bomb_carried
	):
		_begin_plant()

func _tick_ct_side_objective(delta: float) -> void:
	if save_order_active:
		tactical_reason = "团队计划：剩余时间不够回防，保枪"
		_begin_save_gun(delta)
		return
	var bomb_planted := RoundManager.state == RoundManager.RoundState.BOMB_PLANTED
	if bomb_planted:
		if RoundManager.time_remaining < (5.0 if has_defuse_kit else 10.0):
			tactical_reason = "剩余时间不足完整拆弹，保枪撤离"
			_begin_save_gun(delta)
			return
		var destination := _c4_known_position if _c4_known_position.is_finite() else objective_target
		_move_to_or_hold(delta, destination)
		if (
			_c4_device != null
			and is_instance_valid(_c4_device)
			and actor.global_position.distance_to(_c4_device.global_position) <= defuse_radius_meters
			and not RoundManager.is_objective_interacting()
		):
			_begin_defuse()
	else:
		_move_to_or_hold(delta, objective_target, true)

func _tick_team_support(delta: float) -> bool:
	# Teammate positions and actual radio reports only; never query hidden enemies.
	if RoundManager.state != RoundManager.RoundState.LIVE:
		return false
	if team_order_active and team_order_role == "support_fight":
		# The temporary support task owns the destination; do not overwrite it
		# with the carrier-follow rule.
		return false
	if String(actor.get("team")) == "T":
		if bomb_carrier or (not RoundManager.bomb_carried and _c4_known_state == "dropped"):
			return false
		if team_order_active and team_order_role == "diversion":
			# The plan keeps one or more attackers at the old site as a
			# diversion; the late follow-carrier rule must not collapse them.
			return false
		for teammate in actor.get_tree().get_nodes_in_group("combat_actors"):
			if teammate == actor or teammate.get("team") != "T" or bool(teammate.get("is_dead")):
				continue
			var brain := teammate.get_node_or_null("TacticalBotBrain")
			if brain == null or not bool(brain.get("bomb_carrier")):
				continue
			if (
				team_order_active
				and String(brain.get("plant_site_label")) != team_order_site
			):
				return false
			if objective_role == "support" or RoundManager.time_remaining < 80.0:
				objective_target = brain.get("objective_target")
				plant_site_label = String(brain.get("plant_site_label"))
				tactical_reason = "跟随携弹队友协同进点"
				var destination: Vector3 = teammate.global_position
				if actor.global_position.distance_to(destination) < 4.0:
					destination = objective_target
				_move_to_or_hold(delta, destination, true)
				return true
	elif not _perception.teammate_reports.is_empty():
		if team_order_active:
			# The plan owns the strategic target; chasing an individual report
			# here is exactly the double-writer conflict R59-A is removing.
			return false
		tactical_reason = "根据队友报点转点补枪"
		_move_to_or_hold(delta, _perception.nearest_report(), true)
		return true
	return false

func _move_to_or_hold(
	delta: float, destination: Vector3, formation_hold: bool = false, c4_recovery: bool = false
) -> void:
	if not destination.is_finite():
		_stop(delta)
		return
	var arrival_radius := 1.2
	if formation_hold and actor.global_position.distance_to(destination) < 2.5:
		for teammate in actor.get_tree().get_nodes_in_group("combat_actors"):
			if teammate == actor or bool(teammate.get("is_dead")) or teammate.get("team") != actor.get("team"):
				continue
			if actor.global_position.distance_to(teammate.global_position) < 1.4 and teammate.global_position.distance_to(destination) < 2.5:
				arrival_radius = 2.5
				break
	if actor.global_position.distance_to(destination) <= arrival_radius:
		if formation_hold and _yield_to_passing_teammate(delta, destination):
			return
		_stop(delta)
		if not (_view.observation_style != "" and _view_combat_priority):
			_view_updated_this_tick = true
			_view.idle(_watch_yaw, delta, _view_context())
	else:
		_watch_time = 0.0
		_move_toward(destination, delta, c4_recovery)

func _yield_to_passing_teammate(delta: float, hold_position: Vector3) -> bool:
	for teammate in actor.get_tree().get_nodes_in_group("combat_actors"):
		if teammate == actor or bool(teammate.get("is_dead")) or teammate.get("team") != actor.get("team"):
			continue
		var offset: Vector3 = actor.global_position - teammate.global_position
		offset.y = 0.0
		if offset.length() > 1.5:
			continue
		var brain: Node = teammate.get_node_or_null("TacticalBotBrain")
		if brain == null or not bool(brain.get("enabled")):
			continue
		if int(brain.get("state")) not in [State.OBJECTIVE, State.INVESTIGATE, State.RETREAT, State.PATROL]:
			continue
		var destination: Vector3 = brain.get("_navigation_destination")
		if not destination.is_finite() or destination.distance_to(hold_position) < 3.0:
			continue
		if teammate.global_position.distance_to(destination) <= 2.5:
			continue
		var path: Array = brain.get("_navigation_path")
		var path_index: int = brain.get("_navigation_path_index")
		if path_index >= path.size():
			continue
		var navigation: BotNavigationModel = brain.get("_navigation")
		var travel: Vector3 = navigation.points[int(path[path_index])] - teammate.global_position
		travel.y = 0.0
		if travel.length_squared() < 0.01 or offset.dot(travel.normalized()) < -0.3:
			continue
		var side: Vector3 = travel.normalized().rotated(Vector3.UP, PI * 0.5)
		if side.dot(offset) < 0.0:
			side = -side
		for direction in [side, -side]:
			if (actor.global_position + direction * 0.5).distance_to(hold_position) > 3.5:
				continue
			if not bool(actor.call("ai_motion_blocked", direction * 0.5)):
				_issue_ai_navigation(direction, move_speed * 0.55, actor.global_position.y, delta, "yield")
				return true
	return false

func _try_pick_up_c4() -> bool:
	if _c4_device == null or not is_instance_valid(_c4_device):
		return false
	if not bool(_c4_device.call("can_pick_up", actor.global_position, "T")):
		return false
	return bool(_c4_device.call("pick_up", "T", actor.get_instance_id()))

func _begin_plant() -> void:
	if _c4_device == null or not is_instance_valid(_c4_device):
		return
	if not RoundManager.begin_plant(plant_site_label, "T", "ai", actor, _c4_device):
		return
	_bomb_interacting = true
	_bomb_interaction_type = "plant"


func _begin_defuse() -> void:
	if _c4_device == null or not is_instance_valid(_c4_device):
		return
	if not RoundManager.begin_defuse("CT", has_defuse_kit, "ai", actor, _c4_device):
		return
	_bomb_interacting = true
	_bomb_interaction_type = "defuse"


func _tick_bomb_interaction(delta: float) -> void:
	_stop(delta)
	if not RoundManager.is_interaction_owned_by(actor):
		_bomb_interacting = false
		_bomb_interaction_type = ""
		return
	var still_valid := false
	if _bomb_interaction_type == "plant":
		still_valid = (
			actor.global_position.distance_to(objective_target) <= plant_radius_meters
			and RoundManager.bomb_carried
		)
	elif _bomb_interaction_type == "defuse":
		still_valid = (
			_c4_device != null
			and is_instance_valid(_c4_device)
			and (
				actor.global_position.distance_to(_c4_device.global_position)
				<= defuse_radius_meters
			)
		)
	var completed := RoundManager.tick_objective_interaction(delta, still_valid, actor)
	if completed:
		if (
			_bomb_interaction_type == "plant"
			and _c4_device != null
			and is_instance_valid(_c4_device)
		):
			_c4_device.call(
				"plant_at", actor.global_position - Vector3(0.0, 0.82, 0.0), plant_site_label
			)
			bomb_carrier = false
			RoundManager.bomb_carried = false
		elif (
			_bomb_interaction_type == "defuse"
			and _c4_device != null
			and is_instance_valid(_c4_device)
		):
			_c4_device.call("set_carried", "CT")
		_bomb_interacting = false
		_bomb_interaction_type = ""
	elif not still_valid:
		RoundManager.cancel_objective_interaction(actor)
		_bomb_interacting = false
		_bomb_interaction_type = ""


func _cancel_owned_objective() -> void:
	if not _bomb_interacting:
		return
	RoundManager.cancel_objective_interaction(actor)
	_bomb_interacting = false
	_bomb_interaction_type = ""


func _refresh_c4_knowledge() -> void:
	if _c4_device == null or not is_instance_valid(_c4_device):
		return
	var device_state := String(_c4_device.get("device_state"))
	_c4_known_state = device_state
	if device_state in ["planted", "dropped"]:
		_c4_known_position = _c4_device.global_position
	else:
		for key in ["recovery_actor", "recovery_retry_frame"]:
			if _c4_device.has_meta(key):
				_c4_device.remove_meta(key)

func _has_c4_recovery_route() -> bool:
	return is_finite(_c4_recovery_cost())

func _c4_recovery_cost(recovery_position: Vector3 = Vector3.INF) -> float:
	var profile_began := Time.get_ticks_usec() if AiProfile.enabled else 0
	var result := _c4_recovery_cost_impl(recovery_position)
	if AiProfile.enabled:
		AiProfile.count("navigation.c4_recovery_cost_calls")
		AiProfile.add_usec("navigation.c4_recovery_cost_usec", Time.get_ticks_usec() - profile_began)
	return result


func _c4_recovery_cost_impl(recovery_position: Vector3 = Vector3.INF) -> float:
	# Keep the existing local/no-graph behavior; a graph path is only a coarse
	# qualification, not proof of the final physical approach to the dropped item.
	var destination := (
		recovery_position if recovery_position.is_finite() else _c4_known_position
	) + Vector3.UP * 0.82
	var direct_distance := actor.global_position.distance_to(destination)
	if (
		_navigation.points.is_empty()
		or direct_distance <= 2.2
	):
		return direct_distance
	var path: Array[int] = _navigation.find_path(
		_navigation.nearest_index(actor.global_position),
		_navigation.nearest_index(destination),
		_perception.danger_events
	)
	if path.is_empty():
		return INF
	var cost := actor.global_position.distance_to(_navigation.points[path[0]])
	cost += _navigation.points[path[-1]].distance_to(destination)
	for index in range(1, path.size()):
		var previous := path[index - 1]
		var current := path[index]
		var link := _navigation.find_link(previous, current, _perception.danger_events)
		if link.is_empty():
			return INF
		cost += _navigation.edge_cost(previous, current, link, _perception.danger_events)
	return cost

func _is_c4_recoverer() -> bool:
	if not is_instance_valid(_c4_device) or _c4_known_state != "dropped":
		return false
	var recoverer: CharacterBody3D = null
	if _c4_device.has_meta("recovery_actor"):
		var reference := _c4_device.get_meta("recovery_actor") as WeakRef
		recoverer = reference.get_ref() as CharacterBody3D
		if is_instance_valid(recoverer) and bool(recoverer.get("is_dead")):
			recoverer = null
		elif (
			is_instance_valid(recoverer)
			and (
				float(recoverer.get_node("TacticalBotBrain").get("_route_blocked_seconds")) > 0.0
				or bool(recoverer.get_node("TacticalBotBrain").get("_navigation_unreachable"))
			)
		):
			recoverer = null
	if not is_instance_valid(recoverer):
		if Engine.get_physics_frames() < int(_c4_device.get_meta("recovery_retry_frame", 0)):
			return false
		var best_cost := INF
		for candidate in actor.get_tree().get_nodes_in_group("combat_actors"):
			if not candidate is CharacterBody3D or bool(candidate.get("is_dead")) or String(candidate.get("team")) != "T":
				continue
			var brain := candidate.get_node("TacticalBotBrain")
			if float(brain.get("_route_blocked_seconds")) > 0.0:
				continue
			if not bool(brain.get("enabled")) or String(brain.get("objective_role")) not in ["plant", "support", "diversion"]:
				continue
			# Use the same danger/traversal weights as the candidate's navigation.
			# Only elect once; a valid existing lease is never churned by new scores.
			var cost := float(brain.call("_c4_recovery_cost", _c4_known_position))
			if cost < best_cost:
				best_cost = cost
				recoverer = candidate
		if recoverer != null:
			_c4_device.set_meta("recovery_actor", weakref(recoverer))
		else:
			_c4_device.remove_meta("recovery_actor")
			# Bound failed elections across the entire squad, not once per actor.
			_c4_device.set_meta(
				"recovery_retry_frame",
				Engine.get_physics_frames() + maxi(1, Engine.physics_ticks_per_second / 2)
			)
	return recoverer == actor

func _tick_freeze_purchase() -> void:
	if _purchased_this_round:
		return
	_purchased_this_round = true
	var economy_money := ai_money if team_money < 0 else team_money
	var force_threshold := 3000 * _economy_team_size if team_money >= 0 else 4200
	var half_threshold := 1500 * _economy_team_size if team_money >= 0 else 1800
	if economy_money >= force_threshold:
		economy_mode = "force"
	elif economy_money >= half_threshold:
		economy_mode = "half"
	else:
		economy_mode = "eco"
	if economy_mode == "eco":
		purchase_reason = "队伍经济不足，保存资金"
		return
	var role_index := int(actor.get_meta("squad_role_index", -1))
	var chosen := "rifle"
	if role_index >= 0:
		if economy_mode == "half" or ai_money < 2700:
			chosen = (
				"shotgun"
				if role_index == 0 and actor.get("team") == "CT" and team_loss_streak >= 2
				else "smg"
			)
		elif role_index == 2 and ai_money >= 5750 and economy_money >= 5500 * _economy_team_size:
			chosen = "sniper"
		elif role_index == 0 and actor.get("team") == "CT" and _route_points.size() > 1:
			if _route_points[0].distance_to(_route_points[-1]) < 20.0:
				chosen = "shotgun"
	# Independent weapon preference: override the role default only with an
	# affordable primary, respecting the existing half-buy price cap.
	if not weapon_preference.is_empty():
		var budget_cap := 1000000
		if economy_mode != "force":
			budget_cap = int(Catalog.PRICES[chosen])
		for preferred in weapon_preference:
			if preferred not in Catalog.PRIMARY:
				continue
			var preferred_price := int(Catalog.PRICES.get(preferred, 1000000))
			if ai_money >= preferred_price and preferred_price <= budget_cap:
				chosen = preferred
				break
	if primary_weapon_id not in Catalog.PRIMARY or not _weapon_has_supply(primary_weapon_id):
		var price: int = Catalog.PRICES[chosen]
		if ai_money >= price:
			_spend(chosen, price)
			for primary in Catalog.PRIMARY:
				_weapon_owned[primary] = false
			_weapon_owned[chosen] = true
			_weapon_ammo[chosen] = int(WEAPON_PROFILES[chosen].magazine)
			_weapon_reserve[chosen] = int(WEAPON_PROFILES[chosen].reserve)
			primary_weapon_id = chosen
			actor.set("equipped_weapon_id", chosen)
			if chosen == _current_weapon_id:
				ammo_in_mag = int(_weapon_ammo[chosen])
				_equip_seconds = float(WEAPON_PROFILES[chosen].equip)
			else:
				_switch_to_weapon(chosen)
			purchase_reason = "按队伍预算与分工购买" if role_index >= 0 else "优先补齐主武器"
		else:
			purchase_reason = "个人资金不足，保留现有武器"
	var armor_cost := ceili(float(100 - int(actor.get("current_armor"))) * 6.5)
	if economy_mode == "force" and armor_cost > 0 and ai_money >= armor_cost:
		_spend("armor", armor_cost)
		actor.set("current_armor", 100)
	if economy_mode == "force" and not bool(actor.get("has_helmet")) and ai_money >= 350:
		_spend("helmet", 350)
		actor.set("has_helmet", true)
	var team_name := String(actor.get("team"))
	if (
		team_name == "CT"
		and not has_defuse_kit
		and ai_money >= 400
		and (role_index < 0 or role_index % 2 == 0)
	):
		_spend("defuse_kit", 400)
		has_defuse_kit = true
		actor.call("set_ai_defuse_kit", true)
	var grenades: Array[String] = []
	if economy_mode == "force":
		grenades.append("smoke_grenade")
		grenades.append("fire_grenade" if role_index == 0 else "flash_grenade")
	elif team_name == "CT" and ai_money >= 300:
		grenades.append("smoke_grenade")
	for kind in grenades:
		var price: int = Catalog.PRICES[kind]
		if int(grenade_counts.get(kind, 0)) == 0 and ai_money >= price:
			_spend(kind, price)
			grenade_counts[kind] = 1

func _spend(kind: String, price: int) -> void:
	ai_money -= price
	purchase_receipt.append({"item": kind, "price": price, "remaining": ai_money})

func _apply_configured_grenades(record: Dictionary) -> void:
	var grenade_variant: Variant = record.get("aiGrenades", {})
	if not grenade_variant is Dictionary:
		return
	var configured := grenade_variant as Dictionary
	for kind in grenade_counts:
		if configured.has(kind):
			grenade_counts[kind] = clampi(int(configured.get(kind, 0)), 0, 4)

func _try_pickup_weapon_nearby() -> bool:
	var tree := actor.get_tree()
	if tree == null:
		return false
	for pickup in tree.get_nodes_in_group("weapon_pickups"):
		if not pickup.has_method("can_pick_up") or not bool(pickup.call("can_pick_up", actor.global_position)):
			continue
		var record: Dictionary = pickup.get("weapon_record")
		var weapon_id := String(record.get("weapon_id", ""))
		if weapon_id not in Catalog.PRIMARY:
			continue
		if int(record.get("ammo_in_mag", 0)) + int(record.get("ammo_reserve", 0)) <= 0:
			continue
		if _weapon_is_owned(primary_weapon_id) and primary_weapon_id in Catalog.PRIMARY:
			var loaded := (
				ammo_in_mag
				if _current_weapon_id == primary_weapon_id
				else int(_weapon_ammo.get(primary_weapon_id, 0))
			)
			var usable_ammo := loaded + int(_weapon_reserve.get(primary_weapon_id, 0))
			if usable_ammo > 0 and int(Catalog.PRICES[primary_weapon_id]) >= int(Catalog.PRICES[weapon_id]):
				continue
		var old := get_weapon_pickup_record(true)
		for primary in Catalog.PRIMARY:
			_weapon_owned[primary] = false
		primary_weapon_id = weapon_id
		_weapon_owned[weapon_id] = true
		_weapon_ammo[weapon_id] = clampi(
			int(record.get("ammo_in_mag", 0)), 0, int(WEAPON_PROFILES[weapon_id].magazine)
		)
		_weapon_reserve[weapon_id] = maxi(0, int(record.get("ammo_reserve", 0)))
		if _current_weapon_id == weapon_id:
			ammo_in_mag = int(_weapon_ammo[weapon_id])
			_equip_seconds = float(WEAPON_PROFILES[weapon_id].equip)
		else:
			_switch_to_weapon(weapon_id)
		actor.set("equipped_weapon_id", weapon_id)
		if not old.is_empty() and old.get("weapon_id") in Catalog.PRIMARY:
			var dropped := preload("res://scripts/combat/WorldWeaponPickup.gd").new()
			var pickup_parent: Node = (
				tree.current_scene if tree.current_scene != null else actor.get_parent()
			)
			pickup_parent.add_child(dropped)
			dropped.configure(old, actor.global_position - Vector3.UP * 0.75)
		pickup.queue_free()
		return true
	return false

func _throw_ai_grenade(kind: String, target_position: Vector3) -> bool:
	if _grenade_cooldown > 0.0 or int(grenade_counts.get(kind, 0)) <= 0:
		return false
	var tree := actor.get_tree()
	if tree == null or tree.current_scene == null:
		return false
	var projectile := GrenadeProjectile.new()
	tree.current_scene.add_child(projectile)
	var origin := actor.call("get_eye_position") as Vector3
	var direction := (target_position - origin).normalized()
	var distance := origin.distance_to(target_position)
	var throw_speed := clampf(distance * 0.9, 8.0, 15.0)
	var flight_time := distance / maxf(throw_speed, 0.01)
	var gravity := float(ProjectSettings.get_setting("physics/3d/default_gravity"))
	var throw_arc := 0.5 * gravity * flight_time
	projectile.configure(kind, actor, origin, direction * throw_speed + Vector3.UP * throw_arc)
	grenade_counts[kind] = int(grenade_counts.get(kind, 0)) - 1
	_grenade_cooldown = 4.0
	record_dynamic_danger(origin, 0.35)
	return true

func _maybe_throw_combat_grenade(target: CharacterBody3D) -> void:
	var distance := actor.global_position.distance_to(target.global_position)
	var target_id := target.get_instance_id()
	if int(grenade_counts.get("fire_grenade", 0)) > 0 and distance >= 7.0 and distance <= 15.0:
		var safe := true
		for teammate in actor.get_tree().get_nodes_in_group("combat_actors"):
			if teammate.get("team") == actor.get("team") and not bool(teammate.get("is_dead")):
				if teammate.global_position.distance_to(target.global_position) < 4.5:
					safe = false
		for teammate in actor.get_tree().get_nodes_in_group("local_player"):
			if GameState.player_team == String(actor.get("team")) and not bool(teammate.get("is_dead")):
				if teammate.global_position.distance_to(target.global_position) < 4.5:
					safe = false
		if safe and _throw_ai_grenade("fire_grenade", target.global_position):
			_burst_pause = maxf(_burst_pause, 0.65)
			return
	if int(grenade_counts.get("flash_grenade", 0)) > 0 and distance <= 14.0 and _flash_thrown_for_target != target_id:
		_flash_thrown_for_target = target_id
		if _throw_ai_grenade("flash_grenade", target.global_position + Vector3.UP * 0.5):
			_burst_pause = maxf(_burst_pause, 0.65)
		return
	if int(grenade_counts.get("he_grenade", 0)) > 0 and distance <= 12.0 and _he_thrown_for_target != target_id:
		_he_thrown_for_target = target_id
		if _throw_ai_grenade("he_grenade", target.global_position):
			_burst_pause = maxf(_burst_pause, 0.65)

func _maybe_throw_objective_smoke() -> void:
	if _smoke_thrown_for_objective or int(grenade_counts.get("smoke_grenade", 0)) <= 0:
		return
	if not objective_target.is_finite() or actor.global_position.distance_to(objective_target) > 16.0:
		return
	var smoke_landing := actor.global_position.lerp(objective_target, 0.78)
	if _throw_ai_grenade("smoke_grenade", smoke_landing):
		_smoke_thrown_for_objective = true

func _update_combat_stance(delta: float) -> void:
	_crouch_active = maxf(0.0, _crouch_active - delta)
	if _crouch_active > 0.0:
		return
	_crouch_timer = maxf(0.0, _crouch_timer - delta)
	if _crouch_timer > 0.0:
		return
	_crouch_timer = 1.1 + _rng.randf_range(0.0, 1.0)
	if _rng.randf() < crouch_during_combat_chance:
		_crouch_active = 0.55
		_crouch_count += 1

func _update_dodge(delta: float) -> void:
	_dodge_active = maxf(0.0, _dodge_active - delta)
	if _dodge_active > 0.0:
		return
	_dodge_timer = maxf(0.0, _dodge_timer - delta)
	if _dodge_timer > 0.0:
		return
	var target_distance := INF
	if _target != null:
		target_distance = actor.global_position.distance_to(_target.global_position)
	if target_distance < dodge_min_range_meters or target_distance > dodge_max_range_meters:
		_dodge_timer = 0.45
		return
	_dodge_timer = dodge_interval + _rng.randf_range(0.0, 0.45)
	_dodge_active = dodge_duration
	_dodge_count += 1
	_dodge_flip = not _dodge_flip
	var aim_forward := -actor.global_transform.basis.z
	aim_forward.y = 0.0
	if aim_forward.length_squared() <= 0.001:
		aim_forward = Vector3.FORWARD
	_dodge_direction = aim_forward.normalized().rotated(
		Vector3.UP,
		PI * 0.5 if _dodge_flip else -PI * 0.5
	)

func _strafe_dodge(delta: float) -> void:
	# Side-step on a fixed vector, stop at walls and never curve around a target.
	if bool(actor.call("ai_motion_blocked", _dodge_direction * 0.5)):
		_dodge_active = 0.0
		_stop(delta)
		return
	_issue_ai_navigation(_dodge_direction, minf(move_speed * 0.58, 2.6), actor.global_position.y, delta, "dodge")

func _update_weapon_selection(distance: float) -> void:
	var desired := primary_weapon_id
	if has_knife:
		if _current_weapon_id == "knife":
			desired = "knife"
			if distance > melee_commit_range_meters or _perception.damage_seconds < 1.2:
				desired = primary_weapon_id
		elif distance <= minf(melee_switch_range_meters, 2.0) and _perception.damage_seconds > 1.2:
			desired = "knife"
	if (
		desired == primary_weapon_id
		and not _weapon_has_ammo(primary_weapon_id)
	):
		if _weapon_has_ammo(secondary_weapon_id):
			desired = secondary_weapon_id
		elif not _weapon_has_supply(primary_weapon_id):
			if _weapon_has_supply(secondary_weapon_id):
				desired = secondary_weapon_id
			elif has_knife:
				desired = "knife"
	if desired != _current_weapon_id and _weapon_is_owned(desired):
		_switch_to_weapon(desired)

func _switch_to_weapon(weapon_id: String) -> void:
	if _combat.switch_to(
		weapon_id, float(WEAPON_PROFILES.get(weapon_id, {}).get("equip", 0.26))
	):
		actor.call("set_ai_scoped", false)

func _current_profile() -> Dictionary:
	return _combat.current_profile(WEAPON_PROFILES)

func get_movement_context() -> Dictionary:
	return {
		"weapon_id": _current_weapon_id,
		"slot": int(_current_profile().get("slot", 0)),
	}

func _weapon_is_owned(weapon_id: String) -> bool:
	return _combat.is_owned(weapon_id)

func _weapon_has_ammo(weapon_id: String) -> bool:
	return _combat.has_ammo(weapon_id)

func _weapon_has_supply(weapon_id: String) -> bool:
	return _combat.has_supply(weapon_id)

func _resolve_combat_plan(distance: float) -> Dictionary:
	if _current_weapon_id in ["sniper", "shotgun"]:
		_spray_decision = "single"
		return {"size": 1, "pause": 0.12}
	if _current_weapon_id == "smg" and distance < 20.0:
		_spray_decision = "burst"
		return {"size": 5, "pause": 0.24}
	if distance >= tap_range_meters:
		_spray_decision = "tap"
		return {"size": 1, "pause": 0.55}
	if distance >= spray_range_meters:
		_spray_decision = "burst"
		return {"size": 3, "pause": 0.42}
	_spray_decision = "spray"
	return {"size": 7, "pause": 0.68}

func _pick_retreat_target(enemy_position: Vector3) -> Vector3:
	var profile_began := Time.get_ticks_usec() if AiProfile.enabled else 0
	var result := _pick_retreat_target_impl(enemy_position)
	if AiProfile.enabled:
		AiProfile.count("navigation.pick_retreat_calls")
		AiProfile.add_usec("navigation.pick_retreat_usec", Time.get_ticks_usec() - profile_began)
	return result


func _pick_retreat_target_impl(enemy_position: Vector3) -> Vector3:
	if _navigation.points.is_empty():
		var away := actor.global_position - enemy_position
		away.y = 0.0
		if away.length_squared() <= 0.001:
			away = -actor.global_transform.basis.z
		return actor.global_position + away.normalized() * 4.5
	var best_position := actor.global_position
	var best_score := -INF
	for point_variant in _navigation.points:
		var point := point_variant as Vector3
		var distance := actor.global_position.distance_to(point)
		if distance < 2.0 or distance > 14.0:
			continue
		var from_enemy := point - enemy_position
		from_enemy.y = 0.0
		var separation := from_enemy.length()
		if separation <= 0.1:
			continue
		var cover_score := 0.0
		var node_index := _navigation.nearest_index(point)
		if node_index >= 0:
			for link_variant in _navigation.links_at(node_index):
				cover_score = maxf(cover_score, float((link_variant as Dictionary).get("cover", 0.0)))
		var score := cover_score * 2.4 + separation * 0.18 - distance * 0.06
		if score > best_score:
			best_score = score
			best_position = point
	return best_position


func _reset_weapon_ammo() -> void:
	_combat.reset_inventory(WEAPON_PROFILES, primary_weapon_id, secondary_weapon_id, has_knife)

func _tick_patrol(delta: float) -> void:
	if _route_points.is_empty():
		_stop(delta)
		return
	var destination := _route_points[_route_index]
	if actor.global_position.distance_to(destination) <= 1.0:
		_route_index += _route_direction
		if _route_index < 0 or _route_index >= _route_points.size():
			_route_direction *= -1
			_route_index = clampi(_route_index, 0, _route_points.size() - 1)
		destination = _route_points[_route_index]
	_move_toward(destination, delta)

func _view_context() -> Dictionary:
	var context := {
		"space": _map_semantics.sample(actor.global_position),
		"bot_position": actor.global_position,
		"memory_active": false,
		"detected_count": 1 if _perception.visible else 0,
	}
	var attention := _legal_attention_point()
	if attention.is_finite():
		context["attention_point"] = attention
		context["memory_active"] = true
		context["memory_point"] = attention
		context["memory_distance"] = actor.global_position.distance_to(attention)
		var age_ratio := 0.15
		if _perception.damage_seconds < 3.0 and _perception.damage_source_legal:
			age_ratio = clampf(_perception.damage_seconds / 3.0, 0.0, 1.0)
		elif _perception.heard_seconds < hearing_memory_seconds:
			age_ratio = clampf(
				_perception.heard_seconds / maxf(hearing_memory_seconds, 0.1),
				0.0,
				1.0,
			)
		elif not _perception.teammate_reports.is_empty():
			var nearest_remaining := 4.5
			var best_distance := INF
			for report_variant in _perception.teammate_reports:
				var report := report_variant as Dictionary
				var report_pos := report.get("position", Vector3.ZERO) as Vector3
				var distance := actor.global_position.distance_squared_to(report_pos)
				if distance < best_distance:
					best_distance = distance
					nearest_remaining = float(report.get("remaining", 4.5))
			age_ratio = clampf(1.0 - nearest_remaining / 4.5, 0.0, 1.0)
		context["memory_age_ratio"] = age_ratio
	return context


func _legal_attention_point() -> Vector3:
	if (
		(_perception.damage_seconds < 3.0 and _perception.damage_source_legal)
		or _perception.heard_seconds < hearing_memory_seconds
	):
		return _perception.last_known_position
	if not _perception.teammate_reports.is_empty():
		return _perception.nearest_report()
	return Vector3.INF


func _move_toward(destination: Vector3, delta: float, c4_recovery: bool = false) -> void:
	var profile_began := Time.get_ticks_usec() if AiProfile.enabled else 0
	_move_toward_impl(destination, delta, c4_recovery)
	if AiProfile.enabled:
		AiProfile.count("movement.move_calls")
		AiProfile.add_usec("movement.move_usec", Time.get_ticks_usec() - profile_began)


func _move_toward_impl(destination: Vector3, delta: float, c4_recovery: bool = false) -> void:
	if _navigation_state.is_blocked():
		state = State.HOLD
		if not _yield_to_passing_teammate(delta, actor.global_position):
			_stop(delta)
		return
	var profile_began := Time.get_ticks_usec() if AiProfile.enabled else 0
	var steering_target := _resolve_navigation_target(destination, c4_recovery)
	if AiProfile.enabled:
		AiProfile.count("navigation.resolve_calls")
		AiProfile.add_usec("navigation.resolve_usec", Time.get_ticks_usec() - profile_began)
	if _navigation_state.progress.observe(actor.global_position, destination, delta):
		profile_began = Time.get_ticks_usec() if AiProfile.enabled else 0
		_reselect_blocked_route(steering_target)
		if AiProfile.enabled:
			AiProfile.count("navigation.reselect_calls")
			AiProfile.add_usec("navigation.reselect_usec", Time.get_ticks_usec() - profile_began)
		if _navigation_state.is_blocked():
			_stop(delta)
			return
	if _navigation_state.unreachable:
		_stop(delta)
		return
	var precise := bool(_active_navigation_link.get("precise", false))
	var crouch := bool(_active_navigation_link.get("crouch", false))
	var quiet := bool(_active_navigation_link.get("quiet", false))
	# Apply the active edge's stance before clearance probes; otherwise a low
	# ceiling crouch link is probed with the standing capsule and can wait
	# forever at its entrance.
	actor.call("set_ai_crouching", crouch)
	actor.call("set_ai_walking", quiet)
	var planar := steering_target - actor.global_position
	planar.y = 0.0
	if planar.length_squared() <= 0.01:
		_stop(delta, crouch or quiet)
		return
	var desired_direction := planar.normalized()
	_update_navigation_progress(delta, desired_direction)
	var direction := desired_direction
	var avoidance_speed_scale := 1.0
	var avoidance_wait := false
	if local_avoidance_mode == "improved":
		# R63-A: all-direction clearance + side hysteresis + slow detour/wait.
		# Legacy recovery state is suppressed here so improved does not fight it.
		_recovery_seconds = 0.0
		var avoidance := _improved_local_avoidance_direction(desired_direction, delta)
		direction = avoidance.get("direction", desired_direction) as Vector3
		avoidance_speed_scale = float(avoidance.get("speed_scale", 1.0))
		avoidance_wait = bool(avoidance.get("wait", false))
	else:
		_avoidance_maneuver = "legacy"
		if _recovery_seconds > 0.0:
			_recovery_seconds = maxf(0.0, _recovery_seconds - delta)
			direction = _choose_open_recovery_direction(_recovery_direction, desired_direction)
		elif bool(actor.call("ai_motion_blocked", direction * 0.45)):
			var left := direction.rotated(Vector3.UP, PI * 0.5)
			var right := direction.rotated(Vector3.UP, -PI * 0.5)
			if not bool(actor.call("ai_motion_blocked", left * 0.45)):
				direction = left
			elif not bool(actor.call("ai_motion_blocked", right * 0.45)):
				direction = right
	var speed := move_speed
	if crouch:
		speed = minf(move_speed * 0.54, 2.2)
	elif precise:
		# Imported navmesh edges are all precise for arrival, including open ground.
		speed = minf(move_speed * 0.72, 4.0)
	speed *= clampf(avoidance_speed_scale, 0.0, 1.0)
	var applied_direction := direction
	var applied_speed := speed
	var stay_command := avoidance_wait
	if avoidance_wait:
		applied_direction = Vector3.ZERO
		applied_speed = 0.0
	var learned_used := false
	if _learned_fallback_seconds > 0.0:
		_learned_fallback_seconds = maxf(0.0, _learned_fallback_seconds - delta)
		_learned_no_progress_seconds = 0.0
		_learned_last_position = actor.global_position
	elif learned_move_enabled and _learned_action >= 0:
		learned_used = true
		var decoded: Dictionary = LearnedMovePolicyScript.decode_action(_learned_action)
		if bool(decoded.get("stay", true)):
			stay_command = true
			applied_direction = Vector3.ZERO
			applied_speed = 0.0
		else:
			applied_direction = decoded.get("direction", Vector3.ZERO) as Vector3
			applied_speed = move_speed * float(decoded.get("speed_scale", 1.0))
		_learned_actions_applied += 1
		if _learned_last_position == Vector3.INF:
			_learned_last_position = actor.global_position
		_learned_no_progress_seconds += delta
		if not stay_command and bool(actor.call("ai_motion_blocked", applied_direction * 0.45)):
			_trigger_learned_fallback()
			learned_used = false
			applied_direction = direction
			applied_speed = speed
		elif _learned_no_progress_seconds >= LEARNED_NO_PROGRESS_LIMIT:
			var moved := Vector2(
				actor.global_position.x - _learned_last_position.x,
				actor.global_position.z - _learned_last_position.z
			).length()
			_learned_last_position = actor.global_position
			_learned_no_progress_seconds = 0.0
			if stay_command or moved < 0.25:
				_trigger_learned_fallback()
				learned_used = false
				applied_direction = direction
				applied_speed = speed
				stay_command = false
	else:
		_learned_no_progress_seconds = 0.0
		_learned_last_position = actor.global_position
	var view_direction := applied_direction if not stay_command else direction
	if view_direction.length_squared() > 0.0001:
		_watch_yaw = atan2(-view_direction.x, -view_direction.z)
	if not (_view.observation_style != "" and _view_combat_priority):
		_view_updated_this_tick = true
		_view.travel(view_direction, delta, _view_context())
	if stay_command:
		# Keep the short wait-scan cache/stuck state; normal stops and changed
		# team orders clear avoidance transients.
		_stop(delta, crouch or quiet, false)
	else:
		_issue_ai_navigation(
			applied_direction,
			applied_speed,
			steering_target.y,
			delta,
			"learned_move" if learned_used else "move",
		)


func _avoidance_direction_clear(direction: Vector3, distance: float) -> bool:
	return not bool(actor.call("ai_motion_blocked", direction * distance))


func _avoidance_sector_for_direction(direction: Vector3) -> int:
	var angle := atan2(direction.x, direction.z)
	if angle < 0.0:
		angle += TAU
	return int(floor(angle / (TAU / 16.0) + 0.5)) % 16


func _set_avoidance_maneuver(next_maneuver: String) -> void:
	if next_maneuver != "direct" and _avoidance_maneuver == "direct":
		_avoidance_activations += 1
		_stuck_recoveries += 1
	_avoidance_maneuver = next_maneuver


func _improved_local_avoidance_direction(desired_dir: Vector3, delta: float) -> Dictionary:
	if actor == null:
		return {"direction": desired_dir, "speed_scale": 1.0, "wait": false}
	var position := actor.global_position
	var moved := 1.0
	if _avoidance_last_position != Vector3.INF:
		moved = Vector2(
			position.x - _avoidance_last_position.x,
			position.z - _avoidance_last_position.z
		).length()
	_avoidance_last_position = position
	var current_speed := Vector2(actor.velocity.x, actor.velocity.z).length()
	var stuck_threshold := maxf(
		0.001, minf(AVOIDANCE_STUCK_MOVE_METERS, current_speed * delta * 0.25)
	)
	var continuing_wait := _avoidance_cache_ticks > 0 and _avoidance_cached_wait
	if continuing_wait:
		# Waiting is an intentional stationary state, not accumulated stuck time.
		_avoidance_stuck_ticks = 0
	elif moved < stuck_threshold:
		_avoidance_stuck_ticks = mini(_avoidance_stuck_ticks + 1, AVOIDANCE_MAX_STUCK_TICKS)
	elif moved >= maxf(AVOIDANCE_STUCK_MOVE_METERS, stuck_threshold * 2.0):
		_avoidance_stuck_ticks = 0
	else:
		_avoidance_stuck_ticks = maxi(0, _avoidance_stuck_ticks - 2)
	if _avoidance_side_hold > 0:
		_avoidance_side_hold -= 1
	var desired_sector := _avoidance_sector_for_direction(desired_dir)
	# Reuse a chosen recovery direction briefly so the 60 Hz executor does not
	# pay for a full 16-direction clearance sweep every physics frame. A
	# changed desired direction invalidates the cache immediately. Direct
	# steering still performs one cheap .55 m clearance probe per tick.
	if _avoidance_cache_ticks > 0 and _avoidance_cached_desired_sector == desired_sector:
		_avoidance_cache_ticks -= 1
		return {
			"direction": _avoidance_cached_direction,
			"speed_scale": _avoidance_cached_speed_scale,
			"wait": _avoidance_cached_wait,
		}
	if _avoidance_cache_ticks > 0:
		_avoidance_cache_ticks = 0
		_avoidance_cached_desired_sector = -1
	var direct_clear := _avoidance_direction_clear(desired_dir, 0.55)
	if direct_clear and _avoidance_stuck_ticks < 2:
		_set_avoidance_maneuver("direct")
		_avoidance_cache_ticks = 0
		_avoidance_cached_desired_sector = -1
		return {"direction": desired_dir, "speed_scale": 1.0, "wait": false}
	var best_score := -INF
	var best_dir := Vector3.ZERO
	var best_side := 0
	for clearance in [0.55, 0.30]:
		best_score = -INF
		best_dir = Vector3.ZERO
		best_side = 0
		for sector in range(16):
			var theta := TAU * float(sector) / 16.0
			var dir := Vector3(sin(theta), 0.0, cos(theta))
			if not _avoidance_direction_clear(dir, float(clearance)):
				continue
			var forward := dir.dot(desired_dir)
			var cross_y := desired_dir.x * dir.z - desired_dir.z * dir.x
			var side := 1 if cross_y > 0.05 else (-1 if cross_y < -0.05 else 0)
			var score := forward
			if _avoidance_stuck_ticks >= 1:
				if forward < -0.1:
					score -= 0.85
				if side != 0 and side == _avoidance_side_sign:
					score += 0.50
				if absf(forward) <= 0.55:
					score += 0.25
				if _avoidance_side_hold > 0 and side != 0 and side == _avoidance_side_sign:
					score += 0.20
			else:
				if side != 0 and side == _avoidance_side_sign and _avoidance_side_hold > 0:
					score += 0.35
				if forward <= 0.0:
					score -= 0.45
			if side != 0 and _avoidance_side_sign == 0:
				score += 0.02 if side > 0 else 0.01
			if score > best_score:
				best_score = score
				best_dir = dir
				best_side = side
		if best_score > -INF:
			break
	if best_score <= -INF or best_dir.length_squared() < 0.001:
		_set_avoidance_maneuver("wait")
		_avoidance_stuck_ticks = 0
		_avoidance_cached_direction = Vector3.ZERO
		_avoidance_cached_speed_scale = 0.0
		_avoidance_cached_wait = true
		_avoidance_cached_desired_sector = desired_sector
		_avoidance_cache_ticks = AVOIDANCE_CACHE_TICKS
		return {"direction": Vector3.ZERO, "speed_scale": 0.0, "wait": true}
	if best_side != 0 and _avoidance_stuck_ticks >= 1:
		if _avoidance_side_hold <= 0 or _avoidance_side_sign == 0:
			_avoidance_side_sign = best_side
		_avoidance_side_hold = maxi(_avoidance_side_hold, AVOIDANCE_SIDE_HOLD_TICKS)
	var sector := _avoidance_sector_for_direction(best_dir)
	var forward_best := best_dir.dot(desired_dir)
	if (
		sector == desired_sector
		and direct_clear
		and _avoidance_stuck_ticks < 2
	):
		_set_avoidance_maneuver("direct")
		return {"direction": best_dir, "speed_scale": 1.0, "wait": false}
	var maneuver := "detour"
	if best_side != 0:
		maneuver = "sidestep_right" if best_side > 0 else "sidestep_left"
	elif forward_best < -0.2:
		maneuver = "backtrack"
	_set_avoidance_maneuver(maneuver)
	_avoidance_cached_direction = best_dir
	_avoidance_cached_speed_scale = 0.6
	_avoidance_cached_wait = false
	_avoidance_cached_desired_sector = desired_sector
	_avoidance_cache_ticks = AVOIDANCE_CACHE_TICKS
	return {"direction": best_dir, "speed_scale": 0.6, "wait": false}


func _trigger_learned_fallback() -> void:
	_learned_fallback_seconds = LEARNED_FALLBACK_SECONDS
	_learned_fallbacks += 1
	_learned_no_progress_seconds = 0.0
	_learned_last_position = actor.global_position if actor != null else Vector3.INF

func _reset_avoidance_transient() -> void:
	_avoidance_stuck_ticks = 0
	_avoidance_side_sign = 0
	_avoidance_side_hold = 0
	_avoidance_cache_ticks = 0
	_avoidance_cached_direction = Vector3.ZERO
	_avoidance_cached_speed_scale = 1.0
	_avoidance_cached_wait = false
	_avoidance_cached_desired_sector = -1
	_avoidance_last_position = actor.global_position if actor != null else Vector3.INF
	_avoidance_maneuver = "direct"


func _stop(delta: float, preserve_stance: bool = false, reset_avoidance: bool = true) -> void:
	if not preserve_stance and actor != null and actor.has_method("set_ai_crouching"):
		actor.call("set_ai_crouching", false)
		actor.call("set_ai_walking", false)
	if reset_avoidance:
		_reset_avoidance_transient()
	actor.velocity.x = move_toward(actor.velocity.x, 0.0, 22.0 * delta)
	actor.velocity.z = move_toward(actor.velocity.z, 0.0, 22.0 * delta)
	_last_progress_position = actor.global_position
	_no_progress_seconds = 0.0
	_recovery_seconds = 0.0

func _aim_at(target_position: Vector3, delta: float, duration: float) -> void:
	_view_combat_priority = true
	_view_updated_this_tick = true
	_view.look_at(target_position, delta, duration)

func _uses_committed_route() -> bool:
	if not bomb_carrier or String(actor.get("team")) != "T":
		return false
	return (
		objective_target.is_finite()
		and actor.global_position.distance_to(objective_target) <= commitment_range_meters
	)


## Final plant approach: keep the direct route instead of detouring around every
## gunshot. Static link danger, cover and blocked waypoints still apply.
func _route_danger_events() -> Array[Dictionary]:
	if _uses_committed_route():
		var none: Array[Dictionary] = []
		return none
	return _perception.danger_events


func _empty_path_reason(start_index: int, goal_index: int) -> String:
	if start_index < 0 or goal_index < 0:
		return "invalid_node"
	if _navigation.is_point_blocked(start_index):
		return "start_blocked"
	if _navigation.is_point_blocked(goal_index):
		return "goal_blocked"
	return "no_route"


func _resolve_navigation_target(destination: Vector3, c4_recovery: bool = false) -> Vector3:
	_navigation_state.unreachable = false
	var danger_events := _route_danger_events()
	if c4_recovery:
		var recovery_target := _c4_known_position
		if _c4_direct_start.is_finite():
			var corridor := _c4_direct_target - _c4_direct_start
			corridor.y = 0.0
			var offset := actor.global_position - _c4_direct_start
			offset.y = 0.0
			var along := offset.dot(corridor) / maxf(0.0001, corridor.length_squared())
			if (
				along < 0.0 or along > 1.0
				or (offset - corridor * along).length() > 0.05
				or absf(actor.global_position.y - _c4_direct_start.lerp(_c4_direct_target, along).y) > 0.1
			):
				_c4_direct_seconds = 0.0
		if _c4_direct_seconds <= 0.0 or _c4_direct_target.distance_to(recovery_target) > 0.05:
			_c4_direct_start = actor.global_position
			_c4_direct_target = recovery_target
			_c4_direct_seconds = 0.25
			_c4_direct_allowed = preload("res://scripts/ai/C4LocalApproach.gd").allowed(
				actor, recovery_target
			)
		var direct_motion := recovery_target - actor.global_position
		direct_motion.y = 0.0
		if (
			_c4_direct_allowed and not bool(actor.get("ai_crouching"))
			and not actor.test_move(actor.global_transform, direct_motion)
		):
			_active_navigation_link.clear()
			_navigation_path.clear()
			_repath_seconds = 0.0
			return recovery_target
	if _navigation.points.is_empty() or actor.global_position.distance_to(destination) <= 2.2:
		_active_navigation_link.clear()
		return destination
	var destination_changed := (
		not _navigation_destination.is_finite()
		or _navigation_destination.distance_to(destination) > 1.8
	)
	if destination_changed or _repath_seconds <= 0.0:
		var previous_start := -1
		var previous_next := -1
		if not destination_changed and _navigation_path_index > 0 and _navigation_path_index < _navigation_path.size():
			previous_start = _navigation_path[_navigation_path_index - 1]
			previous_next = _navigation_path[_navigation_path_index]
		_navigation_destination = destination
		var start_index := _navigation.nearest_index(actor.global_position)
		var goal_index := _navigation.nearest_index(destination)
		_navigation_path = _navigation.find_path(start_index, goal_index, danger_events)
		if _navigation_path.is_empty() and not _navigation_state.blocked_points.is_empty():
			# Temporary recovery blockers must not cut the only route and turn
			# a detour into a false unreachable state; release them and retry.
			_navigation_state.clear_blocked_points()
			_navigation_path = _navigation.find_path(start_index, goal_index, danger_events)
		_navigation_state.last_unreachable_reason = (
			"" if not _navigation_path.is_empty() else _empty_path_reason(start_index, goal_index)
		)
		_navigation_path_index = 0
		# Refresh danger weights without walking back to the start of this edge.
		if _navigation_path.size() > 1 and _navigation_path[0] == previous_start and _navigation_path[1] == previous_next:
			_navigation_path_index = 1
		_repath_seconds = 0.65
	if _navigation_path.is_empty():
		_navigation_state.unreachable = true
		tactical_reason = "当前无可达路线，等待重新评估"
		return destination
	while _navigation_path_index < _navigation_path.size():
		var point := _navigation.points[_navigation_path[_navigation_path_index]]
		if _navigation_path_index > 0:
			_active_navigation_link = _navigation.find_link(
				_navigation_path[_navigation_path_index - 1],
				_navigation_path[_navigation_path_index],
				danger_events
			)
		var arrival_radius := float(_active_navigation_link.get("arrivalRadius", 0.55 if bool(_active_navigation_link.get("precise", false)) else 1.05))
		var planar_distance := Vector2(actor.global_position.x, actor.global_position.z).distance_to(Vector2(point.x, point.z))
		if planar_distance > arrival_radius or absf(actor.global_position.y - point.y) > 0.55:
			return point
		_navigation_path_index += 1
	_active_navigation_link.clear()
	return destination

func _update_navigation_progress(delta: float, desired_direction: Vector3) -> void:
	var traveled := Vector2(
		actor.global_position.x - _last_progress_position.x,
		actor.global_position.z - _last_progress_position.z
	).length()
	if traveled >= 0.18:
		_last_progress_position = actor.global_position
		_no_progress_seconds = 0.0
		return
	_no_progress_seconds += delta
	if _no_progress_seconds < 0.75 or _recovery_seconds > 0.0:
		return
	_recovery_flip = not _recovery_flip
	var side_angle := PI * 0.5 if _recovery_flip else -PI * 0.5
	var lateral := desired_direction.rotated(Vector3.UP, side_angle)
	_recovery_direction = (-desired_direction + lateral * 0.65).normalized()
	_recovery_seconds = 0.68
	_stuck_recoveries += 1
	if _stuck_recoveries % 3 == 0:
		record_dynamic_danger(actor.global_position + desired_direction * 2.0, 1.5)
		tactical_reason = "连续受阻，避开阻塞连接重新寻路"
	_no_progress_seconds = 0.0
	_last_progress_position = actor.global_position
	_navigation_path.clear()
	_navigation_path_index = 0
	_repath_seconds = 0.0

func _choose_open_recovery_direction(preferred: Vector3, desired_direction: Vector3) -> Vector3:
	var candidates := [
		preferred,
		-desired_direction,
		desired_direction.rotated(Vector3.UP, PI * 0.5),
		desired_direction.rotated(Vector3.UP, -PI * 0.5),
	]
	for candidate_variant in candidates:
		var candidate := candidate_variant as Vector3
		if not bool(actor.call("ai_motion_blocked", candidate * 0.45)):
			return candidate
	return preferred

func _nearest_route_index() -> int:
	if actor == null or _route_points.is_empty():
		return 0
	var best_index := 0
	var best_distance := INF
	for index in range(_route_points.size()):
		var distance := actor.global_position.distance_squared_to(_route_points[index])
		if distance < best_distance:
			best_distance = distance
			best_index = index
	return best_index

func _tick_blocked_navigation(delta: float) -> void:
	var was_blocked := _navigation_state.is_blocked()
	if _navigation_state.tick(delta):
		_repath_seconds = 0.0
	if was_blocked:
		# Cooldown is the remaining recovery window; this is the accumulated
		# time the current task has spent blocked, used by the decision layer.
		_navigation_state.blocked_total_seconds += delta


func _reselect_blocked_route(steering_target: Vector3) -> void:
	var exhausted := _navigation_state.note_stalled(steering_target)
	_navigation_path.clear()
	_navigation_path_index = 0
	_repath_seconds = 0.0
	tactical_reason = "局部往返未推进，临时避开受阻节点重新选路"
	if not exhausted:
		return
	tactical_reason = "三次改路失败，报告路线受阻并让出通道"
	if (
		bomb_carrier
		and alternate_site_target.is_finite()
		and not _rotated_site
		and RoundManager.time_remaining > 20.0
	):
		if team_order_active:
			# The plan owns the strategic plant site. Report the blocked route
			# and let the team layer decide whether to rotate.
			team_navigation_blocked = true
			tactical_reason = "当前进点路线受阻，已上报团队计划"
		else:
			objective_target = alternate_site_target
			plant_site_label = alternate_site_label
			_rotated_site = true
			tactical_reason = "当前进点路线受阻，携弹改走另一爆点"
	# A dropped C4's recoverer is leased through _is_c4_recoverer; this blocked
	# result allows a different living teammate to take over without duplication.
