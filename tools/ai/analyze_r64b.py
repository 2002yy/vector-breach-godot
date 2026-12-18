"""Aggregate R64-B observation-mode A/B probe_ai_perf reports.

Reads kind == "ai_perf" JSON reports from an evidence directory, groups them
by observation_mode (and map/seed/config), and writes summary.json plus a
concise text table covering task completion, frame time and view continuity.
"""

from __future__ import annotations

import argparse
import json
import statistics
from collections import defaultdict
from pathlib import Path

VIEW_KEYS = (
    "mean_abs_turn_rate",
    "max_abs_turn_rate",
    "fixation_fraction",
    "mean_fixation_seconds",
    "longest_fixation_seconds",
    "direction_reversals_per_second",
)


def _mean(values: list[float]) -> float:
    return round(statistics.fmean(values), 3) if values else 0.0


def _load_reports(evidence: Path) -> list[dict]:
    reports = []
    for path in sorted(evidence.glob("*.json")):
        if path.name.endswith("-run.json") or path.name == "summary.json":
            continue
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except (json.JSONDecodeError, OSError):
            continue
        if isinstance(data, dict) and data.get("kind") == "ai_perf":
            data["_file"] = path.name
            reports.append(data)
    return reports


def _round_row(report: dict, round_data: dict) -> dict:
    combat = round_data.get("combat", {}) or {}
    frame = round_data.get("frame_stats", {}) or {}
    view = round_data.get("view_continuity", {}) or {}
    bots = round_data.get("bots", []) or []
    failures: dict[str, int] = defaultdict(int)
    for bot in bots:
        for key, count in (bot.get("execution_failures", {}) or {}).items():
            if key != "plan_stale":
                failures[key] += int(count or 0)
    mode_fraction = view.get("mode_fraction", {}) or {}
    target_fraction = view.get("target_fraction", {}) or {}
    styles = sorted(
        {str(bot.get("profile", {}).get("observation_style", "")) for bot in bots}
    )
    return {
        "level": str(report.get("level", "")),
        "observation_mode": str(report.get("observation_mode", "off")),
        "seed": int(report.get("seed", 0) or 0),
        "difficulty": str(report.get("difficulty", "normal")),
        "personality_mode": str(report.get("personality_mode", "off")),
        "t_on": bool(report.get("t_on")),
        "ct_on": bool(report.get("ct_on")),
        "decision_on": bool(report.get("decision_on")),
        "serial": round_data.get("serial"),
        "winner": str(round_data.get("winner", "")),
        "reason": str(round_data.get("reason", "")),
        "planted": bool(round_data.get("planted", False)),
        "shots": int(combat.get("shots", 0) or 0),
        "hits": int(combat.get("hits", 0) or 0),
        "damage": int(combat.get("damage", 0) or 0),
        "kills": int(combat.get("kills", 0) or 0),
        "execution_failures": sum(failures.values()),
        "frame_mean_ms": float(frame.get("mean_ms", 0.0) or 0.0),
        "frame_p95_ms": float(frame.get("p95_ms", 0.0) or 0.0),
        "frame_p99_ms": float(frame.get("p99_ms", 0.0) or 0.0),
        "view_samples": int(view.get("samples", 0) or 0),
        "view": {key: float(view.get(key, 0.0) or 0.0) for key in VIEW_KEYS},
        "view_mode_fraction": mode_fraction,
        "view_target_fraction": target_fraction,
        "profile_styles": styles,
        "file": report.get("_file", ""),
    }


def _summarize(rows: list[dict]) -> dict:
    reasons: dict[str, int] = defaultdict(int)
    for row in rows:
        reasons[row["reason"]] += 1
    mode_fraction: dict[str, list[float]] = defaultdict(list)
    target_fraction: dict[str, list[float]] = defaultdict(list)
    for row in rows:
        for key, value in row["view_mode_fraction"].items():
            mode_fraction[key].append(float(value))
        for key, value in row["view_target_fraction"].items():
            target_fraction[key].append(float(value))
    return {
        "rounds": len(rows),
        "planted_rate": round(sum(1 for r in rows if r["planted"]) / len(rows), 3)
        if rows
        else 0.0,
        "winners": {
            team: sum(1 for r in rows if r["winner"] == team) for team in ("T", "CT")
        },
        "reasons": dict(reasons),
        "shots": sum(r["shots"] for r in rows),
        "hits": sum(r["hits"] for r in rows),
        "damage": sum(r["damage"] for r in rows),
        "kills": sum(r["kills"] for r in rows),
        "execution_failures": sum(r["execution_failures"] for r in rows),
        "frame_mean_ms": _mean([r["frame_mean_ms"] for r in rows]),
        "frame_p95_ms": _mean([r["frame_p95_ms"] for r in rows]),
        "frame_p99_ms": _mean([r["frame_p99_ms"] for r in rows]),
        "view": {key: _mean([r["view"][key] for r in rows]) for key in VIEW_KEYS},
        "view_mode_fraction": {
            key: _mean(values) for key, values in sorted(mode_fraction.items())
        },
        "view_target_fraction": {
            key: _mean(values) for key, values in sorted(target_fraction.items())
        },
        "profile_styles": sorted({s for r in rows for s in r["profile_styles"]}),
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--evidence", type=Path, required=True)
    args = parser.parse_args()
    evidence = args.evidence.resolve()
    reports = _load_reports(evidence)
    if not reports:
        print("no ai_perf reports found")
        return 1
    rows = []
    for report in reports:
        for round_data in report.get("rounds", []) or []:
            rows.append(_round_row(report, round_data))
    by_mode = {}
    for mode in sorted({r["observation_mode"] for r in rows}):
        subset = [r for r in rows if r["observation_mode"] == mode]
        by_arm = {}
        for arm_key in sorted(
            {
                (r["level"], r["t_on"], r["ct_on"], r["decision_on"], r["seed"])
                for r in subset
            }
        ):
            arm_rows = [
                r
                for r in subset
                if (r["level"], r["t_on"], r["ct_on"], r["decision_on"], r["seed"])
                == arm_key
            ]
            by_arm[str(arm_key)] = _summarize(arm_rows)
        by_mode[mode] = {
            "overall": _summarize(subset),
            "by_map": {
                level: _summarize([r for r in subset if r["level"] == level])
                for level in sorted({r["level"] for r in subset})
            },
            "cells": by_arm,
        }
    summary = {
        "reports": len(reports),
        "rounds": len(rows),
        "by_observation_mode": by_mode,
        "rows": rows,
    }
    (evidence / "summary.json").write_text(
        json.dumps(summary, ensure_ascii=False, indent=2), encoding="utf-8"
    )
    for mode, data in by_mode.items():
        overall = data["overall"]
        print(
            mode,
            json.dumps(
                {
                    "rounds": overall["rounds"],
                    "planted_rate": overall["planted_rate"],
                    "winners": overall["winners"],
                    "reasons": overall["reasons"],
                    "frame_mean_ms": overall["frame_mean_ms"],
                    "frame_p95_ms": overall["frame_p95_ms"],
                    "frame_p99_ms": overall["frame_p99_ms"],
                    "execution_failures": overall["execution_failures"],
                    "view": overall["view"],
                    "view_mode_fraction": overall["view_mode_fraction"],
                    "profile_styles": overall["profile_styles"],
                },
                ensure_ascii=False,
            ),
        )
        for level, map_data in data["by_map"].items():
            print(
                " ",
                level,
                json.dumps(
                    {
                        "rounds": map_data["rounds"],
                        "planted_rate": map_data["planted_rate"],
                        "winners": map_data["winners"],
                        "reasons": map_data["reasons"],
                        "frame_p95_ms": map_data["frame_p95_ms"],
                        "execution_failures": map_data["execution_failures"],
                        "view": map_data["view"],
                    },
                    ensure_ascii=False,
                ),
            )
    print("R64B_SUMMARY_WRITTEN", evidence / "summary.json")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
