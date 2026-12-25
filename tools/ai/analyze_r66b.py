"""Aggregate R66-B difficulty/personality calibration evidence.

Reads ``ai_perf`` reports from probe_ai_perf.gd and produces:

* ``difficulty``: easy/normal/hard groups for BotDecision on/off, plus
  seeded bootstrap confidence intervals for the practical differences;
* ``personality``: fixed assault/cautious/cooperative/neutral groups and
  mixed-lineup actual personality groups, including per-bot participation
  (support order share, accuracy, damage, switches);
* ``mixed_distribution``: observed mixed-lineup allocation and an exact hash
  analysis over many seeds showing whether the skew is sampling noise or a
  per-lineup degeneracy.

Writes ``r66b_analysis.json`` in the evidence directory and prints a compact
summary.
"""

from __future__ import annotations

import argparse
import importlib.util
import json
import random
import statistics
from collections import Counter, defaultdict
from pathlib import Path

_EXPERIENCE_PATH = Path(__file__).resolve().with_name("analyze_r66_experience.py")
_SPEC = importlib.util.spec_from_file_location(
    "analyze_r66_experience", _EXPERIENCE_PATH
)
assert _SPEC and _SPEC.loader
_EXPERIENCE = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(_EXPERIENCE)

PERSONALITIES = ["assault", "cautious", "cooperative"]
DEFAULT_ACTOR_KEYS = [f"进攻队员{i}:T" for i in range(1, 6)] + [
    f"防守队员{i}:CT" for i in (1, 2, 4, 5)
]
BOOTSTRAP_SAMPLES = 5000
BOOTSTRAP_SEED = 6612


def _mean(values: list[float]) -> float:
    return round(statistics.fmean(values), 3) if values else 0.0


def _optional_mean(values: list[float]) -> float | None:
    return round(statistics.fmean(values), 3) if values else None


def _stdev(values: list[float]) -> float:
    return round(statistics.stdev(values), 3) if len(values) > 1 else 0.0


def _rate(numerator: float, denominator: float) -> float:
    return round(numerator / denominator, 3) if denominator else 0.0


def mixed_personality(seed_value: int, actor_key: str) -> str:
    """Exact replica of BotProfile._mixed_personality (FNV text hash mod 3)."""
    value = 2166136261
    for character in f"{seed_value}|{actor_key}|personality":
        value = ((value ^ ord(character)) * 16777619) % 2147483647
    return PERSONALITIES[value % len(PERSONALITIES)]


def hash_distribution(keys: list[str], seed_count: int = 100) -> dict:
    totals: Counter[str] = Counter()
    lineup_types: Counter[int] = Counter()
    all_three_seeds = 0
    single_type_seeds = 0
    max_share_sum = 0.0
    examples: dict[str, list[int]] = defaultdict(list)
    for seed in range(1, seed_count + 1):
        lineup = Counter(mixed_personality(seed, key) for key in keys)
        totals.update(lineup)
        kinds = sum(1 for count in lineup.values() if count > 0)
        lineup_types[kinds] += 1
        if kinds == len(PERSONALITIES):
            all_three_seeds += 1
        if kinds == 1:
            single_type_seeds += 1
        max_share_sum += max(lineup.values()) / max(len(keys), 1)
        if kinds <= 1 and len(examples["single_type"]) < 5:
            examples["single_type"].append(seed)
        if kinds < len(PERSONALITIES) and len(examples["missing_one"]) < 5:
            examples["missing_one"].append(seed)
    return {
        "seeds": seed_count,
        "bots_per_lineup": len(keys),
        "totals": {name: int(totals.get(name, 0)) for name in PERSONALITIES},
        "lineups_with_all_three": all_three_seeds,
        "lineups_with_single_type": single_type_seeds,
        "lineup_type_count_histogram": {
            str(k): v for k, v in sorted(lineup_types.items())
        },
        "mean_largest_type_share": round(max_share_sum / seed_count, 3)
        if seed_count
        else 0.0,
        "example_missing_one_seeds": examples["missing_one"],
        "example_single_type_seeds": examples["single_type"],
    }


def _bot_rows(report: dict, round_data: dict) -> list[dict]:
    rows: list[dict] = []
    round_seed = int(report.get("seed", 0) or 0)
    for bot in round_data.get("bots", []) or []:
        profile = bot.get("profile", {}) or {}
        combat = bot.get("combat", {}) or {}
        roles = bot.get("team_order_roles_seen", {}) or {}
        role_total = sum(int(count or 0) for count in roles.values())
        support = int(roles.get("support", 0) or 0)
        support_fight = int(roles.get("support_fight", 0) or 0)
        failures = 0
        for key, count in (bot.get("execution_failures", {}) or {}).items():
            if key != "plan_stale":
                failures += int(count or 0)
        shots = int(combat.get("shots", bot.get("shots", 0)) or 0)
        hits = int(combat.get("hits", 0) or 0)
        # Rows reconstructed for released dead bots carry placeholder zeros
        # for switching/task counters; only live snapshots expose these.
        counters_available = "perception_scans" in bot and "route_replans" in bot
        rows.append(
            {
                "name": str(bot.get("name", "")),
                "team": str(bot.get("team", "")),
                "actor_key": str(profile.get("actor_key", "") or ""),
                "personality": str(profile.get("personality", "neutral") or "neutral"),
                "seed": int(profile.get("seed", round_seed) or 0),
                "alive": bool(bot.get("alive", True)),
                "counters_available": counters_available,
                "shots": shots,
                "hits": hits,
                "damage": int(combat.get("damage", 0) or 0),
                "kills": int(combat.get("kills", 0) or 0),
                "headshots": int(combat.get("headshots", 0) or 0),
                "accuracy": _rate(hits, shots),
                "support_samples": support,
                "support_fight_samples": support_fight,
                "role_samples": role_total,
                "support_share": support / role_total if role_total else 0.0,
                "support_fight_share": support_fight / role_total
                if role_total
                else 0.0,
                "order_active_samples": int(
                    bot.get("team_order_active_samples", 0) or 0
                ),
                "order_conflict_samples": int(
                    bot.get("order_conflict_samples", 0) or 0
                ),
                "behavior_switches": int(bot.get("behavior_switches", 0) or 0)
                if counters_available
                else None,
                "decision_switches": int(bot.get("decision_switches", 0) or 0)
                if counters_available
                else None,
                "route_replans": int(bot.get("route_replans", 0) or 0)
                if counters_available
                else None,
                "execution_failures": failures if counters_available else None,
                "execution_successes": int(bot.get("execution_successes", 0) or 0)
                if counters_available
                else None,
                "plan_stale_count": int(bot.get("plan_stale_count", 0) or 0)
                if counters_available
                else None,
            }
        )
    return rows


def _aggregate_bots(bots: list[dict]) -> dict:
    if not bots:
        return {"bots": 0}
    total_shots = sum(bot["shots"] for bot in bots)
    total_hits = sum(bot["hits"] for bot in bots)
    total_support = sum(bot["support_samples"] for bot in bots)
    total_support_fight = sum(bot["support_fight_samples"] for bot in bots)
    total_roles = sum(bot["role_samples"] for bot in bots)
    counter_bots = [bot for bot in bots if bot.get("counters_available")]
    return {
        "bots": len(bots),
        "counter_eligible_bots": len(counter_bots),
        "counter_excluded_bots": len(bots) - len(counter_bots),
        "alive_rate": _rate(sum(1 for bot in bots if bot["alive"]), len(bots)),
        "shots_per_bot": _mean([float(bot["shots"]) for bot in bots]),
        "accuracy": _rate(total_hits, total_shots),
        "damage_per_bot": _mean([float(bot["damage"]) for bot in bots]),
        "kills_per_bot": _mean([float(bot["kills"]) for bot in bots]),
        "support_samples": total_support,
        "role_samples": total_roles,
        "support_share": round(total_support / total_roles, 3) if total_roles else 0.0,
        "support_per_bot": _mean([float(bot["support_samples"]) for bot in bots]),
        "support_fight_samples": total_support_fight,
        "support_fight_share": round(total_support_fight / total_roles, 3)
        if total_roles
        else 0.0,
        "support_fight_per_bot": _mean(
            [float(bot["support_fight_samples"]) for bot in bots]
        ),
        "behavior_switches_per_bot": _optional_mean(
            [float(bot["behavior_switches"]) for bot in counter_bots]
        ),
        "decision_switches_per_bot": _optional_mean(
            [float(bot["decision_switches"]) for bot in counter_bots]
        ),
        "route_replans_per_bot": _optional_mean(
            [float(bot["route_replans"]) for bot in counter_bots]
        ),
        "execution_failures_per_bot": _optional_mean(
            [float(bot["execution_failures"]) for bot in counter_bots]
        ),
        "execution_successes_per_bot": _optional_mean(
            [float(bot["execution_successes"]) for bot in counter_bots]
        ),
        "plan_stale_per_bot": _optional_mean(
            [float(bot["plan_stale_count"]) for bot in counter_bots]
        ),
        "order_conflict_samples": sum(bot["order_conflict_samples"] for bot in bots),
    }


_ROUND_METRICS = {
    "damage": lambda row: float(row["damage"]),
    "kills": lambda row: float(row["kills"]),
    "accuracy": lambda row: float(row["accuracy"]),
    "shots": lambda row: float(row["shots"]),
    "hits": lambda row: float(row["hits"]),
    "duration_seconds": lambda row: float(row["duration_seconds"]),
    "execution_failures": lambda row: float(row["execution_failures"]),
    "frame_p95_ms": lambda row: float(row["frame_p95_ms"]),
    "planted": lambda row: 1.0 if row["planted"] else 0.0,
}


def _bootstrap_contrast(
    first_rows: list[dict],
    second_rows: list[dict],
    samples: int = BOOTSTRAP_SAMPLES,
    seed: int = BOOTSTRAP_SEED,
) -> dict:
    rng = random.Random(seed)
    out: dict[str, dict] = {}
    for name, getter in _ROUND_METRICS.items():
        first = [getter(row) for row in first_rows]
        second = [getter(row) for row in second_rows]
        if not first or not second:
            continue
        deltas = []
        for _ in range(samples):
            a = statistics.fmean(rng.choice(first) for _ in first)
            b = statistics.fmean(rng.choice(second) for _ in second)
            deltas.append(b - a)
        deltas.sort()
        low = deltas[int(0.025 * len(deltas))]
        high = deltas[int(0.975 * len(deltas)) - 1]
        out[name] = {
            "first_mean": round(statistics.fmean(first), 3),
            "second_mean": round(statistics.fmean(second), 3),
            "delta_second_minus_first": round(
                statistics.fmean(second) - statistics.fmean(first), 3
            ),
            "ci95_low": round(low, 3),
            "ci95_high": round(high, 3),
            "first_sd": _stdev(first),
            "second_sd": _stdev(second),
        }
    return out


def _round_summary(rows: list[dict]) -> dict:
    aggregate = _EXPERIENCE._aggregate(rows)
    return {
        "overall": aggregate,
    }


def analyze_difficulty(reports: list[dict]) -> dict:
    # rows from analyze_r66_experience._round_row are in report/round order;
    # recompute matched row lists per group from the same reports.
    by_decision: dict[str, dict[str, list[dict]]] = defaultdict(
        lambda: defaultdict(list)
    )
    for report in reports:
        if not (
            report.get("t_on")
            and report.get("ct_on")
            and report.get("personality_mode") == "mixed"
            and report.get("observation_mode", "off") in ("off", "")
            and report.get("local_avoidance_mode", "improved") == "improved"
        ):
            continue
        decision = "on" if report.get("decision_on") else "off"
        difficulty = str(report.get("difficulty", "normal"))
        for round_data in report.get("rounds", []) or []:
            by_decision[decision][difficulty].append(
                _EXPERIENCE._round_row(report, round_data)
            )
    groups: dict[str, dict] = {}
    contrasts: list[dict] = []
    for decision in sorted(by_decision):
        groups[decision] = {
            difficulty: _round_summary(group_rows)
            for difficulty, group_rows in sorted(by_decision[decision].items())
        }
        for first, second in (
            ("easy", "normal"),
            ("normal", "hard"),
            ("easy", "hard"),
        ):
            if first in by_decision[decision] and second in by_decision[decision]:
                contrasts.append(
                    {
                        "decision": decision,
                        "first": first,
                        "second": second,
                        "rounds_first": len(by_decision[decision][first]),
                        "rounds_second": len(by_decision[decision][second]),
                        "metrics": _bootstrap_contrast(
                            by_decision[decision][first],
                            by_decision[decision][second],
                        ),
                    }
                )
    return {"groups": groups, "contrasts": contrasts}


def _collect_personality(reports: list[dict]) -> dict:
    fixed_bots: dict[str, list[dict]] = defaultdict(list)
    fixed_rows: dict[str, list[dict]] = defaultdict(list)
    mixed_bots: dict[str, list[dict]] = defaultdict(list)
    mixed_rows: dict[str, list[dict]] = defaultdict(list)
    for report in reports:
        if not (
            report.get("t_on")
            and report.get("ct_on")
            and report.get("decision_on")
            and str(report.get("difficulty", "normal")) == "normal"
        ):
            continue
        mode = str(report.get("personality_mode", "off"))
        for round_data in report.get("rounds", []) or []:
            round_row = _EXPERIENCE._round_row(report, round_data)
            bots = _bot_rows(report, round_data)
            if mode == "fixed":
                label = str(report.get("personality", "neutral"))
                fixed_rows[label].append(round_row)
                fixed_bots[label].extend(bots)
            elif mode == "off":
                fixed_rows["neutral"].append(round_row)
                fixed_bots["neutral"].extend(bots)
            elif mode == "mixed":
                mixed_rows["mixed"].append(round_row)
                for bot in bots:
                    mixed_bots[bot["personality"]].append(bot)
                    mixed_bots["mixed"].append(bot)

    fixed_result = {
        label: {
            "rounds": len(fixed_rows[label]),
            "overall": _EXPERIENCE._aggregate(fixed_rows[label]),
            "bots": _aggregate_bots(fixed_bots.get(label, [])),
        }
        for label in sorted(fixed_rows)
    }
    mixed_rounds = mixed_rows.get("mixed", [])
    return {
        "fixed_normal": fixed_result,
        "mixed_normal": {
            "rounds": len(mixed_rounds),
            "overall": _EXPERIENCE._aggregate(mixed_rounds),
            "bots": _aggregate_bots(mixed_bots.get("mixed", [])),
            "by_personality": {
                label: {"bots": _aggregate_bots(mixed_bots[label])}
                for label in sorted(mixed_bots)
                if label != "mixed"
            },
        },
    }


def analyze_mixed_distribution(
    reports: list[dict], actor_keys: list[str], seed_count: int
) -> dict:
    observed_by_seed: dict[str, dict] = {}
    unique_actors: dict[int, dict[str, str]] = defaultdict(dict)
    bot_totals: Counter[str] = Counter()
    total_bots = 0
    for report in reports:
        if str(report.get("personality_mode", "off")) != "mixed":
            continue
        seed = int(report.get("seed", 0) or 0)
        for round_data in report.get("rounds", []) or []:
            for bot in _bot_rows(report, round_data):
                personality = bot["personality"]
                bot_totals[personality] += 1
                total_bots += 1
                actor_key = bot["actor_key"] or f"{bot['name']}:{bot['team']}"
                unique_actors[seed][actor_key] = personality
    unique_totals: Counter[str] = Counter()
    for seed in sorted(unique_actors):
        lineup = Counter(unique_actors[seed].values())
        unique_totals.update(lineup)
        observed_by_seed[str(seed)] = {
            "actors": len(unique_actors[seed]),
            "counts": {name: int(lineup.get(name, 0)) for name in PERSONALITIES},
            "distinct_personalities": sum(1 for count in lineup.values() if count > 0),
        }
    keys = (
        sorted({key for lineup in unique_actors.values() for key in lineup})
        or actor_keys
    )
    return {
        "observed": {
            "unique_seed_actors": sum(len(lineup) for lineup in unique_actors.values()),
            "unique_totals": {
                name: int(unique_totals.get(name, 0)) for name in PERSONALITIES
            },
            "bot_observations": total_bots,
            "bot_totals": {
                name: int(bot_totals.get(name, 0)) for name in PERSONALITIES
            },
            "by_seed": observed_by_seed,
        },
        "hash_analysis": hash_distribution(keys, seed_count),
    }


def build_analysis(reports: list[dict], seed_count: int = 100) -> dict:
    rows: list[dict] = []
    for report in reports:
        for round_data in report.get("rounds", []) or []:
            rows.append(_EXPERIENCE._round_row(report, round_data))
    return {
        "reports": len(reports),
        "rounds": len(rows),
        "difficulty": analyze_difficulty(reports),
        "personality": _collect_personality(reports),
        "mixed_distribution": analyze_mixed_distribution(
            reports, DEFAULT_ACTOR_KEYS, seed_count
        ),
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--evidence", type=Path, required=True)
    parser.add_argument("--seeds", type=int, default=100)
    args = parser.parse_args()
    evidence = args.evidence.resolve()
    reports = _EXPERIENCE._load_reports(evidence)
    if not reports:
        print("no ai_perf reports found")
        return 1
    analysis = build_analysis(reports, args.seeds)
    out_path = evidence / "r66b_analysis.json"
    out_path.write_text(
        json.dumps(analysis, ensure_ascii=False, indent=2), encoding="utf-8"
    )
    for decision, groups in analysis["difficulty"]["groups"].items():
        for difficulty, data in groups.items():
            overall = data["overall"]
            print(
                f"difficulty decision={decision} {difficulty}:",
                json.dumps(
                    {
                        "rounds": overall["rounds"],
                        "planted_rate": overall["planted_rate"],
                        "winners": overall["winners"],
                        "reasons": overall["reasons"],
                        "combat": overall["combat_per_round"],
                        "duration": overall["duration_seconds"],
                    },
                    ensure_ascii=False,
                ),
            )
    for contrast in analysis["difficulty"]["contrasts"]:
        metrics = contrast["metrics"]
        print(
            f"contrast decision={contrast['decision']} "
            f"{contrast['first']}->{contrast['second']}:",
            json.dumps(
                {
                    name: metrics[name]
                    for name in ("damage", "kills", "accuracy", "duration_seconds")
                    if name in metrics
                },
                ensure_ascii=False,
            ),
        )
    for group_name, group_data in analysis["personality"].items():
        if group_name == "fixed_normal":
            for label, data in group_data.items():
                print(f"personality {group_name} {label}:", json.dumps(data["bots"]))
        else:
            print(f"personality {group_name} all:", json.dumps(group_data["bots"]))
            for label, data in group_data["by_personality"].items():
                print(f"personality {group_name} {label}:", json.dumps(data["bots"]))
    print("mixed observed:", json.dumps(analysis["mixed_distribution"]["observed"]))
    print(
        "mixed hash:",
        json.dumps(analysis["mixed_distribution"]["hash_analysis"]),
    )
    print("R66B_ANALYSIS_WRITTEN", out_path)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
