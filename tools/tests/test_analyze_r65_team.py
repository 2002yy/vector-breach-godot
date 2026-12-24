import importlib.util
import unittest
from pathlib import Path

SPEC = importlib.util.spec_from_file_location(
    "analyze_r65_team", Path(__file__).parents[1] / "ai/analyze_r65_team.py"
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
        "difficulty": "normal",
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
        "frame_stats": {"p95_ms": 7.5},
        "bots": [
            {
                "name": "T1",
                "team": "T",
                "profile": {"personality": "assault", "teamwork": 0.3},
                "team_order_active_samples": 10,
                "order_conflict_samples": 2,
                "execution_failures": {"blocked": 1, "plan_stale": 3},
            },
            {
                "name": "CT1",
                "team": "CT",
                "profile": {"personality": "cooperative", "teamwork": 0.9},
                "team_order_active_samples": 8,
                "order_conflict_samples": 0,
                "execution_failures": {},
            },
        ],
        "team_diagnostics": {
            "order_active_samples": 18,
            "order_conflict_samples": 2,
            "order_role_mismatch_samples": 1,
            "order_site_mismatch_samples": 1,
            "order_target_mismatch_samples": 0,
            "carrier_conflict_samples": 0,
            "carrier_without_plant_order_samples": 0,
            "order_unsynced_samples": 0,
            "order_inactive_samples": 0,
            "support_fight_samples": 3,
            "plans": {
                "T": {
                    "version_changes": 2,
                    "changes_after_plant": 1,
                    "min_change_interval": 4.0,
                    "reason_counts": {"support_fight": 1, "scouted_switch:B": 1},
                    "changes": [],
                },
                "CT": {
                    "version_changes": 3,
                    "changes_after_plant": 1,
                    "min_change_interval": 2.0,
                    "reason_counts": {"retake": 1},
                    "changes": [],
                },
            },
            "plant_transition": {
                "planted": True,
                "plant_at": 60.0,
                "plant_site": "B",
                "ct_first_retake_at": 60.1,
                "ct_retake_count": 2,
                "ct_save_count": 1,
            },
        },
    }


class AnalyzeR65TeamTests(unittest.TestCase):
    def test_round_metrics_and_aggregate(self):
        row = MODULE._round_metrics(_report(), _round())
        self.assertEqual(row["plan_changes"], {"T": 2, "CT": 3})
        self.assertEqual(row["plan_changes_after_plant"], {"T": 1, "CT": 1})
        self.assertEqual(row["execution_failures"], 1)
        self.assertAlmostEqual(row["conflict_rate"], 0.111)
        self.assertAlmostEqual(row["plants"]["plant_to_retake_seconds"], 0.1)
        summary = MODULE._aggregate([row])
        self.assertEqual(summary["rounds"], 1)
        self.assertEqual(summary["total_plan_changes"], {"T": 2, "CT": 3})
        self.assertEqual(summary["post_plant_plan_changes"], {"T": 1, "CT": 1})
        self.assertEqual(summary["plant_transitions"]["ct_retake_within_2s"], 1)
        self.assertEqual(summary["plant_transitions"]["planted_rounds"], 1)
        self.assertAlmostEqual(
            summary["by_personality"]["assault"]["conflict_rate"], 0.2
        )
        self.assertEqual(
            summary["by_personality"]["cooperative"]["conflict_samples"], 0
        )

    def test_missing_ct_transition_is_not_counted_as_fast_retake(self):
        data = _round()
        data["team_diagnostics"]["plant_transition"].update(
            {"ct_first_retake_at": -1.0, "ct_retake_count": 0, "ct_save_count": 0}
        )
        row = MODULE._round_metrics(_report(), data)
        summary = MODULE._aggregate([row])
        self.assertEqual(summary["plant_transitions"]["ct_retake_within_2s"], 0)
        self.assertIsNone(summary["plant_transitions"]["mean_plant_to_retake_seconds"])

    def test_config_group_preserves_team_enablement_and_difficulty(self):
        base = _report()
        variants = [
            base,
            dict(base, t_on=False, ct_on=True),
            dict(base, t_on=False, ct_on=False),
            dict(base, difficulty="easy"),
        ]
        keys = {MODULE._config_key(report) for report in variants}
        self.assertEqual(len(keys), 4)
        labels = {MODULE._config_label(key) for key in keys}
        self.assertEqual(len(labels), 4)
        self.assertTrue(any("team=TCT|" in label for label in labels))
        self.assertTrue(any("team=-CT|" in label for label in labels))
        self.assertTrue(any("difficulty=easy|" in label for label in labels))
        row = MODULE._round_metrics(dict(base, t_on=False, difficulty="hard"), _round())
        self.assertFalse(row["t_on"])
        self.assertEqual(row["difficulty"], "hard")

    def test_dead_bot_order_stats_are_aggregated(self):
        data = _round()
        data["bots"].append(
            {
                "name": "T2",
                "team": "T",
                "alive": False,
                "profile": {"personality": "assault", "teamwork": 0.4},
                "team_order_active_samples": 6,
                "order_conflict_samples": 0,
                "execution_failures": {},
            }
        )
        row = MODULE._round_metrics(_report(), data)
        self.assertEqual(len(row["bot_orders"]), 3)
        summary = MODULE._aggregate([row])
        self.assertEqual(summary["by_personality"]["assault"]["active_samples"], 16)
        self.assertEqual(summary["by_personality"]["assault"]["conflict_samples"], 2)


if __name__ == "__main__":
    unittest.main()
