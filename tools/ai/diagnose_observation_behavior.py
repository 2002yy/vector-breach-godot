"""R64-A P0 rule-baseline observation-behavior diagnostics.

Runs ObservationBehaviorEnv scenarios with the formal BotViewControl rule
baseline and a no-scan negative control, then reports smoothness/periodicity,
gaze coverage, memory-attention response and threat-detection metrics.
"""

from __future__ import annotations

import argparse
import json
import socket
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "authoring"))
sys.path.insert(0, str(ROOT / "tools" / "ai"))

from heavy_run_lock import HeavyRunLock  # noqa: E402
from observation_env_client import (  # noqa: E402
    FEATURE_DIM,
    OBSERVATION_CONTROLS,
    OBSERVATION_SCENARIOS,
    connect_with_retry,
)
from observation_metrics import episode_metrics, summarize_metrics  # noqa: E402

GODOT_EXE = r"D:\Godot\4.7.1\Godot_v4.7.1-stable_win64_console.exe"


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def validate_observation(obs: dict) -> None:
    features = obs.get("features")
    if not isinstance(features, list) or len(features) != FEATURE_DIM:
        raise ValueError(f"expected {FEATURE_DIM} features")
    for value in features:
        if not isinstance(value, (int, float)):
            raise ValueError(f"non-numeric feature: {value!r}")
    if "threats" in obs:
        raise ValueError("observation must not expose hidden threats")
    if "scenario" in obs or "control" in obs:
        raise ValueError("observation must not expose experiment labels")
    if bool(obs.get("memory_active", False)) and not isinstance(
        obs.get("memory"), dict
    ):
        raise ValueError("active memory must expose legal memory metadata")


def run_episode(
    client, seed: int, scenario: str, control: str, max_steps: int = 200
) -> dict:
    obs, info = client.reset(seed, scenario, control)
    validate_observation(obs)
    actual_scenario = str(info.get("scenario", ""))
    actual_control = str(info.get("control", ""))
    if actual_scenario != scenario or actual_control != control:
        raise ValueError(
            "env returned different labels: "
            f"requested=({scenario!r}, {control!r}) "
            f"actual=({actual_scenario!r}, {actual_control!r})"
        )
    rows = [info]
    steps = 0
    done = False
    while not done and steps < max_steps:
        obs, _reward, terminated, truncated, step_info = client.step()
        validate_observation(obs)
        rows.append(step_info)
        steps += 1
        done = bool(terminated or truncated)
    metrics = episode_metrics(rows)
    metrics["scenario"] = actual_scenario
    metrics["control"] = actual_control
    metrics["seed"] = seed
    metrics["steps"] = steps
    return metrics


def _parse_label_list(raw: str, supported: list[str], flag: str) -> list[str]:
    values = [item.strip() for item in raw.split(",") if item.strip()]
    if not values:
        raise ValueError(f"{flag} must name at least one value")
    unknown = sorted(set(values) - set(supported))
    if unknown:
        raise ValueError(
            f"{flag} has unsupported values {unknown}; supported={supported}"
        )
    return values


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--scenarios", default=",".join(OBSERVATION_SCENARIOS))
    parser.add_argument("--seeds", default="64000,64001,64002,64003,64004")
    parser.add_argument("--controls", default=",".join(OBSERVATION_CONTROLS))
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--tag", default="r64a-observation-baseline")
    args = parser.parse_args()
    try:
        scenarios = _parse_label_list(
            args.scenarios, OBSERVATION_SCENARIOS, "--scenarios"
        )
        controls = _parse_label_list(args.controls, OBSERVATION_CONTROLS, "--controls")
        seeds = [int(item.strip()) for item in args.seeds.split(",") if item.strip()]
        if not seeds:
            raise ValueError("--seeds must name at least one seed")
    except ValueError as exc:
        parser.error(str(exc))
    out = args.out.resolve()
    out.parent.mkdir(parents=True, exist_ok=True)
    port = free_port()
    log_file = out.with_suffix(".server.log").open("w", encoding="utf-8")
    lock = HeavyRunLock(task=args.tag, project=str(ROOT), need_gb=0.5, timeout_s=900)
    if not lock.acquire():
        return 2
    proc = subprocess.Popen(
        [
            GODOT_EXE,
            "--headless",
            "--fixed-fps",
            "60",
            "--path",
            str(ROOT),
            "--script",
            "tools/authoring/observation_env_server.gd",
            "--",
            "--port",
            str(port),
        ],
        cwd=str(ROOT),
        stdout=log_file,
        stderr=subprocess.STDOUT,
    )
    try:
        client = connect_with_retry(port, timeout=60)
        started = time.time()
        episodes: list[dict] = []
        for control in controls:
            for scenario in scenarios:
                for seed in seeds:
                    episodes.append(run_episode(client, seed, scenario, control))
        report = {
            "schema": 1,
            "kind": "r64a_observation_behavior_baseline",
            "scenarios": scenarios,
            "seeds": seeds,
            "controls": controls,
            "elapsed_seconds": round(time.time() - started, 2),
            "by_control": {},
            "episodes": episodes,
        }
        for control in controls:
            subset = [episode for episode in episodes if episode["control"] == control]
            by_scenario = {}
            for scenario in scenarios:
                scenario_subset = [
                    episode for episode in subset if episode["scenario"] == scenario
                ]
                if scenario_subset:
                    by_scenario[scenario] = summarize_metrics(scenario_subset)
            report["by_control"][control] = {
                "overall": summarize_metrics(subset),
                "by_scenario": by_scenario,
            }
        out.write_text(
            json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8"
        )
        client.close()
        for control in controls:
            print(
                "CONTROL",
                control,
                json.dumps(
                    report["by_control"][control]["overall"], ensure_ascii=False
                ),
                flush=True,
            )
            for scenario, summary in report["by_control"][control][
                "by_scenario"
            ].items():
                print(
                    " ",
                    scenario,
                    json.dumps(
                        {
                            key: summary[key]
                            for key in (
                                "task_success_rate",
                                "detection_rate",
                                "mean_detection_latency",
                                "mean_alert_exposure",
                                "occupied_bins",
                                "gaze_entropy",
                                "view_periodicity",
                                "fixation_fraction",
                                "mean_fixation_seconds",
                                "direction_reversals_per_second",
                                "attention_acquired_rate",
                                "attention_latency",
                                "mean_abs_turn_rate",
                            )
                        },
                        ensure_ascii=False,
                    ),
                    flush=True,
                )
        print("OBSERVATION_DIAGNOSTICS_WRITTEN", out, flush=True)
        return 0
    finally:
        try:
            proc.wait(timeout=5)
        except Exception:
            proc.kill()
        log_file.close()
        lock.release()


if __name__ == "__main__":
    raise SystemExit(main())
