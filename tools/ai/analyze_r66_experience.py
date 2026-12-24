"""Aggregate R66 difficulty/personality/experience full-match diagnostics.

Reads ``ai_perf`` JSON reports (from probe_ai_perf.gd), groups them by the
complete configuration (team switches, decision, difficulty, personality,
observation and avoidance mode), and summarizes pacing, combat, task
completion, team diagnostics and per-personality participation.  Writes
``summary.json`` plus a compact terminal table.
"""

from __future__ import annotations

import argparse
import json
import statistics
from collections import defaultdict
from pathlib import Path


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


def _rate(numerator: float, denominator: float) -> float:
    return round(numerator / denominator, 3) if denominator else 0.0


def _mean(values: list[float]) -> float:
    return round(statistics.fmean(values), 3) if values else 0.0


def _config_key(report: dict) -> tuple:
    preference = ",".join(
        str(item).strip().lower()
        for item in (report.get("weapon_preference", []) or [])
        if str(item).strip()
    )
    return (
        bool(report.get("t_on")),
        bool(report.get("ct_on")),
        bool(report.get("decision_on")),
        str(report.get("difficulty", "normal")),
        str(report.get("personality_mode", "off")),
        str(report.get("personality", "")),
        str(report.get("observation_mode", "off")),
        str(report.get("local_avoidance_mode", "improved")),
        preference,
    )


def _config_label(key: tuple) -> str:
    (
        t_on,
        ct_on,
        decision_on,
        difficulty,
        personality_mode,
        personality,
        observation,
        avoidance,
        weapon_preference,
    ) = key
    team_label = ("T" if t_on else "-") + ("CT" if ct_on else "-")
    return (
        f"team={team_label}"
        f"|decision={'on' if decision_on else 'off'}"
        f"|difficulty={difficulty}"
        f"|personality={personality_mode or 'off'}:{personality or '-'}"
        f"|obs={observation or 'off'}"
        f"|avoid={avoidance}"
        f"|weapon={weapon_preference or '-'}"
    )


def _round_row(report: dict, round_data: dict) -> dict:
    config = _config_key(report)
    combat = round_data.get("combat", {}) or {}
    frame_stats = round_data.get("frame_stats", {}) or {}
    view = round_data.get("view_continuity", {}) or {}
    diag = round_data.get("team_diagnostics", {}) or {}
    transition = diag.get("plant_transition", {}) or {}
    bots = round_data.get("bots", []) or []
    failures = 0
    for bot in bots:
        for key, count in (bot.get("execution_failures", {}) or {}).items():
            if key != "plan_stale":
                failures += int(count or 0)
    frames = float(frame_stats.get("frames", 0.0) or 0.0)
    shots = int(combat.get("shots", 0) or 0)
    hits = int(combat.get("hits", 0) or 0)
    hitting_shots = int(combat.get("hitting_shots", 0) or 0)
    planted = bool(round_data.get("planted", False)) or bool(
        transition.get("planted", False)
    )
    profiles: dict[str, dict] = {}
    for bot in bots:
        profile = bot.get("profile", {}) or {}
        personality = str(profile.get("personality", "neutral") or "neutral")
        entry = profiles.setdefault(
            personality,
            {
                "bots": 0,
                "alive_bots": 0,
                "shots": 0,
                "hits": 0,
                "damage": 0,
                "kills": 0,
                "headshots": 0,
            },
        )
        entry["bots"] += 1
        if bool(bot.get("alive", True)):
            entry["alive_bots"] += 1
        bot_combat = bot.get("combat", {}) or {}
        entry["shots"] += int(bot_combat.get("shots", bot.get("shots", 0)) or 0)
        entry["hits"] += int(bot_combat.get("hits", 0) or 0)
        entry["damage"] += int(bot_combat.get("damage", 0) or 0)
        entry["kills"] += int(bot_combat.get("kills", 0) or 0)
        entry["headshots"] += int(bot_combat.get("headshots", 0) or 0)
    return {
        "level": str(report.get("level", "")),
        "seed": int(report.get("seed", 0) or 0),
        "config_key": list(config),
        "t_on": config[0],
        "ct_on": config[1],
        "decision_on": config[2],
        "difficulty": config[3],
        "personality_mode": config[4],
        "personality": config[5],
        "observation_mode": config[6],
        "local_avoidance_mode": config[7],
        "weapon_preference": config[8],
        "team_diagnostics_available": bool(diag.get("samples", 0)),
        "winner": str(round_data.get("winner", "")),
        "reason": str(round_data.get("reason", "")),
        "planted": planted,
        "bomb_site": str(round_data.get("bomb_site", "")),
        "duration_seconds": round(frames / 60.0, 2),
        "frame_p95_ms": float(frame_stats.get("p95_ms", 0.0) or 0.0),
        "frame_p99_ms": float(frame_stats.get("p99_ms", 0.0) or 0.0),
        "shots": shots,
        "hits": hits,
        "hitting_shots": hitting_shots,
        "accuracy": _rate(hits, shots),
        "hitting_shot_rate": _rate(hitting_shots, shots),
        "damage": int(combat.get("damage", 0) or 0),
        "kills": int(combat.get("kills", 0) or 0),
        "headshots": int(combat.get("headshots", 0) or 0),
        "execution_failures": failures,
        "view": {
            "samples": int(view.get("samples", 0) or 0),
            "mean_abs_turn_rate": float(view.get("mean_abs_turn_rate", 0.0) or 0.0),
            "max_abs_turn_rate": float(view.get("max_abs_turn_rate", 0.0) or 0.0),
            "fixation_fraction": float(view.get("fixation_fraction", 0.0) or 0.0),
            "direction_reversals_per_second": float(
                view.get("direction_reversals_per_second", 0.0) or 0.0
            ),
        },
        "team": {
            "conflict_samples": int(diag.get("order_conflict_samples", 0) or 0),
            "active_samples": int(diag.get("order_active_samples", 0) or 0),
            "support_fight_samples": int(diag.get("support_fight_samples", 0) or 0),
            "carrier_conflict_samples": int(
                diag.get("carrier_conflict_samples", 0) or 0
            ),
        },
        "by_profile": profiles,
    }


def _aggregate(rows: list[dict]) -> dict:
    if not rows:
        return {}
    planted_rows = [r for r in rows if r["planted"]]
    durations = [r["duration_seconds"] for r in rows if r["duration_seconds"] > 0]
    profiles: dict[str, dict] = defaultdict(
        lambda: {
            "bots": 0,
            "alive_bots": 0,
            "shots": 0,
            "hits": 0,
            "damage": 0,
            "kills": 0,
            "headshots": 0,
        }
    )
    for row in rows:
        for key, value in row["by_profile"].items():
            for field in (
                "bots",
                "alive_bots",
                "shots",
                "hits",
                "damage",
                "kills",
                "headshots",
            ):
                profiles[key][field] += int(value.get(field, 0) or 0)
    return {
        "rounds": len(rows),
        "team_diagnostics_rounds": sum(
            1 for r in rows if r["team_diagnostics_available"]
        ),
        "planted_rate": _rate(len(planted_rows), len(rows)),
        "winners": {
            team: sum(1 for r in rows if r["winner"] == team) for team in ("T", "CT")
        },
        "reasons": dict(
            sorted(
                {
                    reason: sum(1 for r in rows if r["reason"] == reason)
                    for reason in {r["reason"] for r in rows}
                }.items()
            )
        ),
        "timeout_rate": _rate(sum(1 for r in rows if r["reason"] == "TIME"), len(rows)),
        "duration_seconds": {
            "mean": _mean(durations),
            "median": round(statistics.median(durations), 2) if durations else 0.0,
            "min": round(min(durations), 2) if durations else 0.0,
            "max": round(max(durations), 2) if durations else 0.0,
        },
        "frame_p95_ms": _mean([r["frame_p95_ms"] for r in rows]),
        "frame_p99_ms": _mean([r["frame_p99_ms"] for r in rows]),
        "combat_per_round": {
            "shots": _mean([r["shots"] for r in rows]),
            "hits": _mean([r["hits"] for r in rows]),
            "damage": _mean([r["damage"] for r in rows]),
            "kills": _mean([r["kills"] for r in rows]),
            "accuracy": _mean([r["accuracy"] for r in rows]),
            "hitting_shot_rate": _mean([r["hitting_shot_rate"] for r in rows]),
        },
        "execution_failures": sum(r["execution_failures"] for r in rows),
        "view": {
            "mean_abs_turn_rate": _mean(
                [r["view"]["mean_abs_turn_rate"] for r in rows]
            ),
            "max_abs_turn_rate": max(
                [r["view"]["max_abs_turn_rate"] for r in rows], default=0.0
            ),
            "fixation_fraction": _mean([r["view"]["fixation_fraction"] for r in rows]),
            "direction_reversals_per_second": _mean(
                [r["view"]["direction_reversals_per_second"] for r in rows]
            ),
        },
        "team": {
            "conflict_samples": sum(r["team"]["conflict_samples"] for r in rows),
            "active_samples": sum(r["team"]["active_samples"] for r in rows),
            "support_fight_samples": sum(
                r["team"]["support_fight_samples"] for r in rows
            ),
            "carrier_conflict_samples": sum(
                r["team"]["carrier_conflict_samples"] for r in rows
            ),
        },
        "by_profile": {
            key: {
                **value,
                "accuracy": _rate(value["hits"], value["shots"]),
                "kills_per_bot": _rate(value["kills"], value["bots"]),
                "damage_per_bot": round(value["damage"] / value["bots"], 1)
                if value["bots"]
                else 0.0,
            }
            for key, value in sorted(profiles.items())
        },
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
    by_config: dict[str, dict] = {}
    for key in sorted({tuple(r["config_key"]) for r in rows}):
        subset = [r for r in rows if tuple(r["config_key"]) == key]
        by_config[_config_label(key)] = {
            "overall": _aggregate(subset),
            "by_map": {
                level: _aggregate([r for r in subset if r["level"] == level])
                for level in sorted({r["level"] for r in subset})
            },
            "rows": subset,
        }
    summary = {
        "reports": len(reports),
        "rounds": len(rows),
        "by_config": by_config,
        "rows": rows,
    }
    (evidence / "summary.json").write_text(
        json.dumps(summary, ensure_ascii=False, indent=2), encoding="utf-8"
    )
    for label, data in by_config.items():
        overall = data["overall"]
        print(
            label,
            json.dumps(
                {
                    "rounds": overall["rounds"],
                    "planted_rate": overall["planted_rate"],
                    "winners": overall["winners"],
                    "reasons": overall["reasons"],
                    "duration_seconds": overall["duration_seconds"],
                    "frame_p95_ms": overall["frame_p95_ms"],
                    "combat_per_round": overall["combat_per_round"],
                    "execution_failures": overall["execution_failures"],
                    "view": overall["view"],
                    "team": overall["team"],
                    "by_profile": overall["by_profile"],
                },
                ensure_ascii=False,
            ),
        )
    print("R66_EXPERIENCE_SUMMARY_WRITTEN", evidence / "summary.json")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
