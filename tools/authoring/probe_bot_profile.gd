extends SceneTree
## R61-B/C controlled experiment for BotProfile.
##
## Scenario 1 (duel): the same scripted moving target, fixed RNG seed and
##     real TacticalActor for easy / normal / hard difficulty. Measures
##     discovery-to-first-shot latency and total shots.
## Scenario 2 (support order): real utility brain with a support_fight order;
##     assault / cautious / cooperative must choose different actions.
## Scenario 3 (weapon preference): real freeze purchase with independent
##     weapon preference; difficulty/personality stay the same.
## Scenario 4 (decision matrix): BotDecision scores/actions for the same
##     contexts under the three archetypes.
##
## Usage:
##   godot --headless --fixed-fps 60 --path <repo> \
##     --script tools/authoring/probe_bot_profile.gd -- <out.json>

const BotProfile = preload("res://scripts/ai/BotProfile.gd")
const BotDecision = preload("res://scripts/ai/BotDecision.gd")
var _game: Node
var _round_manager: Node
var _actor_scene: PackedScene
var _player_scene: PackedScene

const ENGAGE_FRAMES := 300
const SUPPORT_FRAMES := 18


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() < 1:
		push_error("usage: <out.json>")
		quit(1)
		return
	var output: String = args[0]
	_game = root.get_node("GameState")
	_round_manager = root.get_node("RoundManager")
	_actor_scene = load("res://scenes/combat/TacticalActor.tscn")
	_player_scene = load("res://scenes/player/Player.tscn")
	var report := {
		"schema": 1,
		"kind": "bot_profile_controlled",
		"engine_version": Engine.get_version_info().string,
		"duels": await _run_duels(),
		"duels_lethal": await _run_duels_lethal(),
		"support_orders": await _run_support_orders(),
		"weapon_purchases": await _run_weapon_purchases(),
		"decision_matrix": _run_decision_matrix(),
	}
	var file := FileAccess.open(output, FileAccess.WRITE)
	if file == null:
		push_error("cannot write " + output)
		quit(1)
		return
	file.store_string(JSON.stringify(report, "\t"))
	file.close()
	print("BOT_PROFILE_PROBE_OK")
	quit(0)


func _make_fixture() -> Dictionary:
	_game.reset_runtime_state()
	_game.set("player_team", "T")
	_game.set("player_spawn", Vector3.ZERO)
	_round_manager.set_warmup()
	var world := Node3D.new()
	root.add_child(world)
	var floor_body := StaticBody3D.new()
	floor_body.collision_layer = 1
	var floor_shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(40.0, 0.2, 40.0)
	floor_shape.shape = box
	floor_shape.position = Vector3(0.0, -0.1, 0.0)
	floor_body.add_child(floor_shape)
	world.add_child(floor_body)
	var player := _player_scene.instantiate() as CharacterBody3D
	player.position = Vector3(0.0, 1.05, 0.0)
	world.add_child(player)
	player.call("set_controls_enabled", false)
	player.call("set_movement_enabled", false)
	var actor := _actor_scene.instantiate() as CharacterBody3D
	actor.position = Vector3(0.0, 1.15, 6.0)
	world.add_child(actor)
	await physics_frame
	return {"world": world, "player": player, "actor": actor}


func _cleanup(fixture: Dictionary) -> void:
	(fixture.world as Node).queue_free()
	await physics_frame
	await process_frame


func _attach_combat_stats(actor: CharacterBody3D, stats: Dictionary) -> void:
	actor.connect("ai_shot", func(result: Dictionary, _world_position: Vector3) -> void:
		stats["shots_fired"] = int(stats.get("shots_fired", 0)) + 1
		var damage_events: Array = result.get("damage_events", []) as Array
		if damage_events.is_empty():
			var single: Dictionary = result.get("damage_result", {}) as Dictionary
			if not single.is_empty():
				damage_events = [single]
		var hit_any := false
		for damage_variant in damage_events:
			var damage := damage_variant as Dictionary
			if not bool(damage.get("hit", false)):
				continue
			hit_any = true
			stats["hits"] = int(stats.get("hits", 0)) + 1
			stats["damage"] = int(stats.get("damage", 0)) + int(damage.get("damage", 0))
			if bool(damage.get("headshot", false)):
				stats["headshots"] = int(stats.get("headshots", 0)) + 1
			if bool(damage.get("killed", false)) and String(damage.get("target_team", "")) != String(result.get("shooter_team", "")):
				stats["kills"] = int(stats.get("kills", 0)) + 1
		if hit_any:
			stats["hitting_shots"] = int(stats.get("hitting_shots", 0)) + 1
	)


func _accuracy_of(stats: Dictionary) -> float:
	var fired := int(stats.get("shots_fired", 0))
	if fired <= 0:
		return 0.0
	return snappedf(float(stats.get("hitting_shots", 0)) / float(fired), 0.001)


func _run_duels() -> Array:
	var rows: Array = []
	for difficulty in ["easy", "normal", "hard"]:
		for repeat in range(2):
			var fixture := await _make_fixture()
			var player: CharacterBody3D = fixture.player
			var actor: CharacterBody3D = fixture.actor
			var combat := {"shots_fired": 0, "hitting_shots": 0, "hits": 0, "damage": 0, "kills": 0, "headshots": 0}
			_attach_combat_stats(actor, combat)
			actor.call(
				"configure_from_record",
				{
					"name": "难度实验机器人",
					"team": "enemy",
					"aiEnabled": true,
					"aiDamage": 1,
					"aiDifficulty": difficulty,
					"aiPersonalityMode": "off",
					"aiProfileSeed": 41,
				}
			)
			var brain: Node = actor.get_node("TacticalBotBrain")
			(brain.get("_rng") as RandomNumberGenerator).seed = 1701 + repeat * 31
			_round_manager.set_live()
			var first_shot := -1
			var shots := 0
			for frame in range(ENGAGE_FRAMES):
				var seconds := float(frame) / 60.0
				player.global_position = Vector3(3.0 * sin(TAU * seconds / 2.0), 1.05, 0.0)
				_game.set("player_health", 100)
				await physics_frame
				var snap: Dictionary = brain.call("get_snapshot")
				var count := int(snap.get("shots", 0))
				if count > 0 and first_shot < 0:
					first_shot = frame
				shots = count
			var profile: Dictionary = brain.get("bot_profile") as Dictionary
			rows.append({
				"difficulty": difficulty,
				"repeat": repeat,
				"reaction_time": float(profile.get("params", {}).get("reaction_time", 0.0)),
				"aim_acquisition_time": float(profile.get("params", {}).get("aim_acquisition_time", 0.0)),
				"actual_reaction_time": float(brain.get("reaction_time")),
				"actual_aim_acquisition_time": float(brain.get("aim_acquisition_time")),
				"first_shot_frame": first_shot,
				"first_shot_latency_s": snappedf(float(first_shot) / 60.0, 0.001) if first_shot >= 0 else -1.0,
				"shots_total": shots,
				"shots_fired": int(combat.get("shots_fired", 0)),
				"hitting_shots": int(combat.get("hitting_shots", 0)),
				"hits": int(combat.get("hits", 0)),
				"damage_total": int(combat.get("damage", 0)),
				"headshots": int(combat.get("headshots", 0)),
				"kills": int(combat.get("kills", 0)),
				"accuracy": _accuracy_of(combat),
			})
			await _cleanup(fixture)
	return rows


func _run_duels_lethal() -> Array:
	# Same moving target with real rifle damage (18) and no health reset:
	# time-to-kill and accuracy are the actual combat outcome, unlike the
	# invulnerable-target latency probe above.
	var rows: Array = []
	for difficulty in ["easy", "normal", "hard"]:
		for repeat in range(2):
			var fixture := await _make_fixture()
			var player: CharacterBody3D = fixture.player
			var actor: CharacterBody3D = fixture.actor
			var combat := {"shots_fired": 0, "hitting_shots": 0, "hits": 0, "damage": 0, "kills": 0, "headshots": 0}
			_attach_combat_stats(actor, combat)
			actor.call(
				"configure_from_record",
				{
					"name": "难度致死决斗机器人",
					"team": "enemy",
					"aiEnabled": true,
					"aiDifficulty": difficulty,
					"aiPersonalityMode": "off",
					"aiProfileSeed": 41,
				}
			)
			var brain: Node = actor.get_node("TacticalBotBrain")
			(brain.get("_rng") as RandomNumberGenerator).seed = 1701 + repeat * 31
			_round_manager.set_live()
			var first_shot := -1
			var kill_frame := -1
			for frame in range(ENGAGE_FRAMES):
				var seconds := float(frame) / 60.0
				player.global_position = Vector3(3.0 * sin(TAU * seconds / 2.0), 1.05, 0.0)
				await physics_frame
				var snap: Dictionary = brain.call("get_snapshot")
				var count := int(snap.get("shots", 0))
				if count > 0 and first_shot < 0:
					first_shot = frame
				if bool(player.get("is_dead")) or int(_game.get("player_health")) <= 0:
					kill_frame = frame
					break
			var profile: Dictionary = brain.get("bot_profile") as Dictionary
			rows.append({
				"difficulty": difficulty,
				"repeat": repeat,
				"reaction_time": float(profile.get("params", {}).get("reaction_time", 0.0)),
				"aim_acquisition_time": float(profile.get("params", {}).get("aim_acquisition_time", 0.0)),
				"first_shot_latency_s": snappedf(float(first_shot) / 60.0, 0.001) if first_shot >= 0 else -1.0,
				"target_killed": kill_frame >= 0,
				"kill_latency_s": snappedf(float(kill_frame) / 60.0, 0.001) if kill_frame >= 0 else -1.0,
				"target_health_remaining": int(_game.get("player_health")),
				"shots_total": int(brain.call("get_snapshot").get("shots", 0)),
				"shots_fired": int(combat.get("shots_fired", 0)),
				"hitting_shots": int(combat.get("hitting_shots", 0)),
				"hits": int(combat.get("hits", 0)),
				"damage_total": int(combat.get("damage", 0)),
				"headshots": int(combat.get("headshots", 0)),
				"kills": int(combat.get("kills", 0)),
				"accuracy": _accuracy_of(combat),
			})
			await _cleanup(fixture)
	return rows


func _run_support_orders() -> Array:
	var rows: Array = []
	for personality in ["assault", "cautious", "cooperative"]:
		var fixture := await _make_fixture()
		var actor: CharacterBody3D = fixture.actor
		actor.call(
			"configure_from_record",
			{
				"name": "性格支援实验",
				"team": "T",
				"aiEnabled": true,
				"aiCombatEnabled": false,
				"navigationGraph": {
					"points": [[0, 1.15, 6], [0, 1.15, 0], [0, 1.15, -6]],
					"links": [[0, 1], [1, 2]],
				},
				"aiDifficulty": "normal",
				"aiPersonality": personality,
				"aiProfileSeed": 88,
			}
		)
		actor.set_meta("squad_role_index", 0)
		_round_manager.set_live()
		var brain: Node = actor.get_node("TacticalBotBrain")
		brain.call("configure_objective", "support", Vector3(0, 1.15, -6), "A", false)
		brain.set("utility_decisions", true)
		brain.call("apply_team_order", "support_fight", "A", Vector3(0, 1.15, -6), 2, "test")
		for _frame in range(SUPPORT_FRAMES):
			await physics_frame
		var snap: Dictionary = brain.call("get_snapshot")
		var profile: Dictionary = brain.get("bot_profile") as Dictionary
		rows.append({
			"personality": personality,
			"aggression": profile.get("aggression", 0.5),
			"patience": profile.get("patience", 0.5),
			"teamwork": profile.get("teamwork", 0.5),
			"decision_action": String(snap.get("decision_action", "")),
			"executed_action": String(snap.get("executed_action", "")),
			"state": String(snap.get("state", "")),
		})
		await _cleanup(fixture)
	return rows


func _run_weapon_purchases() -> Array:
	var rows: Array = []
	var cases := [
		{"label": "default", "difficulty": "normal", "personality": "off", "preference": []},
		{"label": "prefer_smg", "difficulty": "hard", "personality": "assault", "preference": ["smg", "rifle"]},
		{"label": "prefer_smg_other_profile", "difficulty": "easy", "personality": "cooperative", "preference": ["smg", "rifle"]},
		{"label": "prefer_sniper", "difficulty": "normal", "personality": "cautious", "preference": ["sniper", "rifle"]},
	]
	for case in cases:
		var fixture := await _make_fixture()
		var actor: CharacterBody3D = fixture.actor
		actor.set_meta("squad_role_index", 0)
		actor.call(
			"configure_from_record",
			{
				"name": "武器偏好实验",
				"team": "T",
				"aiEnabled": true,
				"weapon": "pistol",
				"aiMoney": 5000,
				"aiGrenades": {},
				"aiDifficulty": String(case["difficulty"]),
				"aiPersonalityMode": "off" if String(case["personality"]) == "off" else "fixed",
				"aiPersonality": String(case["personality"]),
				"aiProfileSeed": 12,
				"aiWeaponPreference": case["preference"],
			}
		)
		var brain: Node = actor.get_node("TacticalBotBrain")
		brain.call("set_team_economy", 9000, 0)
		brain.call("_tick_freeze_purchase")
		rows.append({
			"label": String(case["label"]),
			"difficulty": String(case["difficulty"]),
			"personality": String(case["personality"]),
			"weapon_preference": case["preference"],
			"chosen_weapon": String(brain.get("_current_weapon_id")),
			"primary_weapon": String(brain.get("primary_weapon_id")),
			"money_left": int(brain.get("ai_money")),
			"purchase_receipt": brain.get("purchase_receipt"),
		})
		await _cleanup(fixture)
	return rows


func _run_decision_matrix() -> Dictionary:
	var contexts := {
		"far_fight": {
			"visible_target": true, "target_distance": 18.0,
			"objective_available": true, "ammo_ratio": 1.0, "reserve": 90, "health_ratio": 1.0,
		},
		"support_task": {
			"objective_available": true, "support_available": true, "support_urgent": true,
			"ammo_ratio": 1.0, "reserve": 90, "health_ratio": 1.0,
		},
	}
	var out := {}
	for personality in ["assault", "cautious", "cooperative"]:
		var profile: Dictionary = BotProfile.build(
			"normal", "fixed", personality, 88, "性格支援实验:T", []
		)
		var params: Dictionary = profile.get("params", {}) as Dictionary
		var entries := {}
		for name in contexts:
			var ctx: Dictionary = (contexts[name] as Dictionary).duplicate(true)
			ctx.merge({
				"aggression": profile.get("aggression", 0.5),
				"patience": profile.get("patience", 0.5),
				"teamwork": profile.get("teamwork", 0.5),
				"retreat_threshold": float(params.get("retreat_health_ratio", 0.35)),
			})
			var result: Dictionary = BotDecision.decide(ctx, "", 0.0)
			var rows := {}
			for row in result.get("candidates", []):
				rows[String(row.action)] = snappedf(float(row.score), 0.01)
			entries[name] = {
				"action": String(result.action),
				"scores": rows,
			}
		out[personality] = {
			"aggression": profile.get("aggression", 0.5),
			"patience": profile.get("patience", 0.5),
			"teamwork": profile.get("teamwork", 0.5),
			"contexts": entries,
		}
	return out
