"""R63-A P3 behavior utility correction evaluation.

Compares on independent scenarios and held-out seeds:
  rule                 - existing BotDecision
  improved_rule        - handcrafted diagnostic-informed rule scores
  network_value        - supervised MLP predicted counterfactual advantage
  rule_plus_learning   - BotDecision candidate score + lambda * learned value
  random               - uniform over legal candidates
"""

from __future__ import annotations

import argparse
import json
import random
import socket
import subprocess
import sys
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "authoring"))
sys.path.insert(0, str(ROOT / "tools" / "ai"))

from behavior_env_client import ACTION_NAMES, connect_with_retry  # noqa: E402
from behavior_rl import legal_action_indices, validate_observation  # noqa: E402
from behavior_value import (  # noqa: E402
    CONTROLLED_SCENARIOS,
    choose_improved_rule,
    choose_network_value,
    choose_rule_plus_correction,
    load_value_policy,
    summarize_rows,
)
from heavy_run_lock import HeavyRunLock  # noqa: E402

GODOT_EXE = r"D:\Godot\4.7.1\Godot_v4.7.1-stable_win64_console.exe"


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def run_episode(
    client,
    mode: str,
    seed: int,
    scenario: str,
    value_policy: dict | None,
    correction_weight: float,
    rng: random.Random,
) -> dict:
    scenario_arg = "" if scenario == "default" else scenario
    obs, reset_info = client.reset(seed, scenario_arg)
    validate_observation(obs)
    initial_distance = max(float(reset_info.get("objective_start_distance", 1.0)), 1e-6)
    steps = 0
    total_reward = 0.0
    done = False
    actions: Counter = Counter()
    illegal_actions = 0
    last_info = reset_info
    while not done and steps < 25:
        validate_observation(obs)
        if mode == "rule":
            action = -1
        elif mode == "random":
            legal = legal_action_indices(obs["allowed"])
            action = legal[rng.randrange(len(legal))]
        elif mode == "improved_rule":
            action = choose_improved_rule(obs)
        elif mode == "network_value":
            assert value_policy is not None
            action = choose_network_value(obs, value_policy)
        elif mode == "rule_plus_learning":
            assert value_policy is not None
            action = choose_rule_plus_correction(obs, value_policy, correction_weight)
        else:
            raise ValueError(mode)
        obs, reward, terminated, truncated, info = client.step(action)
        total_reward += float(reward)
        steps += 1
        done = bool(terminated or truncated)
        chosen_name = str(
            info.get("action_name", ACTION_NAMES[action] if action >= 0 else "rule")
        )
        actions[chosen_name] += 1
        if bool(info.get("illegal_action", False)):
            illegal_actions += 1
        last_info = info
    final_distance = float(last_info.get("objective_distance", initial_distance))
    return {
        "seed": seed,
        "scenario": scenario,
        "mode": mode,
        "success": bool(last_info.get("objective_reached", False)),
        "return": round(total_reward, 4),
        "steps": steps,
        "progress": round((initial_distance - final_distance) / initial_distance, 4),
        "final_objective_distance": round(final_distance, 3),
        "bot_dead": bool(last_info.get("bot_dead", False)),
        "enemy_killed": bool(last_info.get("enemy_killed", False)),
        "illegal_actions": illegal_actions,
        "actions": dict(actions),
    }


def evaluate_mode(
    client,
    mode: str,
    scenarios: list[str],
    seeds: list[int],
    value_policy: dict | None,
    correction_weight: float,
) -> dict:
    rng = random.Random(12345)
    rows = [
        run_episode(client, mode, seed, scenario, value_policy, correction_weight, rng)
        for scenario in scenarios
        for seed in seeds
    ]
    report = summarize_rows(rows)
    by_scenario = {}
    for scenario in scenarios:
        subset = [row for row in rows if row["scenario"] == scenario]
        if subset:
            by_scenario[scenario or "default"] = summarize_rows(subset)
    report["by_scenario"] = by_scenario
    return report


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--seeds", default="60000,60001,60002,60003,60004,60005,60006,60007,60008,60009"
    )
    parser.add_argument(
        "--scenarios",
        default=",".join([*CONTROLLED_SCENARIOS, "default"]),
    )
    parser.add_argument("--value-policy", type=Path, required=True)
    parser.add_argument("--correction-weight", type=float, default=5.0)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--tag", default="r63a-eval-value")
    args = parser.parse_args()
    seeds = [int(item.strip()) for item in args.seeds.split(",") if item.strip()]
    scenarios = [item.strip() for item in args.scenarios.split(",") if item.strip()]
    value_policy = load_value_policy(args.value_policy.resolve())
    out = args.out.resolve()
    out.parent.mkdir(parents=True, exist_ok=True)
    port = free_port()
    log_file = out.with_suffix(".server.log").open("w", encoding="utf-8")
    lock = HeavyRunLock(task=args.tag, project=str(ROOT), need_gb=1.5, timeout_s=1200)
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
        modes = [
            "rule",
            "improved_rule",
            "network_value",
            "rule_plus_learning",
            "random",
        ]
        report = {
            "schema": 1,
            "kind": "r63a_behavior_value_eval",
            "scenarios": scenarios,
            "seeds": seeds,
            "value_policy": str(args.value_policy.resolve()),
            "correction_weight": args.correction_weight,
            "modes": {},
        }
        for mode in modes:
            report["modes"][mode] = evaluate_mode(
                client, mode, scenarios, seeds, value_policy, args.correction_weight
            )
            print(
                mode,
                json.dumps(
                    {
                        key: report["modes"][mode][key]
                        for key in (
                            "success_rate",
                            "mean_return",
                            "mean_steps",
                            "mean_progress",
                            "bot_death_rate",
                            "enemy_kill_rate",
                            "illegal_action_rate",
                            "action_distribution",
                        )
                    }
                ),
                flush=True,
            )
        out.write_text(
            json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8"
        )
        client.close()
        print("BEHAVIOR_VALUE_EVAL_WRITTEN", out, flush=True)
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
