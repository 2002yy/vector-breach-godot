import hashlib
import importlib.util
import json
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
        self.before = {
            "runtime_source_head": "a" * 40,
            "runtime_source_sha256": "b" * 64,
        }
        self.steps = [{"exit_code": 0} for _ in range(7)]
        self.steps[4]["marker"] = "SHIPPED_RADAR_RECEIPTS_OK"
        self.steps[5]["marker"] = "SHIPPED_RADAR_READY slices=26"
        self.steps[6]["marker"] = "PACKAGE_ACCEPTANCE_OK maps=3"

    def test_three_artifacts_bound(self):
        result = MODULE.collect(self.root, self.before, self.before, self.steps)
        self.assertEqual(set(result["artifacts"]), set(MODULE.ARTIFACTS))
        self.assertFalse(result["activation_allowed"])

    def test_changed_source_rejected(self):
        with self.assertRaisesRegex(ValueError, "Source changed"):
            MODULE.collect(self.root, self.before, {}, self.steps)

    def test_incomplete_steps_rejected(self):
        with self.assertRaisesRegex(ValueError, "Incomplete"):
            MODULE.collect(self.root, self.before, self.before, self.steps[:6])

    def test_missing_package_acceptance_rejected(self):
        self.steps[6] = {"exit_code": 0, "marker": "PACKAGE_ACCEPTANCE_OK maps=2"}
        with self.assertRaisesRegex(ValueError, "acceptance did not pass"):
            MODULE.collect(self.root, self.before, self.before, self.steps)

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
        self.assertEqual(len(result["commands"]), 7)
        self.assertIn("--main-pack", result["commands"][-1])
        self.assertIn("probe_package_acceptance.gd", result["commands"][-1][5])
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

    def resume_dir(self, *, receipt: bool = False, sidecar: bool = False, log: str = "export"):
        destination = self.root / "resume"
        candidate = destination / "candidate"
        candidate.mkdir(parents=True)
        (candidate / "VectorBreach.exe").write_bytes(b"exe")
        (candidate / "VectorBreach.pck").write_bytes(b"pck")
        if sidecar:
            (candidate / "VectorBreach-radar.pck").write_bytes(b"sidecar")
        (destination / "export-start.json").write_text(
            json.dumps(
                {
                    "runtime_source_head": self.before["runtime_source_head"],
                    "runtime_source_sha256": self.before["runtime_source_sha256"],
                }
            ),
            encoding="utf8",
        )
        (destination / "step-0.log").write_text(log, encoding="utf8")
        if receipt:
            (destination / "export-receipt.json").write_text("{}", encoding="utf8")
        return destination

    def test_resume_requires_existing_directory(self):
        with patch.object(MODULE, "snapshot", return_value=self.before):
            with self.assertRaisesRegex(ValueError, "existing export directory"):
                MODULE.export(
                    self.root / "repo", Path("godot"), self.root / "missing", True, True
                )

    def test_resume_rejects_finished_export(self):
        destination = self.resume_dir(receipt=True)
        with patch.object(MODULE, "snapshot", return_value=self.before):
            with self.assertRaisesRegex(ValueError, "without a receipt"):
                MODULE.export(self.root / "repo", Path("godot"), destination, True, True)

    def test_resume_rejects_radar_sidecar(self):
        destination = self.resume_dir(sidecar=True)
        with patch.object(MODULE, "snapshot", return_value=self.before):
            with self.assertRaisesRegex(ValueError, "without a radar sidecar"):
                MODULE.export(self.root / "repo", Path("godot"), destination, True, True)

    def test_resume_rejects_unclean_step_zero_log(self):
        destination = self.resume_dir(log="SCRIPT ERROR: assertion")
        with patch.object(MODULE, "snapshot", return_value=self.before):
            with self.assertRaisesRegex(ValueError, "clean step-0"):
                MODULE.export(self.root / "repo", Path("godot"), destination, True, True)

    def test_resume_rejects_a_different_source_tree(self):
        destination = self.resume_dir()
        moved = dict(self.before, runtime_source_sha256="c" * 64)
        with patch.object(MODULE, "snapshot", return_value=moved):
            with self.assertRaisesRegex(ValueError, "does not match"):
                MODULE.export(self.root / "repo", Path("godot"), destination, True, True)

    def test_resume_dry_run_keeps_all_steps(self):
        destination = self.resume_dir()
        with patch.object(MODULE, "snapshot", return_value=self.before):
            result = MODULE.export(
                self.root / "repo", Path("godot"), destination, True, True
            )
        self.assertTrue(result["resumed"])
        self.assertEqual(len(result["commands"]), 7)
        self.assertIn("--export-release", result["commands"][0])

    def test_resume_cleans_failed_intermediates(self):
        destination = self.resume_dir()
        stale = (
            "radar-only.pck",
            "layout-source.json",
            "radar-shipped.pck",
            "radar-shipped.pck.dustline.json",
            "shipped-check.inspection.json",
            "acceptance.json",
        )
        for name in stale:
            (destination / name).write_bytes(b"stale")
        (destination / "candidate" / "VectorBreach-radar.pck.dustline.json").write_bytes(
            b"stale"
        )
        keep = destination / "step-1.log"
        keep.write_text("evidence", encoding="utf8")
        MODULE.clean_intermediates(destination)
        for name in stale:
            self.assertFalse((destination / name).exists(), name)
        self.assertFalse(
            (destination / "candidate" / "VectorBreach-radar.pck.dustline.json").exists()
        )
        self.assertTrue(keep.exists())

    def test_reused_main_export_must_stay_identical(self):
        kept = {}
        for name in ("VectorBreach.exe", "VectorBreach.pck"):
            path = self.root / name
            kept[name] = {
                "bytes": path.stat().st_size,
                "sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
            }
        self.steps[0] = {"exit_code": 0, "reused": True, "artifacts": kept}
        MODULE.collect(self.root, self.before, self.before, self.steps, reused=True)
        self.steps[0]["artifacts"]["VectorBreach.pck"]["sha256"] = "changed"
        with self.assertRaisesRegex(ValueError, "changed during the radar steps"):
            MODULE.collect(self.root, self.before, self.before, self.steps, reused=True)

    def test_resumed_export_must_mark_the_reused_main_export(self):
        with self.assertRaisesRegex(ValueError, "reused main export"):
            MODULE.collect(self.root, self.before, self.before, self.steps, reused=True)
