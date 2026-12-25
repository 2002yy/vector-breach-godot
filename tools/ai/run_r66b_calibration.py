"""Run the R66-B bounded difficulty/personality calibration matrix.

Every cell is a headless probe_ai_perf.gd run through run_probe.py so the
cross-window heavy lock, timeout cleanup and memory sampling apply. Evidence
is resumable: cells with an existing non-empty JSON report are skipped.

Stages (all coordinates are complete real matches, 1 round by default):
  difficulty  - 3 maps x 3 seeds (1,2,3) x easy/normal/hard, full AI
                (TeamBrain + BotDecision), mixed personalities.
  personality - 2 maps x 2 seeds x normal, fixed assault/cautious/cooperative
                and neutral (personality off), full AI.
  decision    - 3 maps x 2 seeds x easy/normal with BotDecision off
                (TeamBrain only), mixed personalities.

Usage:
  py -3.12 tools/ai/run_r66b_calibration.py --godot <exe> --project <repo> \
      --evidence <dir> [--stage all|difficulty|personality|decision] [--rounds 1]
"""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
import time
from pathlib import Path

MAPS = ["inferno-classic-local", "mirage-classic-local", "dustline-depths"]
DIFFICULTIES = ["easy", "normal", "hard"]
DIFFICULTY_SEEDS = [1, 2, 3]
PERSONALITY_MAPS = ["inferno-classic-local", "dustline-depths"]
FIXED_PERSONALITIES = [
    ("fixed", "assault", "fixed_assault"),
    ("fixed", "cautious", "fixed_cautious"),
    ("fixed", "cooperative", "fixed_cooperative"),
    ("off", "assault", "neutral"),
]
DECISION_DIFFICULTIES = ["easy", "normal"]


def build_cells(stages: set[str]) -> list[dict]:
    cells: list[dict] = []

    def add(stage: str, name: str, **values) -> None:
        cells.append({"stage": stage, "name": name, **values})

    if "difficulty" in stages:
        for map_id in MAPS:
            for seed in DIFFICULTY_SEEDS:
                for difficulty in DIFFICULTIES:
                    add(
                        "difficulty",
                        f"{map_id}__diff_{difficulty}__mixed__s{seed}",
                        level=map_id,
                        seed=seed,
                        difficulty=difficulty,
                        decision="decision_on",
                        personality_mode="mixed",
                        personality="assault",
                    )
    if "personality" in stages:
        for map_id in PERSONALITY_MAPS:
            for seed in (1, 2):
                for mode, personality, label in FIXED_PERSONALITIES:
                    add(
                        "personality",
                        f"{map_id}__pers_{label}__normal__s{seed}",
                        level=map_id,
                        seed=seed,
                        difficulty="normal",
                        decision="decision_on",
                        personality_mode=mode,
                        personality=personality,
                    )
    if "decision" in stages:
        for map_id in MAPS:
            for seed in (1, 2):
                for difficulty in DECISION_DIFFICULTIES:
                    add(
                        "decision",
                        f"{map_id}__decision_off__{difficulty}__mixed__s{seed}",
                        level=map_id,
                        seed=seed,
                        difficulty=difficulty,
                        decision="decision_off",
                        personality_mode="mixed",
                        personality="assault",
                    )
    return cells


def probe_args(cell: dict, out_json: Path, rounds: int) -> list[str]:
    """Build the positional probe_ai_perf.gd arguments after the separator."""
    return [
        str(out_json),
        cell["level"],
        "t_on",
        "ct_on",
        str(cell["seed"]),
        str(rounds),
        cell["decision"],
        cell["difficulty"],
        cell["personality_mode"],
        cell["personality"],
        "",
        "improved",
        "off",
    ]


def cached_report_ok(path: Path, cell: dict, rounds: int) -> bool:
    """Return True only for a complete ai_perf report matching this cell."""
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return False
    if not isinstance(data, dict) or data.get("kind") != "ai_perf":
        return False
    expected = {
        "level": cell["level"],
        "seed": int(cell["seed"]),
        "t_on": True,
        "ct_on": True,
        "decision_on": cell["decision"] == "decision_on",
        "difficulty": cell["difficulty"],
        "personality_mode": cell["personality_mode"],
        "personality": cell["personality"],
        "observation_mode": "off",
        "local_avoidance_mode": "improved",
        "weapon_preference": [],
    }
    for key, value in expected.items():
        if data.get(key) != value:
            return False
    round_rows = data.get("rounds")
    if not isinstance(round_rows, list) or len(round_rows) < rounds:
        return False
    for round_data in round_rows[:rounds]:
        if not isinstance(round_data, dict):
            return False
        if bool(round_data.get("stopped_by_wall_limit", False)):
            return False
    return True


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--godot", required=True)
    parser.add_argument("--project", required=True)
    parser.add_argument("--evidence", required=True)
    parser.add_argument(
        "--stage",
        choices=["all", "difficulty", "personality", "decision"],
        default="all",
    )
    parser.add_argument("--rounds", type=int, default=1)
    parser.add_argument("--timeout", type=float, default=900.0)
    parser.add_argument("--need-gb", type=float, default=1.5)
    parser.add_argument(
        "--only",
        default="",
        help="optional comma-separated cell name substring filter",
    )
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error("--rounds must be >= 1")
    stages = (
        {"difficulty", "personality", "decision"}
        if args.stage == "all"
        else {args.stage}
    )
    project = Path(args.project).resolve()
    evidence = Path(args.evidence).resolve()
    evidence.mkdir(parents=True, exist_ok=True)
    runner = project / "tools" / "authoring" / "run_probe.py"
    cells = build_cells(stages)
    if args.only:
        filters = [part.strip() for part in args.only.split(",") if part.strip()]
        cells = [
            cell for cell in cells if any(token in cell["name"] for token in filters)
        ]
    failures = []
    for index, cell in enumerate(cells, 1):
        out_json = evidence / f"{cell['name']}.json"
        run_json = evidence / f"{cell['name']}-run.json"
        log_path = evidence / f"{cell['name']}.log"
        if cached_report_ok(out_json, cell, args.rounds):
            print(
                f"[r66b] {index}/{len(cells)} skip existing {cell['name']}", flush=True
            )
            continue
        command = [
            sys.executable,
            str(runner),
            "--godot",
            args.godot,
            "--project",
            str(project),
            "--script",
            "tools/authoring/probe_ai_perf.gd",
            "--log",
            str(log_path),
            "--json",
            str(run_json),
            "--task",
            "r66b-" + cell["name"],
            "--timeout",
            str(args.timeout),
            "--lock-timeout",
            "3600",
            "--need-gb",
            str(args.need_gb),
            "--",
            *probe_args(cell, out_json, args.rounds),
        ]
        began = time.time()
        print(f"[r66b] {index}/{len(cells)} start {cell['name']}", flush=True)
        result = subprocess.run(
            command,
            cwd=str(project),
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
        )
        elapsed = time.time() - began
        tail = " | ".join(line.strip() for line in result.stdout.splitlines()[-2:])
        print(
            f"[r66b] {index}/{len(cells)} exit={result.returncode} "
            f"wall={elapsed:.1f}s {cell['name']} :: {tail}",
            flush=True,
        )
        if result.returncode != 0 or not cached_report_ok(out_json, cell, args.rounds):
            failures.append(cell["name"])
            log = (
                log_path.read_text(encoding="utf-8", errors="replace")
                if log_path.exists()
                else ""
            )
            print(
                f"[r66b] FAILED {cell['name']} log_tail={log[-500:]}",
                flush=True,
            )
    print(
        f"[r66b] DONE cells={len(cells)} failures={len(failures)} {failures}",
        flush=True,
    )
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
