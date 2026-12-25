import importlib.util
import unittest
from pathlib import Path

SPEC = importlib.util.spec_from_file_location(
    "analyze_r66b", Path(__file__).parents[1] / "ai/analyze_r66b.py"
)
assert SPEC and SPEC.loader
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


def _bot(
    name,
    personality,
    shots,
    hits,
    damage,
    kills,
    support=0,
    support_fight=0,
    role_total=0,
):
    objective = max(role_total - support - support_fight, 0)
    return {
        "name": name,
        "team": "T",
        "alive": True,
        "profile": {
            "personality": personality,
            "actor_key": f"{name}:T",
            "seed": 1,
        },
        "combat": {
            "shots": shots,
            "hits": hits,
            "damage": damage,
            "kills": kills,
            "headshots": 0,
        },
        "team_order_roles_seen": {
            "support": support,
            "support_fight": support_fight,
            "objective": objective,
        }
        if role_total
        else {},
        "team_order_samples": role_total,
        "perception_scans": 1,
        "behavior_switches": 3,
        "decision_switches": 1,
        "route_replans": 0,
        "execution_failures": {"blocked": 1, "plan_stale": 4},
        "execution_successes": 2,
        "plan_stale_count": 4,
    }


def _round(bots, planted=True, winner="T"):
    return {
        "winner": winner,
        "reason": "BOMB EXPLODED" if planted else "TIME",
        "planted": planted,
        "bomb_site": "B",
        "frame_stats": {"frames": 6000, "p95_ms": 7.0, "p99_ms": 10.0},
        "combat": {
            "shots": sum(bot["combat"]["shots"] for bot in bots),
            "hits": sum(bot["combat"]["hits"] for bot in bots),
            "hitting_shots": sum(bot["combat"]["hits"] for bot in bots),
            "damage": sum(bot["combat"]["damage"] for bot in bots),
            "kills": sum(bot["combat"]["kills"] for bot in bots),
            "headshots": 0,
        },
        "view_continuity": {
            "samples": 100,
            "mean_abs_turn_rate": 1.0,
            "max_abs_turn_rate": 3.0,
            "fixation_fraction": 0.4,
            "direction_reversals_per_second": 0.8,
        },
        "team_diagnostics": {
            "samples": 100,
            "order_active_samples": 50,
            "order_conflict_samples": 0,
            "support_fight_samples": 0,
            "carrier_conflict_samples": 0,
        },
        "bots": bots,
    }


def _report(
    difficulty="normal",
    decision_on=True,
    personality_mode="mixed",
    personality="assault",
    rounds=None,
):
    return {
        "level": "inferno-classic-local",
        "seed": 1,
        "t_on": True,
        "ct_on": True,
        "decision_on": decision_on,
        "difficulty": difficulty,
        "personality_mode": personality_mode,
        "personality": personality,
        "observation_mode": "off",
        "local_avoidance_mode": "improved",
        "rounds": rounds or [],
    }


class AnalyzeR66BTests(unittest.TestCase):
    def test_mixed_hash_reproduces_r66a_distribution(self):
        keys = list(MODULE.DEFAULT_ACTOR_KEYS)
        counts = {}
        for seed in (1, 2):
            for key in keys:
                name = MODULE.mixed_personality(seed, key)
                counts[name] = counts.get(name, 0) + 1
        self.assertEqual(counts, {"assault": 10, "cautious": 5, "cooperative": 3})

    def test_hash_distribution_reports_per_lineup_degeneracy(self):
        result = MODULE.hash_distribution(list(MODULE.DEFAULT_ACTOR_KEYS), 100)
        self.assertEqual(result["seeds"], 100)
        self.assertEqual(
            sum(result["totals"].values()),
            result["seeds"] * result["bots_per_lineup"],
        )
        self.assertGreater(result["lineups_with_all_three"], 0)
        self.assertLess(result["lineups_with_all_three"], result["seeds"])
        missing = [str(seed) for seed in result["example_missing_one_seeds"]]
        self.assertIn("7", missing)
        self.assertEqual(
            sum(result["lineup_type_count_histogram"].values()), result["seeds"]
        )

    def test_difficulty_groups_and_bootstrap_contrast(self):
        easy_bots = [_bot("T1", "assault", 10, 5, 100, 1, 1, 4)]
        normal_bots = [_bot("T1", "assault", 20, 14, 180, 2, 1, 4)]
        reports = [
            _report(
                "easy",
                rounds=[_round(easy_bots), _round(easy_bots, planted=False)],
            ),
            _report("normal", rounds=[_round(normal_bots), _round(normal_bots)]),
            _report(
                "easy",
                decision_on=False,
                rounds=[_round(easy_bots)],
            ),
            _report(
                "normal",
                decision_on=False,
                rounds=[_round(normal_bots)],
            ),
        ]
        analysis = MODULE.analyze_difficulty(reports)
        on_groups = analysis["groups"]["on"]
        self.assertEqual(on_groups["easy"]["overall"]["rounds"], 2)
        self.assertEqual(on_groups["easy"]["overall"]["planted_rate"], 0.5)
        self.assertEqual(on_groups["normal"]["overall"]["rounds"], 2)
        contrast = next(
            item
            for item in analysis["contrasts"]
            if item["decision"] == "on"
            and item["first"] == "easy"
            and item["second"] == "normal"
        )
        damage = contrast["metrics"]["damage"]
        self.assertEqual(damage["first_mean"], 100.0)
        self.assertEqual(damage["second_mean"], 180.0)
        self.assertEqual(damage["delta_second_minus_first"], 80.0)
        self.assertLessEqual(damage["ci95_low"], 80.0)
        self.assertGreaterEqual(damage["ci95_high"], 80.0)
        self.assertIn("off", analysis["groups"])

    def test_personality_groups_include_support_and_bot_metrics(self):
        fixed_bot = _bot(
            "T1",
            "cooperative",
            10,
            6,
            120,
            1,
            support=30,
            support_fight=10,
            role_total=40,
        )
        mixed_bots = [
            _bot("T1", "assault", 20, 10, 200, 2, support=5, role_total=40),
            _bot("T2", "cooperative", 8, 4, 80, 1, support=30, role_total=40),
        ]
        dead_bot = _bot("T2", "cooperative", 0, 0, 0, 0)
        dead_bot["alive"] = False
        dead_bot.pop("perception_scans")
        dead_bot.pop("route_replans")
        dead_bot.pop("plan_stale_count")
        dead_bot["behavior_switches"] = 0
        dead_bot["decision_switches"] = 0
        dead_bot["execution_failures"] = {}
        dead_bot["execution_successes"] = 0
        reports = [
            _report(
                personality_mode="fixed",
                personality="cooperative",
                rounds=[_round([fixed_bot, dead_bot])],
            ),
            _report(personality_mode="off", rounds=[_round([fixed_bot])]),
            _report(personality_mode="mixed", rounds=[_round(mixed_bots)]),
        ]
        result = MODULE._collect_personality(reports)
        fixed = result["fixed_normal"]["cooperative"]["bots"]
        self.assertEqual(fixed["bots"], 2)
        self.assertEqual(fixed["counter_eligible_bots"], 1)
        self.assertEqual(fixed["counter_excluded_bots"], 1)
        self.assertEqual(fixed["support_share"], 0.75)
        self.assertEqual(fixed["support_per_bot"], 15.0)
        self.assertEqual(fixed["support_samples"], 30)
        self.assertEqual(fixed["support_fight_samples"], 10)
        self.assertEqual(fixed["support_fight_share"], 0.25)
        self.assertEqual(fixed["role_samples"], 40)
        self.assertEqual(fixed["execution_failures_per_bot"], 1.0)
        self.assertEqual(fixed["behavior_switches_per_bot"], 3.0)
        self.assertEqual(fixed["decision_switches_per_bot"], 1.0)
        self.assertEqual(fixed["plan_stale_per_bot"], 4.0)
        self.assertIn("neutral", result["fixed_normal"])
        mixed = result["mixed_normal"]
        self.assertEqual(mixed["rounds"], 1)
        self.assertEqual(mixed["bots"]["bots"], 2)
        by_personality = mixed["by_personality"]
        self.assertEqual(by_personality["assault"]["bots"]["damage_per_bot"], 200.0)
        self.assertEqual(by_personality["cooperative"]["bots"]["support_share"], 0.75)

    def test_mixed_distribution_observed_by_seed(self):
        bots = [
            _bot("T1", "assault", 1, 1, 10, 0),
            _bot("T2", "assault", 1, 1, 10, 0),
            _bot("T3", "cautious", 1, 1, 10, 0),
        ]
        bots[1]["profile"]["actor_key"] = ""
        reports = [
            _report(rounds=[_round(bots)]),
            _report(personality_mode="fixed", rounds=[_round(bots)]),
        ]
        result = MODULE.analyze_mixed_distribution(
            reports, list(MODULE.DEFAULT_ACTOR_KEYS), 10
        )
        observed = result["observed"]
        self.assertEqual(observed["unique_totals"]["assault"], 2)
        self.assertEqual(observed["unique_totals"]["cooperative"], 0)
        self.assertEqual(observed["by_seed"]["1"]["distinct_personalities"], 2)
        self.assertEqual(observed["bot_observations"], 3)
        self.assertEqual(result["hash_analysis"]["seeds"], 10)


if __name__ == "__main__":
    unittest.main()
