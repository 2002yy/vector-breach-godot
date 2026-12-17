"""R63-C P2 sequential behavior-value evaluation.

Evaluates rule/improved-rule/random baselines and learned models with selectable
intervention schedules:
  * continuous learned correction (rule+learning)
  * pure learned value
  * single first-step learned decision then rule takeover
  * periodic learned intervention (every 2 or 3 steps)
  * validation-calibrated selective fallback (only intervene on reliable gain)
on task-aware scenarios (objective/support/save/investigate success criteria,
task-shaped returns) plus optional offline decision regret on a held-out
sequential counterfactual dataset.
"""

from __future__ import annotations

import argparse
import json
import random
import socket
import subprocess
import sys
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
DEFAULT_MODEL_MODES = [
    "continuous_rule_plus",
    "continuous_network",
    "single_first",
    "periodic_2",
    "periodic_3",
    "key_event",
    "key_event_fallback",
    "fallback",
]


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def mode_definition(mode_name: str) -> dict:
    definitions = {
        "continuous_rule_plus": {
            "selector": "rule_plus_learning",
            "schedule": "continuous",
        },
        "continuous_network": {"selector": "network_value", "schedule": "continuous"},
        "single_first": {"selector": "rule_plus_learning", "schedule": "single_first"},
        "single_first_network": {
            "selector": "network_value",
            "schedule": "single_first",
        },
        "periodic_2": {"selector": "rule_plus_learning", "schedule": "periodic_2"},
        "periodic_3": {"selector": "rule_plus_learning", "schedule": "periodic_3"},
        "key_event": {"selector": "rule_plus_learning", "schedule": "key_event"},
        "key_event_fallback": {
            "selector": "rule_plus_fallback",
            "schedule": "key_event",
        },
        "key_event_network": {
            "selector": "network_value",
            "schedule": "key_event",
        },
        "fallback": {"selector": "rule_plus_fallback", "schedule": "continuous"},
        "fallback_network": {
            "selector": "network_value",
            "schedule": "continuous",
        },
    }
    if mode_name == "fallback_network":
        # Pure network with a fallback is identical to rule_plus_fallback; keep
        # the alias explicit instead of silently duplicating a selector.
        definitions["fallback_network"] = {
            "selector": "rule_plus_fallback",
            "schedule": "continuous",
        }
    if mode_name not in definitions:
        raise ValueError(f"unknown model mode {mode_name}")
    return definitions[mode_name]


def is_key_event(
    obs: dict,
    step_index: int,
    prev_allowed: tuple[bool, ...] | list[bool] | None = None,
    prev_health: float | None = None,
    prev_rule_index: int | None = None,
    prev_history: list[float] | None = None,
    prev_under_fire: bool | None = None,
) -> bool:
    """Observable key decision event trigger for low-frequency intervention.

    Edge-triggered on the initial decision, legal-mask changes (candidate/intel
    changes), new low health or under-fire onset, new damage (health drop),
    onset of stalled progress / repeated action / hold streak, onset of fresh
    legal intel, and rule action changes. Uses only legal observation fields;
    no hidden enemy state.
    """
    if step_index == 0:
        return True
    features = obs.get("features") or []
    history = obs.get("history_features") or []
    allowed = tuple(bool(flag) for flag in obs.get("allowed", []))
    if prev_allowed is not None and allowed != tuple(
        bool(flag) for flag in prev_allowed
    ):
        return True
    if len(features) >= 24:
        health_ratio = float(features[4])
        under_fire = float(features[5]) > 0.5
        bot_health = float(features[23])
        if health_ratio < 0.35 and (prev_health is None or prev_health >= 0.35):
            return True
        if under_fire and not bool(prev_under_fire):
            return True
        if prev_health is not None and bot_health < prev_health - 0.01:
            return True
    if len(history) >= 8:
        prev_h = (
            prev_history
            if prev_history is not None and len(prev_history) >= 8
            else [0.0] * 8
        )
        if float(history[3]) >= 0.099 and float(prev_h[3]) < 0.099:
            return True  # stalled progress onset (>=2 steps)
        if float(history[7]) >= 0.099 and float(prev_h[7]) < 0.099:
            return True  # consecutive hold onset (>=2 steps)
        if float(history[5]) >= 0.099 and float(prev_h[5]) < 0.099:
            return True  # repeated action onset (>=2 steps)
        if float(history[6]) > 0.75 and float(prev_h[6]) <= 0.75:
            return True  # fresh legal intel onset
    rule_index = int(obs.get("rule_action_index", -1))
    if prev_rule_index is not None and rule_index != prev_rule_index:
        return True
    return False


def choose_step_action(
    obs: dict,
    policy: dict,
    selector: str,
    schedule: str,
    step_index: int,
    correction_weight: float,
    confidence_margin: float,
    rng: random.Random,
    prev_allowed: tuple[bool, ...] | list[bool] | None = None,
    prev_health: float | None = None,
    prev_rule_index: int | None = None,
    prev_history: list[float] | None = None,
    prev_under_fire: bool | None = None,
) -> int:
    if schedule == "continuous":
        intervene = True
    elif schedule == "single_first":
        intervene = step_index == 0
    elif schedule.startswith("periodic_"):
        period = max(1, int(schedule.split("_", 1)[1]))
        intervene = step_index % period == 0
    elif schedule == "key_event":
        intervene = is_key_event(
            obs,
            step_index,
            prev_allowed=prev_allowed,
            prev_health=prev_health,
            prev_rule_index=prev_rule_index,
            prev_history=prev_history,
            prev_under_fire=prev_under_fire,
        )
    else:
        raise ValueError(schedule)
    if intervene:
        return int(
            choose_for_selector(
                obs, policy, selector, correction_weight, confidence_margin
            )
        )
    return -1


def run_episode(
    client,
    mode: str,
    seed: int,
    scenario: str,
    map_id: str,
    task_mode: str,
    policy: dict | None,
    selector: str,
    schedule: str,
    correction_weight: float,
    confidence_margin: float,
    rng: random.Random,
    max_steps: int = 25,
) -> dict:
    scenario_arg = "" if scenario == "default" else scenario
    obs, reset_info = client.reset(seed, scenario_arg, map_id, task_mode)
    validate_observation(obs)
    initial_distance = max(float(reset_info.get("objective_start_distance", 1.0)), 1e-6)
    initial_task_distance = max(
        float(reset_info.get("task_start_distance", initial_distance)), 1e-6
    )
    steps = 0
    total_reward = 0.0
    done = False
    actions: Counter = Counter()
    executed_actions: Counter = Counter()
    illegal_actions = 0
    reward_components: dict[str, float] = defaultdict(float)
    longest_action_run = 0
    current_action_run = 0
    current_executed = ""
    longest_hold_run = 0
    current_hold_run = 0
    action_runs: list[int] = []
    steps_since_progress = 0
    max_steps_since_progress = 0
    intel_freshness_values: list[float] = []
    interventions = 0
    differed_from_rule = 0
    last_info = reset_info
    prev_allowed: tuple[bool, ...] | None = None
    prev_health: float | None = None
    prev_rule_index: int | None = None
    prev_history: list[float] | None = None
    prev_under_fire: bool | None = None
    while not done and steps < max_steps:
        validate_observation(obs)
        if selector == "rule":
            action = -1
        elif selector == "improved_rule":
            action = choose_improved_rule(obs)
        elif selector == "random":
            legal = legal_action_indices(obs["allowed"])
            action = legal[rng.randrange(len(legal))]
        else:
            assert policy is not None
            action = choose_step_action(
                obs,
                policy,
                selector,
                schedule,
                steps,
                correction_weight,
                confidence_margin,
                rng,
                prev_allowed=prev_allowed,
                prev_health=prev_health,
                prev_rule_index=prev_rule_index,
                prev_history=prev_history,
                prev_under_fire=prev_under_fire,
            )
        if policy is not None and action >= 0:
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
            if current_action_run > 0:
                action_runs.append(current_action_run)
            current_executed = executed_name
            current_action_run = 1
        longest_action_run = max(longest_action_run, current_action_run)
        progress_delta = float(info.get("task_progress_delta", 0.0))
        if progress_delta > 0.01:
            steps_since_progress = 0
        else:
            steps_since_progress += 1
        max_steps_since_progress = max(max_steps_since_progress, steps_since_progress)
        intel_freshness_values.append(float(info.get("intel_freshness", 0.0)))
        total_reward += float(reward)
        steps += 1
        done = bool(terminated or truncated)
        last_info = info
        # Track the observation of the decision state we just acted from, so
        # the next iteration compares consecutive states (not current to self).
        prev_allowed = tuple(bool(flag) for flag in obs["allowed"])
        if len(obs.get("features", [])) >= 24:
            prev_health = float(obs["features"][23])
            prev_under_fire = float(obs["features"][5]) > 0.5
        prev_rule_index = int(obs.get("rule_action_index", -1))
        state_history = obs.get("history_features")
        prev_history = (
            list(state_history)
            if isinstance(state_history, list) and len(state_history) >= 8
            else None
        )
        obs = obs_next
    if current_action_run > 0:
        action_runs.append(current_action_run)
    final_distance = float(last_info.get("objective_distance", initial_distance))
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
        "mode": mode,
        "task_type": str(last_info.get("task_type", "objective")),
        "success": task_success,
        "objective_success": objective_success,
        "return": round(total_reward, 4),
        "steps": steps,
        "progress": round((initial_distance - final_distance) / initial_distance, 4),
        "task_progress": round(
            (initial_task_distance - final_task_distance) / initial_task_distance,
            4,
        ),
        "final_objective_distance": round(final_distance, 3),
        "final_task_distance": round(final_task_distance, 3),
        "bot_dead": bot_dead,
        "enemy_killed": bool(last_info.get("enemy_killed", False)),
        "illegal_actions": illegal_actions,
        "interventions": interventions,
        "differed_from_rule_steps": differed_from_rule,
        "hold_steps": int(actions.get("hold", 0)),
        "longest_hold_run": longest_hold_run,
        "longest_action_run": longest_action_run,
        "mean_action_run": round(sum(action_runs) / max(1, len(action_runs)), 2),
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
    }


def summarize_rows(rows: list[dict]) -> dict:
    count = max(1, len(rows))
    steps = [int(row["steps"]) for row in rows]
    ordered_steps = sorted(steps)
    action_counts: Counter = Counter()
    executed_counts: Counter = Counter()
    reward_components: dict[str, float] = defaultdict(float)
    terminations: Counter = Counter()
    for row in rows:
        action_counts.update(row["actions"])
        executed_counts.update(row["executed_actions"])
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
                min(
                    len(ordered_steps) - 1,
                    int(round((len(ordered_steps) - 1) * 0.9)),
                )
            ]
            if ordered_steps
            else 0
        ),
        "max_steps": max(steps) if steps else 0,
        "mean_progress": round(sum(float(row["progress"]) for row in rows) / count, 4),
        "mean_task_progress": round(
            sum(float(row["task_progress"]) for row in rows) / count, 4
        ),
        "mean_final_objective_distance": round(
            sum(float(row["final_objective_distance"]) for row in rows) / count, 2
        ),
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
        "mean_action_run": round(
            sum(float(row["mean_action_run"]) for row in rows) / count, 2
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
        "executed_action_distribution": dict(executed_counts.most_common()),
    }


def evaluate_mode(
    client,
    mode: str,
    selector: str,
    schedule: str,
    scenarios: list[str],
    seeds: list[int],
    map_id: str,
    task_mode: str,
    policy: dict | None,
    correction_weight: float,
    confidence_margin: float,
) -> dict:
    rng = random.Random(12345)
    rows = [
        run_episode(
            client,
            mode,
            seed,
            scenario,
            map_id,
            task_mode,
            policy,
            selector,
            schedule,
            correction_weight,
            confidence_margin,
            rng,
        )
        for scenario in scenarios
        for seed in seeds
    ]
    report = summarize_rows(rows)
    by_scenario: dict[str, dict] = {}
    for scenario in scenarios:
        subset = [row for row in rows if row["scenario"] == scenario]
        if subset:
            by_scenario[scenario] = summarize_rows(subset)
    report["by_scenario"] = by_scenario
    return report


def offline_regret(
    counterfactual_path: Path,
    models: dict[str, dict],
    calibration: dict,
    default_weight: float,
    default_margin: float,
    return_keys: list[str],
) -> dict:
    data = json.loads(counterfactual_path.read_text(encoding="utf-8"))
    by_state: dict[str, list[dict]] = defaultdict(list)
    for row in data["rows"]:
        by_state[str(row["state_id"])].append(row)
    output: dict[str, dict] = {}
    for return_key in return_keys:
        if not data["rows"] or return_key not in data["rows"][0]:
            continue
        rng = random.Random(12345)
        results: dict[str, list[dict]] = defaultdict(list)
        for state_id, rows in sorted(by_state.items()):
            if return_key not in rows[0]:
                continue
            first = rows[0]
            obs = {
                "features": first["features"],
                "history_features": first.get("history_features", []),
                "allowed": first["allowed"],
                "candidates": [
                    {
                        "action": name,
                        "allowed": bool(first["candidates"][name]["allowed"]),
                        "score": float(first["candidates"][name]["score"]),
                    }
                    for name in first["candidate_actions"]
                ],
                "rule_action": first["rule_action"],
                "rule_action_index": int(first["rule_action_index"]),
            }
            best_return = max(float(row[return_key]) for row in rows)
            row_by_action = {int(row["action_index"]): row for row in rows}
            mode_specs: list[tuple[str, dict | None, str, str, float, float]] = [
                ("rule", None, "rule", "continuous", default_weight, default_margin),
                (
                    "improved_rule",
                    None,
                    "improved_rule",
                    "continuous",
                    default_weight,
                    default_margin,
                ),
                (
                    "random",
                    None,
                    "random",
                    "continuous",
                    default_weight,
                    default_margin,
                ),
            ]
            for model_name, policy in models.items():
                cal = calibration.get("models", {}).get(model_name, {})
                weight = float(cal.get("correction_weight", default_weight))
                margin = float(cal.get("confidence_margin", default_margin))
                mode_specs.extend(
                    [
                        (
                            f"{model_name}:network_value",
                            policy,
                            "network_value",
                            "continuous",
                            default_weight,
                            default_margin,
                        ),
                        (
                            f"{model_name}:rule_plus_learning",
                            policy,
                            "rule_plus_learning",
                            "continuous",
                            weight,
                            margin,
                        ),
                        (
                            f"{model_name}:fallback",
                            policy,
                            "rule_plus_fallback",
                            "continuous",
                            weight,
                            margin,
                        ),
                    ]
                )
            for (
                mode,
                policy,
                selector,
                schedule,
                weight,
                margin,
            ) in mode_specs:
                if selector == "rule":
                    action = int(obs["rule_action_index"])
                elif selector == "improved_rule":
                    action = choose_improved_rule(obs)
                elif selector == "random":
                    legal = legal_action_indices(obs["allowed"])
                    action = legal[rng.randrange(len(legal))]
                else:
                    assert policy is not None
                    action = choose_for_selector(obs, policy, selector, weight, margin)
                if action not in row_by_action:
                    action = int(obs["rule_action_index"])
                chosen = row_by_action[action]
                regret = best_return - float(chosen[return_key])
                results[mode].append(
                    {
                        "regret": regret,
                        "chosen_return": float(chosen[return_key]),
                        "success": bool(
                            chosen.get(
                                "counterfactual_success_policy"
                                if "policy" in return_key
                                else "counterfactual_success",
                                False,
                            )
                        ),
                        "top_match": regret <= 1e-4,
                        "scenario": str(first["scenario"]),
                        "map_id": str(first["map_id"]),
                        "changed_from_rule": action != int(obs["rule_action_index"]),
                    }
                )

        def summarize_offline(rows: list[dict]) -> dict:
            count = max(1, len(rows))
            regrets = sorted(float(row["regret"]) for row in rows)
            p90 = (
                regrets[
                    min(
                        len(regrets) - 1,
                        int(round((len(regrets) - 1) * 0.9)),
                    )
                ]
                if regrets
                else 0.0
            )
            return {
                "states": len(rows),
                "mean_regret": round(sum(regrets) / count, 4),
                "median_regret": round(regrets[len(regrets) // 2], 4)
                if regrets
                else 0.0,
                "p90_regret": round(p90, 4),
                "max_regret": round(max(regrets), 4) if regrets else 0.0,
                "top_choice_accuracy": round(
                    sum(1 for row in rows if row["top_match"]) / count, 4
                ),
                "mean_counterfactual_return": round(
                    sum(float(row["chosen_return"]) for row in rows) / count, 4
                ),
                "success_rate": round(
                    sum(1 for row in rows if row["success"]) / count, 4
                ),
                "changed_from_rule_rate": round(
                    sum(1 for row in rows if row["changed_from_rule"]) / count,
                    4,
                ),
            }

        summary = {
            "states": len(by_state),
            "return_key": return_key,
            "modes": {mode: summarize_offline(rows) for mode, rows in results.items()},
        }
        by_scenario: dict[str, dict] = {}
        scenario_names = sorted(
            {row["scenario"] for rows in results.values() for row in rows}
        )
        for scenario in scenario_names:
            by_scenario[scenario] = {}
            for mode, rows in results.items():
                subset = [row for row in rows if row["scenario"] == scenario]
                if subset:
                    by_scenario[scenario][mode] = summarize_offline(subset)
        summary["by_scenario"] = by_scenario
        output[return_key] = summary
    return output


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--seeds", default="60000,60001,60002,60003,60004")
    parser.add_argument(
        "--scenarios",
        default=",".join([*CONTROLLED_SCENARIOS, *NATURAL_SCENARIOS]),
    )
    parser.add_argument("--map-id", default="arena_d")
    parser.add_argument("--task-mode", default="scenario")
    parser.add_argument("--model", action="append", default=[], help="name=path.json")
    parser.add_argument(
        "--model-modes",
        default=",".join(DEFAULT_MODEL_MODES),
        help="comma-separated model mode names",
    )
    parser.add_argument("--correction-weight", type=float, default=5.0)
    parser.add_argument("--confidence-margin", type=float, default=1.0)
    parser.add_argument(
        "--calibration",
        type=Path,
        default=None,
        help="validation calibration JSON with models.<name>.confidence_margin",
    )
    parser.add_argument("--counterfactual-test", type=Path, default=None)
    parser.add_argument(
        "--offline-return-keys",
        default="counterfactual_return_policy,counterfactual_return_rule",
    )
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--tag", default="r63c-sequential-eval")
    args = parser.parse_args()
    seeds = [int(item.strip()) for item in args.seeds.split(",") if item.strip()]
    scenarios = [item.strip() for item in args.scenarios.split(",") if item.strip()]
    model_modes = [item.strip() for item in args.model_modes.split(",") if item.strip()]
    models: dict[str, dict] = {}
    for item in args.model:
        name, path = item.split("=", 1)
        models[name] = load_value_policy(Path(path).resolve())
    calibration = {"models": {}}
    if args.calibration is not None:
        calibration = json.loads(args.calibration.read_text(encoding="utf-8"))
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
        report = {
            "schema": 1,
            "kind": "r63c_sequential_value_eval",
            "scenarios": scenarios,
            "map_id": args.map_id,
            "task_mode": args.task_mode,
            "seeds": seeds,
            "correction_weight": args.correction_weight,
            "confidence_margin": args.confidence_margin,
            "calibration": calibration,
            "models": {
                name: {
                    "layers": len(policy["layers"]),
                    "input_dim": int(
                        policy.get(
                            "input_dim",
                            len(policy["layers"][0]["weight"][0]),
                        )
                    ),
                    "metadata": policy.get("metadata", {}),
                }
                for name, policy in models.items()
            },
            "modes": {},
        }
        for mode in ("rule", "improved_rule", "random"):
            report["modes"][mode] = evaluate_mode(
                client,
                mode,
                mode,
                "continuous",
                scenarios,
                seeds,
                args.map_id,
                args.task_mode,
                None,
                args.correction_weight,
                args.confidence_margin,
            )
            print(
                mode,
                json.dumps(
                    {
                        key: report["modes"][mode][key]
                        for key in (
                            "success_rate",
                            "objective_success_rate",
                            "mean_return",
                            "mean_steps",
                            "bot_death_rate",
                        )
                    },
                    ensure_ascii=False,
                ),
                flush=True,
            )
        for model_name, policy in models.items():
            cal = calibration.get("models", {}).get(model_name, {})
            for mode_name in model_modes:
                definition = mode_definition(mode_name)
                weight = float(
                    cal.get(
                        "correction_weight",
                        args.correction_weight,
                    )
                )
                margin = float(cal.get("confidence_margin", args.confidence_margin))
                mode = f"{model_name}:{mode_name}"
                report["modes"][mode] = evaluate_mode(
                    client,
                    mode,
                    str(definition["selector"]),
                    str(definition["schedule"]),
                    scenarios,
                    seeds,
                    args.map_id,
                    args.task_mode,
                    policy,
                    weight,
                    margin,
                )
                report["modes"][mode]["correction_weight"] = weight
                report["modes"][mode]["confidence_margin"] = margin
                print(
                    mode,
                    json.dumps(
                        {
                            key: report["modes"][mode][key]
                            for key in (
                                "success_rate",
                                "objective_success_rate",
                                "mean_return",
                                "mean_steps",
                                "bot_death_rate",
                                "illegal_action_rate",
                                "hold_rate",
                                "mean_longest_hold_run",
                            )
                        },
                        ensure_ascii=False,
                    ),
                    flush=True,
                )
        if args.counterfactual_test is not None:
            return_keys = [
                item.strip()
                for item in args.offline_return_keys.split(",")
                if item.strip()
            ]
            report["offline_regret"] = offline_regret(
                args.counterfactual_test.resolve(),
                models,
                calibration,
                args.correction_weight,
                args.confidence_margin,
                return_keys,
            )
        out.write_text(
            json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8"
        )
        client.close()
        print("SEQUENTIAL_VALUE_EVAL_WRITTEN", out, flush=True)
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
