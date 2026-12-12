extends Node
## R57 AI experiment probe.
##
## Runs scripted, deterministic combat scenarios against the real
## TacticalBotBrain and records observable behaviour only. It never tunes AI
## parameters: the point of this probe is to show that the measured metrics
## *move* when behaviour provably differs (reaction time, flash), which is the
## precondition for judging any future AI change.
##
## Usage:
##   godot --headless --path <repo> --fixed-fps 60 --script \
##     tools/authoring/probe_ai_experiments.gd -- <output.json>
##
## Scenarios (all on a flat 40x40 m arena, real Player + real TacticalActor):
##   duel_stationary : bot engages a frozen target
##   duel_moving     : bot engages a target moving on a fixed sinusoid
##   post_flash      : bot engages, is flashed mid-fight (or not, as control)

const ACTOR_SCENE = preload("res://scenes/combat/TacticalActor.tscn")
const PLAYER_SCENE = preload("res://scenes/player/Player.tscn")

const FRAMES := 60
const ENGAGE_FRAMES := 300
const FLASH_FRAME := 90
const FLASH_DURATION := 1.2

var output := ""
var results: Array = []
var finished := false


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() != 1:
		_fail("Expected <output.json>")
		return
	output = args[0]
	if FileAccess.file_exists(output):
		_fail("Output exists")
		return
	await _run_all()


func _run_all() -> void:
	# Each scenario runs twice with the same explicit RNG seed. The brain
	# otherwise seeds itself from the actor instance id, which changes per run and
	# would turn dodge/crouch/pick randomness into unexplained variance.
	for reaction in [0.05, 0.34, 1.20]:
		for repeat in 2:
			await _scenario("duel_stationary", reaction, false, 0.0, repeat)
	for reaction in [0.05, 0.34, 1.20]:
		for repeat in 2:
			await _scenario("duel_moving", reaction, false, 3.0, repeat)
	for flash in [false, true]:
		for repeat in 2:
			await _scenario("post_flash", 0.34, flash, 0.0, repeat)
	_save()


func _scenario(kind: String, reaction: float, flash: bool, speed: float, repeat: int) -> void:
	var fixture := await _make_fixture()
	var player: CharacterBody3D = fixture.player
	var actor: CharacterBody3D = fixture.actor
	actor.call(
		"configure_from_record",
		{
			"name": "实验机器人",
			"team": "enemy",
			"aiEnabled": true,
			"aiReactionTime": reaction,
			"aiAimAcquisitionTime": reaction,
			"aiDamage": 1,
		}
	)
	var rng: RandomNumberGenerator = actor.get_node("TacticalBotBrain").get("_rng")
	var seed_value := 1701 + int(round(reaction * 100.0)) + (1000 if flash else 0) + int(speed)
	rng.seed = seed_value
	RoundManager.set_live()
	var first_shot := -1
	var last_shot := -1
	var shots := 0
	var shots_at_flash := -1
	var shots_while_flashed := -1
	var resume_frame := -1
	var seen_flash := false
	for frame in range(ENGAGE_FRAMES):
		# Deterministic scripted target motion; no AI or physics decides it.
		if speed > 0.0:
			var t := float(frame) / FRAMES
			player.global_position = Vector3(3.0 * sin(TAU * t / 2.0), 1.05, 0.0)
		if flash and frame == FLASH_FRAME:
			actor.call("apply_flash_effect", 1.0, FLASH_DURATION)
			seen_flash = true
			shots_at_flash = shots
		# Keep the target alive so every run observes the same window.
		GameState.player_health = 100
		await get_tree().physics_frame
		var ai := (actor.call("get_combat_snapshot") as Dictionary).get("ai", {}) as Dictionary
		var count := int(ai.get("shots", 0))
		if count > 0 and first_shot < 0:
			first_shot = frame
		if count > shots:
			last_shot = frame
			shots = count
		var flashed := float(actor.call("get_flash_intensity")) > 0.05
		if flash and seen_flash and not flashed and resume_frame < 0:
			# Flash ended: remember when the brain regains visibility.
			resume_frame = frame
			shots_while_flashed = shots - shots_at_flash
	var after_flash_shots := -1
	if flash and shots_at_flash >= 0:
		if shots_while_flashed < 0:
			shots_while_flashed = shots - shots_at_flash
		after_flash_shots = shots - shots_at_flash - shots_while_flashed
	results.append(
		{
			"kind": kind,
			"reaction_s": reaction,
			"flash": flash,
			"target_speed_mps": speed,
			"repeat": repeat,
			"rng_seed": seed_value,
			"first_shot_frame": first_shot,
			"first_shot_latency_s": (first_shot - 0) / float(FRAMES) if first_shot >= 0 else -1.0,
			"shots_total": shots,
			"shots_at_flash_start": shots_at_flash,
			"shots_while_flashed": shots_while_flashed,
			"shots_after_flash": after_flash_shots,
			"resume_frame": resume_frame,
			"resume_after_flash_s": (
				(resume_frame - FLASH_FRAME) / float(FRAMES) if resume_frame >= 0 else -1.0
			),
			"last_shot_frame": last_shot,
		}
	)
	await _cleanup(fixture)


func _make_fixture() -> Dictionary:
	GameState.reset_runtime_state()
	GameState.player_team = "T"
	GameState.player_spawn = Vector3.ZERO
	RoundManager.set_warmup()
	var world := Node3D.new()
	add_child(world)
	var floor := StaticBody3D.new()
	floor.collision_layer = 1
	var floor_shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(40.0, 0.2, 40.0)
	floor_shape.shape = box
	floor.position = Vector3(0.0, -0.1, 0.0)
	floor.add_child(floor_shape)
	world.add_child(floor)
	var player := PLAYER_SCENE.instantiate() as CharacterBody3D
	player.position = Vector3(0.0, 1.05, 0.0)
	world.add_child(player)
	player.call("set_controls_enabled", false)
	player.call("set_movement_enabled", false)
	var actor := ACTOR_SCENE.instantiate() as CharacterBody3D
	actor.position = Vector3(0.0, 1.15, 6.0)
	world.add_child(actor)
	await get_tree().physics_frame
	return {"world": world, "player": player, "actor": actor}


func _cleanup(fixture: Dictionary) -> void:
	(fixture.world as Node).queue_free()
	await get_tree().physics_frame
	await get_tree().process_frame


func _save() -> void:
	finished = true
	var report := {
		"schema": 1,
		"kind": "ai_behaviour_experiment",
		"physics_rate": FRAMES,
		"engage_frames": ENGAGE_FRAMES,
		"flash_frame": FLASH_FRAME,
		"flash_duration_s": FLASH_DURATION,
		"engine_version": Engine.get_version_info().string,
		"source_lock": {
			"scripts/ai/TacticalBotBrain.gd": FileAccess.get_sha256("res://scripts/ai/TacticalBotBrain.gd"),
			"scripts/combat/TacticalActor.gd": FileAccess.get_sha256("res://scripts/combat/TacticalActor.gd"),
			"scenes/combat/TacticalActor.tscn": FileAccess.get_sha256("res://scenes/combat/TacticalActor.tscn"),
			"tools/authoring/probe_ai_experiments.gd": FileAccess.get_sha256("res://tools/authoring/probe_ai_experiments.gd"),
		},
		"results": results,
	}
	var file := FileAccess.open(output, FileAccess.WRITE)
	if file == null:
		_fail("Cannot open output")
		return
	file.store_string(JSON.stringify(report, "\t"))
	file.close()
	print("AI_EXPERIMENT_PROBE_OK rows=", results.size())
	get_tree().quit(0)


func _fail(reason: String) -> void:
	finished = true
	push_error(reason)
	get_tree().quit(1)
