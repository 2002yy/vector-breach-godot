import importlib.util
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

AUTHORING = Path(__file__).parents[1] / "authoring"
sys.path.insert(0, str(AUTHORING))
SPEC = importlib.util.spec_from_file_location(
    "export_receipt", AUTHORING / "export_playtest_receipt.py"
)
assert SPEC and SPEC.loader
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class ExportReceiptTests(unittest.TestCase):
    def test_script_error_stops_hanging_process(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            code = "import time; print('SCRIPT ERROR: assertion', flush=True); time.sleep(60)"
            self.assertEqual(
                MODULE.run_step([sys.executable, "-c", code], root, root / "error.log"),
                1,
            )

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        for name in MODULE.ARTIFACTS:
            (self.root / name).write_bytes(name.encode())
        self.before = {"runtime_source_head": "a" * 40}
        self.steps = [{"exit_code": 0} for _ in range(6)]
        self.steps[4]["marker"] = "SHIPPED_RADAR_RECEIPTS_OK"
        self.steps[5]["marker"] = "SHIPPED_RADAR_READY slices=26"

    def test_three_artifacts_bound(self):
        result = MODULE.collect(self.root, self.before, self.before, self.steps)
        self.assertEqual(set(result["artifacts"]), set(MODULE.ARTIFACTS))
        self.assertFalse(result["activation_allowed"])

    def test_changed_source_rejected(self):
        with self.assertRaisesRegex(ValueError, "Source changed"):
            MODULE.collect(self.root, self.before, {}, self.steps)

    def test_incomplete_steps_rejected(self):
        with self.assertRaisesRegex(ValueError, "Incomplete"):
            MODULE.collect(self.root, self.before, self.before, self.steps[:5])

    def test_missing_shipped_receipt_step_rejected(self):
        self.steps[4] = {"exit_code": 0}
        with self.assertRaisesRegex(ValueError, "not rebuilt from the shipped pack"):
            MODULE.collect(self.root, self.before, self.before, self.steps)

    def test_missing_mounted_radar_check_rejected(self):
        self.steps[5] = {"exit_code": 0, "marker": "SHIPPED_RADAR_READY slices=25"}
        with self.assertRaisesRegex(ValueError, "not mounted and verified"):
            MODULE.collect(self.root, self.before, self.before, self.steps)

    def test_missing_or_empty_artifact_rejected(self):
        (self.root / "VectorBreach.pck").unlink()
        with self.assertRaisesRegex(ValueError, "Missing"):
            MODULE.collect(self.root, self.before, self.before, self.steps)
        (self.root / "VectorBreach.pck").touch()
        with self.assertRaisesRegex(ValueError, "Empty"):
            MODULE.collect(self.root, self.before, self.before, self.steps)

    def test_dry_run_has_no_side_effects(self):
        destination = self.root / "new-export"
        with patch.object(MODULE, "snapshot", return_value=self.before):
            result = MODULE.export(self.root / "repo", Path("godot"), destination, True)
        self.assertFalse(destination.exists())
        self.assertFalse(result["executed"])
        self.assertEqual(len(result["commands"]), 6)
        self.assertIn("--main-pack", result["commands"][-1])
        self.assertIn("build_shipped_radar_receipts.gd", result["commands"][4][5])

    def test_shipped_receipts_read_the_sidecar_that_layout_built(self):
        # The mounted build must consume the sidecar the layout step wrote. A
        # missing input makes the script assert before it can rebuild anything.
        destination = self.root / "new-export"
        with patch.object(MODULE, "snapshot", return_value=self.before):
            result = MODULE.export(self.root / "repo", Path("godot"), destination, True)
        layout = result["commands"][3]
        layout_args = layout[layout.index("--") + 1 :]
        self.assertEqual(layout_args[0], "build")
        sidecar = layout_args[2]
        mounted = result["commands"][4]
        build_args = mounted[mounted.index("--") + 1 :]
        self.assertEqual(build_args[0], "build")
        self.assertEqual(build_args[1], sidecar)
        self.assertEqual(build_args[2], str(destination / "radar-shipped.pck"))
        self.assertTrue(sidecar.endswith("VectorBreach-radar.pck"))

    def test_existing_destination_rejected(self):
        with self.assertRaisesRegex(ValueError, "fresh directory"):
            MODULE.export(self.root / "repo", Path("godot"), self.root, True)
