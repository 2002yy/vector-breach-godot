"""Read-only staged-package gate; receipts must come from the actual export process.

This verifies receipt consistency and payload identity, not PCK contents, CI,
manual playability, or the truth of a caller-authored export attestation.
"""

import argparse
import hashlib
import json
import subprocess
from pathlib import Path

from pck_read import PackArchive
from plan_playtest_delivery import payload

RADAR_LEVELS = (
    "dustline-depths-original-local",
    "mirage-classic-local",
    "inferno-classic-local",
)
RADAR_SLICES = {"dustline-depths-original-local": 8, "mirage-classic-local": 9, "inferno-classic-local": 9}
RADAR_SLICE_TOTAL = 26


def source_manifest(repo: Path) -> dict:
    """Inventory committed runtime text/config, checking current working bytes.

    Assets are bound by package receipts instead. Untracked runtime files fail
    closed so a newly created production module cannot silently be omitted.
    Untracked `.uid` sidecars are generated import metadata: Godot recreates them
    whenever the project is opened or exported, so treating them as production
    files made every export after the first one fail. Committed `.uid` files stay
    in the inventory because they are part of the checked-in source.
    Both index and working bytes must match HEAD; source WIP is not an export
    baseline even if a caller records its matching fingerprint.
    """
    roots = [
        "scripts",
        "scenes",
        "shaders",
        "data",
        "project.godot",
        "export_presets.cfg",
    ]
    names = (
        subprocess.check_output(["git", "ls-files", "-z", "--", *roots], cwd=repo)
        .decode()
        .split("\0")
    )
    untracked = (
        subprocess.check_output(
            ["git", "ls-files", "--others", "--exclude-standard", "-z", "--", *roots],
            cwd=repo,
        )
        .decode()
        .split("\0")
    )

    def included(name: str) -> bool:
        return bool(name) and not name.startswith("scripts/tests/")

    if any(included(name) and not name.endswith(".uid") for name in untracked):
        raise ValueError(
            "Untracked runtime source: commit production paths before export"
        )
    for options in ([], ["--cached"]):
        changed = (
            subprocess.check_output(
                ["git", "diff", *options, "--name-only", "-z", "HEAD", "--", *roots],
                cwd=repo,
            )
            .decode()
            .split("\0")
        )
        if any(included(name) for name in changed):
            raise ValueError("Runtime source differs from HEAD: commit before export")
    files = {}
    for name in sorted(filter(included, names)):
        path = repo / name
        if path.is_symlink() or not path.is_file():
            raise ValueError(f"Invalid runtime source: {name}")
        files[name] = hashlib.sha256(path.read_bytes()).hexdigest()
    if "project.godot" not in files:
        raise ValueError("Missing project source")
    return files


def manifest_hash(files: dict) -> str:
    return hashlib.sha256(
        json.dumps(files, sort_keys=True, separators=(",", ":")).encode()
    ).hexdigest()


def verify_radar_identity(main, side) -> dict:
    """Bind radar receipts to the bytes actually inside the shipped packs.

    The author-side `.import` and the exported `.import` are different files:
    export writes a ~178-byte remap stub, while the checked-in file is the full
    author import. A receipt built from the author file therefore claims an
    identity that does not exist in the main pack, which is exactly the R55
    regression this gate must keep red.
    """
    summary = {}
    total = 0
    for level in RADAR_LEVELS:
        base = f"assets/local_reference/radar/{level}/v4/"
        if main.has(base + "export_identity.json"):
            raise ValueError(f"Main pack must not own radar identity: {level}")
        for name in ("export_identity.json", "atlas.json"):
            if not side.has(base + name):
                raise ValueError(f"Missing radar sidecar member: {base}{name}")
        identity = json.loads(side.read(base + "export_identity.json", limit=1 << 16))
        atlas = json.loads(side.read(base + "atlas.json", limit=1 << 20))
        # The level is bound by the directory it was read from; the shipped
        # receipt schema carries no level field of its own.
        if identity.get("schema") != 1:
            raise ValueError(f"Radar identity header: {level}")
        if identity.get("atlas_sha256") != side.sha256(base + "atlas.json"):
            raise ValueError(f"Radar atlas hash mismatch: {level}")
        source = str(identity.get("source", ""))
        if not source.startswith("res://"):
            raise ValueError(f"Radar source is not a resource path: {level}")
        source = source[len("res://"):]
        if not main.has(source + ".import"):
            raise ValueError(f"Radar source import is not shipped: {level}")
        shipped = main.sha256(source + ".import")
        if shipped != identity.get("shipped_import_sha256"):
            raise ValueError(f"Radar receipt is not the exported .import: {level}")
        compiled = str(identity.get("compiled", ""))
        if not compiled.startswith("res://") or not main.has(compiled[len("res://"):]):
            raise ValueError(f"Radar compiled resource is not shipped: {level}")
        if main.sha256(compiled[len("res://"):]) != identity.get("compiled_sha256"):
            raise ValueError(f"Radar compiled hash mismatch: {level}")
        level_path = f"data/levels/{level}.json"
        if not main.has(level_path):
            raise ValueError(f"Level data is not shipped: {level}")
        if main.sha256(level_path) != identity.get("level_sha256"):
            raise ValueError(f"Radar level hash mismatch: {level}")
        if identity.get("source_import_sha256") != atlas.get("source_import_sha256"):
            raise ValueError(f"Radar frozen source identity drift: {level}")
        layers = atlas.get("layers")
        if not isinstance(layers, list) or len(layers) != RADAR_SLICES[level]:
            raise ValueError(f"Radar slice count: {level}")
        for layer in layers:
            name = base + str(layer.get("texture", ""))
            if not layer.get("texture") or not side.has(name):
                raise ValueError(f"Radar slice texture missing: {name}")
        total += len(layers)
        summary[level] = {
            "slices": len(layers),
            "shipped_import_sha256": shipped,
            "compiled_sha256": identity["compiled_sha256"],
        }
    if total != RADAR_SLICE_TOTAL:
        raise ValueError(f"Radar slices total {total} != {RADAR_SLICE_TOTAL}")
    return summary


def verify(
    root: Path, repo: Path, plan: dict, export: dict, expected_head: str
) -> dict:
    """Check a complete candidate against an external frozen delivery plan."""
    if root.is_symlink() or root.is_junction():
        raise ValueError("Reparse candidate root")
    source = source_manifest(repo)
    fingerprint = manifest_hash(source)
    head = (
        subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=repo).decode().strip()
    )
    if head != expected_head or export.get("runtime_source_head") != expected_head:
        raise ValueError("Export head is stale")
    if (
        export.get("runtime_sources") != source
        or export.get("runtime_source_sha256") != fingerprint
    ):
        raise ValueError("Export source fingerprint is stale")
    info = json.loads((root / "build-info.json").read_text(encoding="utf8"))
    if (
        info.get("runtime_source_head") != expected_head
        or info.get("runtime_source_sha256") != fingerprint
    ):
        raise ValueError("Candidate metadata is stale")
    required = {"VectorBreach.exe", "VectorBreach.pck", "VectorBreach-radar.pck"}
    required.add("角色环境候选.cmd")
    for map_id in ("dust2", "mirage", "inferno"):
        required.add(f"candidate-inputs/{map_id}/bundle.json")
    entries = plan.get("files", {})
    if not required.issubset(entries):
        raise ValueError("Incomplete delivery plan")
    # The export process must bind all three newly generated runtime artifacts.
    for name in ("VectorBreach.exe", "VectorBreach.pck", "VectorBreach-radar.pck"):
        if export.get("artifacts", {}).get(name) != {
            key: entries[name][key] for key in ("bytes", "sha256")
        }:
            raise ValueError(f"Export artifact mismatch: {name}")
    expected = {
        name: {key: row[key] for key in ("bytes", "sha256")}
        for name, row in entries.items()
    }
    if "build-info.json" in expected:
        raise ValueError("Plan must not inherit old build-info")
    if info.get("files") != expected:
        raise ValueError("Candidate file manifest differs from frozen plan")
    radar = verify_radar_identity(
        PackArchive(root / "VectorBreach.pck"),
        PackArchive(root / "VectorBreach-radar.pck"),
    )
    for name, row in expected.items():
        payload(root, name, row)
    actual = set()
    for item in root.rglob("*"):
        if item.is_symlink() or item.is_junction():
            raise ValueError("Reparse candidate member")
        if item.is_file():
            actual.add(item.relative_to(root).as_posix())
    if actual != set(expected) | {"build-info.json"}:
        raise ValueError("Unlisted or missing candidate payload")
    for map_id in ("dust2", "mirage", "inferno"):
        prefix = f"candidate-inputs/{map_id}/"
        bundle = json.loads((root / prefix / "bundle.json").read_text(encoding="utf8"))
        dependencies = set()
        for row in bundle["files"]:
            name = prefix + row["path"]
            if expected.get(name) != {key: row[key] for key in ("bytes", "sha256")}:
                raise ValueError(f"Unbound bundle dependency: {name}")
            dependencies.add(row["path"])
        if not set(bundle["inputs"].values()).issubset(dependencies):
            raise ValueError("Unbound bundle input")
    return {
        "kind": "verified_candidate_receipt_consistency",
        "runtime_source_head": head,
        "runtime_source_sha256": fingerprint,
        "file_count": len(expected),
        "radar_slices": sum(row["slices"] for row in radar.values()),
        "radar_levels": radar,
        "activation_allowed": False,
        "limits": "Does not attest export provenance, PCK semantics, CI or actual EXE playability",
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for argument in ("candidate", "repo", "plan", "export_receipt"):
        parser.add_argument(argument, type=Path)
    parser.add_argument("expected_head")
    args = parser.parse_args()
    print(
        json.dumps(
            verify(
                args.candidate,
                args.repo,
                json.loads(args.plan.read_text(encoding="utf8")),
                json.loads(args.export_receipt.read_text(encoding="utf8")),
                args.expected_head,
            ),
            indent=2,
        )
    )
