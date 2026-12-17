"""R62-G P1 dynamic-avoidance comparison on RealMapTrainingEnv L6.

Compares on independent/varied dynamic layouts and held-out seeds:
  rule_legacy       - existing R62-F rule local steering (action=-1)
  rule_improved     - deterministic all-direction clearance + side-hysteresis
                      recovery (slow sidestep/detour, wait when boxed)
  learned_recovery  - improved rule normally; learned policy only during
                      blocked/stagnation recovery windows
  hybrid_legacy     - existing R62-F hybrid: learned local always + legacy
                      rule fallback on blocked/stagnation
  hybrid_improved   - learned local always + improved rule fallback

Records arrival, blocked duration/rate, fallback/recovery activations & steps,
sim time, path efficiency, maneuvers and inference cost.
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

from eval_real_map_hybrid import NumpyPolicy

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "authoring"))
sys.path.insert(0, str(ROOT / "tools" / "ai"))

from heavy_run_lock import HeavyRunLock  # noqa: E402
from real_map_env_client import connect_with_retry  # noqa: E402

GODOT_EXE = r"D:\Godot\4.7.1\Godot_v4.7.1-stable_win64_console.exe"
DEFAULT_TASKS = [
    ("inferno-classic-local", "L6"),
    ("dustline-depths", "L6"),
]
RULE_SCHEMES = ["rule_legacy", "rule_improved"]
LEARNED_SCHEMES = ["learned_recovery", "hybrid_legacy", "hybrid_improved"]


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def scheme_config(scheme: str) -> tuple[str, str]:
    if scheme == "rule_legacy":
        return "rule", "legacy"
    if scheme == "rule_improved":
        return "rule", "improved"
    if scheme == "learned_recovery":
        return "hybrid", "improved"
    if scheme == "hybrid_legacy":
        return "hybrid", "legacy"
    if scheme == "hybrid_improved":
        return "hybrid", "improved"
    raise ValueError(scheme)


def run_episode(
    env,
    policy: NumpyPolicy | None,
    scheme: str,
    map_id: str,
    level: str,
    seed: int,
    layout: str,
    fallback_blocked_streak: int = 2,
    fallback_stagnant_steps: int = 8,
    fallback_duration: int = 6,
) -> dict:
    nav_mode, rule_mode = scheme_config(scheme)
    reset_began = time.perf_counter()
    obs, info = env.reset(
        seed=seed,
        mode="fast",
        level=level,
        map_id=map_id,
        nav_mode=nav_mode,
        layout=layout,
        rule_mode=rule_mode,
    )
    reset_ms = (time.perf_counter() - reset_began) * 1000.0
    initial_goal_distance = max(float(info.get("distance_to_goal", 1.0)), 1e-6)
    nav_path_length = float(info.get("nav_path_length", 0.0))
    dynamic_scenario = str(info.get("dynamic_scenario", ""))
    dynamic_boxes = int(info.get("dynamic_boxes", 0))
    dynamic_companions = int(info.get("dynamic_companions", 0))
    steps = 0
    done = False
    success = False
    total_reward = 0.0
    blocked_steps = 0
    collision_steps = 0
    stationary_steps = 0
    blocked_streak = 0
    max_blocked_streak = 0
    stagnant_steps = 0
    fallback_active = 0
    fallback_steps = 0
    fallback_activations = 0
    recovery_steps = 0
    recovery_activations = 0
    last_target_key = tuple(info.get("target", []))
    last_target_distance = float(info.get("distance", 0.0))
    actions: Counter = Counter()
    maneuvers: Counter = Counter()
    infer_seconds = 0.0
    infer_calls = 0
    last_info = info
    while not done and steps < 700:
        use_rule = False
        if scheme in RULE_SCHEMES:
            action = -1
            use_rule = True
        elif scheme == "learned_recovery":
            if fallback_active > 0:
                infer_began = time.perf_counter()
                action = int(policy.action(obs)) if policy is not None else 0
                infer_seconds += time.perf_counter() - infer_began
                infer_calls += 1
                fallback_active -= 1
                recovery_steps += 1
            else:
                action = -1
                use_rule = True
        else:
            if fallback_active > 0:
                action = -1
                use_rule = True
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
        if use_rule:
            maneuvers[str(last_info.get("rule_maneuver", "legacy"))] += 1
        blocked = bool(last_info.get("blocked", False)) or (
            float(last_info.get("horizontal_move", 0.0)) < 0.02
            and int(last_info.get("action", 0)) > 0
        )
        if last_info.get("blocked"):
            blocked_steps += 1
        if blocked:
            blocked_streak += 1
            max_blocked_streak = max(max_blocked_streak, blocked_streak)
        else:
            blocked_streak = 0
        if last_info.get("collision"):
            collision_steps += 1
        if float(last_info.get("horizontal_move", 0.0)) < 0.02:
            stationary_steps += 1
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
        trigger = (
            blocked_streak >= fallback_blocked_streak
            or stagnant_steps >= fallback_stagnant_steps
        )
        if scheme == "learned_recovery":
            if trigger and fallback_active == 0 and not done:
                fallback_active = fallback_duration
                recovery_activations += 1
                blocked_streak = 0
                stagnant_steps = 0
        elif scheme in ("hybrid_legacy", "hybrid_improved"):
            if trigger and fallback_active == 0 and not done:
                fallback_active = fallback_duration
                fallback_activations += 1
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
    return {
        "map_id": map_id,
        "level": level,
        "seed": seed,
        "layout": layout,
        "dynamic_scenario": dynamic_scenario,
        "dynamic_boxes": dynamic_boxes,
        "dynamic_companions": dynamic_companions,
        "scheme": scheme,
        "success": success,
        "timeout": bool(not success and done),
        "steps": steps,
        "sim_seconds": round(steps * 8.0 / 60.0, 3),
        "total_reward": round(total_reward, 3),
        "progress": round(progress, 4),
        "nav_path_length": round(nav_path_length, 3),
        "actual_path_length": round(actual_path_length, 3),
        "path_efficiency_failed_zero": round(efficiency, 4),
        "blocked_steps": blocked_steps,
        "blocked_seconds": round(blocked_steps * 8.0 / 60.0, 3),
        "max_blocked_streak_steps": max_blocked_streak,
        "max_blocked_streak_seconds": round(max_blocked_streak * 8.0 / 60.0, 3),
        "collision_steps": collision_steps,
        "stationary_steps": stationary_steps,
        "fallback_steps": fallback_steps,
        "fallback_activations": fallback_activations,
        "recovery_steps": recovery_steps,
        "recovery_activations": recovery_activations,
        "maneuvers": dict(maneuvers.most_common()),
        "actions": dict(actions.most_common(8)),
        "infer_ms_per_call": round(infer_seconds * 1000.0 / infer_calls, 4)
        if infer_calls
        else 0.0,
        "reset_ms": round(reset_ms, 2),
    }


def summarize(records: list[dict]) -> dict:
    count = max(1, len(records))
    steps_total = max(1, sum(row["steps"] for row in records))
    successes = sum(1 for row in records if row["success"])
    maneuvers: Counter = Counter()
    for row in records:
        maneuvers.update(row.get("maneuvers", {}))

    def mean(key: str) -> float:
        return sum(float(row[key]) for row in records) / count

    return {
        "episodes": len(records),
        "success_rate": round(successes / count, 4),
        "mean_steps": round(mean("steps"), 2),
        "mean_sim_seconds": round(mean("sim_seconds"), 2),
        "mean_progress": round(mean("progress"), 4),
        "mean_path_efficiency_failed_zero": round(
            mean("path_efficiency_failed_zero"), 4
        ),
        "blocked_step_rate": round(
            sum(row["blocked_steps"] for row in records) / steps_total, 4
        ),
        "mean_blocked_steps": round(mean("blocked_steps"), 2),
        "mean_blocked_seconds": round(mean("blocked_seconds"), 2),
        "mean_max_blocked_streak_steps": round(mean("max_blocked_streak_steps"), 2),
        "mean_max_blocked_streak_seconds": round(mean("max_blocked_streak_seconds"), 2),
        "collision_step_rate": round(
            sum(row["collision_steps"] for row in records) / steps_total, 4
        ),
        "stationary_step_rate": round(
            sum(row["stationary_steps"] for row in records) / steps_total, 4
        ),
        "fallback_step_rate": round(
            sum(row["fallback_steps"] for row in records) / steps_total, 4
        ),
        "mean_fallback_activations": round(mean("fallback_activations"), 2),
        "fallback_episode_rate": round(
            sum(1 for row in records if row["fallback_activations"] > 0) / count, 4
        ),
        "recovery_step_rate": round(
            sum(row["recovery_steps"] for row in records) / steps_total, 4
        ),
        "mean_recovery_activations": round(mean("recovery_activations"), 2),
        "recovery_episode_rate": round(
            sum(1 for row in records if row["recovery_activations"] > 0) / count, 4
        ),
        "mean_infer_ms_per_call": round(mean("infer_ms_per_call"), 4),
        "maneuvers": dict(maneuvers.most_common()),
    }


def group_summaries(records: list[dict]) -> dict:
    result: dict = {
        "aggregate": summarize(records),
        "by_task": {},
        "by_scenario": {},
    }
    for key in sorted({f"{row['map_id']}:{row['level']}" for row in records}):
        subset = [row for row in records if f"{row['map_id']}:{row['level']}" == key]
        result["by_task"][key] = summarize(subset)
    for key in sorted({row["dynamic_scenario"] or "none" for row in records}):
        subset = [row for row in records if (row["dynamic_scenario"] or "none") == key]
        result["by_scenario"][key] = summarize(subset)
    return result


def evaluate_suite(
    env,
    models: dict[str, NumpyPolicy],
    tasks: list[tuple[str, str]],
    seeds: list[int],
    layout: str,
) -> dict:
    records: dict[str, list[dict]] = {scheme: [] for scheme in RULE_SCHEMES}
    for scheme in RULE_SCHEMES:
        for map_id, level in tasks:
            for seed in seeds:
                records[scheme].append(
                    run_episode(env, None, scheme, map_id, level, seed, layout)
                )
    report: dict = {
        "rule_legacy": group_summaries(records["rule_legacy"]),
        "rule_improved": group_summaries(records["rule_improved"]),
    }
    for scheme in LEARNED_SCHEMES:
        report[scheme] = {}
        for name, policy in models.items():
            rows = []
            for map_id, level in tasks:
                for seed in seeds:
                    rows.append(
                        run_episode(env, policy, scheme, map_id, level, seed, layout)
                    )
            report[scheme][name] = group_summaries(rows)
    report["raw_counts"] = {
        "tasks": len(tasks),
        "seeds": len(seeds),
        "episodes_per_rule_scheme": len(records["rule_legacy"]),
        "layout": layout,
        "models": list(models.keys()),
    }
    return report


def print_report(report: dict) -> None:
    def row(name: str, data: dict) -> None:
        print(
            f"{name:30s} success={data['success_rate']:.3f} "
            f"steps={data['mean_steps']:.1f} sim={data['mean_sim_seconds']:.1f}s "
            f"eff={data['mean_path_efficiency_failed_zero']:.3f} "
            f"blocked={data['blocked_step_rate']:.3f} "
            f"blk_s={data['mean_blocked_seconds']:.1f} "
            f"max_streak={data['mean_max_blocked_streak_steps']:.1f} "
            f"fb_act={data['mean_fallback_activations']:.1f} "
            f"rec_act={data['mean_recovery_activations']:.1f}"
        )

    row("rule_legacy", report["rule_legacy"]["aggregate"])
    row("rule_improved", report["rule_improved"]["aggregate"])
    for scheme in LEARNED_SCHEMES:
        for name, data in report[scheme].items():
            row(f"{name}:{scheme}", data["aggregate"])


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", action="append", default=[], help="name=path.json")
    parser.add_argument(
        "--tasks",
        default=",".join(f"{map_id}:{level}" for map_id, level in DEFAULT_TASKS),
    )
    parser.add_argument("--seeds", default="70000,70001,70002,70003,70004")
    parser.add_argument("--layout", default="varied")
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--tag", default="r62g-dynamic")
    args = parser.parse_args()
    models: dict[str, NumpyPolicy] = {}
    for item in args.model:
        name, path = item.split("=", 1)
        models[name] = NumpyPolicy(Path(path).resolve())
    seeds = [int(item.strip()) for item in args.seeds.split(",") if item.strip()]
    tasks = []
    for item in args.tasks.split(","):
        map_id, level = item.split(":", 1)
        tasks.append((map_id.strip(), level.strip()))
    port = free_port()
    out = args.out.resolve()
    out.parent.mkdir(parents=True, exist_ok=True)
    log_file = out.with_suffix(".server.log").open("w", encoding="utf-8")
    lock = HeavyRunLock(
        task=f"{args.tag}-eval", project=str(ROOT), need_gb=3.0, timeout_s=900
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
        report = evaluate_suite(env, models, tasks, seeds, args.layout)
        report["models"] = {
            name: {"path": policy.path, "metadata": policy.metadata}
            for name, policy in models.items()
        }
        report["tasks"] = [{"map_id": m, "level": lv} for m, lv in tasks]
        report["seeds"] = seeds
        report["layout"] = args.layout
        out.write_text(
            json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8"
        )
        env.close()
        print_report(report)
        print("DYNAMIC_AVOIDANCE_WRITTEN", out, flush=True)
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
