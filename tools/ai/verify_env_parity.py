"""Verify fast-reset vs reload-reset physics/timing/task parity (R62-C P2)."""

from __future__ import annotations

import json
import random
import socket
import subprocess
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "authoring"))
sys.path.insert(0, str(ROOT / "tools" / "ai"))

from heavy_run_lock import HeavyRunLock  # noqa: E402
from movement_env_client import connect_with_retry  # noqa: E402


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def run_sequence(env, seed: int, actions: list[int], mode: str) -> dict:
    obs, info = env.reset(seed=seed, mode=mode)
    records = []
    for action in actions:
        obs, reward, terminated, truncated, step_info = env.step(action)
        records.append(
            {
                "obs": obs.tolist(),
                "reward": float(reward),
                "terminated": bool(terminated),
                "truncated": bool(truncated),
                "position": step_info.get("position"),
                "distance": step_info.get("distance"),
                "blocked": step_info.get("blocked"),
                "success": step_info.get("success"),
            }
        )
        if terminated or truncated:
            break
    return {"initial": info, "steps": records}


def main() -> int:
    out = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "env-parity.json"
    port = free_port()
    log_path = out.with_suffix(".log")
    lock = HeavyRunLock(
        task="r62c-env-parity", project=str(ROOT), need_gb=1.0, timeout_s=900
    )
    if not lock.acquire():
        return 2
    log_file = log_path.open("w", encoding="utf-8")
    proc = subprocess.Popen(
        [
            r"D:\Godot\4.7.1\Godot_v4.7.1-stable_win64_console.exe",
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
    try:
        env = connect_with_retry(port, timeout=30)
        cases = []
        max_obs_diff = 0.0
        max_reward_diff = 0.0
        max_position_diff = 0.0
        for seed in range(5):
            rng = random.Random(9000 + seed)
            actions = [rng.randrange(0, 33) for _ in range(15)]
            fast = run_sequence(env, seed, actions, "fast")
            reload = run_sequence(env, seed, actions, "reload")
            obs_diff = max(
                float(np.max(np.abs(np.asarray(a["obs"]) - np.asarray(b["obs"]))))
                for a, b in zip(fast["steps"], reload["steps"])
            )
            reward_diff = max(
                abs(a["reward"] - b["reward"])
                for a, b in zip(fast["steps"], reload["steps"])
            )
            position_diff = max(
                max(
                    abs(a["position"][index] - b["position"][index])
                    for index in range(3)
                )
                for a, b in zip(fast["steps"], reload["steps"])
            )
            max_obs_diff = max(max_obs_diff, obs_diff)
            max_reward_diff = max(max_reward_diff, reward_diff)
            max_position_diff = max(max_position_diff, position_diff)
            cases.append(
                {
                    "seed": seed,
                    "actions": len(actions),
                    "same_step_count": len(fast["steps"]) == len(reload["steps"]),
                    "max_obs_diff": obs_diff,
                    "max_reward_diff": reward_diff,
                    "max_position_diff": position_diff,
                    "fast_success": any(step["success"] for step in fast["steps"]),
                    "reload_success": any(step["success"] for step in reload["steps"]),
                }
            )
        # Rule policy parity: identical task outcomes over held-out seeds.
        rule_results = {}
        for mode in ("fast", "reload"):
            successes = 0
            returns = []
            for seed in range(50000, 50020):
                obs, info = env.reset(seed=seed, mode=mode)
                total = 0.0
                done = False
                while not done:
                    obs, reward, term, trunc, step_info = env.step(-1)
                    total += reward
                    done = term or trunc
                successes += 1 if step_info.get("success") else 0
                returns.append(total)
            rule_results[mode] = {
                "episodes": 20,
                "success_rate": successes / 20.0,
                "mean_return": round(float(np.mean(returns)), 4),
            }
        result = {
            "kind": "r62c_env_parity",
            "cases": cases,
            "max_obs_diff": max_obs_diff,
            "max_reward_diff": max_reward_diff,
            "max_position_diff": max_position_diff,
            "rule_policy": rule_results,
            "tolerance_note": "physics/observation identity within float/physics-contact tolerance; rare blocked-threshold flip can change one step reward by <=0.06; task outcomes must match",
            "passed": (
                max_obs_diff < 1e-3
                and max_reward_diff < 0.06
                and max_position_diff < 1e-2
                and all(
                    case["same_step_count"]
                    and case["fast_success"] == case["reload_success"]
                    for case in cases
                )
            ),
        }
        out.write_text(json.dumps(result, indent=2), encoding="utf-8")
        print(
            "ENV_PARITY",
            json.dumps(
                {
                    k: result[k]
                    for k in (
                        "max_obs_diff",
                        "max_reward_diff",
                        "max_position_diff",
                        "passed",
                        "rule_policy",
                    )
                },
                ensure_ascii=False,
            ),
        )
        env.close()
        return 0 if result["passed"] else 1
    finally:
        try:
            proc.wait(timeout=5)
        except Exception:
            proc.kill()
        log_file.close()
        lock.release()


if __name__ == "__main__":
    raise SystemExit(main())
