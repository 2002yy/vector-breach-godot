"""Author radar identity tolerates generated `.import` drift; shipped bytes do not."""

import os
from pathlib import Path
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[2]


class RadarExportIdentityTests(unittest.TestCase):
    def test_author_snapshot_drift_and_shipped_binding(self):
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
                "600",
                "-s",
                "tools/authoring/test_radar_raw_export_contract.gd",
            ],
            capture_output=True,
            encoding="utf-8",
            errors="replace",
            timeout=120,
        )
        output = result.stdout + result.stderr
        self.assertEqual(result.returncode, 0, output)
        self.assertIn("RADAR_RAW_EXPORT_CONTRACT checks=", output)
        self.assertIn("failures=0", output)
        self.assertNotIn("SCRIPT ERROR:", output)


if __name__ == "__main__":
    unittest.main()
