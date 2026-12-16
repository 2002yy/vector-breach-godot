"""Pure-numpy helpers for R62-D RL movement experiments (PPO/math/metrics).

Kept separate from train_rl_movement.py so the repository's lightweight CI
test environment (numpy only, no torch) can verify the P0 math and metric
fixes. No runtime game dependency.
"""

from __future__ import annotations

from collections import Counter

import numpy as np


def mlp_parameter_count(input_dim: int, hidden: list[int], output_dim: int) -> int:
    """Trainable parameters (weights + biases) of an MLP with ReLU hidden layers."""
    dims = [int(input_dim), *[int(width) for width in hidden], int(output_dim)]
    return sum(
        dims[index] * dims[index + 1] + dims[index + 1]
        for index in range(len(dims) - 1)
    )


def compute_gae(
    rewards: np.ndarray,
    values: np.ndarray,
    terminated: np.ndarray,
    truncated: np.ndarray,
    boot_values: np.ndarray,
    last_values: np.ndarray,
    gamma: float,
    gae_lambda: float,
) -> tuple[np.ndarray, np.ndarray]:
    """GAE with terminal vs time-limit truncation handled separately.

    Shapes: rewards/values/terminated/truncated/boot_values are (T, N);
    last_values is (N,). On terminated: next value 0 and GAE chain stops. On
    truncated: bootstrap with V(terminal observation) but GAE chain stops (the
    next observation belongs to a new episode). On non-terminal rollout steps:
    use the next stored value (or last_values at the final step) and continue
    the GAE chain.
    """
    steps, envs = rewards.shape
    advantages = np.zeros((steps, envs), dtype=np.float32)
    last_gae = np.zeros(envs, dtype=np.float32)
    for index in range(steps - 1, -1, -1):
        done = (terminated[index] > 0.5) | (truncated[index] > 0.5)
        next_value = np.where(
            terminated[index] > 0.5,
            0.0,
            np.where(
                truncated[index] > 0.5,
                boot_values[index],
                values[index + 1] if index + 1 < steps else last_values,
            ),
        ).astype(np.float32)
        delta = rewards[index] + gamma * next_value - values[index]
        continuity = 1.0 - done.astype(np.float32)
        last_gae = delta + gamma * gae_lambda * continuity * last_gae
        advantages[index] = last_gae
    returns = advantages + values
    return advantages, returns


def episode_metrics(
    success: bool,
    episode_return: float,
    steps: int,
    initial_distance: float,
    final_info: dict,
    blocked_steps: int,
    collision_steps: int,
    stay_actions: int,
    stationary_steps: int,
    actions: Counter | dict,
) -> dict:
    final_distance = float(final_info.get("distance", 0.0))
    path_length = max(float(final_info.get("path_length", 0.0)), 1e-6)
    progress = (initial_distance - final_distance) / max(initial_distance, 1e-6)
    efficiency = min(1.0, initial_distance / path_length) if success else None
    return {
        "success": bool(success),
        "return": float(episode_return),
        "steps": int(steps),
        "initial_distance": float(initial_distance),
        "final_distance": final_distance,
        "path_length": path_length,
        "progress": float(progress),
        "efficiency": efficiency,
        "blocked_steps": int(blocked_steps),
        "collision_steps": int(collision_steps),
        "stay_actions": int(stay_actions),
        "stationary_steps": int(stationary_steps),
        "timeout": bool(final_info.get("truncated", False)),
        "actions": dict(actions),
    }


def summarize_episodes(records: list[dict]) -> dict:
    count = max(1, len(records))
    returns = [row["return"] for row in records]
    steps = [row["steps"] for row in records]
    successes = sum(1 for row in records if row["success"])
    success_records = [row for row in records if row["success"]]
    efficiency_success = (
        float(np.mean([row["efficiency"] for row in success_records]))
        if success_records
        else 0.0
    )
    efficiency_failed_zero = (
        float(np.mean([row["efficiency"] or 0.0 for row in records]))
        if records
        else 0.0
    )
    total_steps = sum(steps)
    total_blocked = sum(row["blocked_steps"] for row in records)
    total_collision = sum(row["collision_steps"] for row in records)
    total_stay = sum(row["stay_actions"] for row in records)
    total_stationary = sum(row["stationary_steps"] for row in records)
    action_counts: Counter = Counter()
    for row in records:
        action_counts.update(row["actions"])
    total_action_count = max(1, sum(action_counts.values()))
    action_entropy = 0.0
    for value in action_counts.values():
        prob = value / total_action_count
        if prob > 0:
            action_entropy -= prob * float(np.log(prob))
    return {
        "episodes": len(records),
        "success_rate": round(successes / count, 4),
        "mean_return": round(float(np.mean(returns)), 4) if returns else 0.0,
        "mean_steps": round(float(np.mean(steps)), 2) if steps else 0.0,
        "timeout_rate": round(sum(1 for row in records if row["timeout"]) / count, 4),
        # Efficiency is only defined for arrivals; failures count as 0 in the
        # conservative all-episode mean (staying still no longer scores 100%).
        "mean_path_efficiency_success": round(efficiency_success, 4),
        "mean_path_efficiency_failed_zero": round(efficiency_failed_zero, 4),
        "mean_progress": round(float(np.mean([row["progress"] for row in records])), 4)
        if records
        else 0.0,
        "mean_final_distance": round(
            float(np.mean([row["final_distance"] for row in records])), 3
        )
        if records
        else 0.0,
        "mean_path_length": round(
            float(np.mean([row["path_length"] for row in records])), 3
        )
        if records
        else 0.0,
        "blocked_steps_total": int(total_blocked),
        "blocked_step_rate": round(total_blocked / max(1, total_steps), 4),
        "blocked_steps_per_episode": round(total_blocked / count, 2),
        "collision_steps_total": int(total_collision),
        "collision_step_rate": round(total_collision / max(1, total_steps), 4),
        "stay_action_rate": round(total_stay / max(1, total_steps), 4),
        "stationary_step_rate": round(total_stationary / max(1, total_steps), 4),
        "action_entropy": round(float(action_entropy), 4),
        "action_counts": dict(
            sorted(action_counts.items(), key=lambda item: (-item[1], item[0]))[:12]
        ),
    }


def aggregate_episode_summaries(summaries: list[dict]) -> dict:
    if len(summaries) == 1:
        return summaries[0]
    total_episodes = sum(int(item["episodes"]) for item in summaries)
    weights = [int(item["episodes"]) / max(1, total_episodes) for item in summaries]
    out: dict = {"episodes": total_episodes}
    weighted_keys = [
        "success_rate",
        "mean_return",
        "mean_steps",
        "timeout_rate",
        "mean_path_efficiency_success",
        "mean_path_efficiency_failed_zero",
        "mean_progress",
        "mean_final_distance",
        "mean_path_length",
        "blocked_step_rate",
        "blocked_steps_per_episode",
        "collision_step_rate",
        "stay_action_rate",
        "stationary_step_rate",
    ]
    for key in weighted_keys:
        out[key] = round(
            float(
                sum(
                    item.get(key, 0.0) * weight
                    for item, weight in zip(summaries, weights)
                )
            ),
            4,
        )
    for key in ["blocked_steps_total", "collision_steps_total"]:
        out[key] = int(sum(int(item.get(key, 0)) for item in summaries))
    out["action_entropy"] = round(
        float(
            sum(
                item.get("action_entropy", 0.0) * weight
                for item, weight in zip(summaries, weights)
            )
        ),
        4,
    )
    merged_actions: Counter = Counter()
    for item in summaries:
        merged_actions.update(
            {
                str(key): int(value)
                for key, value in item.get("action_counts", {}).items()
            }
        )
    out["action_counts"] = dict(merged_actions.most_common(12))
    return out


def stage_level_for_progress(
    levels: list[str], level_mix: str, progress: float, episode_index: int
) -> str:
    if len(levels) == 1:
        return levels[0]
    if level_mix == "uniform":
        return levels[episode_index % len(levels)]
    # Staged curriculum: weights increase linearly with level difficulty
    # (4 levels -> 10% / 20% / 30% / 40% of total env steps).
    weights = [index + 1 for index in range(len(levels))]
    total = float(sum(weights))
    threshold = 0.0
    clamped = min(max(progress, 0.0), 0.999999)
    for level, weight in zip(levels, weights):
        threshold += weight / total
        if clamped < threshold:
            return level
    return levels[-1]
