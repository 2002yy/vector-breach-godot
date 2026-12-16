"""R62-D P0 regressions: probe features, truncation bootstrap, metrics, curriculum."""

import sys
import unittest
from collections import Counter
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "ai"))

import move_schema  # noqa: E402
import rl_metrics  # noqa: E402


def _legal_with_probes(probes):
    return {
        "map_id": "movement-arena",
        "self": {
            "team": "T",
            "alive": True,
            "position": [1.0, 1.0, 2.0],
            "velocity": [0.0, 0.0, 0.0],
            "yaw": 0.0,
            "health": 100,
            "max_health": 100,
            "crouching": False,
            "walking": False,
            "weapon_id": "pistol",
            "ammo_ratio": 1.0,
            "reserve_ratio": 1.0,
            "bomb_carrier": False,
            "defuse_kit": False,
        },
        "teammates": [],
        "perception": {
            "visible": False,
            "enemy_visible_position": None,
            "target_distance": None,
            "visible_seconds": 0.0,
            "lost_sight_seconds": 999.0,
            "has_last_known": False,
            "last_known_position": None,
            "heard_seconds": 999.0,
            "damage_seconds": 999.0,
            "damage_position": None,
            "danger_events": [],
            "teammate_reports": [],
        },
        "map_semantics": {
            "space_class": "room",
            "openness": 0.5,
            "width": 4.0,
            "nav_degree": 2,
            "junction": False,
            "look_yaw": 0.0,
            "cover_near": False,
            "transitioned": False,
        },
        "obstacle_probes": probes,
        "task": {
            "state": "OBJECTIVE",
            "objective_role": "move_to_goal",
            "objective_target": [8.0, 0.0, 8.0],
            "bomb_carrier": False,
            "decision_action": "objective",
            "decision_intent": "objective",
            "executed_action": "objective",
            "utility_decisions": True,
            "team_order_active": True,
            "team_order_role": "move_to_goal",
            "team_order_site": "A",
            "team_order_target": [8.0, 0.0, 8.0],
            "team_order_version": 1,
        },
    }


class ProbeFeatureTests(unittest.TestCase):
    def test_training_features_append_normalized_probe_distances(self):
        probes = [0.0, 0.75, 1.5, 3.0, 0.5, 1.0, 2.0, 2.5]
        legal = _legal_with_probes(probes)
        move_schema.validate_legal(legal)
        base = move_schema.extract_features(legal)
        training = move_schema.extract_training_features(legal)
        self.assertEqual(len(base), move_schema.FEATURE_DIM)
        self.assertEqual(len(training), move_schema.TRAINING_FEATURE_DIM)
        self.assertEqual(training[: move_schema.FEATURE_DIM], base)
        expected = [value / move_schema.PROBE_RANGE for value in probes]
        for left, right in zip(training[move_schema.FEATURE_DIM :], expected):
            self.assertAlmostEqual(left, right, places=6)

    def test_probe_validation_rejects_bad_shape(self):
        bad_length = _legal_with_probes([1.0, 2.0])
        with self.assertRaises(ValueError):
            move_schema.validate_legal(bad_length)
        bad_type = _legal_with_probes([1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, "x"])
        with self.assertRaises(ValueError):
            move_schema.validate_legal(bad_type)


class PpoBootstrapTests(unittest.TestCase):
    def test_truncated_step_bootstraps_without_chaining_next_episode(self):
        rewards = np.array([[1.0]], dtype=np.float32)
        values = np.array([[0.5]], dtype=np.float32)
        terminated = np.array([[0.0]], dtype=np.float32)
        truncated = np.array([[1.0]], dtype=np.float32)
        boot = np.array([[2.0]], dtype=np.float32)
        last_values = np.array([99.0], dtype=np.float32)
        advantages, returns = rl_metrics.compute_gae(
            rewards,
            values,
            terminated,
            truncated,
            boot,
            last_values,
            gamma=0.9,
            gae_lambda=0.95,
        )
        expected_advantage = 1.0 + 0.9 * 2.0 - 0.5
        self.assertAlmostEqual(float(advantages[0, 0]), expected_advantage, places=5)
        self.assertAlmostEqual(float(returns[0, 0]), expected_advantage + 0.5, places=5)

    def test_terminated_step_has_no_bootstrap(self):
        rewards = np.array([[1.0]], dtype=np.float32)
        values = np.array([[0.5]], dtype=np.float32)
        terminated = np.array([[1.0]], dtype=np.float32)
        truncated = np.array([[0.0]], dtype=np.float32)
        boot = np.array([[2.0]], dtype=np.float32)
        last_values = np.array([99.0], dtype=np.float32)
        advantages, returns = rl_metrics.compute_gae(
            rewards,
            values,
            terminated,
            truncated,
            boot,
            last_values,
            gamma=0.9,
            gae_lambda=0.95,
        )
        self.assertAlmostEqual(float(advantages[0, 0]), 0.5, places=5)
        self.assertAlmostEqual(float(returns[0, 0]), 1.0, places=5)

    def test_truncation_breaks_gae_chain_but_mid_rollout_chains(self):
        rewards = np.array([[0.0], [0.0]], dtype=np.float32)
        values = np.array([[0.5], [0.5]], dtype=np.float32)
        # First step truncated -> its advantage must not include second step.
        terminated = np.array([[0.0], [1.0]], dtype=np.float32)
        truncated = np.array([[1.0], [0.0]], dtype=np.float32)
        boot = np.array([[1.0], [0.0]], dtype=np.float32)
        last_values = np.array([0.0], dtype=np.float32)
        advantages, _returns = rl_metrics.compute_gae(
            rewards,
            values,
            terminated,
            truncated,
            boot,
            last_values,
            gamma=0.9,
            gae_lambda=0.95,
        )
        # Step 1 (index 1) terminated: delta = 0 - 0.5 = -0.5.
        self.assertAlmostEqual(float(advantages[1, 0]), -0.5, places=5)
        # Step 0 truncated: delta = 0 + 0.9*1.0 - 0.5 = 0.4, chain stop.
        self.assertAlmostEqual(float(advantages[0, 0]), 0.4, places=5)

    def test_mid_rollout_nonterminal_chain_uses_next_value(self):
        rewards = np.array([[0.0], [1.0]], dtype=np.float32)
        values = np.array([[0.5], [0.5]], dtype=np.float32)
        terminated = np.array([[0.0], [1.0]], dtype=np.float32)
        truncated = np.array([[0.0], [0.0]], dtype=np.float32)
        boot = np.array([[0.0], [0.0]], dtype=np.float32)
        last_values = np.array([0.0], dtype=np.float32)
        advantages, _returns = rl_metrics.compute_gae(
            rewards, values, terminated, truncated, boot, last_values, 0.9, 0.95
        )
        delta_last = 1.0 - 0.5
        self.assertAlmostEqual(float(advantages[1, 0]), delta_last, places=5)
        delta_first = 0.0 + 0.9 * 0.5 - 0.5
        expected_first = delta_first + 0.9 * 0.95 * delta_last
        self.assertAlmostEqual(float(advantages[0, 0]), expected_first, places=5)


class MetricTests(unittest.TestCase):
    def test_staying_still_does_not_score_high_efficiency(self):
        record = rl_metrics.episode_metrics(
            success=False,
            episode_return=-1.2,
            steps=120,
            initial_distance=10.0,
            final_info={"distance": 10.0, "path_length": 1e-9, "truncated": True},
            blocked_steps=0,
            collision_steps=0,
            stay_actions=120,
            stationary_steps=120,
            actions=Counter({"0": 120}),
        )
        summary = rl_metrics.summarize_episodes([record])
        self.assertIsNone(record["efficiency"])
        self.assertEqual(summary["success_rate"], 0.0)
        self.assertEqual(summary["mean_path_efficiency_success"], 0.0)
        self.assertEqual(summary["mean_path_efficiency_failed_zero"], 0.0)
        self.assertEqual(summary["mean_progress"], 0.0)
        self.assertEqual(summary["stay_action_rate"], 1.0)
        self.assertEqual(summary["stationary_step_rate"], 1.0)

    def test_arrival_and_failure_are_reported_separately(self):
        arrived = rl_metrics.episode_metrics(
            success=True,
            episode_return=20.0,
            steps=20,
            initial_distance=10.0,
            final_info={"distance": 0.5, "path_length": 12.0, "truncated": False},
            blocked_steps=1,
            collision_steps=2,
            stay_actions=0,
            stationary_steps=0,
            actions=Counter({"17": 20}),
        )
        failed = rl_metrics.episode_metrics(
            success=False,
            episode_return=2.0,
            steps=120,
            initial_distance=10.0,
            final_info={"distance": 6.0, "path_length": 8.0, "truncated": True},
            blocked_steps=3,
            collision_steps=4,
            stay_actions=10,
            stationary_steps=20,
            actions=Counter({"17": 110, "0": 10}),
        )
        summary = rl_metrics.summarize_episodes([arrived, failed])
        self.assertEqual(summary["success_rate"], 0.5)
        self.assertAlmostEqual(
            summary["mean_path_efficiency_success"], 10.0 / 12.0, places=4
        )
        self.assertAlmostEqual(
            summary["mean_path_efficiency_failed_zero"], (10.0 / 12.0) / 2.0, places=4
        )
        self.assertAlmostEqual(summary["mean_progress"], (0.95 + 0.4) / 2.0, places=4)
        self.assertEqual(summary["blocked_steps_total"], 4)
        self.assertAlmostEqual(summary["blocked_step_rate"], 4 / 140.0, places=4)


class ModelScaleTests(unittest.TestCase):
    def test_mlp_parameter_counts_match_declared_scales(self):
        # 94-dim original口径 referenced by the planning table.
        self.assertEqual(rl_metrics.mlp_parameter_count(94, [96, 96], 33), 21633)
        self.assertEqual(rl_metrics.mlp_parameter_count(94, [256, 256], 33), 98593)
        self.assertEqual(rl_metrics.mlp_parameter_count(94, [512, 512], 33), 328225)
        # 102-dim R62-D training feature口径 used by the experiment.
        self.assertEqual(rl_metrics.mlp_parameter_count(102, [96, 96], 33), 22401)
        self.assertEqual(rl_metrics.mlp_parameter_count(102, [256, 256], 33), 100641)
        self.assertEqual(rl_metrics.mlp_parameter_count(102, [512, 512], 33), 332321)


class CurriculumTests(unittest.TestCase):
    def test_staged_curriculum_spends_increasing_budget_per_level(self):
        levels = ["L0", "L1", "L2", "L3"]
        self.assertEqual(
            rl_metrics.stage_level_for_progress(levels, "staged", 0.0, 0), "L0"
        )
        self.assertEqual(
            rl_metrics.stage_level_for_progress(levels, "staged", 0.05, 1), "L0"
        )
        self.assertEqual(
            rl_metrics.stage_level_for_progress(levels, "staged", 0.15, 2), "L1"
        )
        self.assertEqual(
            rl_metrics.stage_level_for_progress(levels, "staged", 0.35, 3), "L2"
        )
        self.assertEqual(
            rl_metrics.stage_level_for_progress(levels, "staged", 0.80, 4), "L3"
        )

    def test_uniform_mix_cycles_levels(self):
        levels = ["L0", "L1", "L2", "L3"]
        picked = [
            rl_metrics.stage_level_for_progress(levels, "uniform", 0.0, index)
            for index in range(8)
        ]
        self.assertEqual(picked, ["L0", "L1", "L2", "L3", "L0", "L1", "L2", "L3"])


if __name__ == "__main__":
    unittest.main()
