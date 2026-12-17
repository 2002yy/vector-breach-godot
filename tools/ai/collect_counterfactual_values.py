"""R63-A P2 counterfactual behavior-value data collection.

For each (scenario, seed) initial state:
  * run the existing BotDecision rule from the initial state to completion;
  * for every legal candidate at the initial state, reset to the SAME state,
    execute that candidate for one high-level step (0.5 s), then continue with
    the rule policy to episode end.
Stores short-term outcome + long-term return/advantage per candidate. Uses the
existing learning-only BehaviorSelectionEnv (no formal AI changes).
"""

from __future__ import annotations

import argparse
import json
import socket
import subprocess
import sys
import time
from collections import Counter, defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "authoring"))
sys.path.insert(0, str(ROOT / "tools" / "ai"))

from behavior_env_client import ACTION_NAMES, connect_with_retry  # noqa: E402
from behavior_rl import validate_observation  # noqa: E402
from behavior_value import CONTROLLED_SCENARIOS  # noqa: E402
from heavy_run_lock import HeavyRunLock  # noqa: E402

GODOT_EXE = r"D:\Godot\4.7.1\Godot_v4.7.1-stable_win64_console.exe"


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def run_counterfactual(
    client,
    seed: int,
    scenario: str,
    first_action: int | None,
    max_steps: int = 25,
) -> dict:
    obs, info = client.reset(seed, scenario)
    validate_observation(obs)
    obs0 = obs
    reset_info = info
    steps = 0
    total_reward = 0.0
    done = False
    immediate_reward = 0.0
    immediate_info: dict = {}
    last_info = info
    executed_actions: Counter = Counter()
    while not done and steps < max_steps:
        action = int(first_action) if steps == 0 and first_action is not None else -1
        obs, reward, terminated, truncated, step_info = client.step(action)
        if steps == 0:
            immediate_reward = float(reward)
            immediate_info = dict(step_info)
        total_reward += float(reward)
        steps += 1
        executed_actions[str(step_info.get("executed_action", ""))] += 1
        done = bool(terminated or truncated)
        last_info = step_info
    initial_distance = max(float(reset_info.get("objective_start_distance", 1.0)), 1e-6)
    final_distance = float(last_info.get("objective_distance", initial_distance))
    return {
        "obs0": obs0,
        "reset_info": reset_info,
        "steps": steps,
        "return": round(total_reward, 4),
        "success": bool(last_info.get("objective_reached", False)),
        "bot_dead": bool(last_info.get("bot_dead", False)),
        "enemy_killed": bool(last_info.get("enemy_killed", False)),
        "final_objective_distance": round(final_distance, 3),
        "progress": round((initial_distance - final_distance) / initial_distance, 4),
        "immediate_reward": round(immediate_reward, 4),
        "immediate_info": {
            key: immediate_info.get(key)
            for key in (
                "action_name",
                "executed_action",
                "override_applied",
                "override_rejected",
                "illegal_action",
                "objective_distance",
                "objective_reached",
                "bot_health",
                "enemy_health",
                "enemy_alive",
                "enemy_killed",
                "bot_dead",
                "damage_taken",
                "damage_dealt",
                "reward_progress",
            )
        },
        "executed_actions": dict(executed_actions),
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--scenarios", default=",".join(CONTROLLED_SCENARIOS))
    parser.add_argument("--seed-start", type=int, default=1000)
    parser.add_argument("--seed-count", type=int, default=12)
    parser.add_argument("--max-steps", type=int, default=25)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--tag", default="r63a-counterfactual")
    args = parser.parse_args()
    scenarios = [item.strip() for item in args.scenarios.split(",") if item.strip()]
    seeds = [args.seed_start + index for index in range(args.seed_count)]
    out = args.out.resolve()
    out.parent.mkdir(parents=True, exist_ok=True)
    port = free_port()
    log_file = out.with_suffix(".server.log").open("w", encoding="utf-8")
    lock = HeavyRunLock(task=args.tag, project=str(ROOT), need_gb=1.5, timeout_s=1800)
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
        started = time.time()
        rows: list[dict] = []
        coverage = Counter()
        scenario_states = Counter()
        max_feature_match_diff = 0.0
        for scenario in scenarios:
            for seed in seeds:
                baseline = run_counterfactual(
                    client, seed, scenario, None, args.max_steps
                )
                obs0 = baseline["obs0"]
                allowed = [bool(flag) for flag in obs0["allowed"]]
                for index, name in enumerate(ACTION_NAMES):
                    if allowed[index]:
                        coverage[name] += 1
                scenario_states[scenario] += 1
                candidates = {
                    str(row["action"]): {
                        "allowed": bool(row.get("allowed", False)),
                        "score": float(row.get("score", 0.0)),
                    }
                    for row in obs0.get("candidates", [])
                }
                for action_index, action_name in enumerate(ACTION_NAMES):
                    if not allowed[action_index]:
                        continue
                    cf = run_counterfactual(
                        client, seed, scenario, action_index, args.max_steps
                    )
                    cf_obs = cf["obs0"]
                    feature_diff = float(
                        max(
                            abs(float(a) - float(b))
                            for a, b in zip(
                                obs0["features"], cf_obs["features"], strict=True
                            )
                        )
                    )
                    max_feature_match_diff = max(max_feature_match_diff, feature_diff)
                    rows.append(
                        {
                            "scenario": scenario,
                            "seed": seed,
                            "state_id": f"{scenario}:{seed}",
                            "action_index": action_index,
                            "action_name": action_name,
                            "features": obs0["features"],
                            "allowed": allowed,
                            "candidate_actions": [
                                row["action"] for row in obs0["candidates"]
                            ],
                            "candidates": candidates,
                            "rule_action": obs0["rule_action"],
                            "rule_action_index": int(obs0["rule_action_index"]),
                            "is_rule_action": action_index
                            == int(obs0["rule_action_index"]),
                            "immediate_reward": cf["immediate_reward"],
                            "immediate_info": cf["immediate_info"],
                            "counterfactual_return": cf["return"],
                            "counterfactual_success": cf["success"],
                            "counterfactual_steps": cf["steps"],
                            "counterfactual_final_distance": cf[
                                "final_objective_distance"
                            ],
                            "rule_return": baseline["return"],
                            "rule_success": baseline["success"],
                            "rule_steps": baseline["steps"],
                            "advantage_vs_rule": round(
                                cf["return"] - baseline["return"], 4
                            ),
                            "relative_return": round(
                                cf["return"] - baseline["return"], 4
                            ),
                            "immediate_progress": float(
                                cf["immediate_info"].get("reward_progress", 0.0)
                            ),
                            "feature_match_diff": round(feature_diff, 6),
                        }
                    )
        # Aggregate stats
        by_action: dict[str, dict] = {}
        for name in ACTION_NAMES:
            subset = [row for row in rows if row["action_name"] == name]
            if not subset:
                continue
            advantages = [float(row["advantage_vs_rule"]) for row in subset]
            by_action[name] = {
                "samples": len(subset),
                "mean_advantage": round(sum(advantages) / len(advantages), 4),
                "positive_advantage_rate": round(
                    sum(1 for value in advantages if value > 1e-6) / len(advantages), 4
                ),
                "mean_immediate_reward": round(
                    sum(float(row["immediate_reward"]) for row in subset) / len(subset),
                    4,
                ),
                "success_rate": round(
                    sum(1 for row in subset if row["counterfactual_success"])
                    / len(subset),
                    4,
                ),
            }
        state_best_action: Counter = Counter()
        by_state: dict[str, list[dict]] = defaultdict(list)
        for row in rows:
            by_state[row["state_id"]].append(row)
        states_with_value_spread: Counter = Counter()
        for scenario in scenarios:
            spread_states = 0
            for seed in seeds:
                subset = by_state.get(f"{scenario}:{seed}", [])
                if not subset:
                    continue
                best = max(subset, key=lambda row: float(row["counterfactual_return"]))
                state_best_action[best["action_name"]] += 1
            for seed in seeds:
                subset = by_state.get(f"{scenario}:{seed}", [])
                if not subset:
                    continue
                values = [float(row["counterfactual_return"]) for row in subset]
                if max(values) - min(values) > 0.5:
                    spread_states += 1
            states_with_value_spread[scenario] = spread_states
        report = {
            "schema": 1,
            "kind": "r63a_counterfactual_values",
            "scenarios": scenarios,
            "seeds": seeds,
            "max_steps": args.max_steps,
            "elapsed_seconds": round(time.time() - started, 2),
            "coverage": dict(coverage),
            "scenario_states": dict(scenario_states),
            "max_feature_match_diff": round(max_feature_match_diff, 6),
            "by_action": by_action,
            "best_action_by_state": dict(state_best_action),
            "states_with_value_spread_gt_0_5": dict(states_with_value_spread),
            "rows": rows,
        }
        out.write_text(
            json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8"
        )
        client.close()
        print(
            "COUNTERFACTUAL_WRITTEN",
            out,
            "rows=",
            len(rows),
            "states=",
            len(by_state),
            "feature_match_diff=",
            max_feature_match_diff,
            flush=True,
        )
        print("coverage", dict(coverage), "best", dict(state_best_action), flush=True)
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
