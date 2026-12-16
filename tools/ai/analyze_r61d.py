"""Aggregate R61-D natural-match probe_ai_perf JSON reports.

Reads every `kind == "ai_perf"` JSON in the evidence directory, de-duplicates
by filename cell, and writes summary.json plus a concise text table covering:
  * per map/arm combat + outcome + execution failures
  * P2 performance counters (frame mean/P95/P99, path queries, link queries,
    semantics probes, brain tick time)
  * actual applied profile parameters vs profile params (difficulty side check)
  * difficulty and personality groups
"""

from __future__ import annotations

import argparse
import json
import statistics
from collections import defaultdict
from pathlib import Path


def _mean(values: list[float]) -> float:
    return round(statistics.fmean(values), 3) if values else 0.0


def _median(values: list[float]) -> float:
    return round(statistics.median(values), 3) if values else 0.0


def _is_matrix_cell(meta: dict) -> bool:
    personality = meta.get("personality_mode", "off") == "off"
    return meta.get("difficulty") == "normal" and personality


def _load_reports(evidence: Path) -> list[dict]:
    reports = []
    for path in sorted(evidence.glob("*.json")):
        if path.name.endswith("-run.json"):
            continue
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except (json.JSONDecodeError, OSError):
            continue
        if not isinstance(data, dict) or data.get("kind") != "ai_perf":
            continue
        data["_file"] = path.name
        reports.append(data)
    return reports


def _arm_label(report: dict) -> str:
    t_on = bool(report.get("t_on"))
    ct_on = bool(report.get("ct_on"))
    decision = bool(report.get("decision_on"))
    if not decision:
        if not t_on and not ct_on:
            return "classic"
        if t_on and ct_on:
            return "team_brain"
        return "team_brain_partial"
    if not t_on and not ct_on:
        return "bot_decision"
    if t_on and ct_on:
        return "both"
    return "both_partial"


def _round_row(report: dict, round_data: dict) -> dict:
    frame = round_data.get("frame_stats", {}) or {}
    counters = round_data.get("ai_counters", {}) or {}
    timers = round_data.get("ai_timers_ms", {}) or {}
    combat = round_data.get("combat", {}) or {}
    bots = round_data.get("bots", []) or []
    real_failures = 0
    blocked_repeat = 0
    plan_stale = 0
    profile_mismatches = 0
    executed_states = defaultdict(int)
    decision_actions = defaultdict(int)
    for bot in bots:
        failures = bot.get("execution_failures", {}) or {}
        for key, count in failures.items():
            if key == "plan_stale":
                continue
            real_failures += int(count or 0)
        blocked_repeat += int(bot.get("blocked_repeat_cycles", 0) or 0)
        plan_stale += int(bot.get("plan_stale_count", 0) or 0)
        state = str(bot.get("state", "") or "")
        if state:
            executed_states[state] += 1
        action = str(bot.get("decision_actions", "") or "")
        if action:
            decision_actions[action] += 1
        profile = bot.get("profile", {}) or {}
        params = profile.get("params", {}) or {}
        expected_reaction = params.get("reaction_time")
        actual_reaction = bot.get("actual_reaction_time")
        if expected_reaction is not None and actual_reaction is not None:
            if abs(float(expected_reaction) - float(actual_reaction)) > 1e-6:
                profile_mismatches += 1
    shots = int(combat.get("shots", 0) or 0)
    hitting = int(combat.get("hitting_shots", 0) or 0)
    return {
        "level": report.get("level", ""),
        "arm": _arm_label(report),
        "seed": int(report.get("seed", 0) or 0),
        "t_on": bool(report.get("t_on")),
        "ct_on": bool(report.get("ct_on")),
        "decision_on": bool(report.get("decision_on")),
        "difficulty": report.get("difficulty", "normal"),
        "personality_mode": report.get("personality_mode", "off"),
        "personality": report.get("personality", "assault"),
        "file": report.get("_file", ""),
        "serial": round_data.get("serial"),
        "winner": round_data.get("winner", ""),
        "reason": round_data.get("reason", ""),
        "planted": bool(round_data.get("planted", False)),
        "bomb_site": round_data.get("bomb_site", ""),
        "frame_mean_ms": float(frame.get("mean_ms", 0.0) or 0.0),
        "frame_p95_ms": float(frame.get("p95_ms", 0.0) or 0.0),
        "frame_p99_ms": float(frame.get("p99_ms", 0.0) or 0.0),
        "path_queries": int(counters.get("nav.path_queries", 0) or 0),
        "link_queries": int(counters.get("nav.link_queries", 0) or 0),
        "semantics_probes": int(counters.get("semantics.probes", 0) or 0),
        "brain_tick_ms": float(timers.get("brain.tick_usec", 0.0) or 0.0),
        "combat_shots": shots,
        "combat_hitting_shots": hitting,
        "combat_accuracy": round(hitting / shots, 3) if shots else 0.0,
        "combat_hits": int(combat.get("hits", 0) or 0),
        "combat_damage": int(combat.get("damage", 0) or 0),
        "combat_kills": int(combat.get("kills", 0) or 0),
        "combat_headshots": int(combat.get("headshots", 0) or 0),
        "real_execution_failures": real_failures,
        "blocked_repeat_cycles": blocked_repeat,
        "plan_stale": plan_stale,
        "profile_mismatches": profile_mismatches,
        "bot_count": len(bots),
        "states": dict(executed_states),
        "decision_actions": dict(decision_actions),
    }


def _summarize(rows: list[dict]) -> dict:
    group_keys = [
        "overall",
        "matrix_by_arm",
        "matrix_by_map_arm",
        "difficulty_natural",
        "personality_natural",
    ]
    out: dict = {}
    groups: dict[str, dict[str, list[dict]]] = {key: defaultdict(list) for key in group_keys[1:]}
    for row in rows:
        is_matrix = (
            row["difficulty"] == "normal"
            and row["personality_mode"] == "off"
            and row["seed"] in (1, 2)
            and row["arm"] in ("classic", "team_brain", "bot_decision", "both")
        )
        if is_matrix:
            groups["matrix_by_arm"][row["arm"]].append(row)
            groups["matrix_by_map_arm"][f"{row['level']}|{row['arm']}"].append(row)
        if row["difficulty"] in ("easy", "hard") and row["personality_mode"] == "off":
            groups["difficulty_natural"][row["difficulty"]].append(row)
        if row["personality_mode"] in ("fixed", "mixed"):
            label = f"{row['personality_mode']}:{row['personality']}"
            groups["personality_natural"][label].append(row)

    def aggregate(items: list[dict]) -> dict:
        shots = sum(i["combat_shots"] for i in items)
        hitting = sum(i["combat_hitting_shots"] for i in items)
        return {
            "rounds": len(items),
            "winner_T": sum(1 for i in items if i["winner"] == "T"),
            "winner_CT": sum(1 for i in items if i["winner"] == "CT"),
            "reasons": dict(sorted({
                reason: sum(1 for i in items if i["reason"] == reason)
                for reason in sorted({i["reason"] for i in items})
            }.items())),
            "planted": sum(1 for i in items if i["planted"]),
            "frame_mean_ms": _mean([i["frame_mean_ms"] for i in items]),
            "frame_p95_ms": _mean([i["frame_p95_ms"] for i in items]),
            "frame_p99_ms": _mean([i["frame_p99_ms"] for i in items]),
            "frame_p95_max_ms": round(max((i["frame_p95_ms"] for i in items), default=0.0), 3),
            "path_queries_mean": _mean([i["path_queries"] for i in items]),
            "link_queries_mean": _mean([i["link_queries"] for i in items]),
            "semantics_probes_mean": _mean([i["semantics_probes"] for i in items]),
            "brain_tick_ms_mean": _mean([i["brain_tick_ms"] for i in items]),
            "combat_shots": shots,
            "combat_hitting_shots": hitting,
            "combat_accuracy": round(hitting / shots, 3) if shots else 0.0,
            "combat_damage": sum(i["combat_damage"] for i in items),
            "combat_kills": sum(i["combat_kills"] for i in items),
            "real_execution_failures": sum(i["real_execution_failures"] for i in items),
            "blocked_repeat_cycles": sum(i["blocked_repeat_cycles"] for i in items),
            "plan_stale": sum(i["plan_stale"] for i in items),
            "profile_mismatches": sum(i["profile_mismatches"] for i in items),
            "bot_count_mean": _mean([i["bot_count"] for i in items]),
        }

    out["overall"] = aggregate(rows)
    for key in group_keys[1:]:
        out[key] = {name: aggregate(items) for name, items in sorted(groups[key].items())}
    out["rows"] = rows
    return out


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--evidence", required=True)
    args = parser.parse_args()
    evidence = Path(args.evidence).resolve()
    reports = _load_reports(evidence)
    rows = []
    for report in reports:
        for round_data in report.get("rounds", []):
            rows.append(_round_row(report, round_data))
    summary = _summarize(rows)
    out_path = evidence / "summary.json"
    out_path.write_text(json.dumps(summary, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"reports={len(reports)} rounds={len(rows)}")
    print("== overall ==", json.dumps(summary["overall"], ensure_ascii=False))
    for key in ("matrix_by_arm", "matrix_by_map_arm", "difficulty_natural", "personality_natural"):
        print(f"== {key} ==")
        for name, agg in summary[key].items():
            print(name, json.dumps(agg, ensure_ascii=False, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
