extends SceneTree
## Shipped-package acceptance: three maps load in one process with the real radar
## sidecar, the production static-batch cells and working AI movement defaults.
##
## Usage:
##   godot --headless --main-pack <candidate>/VectorBreach.pck \
##     --script tools/authoring/probe_package_acceptance.gd -- \
##     <candidate>/VectorBreach-radar.pck <output.json>
##
## The probe mounts the sidecar the same way the exported EXE does (never
## overriding product resources), starts each map through the real menu path and
## requires: derived radar `ready` with the expected layer count, a non-zero
## static-batch group count, and positive AI movement defaults. It does not claim
## visual playability; that stays a manual step.

const MAPS := [
	{"id": "inferno-classic-local", "layers": 9},
	{"id": "mirage-classic-local", "layers": 9},
	{"id": "dustline-depths-original-local", "layers": 8},
]
const LOAD_TIMEOUT_MS := 240000
const RADAR_TIMEOUT_MS := 60000


func _initialize() -> void:
	_run.call_deferred()


func _fail(message: String) -> void:
	print("PACKAGE_FAIL ", message)
	quit(1)


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() != 2:
		_fail("usage: <sidecar.pck> <output.json>")
		return
	if FileAccess.file_exists(args[1]):
		_fail("output already exists: " + args[1])
		return
	if not ProjectSettings.load_resource_pack(args[0], false):
		_fail("radar sidecar did not mount")
		return
	var policy = load("res://scripts/ai/ActorMovementPolicy.gd")
	var defaults: Dictionary = policy.current_defaults()
	for key in ["run", "walk", "crouch", "water_shallow", "water_deep"]:
		var value = defaults.get(key)
		if not (value is float or value is int) or float(value) <= 0.0:
			_fail("AI movement default %s = %s" % [key, str(value)])
			return
	print("PACKAGE_DEFAULTS_OK ", JSON.stringify(defaults))
	var game := root.get_node("GameState")
	var main: Node3D = load("res://scenes/Main.tscn").instantiate()
	root.add_child(main)
	current_scene = main
	for _i in range(5):
		await physics_frame
	var rows: Array = []
	for entry in MAPS:
		var map_id := String(entry.id)
		var option := {
			"id": map_id,
			"name": map_id,
			"preview": "",
			"description": "package acceptance",
			"recommended_use": "acceptance",
		}
		var options: Array = main.get("level_options")
		options.append(option)
		main.set("selected_level_index", options.size() - 1)
		main.get_node("StartMenu").call("set_map_options", options, options.size() - 1)
		main.call("_on_team_selected", "CT")
		main.call("_on_start_pressed")
		print("PACKAGE_STAGE level=", map_id, " start")
		var level: Node = main.get_node("Level")
		var radar := main.get_node("CombatHud/HudRoot/Radar")
		var deadline := Time.get_ticks_msec() + LOAD_TIMEOUT_MS
		var timings: Dictionary = {}
		var loaded := false
		while Time.get_ticks_msec() < deadline:
			timings = level.get("last_load_timings")
			var phases: Dictionary = timings.get("visual_phases_ms", {})
			loaded = (
				String(timings.get("id", "")) == map_id
				and timings.has("visual_ms")
				and phases.has("static_batches")
			)
			if loaded:
				break
			await process_frame
		if not loaded:
			_fail("%s visual load did not finish; keys=%s" % [map_id, str(timings.keys())])
			return
		var atlas = radar.get("_atlas")
		var radar_deadline := Time.get_ticks_msec() + RADAR_TIMEOUT_MS
		while Time.get_ticks_msec() < radar_deadline:
			atlas = radar.get("_atlas")
			if atlas.level_id == map_id and atlas.status == "ready":
				break
			await process_frame
		atlas = radar.get("_atlas")
		if atlas.level_id != map_id or atlas.status != "ready":
			_fail("%s radar status=%s level=%s" % [map_id, str(atlas.status), str(atlas.level_id)])
			return
		var visual := main.get_node_or_null("Level/VisualRoot/LevelVisual") as Node3D
		var meta: Dictionary = {}
		if visual != null and visual.has_meta("source_static_batches"):
			meta = visual.get_meta("source_static_batches")
		var groups := int(meta.get("groups", 0))
		if groups <= 0:
			_fail("%s static batches groups=%d" % [map_id, groups])
			return
		var layers: Array = atlas.manifest.get("layers", [])
		if layers.size() != int(entry.layers):
			_fail("%s radar layers=%d expected=%d" % [map_id, layers.size(), int(entry.layers)])
			return
		rows.append(
			{
				"level": map_id,
				"match_active": game.match_active,
				"radar_status": atlas.status,
				"radar_layers": layers.size(),
				"expected_layers": int(entry.layers),
				"batch_groups": groups,
				"batch_source_instances": int(meta.get("source_instances", 0)),
				"batch_cell_size": float(meta.get("cell_size", 0.0)),
				"batch_build_ms": float(meta.get("build_ms", 0.0)),
				"batch_phase_ms": float(
					(timings.get("visual_phases_ms", {}) as Dictionary).get("static_batches", 0.0)
				),
				"level_load_timings": timings,
			}
		)
		print(
			"PACKAGE_MAP_OK level=",
			map_id,
			" batches=",
			groups,
			" merged=",
			int(meta.get("source_instances", 0)),
			" radar=",
			atlas.status,
			" layers=",
			layers.size()
		)
		main.call("_open_menu", true)
		await process_frame
		await process_frame
		main.call("_return_to_map_selection")
		for _i in range(10):
			await process_frame
	var file := FileAccess.open(args[1], FileAccess.WRITE)
	if file == null:
		_fail("cannot write " + args[1])
		return
	file.store_string(
		JSON.stringify(
			{
				"schema": 1,
				"kind": "shipped_package_acceptance",
				"ai_defaults": defaults,
				"maps": rows,
			},
			"\t"
		)
	)
	file.close()
	print("PACKAGE_ACCEPTANCE_OK maps=", rows.size())
	quit(0)
