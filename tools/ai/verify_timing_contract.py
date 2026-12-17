"""R62-G P0 fixed-physics-frame / idle-freeze timing contract probe.

Verifies the R62-F server timing fix under:
  * request-interval invariance (0 / 5ms / 50ms / 500ms / 2s gaps),
  * idle freeze (2s idle between steps; no actor drift / extra physics),
  * PPO-update pause (3s pause mid-rollout; trajectory unchanged),
  * multi-env concurrent scheduling (4 servers with staggered requests).

Runs both MovementTrainingEnv (r62c) and RealMapTrainingEnv (Gatehouse L4)
through their real TCP servers under the cross-window heavy lock.
"""

from __future__ import annotations

import argparse
import json
import socket
import subprocess
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "authoring"))
sys.path.insert(0, str(ROOT / "tools" / "ai"))

from heavy_run_lock import HeavyRunLock  # noqa: E402
from movement_env_client import connect_with_retry as connect_movement  # noqa: E402
from real_map_env_client import connect_with_retry as connect_real_map  # noqa: E402

GODOT_EXE = r"D:\Godot\4.7.1\Godot_v4.7.1-stable_win64_console.exe"
ACTION_SEQUENCE = [17, 18, 19, 20, 21, 0, 22, 23, 24, 25, 5, 26]
FRAMES = 8


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


class Server:
    def __init__(self, kind: str, log_path: Path) -> None:
        self.kind = kind
        self.port = free_port()
        self.log_path = log_path
        script = (
            "tools/authoring/movement_env_server.gd"
            if kind == "movement"
            else "tools/authoring/real_map_env_server.gd"
        )
        self.log_file = log_path.open("w", encoding="utf-8")
        self.proc = subprocess.Popen(
            [
                GODOT_EXE,
                "--headless",
                "--fixed-fps",
                "60",
                "--path",
                str(ROOT),
                "--script",
                script,
                "--",
                "--port",
                str(self.port),
            ],
            cwd=str(ROOT),
            stdout=self.log_file,
            stderr=subprocess.STDOUT,
        )
        if kind == "movement":
            self.client = connect_movement(self.port, timeout=45)
        else:
            self.client = connect_real_map(self.port, timeout=60)

    def close(self) -> None:
        try:
            self.client.close()
        finally:
            try:
                self.proc.wait(timeout=5)
            except Exception:
                self.proc.kill()
            self.log_file.close()


def reset_env(client, kind: str, seed: int) -> tuple[np.ndarray, dict]:
    if kind == "movement":
        return client.reset(seed=seed, mode="fast", level="r62c")
    return client.reset(
        seed=seed, mode="fast", level="L4", map_id="gatehouse", nav_mode="hybrid"
    )


def step_record(client, action: int, frames: int = FRAMES) -> dict:
    obs, reward, terminated, truncated, info = client.step(action, frames=frames)
    return {
        "obs": obs.tolist(),
        "reward": float(reward),
        "terminated": bool(terminated),
        "truncated": bool(truncated),
        "position": list(info.get("position", [])),
        "path_length": float(info.get("path_length", 0.0)),
        "sim_time": float(info.get("sim_time", 0.0)),
        "steps": int(info.get("steps", 0)),
        "success": bool(info.get("success", False)),
    }


def run_trajectory(
    client,
    kind: str,
    seed: int,
    actions: list[int],
    delay_s: float = 0.0,
    pause_after: int | None = None,
    pause_s: float = 0.0,
) -> list[dict]:
    reset_env(client, kind, seed)
    rows: list[dict] = []
    for index, action in enumerate(actions):
        if delay_s > 0.0:
            time.sleep(delay_s)
        if pause_after is not None and index == pause_after and pause_s > 0.0:
            time.sleep(pause_s)
        rows.append(step_record(client, action))
    return rows


def compare_trajectories(a: list[dict], b: list[dict]) -> dict:
    max_obs = 0.0
    max_pos = 0.0
    max_reward = 0.0
    max_path = 0.0
    max_sim = 0.0
    for left, right in zip(a, b, strict=True):
        max_obs = max(
            max_obs,
            float(np.max(np.abs(np.asarray(left["obs"]) - np.asarray(right["obs"])))),
        )
        for axis in range(3):
            max_pos = max(
                max_pos,
                abs(float(left["position"][axis]) - float(right["position"][axis])),
            )
        max_reward = max(max_reward, abs(left["reward"] - right["reward"]))
        max_path = max(max_path, abs(left["path_length"] - right["path_length"]))
        max_sim = max(max_sim, abs(left["sim_time"] - right["sim_time"]))
        if (
            left["terminated"] != right["terminated"]
            or left["truncated"] != right["truncated"]
            or left["success"] != right["success"]
        ):
            max_obs = max(max_obs, 1.0)
    return {
        "length": len(a),
        "max_obs_diff": round(max_obs, 6),
        "max_position_diff": round(max_pos, 6),
        "max_reward_diff": round(max_reward, 6),
        "max_path_length_diff": round(max_path, 6),
        "max_sim_time_diff": round(max_sim, 6),
        "passed": max_obs < 1e-4
        and max_pos < 1e-3
        and max_reward < 1e-3
        and max_path < 1e-3
        and max_sim < 1e-3,
    }


def verify_single_env(kind: str, out_dir: Path) -> dict:
    server = Server(kind, out_dir / f"{kind}_single.log")
    try:
        reference = run_trajectory(server.client, kind, 50000, ACTION_SEQUENCE)
        result: dict = {
            "kind": kind,
            "reference_steps": len(reference),
            "sim_time_after_steps": reference[-1]["sim_time"],
            "expected_sim_time": round(len(reference) * FRAMES / 60.0, 3),
            "frame_accounting_passed": abs(
                reference[-1]["sim_time"] - len(reference) * FRAMES / 60.0
            )
            < 2e-3,
            "interval_invariance": {},
            "idle_drift": {},
            "ppo_pause": {},
        }
        # Different request intervals (includes idle gaps before every step).
        for delay in [0.005, 0.05, 0.5, 2.0]:
            rows = run_trajectory(
                server.client, kind, 50000, ACTION_SEQUENCE, delay_s=delay
            )
            result["interval_invariance"][f"{delay:.3f}s"] = compare_trajectories(
                reference, rows
            )
        # Explicit idle: stay step immediately vs after 2s idle.
        reset_env(server.client, kind, 50000)
        immediate = step_record(server.client, 0)
        reset_env(server.client, kind, 50000)
        time.sleep(2.0)
        delayed = step_record(server.client, 0)
        idle_delta = [
            abs(float(a) - float(b))
            for a, b in zip(immediate["position"], delayed["position"])
        ]
        result["idle_drift"] = {
            "idle_seconds": 2.0,
            "max_position_delta": round(max(idle_delta), 6),
            "obs_diff": round(
                float(
                    np.max(
                        np.abs(
                            np.asarray(immediate["obs"]) - np.asarray(delayed["obs"])
                        )
                    )
                ),
                6,
            ),
            "sim_time_equal": immediate["sim_time"] == delayed["sim_time"],
            "passed": max(idle_delta) < 1e-4,
        }
        # PPO update pause mid-rollout (3s idle after 5 steps).
        paused = run_trajectory(
            server.client,
            kind,
            50000,
            ACTION_SEQUENCE,
            pause_after=5,
            pause_s=3.0,
        )
        result["ppo_pause"] = {
            "pause_after_steps": 5,
            "pause_seconds": 3.0,
            **compare_trajectories(reference, paused),
        }
        result["passed"] = (
            result["frame_accounting_passed"]
            and all(row["passed"] for row in result["interval_invariance"].values())
            and result["idle_drift"]["passed"]
            and result["ppo_pause"]["passed"]
        )
        return result
    finally:
        server.close()


def verify_multi_env(kind: str, out_dir: Path, env_count: int = 4) -> dict:
    seeds = [50000 + index for index in range(env_count)]
    action_sets = [
        [((17 + index * 3 + step * 2) % 33) for step in range(10)]
        for index in range(env_count)
    ]
    # Serial per-seed references on one server.
    reference_server = Server(kind, out_dir / f"{kind}_multi_ref.log")
    references: list[list[dict]] = []
    try:
        for index in range(env_count):
            references.append(
                run_trajectory(
                    reference_server.client, kind, seeds[index], action_sets[index]
                )
            )
    finally:
        reference_server.close()
    servers = [
        Server(kind, out_dir / f"{kind}_multi_{index}.log")
        for index in range(env_count)
    ]
    results: list[list[dict]] = [[] for _ in range(env_count)]
    barrier = threading.Barrier(env_count)

    def worker(index: int) -> None:
        client = servers[index].client
        reset_env(client, kind, seeds[index])
        barrier.wait()
        rows: list[dict] = []
        for step_index, action in enumerate(action_sets[index]):
            # Staggered request timing across envs; one env pauses mid-rollout.
            time.sleep(0.005 * ((index + step_index) % 4))
            if index == 2 and step_index == 4:
                time.sleep(0.5)
            rows.append(step_record(client, action))
        results[index] = rows

    try:
        with ThreadPoolExecutor(max_workers=env_count) as pool:
            list(pool.map(worker, range(env_count)))
    finally:
        for server in servers:
            server.close()
    comparisons = [
        compare_trajectories(references[index], results[index])
        for index in range(env_count)
    ]
    return {
        "kind": kind,
        "env_count": env_count,
        "seeds": seeds,
        "per_env": comparisons,
        "passed": all(row["passed"] for row in comparisons),
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--tag", default="r62g-timing-contract")
    args = parser.parse_args()
    out = args.out.resolve()
    out.parent.mkdir(parents=True, exist_ok=True)
    work_dir = out.parent / f"{out.stem}_logs"
    work_dir.mkdir(parents=True, exist_ok=True)
    lock = HeavyRunLock(task=args.tag, project=str(ROOT), need_gb=4.0, timeout_s=900)
    if not lock.acquire():
        return 2
    try:
        report: dict = {"schema": 1, "kind": "r62g_timing_contract"}
        for kind in ["movement", "real_map"]:
            report[f"{kind}_single"] = verify_single_env(kind, work_dir)
            report[f"{kind}_multi"] = verify_multi_env(kind, work_dir)
        report["passed"] = all(
            report[f"{kind}_{scope}"]["passed"]
            for kind in ["movement", "real_map"]
            for scope in ["single", "multi"]
        )
        out.write_text(
            json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8"
        )
        for kind in ["movement", "real_map"]:
            single = report[f"{kind}_single"]
            multi = report[f"{kind}_multi"]
            print(
                f"{kind}: single_passed={single['passed']} "
                f"multi_passed={multi['passed']} "
                f"sim_time={single['sim_time_after_steps']}/"
                f"{single['expected_sim_time']}"
            )
            for label, row in single["interval_invariance"].items():
                print(
                    f"  interval {label}: passed={row['passed']} "
                    f"obs={row['max_obs_diff']} pos={row['max_position_diff']}"
                )
            print(
                "  idle_drift_passed=",
                single["idle_drift"]["passed"],
                "ppo_pause_passed=",
                single["ppo_pause"]["passed"],
            )
        print("TIMING_CONTRACT_WRITTEN", out, "passed=", report["passed"])
        return 0 if report["passed"] else 1
    finally:
        lock.release()


if __name__ == "__main__":
    raise SystemExit(main())
