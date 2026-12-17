extends SceneTree
## R62-F P3 experiment-only GDScript 102-dim MLP inference benchmark.
## Loads a 102-dim policy JSON, computes legal features via LearnedMovePolicy's
## verified 94-dim extractor + 8 probes, measures pure batch inference latency
## and in-engine end-to-end (RealMapTrainingEnv step + feature extraction +
## GDScript forward) cost. No formal runtime AI change.
## Usage: godot --headless --fixed-fps 60 --path <repo> --script ... -- <out.json> <policy.json>

const EnvScript = preload("res://scripts/training/RealMapTrainingEnv.gd")
const LearnedMovePolicyScript = preload("res://scripts/ai/LearnedMovePolicy.gd")

var _input_dim := 0
var _output_dim := 0
var _mean: Array = []
var _std: Array = []
var _layers: Array = []
var _packed_layers: Array = []


func _initialize() -> void:
	_run.call_deferred()


func _load_policy(path: String) -> bool:
	if not FileAccess.file_exists(path):
		return false
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not parsed is Dictionary:
		return false
	var data := parsed as Dictionary
	_input_dim = int(data.get("input_dim", 0))
	_output_dim = int(data.get("output_dim", 0))
	if _input_dim != 102 or _output_dim != 33:
		push_error("expected 102/33 policy, got %d/%d" % [_input_dim, _output_dim])
		return false
	var norm: Dictionary = data.get("normalization", {}) as Dictionary
	_mean = (norm.get("mean", []) as Array).duplicate()
	_std = norm.get("std", []) as Array
	if _mean.size() != _input_dim or _std.size() != _input_dim:
		return false
	_packed_layers = []
	for layer_variant in data.get("layers", []) as Array:
		var layer := layer_variant as Dictionary
		var weight: Array = layer.get("weight", []) as Array
		var bias: Array = layer.get("bias", []) as Array
		var out_dim := weight.size()
		var in_dim := (weight[0] as Array).size() if out_dim > 0 else 0
		var flat := PackedFloat32Array()
		flat.resize(out_dim * in_dim)
		var offset := 0
		for row_variant in weight:
			for value in row_variant as Array:
				flat[offset] = float(value)
				offset += 1
		var flat_bias := PackedFloat32Array()
		flat_bias.resize(out_dim)
		for index in range(out_dim):
			flat_bias[index] = float(bias[index])
		_packed_layers.append({"in": in_dim, "out": out_dim, "weight": flat, "bias": flat_bias})
	return true


func _extract_102(legal: Dictionary) -> Array:
	var features: Array = LearnedMovePolicyScript.extract_features(legal)
	var probes: Array = legal.get("obstacle_probes", []) as Array
	for index in range(8):
		var value := float(probes[index]) if index < probes.size() else 0.0
		features.append(clampf(value / 3.0, 0.0, 1.0))
	return features


func _forward_logits(features: Array) -> PackedFloat32Array:
	var current := PackedFloat32Array()
	current.resize(_input_dim)
	for index in range(_input_dim):
		var std := float(_std[index])
		if absf(std) < 1e-6:
			std = 1.0
		current[index] = (float(features[index]) - float(_mean[index])) / std
	var layer_count := _packed_layers.size()
	for layer_index in range(layer_count):
		var layer: Dictionary = _packed_layers[layer_index] as Dictionary
		var weight: PackedFloat32Array = layer["weight"] as PackedFloat32Array
		var bias: PackedFloat32Array = layer["bias"] as PackedFloat32Array
		var out_dim := int(layer["out"])
		var in_dim := int(layer["in"])
		var next := PackedFloat32Array()
		next.resize(out_dim)
		var is_output := layer_index == layer_count - 1
		var offset := 0
		for out_index in range(out_dim):
			var total := bias[out_index]
			for in_index in range(in_dim):
				total += weight[offset + in_index] * current[in_index]
			next[out_index] = total if is_output else maxf(0.0, total)
			offset += in_dim
		current = next
	return current


func _argmax(logits: PackedFloat32Array) -> int:
	var best := 0
	var best_value := -INF
	for index in range(logits.size()):
		if logits[index] > best_value:
			best_value = logits[index]
			best = index
	return best


func _percentile(sorted_values: Array, fraction: float) -> float:
	if sorted_values.is_empty():
		return 0.0
	var index := clampi(int(float(sorted_values.size() - 1) * fraction), 0, sorted_values.size() - 1)
	return float(sorted_values[index])


func _latency_stats(values: Array) -> Dictionary:
	var sorted_values: Array = values.duplicate()
	sorted_values.sort()
	var total := 0.0
	for value in sorted_values:
		total += float(value)
	return {
		"runs": sorted_values.size(),
		"mean_ms": snappedf(total / maxf(1.0, float(sorted_values.size())), 0.004),
		"p50_ms": snappedf(_percentile(sorted_values, 0.5), 0.004),
		"p95_ms": snappedf(_percentile(sorted_values, 0.95), 0.004),
		"p99_ms": snappedf(_percentile(sorted_values, 0.99), 0.004),
	}


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() < 2:
		push_error("usage: <out.json> <policy.json>")
		quit(1)
		return
	var out_path := String(args[0])
	var policy_path := String(args[1])
	if not _load_policy(policy_path):
		quit(1)
		return
	var report := {
		"kind": "r62f_gs_policy_102",
		"policy": policy_path,
		"mode": "default_runtime_mode",
		"inference_batches": {},
		"tasks": [],
		"trials": 6,
	}
	# Pure inference latency on deterministic synthetic feature rows.
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261216
	var synthetic: Array = []
	for _row in range(10):
		var row: Array = []
		for _feature in range(102):
			row.append(rng.randf())
		synthetic.append(row)
	for batch_size in [1, 5, 10]:
		var rows: Array = []
		for index in range(batch_size):
			rows.append(synthetic[index])
		for _warmup in range(20):
			for row in rows:
				_forward_logits(row)
		var samples: Array = []
		var reps := 200 if batch_size == 1 else 100
		for _rep in range(reps):
			var began := Time.get_ticks_usec()
			for row in rows:
				_forward_logits(row)
			samples.append(float(Time.get_ticks_usec() - began) / 1000.0)
		report.inference_batches[str(batch_size)] = _latency_stats(samples)
	# End-to-end in-engine loop on real-map tasks (env + features + GDScript MLP).
	var env: Node3D = EnvScript.new()
	root.add_child(env)
	await process_frame
	await physics_frame
	await process_frame
	var task_specs := [
		{"level": "L4", "map_id": "gatehouse", "seed": 50000},
		{"level": "L5", "map_id": "mirage-classic-local", "seed": 50000},
		{"level": "L6", "map_id": "mirage-classic-local", "seed": 50000},
		{"level": "L7", "map_id": "mirage-classic-local", "seed": 50000},
	]
	var sample_legal: Dictionary = {}
	var sample_features: Array = []
	var total_steps := 0
	var total_env_seconds := 0.0
	var total_infer_seconds := 0.0
	var total_episode_wall := 0.0
	for spec_variant in task_specs:
		var spec := spec_variant as Dictionary
		var reset_began := Time.get_ticks_usec()
		var reset_result: Dictionary = await env.call(
			"reset", int(spec.seed), "fast", String(spec.level),
			String(spec.map_id), "hybrid"
		)
		var reset_ms := float(Time.get_ticks_usec() - reset_began) / 1000.0
		var obs: Dictionary = reset_result.get("observation", {}) as Dictionary
		var info: Dictionary = reset_result.get("info", {}) as Dictionary
		if sample_legal.is_empty():
			sample_legal = obs
			sample_features = _extract_102(obs)
		var features := _extract_102(obs)
		var done := false
		var success := false
		var steps := 0
		var step_infer_usec := 0
		var episode_began := Time.get_ticks_usec()
		var last_info: Dictionary = info
		while not done and steps < 650:
			var feature_began := Time.get_ticks_usec()
			var action := _argmax(_forward_logits(features))
			step_infer_usec += Time.get_ticks_usec() - feature_began
			var step_began := Time.get_ticks_usec()
			var result: Dictionary = await env.call("step", action, 8)
			total_env_seconds += float(Time.get_ticks_usec() - step_began) / 1_000_000.0
			steps += 1
			total_steps += 1
			done = bool(result.get("terminated", false)) or bool(result.get("truncated", false))
			success = bool(result.get("terminated", false))
			last_info = result.get("info", {}) as Dictionary
			var next_obs: Dictionary = result.get("observation", {}) as Dictionary
			var feature_re_began := Time.get_ticks_usec()
			features = _extract_102(next_obs)
			step_infer_usec += Time.get_ticks_usec() - feature_re_began
		var episode_wall := float(Time.get_ticks_usec() - episode_began) / 1_000_000.0
		total_episode_wall += episode_wall
		total_infer_seconds += float(step_infer_usec) / 1_000_000.0
		report.tasks.append({
			"level": spec.level, "map_id": spec.map_id, "seed": spec.seed,
			"success": success, "steps": steps,
			"wall_seconds": snappedf(episode_wall, 4),
			"steps_per_real_second": snappedf(float(steps) / maxf(episode_wall, 1e-6), 1),
			"reset_ms": snappedf(reset_ms, 0.01),
			"mean_policy_ms_per_step": snappedf(
				float(step_infer_usec) / 1000.0 / maxf(1.0, float(steps)), 0.004
			),
			"last_info": {
				"waypoint_index": last_info.get("waypoint_index", -1),
				"waypoints_total": last_info.get("waypoints_total", 0),
				"distance_to_goal": last_info.get("distance_to_goal", -1.0),
			},
		})
	report["e2e"] = {
		"env_steps": total_steps,
		"env_steps_per_real_second": snappedf(float(total_steps) / maxf(total_episode_wall, 1e-6), 1),
		"in_engine_inference_ms_per_step": snappedf(
			total_infer_seconds * 1000.0 / maxf(1.0, float(total_steps)), 0.004
		),
		"env_step_ms_share": snappedf(total_env_seconds * 1000.0 / maxf(1.0, float(total_steps)), 0.004),
		"wall_seconds": snappedf(total_episode_wall, 3),
	}
	var sample_logits: Array = []
	if not sample_features.is_empty():
		for value in _forward_logits(sample_features):
			sample_logits.append(float(value))
	report["feature_sample"] = {
		"legal": sample_legal, "features": sample_features, "logits": sample_logits
	}
	var file := FileAccess.open(out_path, FileAccess.WRITE)
	if file != null:
		file.store_string(JSON.stringify(report, "\t"))
		file.close()
	print("GS_POLICY_102_OK ", JSON.stringify(report.e2e))
	quit(0)
