extends SceneTree
## R59-A acceptance probe: does the team plan change what the T squad attacks?
##
## Boots a real match, optionally enables GameState.team_brain_enabled before the
## map starts, then waits for the first plant and records the plan the bots were
## given plus where the bomb actually went down.
##
## Usage:
##   godot --headless --path <repo> --script tools/authoring/probe_team_plan.gd \
##     -- <output.json> <level-id> <on|off> [seed]

var _main: Node3D


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() < 3:
		push_error("usage: <out.json> <level-id> <on|off>")
		quit(1)
		return
	var output: String = args[0]
	var level_id: String = args[1]
	var enabled: bool = args[2] == "on"
	var seed: int = int(args[3]) if args.size() > 3 else 1
	Engine.physics_ticks_per_second = 60
	var game := root.get_node("GameState")
	game.set("match_serial", seed - 1)
	game.set("team_brain_enabled", enabled)
	game.set("team_plan_version", 0)
	game.set("team_plan_travel_seconds", {})

	_main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(_main)
	current_scene = _main
	for _i in range(5):
		await physics_frame

	var option := {
		"id": level_id, "name": level_id, "preview": "",
		"description": "R59-A team plan probe", "recommended_use": "plan comparison",
	}
	var options: Array = _main.get("level_options")
	options.append(option)
	_main.set("selected_level_index", options.size() - 1)
	_main.get_node("StartMenu").call("set_map_options", options, options.size() - 1)
	_main.call("_on_team_selected", "CT")
	await _main.call("_on_start_pressed")
	var deadline := Time.get_ticks_msec() + 180000
	while not game.match_active and Time.get_ticks_msec() < deadline:
		await process_frame
	if not game.match_active:
		push_error("match did not start")
		quit(1)
		return

	var sandbox: Node = _main.get_node("CombatSandbox")
	var objectives: Array = []
	var carriers: Array = []
	var defenders: Array = []
	for actor in sandbox.get_children():
		if not actor is CharacterBody3D or not actor.has_node("TacticalBotBrain"):
			continue
		var brain: Node = actor.get_node("TacticalBotBrain")
		if String(actor.get("team")) == "CT":
			defenders.append({
				"name": String(actor.get("display_name")),
				"role": String(brain.get("objective_role")),
				"site": String(brain.get("plant_site_label")),
				"order": String(brain.get("team_order_role")),
				"kit": bool(actor.get("has_defuse_kit")),
			})
			continue
		if String(actor.get("team")) != "T":
			continue
		var row := {
			"name": String(actor.get("display_name")),
			"role": String(brain.get("objective_role")),
			"site": String(brain.get("plant_site_label")),
			"target": var_to_str(brain.get("objective_target")),
			"carrier": bool(brain.get("bomb_carrier")),
		}
		objectives.append(row)
		if row["carrier"]:
			carriers.append(row)

	var round_manager := root.get_node("RoundManager")
	var plant_site := ""
	var plant_frame := -1
	var frames := 0
	while frames < 240 * 60 and plant_site.is_empty():
		await physics_frame
		frames += 1
		if String(round_manager.call("get_state_name")) == "Bomb Planted":
			plant_site = String(round_manager.get("bomb_site"))
			plant_frame = frames
	var report := {
		"schema": 1,
		"enabled": enabled,
		"seed": seed,
		"level": level_id,
		"plan_version": int(game.get("team_plan_version")),
		"plan_travel": game.get("team_plan_travel_seconds"),
		"plan_snapshot": game.get("team_plan_snapshot"),
		"t_assignments": objectives,
		"ct_assignments": defenders,
		"carrier_site": carriers[0]["site"] if not carriers.is_empty() else "",
		"plant_site": plant_site,
		"plant_frame": plant_frame,
		"round_state": String(round_manager.call("get_state_name")),
	}
	var file := FileAccess.open(output, FileAccess.WRITE)
	if file == null:
		push_error("cannot write " + output)
		quit(1)
		return
	file.store_string(JSON.stringify(report, "\t"))
	file.close()
	print("TEAM_PLAN_PROBE_OK enabled=", enabled, " carrier_site=", report["carrier_site"],
		" plant=", plant_site, " frames=", frames)
	quit(0)
