"""R62-C movement training environment contract via Godot headless."""

import os
from pathlib import Path
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[2]


class MovementEnvTests(unittest.TestCase):
    def test_fast_reset_rule_and_truncation_contract(self):
        candidates = [
            os.environ.get("GODOT_EXE", ""),
            os.environ.get("GODOT_BIN", ""),
            "D:/Godot/4.7.1/Godot_v4.7.1-stable_win64_console.exe",
        ]
        executable = next(
            (path for path in candidates if path and Path(path).is_file()), None
        )
        if executable is None:
            self.skipTest("Godot unavailable; CI supplies GODOT_BIN")
        result = subprocess.run(
            [
                executable,
                "--headless",
                "--fixed-fps",
                "60",
                "--path",
                str(ROOT),
                "--script",
                "tools/authoring/test_movement_env.gd",
            ],
            capture_output=True,
            encoding="utf-8",
            errors="replace",
            timeout=120,
        )
        output = result.stdout + result.stderr
        self.assertEqual(result.returncode, 0, output)
        self.assertIn("MOVEMENT_ENV_TEST_OK", output)
        self.assertIn("failures=0", output)


if __name__ == "__main__":
    unittest.main()
