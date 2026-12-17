"""R62-G P2 behavior-selection helper tests + Godot env contract (skip if unavailable)."""

import os
from pathlib import Path
import subprocess
import sys
import unittest

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "ai"))

import behavior_rl  # noqa: E402


class BehaviorRLHelperTests(unittest.TestCase):
    def test_masked_logits_and_softmax_exclude_illegal_actions(self):
        allowed = [True, False, True, False, False, False, False, False]
        logits = np.arange(behavior_rl.ACTION_COUNT, dtype=np.float32)
        masked = behavior_rl.mask_logits_numpy(logits, allowed)
        self.assertTrue(np.isfinite(masked[0]))
        self.assertTrue(np.isneginf(masked[1]))
        probs = behavior_rl.masked_softmax_numpy(logits, allowed)
        self.assertAlmostEqual(float(probs.sum()), 1.0, places=5)
        self.assertEqual(float(probs[1]), 0.0)
        expected = np.exp([logits[0], logits[2]])
        expected = expected / expected.sum()
        self.assertAlmostEqual(float(probs[0]), float(expected[0]), places=5)
        self.assertAlmostEqual(float(probs[2]), float(expected[1]), places=5)

    def test_mask_requires_at_least_one_legal_action(self):
        with self.assertRaises(ValueError):
            behavior_rl.mask_logits_numpy(
                np.zeros(behavior_rl.ACTION_COUNT, dtype=np.float32),
                [False] * behavior_rl.ACTION_COUNT,
            )

    def test_validate_observation_rejects_shape_and_rule_violations(self):
        good = {
            "features": [0.0] * behavior_rl.FEATURE_DIM,
            "allowed": [True] * behavior_rl.ACTION_COUNT,
            "rule_action_index": 0,
        }
        behavior_rl.validate_observation(good)
        bad_dim = dict(good, features=[0.0] * (behavior_rl.FEATURE_DIM - 1))
        with self.assertRaises(ValueError):
            behavior_rl.validate_observation(bad_dim)
        bad_mask = dict(good, allowed=[False] * behavior_rl.ACTION_COUNT)
        with self.assertRaises(ValueError):
            behavior_rl.validate_observation(bad_mask)
        bad_rule = dict(
            good,
            allowed=[False, True] + [False] * (behavior_rl.ACTION_COUNT - 2),
            rule_action_index=0,
        )
        with self.assertRaises(ValueError):
            behavior_rl.validate_observation(bad_rule)
        bad_value = dict(good, features=[float("nan")] + [0.0] * 39)
        with self.assertRaises(ValueError):
            behavior_rl.validate_observation(bad_value)

    def test_legal_indices_and_summary(self):
        self.assertEqual(
            behavior_rl.legal_action_indices(
                [False, True, False, True, False, False, False, False]
            ),
            [1, 3],
        )
        rows = [
            {
                "success": True,
                "return": 10.0,
                "steps": 5,
                "progress": 1.0,
                "final_objective_distance": 0.5,
                "bot_dead": False,
                "enemy_killed": True,
                "illegal_actions": 0,
                "override_rejected_steps": 1,
                "decision_switches": 2,
                "bot_health": 80.0,
                "actions": {"objective": 4, "engage": 1},
            },
            {
                "success": False,
                "return": -4.0,
                "steps": 5,
                "progress": 0.2,
                "final_objective_distance": 7.0,
                "bot_dead": True,
                "enemy_killed": False,
                "illegal_actions": 1,
                "override_rejected_steps": 0,
                "decision_switches": 1,
                "bot_health": 0.0,
                "actions": {"objective": 5},
            },
        ]
        summary = behavior_rl.summarize_behavior_episodes(rows)
        self.assertEqual(summary["episodes"], 2)
        self.assertEqual(summary["success_rate"], 0.5)
        self.assertEqual(summary["mean_return"], 3.0)
        self.assertEqual(summary["illegal_action_rate"], 0.1)
        self.assertEqual(summary["override_rejected_rate"], 0.1)
        self.assertEqual(summary["action_distribution"]["objective"], 9)


class BehaviorEnvGodotTests(unittest.TestCase):
    def test_behavior_env_contract(self):
        candidates = [
            os.environ.get("GODOT_EXE", ""),
            os.environ.get("GODOT_BIN", ""),
            "D:/Godot/4.7.1/Godot_v4.7.1-stable_win64_console.exe",
        ]
        executable = next(
            (path for path in candidates if path and Path(path).is_file()), None
        )
        if executable is None:
            self.skipTest("Godot unavailable")
        result = subprocess.run(
            [
                executable,
                "--headless",
                "--fixed-fps",
                "60",
                "--path",
                str(ROOT),
                "--script",
                "tools/authoring/test_behavior_env.gd",
            ],
            capture_output=True,
            encoding="utf-8",
            errors="replace",
            timeout=180,
        )
        output = result.stdout + result.stderr
        self.assertEqual(result.returncode, 0, output)
        self.assertIn("BEHAVIOR_ENV_TEST_OK", output)
        self.assertIn("failures=0", output)


if __name__ == "__main__":
    unittest.main()
