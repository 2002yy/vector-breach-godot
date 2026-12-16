"""R62-B movement dataset schema, legal-feature extraction and action space.

The legal feature vector here MUST stay byte-for-byte aligned with
scripts/ai/LearnedMovePolicy.gd (verified by a committed parity fixture and
Godot test). The `oracle` section is audit-only and is never read by
extract_features().
"""

from __future__ import annotations

import json
import math
from pathlib import Path
from typing import Any

FEATURE_DIM = 94
PROBE_DIRECTIONS = 8
PROBE_RANGE = 3.0
TRAINING_FEATURE_DIM = FEATURE_DIM + PROBE_DIRECTIONS
ACTION_COUNT = 33
DIRECTION_BINS = 16
SPEED_TIERS = 2
SPEED_TIER_SPLIT = 0.78
SLOW_SPEED_SCALE = 0.6
FAST_SPEED_SCALE = 1.0
TAU = math.pi * 2.0

MAP_IDS = [
    "gatehouse",
    "inferno-classic-local",
    "mirage-classic-local",
    "dustline-depths",
]
WEAPON_IDS = ["rifle", "smg", "sniper", "shotgun", "pistol", "knife"]
STATE_NAMES = [
    "HOLD",
    "PATROL",
    "INVESTIGATE",
    "ACQUIRE",
    "ENGAGE",
    "RELOAD",
    "OBJECTIVE",
    "HOLD_ANGLE",
    "RETREAT",
]
SPACE_CLASSES = ["corridor", "room", "open"]

LEGAL_KEYS = {
    "map_id",
    "self",
    "teammates",
    "perception",
    "map_semantics",
    "obstacle_probes",
    "task",
}
SELF_KEYS = {
    "team",
    "alive",
    "position",
    "velocity",
    "yaw",
    "health",
    "max_health",
    "crouching",
    "walking",
    "weapon_id",
    "ammo_ratio",
    "reserve_ratio",
    "bomb_carrier",
    "defuse_kit",
}
TEAMMATE_KEYS = {"name", "position", "velocity", "yaw", "alive"}
PERCEPTION_KEYS = {
    "visible",
    "enemy_visible_position",
    "target_distance",
    "visible_seconds",
    "lost_sight_seconds",
    "has_last_known",
    "last_known_position",
    "heard_seconds",
    "damage_seconds",
    "damage_position",
    "danger_events",
    "teammate_reports",
}
DANGER_KEYS = {"position", "intensity", "radius", "remaining"}
REPORT_KEYS = {"position", "remaining"}
SEMANTICS_KEYS = {
    "space_class",
    "openness",
    "width",
    "nav_degree",
    "junction",
    "look_yaw",
    "cover_near",
    "transitioned",
}
TASK_KEYS = {
    "state",
    "objective_role",
    "objective_target",
    "bomb_carrier",
    "decision_action",
    "decision_intent",
    "executed_action",
    "utility_decisions",
    "team_order_active",
    "team_order_role",
    "team_order_site",
    "team_order_target",
    "team_order_version",
}
TOP_LEVEL_KEYS = {
    "schema",
    "match_id",
    "seed",
    "round",
    "step",
    "frame",
    "sim_time",
    "sample_hz",
    "level",
    "actor_name",
    "actor_team",
    "legal",
    "intent",
    "motion",
    "audit",
    "oracle",
}


def _vec3(value: Any) -> tuple[float, float, float]:
    if isinstance(value, list) and len(value) >= 3:
        return float(value[0]), float(value[1]), float(value[2])
    return 0.0, 0.0, 0.0


def _clamp01(value: float) -> float:
    return min(1.0, max(0.0, float(value)))


def _one_hot(identity: str, ids: list[str]) -> list[float]:
    return [1.0 if identity == item else 0.0 for item in ids]


def _safe_ratio(value: float, maximum: float) -> float:
    if maximum <= 0.0:
        return 0.0
    return _clamp01(value / maximum)


def encode_action(
    direction: list[float] | tuple[float, float], speed: float, move_speed: float
) -> dict:
    dx = float(direction[0]) if direction else 0.0
    dz = float(direction[1]) if len(direction) > 1 else 0.0
    planar = math.hypot(dx, dz)
    ratio = float(speed) / max(float(move_speed), 0.1)
    stay = planar < 0.01 or float(speed) < 0.05
    sector = -1
    tier = -1
    action = 0
    if not stay:
        angle = math.atan2(dx, dz)
        if angle < 0.0:
            angle += TAU
        step = TAU / DIRECTION_BINS
        sector = int(math.floor(angle / step + 0.5)) % DIRECTION_BINS
        tier = 0 if ratio < SPEED_TIER_SPLIT else 1
        action = 1 + sector * SPEED_TIERS + tier
    return {
        "action": action,
        "stay": stay,
        "direction": [0.0, 0.0]
        if stay
        else [round(dx / planar, 4), round(dz / planar, 4)],
        "speed": round(float(speed), 3),
        "speed_ratio": round(ratio, 3),
        "speed_tier": "still" if stay else ("slow" if tier == 0 else "fast"),
        "sector": sector,
        "tier": tier,
    }


def decode_action(action: int) -> dict:
    if action <= 0 or action >= ACTION_COUNT:
        return {
            "stay": True,
            "direction": [0.0, 0.0],
            "speed_scale": 0.0,
            "sector": -1,
            "speed_tier": -1,
        }
    index = int(action) - 1
    sector = index // SPEED_TIERS
    tier = index % SPEED_TIERS
    theta = TAU * sector / DIRECTION_BINS
    return {
        "stay": False,
        "direction": [math.sin(theta), math.cos(theta)],
        "speed_scale": SLOW_SPEED_SCALE if tier == 0 else FAST_SPEED_SCALE,
        "sector": sector,
        "speed_tier": tier,
    }


def extract_features(legal_or_record: dict) -> list[float]:
    """Extract the 94-dim legal feature vector.

    Only the whitelisted `legal` section is read; an `oracle` section on a
    record is intentionally ignored.
    """
    if "legal" in legal_or_record and isinstance(legal_or_record["legal"], dict):
        legal = legal_or_record["legal"]
    else:
        legal = legal_or_record
    features: list[float] = []
    features.extend(_one_hot(str(legal.get("map_id", "")), MAP_IDS))
    self_data = legal.get("self", {}) or {}
    pos = _vec3(self_data.get("position"))
    vel = _vec3(self_data.get("velocity"))
    yaw = float(self_data.get("yaw", 0.0))
    features.extend(
        [
            pos[0] / 50.0,
            pos[2] / 50.0,
            pos[1] / 10.0,
            vel[0] / 6.0,
            vel[2] / 6.0,
            math.sin(yaw),
            math.cos(yaw),
            _safe_ratio(
                float(self_data.get("health", 0.0)),
                float(self_data.get("max_health", 100.0)),
            ),
            1.0 if bool(self_data.get("crouching", False)) else 0.0,
            1.0 if bool(self_data.get("walking", False)) else 0.0,
            1.0 if bool(self_data.get("bomb_carrier", False)) else 0.0,
            1.0 if bool(self_data.get("defuse_kit", False)) else 0.0,
            _clamp01(float(self_data.get("ammo_ratio", 0.0))),
            _clamp01(float(self_data.get("reserve_ratio", 0.0))),
        ]
    )
    features.extend(_one_hot(str(self_data.get("weapon_id", "")), WEAPON_IDS))
    task = legal.get("task", {}) or {}
    features.extend(_one_hot(str(task.get("state", "")), STATE_NAMES))
    features.append(1.0 if bool(task.get("utility_decisions", False)) else 0.0)
    features.append(1.0 if bool(task.get("team_order_active", False)) else 0.0)
    objective_target = task.get("objective_target", None)
    has_objective = isinstance(objective_target, list) and len(objective_target) >= 3
    features.append(1.0 if has_objective else 0.0)
    if has_objective:
        target = _vec3(objective_target)
        features.extend(
            [
                (target[0] - pos[0]) / 50.0,
                (target[2] - pos[2]) / 50.0,
                (target[1] - pos[1]) / 10.0,
            ]
        )
    else:
        features.extend([0.0, 0.0, 0.0])
    order_target = task.get("team_order_target", None)
    has_order = isinstance(order_target, list) and len(order_target) >= 3
    features.append(1.0 if has_order else 0.0)
    if has_order:
        target = _vec3(order_target)
        features.extend([(target[0] - pos[0]) / 50.0, (target[2] - pos[2]) / 50.0])
    else:
        features.extend([0.0, 0.0])
    semantics = legal.get("map_semantics", {}) or {}
    features.extend(_one_hot(str(semantics.get("space_class", "")), SPACE_CLASSES))
    features.append(_clamp01(float(semantics.get("openness", 0.0))))
    features.append(_clamp01(float(semantics.get("width", 0.0)) / 6.0))
    features.append(_clamp01(float(semantics.get("nav_degree", 0.0)) / 6.0))
    features.append(1.0 if bool(semantics.get("junction", False)) else 0.0)
    features.append(1.0 if bool(semantics.get("cover_near", False)) else 0.0)
    features.append(1.0 if bool(semantics.get("transitioned", False)) else 0.0)
    look_yaw = float(semantics.get("look_yaw", 0.0))
    features.extend([math.sin(look_yaw), math.cos(look_yaw)])
    perception = legal.get("perception", {}) or {}
    visible = bool(perception.get("visible", False))
    features.append(1.0 if visible else 0.0)
    enemy_pos = perception.get("enemy_visible_position", None)
    has_enemy_pos = visible and isinstance(enemy_pos, list) and len(enemy_pos) >= 3
    if has_enemy_pos:
        enemy = _vec3(enemy_pos)
        features.extend(
            [
                (enemy[0] - pos[0]) / 50.0,
                (enemy[2] - pos[2]) / 50.0,
                (enemy[1] - pos[1]) / 10.0,
            ]
        )
    else:
        features.extend([0.0, 0.0, 0.0])
    target_distance = perception.get("target_distance", None)
    features.append(
        _clamp01(float(target_distance) / 50.0)
        if visible and target_distance is not None
        else 0.0
    )
    features.append(_clamp01(float(perception.get("visible_seconds", 0.0)) / 2.0))
    features.append(_clamp01(float(perception.get("lost_sight_seconds", 999.0)) / 5.0))
    has_last_known = bool(perception.get("has_last_known", False))
    last_known = perception.get("last_known_position", None)
    has_last_known = (
        has_last_known and isinstance(last_known, list) and len(last_known) >= 3
    )
    features.append(1.0 if has_last_known else 0.0)
    if has_last_known:
        known = _vec3(last_known)
        features.extend([(known[0] - pos[0]) / 50.0, (known[2] - pos[2]) / 50.0])
    else:
        features.extend([0.0, 0.0])
    features.append(_clamp01(float(perception.get("heard_seconds", 999.0)) / 4.0))
    features.append(_clamp01(float(perception.get("damage_seconds", 999.0)) / 3.2))
    danger_events = perception.get("danger_events", []) or []
    features.append(_clamp01(float(len(danger_events)) / 8.0))
    nearest_danger = None
    nearest_danger_distance = math.inf
    for event in danger_events:
        if not isinstance(event, dict):
            continue
        event_pos = _vec3(event.get("position"))
        distance = (
            (event_pos[0] - pos[0]) ** 2
            + (event_pos[1] - pos[1]) ** 2
            + (event_pos[2] - pos[2]) ** 2
        )
        if distance < nearest_danger_distance:
            nearest_danger_distance = distance
            nearest_danger = event
    if nearest_danger is not None:
        event_pos = _vec3(nearest_danger.get("position"))
        features.extend(
            [
                (event_pos[0] - pos[0]) / 50.0,
                (event_pos[2] - pos[2]) / 50.0,
                _clamp01(float(nearest_danger.get("intensity", 0.0))),
                _clamp01(float(nearest_danger.get("remaining", 0.0)) / 5.0),
            ]
        )
    else:
        features.extend([0.0, 0.0, 0.0, 0.0])
    reports = perception.get("teammate_reports", []) or []
    features.append(_clamp01(float(len(reports)) / 6.0))
    nearest_report = None
    nearest_report_distance = math.inf
    for report in reports:
        if not isinstance(report, dict):
            continue
        report_pos = _vec3(report.get("position"))
        distance = (
            (report_pos[0] - pos[0]) ** 2
            + (report_pos[1] - pos[1]) ** 2
            + (report_pos[2] - pos[2]) ** 2
        )
        if distance < nearest_report_distance:
            nearest_report_distance = distance
            nearest_report = report
    if nearest_report is not None:
        report_pos = _vec3(nearest_report.get("position"))
        features.extend(
            [
                (report_pos[0] - pos[0]) / 50.0,
                (report_pos[2] - pos[2]) / 50.0,
                _clamp01(float(nearest_report.get("remaining", 0.0)) / 4.5),
            ]
        )
    else:
        features.extend([0.0, 0.0, 0.0])
    teammates = legal.get("teammates", []) or []
    for slot in range(4):
        if slot < len(teammates):
            mate = teammates[slot] or {}
            mate_pos = _vec3(mate.get("position"))
            mate_vel = _vec3(mate.get("velocity"))
            features.extend(
                [
                    1.0 if bool(mate.get("alive", False)) else 0.0,
                    (mate_pos[0] - pos[0]) / 50.0,
                    (mate_pos[2] - pos[2]) / 50.0,
                    mate_vel[0] / 6.0,
                    mate_vel[2] / 6.0,
                ]
            )
        else:
            features.extend([0.0, 0.0, 0.0, 0.0, 0.0])
    if len(features) != FEATURE_DIM:
        raise ValueError(
            f"feature dimension mismatch: {len(features)} != {FEATURE_DIM}"
        )
    return [float(value) for value in features]


def extract_training_features(legal_or_record: dict) -> list[float]:
    """R62-D training feature vector: R62-B 94-dim base + per-direction probes.

    Keeps the R62-B 94-dim extract_features() byte-compatible while exposing
    the 8 static obstacle probe distances from MovementTrainingEnv's legal
    observation (`obstacle_probes`). Missing probes degrade to 0.0.
    """
    if "legal" in legal_or_record and isinstance(legal_or_record["legal"], dict):
        legal = legal_or_record["legal"]
    else:
        legal = legal_or_record
    features = extract_features(legal)
    probes = legal.get("obstacle_probes", []) or []
    for index in range(PROBE_DIRECTIONS):
        value = float(probes[index]) if index < len(probes) else 0.0
        features.append(_clamp01(value / PROBE_RANGE))
    if len(features) != TRAINING_FEATURE_DIM:
        raise ValueError(
            f"training feature dimension mismatch: {len(features)} != {TRAINING_FEATURE_DIM}"
        )
    return [float(value) for value in features]


def _validate_keys(mapping: dict, allowed: set[str], path: str) -> None:
    if not isinstance(mapping, dict):
        raise ValueError(f"{path} must be an object")
    extra = set(mapping.keys()) - allowed
    if extra:
        raise ValueError(f"{path} has non-whitelisted keys: {sorted(extra)}")


def validate_legal(legal: dict) -> None:
    _validate_keys(legal, LEGAL_KEYS, "legal")
    if "oracle" in legal or "enemies" in legal or "all_actors" in legal:
        raise ValueError("oracle/omniscient keys must not appear inside legal")
    _validate_keys(legal.get("self", {}), SELF_KEYS, "legal.self")
    _validate_keys(legal.get("task", {}), TASK_KEYS, "legal.task")
    _validate_keys(
        legal.get("map_semantics", {}), SEMANTICS_KEYS, "legal.map_semantics"
    )
    _validate_keys(legal.get("perception", {}), PERCEPTION_KEYS, "legal.perception")
    for index, event in enumerate(
        legal.get("perception", {}).get("danger_events", []) or []
    ):
        _validate_keys(event, DANGER_KEYS, f"legal.perception.danger_events[{index}]")
    for index, report in enumerate(
        legal.get("perception", {}).get("teammate_reports", []) or []
    ):
        _validate_keys(
            report, REPORT_KEYS, f"legal.perception.teammate_reports[{index}]"
        )
    for index, mate in enumerate(legal.get("teammates", []) or []):
        _validate_keys(mate, TEAMMATE_KEYS, f"legal.teammates[{index}]")
    if "obstacle_probes" in legal:
        probes = legal.get("obstacle_probes")
        if not isinstance(probes, list) or len(probes) != PROBE_DIRECTIONS:
            raise ValueError(
                f"legal.obstacle_probes must be a list of {PROBE_DIRECTIONS} numbers"
            )
        for index, value in enumerate(probes):
            if not isinstance(value, (int, float)) or isinstance(value, bool):
                raise ValueError(f"legal.obstacle_probes[{index}] must be numeric")


def validate_record(record: dict) -> None:
    _validate_keys(record, TOP_LEVEL_KEYS, "record")
    if int(record.get("schema", 0)) != 1:
        raise ValueError("unsupported dataset schema")
    validate_legal(record.get("legal", {}))
    intent = record.get("intent", {})
    if not isinstance(intent, dict) or "action" not in intent:
        raise ValueError("record intent.action is required")
    action = int(intent["action"])
    if action < 0 or action >= ACTION_COUNT:
        raise ValueError(f"intent.action out of range: {action}")


def load_jsonl(path: Path) -> list[dict]:
    records: list[dict] = []
    with path.open("r", encoding="utf-8") as handle:
        for line_number, line in enumerate(handle, 1):
            line = line.strip()
            if not line:
                continue
            try:
                record = json.loads(line)
            except json.JSONDecodeError as exc:
                raise ValueError(f"{path}:{line_number}: {exc}") from exc
            validate_record(record)
            records.append(record)
    return records


def split_matches(
    records: list[dict], test_matches: set[str] | None = None
) -> tuple[list[dict], list[dict], list[str]]:
    """Split by complete match/seed — never by adjacent frames."""
    match_ids = sorted({str(record["match_id"]) for record in records})
    if test_matches is None:
        if len(match_ids) < 2:
            raise ValueError("need at least two matches for a match-level split")
        test_matches = {match_ids[-1]}
    train = [
        record for record in records if str(record["match_id"]) not in test_matches
    ]
    test = [record for record in records if str(record["match_id"]) in test_matches]
    if not train or not test:
        raise ValueError(
            f"split produced empty side: matches={match_ids} test={sorted(test_matches)}"
        )
    return train, test, match_ids


if __name__ == "__main__":
    # Small self-check: action round-trip, dimension, oracle invariance and whitelist.
    for sector in range(DIRECTION_BINS):
        theta = TAU * sector / DIRECTION_BINS
        encoded = encode_action([math.sin(theta), math.cos(theta)], 5.4, 5.4)
        assert encoded["action"] == 1 + sector * SPEED_TIERS + 1, (sector, encoded)
        decoded = decode_action(encoded["action"])
        assert decoded["sector"] == sector and decoded["speed_tier"] == 1
    assert encode_action([0.0, 0.0], 0.0, 5.4)["action"] == 0
    assert (
        extract_features({"map_id": "gatehouse"})
        and len(extract_features({"map_id": "gatehouse"})) == FEATURE_DIM
    )
    try:
        validate_legal(
            {
                "map_id": "gatehouse",
                "oracle": {},
                "self": {},
                "task": {},
                "map_semantics": {},
                "perception": {},
            }
        )
        raise AssertionError("oracle inside legal must be rejected")
    except ValueError:
        pass
    base = {
        "legal": {
            "map_id": "gatehouse",
            "self": {},
            "task": {},
            "map_semantics": {},
            "perception": {},
        },
        "oracle": {"actors": []},
    }
    features_a = extract_features(base)
    scrambled = json.loads(json.dumps(base))
    scrambled["oracle"]["actors"] = [{"team": "CT", "position": [9.0, 1.0, -7.0]}]
    assert features_a == extract_features(scrambled), (
        "oracle must never change features"
    )
    print("MOVE_SCHEMA_OK dim=", FEATURE_DIM, "actions=", ACTION_COUNT)
