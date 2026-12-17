"""Aggregate R63-C multi-model evaluation, offline regret and worst-scenario deltas."""

from __future__ import annotations

import argparse
import json
from collections import defaultdict
from pathlib import Path

AVERAGED_FIELDS = [
    "success_rate",
    "objective_success_rate",
    "mean_return",
    "mean_steps",
    "bot_death_rate",
    "enemy_kill_rate",
    "illegal_action_rate",
    "hold_rate",
    "mean_longest_hold_run",
    "mean_longest_action_run",
    "mean_action_run",
    "mean_interventions",
    "differed_from_rule_rate",
    "mean_max_steps_since_progress",
    "mean_intel_freshness",
    "mean_task_progress",
]


def model_group(model_name: str, metadata: dict) -> str:
    feature_set = str(metadata.get("feature_set", ""))
    target_key = str(metadata.get("target_key", ""))
    if (
        feature_set == "sequential"
        or target_key.endswith("_policy")
        or "seq" in model_name
    ):
        return "sequential_history"
    if "r63b" in model_name or feature_set == "base" or target_key.endswith("_rule"):
        return "single_step"
    return "other"


def delta_summary(mode: dict, baseline: dict, scenarios: list[str]) -> dict:
    rows = {}
    worst_success = None
    worst_return = None
    for scenario in scenarios:
        if scenario not in mode.get("by_scenario", {}) or scenario not in baseline.get(
            "by_scenario", {}
        ):
            continue
        m = mode["by_scenario"][scenario]
        b = baseline["by_scenario"][scenario]
        d_success = round(float(m["success_rate"]) - float(b["success_rate"]), 4)
        d_objective = round(
            float(m["objective_success_rate"]) - float(b["objective_success_rate"]), 4
        )
        d_return = round(float(m["mean_return"]) - float(b["mean_return"]), 4)
        rows[scenario] = {
            "delta_success": d_success,
            "delta_objective_success": d_objective,
            "delta_return": d_return,
            "mode_success": m["success_rate"],
            "rule_success": b["success_rate"],
            "mode_return": m["mean_return"],
            "rule_return": b["mean_return"],
        }
        if worst_success is None or d_success < worst_success["delta_success"]:
            worst_success = {"scenario": scenario, "delta_success": d_success}
        if worst_return is None or d_return < worst_return["delta_return"]:
            worst_return = {"scenario": scenario, "delta_return": d_return}
    return {
        "by_scenario": rows,
        "worst_scenario_success": worst_success,
        "worst_scenario_return": worst_return,
    }


def mean(values: list[float]) -> float:
    return round(sum(values) / max(1, len(values)), 4)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--eval", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    data = json.loads(args.eval.read_text(encoding="utf-8"))
    scenarios = list(data.get("scenarios", []))
    modes = data["modes"]
    baseline_names = ["rule", "improved_rule", "random"]
    baselines = {
        name: {
            key: modes[name].get(key)
            for key in AVERAGED_FIELDS
            if modes[name].get(key) is not None
        }
        for name in baseline_names
        if name in modes
    }
    models = data.get("models", {})
    model_rows: dict[str, dict] = {}
    group_accumulator: dict[str, dict[str, dict[str, list]]] = defaultdict(
        lambda: defaultdict(lambda: defaultdict(list))
    )
    for model_name, model_info in models.items():
        metadata = model_info.get("metadata", {})
        group = model_group(model_name, metadata)
        prefix = f"{model_name}:"
        model_modes = {
            mode[len(prefix) :]: mode_summary
            for mode, mode_summary in modes.items()
            if mode.startswith(prefix)
        }
        model_rows[model_name] = {
            "group": group,
            "input_dim": model_info.get("input_dim"),
            "metadata": metadata,
            "modes": {},
        }
        for suffix, mode_summary in model_modes.items():
            compact = {
                key: mode_summary.get(key)
                for key in AVERAGED_FIELDS
                if mode_summary.get(key) is not None
            }
            compact["correction_weight"] = mode_summary.get("correction_weight")
            compact["confidence_margin"] = mode_summary.get("confidence_margin")
            compact["delta_vs_rule"] = delta_summary(
                mode_summary, modes["rule"], scenarios
            )
            model_rows[model_name]["modes"][suffix] = compact
            for key, value in compact.items():
                if isinstance(value, (int, float)):
                    group_accumulator[group][suffix][key].append(float(value))
    group_summaries: dict[str, dict] = {}
    for group, suffix_map in group_accumulator.items():
        group_summaries[group] = {}
        for suffix, field_values in suffix_map.items():
            group_summaries[group][suffix] = {
                key: mean(values) for key, values in field_values.items()
            }
    offline_summary: dict[str, dict] = {}
    for return_key, offline in data.get("offline_regret", {}).items():
        offline_summary[return_key] = {
            "states": offline.get("states"),
            "return_key": offline.get("return_key"),
            "baseline_modes": {
                name: offline.get("modes", {}).get(name)
                for name in baseline_names
                if name in offline.get("modes", {})
            },
            "groups": {},
        }
        by_mode = offline.get("modes", {})
        group_values: dict[str, dict[str, dict[str, list[float]]]] = defaultdict(
            lambda: defaultdict(lambda: defaultdict(list))
        )
        for model_name, model_info in models.items():
            group = model_group(model_name, model_info.get("metadata", {}))
            for suffix in ("network_value", "rule_plus_learning", "fallback"):
                mode_name = f"{model_name}:{suffix}"
                if mode_name in by_mode:
                    entry = by_mode[mode_name]
                    for key in (
                        "mean_regret",
                        "median_regret",
                        "p90_regret",
                        "top_choice_accuracy",
                        "mean_counterfactual_return",
                        "success_rate",
                        "changed_from_rule_rate",
                    ):
                        if key in entry:
                            group_values[group][suffix][key].append(float(entry[key]))
        for group, suffix_map in group_values.items():
            offline_summary[return_key]["groups"][group] = {
                suffix: {key: mean(values) for key, values in metric_map.items()}
                for suffix, metric_map in suffix_map.items()
            }
    report = {
        "schema": 1,
        "kind": "r63c_summary",
        "scenarios": scenarios,
        "map_id": data.get("map_id"),
        "task_mode": data.get("task_mode"),
        "seeds": data.get("seeds"),
        "baselines": baselines,
        "group_summaries": group_summaries,
        "models": model_rows,
        "offline_regret_summary": offline_summary,
    }
    out = args.out.resolve()
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    print("R63C_SUMMARY_WRITTEN", out)
    print(
        json.dumps(
            {
                "baselines": baselines,
                "group_summaries": group_summaries,
            },
            ensure_ascii=False,
            indent=2,
        )
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
