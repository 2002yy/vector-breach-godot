extends SceneTree
## Localhost TCP server for ObservationBehaviorEnv (R64-A P0).
## Protocol: one JSON object per line request/response.
##   {"cmd":"reset","seed":64000,"scenario":"corridor_flank","control":"rule_default"}
##   {"cmd":"step","yaw":null}   (yaw omitted/null = built-in rule view)
##   {"cmd":"ping"} / {"cmd":"close"}

const EnvScript = preload("res://scripts/training/ObservationBehaviorEnv.gd")
const IDLE_SPIN_FRAMES := 30
const IDLE_SLEEP_MSEC := 2

var _env: Node3D
var _server := TCPServer.new()
var _peer: StreamPeerTCP
var _buffer := ""
var _port := 45874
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
	_port = int(_arg_value("--port", "45874"))
	_env = EnvScript.new()
	_env.name = "ObservationBehaviorEnv"
	root.add_child(_env)
	await process_frame
	if _server.listen(_port, "127.0.0.1") != OK:
		push_error("cannot listen on port %d" % _port)
		quit(1)
		return
	print("OBSERVATION_ENV_READY port=", _port)
	while true:
		await process_frame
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
				var result: Dictionary = _env.call(
					"reset",
					int(dict.get("seed", 0)),
					String(dict.get("scenario", "")),
					String(dict.get("control", "rule_default")),
				)
				if result.has("error"):
					result["ok"] = false
					_send(result)
				else:
					result["ok"] = true
					_send(result)
			elif command == "step":
				var result_step: Dictionary
				if dict.has("yaw") and dict.get("yaw") != null:
					result_step = _env.call("step", float(dict.get("yaw")))
				else:
					result_step = _env.call("step")
				result_step["ok"] = true
				_send(result_step)
			elif command == "snapshot":
				var result_snap: Dictionary = _env.call("snapshot")
				result_snap["ok"] = true
				_send(result_snap)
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
	_idle_frames += 1
	if _idle_frames >= IDLE_SPIN_FRAMES:
		OS.delay_msec(IDLE_SLEEP_MSEC)


func _send(payload: Dictionary) -> void:
	if _peer == null:
		return
	var bytes := (JSON.stringify(payload) + "\n").to_utf8_buffer()
	_peer.put_data(bytes)
