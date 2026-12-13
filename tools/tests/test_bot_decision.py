"""Personal utility decisions filter illegal actions before scoring."""

import os
from pathlib import Path
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[2]


class BotDecisionTests(unittest.TestCase):
    def test_rules_scores_hysteresis_and_emergency(self):
        candidates = [
            os.environ.get("GODOT_EXE", ""),
            os.environ.get("GODOT_BIN", ""),
            "D:/Godot/4.7.1/Godot_v4.7.1-stable_win64_console.exe",
        ]
        executable = next((p for p in candidates if p and Path(p).is_file()), None)
        if executable is None:
            self.skipTest("Godot unavailable; CI supplies GODOT_BIN")
        result = subprocess.run(
            [
                executable,
                "--headless",
                "--path",
                str(ROOT),
                "--quit-after",
                "120",
                "-s",
                "tools/authoring/test_bot_decision.gd",
            ],
            capture_output=True,
            encoding="utf-8",
            errors="replace",
            timeout=60,
        )
        output = result.stdout + result.stderr
        self.assertEqual(result.returncode, 0, output)
        self.assertIn("BOT_DECISION_OK checks=", output)
        self.assertIn("failures=0", output)
        self.assertNotIn("SCRIPT ERROR:", output)


if __name__ == "__main__":
    unittest.main()
