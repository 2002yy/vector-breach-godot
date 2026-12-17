"""R62-F P1 hybrid navigation comparison on RealMapTrainingEnv.

Schemes:
  rule          - authored global path + rule local steering (action=-1)
  learned_local - policy actions toward final goal directly (no global path)
  hybrid        - authored global path waypoints + policy local actions +
                  rule-steering fallback after repeated blocked/no-move steps

Evaluates a policy JSON (102-dim input, e.g. R62-D/E or R62-F trained weights)
zero-shot or trained across real maps/levels; records arrival, path efficiency,
blocked/stationary/fallback rates, sim time, inference cost and action entropy.
Uses the existing cross-window heavy lock; no formal AI changes.
"""

from __future__ import annotations

import argparse
import json
import socket
import subprocess
import sys
import time
from collections import Counter
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "authoring"))
sys.path.insert(0, str(ROOT / "tools" / "ai"))

from heavy_run_lock import HeavyRunLock  # noqa: E402
from move_schema import TRAINING_FEATURE_DIM  # noqa: E402
from real_map_env_client import connect_with_retry  # noqa: E402

GODOT_EXE = r"D:\Godot\4.7.1\Godot_v4.7.1-stable_win64_console.exe"
DEFAULT_TASKS = [
    ("gatehouse", "L4"),
    ("gatehouse", "L7"),
    ("mirage-classic-local", "L5"),
    ("mirage-classic-local", "L6"),
    ("mirage-classic-local", "L7"),
    ("dustline-depths", "L5"),
    ("dustline-depths", "L7"),
    ("inferno-classic-local", "L5"),
    ("inferno-classic-local", "L7"),
]


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


class NumpyPolicy:
    def __init__(self, path: Path) -> None:
        data = json.loads(path.read_text(encoding="utf-8"))
        self.input_dim = int(data.get("input_dim", 0))
        if self.input_dim != TRAINING_FEATURE_DIM:
            raise ValueError(
                f"expected {TRAINING_FEATURE_DIM}-dim policy, got {self.input_dim}"
            )
        self.mean = np.asarray(data["normalization"]["mean"], dtype=np.float32)
        self.std = np.asarray(data["normalization"]["std"], dtype=np.float32)
        self.std = np.where(np.abs(self.std) < 1e-6, 1.0, self.std)
        self.layers = []
        for layer in data["layers"]:
            weight = np.asarray(layer["weight"], dtype=np.float32)
            bias = np.asarray(layer["bias"], dtype=np.float32)
            self.layers.append((weight, bias))
        self.metadata = data.get("metadata", {})
        self.path = str(path)

    def logits(self, raw_obs: np.ndarray) -> np.ndarray:
        x = (np.asarray(raw_obs, dtype=np.float32) - self.mean) / self.std
        if x.ndim == 1:
            x = x[None, :]
        for index, (weight, bias) in enumerate(self.layers):
            x = x @ weight.T + bias
            if index < len(self.layers) - 1:
                x = np.maximum(x, 0.0)
        return x

    def action(self, raw_obs: np.ndarray) -> int:
        return int(np.argmax(self.logits(raw_obs)[0]))


def run_episode(
    env,
    policy: NumpyPolicy | None,
    scheme: str,
    map_id: str,
    level: str,
    seed: int,
    fallback_blocked_streak: int = 2,
    fallback_stagnant_steps: int = 8,
    fallback_duration: int = 6,
) -> dict:
    nav_mode = {
        "rule": "rule",
        "learned_local": "direct",
        "hybrid": "hybrid",
    }[scheme]
    reset_began = time.perf_counter()
    obs, info = env.reset(
        seed=seed, mode="fast", level=level, map_id=map_id, nav_mode=nav_mode
    )
    reset_ms = (time.perf_counter() - reset_began) * 1000.0
    initial_goal_distance = max(float(info.get("distance_to_goal", 1.0)), 1e-6)
    nav_path_length = float(info.get("nav_path_length", 0.0))
    path_y_span = float(info.get("path_y_span", 0.0))
    steps = 0
    done = False
    success = False
    total_reward = 0.0
    blocked_steps = 0
    collision_steps = 0
    stationary_steps = 0
    fallback_steps = 0
    fallback_active = 0
    blocked_streak = 0
    stagnant_steps = 0
    last_target_key = tuple(info.get("target", []))
    last_target_distance = float(info.get("distance", 0.0))
    actions: Counter = Counter()
    infer_seconds = 0.0
    infer_calls = 0
    last_info = info
    action = -1 if scheme == "rule" else 0
    while not done and steps < 700:
        if scheme == "rule":
            action = -1
        else:
            if scheme == "hybrid" and fallback_active > 0:
                action = -1
                fallback_active -= 1
                fallback_steps += 1
            else:
                infer_began = time.perf_counter()
                action = int(policy.action(obs)) if policy is not None else 0
                infer_seconds += time.perf_counter() - infer_began
                infer_calls += 1
        obs, reward, terminated, truncated, last_info = env.step(action)
        total_reward += float(reward)
        steps += 1
        done = terminated or truncated
        success = bool(terminated)
        used = int(last_info.get("action", action))
        actions[used] += 1
        # Fallback reacts to actual lack of movement (blocked), not to
        # stair/slope slide contacts that still move the actor forward.
        blocked = bool(last_info.get("blocked", False)) or (
            float(last_info.get("horizontal_move", 0.0)) < 0.02
            and int(last_info.get("action", 0)) > 0
        )
        if last_info.get("blocked"):
            blocked_steps += 1
        if last_info.get("collision"):
            collision_steps += 1
        if float(last_info.get("horizontal_move", 0.0)) < 0.02:
            stationary_steps += 1
        if scheme == "hybrid":
            blocked_streak = blocked_streak + 1 if blocked else 0
            target_key = tuple(last_info.get("target", []))
            if target_key != last_target_key:
                last_target_key = target_key
                last_target_distance = float(last_info.get("distance", 0.0))
                stagnant_steps = 0
            else:
                current_target_distance = float(last_info.get("distance", 0.0))
                if current_target_distance < last_target_distance - 0.05:
                    last_target_distance = current_target_distance
                    stagnant_steps = 0
                else:
                    stagnant_steps += 1
            if (
                blocked_streak >= fallback_blocked_streak
                or stagnant_steps >= fallback_stagnant_steps
            ) and fallback_active == 0:
                fallback_active = fallback_duration
                blocked_streak = 0
                stagnant_steps = 0
    final_goal_distance = float(
        last_info.get("distance_to_goal", initial_goal_distance)
    )
    actual_path_length = max(float(last_info.get("path_length", 0.0)), 1e-6)
    efficiency = (
        min(1.0, nav_path_length / actual_path_length)
        if success and nav_path_length > 0.0
        else 0.0
    )
    progress = (initial_goal_distance - final_goal_distance) / initial_goal_distance
    total_action_count = max(1, sum(actions.values()))
    entropy = 0.0
    for value in actions.values():
        prob = value / total_action_count
        if prob > 0:
            entropy -= prob * float(np.log(prob))
    return {
        "map_id": map_id,
        "level": level,
        "seed": seed,
        "scheme": scheme,
        "success": success,
        "timeout": bool(not success and done),
        "steps": steps,
        "sim_seconds": round(steps * 8.0 / 60.0, 3),
        "total_reward": round(total_reward, 3),
        "initial_goal_distance": round(initial_goal_distance, 3),
        "final_goal_distance": round(final_goal_distance, 3),
        "progress": round(progress, 4),
        "nav_path_length": round(nav_path_length, 3),
        "actual_path_length": round(actual_path_length, 3),
        "path_efficiency_success": round(efficiency, 4),
        "path_y_span": round(path_y_span, 3),
        "blocked_steps": blocked_steps,
        "collision_steps": collision_steps,
        "stationary_steps": stationary_steps,
        "fallback_steps": fallback_steps,
        "fallback_used": fallback_steps > 0,
        "action_entropy": round(entropy, 4),
        "infer_ms_per_call": round(infer_seconds * 1000.0 / infer_calls, 4)
        if infer_calls
        else 0.0,
        "reset_ms": round(reset_ms, 2),
        "actions": dict(actions.most_common(8)),
    }


def summarize(records: list[dict]) -> dict:
    count = max(1, len(records))
    successes = sum(1 for row in records if row["success"])
    steps_total = sum(row["steps"] for row in records)
    success_records = [row for row in records if row["success"]]

    def mean(key: str) -> float:
        return sum(float(row[key]) for row in records) / count

    return {
        "episodes": len(records),
        "success_rate": round(successes / count, 4),
        "mean_return": round(mean("total_reward"), 3),
        "mean_steps": round(mean("steps"), 2),
        "mean_sim_seconds": round(mean("sim_seconds"), 2),
        "mean_progress": round(mean("progress"), 4),
        "mean_path_efficiency_success": round(
            sum(float(row["path_efficiency_success"]) for row in success_records)
            / max(1, len(success_records)),
            4,
        ),
        "mean_path_efficiency_failed_zero": round(mean("path_efficiency_success"), 4),
        "blocked_step_rate": round(
            sum(row["blocked_steps"] for row in records) / max(1, steps_total), 4
        ),
        "collision_step_rate": round(
            sum(row["collision_steps"] for row in records) / max(1, steps_total), 4
        ),
        "stationary_step_rate": round(
            sum(row["stationary_steps"] for row in records) / max(1, steps_total), 4
        ),
        "fallback_step_rate": round(
            sum(row["fallback_steps"] for row in records) / max(1, steps_total), 4
        ),
        "fallback_episode_rate": round(
            sum(1 for row in records if row["fallback_used"]) / count, 4
        ),
        "mean_infer_ms_per_call": round(
            sum(row["infer_ms_per_call"] for row in records) / count, 4
        ),
        "mean_reset_ms": round(mean("reset_ms"), 2),
        "action_entropy": round(mean("action_entropy"), 4),
    }


def group_summaries(records: list[dict]) -> dict:
    result: dict = {
        "aggregate": summarize(records),
        "by_level": {},
        "by_map": {},
        "by_map_level": {},
    }
    levels = sorted({row["level"] for row in records})
    maps = sorted({row["map_id"] for row in records})
    for level in levels:
        result["by_level"][level] = summarize(
            [row for row in records if row["level"] == level]
        )
    for map_id in maps:
        result["by_map"][map_id] = summarize(
            [row for row in records if row["map_id"] == map_id]
        )
    for map_id in maps:
        for level in levels:
            subset = [
                row
                for row in records
                if row["map_id"] == map_id and row["level"] == level
            ]
            if subset:
                result["by_map_level"][f"{map_id}:{level}"] = summarize(subset)
    return result


def evaluate_suite(
    env,
    models: dict[str, NumpyPolicy],
    tasks: list[tuple[str, str]],
    seeds: list[int],
) -> dict:
    results: dict = {"rule": [], "learned_local": {}, "hybrid": {}}
    for map_id, level in tasks:
        for seed in seeds:
            results["rule"].append(run_episode(env, None, "rule", map_id, level, seed))
    for model_name, policy in models.items():
        for scheme in ("learned_local", "hybrid"):
            rows = []
            for map_id, level in tasks:
                for seed in seeds:
                    rows.append(run_episode(env, policy, scheme, map_id, level, seed))
            results[scheme][model_name] = rows
    report: dict = {"rule": group_summaries(results["rule"])}
    for scheme in ("learned_local", "hybrid"):
        report[scheme] = {
            name: group_summaries(rows) for name, rows in results[scheme].items()
        }
    report["raw_counts"] = {
        "rule": len(results["rule"]),
        "models": list(models.keys()),
        "tasks": len(tasks),
        "seeds": len(seeds),
    }
    return report


def print_report(report: dict) -> None:
    def row(name: str, data: dict) -> None:
        print(
            f"{name:32s} success={data['success_rate']:.3f} "
            f"steps={data['mean_steps']:.1f} sim={data['mean_sim_seconds']:.1f}s "
            f"eff={data['mean_path_efficiency_failed_zero']:.3f} "
            f"blocked={data['blocked_step_rate']:.3f} "
            f"stationary={data['stationary_step_rate']:.3f} "
            f"fallback_step={data['fallback_step_rate']:.3f} "
            f"fallback_ep={data['fallback_episode_rate']:.3f} "
            f"infer_ms={data['mean_infer_ms_per_call']:.4f}"
        )

    row("rule", report["rule"]["aggregate"])
    for scheme in ("learned_local", "hybrid"):
        for name, data in report[scheme].items():
            row(f"{name}:{scheme}", data["aggregate"])


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", action="append", default=[], help="name=path.json")
    parser.add_argument("--seeds", default="50000,50001,50002")
    parser.add_argument("--tasks", default="")
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--tag", default="r62f-eval")
    args = parser.parse_args()
    models: dict[str, NumpyPolicy] = {}
    for item in args.model:
        name, path = item.split("=", 1)
        models[name] = NumpyPolicy(Path(path).resolve())
    seeds = [int(item.strip()) for item in args.seeds.split(",") if item.strip()]
    if args.tasks:
        tasks = []
        for item in args.tasks.split(","):
            map_id, level = item.split(":", 1)
            tasks.append((map_id.strip(), level.strip()))
    else:
        tasks = list(DEFAULT_TASKS)
    port = free_port()
    out = args.out.resolve()
    out.parent.mkdir(parents=True, exist_ok=True)
    log_file = out.with_suffix(".server.log").open("w", encoding="utf-8")
    lock = HeavyRunLock(
        task=f"{args.tag}-eval",
        project=str(ROOT),
        need_gb=3.0,
        timeout_s=900,
    )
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
            "tools/authoring/real_map_env_server.gd",
            "--",
            "--port",
            str(port),
        ],
        cwd=str(ROOT),
        stdout=log_file,
        stderr=subprocess.STDOUT,
    )
    try:
        env = connect_with_retry(port, timeout=60)
        report = evaluate_suite(env, models, tasks, seeds)
        report["models"] = {
            name: {
                "path": policy.path,
                "metadata": policy.metadata,
                "layers": len(policy.layers),
            }
            for name, policy in models.items()
        }
        report["tasks"] = [{"map_id": m, "level": lv} for m, lv in tasks]
        report["seeds"] = seeds
        out.write_text(
            json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8"
        )
        env.close()
        print_report(report)
        print("REAL_MAP_EVAL_WRITTEN", out, flush=True)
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
