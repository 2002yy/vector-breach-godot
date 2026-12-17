"""Summarize R63-B value-learning evaluation across seeds/models and scenarios.

Reads eval_behavior_value.py output JSON (with multiple model entries) and
emits aggregate metrics per suffix (network_value / rule_plus_learning /
rule_plus_fallback), worst-scenario regression vs rule, and offline regret.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path


def average(values: list[float]) -> float:
    return sum(values) / max(1, len(values))


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--eval", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    report = json.loads(args.eval.read_text(encoding="utf-8"))
    modes = report["modes"]
    rule = modes["rule"]
    scenarios = sorted(rule["by_scenario"].keys())
    suffixes = ["network_value", "rule_plus_learning", "rule_plus_fallback"]
    model_names = sorted({mode.split(":", 1)[0] for mode in modes if ":" in mode})
    summary: dict = {
        "kind": "r63b_eval_summary",
        "map_id": report.get("map_id"),
        "seeds": report.get("seeds"),
        "scenarios": report.get("scenarios"),
        "baselines": {
            name: {
                key: modes[name][key]
                for key in (
                    "episodes",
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
            for name in ("rule", "improved_rule", "random")
        },
        "models": {},
        "aggregate_by_suffix": {},
    }
    for name in model_names:
        summary["models"][name] = {}
        for suffix in suffixes:
            mode = f"{name}:{suffix}"
            if mode not in modes:
                continue
            data = modes[mode]
            worst_success = 0.0
            worst_return = 0.0
            per_scenario = {}
            for scenario in scenarios:
                if scenario not in data["by_scenario"]:
                    continue
                row = data["by_scenario"][scenario]
                base = rule["by_scenario"][scenario]
                d_success = float(row["success_rate"]) - float(base["success_rate"])
                d_return = float(row["mean_return"]) - float(base["mean_return"])
                worst_success = min(worst_success, d_success)
                worst_return = min(worst_return, d_return)
                per_scenario[scenario] = {
                    "success_rate": row["success_rate"],
                    "mean_return": row["mean_return"],
                    "bot_death_rate": row["bot_death_rate"],
                    "enemy_kill_rate": row["enemy_kill_rate"],
                    "delta_success_vs_rule": round(d_success, 4),
                    "delta_return_vs_rule": round(d_return, 4),
                }
            summary["models"][name][suffix] = {
                "episodes": data["episodes"],
                "success_rate": data["success_rate"],
                "mean_return": data["mean_return"],
                "mean_steps": data["mean_steps"],
                "mean_progress": data["mean_progress"],
                "bot_death_rate": data["bot_death_rate"],
                "enemy_kill_rate": data["enemy_kill_rate"],
                "illegal_action_rate": data["illegal_action_rate"],
                "action_distribution": data["action_distribution"],
                "worst_scenario_delta_success": round(worst_success, 4),
                "worst_scenario_delta_return": round(worst_return, 4),
                "by_scenario": per_scenario,
            }
    for suffix in suffixes:
        rows = [
            summary["models"][name][suffix]
            for name in model_names
            if suffix in summary["models"].get(name, {})
        ]
        if not rows:
            continue
        summary["aggregate_by_suffix"][suffix] = {
            "models": len(rows),
            "success_rate": round(average([r["success_rate"] for r in rows]), 4),
            "mean_return": round(average([r["mean_return"] for r in rows]), 4),
            "mean_steps": round(average([r["mean_steps"] for r in rows]), 2),
            "mean_progress": round(average([r["mean_progress"] for r in rows]), 4),
            "bot_death_rate": round(average([r["bot_death_rate"] for r in rows]), 4),
            "enemy_kill_rate": round(average([r["enemy_kill_rate"] for r in rows]), 4),
            "illegal_action_rate": round(
                average([r["illegal_action_rate"] for r in rows]), 4
            ),
            "worst_model_scenario_delta_success": round(
                min(r["worst_scenario_delta_success"] for r in rows), 4
            ),
            "worst_model_scenario_delta_return": round(
                min(r["worst_scenario_delta_return"] for r in rows), 4
            ),
            "per_scenario": {
                scenario: {
                    "success_rate": round(
                        average(
                            [
                                r["by_scenario"][scenario]["success_rate"]
                                for r in rows
                                if scenario in r["by_scenario"]
                            ]
                        ),
                        4,
                    ),
                    "mean_return": round(
                        average(
                            [
                                r["by_scenario"][scenario]["mean_return"]
                                for r in rows
                                if scenario in r["by_scenario"]
                            ]
                        ),
                        4,
                    ),
                    "delta_success_vs_rule": round(
                        average(
                            [
                                r["by_scenario"][scenario]["delta_success_vs_rule"]
                                for r in rows
                                if scenario in r["by_scenario"]
                            ]
                        ),
                        4,
                    ),
                    "delta_return_vs_rule": round(
                        average(
                            [
                                r["by_scenario"][scenario]["delta_return_vs_rule"]
                                for r in rows
                                if scenario in r["by_scenario"]
                            ]
                        ),
                        4,
                    ),
                }
                for scenario in scenarios
            },
        }
    if "offline_regret" in report:
        offline = report["offline_regret"]
        summary["offline_regret"] = {
            "states": offline["states"],
            "modes": offline["modes"],
        }
        offline_suffix: dict[str, dict] = {}
        for suffix in suffixes:
            rows = [
                offline["modes"][f"{name}:{suffix}"]
                for name in model_names
                if f"{name}:{suffix}" in offline["modes"]
            ]
            if rows:
                offline_suffix[suffix] = {
                    "models": len(rows),
                    "mean_regret": round(average([r["mean_regret"] for r in rows]), 4),
                    "median_regret": round(
                        average([r["median_regret"] for r in rows]), 4
                    ),
                    "p90_regret": round(average([r["p90_regret"] for r in rows]), 4),
                    "top_choice_accuracy": round(
                        average([r["top_choice_accuracy"] for r in rows]), 4
                    ),
                    "success_rate": round(
                        average([r["success_rate"] for r in rows]), 4
                    ),
                    "changed_from_rule_rate": round(
                        average([r["changed_from_rule_rate"] for r in rows]), 4
                    ),
                }
        summary["offline_regret"]["aggregate_by_suffix"] = offline_suffix
    args.out.write_text(
        json.dumps(summary, ensure_ascii=False, indent=2), encoding="utf-8"
    )
    print("R63B_SUMMARY_WRITTEN", args.out, flush=True)
    print(
        json.dumps(
            {
                "baselines": {
                    k: {
                        "success_rate": v["success_rate"],
                        "mean_return": v["mean_return"],
                        "bot_death_rate": v["bot_death_rate"],
                        "enemy_kill_rate": v["enemy_kill_rate"],
                    }
                    for k, v in summary["baselines"].items()
                },
                "aggregate_by_suffix": {
                    k: {
                        key: v[key]
                        for key in (
                            "success_rate",
                            "mean_return",
                            "mean_steps",
                            "bot_death_rate",
                            "enemy_kill_rate",
                            "worst_model_scenario_delta_success",
                            "worst_model_scenario_delta_return",
                        )
                    }
                    for k, v in summary["aggregate_by_suffix"].items()
                },
                "offline": summary.get("offline_regret", {}).get(
                    "aggregate_by_suffix", {}
                ),
            },
            ensure_ascii=False,
            indent=2,
        ),
        flush=True,
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
