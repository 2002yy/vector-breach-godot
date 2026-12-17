"""R63-C pure helper tests for intervention schedules and reporting."""

import random
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "ai"))

import collect_sequential_value  # noqa: E402
import diagnose_sequential_gap  # noqa: E402
import eval_sequential_value  # noqa: E402
import summarize_r63c  # noqa: E402
from behavior_value import ACTION_NAMES  # noqa: E402


def _obs():
    allowed = [True, False, True, False, True, False, True, True]
    base_scores = {
        "objective": 62.0,
        "engage": 55.0,
        "support": 46.0,
        "reload": 30.0,
        "retreat": 26.0,
        "save": 22.0,
        "investigate": 18.0,
        "hold": 8.0,
    }
    candidates = [
        {
            "action": name,
            "allowed": bool(allowed[index]),
            "score": base_scores[name],
        }
        for index, name in enumerate(ACTION_NAMES)
    ]
    features = [0.0] * 40
    features[4] = 1.0  # health_ratio
    features[23] = 1.0  # bot_health
    return {
        "features": features,
        "history_features": [0.0] * 8,
        "allowed": allowed,
        "candidates": candidates,
        "rule_action": "objective",
        "rule_action_index": 0,
    }


def _fake_obs(allowed):
    features = [0.0] * 40
    features[4] = 1.0
    features[23] = 1.0
    for index, flag in enumerate(allowed):
        features[24 + index] = 1.0 if flag else 0.0
    return {
        "features": features,
        "history_features": [0.0] * 8,
        "allowed": list(allowed),
        "candidates": [
            {
                "action": name,
                "allowed": bool(allowed[index]),
                "score": 62.0 if name == "objective" else 8.0,
            }
            for index, name in enumerate(ACTION_NAMES)
        ],
        "rule_action": "objective",
        "rule_action_index": 0,
    }


class _FakeSequentialClient:
    def __init__(self, observations):
        self.observations = observations
        self.actions = []
        self.step_index = 0

    def reset(self, seed, scenario, map_id, task_mode):
        self.step_index = 0
        return self.observations[0], {
            "objective_start_distance": 10.0,
            "task_start_distance": 10.0,
            "task_type": "objective",
            "seed": seed,
            "scenario": scenario,
            "map_id": map_id,
        }

    def step(self, action):
        self.actions.append(int(action))
        current = self.observations[self.step_index]
        self.step_index += 1
        next_obs = self.observations[min(self.step_index, len(self.observations) - 1)]
        terminated = self.step_index >= len(self.observations) - 1
        info = {
            "action_name": ACTION_NAMES[action]
            if action >= 0
            else str(current["rule_action"]),
            "rule_action": str(current["rule_action"]),
            "executed_action": ACTION_NAMES[action]
            if action >= 0
            else str(current["rule_action"]),
            "reward_components": {"progress": 0.1},
            "task_progress_delta": 0.1,
            "intel_freshness": 0.0,
            "bot_health": 100.0,
            "task_success": terminated,
            "objective_reached": terminated,
            "bot_dead": False,
            "enemy_killed": False,
            "illegal_action": False,
        }
        return next_obs, 0.1, terminated, False, info


class R63CToolHelperTests(unittest.TestCase):
    def test_schedule_intervention_counts(self):
        policy = {
            "input_dim": 56,
            "layers": [
                {"weight": [[0.0] * 56], "bias": [0.0]},
            ],
        }
        obs = _obs()
        rng = random.Random(1)
        # single_first: only step 0 returns an action, later steps use rule -1.
        self.assertGreaterEqual(
            eval_sequential_value.choose_step_action(
                obs, policy, "network_value", "single_first", 0, 5.0, 1.0, rng
            ),
            0,
        )
        self.assertEqual(
            eval_sequential_value.choose_step_action(
                obs, policy, "network_value", "single_first", 1, 5.0, 1.0, rng
            ),
            -1,
        )
        # periodic_2 intervenes on even steps only; periodic_3 on multiples of 3.
        for schedule, period in (("periodic_2", 2), ("periodic_3", 3)):
            for step_index in range(7):
                action = eval_sequential_value.choose_step_action(
                    obs,
                    policy,
                    "network_value",
                    schedule,
                    step_index,
                    5.0,
                    1.0,
                    rng,
                )
                if step_index % period == 0:
                    self.assertGreaterEqual(action, 0)
                else:
                    self.assertEqual(action, -1)
        # continuous always intervenes.
        self.assertGreaterEqual(
            eval_sequential_value.choose_step_action(
                obs, policy, "network_value", "continuous", 5, 5.0, 1.0, rng
            ),
            0,
        )

    def test_key_event_intervention_triggers_and_stays_quiet_otherwise(self):
        policy = {
            "input_dim": 56,
            "layers": [{"weight": [[0.0] * 56], "bias": [0.0]}],
        }
        obs = _obs()
        rng = random.Random(1)
        # Step 0 is a key decision point.
        self.assertTrue(eval_sequential_value.is_key_event(obs, 0))
        self.assertGreaterEqual(
            eval_sequential_value.choose_step_action(
                obs, policy, "rule_plus_learning", "key_event", 0, 5.0, 1.0, rng
            ),
            0,
        )
        # Unchanged healthy state with no history/rule change stays with rule.
        self.assertFalse(
            eval_sequential_value.is_key_event(
                obs,
                3,
                prev_allowed=obs["allowed"],
                prev_health=1.0,
                prev_rule_index=0,
            )
        )
        self.assertEqual(
            eval_sequential_value.choose_step_action(
                obs,
                policy,
                "rule_plus_learning",
                "key_event",
                3,
                5.0,
                1.0,
                rng,
                prev_allowed=obs["allowed"],
                prev_health=1.0,
                prev_rule_index=0,
            ),
            -1,
        )
        # Mask change, health drop, stalled progress, hold run, fresh intel and
        # rule change each trigger intervention.
        changed_mask = [True, True, True, False, True, False, True, True]
        self.assertFalse(
            eval_sequential_value.is_key_event(
                obs,
                3,
                prev_allowed=obs["allowed"],
                prev_health=1.0,
                prev_rule_index=0,
            )
        )
        self.assertTrue(
            eval_sequential_value.is_key_event(
                dict(obs, allowed=changed_mask),
                3,
                prev_allowed=obs["allowed"],
                prev_health=1.0,
                prev_rule_index=0,
            )
        )
        damaged_features = list(obs["features"])
        damaged_features[23] = 0.9
        self.assertTrue(
            eval_sequential_value.is_key_event(
                dict(obs, features=damaged_features),
                3,
                prev_allowed=obs["allowed"],
                prev_health=1.0,
                prev_rule_index=0,
            )
        )
        for history_index in (3, 5, 6, 7):
            history = [0.0] * 8
            history[history_index] = 0.8 if history_index == 6 else 0.2
            self.assertTrue(
                eval_sequential_value.is_key_event(
                    dict(obs, history_features=history),
                    3,
                    prev_allowed=obs["allowed"],
                    prev_health=1.0,
                    prev_rule_index=0,
                )
            )
        self.assertTrue(
            eval_sequential_value.is_key_event(
                obs,
                3,
                prev_allowed=obs["allowed"],
                prev_health=1.0,
                prev_rule_index=1,
            )
        )

    def test_diagnose_schedule_helpers(self):
        obs = _obs()
        policy = {
            "input_dim": 56,
            "layers": [{"weight": [[0.0] * 56], "bias": [0.0]}],
        }
        rng = random.Random(1)
        action, intervened = diagnose_sequential_gap.select_scheduled_action(
            obs, policy, "rule_plus_learning", "rule", 0, 5.0, 1.0, rng
        )
        self.assertEqual(action, -1)
        self.assertFalse(intervened)
        action, intervened = diagnose_sequential_gap.select_scheduled_action(
            obs, policy, "rule_plus_learning", "single_first", 0, 5.0, 1.0, rng
        )
        self.assertTrue(intervened)
        self.assertGreaterEqual(action, 0)
        action, intervened = diagnose_sequential_gap.select_scheduled_action(
            obs, policy, "rule_plus_learning", "single_first", 1, 5.0, 1.0, rng
        )
        self.assertEqual(action, -1)
        self.assertFalse(intervened)
        action, intervened = diagnose_sequential_gap.select_scheduled_action(
            obs, None, "improved_rule", "continuous", 0, 5.0, 1.0, rng
        )
        self.assertTrue(intervened)
        self.assertEqual(ACTION_NAMES[action], "objective")

    def test_sequential_state_selection_natural_share_and_dedupe(self):
        def fake_state(scenario, seed, step_index=2, repeat=False, loss=True):
            features = [0.0] * 40
            features[0] = float(step_index)
            allowed = [True, False, False, False, False, False, False, True]
            return {
                "map_id": "arena_a",
                "scenario": scenario,
                "seed": seed,
                "source": "rule",
                "step_index": step_index,
                "obs": {
                    "features": features,
                    "history_features": [0.0] * 8,
                    "allowed": allowed,
                },
                "repeat_action": repeat,
                "hold_run": repeat,
                "stalled": repeat,
                "differs_from_rule": False,
                "mask_changed": False,
                "low_health": False,
                "intel_fresh": False,
                "episode_loss": loss,
            }

        pool = []
        for seed in range(12):
            pool.append(fake_state("dynamic_mix", seed, step_index=1, repeat=True))
            pool.append(fake_state("save_gun", seed, step_index=1, repeat=False))
            # Initial-state controls and duplicate observation signature.
            pool.append(fake_state("save_gun", seed, step_index=0, repeat=False))
        pool.append(pool[0])
        selected = collect_sequential_value.select_states(pool, 10, 0.5)
        self.assertEqual(len(selected), 10)
        natural = [state for state in selected if state["is_natural"]]
        controlled = [state for state in selected if not state["is_natural"]]
        self.assertEqual(len(natural), 5)
        self.assertEqual(len(controlled), 5)
        self.assertGreaterEqual(
            sum(1 for state in selected if int(state["step_index"]) > 0), 8
        )
        signatures = [
            (
                state["scenario"],
                state["seed"],
                state["step_index"],
                tuple(state["obs"]["features"]),
            )
            for state in selected
        ]
        self.assertEqual(len(signatures), len(set(signatures)))

    def test_key_event_episode_compares_consecutive_states(self):
        allowed_a = [True, False, False, False, False, False, False, True]
        allowed_b = [True, False, True, False, False, False, False, True]
        observations = [
            _fake_obs(allowed_a),
            _fake_obs(allowed_a),
            _fake_obs(allowed_b),
            _fake_obs(allowed_b),
        ]
        client = _FakeSequentialClient(observations)
        policy = {
            "input_dim": 56,
            "layers": [{"weight": [[0.0] * 56], "bias": [0.0]}],
        }
        row = eval_sequential_value.run_episode(
            client,
            "test:key_event",
            seed=1,
            scenario="dynamic_mix",
            map_id="arena_a",
            task_mode="scenario",
            policy=policy,
            selector="rule_plus_learning",
            schedule="key_event",
            correction_weight=5.0,
            confidence_margin=1.0,
            rng=random.Random(1),
        )
        # Step 0 (initial) and step 2 (mask changed from previous state) intervene;
        # step 1 is unchanged so it falls back to rule (-1).
        self.assertEqual(len(client.actions), 3)
        self.assertGreaterEqual(client.actions[0], 0)
        self.assertEqual(client.actions[1], -1)
        self.assertGreaterEqual(client.actions[2], 0)
        self.assertEqual(row["interventions"], 2)

    def test_summarize_model_groups(self):
        self.assertEqual(
            summarize_r63c.model_group(
                "r63b_s0", {"feature_set": "base", "target_key": "advantage_vs_rule"}
            ),
            "single_step",
        )
        self.assertEqual(
            summarize_r63c.model_group(
                "r63c_seq_s0",
                {
                    "feature_set": "sequential",
                    "target_key": "advantage_vs_rule_policy",
                },
            ),
            "sequential_history",
        )


if __name__ == "__main__":
    unittest.main()
