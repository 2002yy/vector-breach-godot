"""Pure-numpy helpers for R62-G P2 hierarchical behavior selection.

Kept separate from train_behavior_rl.py so lightweight tests can verify action
masking, legal-candidate validation and summary math without torch.
"""

from __future__ import annotations

from collections import Counter

import numpy as np

ACTION_NAMES = [
    "objective",
    "engage",
    "support",
    "reload",
    "retreat",
    "save",
    "investigate",
    "hold",
]
ACTION_COUNT = len(ACTION_NAMES)
FEATURE_DIM = 40


def mask_logits_numpy(
    logits: np.ndarray, allowed: np.ndarray | list[bool]
) -> np.ndarray:
    """Return logits with illegal action indices set to -inf."""
    arr = np.asarray(logits, dtype=np.float32).reshape(-1)
    mask = np.asarray(allowed, dtype=bool).reshape(-1)
    if arr.shape[0] != ACTION_COUNT or mask.shape[0] != ACTION_COUNT:
        raise ValueError("logits and allowed mask must have ACTION_COUNT entries")
    if not bool(mask.any()):
        raise ValueError("at least one legal action is required")
    return np.where(mask, arr, -np.inf)


def masked_softmax_numpy(
    logits: np.ndarray, allowed: np.ndarray | list[bool]
) -> np.ndarray:
    masked = mask_logits_numpy(logits, allowed)
    max_value = float(np.max(masked))
    exp = np.where(np.isfinite(masked), np.exp(masked - max_value), 0.0)
    return exp / max(float(np.sum(exp)), 1e-12)


def validate_observation(observation: dict) -> None:
    features = observation.get("features")
    allowed = observation.get("allowed")
    if not isinstance(features, list) or len(features) != FEATURE_DIM:
        raise ValueError(f"expected {FEATURE_DIM} features, got {features!r}")
    if not isinstance(allowed, list) or len(allowed) != ACTION_COUNT:
        raise ValueError(f"expected {ACTION_COUNT} allowed flags, got {allowed!r}")
    if not isinstance(allowed, list) or not any(bool(item) for item in allowed):
        raise ValueError("allowed mask has no legal action")
    for value in features:
        if not isinstance(value, (int, float)) or not np.isfinite(float(value)):
            raise ValueError(f"non-finite feature value: {value!r}")
    rule_index = int(observation.get("rule_action_index", -1))
    if rule_index < 0 or rule_index >= ACTION_COUNT or not bool(allowed[rule_index]):
        raise ValueError(f"rule action index {rule_index} is not marked legal")


def legal_action_indices(allowed: np.ndarray | list[bool]) -> list[int]:
    return [index for index, flag in enumerate(allowed) if bool(flag)]


def summarize_behavior_episodes(rows: list[dict]) -> dict:
    count = max(1, len(rows))
    action_counts: Counter = Counter()
    for row in rows:
        action_counts.update(row.get("actions", {}))

    def mean(key: str) -> float:
        return sum(float(row.get(key, 0.0)) for row in rows) / count

    def rate(key: str) -> float:
        return sum(1 for row in rows if bool(row.get(key, False))) / count

    total_steps = max(1, sum(int(row.get("steps", 0)) for row in rows))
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
            sum(int(row.get("illegal_actions", 0)) for row in rows) / total_steps, 4
        ),
        "override_rejected_rate": round(
            sum(int(row.get("override_rejected_steps", 0)) for row in rows)
            / total_steps,
            4,
        ),
        "mean_decision_switches": round(mean("decision_switches"), 2),
        "mean_bot_health": round(mean("bot_health"), 2),
        "action_distribution": dict(action_counts.most_common()),
    }
