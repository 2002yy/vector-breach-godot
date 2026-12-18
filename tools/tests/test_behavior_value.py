"""R63-A P2/P3 pure helper tests for behavior value diagnostics/correction."""

import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "ai"))

import behavior_value  # noqa: E402


def _obs(visible=False, ammo=1.0, health=1.0, report=False, target_distance=0.5):
    features = [0.0] * 40
    features[0] = 1.0 if visible else 0.0
    features[1] = target_distance
    features[2] = ammo
    features[3] = 0.5
    features[4] = health
    features[5] = 1.0 if health < 0.35 else 0.0
    features[14] = 1.0 if report else 0.0
    features[21] = 0.4
    features[22] = 1.0 if health < 0.35 else 0.0
    features[23] = health
    allowed_names = ["objective", "engage", "reload", "retreat", "investigate", "hold"]
    allowed = [name in allowed_names for name in behavior_value.ACTION_NAMES]
    for index, flag in enumerate(allowed):
        features[24 + index] = 1.0 if flag else 0.0
    scores = {
        "objective": 62.0,
        "engage": 55.0,
        "support": 46.0,
        "reload": 30.0,
        "retreat": 26.0,
        "save": 22.0,
        "investigate": 18.0,
        "hold": 8.0,
    }
    return {
        "features": features,
        "allowed": allowed,
        "rule_action": "objective",
        "rule_action_index": 0,
        "candidates": [
            {"action": name, "allowed": bool(allowed[index]), "score": scores[name]}
            for index, name in enumerate(behavior_value.ACTION_NAMES)
        ],
    }


def _obs_with_history(history):
    obs = _obs(visible=False)
    obs["history_features"] = list(history)
    return obs


class BehaviorValueHelperTests(unittest.TestCase):
    def test_rule_scores_only_include_legal_candidates(self):
        obs = _obs()
        scores = behavior_value.rule_candidate_scores(obs)
        self.assertEqual(scores["objective"], 62.0)
        self.assertNotIn("support", scores)
        self.assertNotIn("save", scores)

    def test_improved_rule_scores_are_contextual(self):
        hidden = behavior_value.improved_rule_scores(_obs(visible=False, report=False))
        self.assertLess(hidden["hold"], 0.0)
        self.assertGreaterEqual(hidden["objective"], 74.0)
        low_health = behavior_value.improved_rule_scores(
            _obs(visible=True, health=0.3, target_distance=0.2)
        )
        self.assertGreater(low_health["retreat"], 26.0)
        low_ammo = behavior_value.improved_rule_scores(
            _obs(visible=True, ammo=0.1, target_distance=0.4)
        )
        self.assertGreater(low_ammo["reload"], 30.0)
        support_obs = _obs(visible=False)
        support_obs["allowed"][2] = True
        support_obs["features"][10] = 1.0
        for row in support_obs["candidates"]:
            if row["action"] == "support":
                row["allowed"] = True
        self.assertGreater(
            behavior_value.improved_rule_scores(support_obs)["support"], 46.0
        )
        save_obs = _obs(visible=True, health=0.3, target_distance=0.2)
        save_obs["allowed"][5] = True
        save_obs["features"][13] = 1.0
        for row in save_obs["candidates"]:
            if row["action"] == "save":
                row["allowed"] = True
        self.assertGreater(behavior_value.improved_rule_scores(save_obs)["save"], 22.0)

    def test_value_network_forward_masks_illegal_actions_and_combines(self):
        # Identity-like 48 -> 2 -> 1 network where output = engage_onehot - 1.
        layers = [
            {
                "weight": [[0.0] * 48, [0.0] * 48],
                "bias": [0.0, 0.0],
            },
            {"weight": [[0.0, 1.0]], "bias": [0.0]},
        ]
        layers[0]["weight"][1][40 + 1] = 1.0
        policy = {"layers": layers}
        obs = _obs(visible=True)
        advantages = behavior_value.predict_advantages(policy, obs)
        self.assertAlmostEqual(float(advantages[1]), 1.0, places=4)
        self.assertAlmostEqual(float(advantages[0]), 0.0, places=4)
        self.assertLess(float(advantages[2]), -1e8)
        self.assertEqual(behavior_value.choose_network_value(obs, policy), 1)
        # Rule+correction: engage gets 55 + 5*1 = 60 < objective 62.
        self.assertEqual(
            behavior_value.choose_rule_plus_correction(obs, policy, 5.0), 0
        )
        # With weight 10: 55 + 10 = 65 > 62, engage should win.
        self.assertEqual(
            behavior_value.choose_rule_plus_correction(obs, policy, 10.0), 1
        )
        # Low-confidence fallback: margin 2.0 > advantage gap 1.0 -> rule.
        self.assertEqual(
            behavior_value.choose_rule_plus_correction_fallback(
                obs, policy, 10.0, confidence_margin=2.0
            ),
            0,
        )
        self.assertEqual(
            behavior_value.choose_rule_plus_correction_fallback(
                obs, policy, 10.0, confidence_margin=0.5
            ),
            1,
        )

    def test_normalized_value_policy_is_applied(self):
        layers = [
            {"weight": [[0.0] * 48], "bias": [0.0]},
        ]
        layers[0]["weight"][0][0] = 1.0
        policy = {
            "layers": layers,
            "normalization": {"mean": [1.0] * 48, "std": [2.0] * 48},
        }
        obs = _obs()
        obs["features"][0] = 1.0
        # Feature 0 = 1 with mean 1/std 2 -> normalized 0.
        value = behavior_value.predict_value(
            policy, behavior_value.value_inputs(obs, 0)
        )
        self.assertAlmostEqual(float(value[0]), 0.0, places=5)
        obs["features"][0] = 3.0
        value = behavior_value.predict_value(
            policy, behavior_value.value_inputs(obs, 0)
        )
        self.assertAlmostEqual(float(value[0]), 1.0, places=5)

    def test_sequential_history_input_layout_and_model_dim_detection(self):
        history = [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8]
        obs = _obs_with_history(history)
        base = behavior_value.value_inputs(obs, 0)
        sequential = behavior_value.value_inputs(obs, 0, 56)
        self.assertEqual(base.shape, (48,))
        self.assertEqual(sequential.shape, (56,))
        for actual, expected in zip(
            sequential[:40].tolist(), [float(v) for v in obs["features"]], strict=True
        ):
            self.assertAlmostEqual(actual, expected, places=5)
        for actual, expected in zip(sequential[40:48].tolist(), history, strict=True):
            self.assertAlmostEqual(actual, expected, places=5)
        self.assertEqual(float(sequential[48 + 1]), 0.0)
        self.assertAlmostEqual(float(behavior_value.value_inputs(obs, 1, 56)[49]), 1.0)
        # Sequential policy (56 -> 2 -> 1) that outputs action-agnostic history[4].
        layers = [
            {"weight": [[0.0] * 56, [0.0] * 56], "bias": [0.0, 0.0]},
            {"weight": [[1.0, 0.0]], "bias": [0.0]},
        ]
        layers[0]["weight"][0][40 + 4] = 1.0
        policy = {"layers": layers, "input_dim": 56}
        self.assertEqual(behavior_value.policy_input_dim(policy), 56)
        advantages = behavior_value.predict_advantages(policy, obs)
        self.assertAlmostEqual(float(advantages[0]), 0.5, places=5)
        self.assertLess(float(advantages[2]), -1e8)
        obs2 = dict(obs)
        obs2["allowed"] = [True, True, True, True, True, True, True, True]
        obs2["candidates"] = [
            {
                "action": name,
                "allowed": True,
                "score": 62.0 if name == "objective" else 55.0,
            }
            for name in behavior_value.ACTION_NAMES
        ]
        obs2["rule_action"] = "objective"
        obs2["rule_action_index"] = 0
        self.assertEqual(
            behavior_value.choose_for_selector(obs2, policy, "network_value", 5.0), 0
        )
        self.assertEqual(
            behavior_value.choose_for_selector(obs2, policy, "rule_plus_learning", 5.0),
            0,
        )
        with self.assertRaises(ValueError):
            behavior_value.choose_for_selector(obs2, policy, "unknown", 5.0)


if __name__ == "__main__":
    unittest.main()
