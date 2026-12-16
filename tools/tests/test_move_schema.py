"""R62-B movement schema, action space and hidden-enemy leakage guards."""

import math
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "ai"))

import move_schema  # noqa: E402


class MoveSchemaTests(unittest.TestCase):
    def test_action_space_round_trip(self):
        self.assertEqual(move_schema.ACTION_COUNT, 33)
        self.assertEqual(move_schema.encode_action([0.0, 0.0], 0.0, 5.4)["action"], 0)
        for sector in range(16):
            theta = math.tau * sector / 16
            direction = [math.sin(theta), math.cos(theta)]
            slow = move_schema.encode_action(direction, 2.0, 5.4)
            fast = move_schema.encode_action(direction, 5.4, 5.4)
            self.assertEqual(slow["action"], 1 + sector * 2 + 0)
            self.assertEqual(fast["action"], 1 + sector * 2 + 1)
            decoded = move_schema.decode_action(fast["action"])
            self.assertEqual(decoded["sector"], sector)
            self.assertFalse(decoded["stay"])
        self.assertTrue(move_schema.decode_action(0)["stay"])

    def test_legal_feature_dimension_and_oracle_invariance(self):
        legal = {
            "map_id": "gatehouse",
            "self": {
                "team": "T", "alive": True, "position": [1.0, 1.0, 2.0],
                "velocity": [0.5, 0.0, -0.5], "yaw": 0.4, "health": 80,
                "max_health": 100, "crouching": False, "walking": True,
                "weapon_id": "rifle", "ammo_ratio": 0.5, "reserve_ratio": 0.5,
                "bomb_carrier": False, "defuse_kit": False,
            },
            "teammates": [{
                "name": "ALLY", "position": [3.0, 1.0, 2.0],
                "velocity": [0.0, 0.0, 0.0], "yaw": 0.0, "alive": True,
            }],
            "perception": {
                "visible": False, "enemy_visible_position": None,
                "target_distance": None, "visible_seconds": 0.0,
                "lost_sight_seconds": 3.0, "has_last_known": False,
                "last_known_position": None, "heard_seconds": 999.0,
                "damage_seconds": 999.0, "damage_position": None,
                "danger_events": [], "teammate_reports": [],
            },
            "map_semantics": {
                "space_class": "corridor", "openness": 0.5, "width": 2.0,
                "nav_degree": 2, "junction": False, "look_yaw": 0.0,
                "cover_near": True, "transitioned": False,
            },
            "task": {
                "state": "OBJECTIVE", "objective_role": "plant",
                "objective_target": [0.0, 1.0, -10.0], "bomb_carrier": True,
                "decision_action": "objective", "decision_intent": "objective",
                "executed_action": "objective", "utility_decisions": True,
                "team_order_active": True, "team_order_role": "plant",
                "team_order_site": "A", "team_order_target": [0.0, 1.0, -10.0],
                "team_order_version": 1,
            },
        }
        record = {
            "schema": 1,
            "legal": legal,
            "oracle": {"actors": [{"name": "hidden", "team": "CT", "position": [90.0, 1.0, -90.0]}]},
        }
        move_schema.validate_record({**record, "intent": {"action": 17}})
        features = move_schema.extract_features(record)
        self.assertEqual(len(features), move_schema.FEATURE_DIM)
        scrambled = {**record, "oracle": {"actors": [{"position": [-55.0, 2.0, 77.0]}]}}
        self.assertEqual(features, move_schema.extract_features(scrambled))
        # Hidden enemy/oracle data placed inside legal must be rejected.
        leaked = {**legal, "oracle": record["oracle"]}
        with self.assertRaises(ValueError):
            move_schema.validate_legal(leaked)
        # Unknown legal fields are also rejected rather than silently trained.
        extra = dict(legal)
        extra["hidden_enemies"] = [{"position": [1.0, 1.0, 1.0]}]
        with self.assertRaises(ValueError):
            move_schema.validate_legal(extra)

    def test_committed_feature_parity_fixture_matches_python(self):
        fixture_path = ROOT / "tools" / "authoring" / "fixtures" / "learned_move_feature_parity.json"
        fixture = __import__("json").loads(fixture_path.read_text(encoding="utf-8"))
        features = move_schema.extract_features(fixture["legal"])
        expected = fixture["expected_features"]
        self.assertEqual(len(features), len(expected))
        for left, right in zip(features, expected):
            self.assertAlmostEqual(left, right, places=6)


if __name__ == "__main__":
    unittest.main()
