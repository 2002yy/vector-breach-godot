"""Task executor lifecycle: success, failure reasons, interrupt and resume."""

import os
from pathlib import Path
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[2]


class TaskExecutorTests(unittest.TestCase):
    def test_lifecycle_and_failure_reasons(self):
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
                "tools/authoring/test_task_executor.gd",
            ],
            capture_output=True,
            encoding="utf-8",
            errors="replace",
            timeout=60,
        )
        output = result.stdout + result.stderr
        self.assertEqual(result.returncode, 0, output)
        self.assertIn("TASK_EXECUTOR_OK checks=", output)
        self.assertIn("failures=0", output)
        self.assertNotIn("SCRIPT ERROR:", output)


if __name__ == "__main__":
    unittest.main()
