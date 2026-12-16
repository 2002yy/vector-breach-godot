extends RefCounted
class_name LearnedMovePolicy
## Experiment-only learned movement policy runtime (R62-B).
##
## Pure GDScript MLP inference over legal-information features. It never reads
## hidden enemy state: extract_features() only consumes the `legal` section
## produced by BotMoveObservation, whose schema is whitelisted and tested
## against the Python training loader. Default runtime behavior does not use
## this class; only the opt-in closed-loop probe does.

const FEATURE_DIM := 94
const ACTION_COUNT := 33
const DIRECTION_BINS := 16
const SPEED_TIERS := 2
const SLOW_SPEED_SCALE := 0.6
const FAST_SPEED_SCALE := 1.0
const SPEED_TIER_SPLIT := 0.78

const MAP_IDS := ["gatehouse", "inferno-classic-local", "mirage-classic-local", "dustline-depths"]
const WEAPON_IDS := ["rifle", "smg", "sniper", "shotgun", "pistol", "knife"]
const STATE_NAMES := [
	"HOLD", "PATROL", "INVESTIGATE", "ACQUIRE", "ENGAGE",
	"RELOAD", "OBJECTIVE", "HOLD_ANGLE", "RETREAT",
]
const SPACE_CLASSES := ["corridor", "room", "open"]

var input_dim: int = 0
var output_dim: int = 0
var layers: Array = []
var normalize_mean: Array = []
var normalize_std: Array = []
var metadata: Dictionary = {}
var _packed_layers: Array = []
var _mean_packed: PackedFloat32Array = PackedFloat32Array()
var _std_packed: PackedFloat32Array = PackedFloat32Array()


static func encode_action(direction: Vector3, speed: float, move_speed: float) -> Dictionary:
	var planar := Vector3(direction.x, 0.0, direction.z)
	var ratio := speed / maxf(move_speed, 0.1)
	var stay := planar.length() < 0.01 or speed < 0.05
	var sector := -1
	var tier := -1
	var action := 0
	if not stay:
		var angle := atan2(planar.x, planar.z)
		if angle < 0.0:
			angle += TAU
		sector = int(floor(angle / (TAU / float(DIRECTION_BINS)) + 0.5)) % DIRECTION_BINS
		tier = 0 if ratio < SPEED_TIER_SPLIT else 1
		action = 1 + sector * SPEED_TIERS + tier
	return {
		"action": action,
		"stay": stay,
		"direction": [0.0, 0.0] if stay else [planar.normalized().x, planar.normalized().z],
		"speed": snappedf(speed, 0.001),
		"speed_ratio": snappedf(ratio, 0.001),
		"speed_tier": "still" if stay else ("slow" if tier == 0 else "fast"),
		"sector": sector,
		"tier": tier,
	}


static func decode_action(action: int) -> Dictionary:
	if action <= 0 or action >= ACTION_COUNT:
		return {
			"stay": true, "direction": Vector3.ZERO, "speed_scale": 0.0,
			"sector": -1, "speed_tier": -1,
		}
	var index := action - 1
	var sector := int(index / SPEED_TIERS)
	var tier := index % SPEED_TIERS
	var theta := TAU * float(sector) / float(DIRECTION_BINS)
	return {
		"stay": false,
		"direction": Vector3(sin(theta), 0.0, cos(theta)),
		"speed_scale": SLOW_SPEED_SCALE if tier == 0 else FAST_SPEED_SCALE,
		"sector": sector,
		"speed_tier": tier,
	}


func load_from_json(path: String) -> bool:
	if not FileAccess.file_exists(path):
		return false
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not parsed is Dictionary:
		return false
	return configure_from_dict(parsed as Dictionary)


func configure_from_dict(data: Dictionary) -> bool:
	if String(data.get("format", "")) != "mlp_v1":
		return false
	input_dim = int(data.get("input_dim", 0))
	output_dim = int(data.get("output_dim", 0))
	if input_dim != FEATURE_DIM or output_dim != ACTION_COUNT:
		return false
	var normalization: Dictionary = data.get("normalization", {}) as Dictionary
	normalize_mean = (normalization.get("mean", []) as Array).duplicate()
	normalize_std = (normalization.get("std", []) as Array).duplicate()
	if normalize_mean.size() != input_dim or normalize_std.size() != input_dim:
		return false
	var raw_layers: Array = data.get("layers", []) as Array
	if raw_layers.is_empty():
		return false
	layers = []
	_packed_layers = []
	_mean_packed = PackedFloat32Array()
	_std_packed = PackedFloat32Array()
	_mean_packed.resize(input_dim)
	_std_packed.resize(input_dim)
	for index in range(input_dim):
		_mean_packed[index] = float(normalize_mean[index])
		_std_packed[index] = float(normalize_std[index])
	var previous_dim := input_dim
	for layer_variant in raw_layers:
		var layer := layer_variant as Dictionary
		var weight: Array = layer.get("weight", []) as Array
		var bias: Array = layer.get("bias", []) as Array
		if weight.size() != bias.size() or weight.is_empty():
			return false
		var out_dim := weight.size()
		var flat_weight := PackedFloat32Array()
		flat_weight.resize(out_dim * previous_dim)
		var offset := 0
		for row_variant in weight:
			var row: Array = row_variant as Array
			if row.size() != previous_dim:
				return false
			for value_variant in row:
				flat_weight[offset] = float(value_variant)
				offset += 1
		var flat_bias := PackedFloat32Array()
		flat_bias.resize(out_dim)
		for index in range(out_dim):
			flat_bias[index] = float(bias[index])
		layers.append({"weight": weight, "bias": bias})
		_packed_layers.append({
			"weight": flat_weight, "bias": flat_bias, "in": previous_dim, "out": out_dim,
		})
		previous_dim = out_dim
	if previous_dim != output_dim:
		return false
	metadata = data.duplicate(true)
	return true


func predict_from_features(features: Array) -> Array:
	if _packed_layers.is_empty() or features.size() != input_dim:
		return []
	var current := PackedFloat32Array()
	current.resize(input_dim)
	for index in range(input_dim):
		var std := _std_packed[index]
		if absf(std) < 1e-6:
			std = 1.0
		current[index] = (float(features[index]) - _mean_packed[index]) / std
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
	var max_logit := -INF
	for value in current:
		max_logit = maxf(max_logit, value)
	var total_exp := 0.0
	var probabilities: Array = []
	probabilities.resize(current.size())
	for index in range(current.size()):
		var value := exp(current[index] - max_logit)
		probabilities[index] = value
		total_exp += value
	var divisor := maxf(total_exp, 1e-9)
	for index in range(probabilities.size()):
		probabilities[index] = float(probabilities[index]) / divisor
	return probabilities


func predict_batch(feature_rows: Array) -> Array:
	var outputs: Array = []
	for row_variant in feature_rows:
		outputs.append(predict_from_features(row_variant as Array))
	return outputs


static func _vec3(value: Variant) -> Vector3:
	if value is Array and (value as Array).size() >= 3:
		var array := value as Array
		return Vector3(float(array[0]), float(array[1]), float(array[2]))
	return Vector3.ZERO


static func _clamp01(value: float) -> float:
	return clampf(value, 0.0, 1.0)


static func _one_hot(identity: String, ids: Array) -> Array:
	var values: Array = []
	for id_variant in ids:
		values.append(1.0 if identity == String(id_variant) else 0.0)
	return values


static func _safe_ratio(value: float, maximum: float) -> float:
	if maximum <= 0.0:
		return 0.0
	return _clamp01(value / maximum)


static func extract_features(legal: Dictionary) -> Array:
	var features: Array = []
	# Map one-hot (4). [0..3]
	var map_id := String(legal.get("map_id", ""))
	features.append_array(_one_hot(map_id, MAP_IDS))
	var self_data: Dictionary = legal.get("self", {}) as Dictionary
	var pos := _vec3(self_data.get("position", [0.0, 0.0, 0.0]))
	var vel := _vec3(self_data.get("velocity", [0.0, 0.0, 0.0]))
	var yaw := float(self_data.get("yaw", 0.0))
	# Self (16). [4..19]
	features.append(pos.x / 50.0)
	features.append(pos.z / 50.0)
	features.append(pos.y / 10.0)
	features.append(vel.x / 6.0)
	features.append(vel.z / 6.0)
	features.append(sin(yaw))
	features.append(cos(yaw))
	features.append(_safe_ratio(float(self_data.get("health", 0.0)), float(self_data.get("max_health", 100.0))))
	features.append(1.0 if bool(self_data.get("crouching", false)) else 0.0)
	features.append(1.0 if bool(self_data.get("walking", false)) else 0.0)
	features.append(1.0 if bool(self_data.get("bomb_carrier", false)) else 0.0)
	features.append(1.0 if bool(self_data.get("defuse_kit", false)) else 0.0)
	features.append(_clamp01(float(self_data.get("ammo_ratio", 0.0))))
	features.append(_clamp01(float(self_data.get("reserve_ratio", 0.0))))
	features.append_array(_one_hot(String(self_data.get("weapon_id", "")), WEAPON_IDS))
	# Task (18). [20..37]
	var task: Dictionary = legal.get("task", {}) as Dictionary
	features.append_array(_one_hot(String(task.get("state", "")), STATE_NAMES))
	features.append(1.0 if bool(task.get("utility_decisions", false)) else 0.0)
	features.append(1.0 if bool(task.get("team_order_active", false)) else 0.0)
	var objective_target: Variant = task.get("objective_target", null)
	var has_objective := objective_target is Array and (objective_target as Array).size() >= 3
	features.append(1.0 if has_objective else 0.0)
	var objective_rel := _vec3(objective_target) - pos if has_objective else Vector3.ZERO
	features.append(objective_rel.x / 50.0)
	features.append(objective_rel.z / 50.0)
	features.append(objective_rel.y / 10.0)
	var order_target: Variant = task.get("team_order_target", null)
	var has_order := order_target is Array and (order_target as Array).size() >= 3
	features.append(1.0 if has_order else 0.0)
	var order_rel := _vec3(order_target) - pos if has_order else Vector3.ZERO
	features.append(order_rel.x / 50.0)
	features.append(order_rel.z / 50.0)
	# Map semantics (11). [38..48]
	var semantics: Dictionary = legal.get("map_semantics", {}) as Dictionary
	features.append_array(_one_hot(String(semantics.get("space_class", "")), SPACE_CLASSES))
	features.append(_clamp01(float(semantics.get("openness", 0.0))))
	features.append(_clamp01(float(semantics.get("width", 0.0)) / 6.0))
	features.append(_clamp01(float(semantics.get("nav_degree", 0.0)) / 6.0))
	features.append(1.0 if bool(semantics.get("junction", false)) else 0.0)
	features.append(1.0 if bool(semantics.get("cover_near", false)) else 0.0)
	features.append(1.0 if bool(semantics.get("transitioned", false)) else 0.0)
	var look_yaw := float(semantics.get("look_yaw", 0.0))
	features.append(sin(look_yaw))
	features.append(cos(look_yaw))
	# Legal perception memory (12). [49..60]
	var perception: Dictionary = legal.get("perception", {}) as Dictionary
	var visible := bool(perception.get("visible", false))
	features.append(1.0 if visible else 0.0)
	var enemy_pos_variant: Variant = perception.get("enemy_visible_position", null)
	var has_enemy_pos := visible and enemy_pos_variant is Array and (enemy_pos_variant as Array).size() >= 3
	var enemy_rel := _vec3(enemy_pos_variant) - pos if has_enemy_pos else Vector3.ZERO
	features.append(enemy_rel.x / 50.0)
	features.append(enemy_rel.z / 50.0)
	features.append(enemy_rel.y / 10.0)
	var target_distance: Variant = perception.get("target_distance", null)
	features.append(
		_clamp01(float(target_distance) / 50.0)
		if visible and target_distance != null else 0.0
	)
	features.append(_clamp01(float(perception.get("visible_seconds", 0.0)) / 2.0))
	features.append(_clamp01(float(perception.get("lost_sight_seconds", 999.0)) / 5.0))
	var has_last_known := bool(perception.get("has_last_known", false))
	var last_known_variant: Variant = perception.get("last_known_position", null)
	has_last_known = has_last_known and last_known_variant is Array and (last_known_variant as Array).size() >= 3
	features.append(1.0 if has_last_known else 0.0)
	var last_known_rel := _vec3(last_known_variant) - pos if has_last_known else Vector3.ZERO
	features.append(last_known_rel.x / 50.0)
	features.append(last_known_rel.z / 50.0)
	features.append(_clamp01(float(perception.get("heard_seconds", 999.0)) / 4.0))
	features.append(_clamp01(float(perception.get("damage_seconds", 999.0)) / 3.2))
	# Danger and teammate report memory (9). [61..69]
	var danger_events: Array = perception.get("danger_events", []) as Array
	features.append(_clamp01(float(danger_events.size()) / 8.0))
	var nearest_danger: Dictionary = {}
	var nearest_danger_distance := INF
	for event_variant in danger_events:
		if not event_variant is Dictionary:
			continue
		var event := event_variant as Dictionary
		var distance := pos.distance_squared_to(_vec3(event.get("position", [0.0, 0.0, 0.0])))
		if distance < nearest_danger_distance:
			nearest_danger_distance = distance
			nearest_danger = event
	var danger_rel := _vec3(nearest_danger.get("position", [0.0, 0.0, 0.0])) - pos if not nearest_danger.is_empty() else Vector3.ZERO
	features.append(danger_rel.x / 50.0)
	features.append(danger_rel.z / 50.0)
	features.append(_clamp01(float(nearest_danger.get("intensity", 0.0))) if not nearest_danger.is_empty() else 0.0)
	features.append(_clamp01(float(nearest_danger.get("remaining", 0.0)) / 5.0) if not nearest_danger.is_empty() else 0.0)
	var reports: Array = perception.get("teammate_reports", []) as Array
	features.append(_clamp01(float(reports.size()) / 6.0))
	var nearest_report: Dictionary = {}
	var nearest_report_distance := INF
	for report_variant in reports:
		if not report_variant is Dictionary:
			continue
		var report := report_variant as Dictionary
		var distance := pos.distance_squared_to(_vec3(report.get("position", [0.0, 0.0, 0.0])))
		if distance < nearest_report_distance:
			nearest_report_distance = distance
			nearest_report = report
	var report_rel := _vec3(nearest_report.get("position", [0.0, 0.0, 0.0])) - pos if not nearest_report.is_empty() else Vector3.ZERO
	features.append(report_rel.x / 50.0)
	features.append(report_rel.z / 50.0)
	features.append(_clamp01(float(nearest_report.get("remaining", 0.0)) / 4.5) if not nearest_report.is_empty() else 0.0)
	# Teammate slots (4 x 5). [70..89] plus 4 map? total 94:
	# wait: 4 + 20 + 18 + 11 + 12 + 9 = 74, + 20 = 94.
	var teammates: Array = legal.get("teammates", []) as Array
	for slot in range(4):
		if slot < teammates.size():
			var mate: Dictionary = teammates[slot] as Dictionary
			var mate_pos := _vec3(mate.get("position", [0.0, 0.0, 0.0]))
			var mate_vel := _vec3(mate.get("velocity", [0.0, 0.0, 0.0]))
			var mate_rel := mate_pos - pos
			features.append(1.0 if bool(mate.get("alive", false)) else 0.0)
			features.append(mate_rel.x / 50.0)
			features.append(mate_rel.z / 50.0)
			features.append(mate_vel.x / 6.0)
			features.append(mate_vel.z / 6.0)
		else:
			features.append_array([0.0, 0.0, 0.0, 0.0, 0.0])
	return features
