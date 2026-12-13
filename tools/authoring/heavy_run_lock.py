"""Cross-project lock and commit preflight for heavy Godot runs.

Several agents share this machine and each can launch Godot. Per-project
serialization is not enough: a second project's probe still competes for the
same commit charge. This module provides one user-level lock plus a
commit-headroom check, so a heavy run either starts alone with enough headroom
or fails fast with a clear reason.

The lock is cooperative: `run_probe.py` participates, and any other runner can
call `acquire()` too. A plain `godot` invocation still bypasses it. A stale lock
(owner PID gone, or older than `STALE_SECONDS`) is reclaimed, so a crashed
runner cannot block the machine forever.

Lock file: %LOCALAPPDATA%\\OpenCodeHeavyRun\\godot-heavy.lock
"""

from __future__ import annotations

import ctypes
import json
import os
import time
from ctypes import wintypes
from pathlib import Path

LOCK_DIR = Path(os.environ.get("LOCALAPPDATA", str(Path.home()))) / "OpenCodeHeavyRun"
LOCK_PATH = LOCK_DIR / "godot-heavy.lock"
STALE_SECONDS = 3 * 60 * 60
DEFAULT_NEED_GB = 4.0
DEFAULT_TIMEOUT_S = 900.0
PROCESS_QUERY_LIMITED_INFORMATION = 0x1000


class PERFORMANCE_INFORMATION(ctypes.Structure):
    _fields_ = [
        ("cb", wintypes.DWORD),
        ("CommitTotal", ctypes.c_size_t),
        ("CommitLimit", ctypes.c_size_t),
        ("CommitPeak", ctypes.c_size_t),
        ("PhysicalTotal", ctypes.c_size_t),
        ("PhysicalAvailable", ctypes.c_size_t),
        ("SystemCache", ctypes.c_size_t),
        ("KernelTotal", ctypes.c_size_t),
        ("KernelPaged", ctypes.c_size_t),
        ("KernelNonpaged", ctypes.c_size_t),
        ("PageSize", ctypes.c_size_t),
        ("HandleCount", wintypes.DWORD),
        ("ProcessCount", wintypes.DWORD),
        ("ThreadCount", wintypes.DWORD),
    ]


def system_commit() -> dict:
    """System commit charge and limit in MiB (Windows GetPerformanceInfo)."""
    info = PERFORMANCE_INFORMATION()
    info.cb = ctypes.sizeof(info)
    if not ctypes.windll.psapi.GetPerformanceInfo(ctypes.byref(info), info.cb):
        return {}
    page = info.PageSize or 4096
    return {
        "commit_mb": round(info.CommitTotal * page / (1024 * 1024), 1),
        "commit_limit_mb": round(info.CommitLimit * page / (1024 * 1024), 1),
        "commit_peak_mb": round(info.CommitPeak * page / (1024 * 1024), 1),
    }


def commit_headroom_gb() -> float:
    info = system_commit()
    if not info:
        return float("inf")
    return (info.get("commit_limit_mb", 0.0) - info.get("commit_mb", 0.0)) / 1024.0


def process_alive(pid: int) -> bool:
    if pid <= 0:
        return False
    handle = ctypes.windll.kernel32.OpenProcess(
        PROCESS_QUERY_LIMITED_INFORMATION, False, pid
    )
    if not handle:
        return False
    ctypes.windll.kernel32.CloseHandle(handle)
    return True


def read_lock() -> dict | None:
    try:
        payload = json.loads(LOCK_PATH.read_text(encoding="utf-8"))
    except (FileNotFoundError, json.JSONDecodeError, OSError):
        return None
    return payload if isinstance(payload, dict) else None


def _stale(payload: dict) -> bool:
    started = float(payload.get("started", 0.0))
    if started <= 0.0 or time.time() - started > STALE_SECONDS:
        return True
    return not process_alive(int(payload.get("pid", 0)))


class HeavyRunLock:
    """Blocking acquire/release with commit preflight, usable as a context manager."""

    def __init__(
        self,
        task: str,
        project: str = "",
        need_gb: float = DEFAULT_NEED_GB,
        timeout_s: float = DEFAULT_TIMEOUT_S,
        poll_s: float = 5.0,
        log=print,
    ) -> None:
        self.task = task
        self.project = project
        self.need_gb = need_gb
        self.timeout_s = timeout_s
        self.poll_s = poll_s
        self.log = log
        self.token: dict | None = None
        self.wait_seconds = 0.0

    def acquire(self) -> bool:
        began = time.time()
        LOCK_DIR.mkdir(parents=True, exist_ok=True)
        while True:
            waited = time.time() - began
            self.wait_seconds = round(waited, 1)
            if waited > self.timeout_s:
                self.log(
                    f"HEAVY_LOCK_TIMEOUT task={self.task} waited={waited:.0f}s "
                    f"holder={(read_lock() or {}).get('task', '?')}"
                )
                return False
            headroom = commit_headroom_gb()
            if headroom < self.need_gb:
                self.log(
                    f"HEAVY_LOCK_WAIT_COMMIT task={self.task} headroom={headroom:.1f}GB "
                    f"need={self.need_gb:.1f}GB waited={waited:.0f}s"
                )
                time.sleep(self.poll_s)
                continue
            payload = {
                "pid": os.getpid(),
                "task": self.task,
                "project": self.project,
                "started": time.time(),
                "need_gb": self.need_gb,
            }
            try:
                fd = os.open(str(LOCK_PATH), os.O_CREAT | os.O_EXCL | os.O_WRONLY)
            except FileExistsError:
                holder = read_lock()
                if holder is None or _stale(holder):
                    self.log(f"HEAVY_LOCK_RECLAIM task={self.task} stale={holder}")
                    try:
                        LOCK_PATH.unlink()
                    except OSError:
                        pass
                    continue
                self.log(
                    f"HEAVY_LOCK_WAIT task={self.task} holder={holder.get('task', '?')} "
                    f"pid={holder.get('pid', 0)} waited={waited:.0f}s"
                )
                time.sleep(self.poll_s)
                continue
            with os.fdopen(fd, "w", encoding="utf-8") as handle:
                json.dump(payload, handle)
            self.token = payload
            self.log(
                f"HEAVY_LOCK_ACQUIRED task={self.task} headroom={headroom:.1f}GB "
                f"waited={self.wait_seconds}s"
            )
            return True

    def release(self) -> None:
        if self.token is None:
            return
        current = read_lock()
        if current and int(current.get("pid", 0)) == os.getpid():
            try:
                LOCK_PATH.unlink()
            except OSError:
                pass
        self.token = None

    def __enter__(self) -> "HeavyRunLock":
        if not self.acquire():
            raise TimeoutError(f"heavy-run lock not available for {self.task}")
        return self

    def __exit__(self, *_exc) -> None:
        self.release()


if __name__ == "__main__":
    import argparse

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("task")
    parser.add_argument("--project", default="")
    parser.add_argument("--need-gb", type=float, default=DEFAULT_NEED_GB)
    parser.add_argument("--timeout", type=float, default=DEFAULT_TIMEOUT_S)
    args = parser.parse_args()
    lock = HeavyRunLock(args.task, args.project, args.need_gb, args.timeout)
    if not lock.acquire():
        raise SystemExit(2)
    try:
        print(f"HEADROOM_GB={commit_headroom_gb():.2f}")
        input("press Enter to release\n")
    finally:
        lock.release()
