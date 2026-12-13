"""Decide whether a pull request needs the Windows export gate.

The old logic diffed only the last `synchronize` event (`before..after`). A
runtime change followed by a docs-only commit therefore looked non-runtime, and
the latest run skipped export even though the PR still contained runtime changes.
This script judges the **whole PR diff** (merge-base of the base branch and the
PR head), so a later docs commit cannot hide an earlier runtime change.

Usage:
  python tools/ci_export_scope.py --event pull_request --base-ref main \
      --head <sha> [--root .]

Prints:
  should_export=true|false
  reason=<why>
"""

from __future__ import annotations

import argparse
import subprocess
from pathlib import Path

RUNTIME_PREFIXES = (
    "assets/",
    "data/",
    "scenes/",
    "scripts/",
)
RUNTIME_FILES = (
    "export_presets.cfg",
    "project.godot",
    ".github/workflows/windows-export.yml",
)


def _git(root: Path, *args: str) -> str:
    return subprocess.check_output(
        ["git", *args], cwd=root, text=True, stderr=subprocess.STDOUT
    )


def is_runtime_path(path: str) -> bool:
    normalized = path.replace("\\", "/")
    return normalized.startswith(RUNTIME_PREFIXES) or normalized in RUNTIME_FILES


def pr_changed_files(root: Path, base_ref: str, head: str) -> list[str]:
    merge_base = ""
    for candidate in (f"origin/{base_ref}", base_ref):
        try:
            merge_base = _git(root, "merge-base", candidate, head).strip()
            break
        except subprocess.CalledProcessError:
            continue
    if not merge_base:
        _git(root, "fetch", "origin", base_ref, "--quiet")
        merge_base = _git(root, "merge-base", f"origin/{base_ref}", head).strip()
    output = _git(root, "diff", "--name-only", "--no-renames", merge_base, head, "--")
    return [line for line in output.splitlines() if line]


def should_export(
    event_name: str, base_ref: str, head: str, root: Path
) -> tuple[bool, str]:
    # Tags, pushes and manual dispatches always export.
    if event_name != "pull_request":
        return True, event_name
    if not base_ref or not head:
        return True, "pr-missing-base-or-head"
    files = pr_changed_files(root, base_ref, head)
    runtime = [path for path in files if is_runtime_path(path)]
    if runtime:
        return True, "pr-runtime-change"
    return False, "pr-nonruntime-only"


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--event", required=True)
    parser.add_argument("--base-ref", default="")
    parser.add_argument("--head", default="")
    parser.add_argument("--root", default=".")
    args = parser.parse_args()
    decision, reason = should_export(
        args.event, args.base_ref, args.head, Path(args.root).resolve()
    )
    print(f"should_export={'true' if decision else 'false'}")
    print(f"reason={reason}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
