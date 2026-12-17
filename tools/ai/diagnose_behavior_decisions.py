"""R63-A P2 personal behavior diagnostics.

Measures legal candidate coverage, action-mask legality, chosen vs executed
actions, actual execution durations, reward distributions and rule-demo bias
on controlled + default BehaviorSelectionEnv scenarios. Optionally compares an
existing 40-dim behavior policy (R62-G checkpoint).
"""

from __future__ import annotations

import argparse
import json
import socket
import subprocess
import sys
from collections import Counter, defaultdict
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "authoring"))
sys.path.insert(0, str(ROOT / "tools" / "ai"))

from behavior_env_client import ACTION_NAMES, connect_with_retry  # noqa: E402
from behavior_rl import (  # noqa: E402
    mask_logits_numpy,
    validate_observation,
)
from behavior_value import CONTROLLED_SCENARIOS, NATURAL_SCENARIOS  # noqa: E402
from heavy_run_lock import HeavyRunLock  # noqa: E402

GODOT_EXE = r"D:\Godot\4.7.1\Godot_v4.7.1-stable_win64_console.exe"


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


class BehaviorNumpyPolicy:
    def __init__(self, path: Path) -> None:
        data = json.loads(path.read_text(encoding="utf-8"))
        self.layers = []
        for layer in data["layers"]:
            weight = np.asarray(layer["weight"], dtype=np.float32)
            bias = np.asarray(layer["bias"], dtype=np.float32)
            self.layers.append((weight, bias))
        self.metadata = data.get("metadata", {})
        self.path = str(path)

    def logits(self, features: list[float]) -> np.ndarray:
        x = np.asarray(features, dtype=np.float32)[None, :]
        for index, (weight, bias) in enumerate(self.layers):
            x = x @ weight.T + bias
            if index < len(self.layers) - 1:
                x = np.maximum(x, 0.0)
        return x[0]

    def action(self, obs: dict) -> int:
        logits = mask_logits_numpy(self.logits(obs["features"]), obs["allowed"])
        return int(np.argmax(logits))


def percentile(values: list[float], fraction: float) -> float:
    if not values:
        return 0.0
    ordered = sorted(values)
    index = min(len(ordered) - 1, max(0, int(round((len(ordered) - 1) * fraction))))
    return float(ordered[index])


def analyze_episodes(
    client,
    seeds: list[int],
    scenarios: list[str],
    policy: BehaviorNumpyPolicy | None,
    map_id: str = "arena_a",
    max_steps: int = 25,
) -> dict:
    legal_coverage: Counter = Counter()
    legal_count_hist: Counter = Counter()
    chosen_actions: Counter = Counter()
    executed_actions: Counter = Counter()
    scenarios_actions: dict[str, Counter] = defaultdict(Counter)
    durations_by_action: dict[str, list[int]] = defaultdict(list)
    all_durations: list[int] = []
    step_rewards: list[float] = []
    episode_returns: list[float] = []
    progress_values: list[float] = []
    damage_taken_values: list[float] = []
    damage_dealt_values: list[float] = []
    chosen_executed_mismatch = 0
    total_steps = 0
    illegal_actions = 0
    override_rejected = 0
    task_interruptions = 0
    task_resumes = 0
    mask_changes = 0
    episodes = 0
    successes = 0
    for scenario_arg in scenarios:
        scenario = "" if scenario_arg == "default" else scenario_arg
        for seed in seeds:
            obs, info = client.reset(seed, scenario, map_id)
            validate_observation(obs)
            done = False
            steps = 0
            episode_return = 0.0
            current_executed = ""
            current_duration = 0
            last_allowed: tuple[bool, ...] | None = None
            while not done and steps < max_steps:
                validate_observation(obs)
                allowed = [bool(flag) for flag in obs["allowed"]]
                allowed_key = tuple(allowed)
                if last_allowed is not None and allowed_key != last_allowed:
                    mask_changes += 1
                last_allowed = allowed_key
                for index, name in enumerate(ACTION_NAMES):
                    if allowed[index]:
                        legal_coverage[name] += 1
                legal_count_hist[sum(1 for flag in allowed if flag)] += 1
                if policy is None:
                    action = -1
                    chosen_name = str(obs["rule_action"])
                else:
                    action = policy.action(obs)
                    chosen_name = ACTION_NAMES[action]
                obs, reward, terminated, truncated, step_info = client.step(action)
                total_steps += 1
                chosen_actions[chosen_name] += 1
                scenarios_actions[scenario or "default"][chosen_name] += 1
                executed = str(step_info.get("executed_action", ""))
                executed_actions[executed] += 1
                if executed != chosen_name:
                    chosen_executed_mismatch += 1
                if executed and executed == current_executed:
                    current_duration += 1
                else:
                    if current_executed and current_duration > 0:
                        durations_by_action[current_executed].append(current_duration)
                        all_durations.append(current_duration)
                    current_executed = executed
                    current_duration = 1
                step_rewards.append(float(reward))
                episode_return += float(reward)
                progress_values.append(float(step_info.get("reward_progress", 0.0)))
                damage_taken_values.append(float(step_info.get("damage_taken", 0.0)))
                damage_dealt_values.append(float(step_info.get("damage_dealt", 0.0)))
                if bool(step_info.get("illegal_action", False)):
                    illegal_actions += 1
                if bool(step_info.get("override_rejected", False)):
                    override_rejected += 1
                executor = step_info.get("task_executor", {}) or {}
                task_interruptions = max(
                    task_interruptions, int(executor.get("interruptions", 0))
                )
                task_resumes = max(task_resumes, int(executor.get("resumes", 0)))
                steps += 1
                done = bool(terminated or truncated)
                last_info = step_info
            if current_executed and current_duration > 0:
                durations_by_action[current_executed].append(current_duration)
                all_durations.append(current_duration)
            episodes += 1
            successes += 1 if bool(last_info.get("objective_reached", False)) else 0
            episode_returns.append(episode_return)

    def stats(values: list[float]) -> dict:
        if not values:
            return {"n": 0}
        arr = np.asarray(values, dtype=np.float64)
        return {
            "n": len(values),
            "mean": round(float(arr.mean()), 4),
            "std": round(float(arr.std()), 4),
            "min": round(float(arr.min()), 4),
            "p50": round(percentile(values, 0.50), 4),
            "p90": round(percentile(values, 0.90), 4),
            "max": round(float(arr.max()), 4),
        }

    return {
        "episodes": episodes,
        "success_rate": round(successes / max(1, episodes), 4),
        "total_steps": total_steps,
        "illegal_action_rate": round(illegal_actions / max(1, total_steps), 4),
        "override_rejected_rate": round(override_rejected / max(1, total_steps), 4),
        "chosen_executed_mismatch_rate": round(
            chosen_executed_mismatch / max(1, total_steps), 4
        ),
        "mask_change_count": mask_changes,
        "task_interruptions_max_per_episode": task_interruptions,
        "task_resumes_max_per_episode": task_resumes,
        "map_id": map_id,
        "legal_action_coverage": dict(legal_coverage),
        "legal_action_availability_rate": {
            name: round(legal_coverage.get(name, 0) / max(1, total_steps), 4)
            for name in ACTION_NAMES
        },
        "legal_count_histogram": {
            str(key): value for key, value in sorted(legal_count_hist.items())
        },
        "chosen_action_distribution": dict(chosen_actions.most_common()),
        "executed_action_distribution": dict(executed_actions.most_common()),
        "chosen_action_by_scenario": {
            key: dict(counter.most_common())
            for key, counter in scenarios_actions.items()
        },
        "execution_duration_steps": {
            "all": stats([float(value) for value in all_durations]),
            "by_action": {
                key: {
                    "n": len(values),
                    "mean": round(sum(values) / len(values), 2),
                    "p90": percentile([float(v) for v in values], 0.90),
                    "max": max(values),
                }
                for key, values in durations_by_action.items()
            },
        },
        "step_reward": stats(step_rewards),
        "episode_return": stats(episode_returns),
        "step_progress_component": stats(progress_values),
        "step_damage_taken": stats(damage_taken_values),
        "step_damage_dealt": stats(damage_dealt_values),
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--scenarios",
        default=",".join([*CONTROLLED_SCENARIOS, *NATURAL_SCENARIOS]),
    )
    parser.add_argument("--map-id", default="arena_a")
    parser.add_argument("--seed-start", type=int, default=1000)
    parser.add_argument("--seed-count", type=int, default=5)
    parser.add_argument("--policy", type=Path, default=None)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--tag", default="r63a-behavior-diagnostics")
    args = parser.parse_args()
    scenarios = [item.strip() for item in args.scenarios.split(",") if item.strip()]
    seeds = [args.seed_start + index for index in range(args.seed_count)]
    out = args.out.resolve()
    out.parent.mkdir(parents=True, exist_ok=True)
    port = free_port()
    log_file = out.with_suffix(".server.log").open("w", encoding="utf-8")
    lock = HeavyRunLock(task=args.tag, project=str(ROOT), need_gb=1.5, timeout_s=900)
    if not lock.acquire():
        return 2
    proc = subprocess.Popen(
        [
            GODOT_EXE,
            "--headless",
            "--fixed-fps",
            "60",
            "--path",
            str(ROOT),
            "--script",
            "tools/authoring/behavior_env_server.gd",
            "--",
            "--port",
            str(port),
        ],
        cwd=str(ROOT),
        stdout=log_file,
        stderr=subprocess.STDOUT,
    )
    try:
        client = connect_with_retry(port, timeout=60)
        report = {
            "schema": 1,
            "kind": "r63a_behavior_diagnostics",
            "scenarios": scenarios,
            "map_id": args.map_id,
            "seeds": seeds,
            "rule": analyze_episodes(
                client, seeds, scenarios, None, map_id=args.map_id
            ),
        }
        if args.policy is not None:
            policy = BehaviorNumpyPolicy(args.policy.resolve())
            report["policy"] = {
                "path": str(policy.path),
                "metadata": policy.metadata,
                "diagnostics": analyze_episodes(
                    client, seeds, scenarios, policy, map_id=args.map_id
                ),
            }
        out.write_text(
            json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8"
        )
        client.close()
        print("DIAGNOSTICS_WRITTEN", out, flush=True)
        return 0
    finally:
        try:
            proc.wait(timeout=5)
        except Exception:
            proc.kill()
        log_file.close()
        lock.release()


if __name__ == "__main__":
    raise SystemExit(main())
