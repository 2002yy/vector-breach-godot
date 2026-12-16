"""Run the R61-D bounded natural-match acceptance matrix.

Every cell is a headless probe_ai_perf.gd run through run_probe.py so the
cross-window heavy lock, timeout cleanup and memory sampling apply.

Stages:
  matrix      - 3 maps x 2 seeds x 4 AI arms (classic / team_brain /
                bot_decision / both), normal difficulty, personality off.
  difficulty  - 3 maps x seed 1 x easy/hard with the full new-AI switch on
                (normal is the matching `both` matrix cell).
  personality - Inferno seed 1 x assault/cautious/cooperative/mixed with the
                full new-AI switch on and normal difficulty.

Usage:
  py -3.12 tools/ai/run_r61d_acceptance.py --godot <exe> --project <repo> \
      --evidence <dir> [--stage all] [--rounds 1]
"""

from __future__ import annotations

import argparse
import subprocess
import sys
import time
from pathlib import Path

MAPS = ["inferno-classic-local", "mirage-classic-local", "dustline-depths"]
SEEDS = [1, 2]
ARMS = {
    "classic": ("t_off", "ct_off", "decision_off"),
    "team_brain": ("t_on", "ct_on", "decision_off"),
    "bot_decision": ("t_off", "ct_off", "decision_on"),
    "both": ("t_on", "ct_on", "decision_on"),
}


def _cells(stage: str) -> list[dict]:
    cells: list[dict] = []
    if stage in ("all", "matrix"):
        for map_id in MAPS:
            for seed in SEEDS:
                for arm, (t_flag, ct_flag, d_flag) in ARMS.items():
                    cells.append({
                        "name": f"{map_id}__{arm}__s{seed}",
                        "level": map_id, "t": t_flag, "ct": ct_flag,
                        "seed": seed, "decision": d_flag,
                        "difficulty": "normal", "personality_mode": "off",
                        "personality": "assault",
                    })
    if stage in ("all", "difficulty"):
        for map_id in MAPS:
            for difficulty in ("easy", "hard"):
                t_flag, ct_flag, d_flag = ARMS["both"]
                cells.append({
                    "name": f"{map_id}__both__s1__{difficulty}",
                    "level": map_id, "t": t_flag, "ct": ct_flag,
                    "seed": 1, "decision": d_flag,
                    "difficulty": difficulty, "personality_mode": "off",
                    "personality": "assault",
                })
    if stage in ("all", "personality"):
        map_id = "inferno-classic-local"
        t_flag, ct_flag, d_flag = ARMS["both"]
        for mode, personality in (
            ("fixed", "assault"), ("fixed", "cautious"),
            ("fixed", "cooperative"), ("mixed", "assault"),
        ):
            label = f"{mode}-{personality}" if mode == "fixed" else "mixed"
            cells.append({
                "name": f"{map_id}__both__s1__normal__{label}",
                "level": map_id, "t": t_flag, "ct": ct_flag,
                "seed": 1, "decision": d_flag,
                "difficulty": "normal", "personality_mode": mode,
                "personality": personality,
            })
    return cells


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--godot", required=True)
    parser.add_argument("--project", required=True)
    parser.add_argument("--evidence", required=True)
    parser.add_argument("--stage", choices=["all", "matrix", "difficulty", "personality"], default="all")
    parser.add_argument("--rounds", type=int, default=1)
    parser.add_argument("--timeout", type=float, default=900.0)
    parser.add_argument("--need-gb", type=float, default=1.5)
    args = parser.parse_args()
    project = Path(args.project).resolve()
    evidence = Path(args.evidence).resolve()
    evidence.mkdir(parents=True, exist_ok=True)
    runner = project / "tools" / "authoring" / "run_probe.py"
    cells = _cells(args.stage)
    failures = []
    for index, cell in enumerate(cells, 1):
        out_json = evidence / f"{cell['name']}.json"
        run_json = evidence / f"{cell['name']}-run.json"
        log_path = evidence / f"{cell['name']}.log"
        if out_json.exists() and out_json.stat().st_size > 100:
            print(f"[r61d] {index}/{len(cells)} skip existing {cell['name']}", flush=True)
            continue
        command = [
            sys.executable, str(runner),
            "--godot", args.godot,
            "--project", str(project),
            "--script", "tools/authoring/probe_ai_perf.gd",
            "--log", str(log_path),
            "--json", str(run_json),
            "--task", "r61d-" + cell["name"],
            "--timeout", str(args.timeout),
            "--lock-timeout", "3600",
            "--need-gb", str(args.need_gb),
            "--",
            str(out_json), cell["level"], cell["t"], cell["ct"],
            str(cell["seed"]), str(args.rounds), cell["decision"],
            cell["difficulty"], cell["personality_mode"],
            cell["personality"], "",
        ]
        began = time.time()
        print(f"[r61d] {index}/{len(cells)} start {cell['name']}", flush=True)
        result = subprocess.run(command, cwd=str(project), capture_output=True, text=True, encoding="utf-8", errors="replace")
        elapsed = time.time() - began
        tail = " | ".join(line.strip() for line in result.stdout.splitlines()[-2:])
        print(f"[r61d] {index}/{len(cells)} exit={result.returncode} wall={elapsed:.1f}s {cell['name']} :: {tail}", flush=True)
        if result.returncode != 0 or not out_json.exists():
            failures.append(cell["name"])
            log = log_path.read_text(encoding="utf-8", errors="replace") if log_path.exists() else ""
            print(f"[r61d] FAILED {cell['name']} log_tail={log[-500:]}", flush=True)
    print(f"[r61d] DONE cells={len(cells)} failures={len(failures)} {failures}", flush=True)
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
