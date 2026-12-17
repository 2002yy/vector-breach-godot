"""R63-C P0 sequential decision diagnostics: single vs continuous vs periodic.

Compares, on the same controlled/natural scenarios and seeds:
  * rule / improved rule baselines;
  * learned selector applied once at step 0 then rule takeover (single_first);
  * learned selector applied every step (continuous);
  * learned selector applied every k steps otherwise rule (periodic_k).

Reproduces the R63-B hold collapse, hidden_report / intel_change / dynamic_mix
regressions and reports task duration, progress, history actions, intel
freshness, reward components and termination conditions per episode.
"""

from __future__ import annotations

import argparse
import json
import random
import socket
import subprocess
import sys
import time
from collections import Counter, defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "authoring"))
sys.path.insert(0, str(ROOT / "tools" / "ai"))

from behavior_env_client import ACTION_NAMES, connect_with_retry  # noqa: E402
from behavior_rl import legal_action_indices, validate_observation  # noqa: E402
from behavior_value import (  # noqa: E402
    CONTROLLED_SCENARIOS,
    NATURAL_SCENARIOS,
    choose_for_selector,
    choose_improved_rule,
    load_value_policy,
)
from heavy_run_lock import HeavyRunLock  # noqa: E402

GODOT_EXE = r"D:\Godot\4.7.1\Godot_v4.7.1-stable_win64_console.exe"
FOCUS_SCENARIOS = [
    "hidden_report",
    "intel_change",
    "dynamic_mix",
    "default",
    "save_gun",
    "support_fight",
]


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def select_scheduled_action(
    obs: dict,
    policy: dict | None,
    selector: str,
    schedule: str,
    step_index: int,
    correction_weight: float,
    confidence_margin: float,
    rng: random.Random,
) -> tuple[int, bool]:
    """Return (action_to_dispatch, intervention_requested).

    -1 means the environment's built-in rule runs for this step.
    """
    if schedule == "rule":
        return -1, False
    if schedule == "continuous":
        intervene = True
    elif schedule == "single_first":
        intervene = step_index == 0
    elif schedule.startswith("periodic_"):
        period = max(1, int(schedule.split("_", 1)[1]))
        intervene = step_index % period == 0
    else:
        raise ValueError(schedule)
    if not intervene:
        return -1, False
    if selector == "improved_rule":
        return choose_improved_rule(obs), True
    if selector == "random":
        legal = legal_action_indices(obs["allowed"])
        return legal[rng.randrange(len(legal))], True
    if policy is None:
        raise ValueError(f"selector {selector} requires a model")
    return (
        choose_for_selector(
            obs, policy, selector, correction_weight, confidence_margin
        ),
        True,
    )


def run_episode(
    client,
    mode: str,
    selector: str,
    schedule: str,
    seed: int,
    scenario: str,
    map_id: str,
    task_mode: str,
    policy: dict | None,
    correction_weight: float,
    confidence_margin: float,
    rng: random.Random,
    max_steps: int = 25,
) -> dict:
    scenario_arg = "" if scenario == "default" else scenario
    obs, reset_info = client.reset(seed, scenario_arg, map_id, task_mode)
    validate_observation(obs)
    initial_objective_distance = max(
        float(reset_info.get("objective_start_distance", 1.0)), 1e-6
    )
    steps = 0
    total_reward = 0.0
    done = False
    actions: Counter = Counter()
    executed_actions: Counter = Counter()
    illegal_actions = 0
    interventions = 0
    differed_from_rule = 0
    reward_components: dict[str, float] = defaultdict(float)
    trace: list[dict] = []
    last_info = reset_info
    longest_hold_run = 0
    current_hold_run = 0
    longest_action_run = 0
    current_action_run = 0
    current_executed = ""
    steps_since_progress = 0
    max_steps_since_progress = 0
    intel_freshness_values: list[float] = []
    prev_allowed = tuple(bool(flag) for flag in obs["allowed"])
    mask_changes = 0
    while not done and steps < max_steps:
        validate_observation(obs)
        action, intervened = select_scheduled_action(
            obs,
            policy,
            selector,
            schedule,
            steps,
            correction_weight,
            confidence_margin,
            rng,
        )
        if intervened:
            interventions += 1
        obs_next, reward, terminated, truncated, info = client.step(action)
        chosen_name = str(
            info.get("action_name", ACTION_NAMES[action] if action >= 0 else "rule")
        )
        executed_name = str(info.get("executed_action", "")) or chosen_name
        if chosen_name != str(info.get("rule_action", "")):
            differed_from_rule += 1
        actions[chosen_name] += 1
        executed_actions[executed_name] += 1
        if bool(info.get("illegal_action", False)):
            illegal_actions += 1
        components = info.get("reward_components", {}) or {}
        for key, value in components.items():
            reward_components[str(key)] += float(value)
        if chosen_name == "hold":
            current_hold_run += 1
            longest_hold_run = max(longest_hold_run, current_hold_run)
        else:
            current_hold_run = 0
        if executed_name == current_executed:
            current_action_run += 1
        else:
            current_executed = executed_name
            current_action_run = 1
        longest_action_run = max(longest_action_run, current_action_run)
        next_allowed = tuple(bool(flag) for flag in obs_next["allowed"])
        if next_allowed != prev_allowed:
            mask_changes += 1
        prev_allowed = next_allowed
        intel_freshness = float(info.get("intel_freshness", 0.0))
        intel_freshness_values.append(intel_freshness)
        progress_delta = float(info.get("task_progress_delta", 0.0))
        if progress_delta > 0.01:
            steps_since_progress = 0
        else:
            steps_since_progress += 1
        max_steps_since_progress = max(max_steps_since_progress, steps_since_progress)
        trace.append(
            {
                "t": steps,
                "action": chosen_name,
                "executed": executed_name,
                "reward": round(float(reward), 3),
                "task_target_distance": float(info.get("task_target_distance", 0.0)),
                "objective_distance": float(info.get("objective_distance", 0.0)),
                "bot_health": float(info.get("bot_health", 0.0)),
                "intel_freshness": intel_freshness,
                "task_progress_delta": progress_delta,
            }
        )
        total_reward += float(reward)
        steps += 1
        done = bool(terminated or truncated)
        last_info = info
        obs = obs_next
    initial_task_distance = max(
        float(reset_info.get("task_start_distance", initial_objective_distance)),
        1e-6,
    )
    final_objective_distance = float(
        last_info.get("objective_distance", initial_objective_distance)
    )
    final_task_distance = float(
        last_info.get("task_target_distance", initial_task_distance)
    )
    task_success = bool(
        last_info.get("task_success", last_info.get("objective_reached", False))
    )
    objective_success = bool(last_info.get("objective_reached", False))
    bot_dead = bool(last_info.get("bot_dead", False))
    if task_success:
        termination = "success_and_death" if bot_dead else "task_success"
    elif bool(last_info.get("truncated", False)) or steps >= max_steps:
        termination = "truncated"
    elif bot_dead:
        termination = "death"
    else:
        termination = "other"
    return {
        "seed": seed,
        "scenario": scenario,
        "map_id": map_id,
        "task_mode": task_mode,
        "task_type": str(last_info.get("task_type", "objective")),
        "mode": mode,
        "success": task_success,
        "objective_success": objective_success,
        "return": round(total_reward, 4),
        "steps": steps,
        "objective_progress": round(
            (initial_objective_distance - final_objective_distance)
            / initial_objective_distance,
            4,
        ),
        "task_progress": round(
            (initial_task_distance - final_task_distance) / initial_task_distance, 4
        ),
        "final_objective_distance": round(final_objective_distance, 3),
        "final_task_distance": round(final_task_distance, 3),
        "bot_dead": bot_dead,
        "enemy_killed": bool(last_info.get("enemy_killed", False)),
        "illegal_actions": illegal_actions,
        "interventions": interventions,
        "differed_from_rule_steps": differed_from_rule,
        "mask_changes": mask_changes,
        "hold_steps": int(actions.get("hold", 0)),
        "longest_hold_run": longest_hold_run,
        "longest_action_run": longest_action_run,
        "max_steps_since_progress": max_steps_since_progress,
        "mean_intel_freshness": round(
            sum(intel_freshness_values) / max(1, len(intel_freshness_values)), 4
        ),
        "termination": termination,
        "reward_components": {
            key: round(value, 4) for key, value in reward_components.items()
        },
        "actions": dict(actions),
        "executed_actions": dict(executed_actions),
        "trace": trace,
    }


def summarize_rows(rows: list[dict]) -> dict:
    count = max(1, len(rows))
    steps = [int(row["steps"]) for row in rows]
    ordered_steps = sorted(steps)
    action_counts: Counter = Counter()
    reward_components: dict[str, float] = defaultdict(float)
    terminations: Counter = Counter()
    for row in rows:
        action_counts.update(row["actions"])
        terminations[row["termination"]] += 1
        for key, value in row["reward_components"].items():
            reward_components[key] += float(value)
    total_steps = max(1, sum(steps))
    return {
        "episodes": len(rows),
        "success_rate": round(sum(1 for row in rows if row["success"]) / count, 4),
        "objective_success_rate": round(
            sum(1 for row in rows if row["objective_success"]) / count, 4
        ),
        "mean_return": round(sum(float(row["return"]) for row in rows) / count, 4),
        "mean_steps": round(sum(steps) / count, 2),
        "p50_steps": ordered_steps[len(ordered_steps) // 2] if ordered_steps else 0,
        "p90_steps": (
            ordered_steps[
                min(len(ordered_steps) - 1, int(round((len(ordered_steps) - 1) * 0.9)))
            ]
            if ordered_steps
            else 0
        ),
        "max_steps": max(steps) if steps else 0,
        "bot_death_rate": round(sum(1 for row in rows if row["bot_dead"]) / count, 4),
        "enemy_kill_rate": round(
            sum(1 for row in rows if row["enemy_killed"]) / count, 4
        ),
        "illegal_action_rate": round(
            sum(int(row["illegal_actions"]) for row in rows) / total_steps, 4
        ),
        "mean_interventions": round(
            sum(int(row["interventions"]) for row in rows) / count, 2
        ),
        "differed_from_rule_rate": round(
            sum(int(row["differed_from_rule_steps"]) for row in rows) / total_steps,
            4,
        ),
        "mean_mask_changes": round(
            sum(int(row["mask_changes"]) for row in rows) / count, 2
        ),
        "hold_rate": round(
            sum(int(row["hold_steps"]) for row in rows) / total_steps, 4
        ),
        "mean_longest_hold_run": round(
            sum(int(row["longest_hold_run"]) for row in rows) / count, 2
        ),
        "max_longest_hold_run": max(
            (int(row["longest_hold_run"]) for row in rows), default=0
        ),
        "mean_longest_action_run": round(
            sum(int(row["longest_action_run"]) for row in rows) / count, 2
        ),
        "mean_max_steps_since_progress": round(
            sum(int(row["max_steps_since_progress"]) for row in rows) / count, 2
        ),
        "mean_intel_freshness": round(
            sum(float(row["mean_intel_freshness"]) for row in rows) / count, 4
        ),
        "terminations": dict(terminations),
        "mean_reward_components": {
            key: round(value / count, 4) for key, value in reward_components.items()
        },
        "action_distribution": dict(action_counts.most_common()),
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--scenarios",
        default=",".join([*CONTROLLED_SCENARIOS, *NATURAL_SCENARIOS]),
    )
    parser.add_argument("--map-id", default="arena_d")
    parser.add_argument("--seeds", default="60000,60001,60002,60003,60004")
    parser.add_argument("--model", action="append", default=[], help="name=path.json")
    parser.add_argument(
        "--selectors",
        default="rule_plus_learning,network_value",
        help="learned selector suffixes to compare",
    )
    parser.add_argument(
        "--schedules",
        default="single_first,continuous,periodic_2,periodic_3",
    )
    parser.add_argument("--task-mode", default="objective")
    parser.add_argument("--correction-weight", type=float, default=5.0)
    parser.add_argument("--confidence-margin", type=float, default=1.0)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--tag", default="r63c-p0-sequential-gap")
    args = parser.parse_args()
    seeds = [int(item.strip()) for item in args.seeds.split(",") if item.strip()]
    scenarios = [item.strip() for item in args.scenarios.split(",") if item.strip()]
    selectors = [item.strip() for item in args.selectors.split(",") if item.strip()]
    schedules = [item.strip() for item in args.schedules.split(",") if item.strip()]
    models: dict[str, dict] = {}
    for item in args.model:
        name, path = item.split("=", 1)
        models[name] = load_value_policy(Path(path).resolve())
    out = args.out.resolve()
    out.parent.mkdir(parents=True, exist_ok=True)
    port = free_port()
    log_file = out.with_suffix(".server.log").open("w", encoding="utf-8")
    lock = HeavyRunLock(task=args.tag, project=str(ROOT), need_gb=1.5, timeout_s=3600)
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
            "tools/authoring/behavior_env_server.gd",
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
        mode_specs: list[dict] = [
            {"mode": "rule", "selector": "rule", "schedule": "rule", "policy": None},
            {
                "mode": "improved_rule",
                "selector": "improved_rule",
                "schedule": "continuous",
                "policy": None,
            },
        ]
        for model_name, policy in models.items():
            for selector in selectors:
                for schedule in schedules:
                    mode_specs.append(
                        {
                            "mode": f"{model_name}:{selector}:{schedule}",
                            "selector": selector,
                            "schedule": schedule,
                            "policy": policy,
                        }
                    )
        report = {
            "schema": 1,
            "kind": "r63c_sequential_gap_diagnostics",
            "scenarios": scenarios,
            "map_id": args.map_id,
            "task_mode": args.task_mode,
            "seeds": seeds,
            "correction_weight": args.correction_weight,
            "confidence_margin": args.confidence_margin,
            "models": {
                name: {"layers": len(policy["layers"])}
                for name, policy in models.items()
            },
            "modes": {},
        }
        for spec in mode_specs:
            rng = random.Random(12345)
            rows = [
                run_episode(
                    client,
                    spec["mode"],
                    str(spec["selector"]),
                    str(spec["schedule"]),
                    seed,
                    scenario,
                    args.map_id,
                    args.task_mode,
                    spec["policy"],
                    args.correction_weight,
                    args.confidence_margin,
                    rng,
                )
                for scenario in scenarios
                for seed in seeds
            ]
            summary = summarize_rows(rows)
            by_scenario: dict[str, dict] = {}
            for scenario in scenarios:
                subset = [row for row in rows if row["scenario"] == scenario]
                if subset:
                    by_scenario[scenario] = summarize_rows(subset)
            summary["by_scenario"] = by_scenario
            summary["focus_scenarios"] = {
                scenario: by_scenario[scenario]
                for scenario in FOCUS_SCENARIOS
                if scenario in by_scenario
            }
            report["modes"][spec["mode"]] = summary
            print(
                spec["mode"],
                json.dumps(
                    {
                        key: summary[key]
                        for key in (
                            "success_rate",
                            "objective_success_rate",
                            "mean_return",
                            "mean_steps",
                            "hold_rate",
                            "mean_longest_hold_run",
                            "bot_death_rate",
                            "terminations",
                        )
                    },
                    ensure_ascii=False,
                ),
                flush=True,
            )
        report["elapsed_seconds"] = round(time.time() - started, 2)
        out.write_text(
            json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8"
        )
        client.close()
        print("SEQUENTIAL_GAP_WRITTEN", out, flush=True)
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
