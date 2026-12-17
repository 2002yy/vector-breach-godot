"""R63-A/B/C helpers for personal behavior value diagnostics and utility correction.

Policy features (40) from BehaviorSelectionEnv:
  0 visible, 1 target_distance/40, 2 ammo_ratio, 3 reserve/90,
  4 health_ratio, 5 under_fire, 6 bomb_planted, 7 bomb_seconds/115,
  8 must_defuse, 9 objective_available, 10 support_available, 11 site_anchor,
  12 bomb_carrier, 13 save_gun, 14 report_available, 15 route_blocked/4,
  16 navigation_unreachable, 17 aggression, 18 patience, 19 teamwork,
  20 retreat_threshold, 21 objective_distance/30, 22 low_health,
  23 bot_health, 24..31 legal action mask, 32..39 current action one-hot.

R63-C sequential history features (8, appended after base 40 for the 56-dim
sequential value model; all legal observations, no hidden enemy state):
  0 episode_step/20, 1 task_target_distance/30, 2 task_progress (-1..1),
  3 steps_since_progress/20, 4 hold_steps_total/20,
  5 consecutive_chosen_steps/20, 6 intel_freshness (1 fresh..0 stale),
  7 consecutive_hold_steps/20.
Sequential value input = 40 base + 8 history + 8 action one-hot = 56.
Legacy R63-A/B value input = 40 base + 8 action one-hot = 48.
"""

from __future__ import annotations

from collections import Counter

import numpy as np

from behavior_env_client import ACTION_NAMES, FEATURE_DIM, HISTORY_DIM

ACTION_COUNT = len(ACTION_NAMES)
VALUE_FEATURE_DIM = FEATURE_DIM + ACTION_COUNT
SEQUENTIAL_FEATURE_DIM = FEATURE_DIM + HISTORY_DIM + ACTION_COUNT
CONTROLLED_SCENARIOS = [
    "open_objective",
    "engage_dilemma",
    "retreat_low_health",
    "reload_window",
    "hidden_report",
    "support_fight",
    "save_gun",
    "task_interrupt",
    "intel_change",
]
NATURAL_SCENARIOS = ["dynamic_mix", "default"]


def rule_candidate_scores(obs: dict) -> dict[str, float]:
    scores: dict[str, float] = {}
    for row in obs.get("candidates", []):
        if bool(row.get("allowed", False)):
            scores[str(row["action"])] = float(row.get("score", 0.0))
    return scores


def improved_rule_scores(obs: dict) -> dict[str, float]:
    """Handcrafted diagnostic-informed rule score baseline (not learned)."""
    scores = rule_candidate_scores(obs)
    features = obs["features"]
    visible = float(features[0]) > 0.5
    target_distance_norm = float(features[1])
    ammo = float(features[2])
    health = float(features[4])
    under_fire = float(features[5]) > 0.5
    report = float(features[14]) > 0.5
    support_available = float(features[10]) > 0.5
    save_gun = float(features[13]) > 0.5
    if "hold" in scores:
        scores["hold"] -= 15.0
    if "support" in scores and support_available and not visible:
        scores["support"] += 5.0
    if "save" in scores and save_gun:
        if health < 0.35:
            scores["save"] += 9.0
        if under_fire:
            scores["save"] += 4.0
    if "objective" in scores:
        if not visible and not report:
            scores["objective"] += 12.0
        if visible and target_distance_norm > 0.30:
            scores["objective"] -= 3.0
    if "engage" in scores and visible:
        if ammo >= 0.25 and health >= 0.35:
            scores["engage"] += 8.0
        if health < 0.35:
            scores["engage"] -= 18.0
        if ammo < 0.20:
            scores["engage"] -= 12.0
    if "retreat" in scores:
        if health < 0.35:
            scores["retreat"] += 14.0
        if under_fire and health < 0.50:
            scores["retreat"] += 6.0
    if "reload" in scores:
        if ammo < 0.20:
            scores["reload"] += 10.0
        if visible and target_distance_norm < 0.35:
            scores["reload"] -= 8.0
    if "investigate" in scores and report and not visible:
        scores["investigate"] += 10.0
    return scores


def choose_improved_rule(obs: dict) -> int:
    scores = improved_rule_scores(obs)
    allowed = obs["allowed"]
    best_index = -1
    best_score = -1e18
    for index, name in enumerate(ACTION_NAMES):
        if not bool(allowed[index]):
            continue
        score = float(scores.get(name, -1e18))
        if score > best_score:
            best_score = score
            best_index = index
    if best_index < 0:
        return int(obs.get("rule_action_index", ACTION_COUNT - 1))
    return best_index


def history_inputs(obs: dict) -> np.ndarray:
    raw = obs.get("history_features")
    if not isinstance(raw, (list, tuple)) or len(raw) != HISTORY_DIM:
        return np.zeros(HISTORY_DIM, dtype=np.float32)
    return np.asarray(raw, dtype=np.float32)


def value_inputs(
    obs: dict, action_index: int, input_dim: int = VALUE_FEATURE_DIM
) -> np.ndarray:
    features = np.asarray(obs["features"], dtype=np.float32)
    action_one_hot = np.zeros(ACTION_COUNT, dtype=np.float32)
    if 0 <= action_index < ACTION_COUNT:
        action_one_hot[action_index] = 1.0
    if int(input_dim) == SEQUENTIAL_FEATURE_DIM:
        return np.concatenate([features, history_inputs(obs), action_one_hot])
    return np.concatenate([features, action_one_hot])


def value_inputs_sequential(obs: dict, action_index: int) -> np.ndarray:
    return value_inputs(obs, action_index, SEQUENTIAL_FEATURE_DIM)


def policy_input_dim(policy: dict) -> int:
    declared = policy.get("input_dim")
    if declared is not None:
        return int(declared)
    weight = policy["layers"][0]["weight"]
    return int(len(weight[0]))


def load_value_policy(path: str | dict) -> dict:
    if isinstance(path, dict):
        return path
    import json
    from pathlib import Path

    return json.loads(Path(path).read_text(encoding="utf-8"))


def predict_value(policy: dict, inputs: np.ndarray) -> np.ndarray:
    x = np.asarray(inputs, dtype=np.float32)
    if x.ndim == 1:
        x = x[None, :]
    normalization = policy.get("normalization")
    if normalization:
        mean = np.asarray(normalization["mean"], dtype=np.float32)
        std = np.asarray(normalization["std"], dtype=np.float32)
        std = np.where(np.abs(std) < 1e-6, 1.0, std)
        x = (x - mean) / std
    for index, layer in enumerate(policy["layers"]):
        weight = np.asarray(layer["weight"], dtype=np.float32)
        bias = np.asarray(layer["bias"], dtype=np.float32)
        x = x @ weight.T + bias
        if index < len(policy["layers"]) - 1:
            x = np.maximum(x, 0.0)
    return x.reshape(-1)


def predict_advantages(policy: dict, obs: dict) -> np.ndarray:
    allowed = obs["allowed"]
    legal = [index for index, flag in enumerate(allowed) if bool(flag)]
    if not legal:
        return np.zeros(ACTION_COUNT, dtype=np.float32)
    input_dim = policy_input_dim(policy)
    batch = np.stack([value_inputs(obs, index, input_dim) for index in legal], axis=0)
    values = predict_value(policy, batch)
    output = np.full(ACTION_COUNT, -1e9, dtype=np.float32)
    for index, value in zip(legal, values, strict=True):
        output[index] = float(value)
    return output


def choose_network_value(obs: dict, policy: dict) -> int:
    values = predict_advantages(policy, obs)
    return int(np.argmax(values))


def choose_rule_plus_correction(
    obs: dict, policy: dict, correction_weight: float
) -> int:
    rule = rule_candidate_scores(obs)
    advantages = predict_advantages(policy, obs)
    best_index = int(obs.get("rule_action_index", ACTION_COUNT - 1))
    best_score = -1e18
    for index, name in enumerate(ACTION_NAMES):
        if not bool(obs["allowed"][index]):
            continue
        score = float(rule.get(name, 0.0)) + correction_weight * float(
            advantages[index]
        )
        if score > best_score:
            best_score = score
            best_index = index
    return best_index


def choose_rule_plus_correction_fallback(
    obs: dict,
    policy: dict,
    correction_weight: float,
    confidence_margin: float = 1.0,
) -> int:
    """Rule+learning correction, but fall back to the rule action unless the
    predicted advantage of the chosen action beats the rule action's advantage
    by at least confidence_margin (and the chosen action differs)."""
    rule_index = int(obs.get("rule_action_index", ACTION_COUNT - 1))
    corrected = choose_rule_plus_correction(obs, policy, correction_weight)
    if corrected == rule_index:
        return rule_index
    advantages = predict_advantages(policy, obs)
    confidence = float(advantages[corrected]) - float(advantages[rule_index])
    if confidence >= confidence_margin and float(advantages[corrected]) > 0.0:
        return corrected
    return rule_index


def choose_for_selector(
    obs: dict,
    policy: dict,
    selector: str,
    correction_weight: float,
    confidence_margin: float = 1.0,
) -> int:
    if selector == "network_value":
        return choose_network_value(obs, policy)
    if selector == "rule_plus_learning":
        return choose_rule_plus_correction(obs, policy, correction_weight)
    if selector == "rule_plus_fallback":
        return choose_rule_plus_correction_fallback(
            obs, policy, correction_weight, confidence_margin
        )
    raise ValueError(selector)


def summarize_rows(rows: list[dict]) -> dict:
    count = max(1, len(rows))
    action_counts: Counter = Counter()
    for row in rows:
        action_counts.update(row.get("actions", {}))

    def mean(key: str) -> float:
        return sum(float(row.get(key, 0.0)) for row in rows) / count

    def rate(key: str) -> float:
        return sum(1 for row in rows if bool(row.get(key, False))) / count

    return {
        "episodes": len(rows),
        "success_rate": round(rate("success"), 4),
        "mean_return": round(mean("return"), 4),
        "mean_steps": round(mean("steps"), 2),
        "mean_progress": round(mean("progress"), 4),
        "mean_final_objective_distance": round(mean("final_objective_distance"), 2),
        "bot_death_rate": round(rate("bot_dead"), 4),
        "enemy_kill_rate": round(rate("enemy_killed"), 4),
        "illegal_action_rate": round(
            sum(int(row.get("illegal_actions", 0)) for row in rows)
            / max(1, sum(int(row.get("steps", 0)) for row in rows)),
            4,
        ),
        "action_distribution": dict(action_counts.most_common()),
    }
