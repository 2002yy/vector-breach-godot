"""R63-A/R63-B behavior utility correction evaluation.

Compares on held-out scenarios, maps and seeds:
  rule                       - existing BotDecision
  improved_rule              - handcrafted diagnostic-informed rule scores
  random                     - uniform over legal candidates
  <model>:network_value      - supervised MLP predicted counterfactual advantage
  <model>:rule_plus_learning - BotDecision candidate score + lambda * learned value
  <model>:rule_plus_fallback - rule+learning, fallback to rule on low confidence
Also computes offline decision regret against precomputed counterfactual test
data when --counterfactual-test is supplied.
"""

from __future__ import annotations

import argparse
import json
import random
import socket
import subprocess
import sys
from collections import Counter, defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "authoring"))
sys.path.insert(0, str(ROOT / "tools" / "ai"))

from behavior_env_client import ACTION_NAMES, connect_with_retry  # noqa: E402
from behavior_rl import legal_action_indices, validate_observation  # noqa: E402
from behavior_value import (  # noqa: E402
    CONTROLLED_SCENARIOS,
    NATURAL_SCENARIOS,
    choose_improved_rule,
    choose_network_value,
    choose_rule_plus_correction,
    choose_rule_plus_correction_fallback,
    load_value_policy,
    summarize_rows,
)
from heavy_run_lock import HeavyRunLock  # noqa: E402

GODOT_EXE = r"D:\Godot\4.7.1\Godot_v4.7.1-stable_win64_console.exe"


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def select_action(
    mode: str,
    obs: dict,
    policy: dict | None,
    correction_weight: float,
    confidence_margin: float,
    rng: random.Random | None = None,
) -> int:
    if mode == "rule":
        return int(obs["rule_action_index"])
    if mode == "improved_rule":
        return choose_improved_rule(obs)
    if mode == "random":
        legal = legal_action_indices(obs["allowed"])
        assert rng is not None
        return legal[rng.randrange(len(legal))]
    if mode.endswith(":network_value"):
        assert policy is not None
        return choose_network_value(obs, policy)
    if mode.endswith(":rule_plus_learning"):
        assert policy is not None
        return choose_rule_plus_correction(obs, policy, correction_weight)
    if mode.endswith(":rule_plus_fallback"):
        assert policy is not None
        return choose_rule_plus_correction_fallback(
            obs, policy, correction_weight, confidence_margin
        )
    raise ValueError(mode)


def run_episode(
    client,
    mode: str,
    seed: int,
    scenario: str,
    map_id: str,
    value_policy: dict | None,
    correction_weight: float,
    confidence_margin: float,
    rng: random.Random,
) -> dict:
    scenario_arg = "" if scenario == "default" else scenario
    obs, reset_info = client.reset(seed, scenario_arg, map_id)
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
        action = select_action(
            mode, obs, value_policy, correction_weight, confidence_margin, rng
        )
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
        "map_id": map_id,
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
    map_id: str,
    value_policy: dict | None,
    correction_weight: float,
    confidence_margin: float,
) -> dict:
    rng = random.Random(12345)
    rows = [
        run_episode(
            client,
            mode,
            seed,
            scenario,
            map_id,
            value_policy,
            correction_weight,
            confidence_margin,
            rng,
        )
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


def offline_regret(
    counterfactual_path: Path,
    models: dict[str, dict],
    correction_weight: float,
    confidence_margin: float,
) -> dict:
    data = json.loads(counterfactual_path.read_text(encoding="utf-8"))
    by_state: dict[str, list[dict]] = defaultdict(list)
    for row in data["rows"]:
        by_state[str(row["state_id"])].append(row)
    rng = random.Random(12345)
    results: dict[str, list[dict]] = defaultdict(list)
    for state_id, rows in sorted(by_state.items()):
        first = rows[0]
        obs = {
            "features": first["features"],
            "allowed": first["allowed"],
            "candidates": [
                {
                    "action": name,
                    "allowed": bool(first["candidates"][name]["allowed"]),
                    "score": first["candidates"][name]["score"],
                }
                for name in first["candidate_actions"]
            ],
            "rule_action": first["rule_action"],
            "rule_action_index": int(first["rule_action_index"]),
        }
        best_return = max(float(row["counterfactual_return"]) for row in rows)
        row_by_action = {int(row["action_index"]): row for row in rows}
        modes: list[tuple[str, dict | None]] = [
            ("rule", None),
            ("improved_rule", None),
            ("random", None),
        ]
        for model_name, policy in models.items():
            modes.extend(
                [
                    (f"{model_name}:network_value", policy),
                    (f"{model_name}:rule_plus_learning", policy),
                    (f"{model_name}:rule_plus_fallback", policy),
                ]
            )
        for mode, policy in modes:
            action = select_action(
                mode, obs, policy, correction_weight, confidence_margin, rng
            )
            if action not in row_by_action:
                action = int(obs["rule_action_index"])
            chosen = row_by_action[action]
            regret = best_return - float(chosen["counterfactual_return"])
            results[mode].append(
                {
                    "regret": regret,
                    "chosen_return": float(chosen["counterfactual_return"]),
                    "success": bool(chosen["counterfactual_success"]),
                    "top_match": regret <= 1e-4,
                    "scenario": str(first["scenario"]),
                    "map_id": str(first["map_id"]),
                    "changed_from_rule": action != int(obs["rule_action_index"]),
                }
            )

    def summarize_offline(rows: list[dict]) -> dict:
        count = max(1, len(rows))
        regrets = sorted(float(row["regret"]) for row in rows)
        p90 = (
            regrets[min(len(regrets) - 1, int(round((len(regrets) - 1) * 0.9)))]
            if regrets
            else 0.0
        )
        return {
            "states": len(rows),
            "mean_regret": round(sum(regrets) / count, 4),
            "median_regret": round(regrets[len(regrets) // 2], 4) if regrets else 0.0,
            "p90_regret": round(p90, 4),
            "max_regret": round(max(regrets), 4) if regrets else 0.0,
            "top_choice_accuracy": round(
                sum(1 for row in rows if row["top_match"]) / count, 4
            ),
            "mean_counterfactual_return": round(
                sum(float(row["chosen_return"]) for row in rows) / count, 4
            ),
            "success_rate": round(sum(1 for row in rows if row["success"]) / count, 4),
            "changed_from_rule_rate": round(
                sum(1 for row in rows if row["changed_from_rule"]) / count, 4
            ),
        }

    output = {
        "states": len(by_state),
        "modes": {mode: summarize_offline(rows) for mode, rows in results.items()},
    }
    by_scenario: dict[str, dict] = {}
    scenario_names = sorted(
        {row["scenario"] for rows in results.values() for row in rows}
    )
    for scenario in scenario_names:
        by_scenario[scenario] = {}
        for mode, rows in results.items():
            subset = [row for row in rows if row["scenario"] == scenario]
            if subset:
                by_scenario[scenario][mode] = summarize_offline(subset)
    output["by_scenario"] = by_scenario
    return output


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--seeds", default="60000,60001,60002,60003,60004")
    parser.add_argument(
        "--scenarios",
        default=",".join([*CONTROLLED_SCENARIOS, *NATURAL_SCENARIOS]),
    )
    parser.add_argument("--map-id", default="arena_d")
    parser.add_argument("--model", action="append", default=[], help="name=path.json")
    parser.add_argument("--value-policy", type=Path, default=None)
    parser.add_argument("--correction-weight", type=float, default=5.0)
    parser.add_argument("--confidence-margin", type=float, default=1.0)
    parser.add_argument("--counterfactual-test", type=Path, default=None)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--tag", default="r63a-eval-value")
    args = parser.parse_args()
    seeds = [int(item.strip()) for item in args.seeds.split(",") if item.strip()]
    scenarios = [item.strip() for item in args.scenarios.split(",") if item.strip()]
    models: dict[str, dict] = {}
    for item in args.model:
        name, path = item.split("=", 1)
        models[name] = load_value_policy(Path(path).resolve())
    if args.value_policy is not None:
        models["value"] = load_value_policy(args.value_policy.resolve())
    out = args.out.resolve()
    out.parent.mkdir(parents=True, exist_ok=True)
    port = free_port()
    log_file = out.with_suffix(".server.log").open("w", encoding="utf-8")
    lock = HeavyRunLock(task=args.tag, project=str(ROOT), need_gb=1.5, timeout_s=2400)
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
            "kind": "r63b_behavior_value_eval",
            "scenarios": scenarios,
            "map_id": args.map_id,
            "seeds": seeds,
            "correction_weight": args.correction_weight,
            "confidence_margin": args.confidence_margin,
            "models": {
                name: {"layers": len(policy["layers"])}
                for name, policy in models.items()
            },
            "modes": {},
        }
        for mode in ("rule", "improved_rule", "random"):
            report["modes"][mode] = evaluate_mode(
                client,
                mode,
                scenarios,
                seeds,
                args.map_id,
                None,
                args.correction_weight,
                args.confidence_margin,
            )
            print(
                mode,
                json.dumps(report["modes"][mode], ensure_ascii=False)[:500],
                flush=True,
            )
        for model_name, policy in models.items():
            for suffix in ("network_value", "rule_plus_learning", "rule_plus_fallback"):
                mode = f"{model_name}:{suffix}"
                report["modes"][mode] = evaluate_mode(
                    client,
                    mode,
                    scenarios,
                    seeds,
                    args.map_id,
                    policy,
                    args.correction_weight,
                    args.confidence_margin,
                )
                print(
                    mode,
                    json.dumps(
                        {
                            k: report["modes"][mode][k]
                            for k in (
                                "success_rate",
                                "mean_return",
                                "mean_steps",
                                "bot_death_rate",
                                "enemy_kill_rate",
                                "illegal_action_rate",
                            )
                        }
                    ),
                    flush=True,
                )
        if args.counterfactual_test is not None:
            report["offline_regret"] = offline_regret(
                args.counterfactual_test.resolve(),
                models,
                args.correction_weight,
                args.confidence_margin,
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
