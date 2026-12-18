"""R63-C P1 DAgger-style sequential counterfactual data collection.

1. Roll out rule and learned policies on controlled + natural-random scenarios.
2. Pool intermediate states along those real trajectories (not just initial
   states), prioritizing repeated actions / hold streaks / stalled progress /
   policy-rule disagreement / mask changes on loss episodes.
3. Select a budget with a natural-random scenario share and keep independent
   unseen map/scenario splits.
4. For each selected state, replay its recorded action prefix from reset
   (determinism check), enumerate every legal candidate action for one
   high-level step, then continue with either:
     - continuation=rule   (single-step value target), or
     - continuation=policy (sequential/policy-iteration target using the
       provided learned selector as continuation policy).
5. Store immediate + long-term returns, advantages vs the rule action under
   each continuation, and replay/execution consistency checks.
"""

from __future__ import annotations

import argparse
import json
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
from behavior_rl import validate_observation  # noqa: E402
from behavior_value import CONTROLLED_SCENARIOS, choose_for_selector, load_value_policy  # noqa: E402
from heavy_run_lock import HeavyRunLock  # noqa: E402

GODOT_EXE = r"D:\Godot\4.7.1\Godot_v4.7.1-stable_win64_console.exe"
NATURAL_SCENARIOS = {"dynamic_mix", "default"}


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def compact_obs(obs: dict) -> dict:
    return {
        "features": [float(value) for value in obs["features"]],
        "history_features": [float(value) for value in obs.get("history_features", [])],
        "allowed": [bool(flag) for flag in obs["allowed"]],
        "candidates": [
            {
                "action": str(row.get("action", "")),
                "allowed": bool(row.get("allowed", False)),
                "score": float(row.get("score", 0.0)),
            }
            for row in obs.get("candidates", [])
        ],
        "rule_action": str(obs.get("rule_action", "hold")),
        "rule_action_index": int(obs.get("rule_action_index", len(ACTION_NAMES) - 1)),
        "visible": bool(obs.get("visible", False)),
        "task_type": str(obs.get("task_type", "objective")),
        "map_id": str(obs.get("map_id", "")),
        "objective_distance": float(obs.get("objective_distance", 0.0)),
    }


def selection_order_key(state: dict) -> int:
    text = (
        f"{state['map_id']}:{state['scenario']}:{state['seed']}:"
        f"{state['source']}:{state['step_index']}"
    )
    value = 17
    for char in text:
        value = (value * 31 + ord(char)) % 1000003
    return value


def choose_action(
    obs: dict,
    policy: dict | None,
    selector: str,
    correction_weight: float,
    confidence_margin: float,
) -> int:
    if selector == "rule":
        return -1
    if policy is None:
        raise ValueError(f"selector {selector} requires a model")
    return int(
        choose_for_selector(obs, policy, selector, correction_weight, confidence_margin)
    )


def max_history_diff(a: list[float], b: list[float]) -> float:
    if len(a) != len(b):
        return 999.0
    if not a:
        return 0.0
    return float(max(abs(float(x) - float(y)) for x, y in zip(a, b, strict=True)))


def run_trajectory(
    client,
    seed: int,
    scenario: str,
    map_id: str,
    task_mode: str,
    source_name: str,
    source_selector: str,
    source_policy: dict | None,
    correction_weight: float,
    confidence_margin: float,
    max_steps: int,
) -> dict:
    scenario_arg = "" if scenario == "default" else scenario
    obs, reset_info = client.reset(seed, scenario_arg, map_id, task_mode)
    validate_observation(obs)
    states: list[dict] = []
    dispatched: list[int] = []
    steps = 0
    total_reward = 0.0
    done = False
    last_info = reset_info
    previous_mask: tuple[bool, ...] | None = None
    action_run = 0
    last_action_name = ""
    while not done and steps < max_steps:
        validate_observation(obs)
        obs_compact = compact_obs(obs)
        action = choose_action(
            obs,
            source_policy,
            source_selector,
            correction_weight,
            confidence_margin,
        )
        mask = tuple(bool(flag) for flag in obs_compact["allowed"])
        candidates = {
            str(row["action"]): {
                "allowed": bool(row["allowed"]),
                "score": float(row["score"]),
            }
            for row in obs_compact["candidates"]
        }
        rule_index = int(obs_compact["rule_action_index"])
        action_name = (
            ACTION_NAMES[action] if action >= 0 else str(obs_compact["rule_action"])
        )
        if action_name == last_action_name:
            action_run += 1
        else:
            last_action_name = action_name
            action_run = 1
        history = obs_compact["history_features"]
        states.append(
            {
                "map_id": map_id,
                "scenario": scenario,
                "seed": seed,
                "source": source_name,
                "source_selector": source_selector,
                "step_index": steps,
                "prefix_actions": list(dispatched),
                "reward_before": round(total_reward, 4),
                "obs": obs_compact,
                "candidates": candidates,
                "rule_index": rule_index,
                "source_action_index": action,
                "source_action_name": action_name,
                "mask_changed": previous_mask is not None and mask != previous_mask,
                "action_run": action_run,
                "hold_run": bool(action_name == "hold" and action_run >= 2),
                "repeat_action": action_run >= 2,
                "stalled": (len(history) > 3 and float(history[3]) >= 0.1),
                "intel_fresh": len(history) > 6 and float(history[6]) > 0.5,
                "low_health": (
                    float(obs_compact["features"][4]) < 0.35
                    or float(obs_compact["features"][5]) > 0.5
                ),
                "differs_from_rule": action >= 0 and action != rule_index,
            }
        )
        previous_mask = mask
        dispatched.append(action)
        obs, reward, terminated, truncated, info = client.step(action)
        total_reward += float(reward)
        steps += 1
        done = bool(terminated or truncated)
        last_info = info
    task_success = bool(
        last_info.get("task_success", last_info.get("objective_reached", False))
    )
    return {
        "states": states,
        "return": round(total_reward, 4),
        "success": task_success,
        "objective_success": bool(last_info.get("objective_reached", False)),
        "bot_dead": bool(last_info.get("bot_dead", False)),
        "steps": steps,
        "task_type": str(last_info.get("task_type", "objective")),
        "reset_info": reset_info,
    }


def replay_to_state(
    client,
    seed: int,
    scenario: str,
    map_id: str,
    task_mode: str,
    prefix_actions: list[int],
    expected_obs: dict,
) -> tuple[dict, float, float, bool]:
    scenario_arg = "" if scenario == "default" else scenario
    obs, _ = client.reset(seed, scenario_arg, map_id, task_mode)
    validate_observation(obs)
    for action in prefix_actions:
        obs, _reward, terminated, truncated, _info = client.step(int(action))
        if terminated or truncated:
            return obs, 999.0, 999.0, False
        validate_observation(obs)
    feature_diff = float(
        max(
            abs(float(a) - float(b))
            for a, b in zip(obs["features"], expected_obs["features"], strict=True)
        )
    )
    history_diff = max_history_diff(
        obs.get("history_features", []),
        expected_obs.get("history_features", []),
    )
    allowed_match = [bool(flag) for flag in obs["allowed"]] == [
        bool(flag) for flag in expected_obs["allowed"]
    ]
    return obs, feature_diff, history_diff, allowed_match


def evaluate_candidate(
    client,
    state: dict,
    action_index: int,
    task_mode: str,
    continuation: str,
    continuation_policy: dict | None,
    continuation_selector: str,
    correction_weight: float,
    confidence_margin: float,
    max_steps: int,
) -> dict:
    obs, feature_diff, history_diff, allowed_match = replay_to_state(
        client,
        int(state["seed"]),
        str(state["scenario"]),
        str(state["map_id"]),
        task_mode,
        list(state["prefix_actions"]),
        state["obs"],
    )
    obs, immediate_reward, terminated, truncated, immediate_info = client.step(
        int(action_index)
    )
    steps_total = len(state["prefix_actions"]) + 1
    total_reward = float(immediate_reward)
    done = bool(terminated or truncated)
    last_info = immediate_info
    while not done and steps_total < max_steps:
        next_action = choose_action(
            obs,
            continuation_policy,
            continuation_selector,
            correction_weight,
            confidence_margin,
        )
        obs, reward, terminated, truncated, step_info = client.step(next_action)
        total_reward += float(reward)
        steps_total += 1
        done = bool(terminated or truncated)
        last_info = step_info
    task_success = bool(
        last_info.get("task_success", last_info.get("objective_reached", False))
    )
    intended = ACTION_NAMES[action_index]
    executed = str(immediate_info.get("executed_action", ""))
    if not executed:
        executed = str(immediate_info.get("decision_action", ""))
    if not executed:
        executed = intended
    return {
        "replay_feature_diff": round(feature_diff, 6),
        "replay_history_diff": round(history_diff, 6),
        "replay_allowed_match": allowed_match,
        "immediate_reward": round(float(immediate_reward), 4),
        "immediate_info": {
            key: immediate_info.get(key)
            for key in (
                "action_name",
                "executed_action",
                "executed_state",
                "decision_action",
                "override_applied",
                "override_rejected",
                "illegal_action",
                "task_type",
                "task_target_distance",
                "task_progress",
                "task_progress_delta",
                "task_success",
                "objective_reached",
                "bot_health",
                "enemy_health",
                "bot_dead",
                "enemy_killed",
                "damage_taken",
                "damage_dealt",
                "intel_freshness",
                "task_executor",
            )
        },
        "continuation": continuation,
        "effective_executed_action": executed,
        "executed_matches_intended": executed == intended,
        "return": round(total_reward, 4),
        "success": task_success,
        "objective_success": bool(last_info.get("objective_reached", False)),
        "bot_dead": bool(last_info.get("bot_dead", False)),
        "steps": steps_total - len(state["prefix_actions"]),
        "total_episode_steps": steps_total,
        "final_task_distance": float(last_info.get("task_target_distance", 0.0)),
        "final_objective_distance": float(last_info.get("objective_distance", 0.0)),
    }


def state_tier(state: dict) -> int:
    flags = (
        bool(state["repeat_action"])
        or bool(state["hold_run"])
        or bool(state["stalled"])
        or bool(state["differs_from_rule"])
        or bool(state["mask_changed"])
        or bool(state["low_health"])
        or bool(state["intel_fresh"])
    )
    intermediate = int(state["step_index"]) > 0
    if (
        intermediate
        and bool(state["episode_loss"])
        and (
            bool(state["repeat_action"])
            or bool(state["hold_run"])
            or bool(state["stalled"])
            or bool(state["differs_from_rule"])
            or bool(state["mask_changed"])
        )
    ):
        return 0
    if intermediate and flags:
        return 1
    if intermediate:
        return 2
    if flags:
        return 2
    return 3


def select_states(
    pool: list[dict], target_states: int, natural_fraction: float
) -> list[dict]:
    deduped: list[dict] = []
    seen: set[tuple] = set()
    for state in pool:
        obs = state["obs"]
        signature = (
            state["map_id"],
            state["scenario"],
            state["seed"],
            int(state["step_index"]),
            tuple(round(float(v), 3) for v in obs["features"]),
            tuple(round(float(v), 3) for v in obs["history_features"]),
            tuple(bool(v) for v in obs["allowed"]),
        )
        if signature in seen:
            continue
        seen.add(signature)
        state["tier"] = state_tier(state)
        state["is_natural"] = str(state["scenario"]) in NATURAL_SCENARIOS
        state["selection_key"] = selection_order_key(state)
        deduped.append(state)

    def ordered(states: list[dict]) -> list[dict]:
        return sorted(
            states,
            key=lambda item: (
                int(item["tier"]),
                int(item["selection_key"]),
                str(item["source"]),
                int(item["step_index"]),
            ),
        )

    natural = ordered([s for s in deduped if s["is_natural"]])
    controlled = ordered([s for s in deduped if not s["is_natural"]])
    target_natural = min(
        target_states, int(round(target_states * float(natural_fraction)))
    )
    target_controlled = target_states - target_natural
    selected = natural[:target_natural] + controlled[:target_controlled]
    selected_keys = {id(state) for state in selected}
    if len(selected) < target_states:
        remaining_natural = [s for s in natural if id(s) not in selected_keys]
        remaining_controlled = [s for s in controlled if id(s) not in selected_keys]
        for state in remaining_natural + remaining_controlled:
            if len(selected) >= target_states:
                break
            selected.append(state)
            selected_keys.add(id(state))
    return selected


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--scenarios",
        default=",".join([*CONTROLLED_SCENARIOS, "dynamic_mix", "default"]),
    )
    parser.add_argument("--maps", default="arena_a,arena_b")
    parser.add_argument("--seed-start", type=int, default=31000)
    parser.add_argument("--seed-count", type=int, default=24)
    parser.add_argument("--target-states", type=int, default=240)
    parser.add_argument("--natural-fraction", type=float, default=0.55)
    parser.add_argument(
        "--priority-return-threshold",
        type=float,
        default=2.0,
        help="states on episodes with failure/death or return <= threshold are loss states",
    )
    parser.add_argument(
        "--source-selectors",
        default="rule,rule_plus_learning",
        help="trajectory sources; rule plus learned selector names from behavior_value",
    )
    parser.add_argument("--model", action="append", default=[], help="name=path.json")
    parser.add_argument(
        "--source-model", default="", help="model name for learned sources"
    )
    parser.add_argument("--continuation-selector", default="rule_plus_learning")
    parser.add_argument(
        "--continuation-model", default="", help="model name; default source model"
    )
    parser.add_argument("--continuations", default="rule,policy")
    parser.add_argument("--task-mode", default="scenario")
    parser.add_argument("--correction-weight", type=float, default=5.0)
    parser.add_argument("--confidence-margin", type=float, default=1.0)
    parser.add_argument("--max-steps", type=int, default=20)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--tag", default="r63c-sequential-counterfactual")
    args = parser.parse_args()
    scenarios = [item.strip() for item in args.scenarios.split(",") if item.strip()]
    maps = [item.strip() for item in args.maps.split(",") if item.strip()]
    seeds = [args.seed_start + index for index in range(args.seed_count)]
    source_selectors = [
        item.strip() for item in args.source_selectors.split(",") if item.strip()
    ]
    continuations = [
        item.strip() for item in args.continuations.split(",") if item.strip()
    ]
    models: dict[str, dict] = {}
    for item in args.model:
        name, path = item.split("=", 1)
        models[name] = load_value_policy(Path(path).resolve())
    source_model_name = args.source_model
    if not source_model_name:
        source_model_name = next(iter(models), "")
    continuation_model_name = args.continuation_model or source_model_name
    source_policy = models.get(source_model_name) if source_model_name else None
    continuation_policy = (
        models.get(continuation_model_name) if continuation_model_name else None
    )
    for selector in source_selectors:
        if selector != "rule" and source_policy is None:
            raise SystemExit(f"selector {selector} requires --model")
    if any(item == "policy" for item in continuations):
        if args.continuation_selector != "rule" and continuation_policy is None:
            raise SystemExit("policy continuation requires --model")

    out = args.out.resolve()
    out.parent.mkdir(parents=True, exist_ok=True)
    port = free_port()
    log_file = out.with_suffix(".server.log").open("w", encoding="utf-8")
    lock = HeavyRunLock(task=args.tag, project=str(ROOT), need_gb=1.5, timeout_s=5400)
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
        pool: list[dict] = []
        source_summaries: dict[str, dict] = defaultdict(
            lambda: {
                "episodes": 0,
                "success": 0,
                "bot_dead": 0,
                "steps": 0,
                "return": 0.0,
                "states": 0,
            }
        )
        for map_id in maps:
            for scenario in scenarios:
                for seed in seeds:
                    for selector in source_selectors:
                        source_name = (
                            "rule" if selector == "rule" else f"model:{selector}"
                        )
                        source_selector = "rule" if selector == "rule" else selector
                        trajectory = run_trajectory(
                            client,
                            seed,
                            scenario,
                            map_id,
                            args.task_mode,
                            source_name,
                            source_selector,
                            None if selector == "rule" else source_policy,
                            args.correction_weight,
                            args.confidence_margin,
                            args.max_steps,
                        )
                        loss = bool(
                            (not trajectory["success"])
                            or trajectory["bot_dead"]
                            or float(trajectory["return"])
                            <= args.priority_return_threshold
                        )
                        summary = source_summaries[source_name]
                        summary["episodes"] += 1
                        summary["success"] += int(trajectory["success"])
                        summary["bot_dead"] += int(trajectory["bot_dead"])
                        summary["steps"] += int(trajectory["steps"])
                        summary["return"] += float(trajectory["return"])
                        summary["states"] += len(trajectory["states"])
                        for state in trajectory["states"]:
                            state["episode_loss"] = loss
                            state["episode_success"] = bool(trajectory["success"])
                            state["episode_return"] = float(trajectory["return"])
                            state["episode_bot_dead"] = bool(trajectory["bot_dead"])
                            state["episode_step_count"] = int(trajectory["steps"])
                            pool.append(state)
        selected_states = select_states(pool, args.target_states, args.natural_fraction)
        print(
            "SELECTED",
            len(selected_states),
            "from pool",
            len(pool),
            "elapsed",
            round(time.time() - started, 1),
            flush=True,
        )
        rows: list[dict] = []
        coverage: Counter = Counter()
        scenario_states: Counter = Counter()
        map_states: Counter = Counter()
        source_states: Counter = Counter()
        tier_counts: Counter = Counter()
        natural_states = 0
        intermediate_states = 0
        step_histogram: Counter = Counter()
        max_feature_diff = 0.0
        max_history_diff = 0.0
        replay_allowed_mismatches = 0
        execution_mismatches: dict[str, int] = Counter()
        execution_totals: dict[str, int] = Counter()
        rule_continuation_mismatches = 0
        rule_continuation_checked = 0
        max_rule_continuation_mismatch = 0.0
        for state_index, state in enumerate(selected_states):
            obs0 = state["obs"]
            allowed = [bool(flag) for flag in obs0["allowed"]]
            scenario = str(state["scenario"])
            map_id = str(state["map_id"])
            seed = int(state["seed"])
            source = str(state["source"])
            scenario_states[scenario] += 1
            map_states[map_id] += 1
            source_states[source] += 1
            tier_counts[str(state["tier"])] += 1
            natural_states += int(state["is_natural"])
            intermediate_states += int(int(state["step_index"]) > 0)
            step_histogram[str(state["step_index"])] += 1
            for index, name in enumerate(ACTION_NAMES):
                if allowed[index]:
                    coverage[name] += 1
            state_rows: list[dict] = []
            for action_index, action_name in enumerate(ACTION_NAMES):
                if not allowed[action_index]:
                    continue
                results: dict[str, dict] = {}
                for continuation in continuations:
                    if continuation == "rule":
                        result = evaluate_candidate(
                            client,
                            state,
                            action_index,
                            args.task_mode,
                            "rule",
                            None,
                            "rule",
                            args.correction_weight,
                            args.confidence_margin,
                            args.max_steps,
                        )
                    elif continuation == "policy":
                        result = evaluate_candidate(
                            client,
                            state,
                            action_index,
                            args.task_mode,
                            "policy",
                            continuation_policy
                            if args.continuation_selector != "rule"
                            else None,
                            args.continuation_selector,
                            args.correction_weight,
                            args.confidence_margin,
                            args.max_steps,
                        )
                    else:
                        raise ValueError(continuation)
                    results[continuation] = result
                    max_feature_diff = max(
                        max_feature_diff, float(result["replay_feature_diff"])
                    )
                    max_history_diff = max(
                        max_history_diff, float(result["replay_history_diff"])
                    )
                    if not bool(result["replay_allowed_match"]):
                        replay_allowed_mismatches += 1
                    mismatched = not bool(result["executed_matches_intended"])
                    execution_totals[continuation] += 1
                    if mismatched:
                        execution_mismatches[continuation] += 1
                    if (
                        continuation == "rule"
                        and source == "rule"
                        and action_index == int(obs0["rule_action_index"])
                    ):
                        expected_return = float(state["episode_return"]) - float(
                            state["reward_before"]
                        )
                        mismatch = abs(float(result["return"]) - expected_return)
                        rule_continuation_checked += 1
                        max_rule_continuation_mismatch = max(
                            max_rule_continuation_mismatch, mismatch
                        )
                        if mismatch > 1e-3:
                            rule_continuation_mismatches += 1
                rule_result = results.get("rule")
                policy_result = results.get("policy")
                row = {
                    "map_id": map_id,
                    "scenario": scenario,
                    "seed": seed,
                    "state_id": (
                        f"{map_id}:{scenario}:{seed}:s{int(state['step_index'])}"
                        f":{state['source']}"
                    ),
                    "source": source,
                    "source_selector": str(state["source_selector"]),
                    "step_index": int(state["step_index"]),
                    "prefix_actions": list(state["prefix_actions"]),
                    "priority_loss": bool(state["episode_loss"]),
                    "episode_success": bool(state["episode_success"]),
                    "episode_bot_dead": bool(state["episode_bot_dead"]),
                    "key_flags": {
                        "repeat_action": bool(state["repeat_action"]),
                        "hold_run": bool(state["hold_run"]),
                        "stalled": bool(state["stalled"]),
                        "differs_from_rule": bool(state["differs_from_rule"]),
                        "mask_changed": bool(state["mask_changed"]),
                        "low_health": bool(state["low_health"]),
                        "intel_fresh": bool(state["intel_fresh"]),
                    },
                    "task_mode": args.task_mode,
                    "task_type": str(obs0.get("task_type", "objective")),
                    "features": obs0["features"],
                    "history_features": obs0["history_features"],
                    "allowed": allowed,
                    "candidate_actions": [r["action"] for r in obs0["candidates"]],
                    "candidates": state["candidates"],
                    "rule_action": str(obs0["rule_action"]),
                    "rule_action_index": int(obs0["rule_action_index"]),
                    "action_index": action_index,
                    "action_name": action_name,
                    "is_rule_action": action_index == int(obs0["rule_action_index"]),
                }
                if rule_result is not None:
                    row.update(
                        {
                            "replay_feature_diff": rule_result["replay_feature_diff"],
                            "replay_history_diff": rule_result["replay_history_diff"],
                            "replay_allowed_match": rule_result["replay_allowed_match"],
                            "immediate_reward": rule_result["immediate_reward"],
                            "immediate_info": rule_result["immediate_info"],
                            "effective_executed_action": rule_result[
                                "effective_executed_action"
                            ],
                            "executed_matches_intended": rule_result[
                                "executed_matches_intended"
                            ],
                            "counterfactual_return": rule_result["return"],
                            "counterfactual_success": rule_result["success"],
                            "counterfactual_objective_success": rule_result[
                                "objective_success"
                            ],
                            "counterfactual_bot_dead": rule_result["bot_dead"],
                            "counterfactual_steps": rule_result["steps"],
                            "counterfactual_total_steps": rule_result[
                                "total_episode_steps"
                            ],
                            "counterfactual_final_distance": rule_result[
                                "final_task_distance"
                            ],
                            "counterfactual_final_objective_distance": rule_result[
                                "final_objective_distance"
                            ],
                            "counterfactual_return_rule": rule_result["return"],
                            "counterfactual_success_rule": rule_result["success"],
                            "counterfactual_steps_rule": rule_result["steps"],
                        }
                    )
                if policy_result is not None:
                    row.update(
                        {
                            "immediate_reward_policy": policy_result[
                                "immediate_reward"
                            ],
                            "counterfactual_return_policy": policy_result["return"],
                            "counterfactual_success_policy": policy_result["success"],
                            "counterfactual_objective_success_policy": policy_result[
                                "objective_success"
                            ],
                            "counterfactual_bot_dead_policy": policy_result["bot_dead"],
                            "counterfactual_steps_policy": policy_result["steps"],
                            "counterfactual_total_steps_policy": policy_result[
                                "total_episode_steps"
                            ],
                            "executed_matches_intended_policy": policy_result[
                                "executed_matches_intended"
                            ],
                            "effective_executed_action_policy": policy_result[
                                "effective_executed_action"
                            ],
                            "replay_history_diff_policy": policy_result[
                                "replay_history_diff"
                            ],
                        }
                    )
                state_rows.append(row)
                rows.append(row)
            if state_rows:
                rule_baseline = next(
                    (
                        row
                        for row in state_rows
                        if int(row["action_index"]) == int(obs0["rule_action_index"])
                        and "counterfactual_return_rule" in row
                    ),
                    None,
                )
                policy_baseline = next(
                    (
                        row
                        for row in state_rows
                        if int(row["action_index"]) == int(obs0["rule_action_index"])
                        and "counterfactual_return_policy" in row
                    ),
                    None,
                )
                for row in state_rows:
                    if "counterfactual_return_rule" in row:
                        base = (
                            float(rule_baseline["counterfactual_return_rule"])
                            if rule_baseline is not None
                            else 0.0
                        )
                        advantage = round(
                            float(row["counterfactual_return_rule"]) - base, 4
                        )
                        row["advantage_vs_rule"] = advantage
                        row["advantage_vs_rule_rule"] = advantage
                        row["relative_return"] = advantage
                    if "counterfactual_return_policy" in row:
                        base = (
                            float(policy_baseline["counterfactual_return_policy"])
                            if policy_baseline is not None
                            else 0.0
                        )
                        row["advantage_vs_rule_policy"] = round(
                            float(row["counterfactual_return_policy"]) - base, 4
                        )
            if (state_index + 1) % 20 == 0:
                print(
                    "PROGRESS",
                    state_index + 1,
                    "/",
                    len(selected_states),
                    "rows",
                    len(rows),
                    "elapsed",
                    round(time.time() - started, 1),
                    flush=True,
                )
        by_action: dict[str, dict] = {}
        for name in ACTION_NAMES:
            subset = [row for row in rows if row["action_name"] == name]
            if not subset:
                continue
            entry: dict = {
                "samples": len(subset),
                "mean_immediate_reward": round(
                    sum(float(row["immediate_reward"]) for row in subset) / len(subset),
                    4,
                ),
            }
            if "advantage_vs_rule_rule" in subset[0]:
                advantages = [float(row["advantage_vs_rule_rule"]) for row in subset]
                entry["mean_advantage_rule"] = round(
                    sum(advantages) / len(advantages), 4
                )
                entry["mean_return_rule"] = round(
                    sum(float(row["counterfactual_return_rule"]) for row in subset)
                    / len(subset),
                    4,
                )
                entry["success_rate_rule"] = round(
                    sum(1 for row in subset if row["counterfactual_success_rule"])
                    / len(subset),
                    4,
                )
            if "advantage_vs_rule_policy" in subset[0]:
                advantages = [float(row["advantage_vs_rule_policy"]) for row in subset]
                entry["mean_advantage_policy"] = round(
                    sum(advantages) / len(advantages), 4
                )
                entry["mean_return_policy"] = round(
                    sum(float(row["counterfactual_return_policy"]) for row in subset)
                    / len(subset),
                    4,
                )
                entry["success_rate_policy"] = round(
                    sum(1 for row in subset if row["counterfactual_success_policy"])
                    / len(subset),
                    4,
                )
            by_action[name] = entry
        source_summary_out = {}
        for name, summary in source_summaries.items():
            episodes = max(1, int(summary["episodes"]))
            source_summary_out[name] = {
                "episodes": int(summary["episodes"]),
                "success_rate": round(int(summary["success"]) / episodes, 4),
                "bot_death_rate": round(int(summary["bot_dead"]) / episodes, 4),
                "mean_return": round(float(summary["return"]) / episodes, 4),
                "mean_steps": round(int(summary["steps"]) / episodes, 2),
                "states": int(summary["states"]),
            }
        report = {
            "schema": 1,
            "kind": "r63c_sequential_counterfactual_values",
            "maps": maps,
            "scenarios": scenarios,
            "seeds": seeds,
            "task_mode": args.task_mode,
            "max_steps": args.max_steps,
            "priority_return_threshold": args.priority_return_threshold,
            "natural_fraction": args.natural_fraction,
            "source_selectors": source_selectors,
            "source_model": source_model_name,
            "continuation_selector": args.continuation_selector,
            "continuation_model": continuation_model_name,
            "continuations": continuations,
            "models": {
                name: {"layers": len(policy["layers"])}
                for name, policy in models.items()
            },
            "elapsed_seconds": round(time.time() - started, 2),
            "screening": {
                "source_trajectories": source_summary_out,
                "pool_states": len(pool),
                "selected_states": len(selected_states),
                "natural_states": natural_states,
                "natural_rate": round(natural_states / max(1, len(selected_states)), 4),
                "intermediate_states": intermediate_states,
                "intermediate_rate": round(
                    intermediate_states / max(1, len(selected_states)), 4
                ),
                "tier_counts": dict(tier_counts),
                "selected_step_histogram": dict(step_histogram),
                "selected_loss_states": sum(
                    1 for state in selected_states if state["episode_loss"]
                ),
                "max_replay_feature_diff": round(max_feature_diff, 6),
                "max_replay_history_diff": round(max_history_diff, 6),
                "replay_allowed_mismatches": replay_allowed_mismatches,
                "rule_continuation_checked": rule_continuation_checked,
                "rule_continuation_mismatches": rule_continuation_mismatches,
                "max_rule_continuation_mismatch": round(
                    max_rule_continuation_mismatch, 6
                ),
                "execution_mismatches": dict(execution_mismatches),
                "execution_totals": dict(execution_totals),
                "execution_mismatch_rate": {
                    key: round(
                        execution_mismatches.get(key, 0)
                        / max(1, execution_totals.get(key, 0)),
                        4,
                    )
                    for key in continuations
                },
            },
            "coverage": dict(coverage),
            "scenario_states": dict(scenario_states),
            "map_states": dict(map_states),
            "source_states": dict(source_states),
            "by_action": by_action,
            "rows": rows,
        }
        out.write_text(
            json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8"
        )
        client.close()
        print(
            "SEQUENTIAL_COUNTERFACTUAL_WRITTEN",
            out,
            "selected=",
            len(selected_states),
            "rows=",
            len(rows),
            "elapsed=",
            round(time.time() - started, 1),
            flush=True,
        )
        print(
            "selection",
            json.dumps(
                {
                    key: report["screening"][key]
                    for key in (
                        "selected_states",
                        "natural_rate",
                        "intermediate_rate",
                        "tier_counts",
                        "max_replay_feature_diff",
                        "max_replay_history_diff",
                        "replay_allowed_mismatches",
                        "rule_continuation_mismatches",
                        "execution_mismatch_rate",
                    )
                },
                ensure_ascii=False,
            ),
            flush=True,
        )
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
