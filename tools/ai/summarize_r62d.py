"""Summarize R62-D RL experiment summaries into compact tables/JSON.

Usage: python tools/ai/summarize_r62d.py <dir-or-json> [...] --out report.json
Pure stdlib; no GPU/model run. Reads only saved evidence summaries.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path
from typing import Any


def collect(paths: list[Path]) -> list[dict]:
    files: list[Path] = []
    for path in paths:
        if path.is_dir():
            files.extend(sorted(path.glob("summary_*.json")))
        elif path.is_file():
            files.append(path)
    summaries: list[dict] = []
    for file in files:
        try:
            data = json.loads(file.read_text(encoding="utf-8"))
        except Exception as exc:  # pragma: no cover - diagnostic path
            summaries.append({"file": str(file), "error": str(exc)})
            continue
        data["_file"] = str(file)
        summaries.append(data)
    return summaries


def metric_row(summary: dict[str, Any]) -> dict:
    levels = summary.get("levels", [])
    validation = summary.get("final_validation_greedy", {})
    test = summary.get("final_test_greedy", {})
    test_stochastic = summary.get("final_test_stochastic", {})
    checkpoints = {}
    for threshold, checkpoint in (summary.get("checkpoints") or {}).items():
        validation_ckpt = checkpoint.get("validation_greedy", {})
        checkpoints[threshold] = {
            "env_steps": checkpoint.get("env_steps"),
            "aggregate": validation_ckpt.get("aggregate", {}),
            "per_level": {
                level: {
                    "success_rate": validation_ckpt.get(level, {}).get("success_rate"),
                    "mean_return": validation_ckpt.get(level, {}).get("mean_return"),
                    "blocked_step_rate": validation_ckpt.get(level, {}).get(
                        "blocked_step_rate"
                    ),
                    "mean_steps": validation_ckpt.get(level, {}).get("mean_steps"),
                    "mean_path_efficiency_failed_zero": validation_ckpt.get(
                        level, {}
                    ).get("mean_path_efficiency_failed_zero"),
                }
                for level in validation_ckpt
                if level != "aggregate"
            },
        }
    training = summary.get("training", {})
    return {
        "tag": summary.get("tag"),
        "init_mode": summary.get("init_mode"),
        "seed": summary.get("seed"),
        "run_index": summary.get("run_index"),
        "env_count": summary.get("env_count"),
        "model": summary.get("model"),
        "model_params_total": summary.get("model_params_total"),
        "policy_hidden": (summary.get("hyperparameters") or {}).get("policy_hidden"),
        "levels": levels,
        "level_mix": summary.get("level_mix"),
        "steps_requested": summary.get("steps_requested"),
        "training": {
            "env_steps": training.get("env_steps"),
            "wall_seconds": training.get("wall_seconds"),
            "env_steps_per_real_second": training.get("env_steps_per_real_second"),
            "train_success_rate": training.get("train_success_rate"),
            "train_blocked_step_rate": training.get("train_blocked_step_rate"),
            "updates": training.get("updates"),
            "timing": training.get("timing"),
        },
        "normalization": {
            "source": (summary.get("normalization") or {}).get("source"),
            "calibration_steps": (summary.get("normalization") or {}).get(
                "calibration_steps"
            ),
        },
        "warmstart": {
            key: (summary.get("warmstart") or {}).get(key)
            for key in (
                "demo_steps",
                "demo_episodes",
                "train_accuracy",
                "policy_entropy_on_demos",
                "label_unique_count",
                "label_entropy",
                "label_stay_count",
                "label_action_vs_rule_mismatches",
                "final_train_ce_loss",
                "collect_and_train_wall_s",
            )
        }
        if summary.get("warmstart")
        else None,
        "baselines_validation": {
            name: {
                "aggregate": (data or {}).get("aggregate", {}),
                "per_level_success": {
                    level: (data or {}).get(level, {}).get("success_rate")
                    for level in levels
                },
            }
            for name, data in (summary.get("baselines_validation") or {}).items()
        },
        "checkpoints": checkpoints,
        "final_validation": {
            "aggregate": validation.get("aggregate", {}),
            "per_level_success": {
                level: validation.get(level, {}).get("success_rate") for level in levels
            },
        },
        "final_test_greedy": {
            "aggregate": test.get("aggregate", {}),
            "per_level": {level: test.get(level, {}) for level in levels},
        },
        "final_test_stochastic": {
            "aggregate": test_stochastic.get("aggregate", {}),
            "per_level_success": {
                level: test_stochastic.get(level, {}).get("success_rate")
                for level in levels
            },
        },
        "policy_weights": summary.get("policy_weights"),
        "error": summary.get("error"),
    }


def print_table(rows: list[dict]) -> None:
    for row in rows:
        if row.get("error"):
            print("ERROR", row.get("tag") or row.get("_file"), row["error"])
            continue
        print(
            "==",
            row["tag"],
            row["init_mode"],
            "seed",
            row["seed"],
            "envs",
            row["env_count"],
            "levels",
            ",".join(row["levels"] or []),
            "steps",
            row["training"]["env_steps"],
            "wall",
            row["training"]["wall_seconds"],
            "steps/s",
            row["training"]["env_steps_per_real_second"],
        )
        print(
            "   baseline_validation",
            {
                name: data["aggregate"].get("success_rate")
                for name, data in row["baselines_validation"].items()
            },
        )
        if row["warmstart"]:
            print("   warmstart", row["warmstart"])
        for threshold, checkpoint in row["checkpoints"].items():
            print(
                "   ckpt",
                threshold,
                "at",
                checkpoint["env_steps"],
                "agg_success",
                checkpoint["aggregate"].get("success_rate"),
                "per_level",
                {
                    level: item["success_rate"]
                    for level, item in checkpoint["per_level"].items()
                },
            )
        print(
            "   final_val",
            row["final_validation"]["aggregate"].get("success_rate"),
            row["final_validation"]["per_level_success"],
            "final_test_greedy",
            row["final_test_greedy"]["aggregate"].get("success_rate"),
            {
                level: data.get("success_rate")
                for level, data in row["final_test_greedy"]["per_level"].items()
            },
            "final_test_stochastic",
            row["final_test_stochastic"]["aggregate"].get("success_rate"),
        )


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("paths", nargs="+", type=Path)
    parser.add_argument("--out", type=Path, default=None)
    args = parser.parse_args()
    summaries = collect(args.paths)
    rows = [metric_row(summary) for summary in summaries]
    print_table(rows)
    if args.out is not None:
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(
            json.dumps(rows, ensure_ascii=False, indent=2), encoding="utf-8"
        )
        print("WROTE", args.out)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
