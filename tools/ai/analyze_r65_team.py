"""Aggregate R65-A team collaboration diagnostics from probe_ai_perf reports.

Reads ``ai_perf`` JSON reports containing the optional ``team_diagnostics``
section (present when team brain was enabled during the probe).  Summarizes
plan churn, plan-vs-individual order conflicts, post-plant transitions and
personality compatibility, and writes ``summary.json`` plus a concise text
table into the evidence directory.
"""

from __future__ import annotations

import argparse
import json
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


def _plan_summary(plan: dict) -> dict:
    if not isinstance(plan, dict):
        return {}
    changes = plan.get("changes", []) or []
    return {
        "version_changes": int(plan.get("version_changes", 0) or 0),
        "changes_count": len(changes),
        "min_change_interval": plan.get("min_change_interval"),
        "changes_after_plant": int(plan.get("changes_after_plant", 0) or 0),
        "reason_counts": plan.get("reason_counts", {}),
        "changes": changes,
    }


def _round_metrics(report: dict, round_data: dict) -> dict:
    diag = round_data.get("team_diagnostics", {}) or {}
    plans = diag.get("plans", {}) or {}
    bots = round_data.get("bots", []) or []
    failures = 0
    for bot in bots:
        for key, count in (bot.get("execution_failures", {}) or {}).items():
            if key != "plan_stale":
                failures += int(count or 0)
    active = int(diag.get("order_active_samples", 0) or 0)
    conflict = int(diag.get("order_conflict_samples", 0) or 0)
    transition = diag.get("plant_transition", {}) or {}
    plant_at = float(transition.get("plant_at", -1.0))
    retake_at = float(transition.get("ct_first_retake_at", -1.0))
    ct_changes = _plan_summary(plans.get("CT", {}))
    t_changes = _plan_summary(plans.get("T", {}))
    config = _config_key(report)
    return {
        "level": str(report.get("level", "")),
        "seed": int(report.get("seed", 0) or 0),
        "t_on": config[0],
        "ct_on": config[1],
        "decision_on": config[2],
        "difficulty": config[3],
        "personality_mode": config[4],
        "personality": config[5],
        "observation_mode": config[6],
        "local_avoidance_mode": config[7],
        "team_diagnostics_available": bool(diag.get("samples", 0)),
        "winner": str(round_data.get("winner", "")),
        "reason": str(round_data.get("reason", "")),
        "planted": bool(round_data.get("planted", False))
        or bool(transition.get("planted", False)),
        "bomb_site": str(round_data.get("bomb_site", "")),
        "execution_failures": failures,
        "frame_p95_ms": float(
            (round_data.get("frame_stats", {}) or {}).get("p95_ms", 0.0) or 0.0
        ),
        "plan_changes": {
            "T": t_changes.get("version_changes", 0),
            "CT": ct_changes.get("version_changes", 0),
        },
        "plan_changes_after_plant": {
            "T": t_changes.get("changes_after_plant", 0),
            "CT": ct_changes.get("changes_after_plant", 0),
        },
        "min_change_interval": {
            "T": t_changes.get("min_change_interval"),
            "CT": ct_changes.get("min_change_interval"),
        },
        "reason_counts": {
            "T": t_changes.get("reason_counts", {}),
            "CT": ct_changes.get("reason_counts", {}),
        },
        "plan_timelines": {
            "T": t_changes.get("changes", []),
            "CT": ct_changes.get("changes", []),
        },
        "order_active_samples": active,
        "conflict_samples": conflict,
        "conflict_rate": _rate(conflict, active),
        "order_inactive_samples": int(diag.get("order_inactive_samples", 0) or 0),
        "order_unsynced_samples": int(diag.get("order_unsynced_samples", 0) or 0),
        "role_mismatch_samples": int(diag.get("order_role_mismatch_samples", 0) or 0),
        "site_mismatch_samples": int(diag.get("order_site_mismatch_samples", 0) or 0),
        "target_mismatch_samples": int(
            diag.get("order_target_mismatch_samples", 0) or 0
        ),
        "carrier_conflict_samples": int(diag.get("carrier_conflict_samples", 0) or 0),
        "carrier_without_plant_order_samples": int(
            diag.get("carrier_without_plant_order_samples", 0) or 0
        ),
        "support_fight_samples": int(diag.get("support_fight_samples", 0) or 0),
        "roles_seen": diag.get("roles_seen", {}),
        "plants": {
            "planted": bool(transition.get("planted", False)),
            "plant_at": plant_at if plant_at >= 0.0 else None,
            "plant_site": str(transition.get("plant_site", "")),
            "ct_first_retake_at": retake_at if retake_at >= 0.0 else None,
            "plant_to_retake_seconds": (
                round(retake_at - plant_at, 2)
                if plant_at >= 0.0 and retake_at >= 0.0
                else None
            ),
            "ct_retake_count": int(transition.get("ct_retake_count", 0) or 0),
            "ct_save_count": int(transition.get("ct_save_count", 0) or 0),
        },
        "bot_orders": [
            {
                "name": str(bot.get("name", "")),
                "team": str(bot.get("team", "")),
                "personality": str(
                    (bot.get("profile", {}) or {}).get("personality", "")
                ),
                "teamwork": float(
                    (bot.get("profile", {}) or {}).get("teamwork", 0.5) or 0.5
                ),
                "active_samples": int(bot.get("team_order_active_samples", 0) or 0),
                "conflict_samples": int(bot.get("order_conflict_samples", 0) or 0),
                "role_mismatch_samples": int(
                    bot.get("order_role_mismatch_samples", 0) or 0
                ),
                "site_mismatch_samples": int(
                    bot.get("order_site_mismatch_samples", 0) or 0
                ),
                "target_mismatch_samples": int(
                    bot.get("order_target_mismatch_samples", 0) or 0
                ),
                "carrier_conflict_samples": int(
                    bot.get("carrier_conflict_samples", 0) or 0
                ),
                "roles_seen": bot.get("team_order_roles_seen", {}),
            }
            for bot in bots
        ],
    }


def _aggregate(rows: list[dict]) -> dict:
    if not rows:
        return {}
    active = sum(r["order_active_samples"] for r in rows)
    conflict = sum(r["conflict_samples"] for r in rows)
    by_personality: dict[str, dict] = defaultdict(
        lambda: {"samples": 0, "conflicts": 0, "bots": 0}
    )
    by_team: dict[str, dict] = defaultdict(
        lambda: {"samples": 0, "conflicts": 0, "bots": 0}
    )
    for row in rows:
        for bot in row["bot_orders"]:
            key = bot["personality"] or "neutral"
            entry = by_personality[key]
            entry["samples"] += bot["active_samples"]
            entry["conflicts"] += bot["conflict_samples"]
            entry["bots"] += 1
            team_entry = by_team[bot["team"]]
            team_entry["samples"] += bot["active_samples"]
            team_entry["conflicts"] += bot["conflict_samples"]
            team_entry["bots"] += 1
    intervals: dict[str, list[float]] = {"T": [], "CT": []}
    for row in rows:
        for team in ("T", "CT"):
            value = row["min_change_interval"].get(team)
            if value is not None and value >= 0.0:
                intervals[team].append(float(value))
    planted_rows = [r for r in rows if r["plants"]["planted"]]
    transitions = [
        r["plants"]["plant_to_retake_seconds"]
        for r in planted_rows
        if r["plants"]["plant_to_retake_seconds"] is not None
    ]
    return {
        "rounds": len(rows),
        "team_diagnostics_rounds": sum(
            1 for r in rows if r.get("team_diagnostics_available", False)
        ),
        "planted_rate": _rate(sum(1 for r in rows if r["planted"]), len(rows)),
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
        "execution_failures": sum(r["execution_failures"] for r in rows),
        "frame_p95_ms": round(sum(r["frame_p95_ms"] for r in rows) / len(rows), 3),
        "plan_changes_per_round": {
            "T": round(sum(r["plan_changes"]["T"] for r in rows) / len(rows), 2),
            "CT": round(sum(r["plan_changes"]["CT"] for r in rows) / len(rows), 2),
        },
        "total_plan_changes": {
            "T": sum(r["plan_changes"]["T"] for r in rows),
            "CT": sum(r["plan_changes"]["CT"] for r in rows),
        },
        "post_plant_plan_changes": {
            "T": sum(r["plan_changes_after_plant"]["T"] for r in rows),
            "CT": sum(r["plan_changes_after_plant"]["CT"] for r in rows),
        },
        "plan_reason_counts": {
            "T": _merge_counts(r["reason_counts"]["T"] for r in rows),
            "CT": _merge_counts(r["reason_counts"]["CT"] for r in rows),
        },
        "order_active_samples": active,
        "conflict_samples": conflict,
        "conflict_rate": _rate(conflict, active),
        "role_mismatch_rate": _rate(
            sum(r["role_mismatch_samples"] for r in rows), active
        ),
        "site_mismatch_rate": _rate(
            sum(r["site_mismatch_samples"] for r in rows), active
        ),
        "target_mismatch_rate": _rate(
            sum(r["target_mismatch_samples"] for r in rows), active
        ),
        "carrier_conflict_samples": sum(r["carrier_conflict_samples"] for r in rows),
        "carrier_without_plant_order_samples": sum(
            r["carrier_without_plant_order_samples"] for r in rows
        ),
        "order_unsynced_samples": sum(r["order_unsynced_samples"] for r in rows),
        "order_inactive_samples": sum(r["order_inactive_samples"] for r in rows),
        "support_fight_samples": sum(r["support_fight_samples"] for r in rows),
        "min_plan_change_interval": {
            team: round(min(values), 2) if values else None
            for team, values in intervals.items()
        },
        "conflict_kinds": {
            "role_mismatch": sum(r["role_mismatch_samples"] for r in rows),
            "site_mismatch": sum(r["site_mismatch_samples"] for r in rows),
            "target_mismatch": sum(r["target_mismatch_samples"] for r in rows),
            "unsynced": sum(r["order_unsynced_samples"] for r in rows),
            "inactive": sum(r["order_inactive_samples"] for r in rows),
        },
        "by_team": {
            key: {
                "bots": value["bots"],
                "active_samples": value["samples"],
                "conflict_samples": value["conflicts"],
                "conflict_rate": _rate(value["conflicts"], value["samples"]),
            }
            for key, value in sorted(by_team.items())
        },
        "by_personality": {
            key: {
                "bots": value["bots"],
                "active_samples": value["samples"],
                "conflict_samples": value["conflicts"],
                "conflict_rate": _rate(value["conflicts"], value["samples"]),
            }
            for key, value in sorted(by_personality.items())
        },
        "plant_transitions": {
            "planted_rounds": len(planted_rows),
            "ct_retake_within_2s": sum(
                1
                for r in planted_rows
                if r["plants"]["plant_to_retake_seconds"] is not None
                and r["plants"]["plant_to_retake_seconds"] <= 2.0
            ),
            "mean_plant_to_retake_seconds": round(
                sum(transitions) / len(transitions), 2
            )
            if transitions
            else None,
        },
    }


def _config_key(report: dict) -> tuple:
    return (
        bool(report.get("t_on")),
        bool(report.get("ct_on")),
        bool(report.get("decision_on")),
        str(report.get("difficulty", "normal")),
        str(report.get("personality_mode", "off")),
        str(report.get("personality", "")),
        str(report.get("observation_mode", "off")),
        str(report.get("local_avoidance_mode", "improved")),
    )


def _row_config_key(row: dict) -> tuple:
    return (
        row["t_on"],
        row["ct_on"],
        row["decision_on"],
        row["difficulty"],
        row["personality_mode"],
        row["personality"],
        row["observation_mode"],
        row["local_avoidance_mode"],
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
    ) = key
    team_label = ("T" if t_on else "-") + ("CT" if ct_on else "-")
    return (
        f"team={team_label}"
        f"|decision={'on' if decision_on else 'off'}"
        f"|difficulty={difficulty}"
        f"|personality={personality_mode or 'off'}:{personality or '-'}"
        f"|obs={observation or 'off'}"
        f"|avoid={avoidance}"
    )


def _merge_counts(items) -> dict[str, int]:
    out: dict[str, int] = defaultdict(int)
    for counts in items:
        for key, value in (counts or {}).items():
            out[str(key)] += int(value or 0)
    return dict(sorted(out.items()))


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
            rows.append(_round_metrics(report, round_data))
    by_config: dict[str, dict] = {}
    group_keys = sorted({_row_config_key(r) for r in rows})
    for key in group_keys:
        subset = [r for r in rows if _row_config_key(r) == key]
        label = _config_label(key)
        by_config[label] = {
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
                    "execution_failures": overall["execution_failures"],
                    "plan_changes_per_round": overall["plan_changes_per_round"],
                    "post_plant_plan_changes": overall["post_plant_plan_changes"],
                    "plan_reason_counts": overall["plan_reason_counts"],
                    "conflict_rate": overall["conflict_rate"],
                    "role_mismatch_rate": overall["role_mismatch_rate"],
                    "site_mismatch_rate": overall["site_mismatch_rate"],
                    "target_mismatch_rate": overall["target_mismatch_rate"],
                    "carrier_conflict_samples": overall["carrier_conflict_samples"],
                    "carrier_without_plant_order_samples": overall[
                        "carrier_without_plant_order_samples"
                    ],
                    "support_fight_samples": overall["support_fight_samples"],
                    "min_plan_change_interval": overall["min_plan_change_interval"],
                    "conflict_kinds": overall["conflict_kinds"],
                    "plant_transitions": overall["plant_transitions"],
                    "by_team": overall["by_team"],
                    "by_personality": overall["by_personality"],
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
                        "conflict_rate": map_data["conflict_rate"],
                        "plan_changes_per_round": map_data["plan_changes_per_round"],
                    },
                    ensure_ascii=False,
                ),
            )
    print("R65_TEAM_SUMMARY_WRITTEN", evidence / "summary.json")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
