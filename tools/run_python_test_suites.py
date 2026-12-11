#!/usr/bin/env python3
"""Run the Python regression suites under ``tools/tests``.

Why this exists instead of plain ``unittest discover`` in the workflow:

* ``tools/`` must be on ``sys.path``. Six suites import a sibling module from
  ``tools/`` (for example ``source_reflection``), not from ``tools/tests``, so
  discovery from the repository root fails them with ``ModuleNotFoundError``
  even though the code is fine.
* ``test_official_cs_mesh_transform.py`` is a Blender script, not a Python
  unittest suite: it imports ``bpy`` and is executed by the
  ``asset-validation`` job through ``blender --background``. A filename glob
  cannot express that exclusion, and skipping it implicitly would look like
  coverage.
* An empty selection must fail. Discovery that matches nothing exits 0 and
  reports success, which is exactly the silent-gate failure this project has
  already been bitten by.

Usage:
    python -X utf8 tools/run_python_test_suites.py --gate tooling
    python -X utf8 tools/run_python_test_suites.py --gate movement
    python -X utf8 tools/run_python_test_suites.py --gate all -v
"""

from __future__ import annotations

import argparse
import sys
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
TESTS_DIR = REPO_ROOT / "tools" / "tests"

# Executed by Blender in the asset-validation job; cannot run under CPython.
BLENDER_ONLY = frozenset({"test_official_cs_mesh_transform.py"})

# The movement qualification gate keeps its own CI step; a file belongs to it
# when its name starts with this prefix, matching the historic test_m*.py glob.
MOVEMENT_PREFIX = "test_m"


def discover_all() -> list[Path]:
    return sorted(p for p in TESTS_DIR.glob("test_*.py") if p.is_file())


def select(gate: str, files: list[Path]) -> list[Path]:
    chosen = []
    for path in files:
        if path.name in BLENDER_ONLY:
            continue
        movement = path.name.startswith(MOVEMENT_PREFIX)
        if gate == "movement" and not movement:
            continue
        if gate == "tooling" and movement:
            continue
        chosen.append(path)
    return chosen


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument(
        "--gate",
        choices=("movement", "tooling", "all"),
        default="all",
        help="movement: test_m*.py; tooling: every other suite; all: both",
    )
    parser.add_argument("-v", "--verbose", action="store_true")
    args = parser.parse_args(argv)

    files = discover_all()
    chosen = select(args.gate, files)
    excluded = sorted(p.name for p in files if p.name not in {c.name for c in chosen})

    print(f"python suites: discovered={len(files)} selected={len(chosen)} gate={args.gate}")
    for path in chosen:
        print(f"  run    {path.relative_to(REPO_ROOT).as_posix()}")
    for name in excluded:
        print(f"  skip   tools/tests/{name}")

    if not chosen:
        print("No python suite selected: refusing to report success.", file=sys.stderr)
        return 2

    # tools/ for the sibling imports, tools/tests for loading modules by stem.
    for entry in (TESTS_DIR, REPO_ROOT / "tools"):
        if str(entry) not in sys.path:
            sys.path.insert(0, str(entry))

    loader = unittest.TestLoader()
    suite = unittest.TestSuite()
    for path in chosen:
        suite.addTests(loader.loadTestsFromName(path.stem))

    cases = suite.countTestCases()
    print(f"selected test cases: {cases}")
    if cases == 0:
        print("Selected suites contain no test cases: refusing to report success.",
              file=sys.stderr)
        return 2

    runner = unittest.TextTestRunner(verbosity=2 if args.verbose else 1)
    result = runner.run(suite)

    if result.wasSuccessful():
        print(f"PYTHON_SUITES_OK gate={args.gate} files={len(chosen)} cases={cases}")
        return 0
    print(
        f"PYTHON_SUITES_FAIL gate={args.gate} files={len(chosen)} cases={cases} "
        f"failures={len(result.failures)} errors={len(result.errors)}",
        file=sys.stderr,
    )
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
