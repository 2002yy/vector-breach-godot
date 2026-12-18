"""R63-C validation-set calibration of the selective fallback mechanism.

Sweeps confidence margins on the validation map (arena_c) and validation
seeds only. Selection prefers higher validation task success, then higher mean
validation task return, then lower intervention rate. The test split is never
read here. Optional validation counterfactual offline metrics are recorded for
transparency.
"""

from __future__ import annotations

import argparse
import json
import random
import socket
import subprocess
import sys
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "authoring"))
sys.path.insert(0, str(ROOT / "tools" / "ai"))

from behavior_env_client import connect_with_retry  # noqa: E402
from behavior_value import (  # noqa: E402
    CONTROLLED_SCENARIOS,
    NATURAL_SCENARIOS,
    choose_for_selector,
    load_value_policy,
)
from eval_sequential_value import run_episode, summarize_rows  # noqa: E402
from heavy_run_lock import HeavyRunLock  # noqa: E402

GODOT_EXE = r"D:\Godot\4.7.1\Godot_v4.7.1-stable_win64_console.exe"


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def evaluate_validation_margin(
    client,
    model_name: str,
    policy: dict,
    margin: float,
    correction_weight: float,
    scenarios: list[str],
    seeds: list[int],
    map_id: str,
    task_mode: str,
) -> dict:
    rng = random.Random(54321)
    mode = f"{model_name}:fallback"
    rows = [
        run_episode(
            client,
            mode,
            seed,
            scenario,
            map_id,
            task_mode,
            policy,
            "rule_plus_fallback",
            "continuous",
            correction_weight,
            margin,
            rng,
        )
        for scenario in scenarios
        for seed in seeds
    ]
    summary = summarize_rows(rows)
    by_scenario: dict[str, dict] = {}
    for scenario in scenarios:
        subset = [row for row in rows if row["scenario"] == scenario]
        if subset:
            by_scenario[scenario] = summarize_rows(subset)
    summary["by_scenario"] = by_scenario
    return summary


def offline_margin_sweep(
    counterfactual_path: Path,
    models: dict[str, dict],
    margins: list[float],
    correction_weight: float,
) -> dict:
    data = json.loads(counterfactual_path.read_text(encoding="utf-8"))
    by_state: dict[str, list[dict]] = defaultdict(list)
    for row in data["rows"]:
        by_state[str(row["state_id"])].append(row)
    keys = [
        key
        for key in ("counterfactual_return_rule", "counterfactual_return_policy")
        if data["rows"] and key in data["rows"][0]
    ]
    output: dict[str, dict] = {}
    for model_name, policy in models.items():
        model_out: dict[str, dict] = {}
        for margin in margins:
            metrics: dict[str, dict] = {}
            for return_key in keys:
                regret_sum = 0.0
                changed = 0
                success = 0
                states = 0
                for rows in by_state.values():
                    if return_key not in rows[0]:
                        continue
                    first = rows[0]
                    obs = {
                        "features": first["features"],
                        "history_features": first.get("history_features", []),
                        "allowed": first["allowed"],
                        "candidates": [
                            {
                                "action": name,
                                "allowed": bool(first["candidates"][name]["allowed"]),
                                "score": float(first["candidates"][name]["score"]),
                            }
                            for name in first["candidate_actions"]
                        ],
                        "rule_action": first["rule_action"],
                        "rule_action_index": int(first["rule_action_index"]),
                    }
                    action = choose_for_selector(
                        obs,
                        policy,
                        "rule_plus_fallback",
                        correction_weight,
                        margin,
                    )
                    row_by_action = {int(row["action_index"]): row for row in rows}
                    if action not in row_by_action:
                        action = int(obs["rule_action_index"])
                    chosen = row_by_action[action]
                    best = max(float(row[return_key]) for row in rows)
                    regret_sum += best - float(chosen[return_key])
                    changed += int(action != int(obs["rule_action_index"]))
                    success_key = (
                        "counterfactual_success_policy"
                        if return_key.endswith("_policy")
                        else "counterfactual_success_rule"
                    )
                    success += int(bool(chosen.get(success_key, False)))
                    states += 1
                metrics[return_key] = {
                    "states": states,
                    "mean_regret": round(regret_sum / max(1, states), 4),
                    "changed_from_rule_rate": round(changed / max(1, states), 4),
                    "success_rate": round(success / max(1, states), 4),
                }
            model_out[f"{margin:g}"] = metrics
        output[model_name] = model_out
    return output


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", action="append", default=[], help="name=path.json")
    parser.add_argument(
        "--scenarios",
        default=",".join(
            [
                scenario
                for scenario in [*CONTROLLED_SCENARIOS, *NATURAL_SCENARIOS]
                if scenario != "intel_change"
            ]
        ),
    )
    parser.add_argument("--map-id", default="arena_c")
    parser.add_argument("--seeds", default="51000,51001,51002")
    parser.add_argument("--margins", default="0.0,0.5,1.0,2.0,3.0")
    parser.add_argument("--correction-weight", type=float, default=5.0)
    parser.add_argument("--task-mode", default="scenario")
    parser.add_argument("--counterfactual-val", type=Path, default=None)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--tag", default="r63c-calibrate-fallback")
    args = parser.parse_args()
    scenarios = [item.strip() for item in args.scenarios.split(",") if item.strip()]
    seeds = [int(item.strip()) for item in args.seeds.split(",") if item.strip()]
    margins = [float(item.strip()) for item in args.margins.split(",") if item.strip()]
    models: dict[str, dict] = {}
    for item in args.model:
        name, path = item.split("=", 1)
        models[name] = load_value_policy(Path(path).resolve())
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
        rng = random.Random(12345)
        rule_rows = [
            run_episode(
                client,
                "rule",
                seed,
                scenario,
                args.map_id,
                args.task_mode,
                None,
                "rule",
                "continuous",
                args.correction_weight,
                0.0,
                rng,
            )
            for scenario in scenarios
            for seed in seeds
        ]
        rule_summary = summarize_rows(rule_rows)
        report = {
            "schema": 1,
            "kind": "r63c_validation_fallback_calibration",
            "map_id": args.map_id,
            "seeds": seeds,
            "scenarios": scenarios,
            "task_mode": args.task_mode,
            "correction_weight": args.correction_weight,
            "margins": margins,
            "rule_validation": rule_summary,
            "models": {},
        }
        for model_name, policy in models.items():
            margin_results: dict[str, dict] = {}
            best_key: tuple[float, float, float] | None = None
            best_margin = margins[0]
            for margin in margins:
                summary = evaluate_validation_margin(
                    client,
                    model_name,
                    policy,
                    margin,
                    args.correction_weight,
                    scenarios,
                    seeds,
                    args.map_id,
                    args.task_mode,
                )
                margin_results[f"{margin:g}"] = summary
                score = (
                    float(summary["success_rate"]),
                    float(summary["mean_return"]),
                    -float(summary["differed_from_rule_rate"]),
                )
                if best_key is None or score > best_key:
                    best_key = score
                    best_margin = margin
                print(
                    model_name,
                    "margin",
                    margin,
                    "success",
                    summary["success_rate"],
                    "return",
                    summary["mean_return"],
                    "differed",
                    summary["differed_from_rule_rate"],
                    flush=True,
                )
            report["models"][model_name] = {
                "confidence_margin": best_margin,
                "correction_weight": args.correction_weight,
                "selection_metric": "validation_online success_rate > mean_return > lower intervention",
                "validation_online": margin_results,
            }
        if args.counterfactual_val is not None:
            report["validation_offline_sweep"] = offline_margin_sweep(
                args.counterfactual_val.resolve(),
                models,
                margins,
                args.correction_weight,
            )
        out.write_text(
            json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8"
        )
        client.close()
        print("CALIBRATION_WRITTEN", out, flush=True)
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
