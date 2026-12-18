"""R64-A P0 observation metric helper tests + ObservationBehaviorEnv contract."""

import math
import os
import subprocess
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "ai"))

import observation_metrics  # noqa: E402


def _synthetic_rows(yaw_rates, yaw_offsets=None, memory_rows=None, threats=None):
    rows = []
    yaw = 0.0
    for index, rate in enumerate(yaw_rates):
        yaw += rate * 0.1
        row = {
            "scenario": "synthetic",
            "control": "rule_default",
            "seed": 1,
            "sim_time": round(index * 0.1, 3),
            "yaw": yaw,
            "yaw_rate": rate,
            "yaw_relative_to_path": (
                yaw_offsets[index] if yaw_offsets is not None else 0.0
            ),
            "memory_active": False,
            "memory": None,
            "threats": threats or [],
        }
        rows.append(row)
    if memory_rows:
        for index, memory in memory_rows.items():
            if 0 <= index < len(rows):
                rows[index]["memory_active"] = True
                rows[index]["memory"] = memory
    return rows


class ObservationMetricTests(unittest.TestCase):
    def test_view_smoothness_periodicity_and_reversals(self):
        regular = [math.sin(2.0 * math.pi * 1.0 * index * 0.1) for index in range(50)]
        irregular = [
            0.2 if index % 3 == 0 else (-0.15 if index % 3 == 1 else 0.05)
            for index in range(50)
        ]
        regular_metrics = observation_metrics.view_smoothness(_synthetic_rows(regular))
        irregular_metrics = observation_metrics.view_smoothness(
            _synthetic_rows(irregular)
        )
        self.assertGreater(
            regular_metrics["periodicity"], irregular_metrics["periodicity"]
        )
        self.assertAlmostEqual(regular_metrics["dominant_frequency_hz"], 1.0, places=1)
        self.assertGreater(regular_metrics["mean_abs_turn_accel"], 0.0)
        self.assertGreaterEqual(
            irregular_metrics["direction_reversals_per_second"], 0.0
        )
        self.assertGreater(regular_metrics["max_abs_turn_rate"], 0.5)

    def test_fixation_segments_and_duration(self):
        rates = [0.0, 0.0, 0.0, 0.0, 1.2, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, -0.8]
        metrics = observation_metrics.view_smoothness(_synthetic_rows(rates))
        self.assertEqual(metrics["fixation_segments"], 2)
        self.assertAlmostEqual(metrics["longest_fixation_seconds"], 0.5, places=3)
        self.assertAlmostEqual(metrics["mean_fixation_seconds"], 0.4, places=3)
        self.assertGreater(metrics["fixation_fraction"], 0.0)

    def test_gaze_coverage_and_entropy(self):
        offsets = [0.0, 0.0, 0.2, -0.2, math.pi / 2.0, math.pi]
        coverage = observation_metrics.gaze_coverage(
            _synthetic_rows([0.0] * 6, offsets)
        )
        self.assertEqual(coverage["occupied_bins"], 4)
        self.assertGreater(coverage["normalized_entropy"], 0.0)
        self.assertAlmostEqual(coverage["ahead_fraction"], 3.0 / 5.0, places=2)
        self.assertAlmostEqual(coverage["wide_fraction"], 2.0 / 5.0, places=2)
        self.assertAlmostEqual(coverage["max_abs_gaze_offset"], math.pi, places=3)

    def test_memory_attention_latency_and_stale_none(self):
        rows = _synthetic_rows([0.0] * 12)
        rows[0]["sim_time"] = 0.0
        for index in range(12):
            rows[index]["sim_time"] = round(index * 0.1, 3)
        rows[2]["memory_active"] = True
        rows[2]["memory"] = {"age": 0.0, "ttl": 1.0, "bearing_relative": 0.8}
        rows[3]["memory_active"] = True
        rows[3]["memory"] = {"age": 0.1, "ttl": 1.0, "bearing_relative": 0.5}
        rows[4]["memory_active"] = True
        rows[4]["memory"] = {"age": 0.2, "ttl": 1.0, "bearing_relative": 0.1}
        attention = observation_metrics.memory_attention(rows)
        self.assertTrue(attention["attention_acquired"])
        self.assertAlmostEqual(attention["attention_latency_seconds"], 0.2, places=3)
        self.assertAlmostEqual(attention["min_attention_error"], 0.1, places=3)
        stale = observation_metrics.memory_attention(_synthetic_rows([0.0] * 12))
        self.assertFalse(stale["attention_acquired"])
        self.assertEqual(stale["memory_active_steps"], 0)

    def test_threat_detection_and_task_success(self):
        def make_threat(**kwargs):
            return {
                "active": True,
                "detected": False,
                "first_detection_time": -1.0,
                "active_time": 1.0,
                "alert_exposure": 0.0,
                **kwargs,
            }

        safe_rows = _synthetic_rows(
            [0.0] * 6,
            threats=[make_threat(detected=True, first_detection_time=1.5)],
        )
        safe = observation_metrics.episode_metrics(safe_rows)
        self.assertTrue(safe["detection"]["safe_detection"])
        self.assertTrue(safe["task_success"])
        self.assertAlmostEqual(
            safe["detection"]["mean_detection_latency"], 0.5, places=3
        )
        exposed_rows = _synthetic_rows(
            [0.0] * 6,
            threats=[
                make_threat(
                    detected=True,
                    first_detection_time=2.0,
                    alert_exposure=0.8,
                )
            ],
        )
        exposed = observation_metrics.episode_metrics(exposed_rows)
        self.assertFalse(exposed["detection"]["safe_detection"])
        self.assertFalse(exposed["task_success"])
        self.assertAlmostEqual(exposed["detection"]["alert_exposure_total"], 0.8)
        missed = observation_metrics.episode_metrics(
            _synthetic_rows([0.0] * 6, threats=[make_threat()])
        )
        self.assertEqual(missed["detection"]["detection_rate"], 0.0)
        self.assertFalse(missed["task_success"])
        summary = observation_metrics.summarize_metrics([safe, exposed, missed])
        self.assertEqual(summary["episodes"], 3)
        self.assertAlmostEqual(summary["task_success_rate"], 1.0 / 3.0, places=3)


class ObservationDiagnosticCliTests(unittest.TestCase):
    def test_rejects_unsupported_scenario_and_control(self):
        import tempfile

        script = ROOT / "tools" / "ai" / "diagnose_observation_behavior.py"
        with tempfile.TemporaryDirectory() as tmp:
            for flag, value in (
                ("--scenarios", "corridor_flank,not_a_scenario"),
                ("--controls", "rule_default,not_a_control"),
            ):
                with self.subTest(flag=flag):
                    out = Path(tmp) / f"invalid-{flag.strip('-')}.json"
                    result = subprocess.run(
                        [
                            sys.executable,
                            "-X",
                            "utf8",
                            str(script),
                            flag,
                            value,
                            "--out",
                            str(out),
                        ],
                        capture_output=True,
                        encoding="utf-8",
                        errors="replace",
                        timeout=60,
                    )
                    self.assertNotEqual(
                        result.returncode, 0, result.stdout + result.stderr
                    )
                    self.assertIn("unsupported", result.stderr.lower())
                    self.assertFalse(out.exists(), "invalid args must not run")


class ObservationEnvGodotTests(unittest.TestCase):
    def test_observation_env_contract(self):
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
                "tools/authoring/test_observation_env.gd",
            ],
            capture_output=True,
            encoding="utf-8",
            errors="replace",
            timeout=180,
        )
        output = result.stdout + result.stderr
        self.assertEqual(result.returncode, 0, output)
        self.assertIn("OBSERVATION_ENV_TEST_OK", output)
        self.assertIn("failures=0", output)


if __name__ == "__main__":
    unittest.main()
