"""Normal Windows export with before/after source identity; never activates a pack."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import time

from verify_playtest_candidate import manifest_hash, source_manifest

ARTIFACTS = ("VectorBreach.exe", "VectorBreach.pck", "VectorBreach-radar.pck")
TOOLING = (
    "tools/authoring/build_radar_export_pack.gd",
    "tools/authoring/build_layout_export_receipts.gd",
    "tools/authoring/build_shipped_radar_receipts.gd",
    "tools/authoring/export_playtest_receipt.py",
)


def run_step(args: list[str], cwd: Path, log: Path) -> int:
    """Godot assertions can leave SceneTree running; stop only this process tree."""
    with log.open("w", encoding="utf8") as stream:
        process = subprocess.Popen(
            args, cwd=cwd, stdout=stream, stderr=subprocess.STDOUT
        )
        started = time.monotonic()
        while process.poll() is None:
            text = log.read_text(encoding="utf8", errors="replace")
            if (
                "SCRIPT ERROR:" in text
                or "\nERROR:" in text
                or time.monotonic() - started > 1800
            ):
                if os.name == "nt":
                    subprocess.run(
                        ["taskkill", "/PID", str(process.pid), "/T", "/F"],
                        capture_output=True,
                    )
                else:
                    process.terminate()
                process.wait(timeout=30)
                return 1
            try:
                process.wait(timeout=0.25)
            except subprocess.TimeoutExpired:
                pass
        return process.returncode


def snapshot(repo: Path) -> dict:
    head = subprocess.check_output(
        ["git", "rev-parse", "HEAD"], cwd=repo, text=True
    ).strip()
    source = source_manifest(repo)
    return {
        "runtime_source_head": head,
        "runtime_sources": source,
        "runtime_source_sha256": manifest_hash(source),
        "tooling": {
            name: hashlib.sha256((repo / name).read_bytes()).hexdigest()
            for name in TOOLING
        },
    }


def collect(candidate: Path, before: dict, after: dict, steps: list, reused: bool = False) -> dict:
    if before != after:
        raise ValueError("Source changed during export")
    if len(steps) != 7 or any(row["exit_code"] != 0 for row in steps):
        raise ValueError("Incomplete export commands")
    if steps[4].get("marker") != "SHIPPED_RADAR_RECEIPTS_OK":
        raise ValueError("Radar receipts were not rebuilt from the shipped pack")
    if steps[5].get("marker") != "SHIPPED_RADAR_READY slices=26":
        raise ValueError("Radar sidecar was not mounted and verified")
    if steps[6].get("marker") != "PACKAGE_ACCEPTANCE_OK maps=3":
        raise ValueError("Shipped package acceptance did not pass")
    if reused and not steps[0].get("reused"):
        raise ValueError("Resumed export must mark the reused main export")
    artifacts = {}
    for name in ARTIFACTS:
        path = candidate / name
        if path.is_symlink() or path.is_junction() or not path.is_file():
            raise ValueError(f"Missing or reparse artifact: {name}")
        size = path.stat().st_size
        if size == 0:
            raise ValueError(f"Empty artifact: {name}")
        with path.open("rb") as stream:
            digest = hashlib.file_digest(stream, "sha256").hexdigest()
        artifacts[name] = {"bytes": size, "sha256": digest}
    if reused:
        # The reused main export must be byte-identical to what the receipt binds.
        kept = {name: artifacts[name] for name in ("VectorBreach.exe", "VectorBreach.pck")}
        if steps[0].get("artifacts") != kept:
            raise ValueError("Reused main export changed during the radar steps")
    return dict(
        before,
        artifacts=artifacts,
        export_steps=steps,
        resumed=reused,
        activation_allowed=False,
        limits="Export receipt only; complete support, metadata and actual EXE acceptance still required",
    )


def resume_state(destination: Path) -> dict:
    """Preflight a resumed export that keeps an already exported main PCK/EXE."""
    start = json.loads((destination / "export-start.json").read_text(encoding="utf8"))
    if (destination / "export-receipt.json").exists():
        raise ValueError("Resume requires an export without a receipt")
    candidate = destination / "candidate"
    for name in ("VectorBreach.exe", "VectorBreach.pck"):
        path = candidate / name
        if path.is_symlink() or path.is_junction() or not path.is_file():
            raise ValueError(f"Resume requires the exported {name}")
        if path.stat().st_size == 0:
            raise ValueError(f"Resume requires a non-empty {name}")
    if (candidate / "VectorBreach-radar.pck").exists():
        raise ValueError("Resume requires a destination without a radar sidecar")
    log = destination / "step-0.log"
    text = log.read_text(encoding="utf8", errors="replace") if log.is_file() else ""
    if not text.strip() or "SCRIPT ERROR:" in text or "\nERROR:" in text:
        raise ValueError("Resume requires a clean step-0 export log")
    return start


def clean_intermediates(destination: Path) -> None:
    """Remove products of a failed attempt so every resumed step starts clean."""
    for name in ("radar-only.pck", "layout-source.json", "radar-shipped.pck", "acceptance.json"):
        path = destination / name
        if path.is_file():
            path.unlink()
    for pattern in ("radar-shipped.pck.*", "shipped-check*"):
        for path in destination.glob(pattern):
            if path.is_file():
                path.unlink()
    # Older layout builds wrote their scratch files next to the sidecar.
    candidate = destination / "candidate"
    for path in candidate.glob("VectorBreach-radar.pck.*"):
        if path.is_file():
            path.unlink()


def export(
    repo: Path, godot: Path, destination: Path, dry_run: bool = False, resume: bool = False
) -> dict:
    repo, destination = repo.resolve(), destination.resolve()
    if resume:
        if not destination.is_dir() or destination.is_relative_to(repo):
            raise ValueError("Resume requires the existing export directory")
        start = resume_state(destination)
    else:
        if destination.exists() or destination.is_relative_to(repo):
            raise ValueError("Export requires a fresh directory outside repository")
    before = snapshot(repo)
    if resume and (
        start.get("runtime_source_head") != before["runtime_source_head"]
        or start.get("runtime_source_sha256") != before["runtime_source_sha256"]
    ):
        raise ValueError("Resume source does not match the exported tree")
    candidate = destination / "candidate"
    raw_radar = destination / "radar-only.pck"
    descriptor = destination / "layout-source.json"
    sidecar = candidate / "VectorBreach-radar.pck"
    shipped = destination / "radar-shipped.pck"
    authoring = repo / "tools/authoring"
    commands = [
        [
            str(godot),
            "--headless",
            "--path",
            str(repo),
            "--export-release",
            "Windows Desktop",
            str(candidate / "VectorBreach.exe"),
        ],
        [
            str(godot),
            "--headless",
            "--path",
            str(repo),
            "--script",
            str(authoring / "build_radar_export_pack.gd"),
            "--",
            "build",
            str(raw_radar),
        ],
        [
            str(godot),
            "--headless",
            "--path",
            str(repo),
            "--script",
            str(authoring / "build_layout_export_receipts.gd"),
            "--",
            "prepare",
            str(descriptor),
            "unused",
        ],
        [
            str(godot),
            "--headless",
            "--main-pack",
            str(candidate / "VectorBreach.pck"),
            "--script",
            str(authoring / "build_layout_export_receipts.gd"),
            "--",
            "build",
            str(descriptor),
            str(candidate / "VectorBreach-radar.pck"),
            str(raw_radar),
        ],
        # Mandatory correction: receipts must be rebuilt from the .import bytes
        # that the export actually wrote into the main pack. Building them from
        # the author-side .import produced receipts that no shipped file matches.
        [
            str(godot),
            "--headless",
            "--main-pack",
            str(candidate / "VectorBreach.pck"),
            "--script",
            str(authoring / "build_shipped_radar_receipts.gd"),
            "--",
            "build",
            str(sidecar),
            str(shipped),
        ],
        # Mount main pack + corrected sidecar and require every map to reach
        # `ready` with all 26 slices before the sidecar may be shipped. The
        # second path only hosts the inspection dump, never the package.
        [
            str(godot),
            "--headless",
            "--main-pack",
            str(candidate / "VectorBreach.pck"),
            "--script",
            str(authoring / "build_shipped_radar_receipts.gd"),
            "--",
            "check",
            str(candidate / "VectorBreach-radar.pck"),
            str(destination / "shipped-check"),
        ],
        # Shipped-package acceptance: the exported build loses script default
        # metadata and can differ from the source project. Mount the real PCK +
        # sidecar, start all three maps and require derived radar, non-zero
        # static batches and positive AI movement defaults before delivery.
        [
            str(godot),
            "--headless",
            "--main-pack",
            str(candidate / "VectorBreach.pck"),
            "--script",
            str(authoring / "probe_package_acceptance.gd"),
            "--",
            str(candidate / "VectorBreach-radar.pck"),
            str(destination / "acceptance.json"),
        ],
    ]
    if dry_run:
        return dict(before, commands=commands, executed=False, resumed=resume, activation_allowed=False)
    if not resume:
        candidate.mkdir(parents=True, exist_ok=False)
    else:
        clean_intermediates(destination)
    host = destination / "pack-host"
    host.mkdir(exist_ok=True)
    if not resume:
        (destination / "export-start.json").write_text(
            json.dumps(dict(before, commands=commands), indent=2) + "\n", encoding="utf8"
        )
    markers = {
        4: "SHIPPED_RADAR_RECEIPTS_OK",
        5: "SHIPPED_RADAR_READY slices=26",
        6: "PACKAGE_ACCEPTANCE_OK maps=3",
    }
    steps = []
    if resume:
        kept = {}
        for name in ("VectorBreach.exe", "VectorBreach.pck"):
            path = candidate / name
            with path.open("rb") as stream:
                kept[name] = {
                    "bytes": path.stat().st_size,
                    "sha256": hashlib.file_digest(stream, "sha256").hexdigest(),
                }
        steps.append(
            dict(
                args=commands[0],
                exit_code=0,
                log="step-0.log",
                reused=True,
                artifacts=kept,
                export_start={
                    "runtime_source_head": start["runtime_source_head"],
                    "runtime_source_sha256": start["runtime_source_sha256"],
                },
            )
        )
    for index, args in enumerate(commands):
        if resume and index == 0:
            continue
        log = destination / f"step-{index}.log"
        code = run_step(args, host if "--main-pack" in args else repo, log)
        text = log.read_text(encoding="utf8", errors="replace")
        step = dict(args=args, exit_code=code, log=log.name)
        if index in markers:
            if markers[index] not in text:
                raise RuntimeError(
                    f"Export step {index} did not print {markers[index]}; preserved {log}"
                )
            step["marker"] = markers[index]
        steps.append(step)
        if code or "SCRIPT ERROR:" in text or "\nERROR:" in text:
            raise RuntimeError(f"Export step failed; preserved {log}")
        if index == 4:
            # Replace the author-receipt sidecar with the one built from the
            # shipped main pack only after its build succeeded.
            os.replace(shipped, candidate / "VectorBreach-radar.pck")
    receipt = collect(candidate, before, snapshot(repo), steps, reused=resume)
    (destination / "export-receipt.json").write_text(
        json.dumps(receipt, indent=2) + "\n", encoding="utf8"
    )
    return receipt


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("repo", "godot", "destination"):
        parser.add_argument(name, type=Path)
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument(
        "--resume",
        action="store_true",
        help="Keep an already exported main PCK/EXE and run only the radar steps",
    )
    args = parser.parse_args()
    print(
        json.dumps(
            export(
                args.repo, args.godot, args.destination, args.dry_run, args.resume
            ),
            indent=2,
        )
    )
