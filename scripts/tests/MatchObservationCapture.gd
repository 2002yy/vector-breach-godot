extends Node
## Short real-match first-person spectator capture for R64-B observation A/B.
## Starts a real 5v5 match on an official map, attaches the existing spectator
## camera in first-person mode to a CT bot, and records a short live segment.
## Intended for --write-movie evidence capture only; never changes defaults.

const MAIN_SCENE = preload("res://scenes/Main.tscn")
const DURATION := 8.0

var _main: Node3D
var _player: CharacterBody3D
var _spectator: Node
var _sandbox: Node
var _elapsed := 0.0
var _mode := "off"
var _map_id := "dustline-depths"
var _seed := 1
var _started := false


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	for index in range(args.size() - 1):
		if String(args[index]) == "--mode":
			_mode = String(args[index + 1])
		if String(args[index]) == "--map":
			_map_id = String(args[index + 1])
		if String(args[index]) == "--seed":
			_seed = int(String(args[index + 1]))
	GameState.reset_runtime_state()
	RoundManager.set_warmup()
	GameState.match_serial = _seed - 1
	GameState.bot_difficulty = "normal"
	GameState.bot_personality_mode = "off"
	GameState.bot_personality = "assault"
	GameState.bot_observation_mode = _mode
	_main = MAIN_SCENE.instantiate() as Node3D
	add_child(_main)
	await get_tree().physics_frame
	await get_tree().process_frame
	var option := {
		"id": _map_id,
		"name": _map_id,
		"preview": "",
		"description": "R64-B match observation capture",
		"recommended_use": "visual A/B capture",
	}
	var options: Array = _main.get("level_options") as Array
	options.append(option)
	_main.set("selected_level_index", options.size() - 1)
	_main.get_node("StartMenu").call("set_map_options", options, options.size() - 1)
	_main.call("_on_team_selected", "CT")
	await _main.call("_on_start_pressed")
	for _frame in range(8):
		await get_tree().physics_frame
	_player = _main.get_node("Player") as CharacterBody3D
	_sandbox = _main.get_node("CombatSandbox") as Node3D
	_spectator = _main.get("spectator") as Node
	_player.call("set_controls_enabled", false)
	_player.set_physics_process(false)
	# Enter live play quickly instead of waiting through the buy timer.
	if _main.has_method("_on_player_ready"):
		_main.call("_on_player_ready")
	var deadline := Time.get_ticks_msec() + 15000
	while RoundManager.state != RoundManager.RoundState.LIVE and Time.get_ticks_msec() < deadline:
		await get_tree().physics_frame
	_spectator.call("begin", _player, "CT")
	_spectator.call("select_index", 0)
	if not bool(_spectator.get("first_person")):
		_spectator.call("toggle_mode")
	var capture_target := _spectator.get("target") as CharacterBody3D
	if capture_target == null or not capture_target.has_node("TacticalBotBrain"):
		push_error("Match observation capture found no spectate target")
		get_tree().quit(1)
		return
	_started = true
	print(
		"MATCH_CAPTURE_READY mode=%s map=%s seed=%d target=%s style=%s"
		% [
			_mode, _map_id, _seed, String(capture_target.name),
			String(capture_target.get_node("TacticalBotBrain").get("_view").observation_style),
		]
	)


func _physics_process(delta: float) -> void:
	if not _started:
		return
	_elapsed += delta
	if _elapsed >= DURATION:
		var target: CharacterBody3D = null
		if _spectator != null:
			target = _spectator.get("target") as CharacterBody3D
		var style := ""
		var state := ""
		if target != null and target.has_node("TacticalBotBrain"):
			var brain := target.get_node("TacticalBotBrain")
			style = String(brain.get("_view").observation_style)
			state = String(brain.call("get_snapshot").get("state", ""))
		print(
			"MATCH_OBSERVATION_CAPTURE_OK mode=%s map=%s seed=%d duration=%.2f bot_style=%s bot_state=%s"
			% [_mode, _map_id, _seed, _elapsed, style, state]
		)
		get_tree().quit(0)
