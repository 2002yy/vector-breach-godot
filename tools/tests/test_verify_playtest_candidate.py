import hashlib
import importlib.util
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

AUTHORING = Path(__file__).parents[1] / "authoring"
sys.path.insert(0, str(AUTHORING))
SPEC = importlib.util.spec_from_file_location(
    "candidate_gate", AUTHORING / "verify_playtest_candidate.py"
)
assert SPEC and SPEC.loader
GATE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(GATE)


class FakePack:
    """Dict-backed stand-in for PackArchive so negative controls stay cheap."""

    def __init__(self, entries):
        self.entries = entries

    def has(self, name):
        return name in self.entries

    def read(self, name, limit=None):
        blob = self.entries[name]
        if limit is not None and len(blob) > limit:
            raise ValueError("too large")
        return blob

    def sha256(self, name):
        return hashlib.sha256(self.entries[name]).hexdigest()


def fake_radar():
    main, side = {}, {}
    for level in GATE.RADAR_LEVELS:
        base = f"assets/local_reference/radar/{level}/v4/"
        source = f"assets/local_reference/radar_source/{level}/player_collision.glb"
        main[source + ".import"] = b"shipped-remap-stub" * 9
        compiled = f".godot/imported/{level}.scn"
        main[compiled] = b"compiled-scene" * 30
        level_path = f"data/levels/{level}.json"
        main[level_path] = b"level-data" * 20
        layers = [
            {"texture": f"layer-{index:02d}.png", "height": float(index)}
            for index in range(GATE.RADAR_SLICES[level])
        ]
        atlas = {
            "schema": 1,
            "source": "res://" + source,
            "source_import_sha256": "f" * 64,
            "layers": layers,
        }
        atlas_bytes = json.dumps(atlas).encode()
        side[base + "atlas.json"] = atlas_bytes
        for layer in layers:
            side[base + layer["texture"]] = b"layer-png"
        side[base + "export_identity.json"] = json.dumps(
            {
                "schema": 1,
                "level": level,
                "source": "res://" + source,
                "compiled": "res://" + compiled,
                "compiled_sha256": hashlib.sha256(main[compiled]).hexdigest(),
                "atlas_sha256": hashlib.sha256(atlas_bytes).hexdigest(),
                "shipped_import_sha256": hashlib.sha256(
                    main[source + ".import"]
                ).hexdigest(),
                "source_import_sha256": "f" * 64,
                "level_sha256": hashlib.sha256(main[level_path]).hexdigest(),
            }
        ).encode()
    return main, side


class CandidateGateTests(unittest.TestCase):
    def test_real_git_requires_committed_runtime_and_preserves_test_wip(self):
        repo = self.root / "repo"
        repo.mkdir()

        def git(*args):
            subprocess.check_output(["git", *args], cwd=repo, stderr=subprocess.STDOUT)

        git("init", "-q")
        (repo / "project.godot").write_text("baseline\n", encoding="utf8")
        git("add", "project.godot")
        git(
            "-c",
            "user.name=Fixture",
            "-c",
            "user.email=fixture@example.invalid",
            "commit",
            "-qm",
            "baseline",
        )
        self.assertIn("project.godot", GATE.source_manifest(repo))
        (repo / "project.godot").write_text("changed\n", encoding="utf8")
        with self.assertRaisesRegex(ValueError, "differs from HEAD"):
            GATE.source_manifest(repo)
        git("add", "project.godot")
        # Even if worktree bytes return to HEAD, the changed index must fail.
        (repo / "project.godot").write_text("baseline\n", encoding="utf8")
        with self.assertRaisesRegex(ValueError, "differs from HEAD"):
            GATE.source_manifest(repo)
        git("reset", "-q", "HEAD", "project.godot")
        (repo / "scripts/tests").mkdir(parents=True)
        (repo / "scripts/tests/fixture.gd").write_text("test WIP\n", encoding="utf8")
        git("add", "scripts/tests/fixture.gd")
        self.assertIn("project.godot", GATE.source_manifest(repo))
        (repo / "scripts/new.gd").write_text("production WIP\n", encoding="utf8")
        git("add", "scripts/new.gd")
        with self.assertRaisesRegex(ValueError, "differs from HEAD"):
            GATE.source_manifest(repo)

    def test_untracked_production_module_cannot_be_omitted(self):
        with (
            patch.object(
                GATE.subprocess,
                "check_output",
                side_effect=[b"project.godot\0", b"scripts/ai/NewRule.gd\0"],
            ),
            self.assertRaisesRegex(ValueError, "Untracked runtime source"),
        ):
            GATE.source_manifest(Path("unused"))

    def test_generated_uid_sidecar_is_not_runtime_source(self):
        repo = self.root / "uid-repo"
        repo.mkdir()
        (repo / "project.godot").write_text("baseline\n", encoding="utf8")
        with patch.object(
            GATE.subprocess,
            "check_output",
            side_effect=[
                b"project.godot\0",
                b"scripts/ai/TeamBrain.gd.uid\0",
                b"",
                b"",
            ],
        ):
            self.assertEqual(set(GATE.source_manifest(repo)), {"project.godot"})

    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.files = {}
        self.source = {"project.godot": "a" * 64}
        self.head = "b" * 40
        self.fingerprint = GATE.manifest_hash(self.source)
        for name in (
            "VectorBreach.exe",
            "VectorBreach.pck",
            "VectorBreach-radar.pck",
            "角色环境候选.cmd",
            "assets/original.glb",
        ):
            self.put(name, b"fixture")
        for map_id in ("dust2", "mirage", "inferno"):
            prefix = f"candidate-inputs/{map_id}/"
            self.put(prefix + "alignment.json", b"{}")
            row = dict(self.files[prefix + "alignment.json"], path="alignment.json")
            self.put(
                prefix + "bundle.json",
                json.dumps(
                    {"inputs": {"alignment": "alignment.json"}, "files": [row]}
                ).encode(),
            )
        self.export = {
            "runtime_source_head": self.head,
            "runtime_sources": self.source,
            "runtime_source_sha256": self.fingerprint,
            "artifacts": {
                name: row
                for name, row in self.files.items()
                if name.startswith("VectorBreach")
            },
        }
        self.main, self.side = fake_radar()
        self.write_info()

    def put(self, name, data):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        self.files[name] = {
            "bytes": len(data),
            "sha256": hashlib.sha256(data).hexdigest(),
        }

    def write_info(self, **changes):
        info = {
            "runtime_source_head": self.head,
            "runtime_source_sha256": self.fingerprint,
            "files": self.files,
        }
        info.update(changes)
        (self.root / "build-info.json").write_text(json.dumps(info), encoding="utf8")

    def run_gate(self):
        def pack(path):
            return FakePack(self.main if Path(path).name == "VectorBreach.pck" else self.side)

        with (
            patch.object(GATE, "source_manifest", return_value=self.source),
            patch.object(GATE, "PackArchive", side_effect=pack),
            patch.object(
                GATE.subprocess, "check_output", return_value=self.head.encode()
            ),
        ):
            return GATE.verify(
                self.root, self.root, {"files": self.files}, self.export, self.head
            )

    def identity(self, level):
        base = f"assets/local_reference/radar/{level}/v4/"
        return json.loads(self.side[base + "export_identity.json"])

    def set_identity(self, level, **changes):
        base = f"assets/local_reference/radar/{level}/v4/"
        identity = self.identity(level)
        identity.update(changes)
        self.side[base + "export_identity.json"] = json.dumps(identity).encode()

    def test_complete_receipt_consistency_not_activation(self):
        result = self.run_gate()
        self.assertFalse(result["activation_allowed"])
        self.assertEqual(result["radar_slices"], GATE.RADAR_SLICE_TOTAL)
        self.assertEqual(set(result["radar_levels"]), set(GATE.RADAR_LEVELS))

    def test_author_side_import_identity_rejected(self):
        # The author's frozen .import is not the remap stub the export wrote.
        self.set_identity("inferno-classic-local", shipped_import_sha256="e" * 64)
        with self.assertRaisesRegex(ValueError, "not the exported .import"):
            self.run_gate()

    def test_main_pack_owning_radar_identity_rejected(self):
        base = "assets/local_reference/radar/mirage-classic-local/v4/"
        self.main[base + "export_identity.json"] = b"stale"
        with self.assertRaisesRegex(ValueError, "must not own radar identity"):
            self.run_gate()

    def test_stale_compiled_receipt_rejected(self):
        self.set_identity("dustline-depths-original-local", compiled_sha256="d" * 64)
        with self.assertRaisesRegex(ValueError, "compiled hash mismatch"):
            self.run_gate()

    def test_tampered_sidecar_atlas_rejected(self):
        base = "assets/local_reference/radar/inferno-classic-local/v4/"
        atlas = json.loads(self.side[base + "atlas.json"])
        atlas["layers"][0]["height"] = -999.0
        self.side[base + "atlas.json"] = json.dumps(atlas).encode()
        with self.assertRaisesRegex(ValueError, "atlas hash mismatch"):
            self.run_gate()

    def test_missing_slice_texture_rejected(self):
        base = "assets/local_reference/radar/mirage-classic-local/v4/"
        del self.side[base + "layer-00.png"]
        with self.assertRaisesRegex(ValueError, "slice texture missing"):
            self.run_gate()

    def test_slice_count_regression_rejected(self):
        base = "assets/local_reference/radar/mirage-classic-local/v4/"
        atlas = json.loads(self.side[base + "atlas.json"])
        atlas["layers"].pop()
        atlas_bytes = json.dumps(atlas).encode()
        self.side[base + "atlas.json"] = atlas_bytes
        self.set_identity(
            "mirage-classic-local",
            atlas_sha256=hashlib.sha256(atlas_bytes).hexdigest(),
        )
        with self.assertRaisesRegex(ValueError, "slice count"):
            self.run_gate()

    def test_level_hash_drift_rejected(self):
        self.main["data/levels/inferno-classic-local.json"] = b"changed"
        with self.assertRaisesRegex(ValueError, "level hash mismatch"):
            self.run_gate()

    def test_stale_metadata_rejected(self):
        self.write_info(runtime_source_head="c" * 40)
        with self.assertRaisesRegex(ValueError, "metadata is stale"):
            self.run_gate()

    def test_source_change_after_export_rejected(self):
        self.source["scripts/new.gd"] = "c" * 64
        with self.assertRaisesRegex(ValueError, "fingerprint is stale"):
            self.run_gate()

    def test_support_missing_rejected(self):
        (self.root / "assets/original.glb").unlink()
        with self.assertRaises(FileNotFoundError):
            self.run_gate()

    def test_tampered_payload_rejected(self):
        (self.root / "VectorBreach.pck").write_bytes(b"old")
        with self.assertRaisesRegex(ValueError, "identity mismatch"):
            self.run_gate()

    def test_extra_old_payload_rejected(self):
        (self.root / "old.pck").write_bytes(b"stale")
        with self.assertRaisesRegex(ValueError, "Unlisted"):
            self.run_gate()

    def test_bundle_dependency_omitted_from_plan_rejected(self):
        name = "candidate-inputs/dust2/alignment.json"
        del self.files[name]
        (self.root / name).unlink()
        self.write_info()
        with self.assertRaisesRegex(ValueError, "Unbound bundle dependency"):
            self.run_gate()

    def test_old_export_cannot_claim_current_source(self):
        self.export["runtime_source_head"] = "c" * 40
        with self.assertRaisesRegex(ValueError, "head is stale"):
            self.run_gate()


if __name__ == "__main__":
    unittest.main()
