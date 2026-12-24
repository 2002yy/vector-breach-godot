import importlib.util
import unittest
from pathlib import Path

SPEC = importlib.util.spec_from_file_location(
    "analyze_r66_experience",
    Path(__file__).parents[1] / "ai/analyze_r66_experience.py",
)
assert SPEC and SPEC.loader
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


def _report():
    return {
        "level": "dustline-depths",
        "seed": 1,
        "t_on": True,
        "ct_on": True,
        "decision_on": True,
        "difficulty": "hard",
        "personality_mode": "mixed",
        "personality": "assault",
        "observation_mode": "off",
        "local_avoidance_mode": "improved",
    }


def _round():
    return {
        "winner": "T",
        "reason": "BOMB EXPLODED",
        "planted": True,
        "bomb_site": "B",
        "frame_stats": {"frames": 6000, "p95_ms": 7.0, "p99_ms": 10.0},
        "combat": {
            "shots": 40,
            "hits": 20,
            "hitting_shots": 18,
            "damage": 400,
            "kills": 4,
            "headshots": 2,
        },
        "view_continuity": {
            "samples": 100,
            "mean_abs_turn_rate": 1.0,
            "max_abs_turn_rate": 6.0,
            "fixation_fraction": 0.4,
            "direction_reversals_per_second": 0.8,
        },
        "team_diagnostics": {
            "samples": 100,
            "order_active_samples": 50,
            "order_conflict_samples": 0,
            "support_fight_samples": 5,
            "carrier_conflict_samples": 0,
        },
        "bots": [
            {
                "name": "T1",
                "team": "T",
                "alive": True,
                "profile": {"personality": "assault"},
                "combat": {
                    "shots": 20,
                    "hits": 12,
                    "damage": 240,
                    "kills": 3,
                    "headshots": 2,
                },
                "execution_failures": {"blocked": 1, "plan_stale": 2},
            },
            {
                "name": "T2",
                "team": "T",
                "alive": False,
                "profile": {"personality": "cautious"},
                "combat": {
                    "shots": 20,
                    "hits": 8,
                    "damage": 160,
                    "kills": 1,
                    "headshots": 0,
                },
                "execution_failures": {},
            },
        ],
    }


class AnalyzeR66ExperienceTests(unittest.TestCase):
    def test_round_metrics_duration_combat_and_profile(self):
        row = MODULE._round_row(_report(), _round())
        self.assertEqual(row["duration_seconds"], 100.0)
        self.assertEqual(row["accuracy"], 0.5)
        self.assertEqual(row["execution_failures"], 1)
        self.assertEqual(row["by_profile"]["assault"]["kills"], 3)
        self.assertEqual(row["by_profile"]["cautious"]["shots"], 20)
        summary = MODULE._aggregate([row])
        self.assertEqual(summary["planted_rate"], 1.0)
        self.assertEqual(summary["combat_per_round"]["accuracy"], 0.5)
        self.assertEqual(summary["by_profile"]["cautious"]["alive_bots"], 0)
        self.assertEqual(summary["by_profile"]["cautious"]["kills_per_bot"], 1.0)
        self.assertEqual(summary["team"]["conflict_samples"], 0)

    def test_config_group_separates_difficulty(self):
        base = _report()
        keys = {
            MODULE._config_key(base),
            MODULE._config_key(dict(base, difficulty="easy")),
            MODULE._config_key(dict(base, t_on=False, ct_on=False, decision_on=False)),
            MODULE._config_key(dict(base, weapon_preference=["smg", "rifle"])),
        }
        self.assertEqual(len(keys), 4)
        labels = {MODULE._config_label(key) for key in keys}
        self.assertEqual(len(labels), 4)
        self.assertTrue(any("difficulty=hard|" in label for label in labels))
        self.assertTrue(any("team=--|decision=off|" in label for label in labels))
        self.assertTrue(any("|weapon=smg,rifle" in label for label in labels))
        self.assertEqual(
            MODULE._round_row(dict(base, weapon_preference=["SMG", "rifle"]), _round())[
                "weapon_preference"
            ],
            "smg,rifle",
        )


if __name__ == "__main__":
    unittest.main()
