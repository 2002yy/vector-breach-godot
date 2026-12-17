extends SceneTree
## Persistent localhost TCP server for MovementTrainingEnv (R62-C).
##
## Protocol: one JSON object per line request/response.
##   {"cmd":"reset","seed":123,"mode":"fast","level":"L2"} -> {"ok":true,"observation":{...},"info":{...}}
##   {"cmd":"step","action":17,"frames":8}      -> {"ok":true,"observation":{...},"reward":...,"terminated":...,"truncated":...,"info":{...}}
##   {"cmd":"ping"}                             -> {"ok":true,"pong":true}
##   {"cmd":"close"}                            -> {"ok":true}; server exits
##
## Usage:
##   godot --headless --fixed-fps 60 --path <repo> \
##     --script tools/authoring/movement_env_server.gd -- --port <port>

const EnvScript = preload("res://scripts/training/MovementTrainingEnv.gd")

const IDLE_SPIN_FRAMES := 30
const IDLE_SLEEP_MSEC := 2

var _env: Node3D
var _server := TCPServer.new()
var _peer: StreamPeerTCP
var _buffer := ""
var _port := 45871
var _idle_frames := 0


func _initialize() -> void:
	_run.call_deferred()


func _arg_value(name: String, fallback: String) -> String:
	var args := OS.get_cmdline_user_args()
	for index in range(args.size() - 1):
		if String(args[index]) == name:
			return String(args[index + 1])
	return fallback


func _run() -> void:
	_port = int(_arg_value("--port", "45871"))
	_env = EnvScript.new()
	_env.name = "MovementTrainingEnv"
	root.add_child(_env)
	await process_frame
	await physics_frame
	await process_frame
	# Freeze only the actor while idle so fixed-frame steps cannot drift.
	_env.call("set_idle_frozen", true)
	if _server.listen(_port, "127.0.0.1") != OK:
		push_error("cannot listen on port %d" % _port)
		quit(1)
		return
	print("MOVEMENT_ENV_READY port=", _port)
	while true:
		await process_frame
		_env.call("set_idle_frozen", true)
		if _peer == null:
			if _server.is_connection_available():
				_peer = _server.take_connection()
				_peer.set_no_delay(true)
				_buffer = ""
				_idle_frames = 0
			else:
				_idle_wait()
			continue
		_peer.poll()
		if _peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
			_peer = null
			_buffer = ""
			continue
		var available := _peer.get_available_bytes()
		if available > 0:
			var chunk_result: Array = _peer.get_data(available)
			if int(chunk_result[0]) == OK:
				var chunk: PackedByteArray = chunk_result[1] as PackedByteArray
				_buffer += chunk.get_string_from_utf8()
		if available <= 0 and _buffer.find("\n") < 0:
			_idle_wait()
		else:
			_idle_frames = 0
		while _buffer.find("\n") >= 0:
			var newline := _buffer.find("\n")
			var line := _buffer.substr(0, newline).strip_edges()
			_buffer = _buffer.substr(newline + 1)
			if line.is_empty():
				continue
			var request: Variant = JSON.parse_string(line)
			if not request is Dictionary:
				_send({"ok": false, "error": "invalid_json"})
				continue
			var dict := request as Dictionary
			var command := String(dict.get("cmd", ""))
			if command == "ping":
				_send({"ok": true, "pong": true})
			elif command == "reset":
				_env.call("set_idle_frozen", false)
				var result: Dictionary = await _env.call(
					"reset",
					int(dict.get("seed", 0)),
					String(dict.get("mode", "fast")),
					String(dict.get("level", "r62c"))
				)
				result["ok"] = true
				_send(result)
			elif command == "step":
				_env.call("set_idle_frozen", false)
				var result_step: Dictionary = await _env.call(
					"step", int(dict.get("action", 0)), int(dict.get("frames", 8))
				)
				result_step["ok"] = true
				_send(result_step)
			elif command == "close":
				_send({"ok": true})
				if _peer != null:
					_peer.disconnect_from_host()
				quit(0)
				return
			else:
				_send({"ok": false, "error": "unknown_command"})
		if _peer == null:
			continue


func _idle_wait() -> void:
	# Headless fixed-fps loops spin at full CPU when idle. Spin briefly so
	# request/response gaps during rollout stay low-latency, then yield so
	# Python PPO updates and evaluations are not starved by idle env servers.
	_idle_frames += 1
	if _idle_frames >= IDLE_SPIN_FRAMES:
		OS.delay_msec(IDLE_SLEEP_MSEC)


func _send(payload: Dictionary) -> void:
	if _peer == null:
		return
	var bytes := (JSON.stringify(payload) + "\n").to_utf8_buffer()
	_peer.put_data(bytes)
