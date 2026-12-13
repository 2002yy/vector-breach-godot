"""Run a Godot probe with a hard timeout, process-tree cleanup and memory sampling.

Probe crashes used to leave Godot running (a script error aborts the caller
coroutine without quitting the process). This wrapper always ends the process
tree, and records what the run actually cost:

  * private commit of the Godot process (Windows PROCESS_MEMORY_COUNTERS_EX)
  * system commit charge (kernel32 GetPerformanceInfo)
  * whether the process had to be killed, and the exit code
  * memory after exit, so a leak or a leftover child is visible

Heavy runs take a cross-project lock (`heavy_run_lock.py`) and wait for commit
headroom before starting, so two windows cannot launch Godot probes at once. The
lock is cooperative and reclaims a stale owner; `--no-lock` opts out explicitly.

Usage:
  py -3.12 tools/authoring/run_probe.py --godot <exe> --project <repo> \
      --script tools/authoring/probe_retake.gd --log <log> --json <report> \
      --timeout 600 -- <script args...>
"""

from __future__ import annotations

import argparse
import ctypes
import json
import subprocess
import sys
import time
from ctypes import wintypes
from pathlib import Path

from heavy_run_lock import HeavyRunLock, system_commit


class PROCESS_MEMORY_COUNTERS_EX(ctypes.Structure):
    _fields_ = [
        ("cb", wintypes.DWORD),
        ("PageFaultCount", wintypes.DWORD),
        ("PeakWorkingSetSize", ctypes.c_size_t),
        ("WorkingSetSize", ctypes.c_size_t),
        ("QuotaPeakPagedPoolUsage", ctypes.c_size_t),
        ("QuotaPagedPoolUsage", ctypes.c_size_t),
        ("QuotaPeakNonPagedPoolUsage", ctypes.c_size_t),
        ("QuotaNonPagedPoolUsage", ctypes.c_size_t),
        ("PagefileUsage", ctypes.c_size_t),
        ("PeakPagefileUsage", ctypes.c_size_t),
        ("PrivateUsage", ctypes.c_size_t),
    ]


def process_memory(handle) -> dict:
    counters = PROCESS_MEMORY_COUNTERS_EX()
    counters.cb = ctypes.sizeof(counters)
    ok = ctypes.windll.psapi.GetProcessMemoryInfo(
        handle, ctypes.byref(counters), counters.cb
    )
    if not ok:
        return {}
    return {
        "private_mb": round(counters.PrivateUsage / (1024 * 1024), 1),
        "working_set_mb": round(counters.WorkingSetSize / (1024 * 1024), 1),
    }


class PROCESSENTRY32W(ctypes.Structure):
    _fields_ = [
        ("dwSize", wintypes.DWORD),
        ("cntUsage", wintypes.DWORD),
        ("th32ProcessID", wintypes.DWORD),
        ("th32DefaultHeapID", ctypes.POINTER(ctypes.c_ulong)),
        ("th32ModuleID", wintypes.DWORD),
        ("cntThreads", wintypes.DWORD),
        ("th32ParentProcessID", wintypes.DWORD),
        ("pcPriClassBase", ctypes.c_long),
        ("dwFlags", wintypes.DWORD),
        ("szExeFile", wintypes.WCHAR * 260),
    ]


def godot_processes(parent_pid: int | None = None) -> list[dict]:
    """Live Godot processes, optionally only this wrapper's own process tree.

    Other agents on this machine also run Godot probes; unscoped sampling both
    inflates the memory numbers and would make the wrapper kill somebody else's
    work. With `parent_pid`, only that process and its direct children count.
    """
    TH32CS_SNAPPROCESS = 0x00000002
    snapshot = ctypes.windll.kernel32.CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0)
    if snapshot == -1:
        return []
    entry = PROCESSENTRY32W()
    entry.dwSize = ctypes.sizeof(entry)
    found = []
    try:
        if not ctypes.windll.kernel32.Process32FirstW(snapshot, ctypes.byref(entry)):
            return []
        while True:
            name = str(entry.szExeFile)
            pid = int(entry.th32ProcessID)
            parent = int(entry.th32ParentProcessID)
            owned = parent_pid is None or pid == parent_pid or parent == parent_pid
            if owned and name.lower().startswith("godot"):
                handle = ctypes.windll.kernel32.OpenProcess(
                    0x0400 | 0x0010, False, pid
                )
                if handle:
                    memory = process_memory(handle)
                    ctypes.windll.kernel32.CloseHandle(handle)
                    if memory:
                        found.append({"pid": pid, **memory})
            if not ctypes.windll.kernel32.Process32NextW(snapshot, ctypes.byref(entry)):
                break
    finally:
        ctypes.windll.kernel32.CloseHandle(snapshot)
    return found


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--godot", required=True)
    parser.add_argument("--project", required=True)
    parser.add_argument("--script", required=True)
    parser.add_argument("--log", required=True)
    parser.add_argument("--json", required=True)
    parser.add_argument("--timeout", type=float, default=900.0)
    # Cross-project heavy-run lock: another window may also be running Godot.
    parser.add_argument("--task", default="")
    parser.add_argument("--need-gb", type=float, default=4.0)
    parser.add_argument("--lock-timeout", type=float, default=900.0)
    parser.add_argument("--no-lock", action="store_true")
    parser.add_argument("script_args", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    script_args = [a for a in args.script_args if a != "--"]
    task = args.task or Path(args.script).stem
    lock = HeavyRunLock(
        task=task,
        project=args.project,
        need_gb=args.need_gb,
        timeout_s=args.lock_timeout,
    )
    if args.no_lock:
        lock = None
    elif not lock.acquire():
        return 2

    command = [
        args.godot, "--headless", "--fixed-fps", "60", "--path", args.project,
        "--script", args.script,
    ]
    if script_args:
        command += ["--", *script_args]

    timeline = []
    peak_private = 0.0
    peak_commit = 0.0
    log_path = Path(args.log)
    log_path.parent.mkdir(parents=True, exist_ok=True)
    began = time.time()
    with log_path.open("w", encoding="utf-8") as log:
        process = subprocess.Popen(command, stdout=log, stderr=subprocess.STDOUT,
                                   cwd=args.project)
        handle = ctypes.windll.kernel32.OpenProcess(0x0400 | 0x0010, False,
                                                    process.pid)
        killed = False
        sample = 0
        while process.poll() is None:
            if time.time() - began > args.timeout:
                killed = True
                subprocess.run(
                    ["taskkill", "/T", "/F", "/PID", str(process.pid)],
                    capture_output=True,
                )
                break
            if sample % 10 == 0:
                # The console launcher forks the real engine; only this wrapper's
                # own tree is sampled, never another agent's probe.
                procs = godot_processes(process.pid)
                system = system_commit()
                if procs:
                    private = max(p["private_mb"] for p in procs)
                    peak_private = max(peak_private, private)
                    timeline.append(
                        {"t": round(time.time() - began, 1),
                         "private_mb": private,
                         "processes": len(procs),
                         "commit_mb": system.get("commit_mb")}
                    )
                peak_commit = max(peak_commit, system.get("commit_mb", 0.0))
            sample += 1
            time.sleep(0.1)
        code = process.wait(timeout=30) if not killed else -9
        if handle:
            ctypes.windll.kernel32.CloseHandle(handle)
        # quit(0) does not always end the engine process (pending resources), so
        # kill whatever is left of *this* tree; never touch other Godot runs.
        time.sleep(1.0)
        leftovers = godot_processes(process.pid)
        for entry in leftovers:
            subprocess.run(
                ["taskkill", "/T", "/F", "/PID", str(entry["pid"])],
                capture_output=True,
            )
        time.sleep(0.5)
        still_alive = godot_processes(process.pid)

    after = system_commit()
    report = {
        "schema": 1,
        "script": args.script,
        "exit_code": code,
        "killed_by_timeout": killed,
        "wall_s": round(time.time() - began, 1),
        "peak_private_mb": peak_private,
        "peak_system_commit_mb": max(peak_commit, after.get("commit_mb", 0.0)),
        "system_commit_after_exit_mb": after.get("commit_mb"),
        "commit_limit_mb": after.get("commit_limit_mb"),
        "leftover_godot_processes": leftovers,
        "still_alive_after_cleanup": still_alive,
        "heavy_lock": {
            "enabled": lock is not None,
            "task": task,
            "waited_s": lock.wait_seconds if lock is not None else 0.0,
        },
        "samples": timeline[:: max(1, len(timeline) // 40)],
    }
    Path(args.json).write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(
        f"PROBE_RUN exit={code} killed={killed} wall={report['wall_s']}s "
        f"peak_private={peak_private}MB peak_commit={report['peak_system_commit_mb']}MB "
        f"leftovers={len(leftovers)} alive_after={len(still_alive)} "
        f"lock_wait={report['heavy_lock']['waited_s']}s"
    )
    if lock is not None:
        lock.release()
    return 0 if code == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
