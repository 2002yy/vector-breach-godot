"""R62-D P3 benchmark: 1/2/4 lightweight MovementTrainingEnv servers.

Measures concurrent stepping throughput (rule actions, fast resets) and process
memory for each environment count, reusing one heavy-run lock for the whole
sweep. Full-map processes are never started. Results let the experiment choose
parallelism from measured benefit and headroom rather than assumption.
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
except ImportError:  # pragma: no cover - local environment has psutil
    psutil = None

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "authoring"))
sys.path.insert(0, str(ROOT / "tools" / "ai"))

from heavy_run_lock import HeavyRunLock  # noqa: E402
from movement_env_client import connect_with_retry  # noqa: E402

GODOT_EXE = r"D:\Godot\4.7.1\Godot_v4.7.1-stable_win64_console.exe"


def tree_memory_mb(root_pid: int) -> dict:
    """Sum private/working-set memory for one console-launcher process tree."""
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
        "processes": alive,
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
                "tools/authoring/movement_env_server.gd",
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
    env_count: int, steps_per_env: int, level: str, out_dir: Path, tag: str
) -> dict:
    log_files: list = []
    processes = launch(env_count, out_dir, f"{tag}_{env_count}", log_files)
    clients = []
    try:
        for proc in processes:
            clients.append(
                connect_with_retry(int(proc._bench_port), timeout=45)  # type: ignore[attr-defined]
            )
        # Warm up each env once so lazy scene/actor setup is excluded.
        for index, client in enumerate(clients):
            client.reset(seed=seed_for(index), mode="fast", level=level)
        barrier = threading.Barrier(env_count + 1)
        counters = [0] * env_count
        errors: list[Exception] = []

        def worker(index: int) -> None:
            client = clients[index]
            seed = seed_for(index)
            steps = 0
            try:
                barrier.wait()
                while steps < steps_per_env:
                    _obs, _reward, terminated, truncated, _info = client.step(-1)
                    steps += 1
                    counters[index] = steps
                    if terminated or truncated:
                        seed += env_count * 1000 + 1
                        client.reset(seed=seed, mode="fast", level=level)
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
        time.sleep(0.1)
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
                "working_set_mb": round(float(info.rss) / (1024 * 1024), 1),
            }
        else:
            python_mem = {"pid": os.getpid(), "private_mb": 0.0}
        return {
            "env_count": env_count,
            "level": level,
            "steps_per_env": steps_per_env,
            "total_steps": total_steps,
            "wall_seconds": round(wall, 3),
            "steps_per_real_second": round(total_steps / max(wall, 1e-6), 1),
            "server_memory": server_mem,
            "server_peak_private_sum_mb": peak_private_sum,
            "server_working_set_sum_mb": round(
                sum(float(item.get("working_set_mb", 0.0)) for item in server_mem),
                1,
            ),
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
                proc.wait(timeout=4)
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


def seed_for(index: int) -> int:
    return 30000 + index * 1000


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--envs", default="1,2,4")
    parser.add_argument("--steps-per-env", type=int, default=400)
    parser.add_argument("--level", default="L2")
    parser.add_argument("--tag", default="throughput")
    args = parser.parse_args()
    out = args.out.resolve()
    out.parent.mkdir(parents=True, exist_ok=True)
    env_counts = [int(item) for item in args.envs.split(",") if item.strip()]
    lock = HeavyRunLock(
        task="r62d-multi-env-bench",
        project=str(ROOT),
        need_gb=1.2 + 0.5 * max(env_counts),
        timeout_s=900,
    )
    if not lock.acquire():
        return 2
    report: dict = {
        "kind": "r62d_multi_env_benchmark",
        "level": args.level,
        "steps_per_env": args.steps_per_env,
        "configs": [],
        "notes": [
            "Each env is an independent headless Godot fixed-fps 60 server.",
            "Workers step concurrently using rule actions and fast resets on episode end.",
            "Memory is sampled after the measured run; peak_private is per-process peak.",
        ],
    }
    try:
        for env_count in env_counts:
            result = run_config(
                env_count, args.steps_per_env, args.level, out.parent, args.tag
            )
            report["configs"].append(result)
            print(
                "BENCH",
                env_count,
                "envs:",
                result["steps_per_real_second"],
                "steps/s",
                "servers_peak_private_mb=",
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
        print("BENCHMARK_WRITTEN", out, flush=True)
        return 0
    finally:
        lock.release()


if __name__ == "__main__":
    raise SystemExit(main())
