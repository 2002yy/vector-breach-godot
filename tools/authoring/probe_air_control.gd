extends Node3D
## R57 air-control probe: real Player, flat fixture, three movement schemes,
## fixed synthetic input on the same ticks. Records per-tick traces so the
## reducer can compute how much horizontal speed a scheme allows while airborne.
##
## The flat plane is deliberate: airborne acceleration must be measured without
## stairs, slopes or collision pushback, otherwise the number confuses air
## control with map geometry. Map routes are covered separately.

const SCHEMES := ["current", "legacy_16", "modern_cs"]
const CASES := ["air_forward", "air_strafe", "air_idle"]
const ACTIONS := ["move_forward", "move_backward", "move_left", "move_right", "walk", "crouch", "jump"]

var rate := 60
var output := ""
var player: CharacterBody3D
var weapons: Node
var scheme_index := 0
var case_index := -1
var tick := 0
var rows: Array = []
var trace: Array = []
var finished := false
var case_pending := false
var stable_ticks := 0
var launch_tick := -1
var landing_tick := -1


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() != 2:
		_fail("Expected <output.json> <60|120>")
		return
	output = args[0]
	rate = int(args[1])
	if rate not in [60, 120] or FileAccess.file_exists(output):
		_fail("Invalid rate or output exists")
		return
	Engine.physics_ticks_per_second = rate
	var floor_body := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(200, 1, 200)
	shape.shape = box
	floor_body.position.y = -0.5
	floor_body.add_child(shape)
	add_child(floor_body)
	GameState.reset_runtime_state()
	RoundManager.set_warmup()


func _physics_process(delta: float) -> void:
	if finished or case_pending:
		return
	if player == null:
		stable_ticks = stable_ticks + 1 if absf(delta - 1.0 / rate) < 0.000000001 else 0
		if stable_ticks >= 3:
			_spawn()
		return
	if absf(delta - 1.0 / rate) > 0.000000001:
		_fail("Physics clock drift")
		return
	var name: String = CASES[case_index]
	if name == "air_forward" and tick == 30:
		Input.action_press("jump")
		Input.action_press("move_forward")
		launch_tick = tick
	if name == "air_strafe":
		if tick == 0:
			Input.action_press("move_forward")
		# Run for one second, jump, then rotate the wish direction 90 degrees
		# three ticks later, once the launch sample is unambiguous. Classic air
		# strafing can only add the 30 u/s projection cap on the new axis; a
		# ground-style model keeps accelerating toward its full air cap.
		if tick == 60:
			Input.action_press("jump")
			launch_tick = tick
		if tick == 63:
			Input.action_release("move_forward")
			Input.action_press("move_right")
	if name == "air_idle" and tick == 30:
		Input.action_press("jump")
		launch_tick = tick
	if tick == launch_tick + 1:
		Input.action_release("jump")
	weapons.tick(delta, false, false, player)
	tick += 1


func _spawn() -> void:
	GameState.player_spawn = Vector3(0, 0.9, 0)
	GameState.player_spawn_yaw_radians = 0.0
	player = load("res://scenes/player/Player.tscn").instantiate()
	add_child(player)
	weapons = load("res://scenes/combat/WeaponSystem.tscn").instantiate()
	weapons.name = "WeaponSystem"
	add_child(weapons)
	weapons.configure_default_loadout()
	player.movement_step.connect(_record)
	_next_case()


func _next_case() -> void:
	case_pending = false
	for action in ACTIONS:
		Input.action_release(action)
	if case_index >= 0:
		rows.append({"scheme": SCHEMES[scheme_index], "case": CASES[case_index], "trace": trace})
	case_index += 1
	if case_index >= CASES.size():
		case_index = 0
		scheme_index += 1
	if scheme_index >= SCHEMES.size():
		_save()
		return
	trace = []
	tick = 0
	launch_tick = -1
	landing_tick = -1
	player.reset_to_spawn()
	player.set_movement_scheme(SCHEMES[scheme_index])
	player.set_controls_enabled(true)
	player.set_mouse_capture_enabled(false)
	weapons.cancel_scope()
	if not weapons.purchase_weapon("rifle"):
		_fail("Real weapon setup failed")


func _record(sample: Dictionary) -> void:
	if finished or case_pending:
		return
	if absf(float(sample.delta) - 1.0 / rate) > 0.000000001:
		_fail("Recorded physics clock drift")
		return
	var context: Dictionary = weapons.get_movement_context()
	trace.append({
		"tick": tick,
		"direction": [sample.input.direction.x, sample.input.direction.y],
		"position": [sample.position.x, sample.position.y, sample.position.z],
		"velocity": [sample.velocity.x, sample.velocity.y, sample.velocity.z],
		"jump_requested": sample.input.jump,
		"jumped": sample.jumped,
		"grounded_before": sample.grounded_before,
		"grounded": sample.grounded_after,
		"weapon_id": context.weapon_id,
		"speed_limit": player.resolve_final_move_speed(bool(sample.input.walk))
	})
	var name: String = CASES[case_index]
	if (
		landing_tick < 0
		and launch_tick >= 0
		and tick > launch_tick
		and bool(sample.grounded_after)
		and not bool(sample.jumped)
	):
		landing_tick = tick
	# Stop one second after landing so the trace always contains the full arc;
	# the frame cap keeps a failed jump from hanging the run.
	if landing_tick >= 0 and tick >= landing_tick + rate or tick >= int(rate * 3.0):
		case_pending = true
		player.set_controls_enabled(false)
		_next_case.call_deferred()


func _save() -> void:
	finished = true
	player.set_controls_enabled(false)
	weapons.cancel_scope()
	var report := {
		"schema": 1,
		"kind": "synthetic_flat_air_control",
		"physics_rate": rate,
		"engine_hash": Engine.get_version_info().hash,
		"engine_version": Engine.get_version_info().string,
		"fixture": {"floor_size": [200, 1, 200], "floor_top_y": 0.0},
		"source_lock": {
			"scripts/player/PlayerController.gd": FileAccess.get_sha256("res://scripts/player/PlayerController.gd"),
			"scripts/player/ClassicMovementRules.gd": FileAccess.get_sha256("res://scripts/player/ClassicMovementRules.gd"),
			"scenes/player/Player.tscn": FileAccess.get_sha256("res://scenes/player/Player.tscn"),
			"scripts/combat/WeaponSystem.gd": FileAccess.get_sha256("res://scripts/combat/WeaponSystem.gd"),
			"tools/authoring/probe_air_control.gd": FileAccess.get_sha256("res://tools/authoring/probe_air_control.gd"),
			"project.godot": FileAccess.get_sha256("res://project.godot")
		},
		"rows": rows
	}
	var file := FileAccess.open(output, FileAccess.WRITE)
	if file == null:
		_fail("Cannot open new report")
		return
	file.store_string(JSON.stringify(report, "\t"))
	file.close()
	print("AIR_CONTROL_PROBE_OK rate=", rate, " rows=", rows.size())
	get_tree().quit(0)


func _fail(reason: String) -> void:
	finished = true
	push_error(reason)
	get_tree().quit(1)
