"""R63-A/R63-B counterfactual behavior-value data collection.

For each (map, scenario, seed) state:
  * run the existing BotDecision rule from the initial state (screening);
  * prioritize states where the rule shows a loss (failure or low return) and
    retain normal control states up to a target budget;
  * for every selected state and every legal initial candidate, reset to the
    SAME state, execute that candidate for one high-level step (0.5 s), then
    continue with the rule policy to episode end.
Stores short-term outcome + long-term return/advantage per candidate, plus
state/feature/rule-continuation/execution consistency checks.
"""

from __future__ import annotations

import argparse
import json
import socket
import subprocess
import sys
import time
from collections import Counter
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


def run_rollout(
    client,
    seed: int,
    scenario: str,
    map_id: str,
    first_action: int | None,
    max_steps: int = 25,
) -> dict:
    obs, info = client.reset(seed, scenario, map_id)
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
                "executed_state",
                "decision_action",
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
                "task_executor",
            )
        },
        "executed_actions": dict(executed_actions),
        "task_interruptions": int(
            (last_info.get("task_executor", {}) or {}).get("interruptions", 0)
        ),
        "task_resumes": int(
            (last_info.get("task_executor", {}) or {}).get("resumes", 0)
        ),
    }


def selection_order_key(state: dict) -> int:
    text = f"{state['map_id']}:{state['scenario']}:{state['seed']}"
    value = 17
    for char in text:
        value = (value * 31 + ord(char)) % 1000003
    return value


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--scenarios", default=",".join([*CONTROLLED_SCENARIOS, "dynamic_mix"])
    )
    parser.add_argument("--maps", default="arena_a,arena_b")
    parser.add_argument("--seed-start", type=int, default=1000)
    parser.add_argument("--seed-count", type=int, default=12)
    parser.add_argument("--target-states", type=int, default=0)
    parser.add_argument(
        "--priority-return-threshold",
        type=float,
        default=2.0,
        help="states with rule failure or return <= threshold are prioritized as loss states",
    )
    parser.add_argument("--max-steps", type=int, default=25)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--tag", default="r63a-counterfactual")
    args = parser.parse_args()
    scenarios = [item.strip() for item in args.scenarios.split(",") if item.strip()]
    maps = [item.strip() for item in args.maps.split(",") if item.strip()]
    seeds = [args.seed_start + index for index in range(args.seed_count)]
    out = args.out.resolve()
    out.parent.mkdir(parents=True, exist_ok=True)
    port = free_port()
    log_file = out.with_suffix(".server.log").open("w", encoding="utf-8")
    lock = HeavyRunLock(task=args.tag, project=str(ROOT), need_gb=1.5, timeout_s=3600)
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
        pool: list[dict] = []
        # Stage 1: rule screening for every pooled (map, scenario, seed) state.
        for map_id in maps:
            for scenario in scenarios:
                for seed in seeds:
                    baseline = run_rollout(
                        client, seed, scenario, map_id, None, args.max_steps
                    )
                    loss = bool(
                        (not baseline["success"])
                        or baseline["bot_dead"]
                        or float(baseline["return"]) <= args.priority_return_threshold
                    )
                    pool.append(
                        {
                            "map_id": map_id,
                            "scenario": scenario,
                            "seed": seed,
                            "baseline": baseline,
                            "priority_loss": loss,
                        }
                    )
        loss_pool = [state for state in pool if state["priority_loss"]]
        control_pool = [state for state in pool if not state["priority_loss"]]
        if args.target_states > 0 and args.target_states < len(pool):
            loss_sorted = sorted(loss_pool, key=selection_order_key)
            control_sorted = sorted(control_pool, key=selection_order_key)
            selected = loss_sorted[: args.target_states]
            if len(selected) < args.target_states:
                selected.extend(control_sorted[: args.target_states - len(selected)])
            selected_keys = {
                (state["map_id"], state["scenario"], state["seed"])
                for state in selected
            }
            for state in pool:
                state["selected_for_counterfactual"] = (
                    state["map_id"],
                    state["scenario"],
                    state["seed"],
                ) in selected_keys
        else:
            for state in pool:
                state["selected_for_counterfactual"] = True
        selected_states = [
            state for state in pool if state["selected_for_counterfactual"]
        ]
        # Stage 2: enumerate all legal candidates for selected states.
        rows: list[dict] = []
        coverage = Counter()
        scenario_states = Counter()
        map_states = Counter()
        best_action_by_state = Counter()
        states_with_value_spread = Counter()
        rule_candidate_mismatches = 0
        max_rule_return_mismatch = 0.0
        max_feature_match_diff = 0.0
        executed_mismatch_total = 0
        executed_total = 0
        task_interruption_states = Counter()
        for state in selected_states:
            if int(state["baseline"]["task_interruptions"]) > 0:
                task_interruption_states[state["scenario"]] += 1
            map_id = state["map_id"]
            scenario = state["scenario"]
            seed = state["seed"]
            baseline = state["baseline"]
            obs0 = baseline["obs0"]
            allowed = [bool(flag) for flag in obs0["allowed"]]
            for index, name in enumerate(ACTION_NAMES):
                if allowed[index]:
                    coverage[name] += 1
            scenario_states[scenario] += 1
            map_states[map_id] += 1
            candidates = {
                str(row["action"]): {
                    "allowed": bool(row.get("allowed", False)),
                    "score": float(row.get("score", 0.0)),
                }
                for row in obs0.get("candidates", [])
            }
            state_rows: list[dict] = []
            for action_index, action_name in enumerate(ACTION_NAMES):
                if not allowed[action_index]:
                    continue
                cf = run_rollout(
                    client, seed, scenario, map_id, action_index, args.max_steps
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
                is_rule_action = action_index == int(obs0["rule_action_index"])
                if is_rule_action:
                    mismatch = abs(float(cf["return"]) - float(baseline["return"]))
                    max_rule_return_mismatch = max(max_rule_return_mismatch, mismatch)
                    if mismatch > 1e-4:
                        rule_candidate_mismatches += 1
                intended = action_name
                executed_snapshot = str(cf["immediate_info"].get("executed_action", ""))
                decision_action = str(cf["immediate_info"].get("decision_action", ""))
                executed = executed_snapshot if executed_snapshot else decision_action
                executed_mismatch = executed != intended
                executed_total += 1
                if executed_mismatch:
                    executed_mismatch_total += 1
                row = {
                    "map_id": map_id,
                    "scenario": scenario,
                    "seed": seed,
                    "state_id": f"{map_id}:{scenario}:{seed}",
                    "priority_loss": bool(state["priority_loss"]),
                    "selected_for_counterfactual": True,
                    "action_index": action_index,
                    "action_name": action_name,
                    "features": obs0["features"],
                    "allowed": allowed,
                    "candidate_actions": [row["action"] for row in obs0["candidates"]],
                    "candidates": candidates,
                    "rule_action": obs0["rule_action"],
                    "rule_action_index": int(obs0["rule_action_index"]),
                    "is_rule_action": is_rule_action,
                    "immediate_reward": cf["immediate_reward"],
                    "immediate_info": cf["immediate_info"],
                    "effective_executed_action": executed,
                    "executed_matches_intended": not executed_mismatch,
                    "counterfactual_return": cf["return"],
                    "counterfactual_success": cf["success"],
                    "counterfactual_steps": cf["steps"],
                    "counterfactual_final_distance": cf["final_objective_distance"],
                    "rule_return": baseline["return"],
                    "rule_success": baseline["success"],
                    "rule_steps": baseline["steps"],
                    "rule_task_interruptions": baseline["task_interruptions"],
                    "rule_task_resumes": baseline["task_resumes"],
                    "advantage_vs_rule": round(cf["return"] - baseline["return"], 4),
                    "relative_return": round(cf["return"] - baseline["return"], 4),
                    "immediate_progress": float(
                        cf["immediate_info"].get("reward_progress", 0.0)
                    ),
                    "feature_match_diff": round(feature_diff, 6),
                }
                state_rows.append(row)
                rows.append(row)
            if state_rows:
                values = [float(row["counterfactual_return"]) for row in state_rows]
                if max(values) - min(values) > 0.5:
                    states_with_value_spread[scenario] += 1
                best = max(
                    state_rows, key=lambda row: float(row["counterfactual_return"])
                )
                best_action_by_state[best["action_name"]] += 1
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
                    sum(1 for value in advantages if value > 1e-6) / len(advantages),
                    4,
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
                "executed_matches_intended_rate": round(
                    sum(1 for row in subset if row["executed_matches_intended"])
                    / len(subset),
                    4,
                ),
            }
        screening = {
            "pool_states": len(pool),
            "loss_states": len(loss_pool),
            "control_states": len(control_pool),
            "selected_states": len(selected_states),
            "selected_loss_states": sum(
                1 for state in selected_states if state["priority_loss"]
            ),
            "selected_control_states": sum(
                1 for state in selected_states if not state["priority_loss"]
            ),
            "best_action_by_state": dict(best_action_by_state),
            "states_with_value_spread_gt_0_5": dict(states_with_value_spread),
            "rule_candidate_return_mismatches": rule_candidate_mismatches,
            "max_rule_return_mismatch": round(max_rule_return_mismatch, 6),
            "max_feature_match_diff": round(max_feature_match_diff, 6),
            "execution_mismatch_count": executed_mismatch_total,
            "execution_total": executed_total,
            "execution_mismatch_rate": round(
                executed_mismatch_total / max(1, executed_total), 4
            ),
            "states_with_rule_task_interruptions": dict(task_interruption_states),
        }
        report = {
            "schema": 1,
            "kind": "r63b_counterfactual_values",
            "maps": maps,
            "scenarios": scenarios,
            "seeds": seeds,
            "max_steps": args.max_steps,
            "priority_return_threshold": args.priority_return_threshold,
            "elapsed_seconds": round(time.time() - started, 2),
            "screening": screening,
            "coverage": dict(coverage),
            "scenario_states": dict(scenario_states),
            "map_states": dict(map_states),
            "by_action": by_action,
            "max_feature_match_diff": round(max_feature_match_diff, 6),
            "rows": rows,
        }
        out.write_text(
            json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8"
        )
        client.close()
        print(
            "COUNTERFACTUAL_WRITTEN",
            out,
            "pool=",
            len(pool),
            "selected=",
            len(selected_states),
            "rows=",
            len(rows),
            "elapsed=",
            round(time.time() - started, 1),
            flush=True,
        )
        print("screening", json.dumps(screening, ensure_ascii=False), flush=True)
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
