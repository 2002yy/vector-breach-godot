"""R62-F P0 benchmark: real-map env setup, rule stepping throughput, memory.

Runs 1 or N concurrent RealMapTrainingEnv servers under the cross-window heavy
lock, cycling a task mix across levels/maps (same protocol as training). Reports
steps/real-second including fast resets, reset time fraction, per-map setup and
process-tree memory. Used to choose the P2 training budget from measurements.
"""

from __future__ import annotations

import argparse
import json
import os
import socket
import subprocess
import sys
import threading
import time
from pathlib import Path

try:
    import psutil
except ImportError:  # pragma: no cover
    psutil = None

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "authoring"))
sys.path.insert(0, str(ROOT / "tools" / "ai"))

from heavy_run_lock import HeavyRunLock  # noqa: E402
from real_map_env_client import connect_with_retry  # noqa: E402

GODOT_EXE = r"D:\Godot\4.7.1\Godot_v4.7.1-stable_win64_console.exe"
DEFAULT_TASKS = "L4:gatehouse,L5:mirage-classic-local,L6:mirage-classic-local,L7:gatehouse,L7:mirage-classic-local"


def tree_memory_mb(root_pid: int) -> dict:
    if psutil is None:
        return {"pid": root_pid, "alive": False}
    try:
        root = psutil.Process(root_pid)
        processes = [root] + root.children(recursive=True)
    except (psutil.NoSuchProcess, psutil.AccessDenied):
        return {"pid": root_pid, "alive": False}
    private = 0.0
    working = 0.0
    peak_private = 0.0
    peak_working = 0.0
    alive = 0
    for process in processes:
        try:
            info = process.memory_info()
            alive += 1
            private += float(
                getattr(info, "private", 0) or getattr(info, "pagefile", 0)
            )
            working += float(info.rss)
            peak_private += float(getattr(info, "peak_pagefile", 0) or 0)
            peak_working += float(getattr(info, "peak_wset", 0) or 0)
        except (psutil.NoSuchProcess, psutil.AccessDenied):
            continue
    return {
        "pid": root_pid,
        "alive": alive > 0,
        "private_mb": round(private / (1024 * 1024), 1),
        "working_set_mb": round(working / (1024 * 1024), 1),
        "peak_private_mb": round(peak_private / (1024 * 1024), 1),
        "peak_working_set_mb": round(peak_working / (1024 * 1024), 1),
    }


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def launch(
    count: int, out_dir: Path, tag: str, log_files: list
) -> list[subprocess.Popen]:
    processes = []
    for index in range(count):
        port = free_port()
        log_file = (out_dir / f"bench_{tag}_e{index}.log").open("w", encoding="utf-8")
        log_files.append(log_file)
        proc = subprocess.Popen(
            [
                GODOT_EXE,
                "--headless",
                "--fixed-fps",
                "60",
                "--path",
                str(ROOT),
                "--script",
                "tools/authoring/real_map_env_server.gd",
                "--",
                "--port",
                str(port),
            ],
            cwd=str(ROOT),
            stdout=log_file,
            stderr=subprocess.STDOUT,
        )
        proc._bench_port = port  # type: ignore[attr-defined]
        processes.append(proc)
    return processes


def run_config(
    env_count: int,
    steps_per_env: int,
    tasks: list[tuple[str, str]],
    out_dir: Path,
    tag: str,
) -> dict:
    log_files: list = []
    processes = launch(env_count, out_dir, f"{tag}_{env_count}", log_files)
    clients = []
    try:
        for proc in processes:
            clients.append(
                connect_with_retry(int(proc._bench_port), timeout=60)  # type: ignore[attr-defined]
            )
        barrier = threading.Barrier(env_count + 1)
        counters = [0] * env_count
        episodes = [0] * env_count
        resets = [0] * env_count
        reset_wall = [0.0] * env_count
        errors: list[Exception] = []
        map_load_ms: dict[str, float] = {}

        def worker(index: int) -> None:
            client = clients[index]
            steps = 0
            episode_index = 0
            try:
                barrier.wait()
                while steps < steps_per_env:
                    level, map_id = tasks[episode_index % len(tasks)]
                    seed = 30000 + index * 10000 + episode_index
                    reset_began = time.time()
                    _obs, info = client.reset(
                        seed=seed,
                        mode="fast",
                        level=level,
                        map_id=map_id,
                        nav_mode="hybrid",
                    )
                    reset_wall[index] += time.time() - reset_began
                    resets[index] += 1
                    if map_id not in map_load_ms:
                        map_load_ms[map_id] = float(info.get("map_load_ms", 0.0))
                    done = False
                    while not done and steps < steps_per_env:
                        _obs, _reward, terminated, truncated, _info = client.step(-1)
                        steps += 1
                        counters[index] = steps
                        done = terminated or truncated
                    episodes[index] += 1
                    episode_index += 1
            except Exception as exc:  # pragma: no cover
                errors.append(exc)

        threads = [
            threading.Thread(target=worker, args=(index,), daemon=True)
            for index in range(env_count)
        ]
        for thread in threads:
            thread.start()
        barrier.wait()
        started = time.time()
        for thread in threads:
            thread.join()
        wall = time.time() - started
        if errors:
            raise errors[0]
        total_steps = sum(counters)
        total_episodes = sum(episodes)
        total_reset_wall = sum(reset_wall)
        server_mem = [tree_memory_mb(int(proc.pid)) for proc in processes]
        peak_private_sum = round(
            sum(float(item.get("peak_private_mb", 0.0)) for item in server_mem), 1
        )
        server_mem.append({"peak_private_sum_mb": peak_private_sum})
        if psutil is not None:
            info = psutil.Process(os.getpid()).memory_info()
            python_mem = {
                "pid": os.getpid(),
                "private_mb": round(
                    float(getattr(info, "private", 0) or getattr(info, "pagefile", 0))
                    / (1024 * 1024),
                    1,
                ),
            }
        else:
            python_mem = {"pid": os.getpid(), "private_mb": 0.0}
        return {
            "env_count": env_count,
            "tasks": [{"level": lv, "map_id": mid} for lv, mid in tasks],
            "steps_target": steps_per_env * env_count,
            "total_steps": total_steps,
            "episodes": total_episodes,
            "wall_seconds": round(wall, 3),
            "steps_per_real_second": round(total_steps / max(wall, 1e-6), 1),
            "resets": sum(resets),
            "reset_wall_seconds_sum_threads": round(total_reset_wall, 3),
            "reset_wall_fraction_per_env": round(
                total_reset_wall / max(wall * env_count, 1e-6), 4
            ),
            "map_load_ms": map_load_ms,
            "server_memory": server_mem,
            "server_peak_private_sum_mb": peak_private_sum,
            "python_memory": python_mem,
        }
    finally:
        for client in clients:
            try:
                client.close()
            except Exception:
                pass
        for proc in processes:
            try:
                proc.wait(timeout=5)
            except Exception:
                try:
                    proc.kill()
                    proc.wait(timeout=4)
                except Exception:
                    pass
        for log_file in log_files:
            try:
                log_file.close()
            except Exception:
                pass


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--envs", default="1,4")
    parser.add_argument("--steps-per-env", type=int, default=500)
    parser.add_argument("--tasks", default=DEFAULT_TASKS)
    parser.add_argument("--tag", default="real_map")
    args = parser.parse_args()
    out = args.out.resolve()
    out.parent.mkdir(parents=True, exist_ok=True)
    env_counts = [int(item) for item in args.envs.split(",") if item.strip()]
    tasks: list[tuple[str, str]] = []
    for item in args.tasks.split(","):
        if not item.strip():
            continue
        level, map_id = item.split(":", 1)
        tasks.append((level.strip(), map_id.strip()))
    lock = HeavyRunLock(
        task="r62f-real-map-bench",
        project=str(ROOT),
        need_gb=1.5 + 0.5 * max(env_counts),
        timeout_s=900,
    )
    if not lock.acquire():
        return 2
    report: dict = {
        "kind": "r62f_real_map_env_benchmark",
        "steps_per_env": args.steps_per_env,
        "configs": [],
        "notes": [
            "Each env is a headless Godot fixed-fps 60 RealMapTrainingEnv server.",
            "Rule action=-1 follows the authored navigation path; workers reset on done.",
            "Maps are cached per process (Gatehouse box collision + classic collision cache/nav graph).",
            "Memory is per process tree peak private (psutil).",
        ],
    }
    try:
        for env_count in env_counts:
            result = run_config(
                env_count, args.steps_per_env, tasks, out.parent, args.tag
            )
            report["configs"].append(result)
            print(
                "BENCH",
                env_count,
                "envs:",
                result["steps_per_real_second"],
                "steps/s",
                "reset_frac=",
                result["reset_wall_fraction_per_env"],
                "mem_mb=",
                result["server_peak_private_sum_mb"],
                flush=True,
            )
        base = report["configs"][0]["steps_per_real_second"]
        for config in report["configs"]:
            config["speedup_vs_first"] = round(
                config["steps_per_real_second"] / max(base, 1e-6), 2
            )
        report["lock_need_gb"] = lock.need_gb
        out.write_text(json.dumps(report, indent=2), encoding="utf-8")
        print("REAL_MAP_BENCHMARK_WRITTEN", out, flush=True)
        return 0
    finally:
        lock.release()


if __name__ == "__main__":
    raise SystemExit(main())
