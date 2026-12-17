"""R62-F P2 real-map BC warm-start + PPO training (small/medium MLP, 4 envs).

Trains on the real-map training split (Gatehouse + Mirage, L4-L7, hybrid
waypoint targets) and validates on held-out regions of a separate validation
map (Dustline). Final unseen-map evaluation (Inferno) is run separately with
eval_real_map_hybrid.py on saved policies. Reuses the R62-D PPO math (truncation
bootstrap, env-fitted normalization), 102-dim legal features, 33 actions and
cross-window heavy lock. No formal AI/release changes.
"""

from __future__ import annotations

import argparse
import json
import socket
import subprocess
import sys
import time
from collections import Counter, deque
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import numpy as np
import torch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "authoring"))
sys.path.insert(0, str(ROOT / "tools" / "ai"))

from heavy_run_lock import HeavyRunLock  # noqa: E402
from move_schema import ACTION_COUNT, TRAINING_FEATURE_DIM  # noqa: E402
from real_map_env_client import connect_with_retry  # noqa: E402
from rl_metrics import (  # noqa: E402
    compute_gae,
    mlp_parameter_count,
    summarize_episodes,
    episode_metrics,
)
from train_rl_movement import PolicyValue, save_policy_json  # noqa: E402

GODOT_EXE = r"D:\Godot\4.7.1\Godot_v4.7.1-stable_win64_console.exe"
# Strict split: training maps Gatehouse + Mirage; validation uses held-out
# Gatehouse local/dynamic regions (task types + seed range not used in train);
# final holdout map Inferno is evaluated separately after training.
DEFAULT_TRAIN_TASKS = (
    "L4:gatehouse,L5:mirage-classic-local,L6:mirage-classic-local,"
    "L7:mirage-classic-local"
)
DEFAULT_VAL_TASKS = "L5:gatehouse,L6:gatehouse"
MAX_EVAL_STEPS = 650
VAL_SEED_START = 50000


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def parse_tasks(spec: str) -> list[tuple[str, str]]:
    tasks: list[tuple[str, str]] = []
    for item in spec.split(","):
        if not item.strip():
            continue
        level, map_id = item.split(":", 1)
        tasks.append((level.strip(), map_id.strip()))
    if not tasks:
        raise ValueError("empty task list")
    return tasks


def launch_servers(
    count: int, out_dir: Path, tag: str, log_files: list
) -> list[subprocess.Popen]:
    processes: list[subprocess.Popen] = []
    for index in range(count):
        port = free_port()
        log_file = (out_dir / f"server_{tag}_e{index}.log").open("w", encoding="utf-8")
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
        proc._r62f_port = port  # type: ignore[attr-defined]
        processes.append(proc)
    return processes


def connect_servers(processes: list[subprocess.Popen], timeout: float = 60.0) -> list:
    clients = []
    for proc in processes:
        clients.append(
            connect_with_retry(int(proc._r62f_port), timeout=timeout)  # type: ignore[attr-defined]
        )
    return clients


class RealVecEnv:
    def __init__(self, clients: list) -> None:
        self.clients = clients
        self.count = len(clients)
        self.pool = ThreadPoolExecutor(max_workers=self.count)

    def step_all(self, actions: list[int]) -> list[tuple]:
        futures = [
            self.pool.submit(self.clients[index].step, int(actions[index]))
            for index in range(self.count)
        ]
        return [future.result() for future in futures]

    def close(self) -> None:
        self.pool.shutdown(wait=True)
        for client in self.clients:
            try:
                client.close()
            except Exception:
                pass


def policy_greedy_action(policy: PolicyValue, obs: np.ndarray) -> int:
    with torch.no_grad():
        logits = policy.logits(torch.from_numpy(obs).float())
        return int(torch.argmax(logits, dim=-1).item())


def calibrate_normalization(
    client,
    tasks: list[tuple[str, str]],
    seed_start: int,
    max_steps: int,
    layout: str = "legacy",
) -> dict:
    observations: list[np.ndarray] = []
    rng = np.random.default_rng(seed_start + 17)
    episode = 0
    collected = 0
    while collected < max_steps:
        level, map_id = tasks[episode % len(tasks)]
        obs, _info = client.reset(
            seed=seed_start + episode,
            mode="fast",
            level=level,
            map_id=map_id,
            nav_mode="hybrid",
            layout=layout,
        )
        use_random = episode % 2 == 1
        done = False
        steps = 0
        observations.append(obs.copy())
        collected += 1
        while not done and steps < MAX_EVAL_STEPS and collected < max_steps:
            if use_random:
                action = int(rng.integers(0, ACTION_COUNT))
            else:
                action = (
                    -1 if rng.random() > 0.1 else int(rng.integers(0, ACTION_COUNT))
                )
            obs, _reward, terminated, truncated, _info = client.step(action)
            observations.append(obs.copy())
            collected += 1
            steps += 1
            done = terminated or truncated
        episode += 1
    matrix = np.asarray(observations, dtype=np.float32)
    mean = matrix.mean(axis=0)
    std = matrix.std(axis=0)
    std = np.where(std < 1e-3, 1.0, std).astype(np.float32)
    return {
        "source": "real_map_training_env_calibration",
        "calibration_steps": int(collected),
        "calibration_episodes": int(episode),
        "tasks": [{"level": lv, "map_id": mid} for lv, mid in tasks],
        "seed_start": int(seed_start),
        "mean": np.round(mean.astype(np.float64), 6).tolist(),
        "std": np.round(std.astype(np.float64), 6).tolist(),
        "mean_array": mean,
        "std_array": std,
    }


def bc_warmstart(
    client,
    policy: PolicyValue,
    tasks: list[tuple[str, str]],
    demo_steps: int,
    demo_seed_base: int,
    epochs: int,
    layout: str = "legacy",
    rule_mode: str = "legacy",
) -> dict:
    demo_obs: list[np.ndarray] = []
    demo_actions: list[int] = []
    mismatches = 0
    stay_labels = 0
    episode = 0
    collected = 0
    started = time.time()
    while collected < demo_steps:
        level, map_id = tasks[episode % len(tasks)]
        obs, _info = client.reset(
            seed=demo_seed_base + episode,
            mode="fast",
            level=level,
            map_id=map_id,
            nav_mode="hybrid",
            layout=layout,
            rule_mode=rule_mode,
        )
        done = False
        steps = 0
        while not done and steps < MAX_EVAL_STEPS and collected < demo_steps:
            next_obs, _reward, terminated, truncated, info = client.step(-1)
            effective = int(info.get("action", info.get("rule_action", 0)))
            rule = int(info.get("rule_action", effective))
            if effective != rule:
                mismatches += 1
            if effective == 0:
                stay_labels += 1
            demo_obs.append(obs.copy())
            demo_actions.append(effective)
            collected += 1
            steps += 1
            done = terminated or truncated
            obs = next_obs
        episode += 1
    obs_t = torch.from_numpy(np.asarray(demo_obs, dtype=np.float32))
    actions_t = torch.tensor(demo_actions, dtype=torch.long)
    label_counts = Counter(demo_actions)
    total = max(1, len(demo_actions))
    label_entropy = 0.0
    for value in label_counts.values():
        prob = value / total
        label_entropy -= prob * float(np.log(prob))
    optimizer = torch.optim.Adam(policy.policy.parameters(), lr=1e-3)
    loss_fn = torch.nn.CrossEntropyLoss()
    policy.train()
    final_loss = 0.0
    for _epoch in range(epochs):
        permutation = torch.randperm(len(obs_t))
        losses = []
        for start in range(0, len(obs_t), 128):
            batch = permutation[start : start + 128]
            logits = policy.logits(obs_t[batch])
            loss = loss_fn(logits, actions_t[batch])
            optimizer.zero_grad(set_to_none=True)
            loss.backward()
            optimizer.step()
            losses.append(float(loss.item()))
        final_loss = float(np.mean(losses))
    policy.eval()
    with torch.no_grad():
        all_logits = policy.logits(obs_t)
        acc = float(
            (torch.argmax(all_logits, dim=-1) == actions_t).float().mean().item()
        )
        mean_entropy = float(
            torch.distributions.Categorical(logits=all_logits).entropy().mean().item()
        )
    return {
        "demo_steps": len(demo_actions),
        "demo_episodes": episode,
        "demo_seed_base": demo_seed_base,
        "tasks": [{"level": lv, "map_id": mid} for lv, mid in tasks],
        "epochs": epochs,
        "final_train_ce_loss": round(final_loss, 4),
        "train_accuracy": round(acc, 4),
        "policy_entropy_on_demos": round(mean_entropy, 4),
        "label_unique_count": len(label_counts),
        "label_entropy": round(label_entropy, 4),
        "label_stay_count": stay_labels,
        "label_action_vs_rule_mismatches": mismatches,
        "label_top": dict(label_counts.most_common(12)),
        "collect_and_train_wall_s": round(time.time() - started, 3),
    }


def eval_episode(
    client,
    policy: PolicyValue,
    level: str,
    map_id: str,
    seed: int,
    fallback_blocked_streak: int = 2,
    fallback_stagnant_steps: int = 8,
    fallback_duration: int = 6,
    layout: str = "legacy",
    rule_mode: str = "legacy",
) -> dict:
    obs, info = client.reset(
        seed=seed,
        mode="fast",
        level=level,
        map_id=map_id,
        nav_mode="hybrid",
        layout=layout,
        rule_mode=rule_mode,
    )
    initial_goal_distance = max(float(info.get("distance_to_goal", 1.0)), 1e-6)
    nav_path_length = float(info.get("nav_path_length", 0.0))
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
    last_info = info
    while not done and steps < MAX_EVAL_STEPS + 50:
        if fallback_active > 0:
            action = -1
            fallback_active -= 1
            fallback_steps += 1
        else:
            action = policy_greedy_action(policy, obs)
        obs, reward, terminated, truncated, last_info = client.step(action)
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
    total_actions = max(1, sum(actions.values()))
    entropy = 0.0
    for value in actions.values():
        prob = value / total_actions
        if prob > 0:
            entropy -= prob * float(np.log(prob))
    row = episode_metrics(
        success,
        total_reward,
        steps,
        initial_goal_distance,
        {
            "distance": final_goal_distance,
            "path_length": actual_path_length,
            "truncated": bool(not success and done),
        },
        blocked_steps,
        collision_steps,
        actions.get(0, 0),
        stationary_steps,
        actions,
    )
    row["progress"] = progress
    row["efficiency"] = efficiency if success else None
    row["fallback_steps"] = fallback_steps
    row["fallback_used"] = fallback_steps > 0
    row["action_entropy"] = entropy
    row["map_id"] = map_id
    row["level"] = level
    return row


def summarize_validation(rows: list[dict]) -> dict:
    base = summarize_episodes(rows)
    count = max(1, len(rows))
    total_steps = max(1, sum(row["steps"] for row in rows))
    base["fallback_step_rate"] = round(
        sum(row["fallback_steps"] for row in rows) / total_steps, 4
    )
    base["fallback_episode_rate"] = round(
        sum(1 for row in rows if row["fallback_used"]) / count, 4
    )
    base["mean_action_entropy"] = round(
        sum(row["action_entropy"] for row in rows) / count, 4
    )
    return base


def evaluate_validation(
    client,
    policy: PolicyValue | None,
    tasks: list[tuple[str, str]],
    seeds: list[int],
    use_policy: bool = True,
    nav_mode: str = "hybrid",
    layout: str = "legacy",
    rule_mode: str = "legacy",
) -> dict:
    rows: list[dict] = []
    by_task: dict[str, list[dict]] = {}
    for level, map_id in tasks:
        for seed in seeds:
            if use_policy and policy is not None:
                row = eval_episode(
                    client,
                    policy,
                    level,
                    map_id,
                    seed,
                    layout=layout,
                    rule_mode=rule_mode,
                )
            else:
                # Rule baseline on the same hybrid env tasks.
                obs, info = client.reset(
                    seed=seed,
                    mode="fast",
                    level=level,
                    map_id=map_id,
                    nav_mode=nav_mode,
                    layout=layout,
                    rule_mode=rule_mode,
                )
                initial_distance = max(float(info.get("distance_to_goal", 1.0)), 1e-6)
                nav_length = float(info.get("nav_path_length", 0.0))
                steps = 0
                done = False
                success = False
                total_reward = 0.0
                blocked = 0
                collisions = 0
                stationary = 0
                actions: Counter = Counter()
                last_info = info
                while not done and steps < MAX_EVAL_STEPS + 50:
                    obs, reward, terminated, truncated, last_info = client.step(-1)
                    total_reward += float(reward)
                    steps += 1
                    done = terminated or truncated
                    success = bool(terminated)
                    used = int(last_info.get("action", -1))
                    actions[used] += 1
                    if last_info.get("blocked"):
                        blocked += 1
                    if last_info.get("collision"):
                        collisions += 1
                    if float(last_info.get("horizontal_move", 0.0)) < 0.02:
                        stationary += 1
                final_distance = float(
                    last_info.get("distance_to_goal", initial_distance)
                )
                actual_length = max(float(last_info.get("path_length", 0.0)), 1e-6)
                row = episode_metrics(
                    success,
                    total_reward,
                    steps,
                    initial_distance,
                    {
                        "distance": final_distance,
                        "path_length": actual_length,
                        "truncated": bool(not success and done),
                    },
                    blocked,
                    collisions,
                    actions.get(0, 0),
                    stationary,
                    actions,
                )
                row["progress"] = (initial_distance - final_distance) / initial_distance
                row["efficiency"] = (
                    min(1.0, nav_length / actual_length) if success else None
                )
                row["fallback_steps"] = 0
                row["fallback_used"] = False
                row["action_entropy"] = 0.0
                row["map_id"] = map_id
                row["level"] = level
            rows.append(row)
            key = f"{map_id}:{level}"
            by_task.setdefault(key, []).append(row)
    return {
        "aggregate": summarize_validation(rows),
        "by_task": {key: summarize_validation(value) for key, value in by_task.items()},
        "episodes": len(rows),
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--hidden", default="96,96")
    parser.add_argument("--layout", default="legacy")
    parser.add_argument("--rule-mode", default="legacy")
    parser.add_argument("--envs", type=int, default=4)
    parser.add_argument("--steps", type=int, default=100000)
    parser.add_argument("--train-tasks", default=DEFAULT_TRAIN_TASKS)
    parser.add_argument("--val-tasks", default=DEFAULT_VAL_TASKS)
    parser.add_argument("--val-seeds-per-task", type=int, default=10)
    parser.add_argument("--init-mode", choices=["bc", "scratch"], default="bc")
    parser.add_argument("--warmstart-steps", type=int, default=3000)
    parser.add_argument("--warmstart-epochs", type=int, default=20)
    parser.add_argument("--norm-steps", type=int, default=2400)
    parser.add_argument("--rollout-steps", type=int, default=2048)
    parser.add_argument("--epochs", type=int, default=4)
    parser.add_argument("--minibatch", type=int, default=128)
    parser.add_argument("--lr", type=float, default=3e-4)
    parser.add_argument("--gamma", type=float, default=0.99)
    parser.add_argument("--gae-lambda", type=float, default=0.95)
    parser.add_argument("--clip", type=float, default=0.2)
    parser.add_argument(
        "--reward-scale",
        type=float,
        default=0.01,
        help="scale rewards/returns for value learning (PPO advantages are normalized)",
    )
    parser.add_argument("--entropy-coef", type=float, default=0.01)
    parser.add_argument("--checkpoints", default="10000,50000,100000")
    parser.add_argument("--seed", type=int, default=101)
    parser.add_argument("--run-index", type=int, default=0)
    parser.add_argument("--tag", default="small_bc_s0")
    parser.add_argument("--out-dir", type=Path, required=True)
    args = parser.parse_args()

    torch.set_num_threads(1)
    torch.manual_seed(args.seed)
    hidden = [int(item.strip()) for item in args.hidden.split(",") if item.strip()]
    if not hidden or any(width <= 0 for width in hidden) or len(hidden) > 3:
        parser.error("--hidden must be 1-3 positive widths")
    train_tasks = parse_tasks(args.train_tasks)
    val_tasks = parse_tasks(args.val_tasks)
    val_seeds = [VAL_SEED_START + index for index in range(args.val_seeds_per_task)]
    checkpoint_steps = sorted(
        int(item.strip()) for item in args.checkpoints.split(",") if item.strip()
    )
    if args.rollout_steps % args.envs != 0:
        parser.error("--rollout-steps must be divisible by --envs")
    rollout_per_env = args.rollout_steps // args.envs
    train_seed_base = 1000 + args.run_index * 200000
    demo_seed_base = 700000 + args.run_index * 20000
    calibration_seed_base = 900000 + args.run_index * 20000

    out_dir = args.out_dir.resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    summary: dict = {
        "kind": "r62f_real_map_rl",
        "tag": args.tag,
        "seed": args.seed,
        "run_index": args.run_index,
        "init_mode": args.init_mode,
        "env_count": args.envs,
        "steps_requested": args.steps,
        "feature_dim": TRAINING_FEATURE_DIM,
        "hidden": hidden,
        "model": {
            "hidden": hidden,
            "input_dim": TRAINING_FEATURE_DIM,
            "output_dim": ACTION_COUNT,
            "policy_params": mlp_parameter_count(
                TRAINING_FEATURE_DIM, hidden, ACTION_COUNT
            ),
            "value_params": mlp_parameter_count(TRAINING_FEATURE_DIM, hidden, 1),
        },
        "train_tasks": [{"level": lv, "map_id": mid} for lv, mid in train_tasks],
        "val_tasks": [{"level": lv, "map_id": mid} for lv, mid in val_tasks],
        "layout": args.layout,
        "rule_mode": args.rule_mode,
        "val_seeds": val_seeds,
        "seeds": {
            "train_seed_base": train_seed_base,
            "demo_seed_base": demo_seed_base,
            "calibration_seed_base": calibration_seed_base,
        },
        "hyperparameters": {
            "rollout_steps": args.rollout_steps,
            "rollout_per_env": rollout_per_env,
            "epochs": args.epochs,
            "minibatch": args.minibatch,
            "lr": args.lr,
            "gamma": args.gamma,
            "gae_lambda": args.gae_lambda,
            "clip": args.clip,
            "reward_scale": args.reward_scale,
            "entropy_coef": args.entropy_coef,
            "policy_hidden": hidden,
            "truncation_bootstrap": True,
            "train_action_selection": "stochastic",
            "eval_action_selection_default": "greedy",
            "eval_nav_mode": "hybrid_with_rule_fallback",
            "fallback_blocked_streak": 2,
            "fallback_stagnant_steps": 8,
            "fallback_duration": 6,
        },
        "checkpoints_requested": checkpoint_steps,
    }
    log_files: list = []
    processes: list[subprocess.Popen] = []
    clients: list = []
    vec_env: RealVecEnv | None = None
    lock = HeavyRunLock(
        task=f"r62f-rl-{args.tag}",
        project=str(ROOT),
        need_gb=1.5 + 0.5 * args.envs,
        timeout_s=1800,
    )
    if not lock.acquire():
        return 2
    log_path = out_dir / f"run_{args.tag}.log"
    run_log = log_path.open("w", encoding="utf-8")

    def log_json(payload: dict) -> None:
        run_log.write(json.dumps(payload, ensure_ascii=False) + "\n")
        run_log.flush()

    try:
        processes = launch_servers(args.envs, out_dir, args.tag, log_files)
        clients = connect_servers(processes)
        vec_env = RealVecEnv(clients)
        print("[r62f]", args.tag, "servers ready", args.envs, flush=True)
        # Rule validation baseline on held-out validation regions.
        baseline_rule = evaluate_validation(
            clients[0],
            None,
            val_tasks,
            val_seeds,
            use_policy=False,
            nav_mode="rule",
            layout=args.layout,
            rule_mode=args.rule_mode,
        )
        summary["baselines_validation"] = {"rule": baseline_rule}
        print(
            "[r62f]",
            args.tag,
            "validation rule baseline",
            json.dumps(baseline_rule["aggregate"], ensure_ascii=False),
            flush=True,
        )
        log_json({"baselines_validation": summary["baselines_validation"]})
        calibration = calibrate_normalization(
            clients[0],
            train_tasks,
            calibration_seed_base,
            args.norm_steps,
            layout=args.layout,
        )
        summary["normalization"] = {
            key: value
            for key, value in calibration.items()
            if not key.endswith("_array")
        }
        policy = PolicyValue(
            TRAINING_FEATURE_DIM,
            ACTION_COUNT,
            hidden,
            calibration["mean_array"],
            calibration["std_array"],
        )
        print(
            "[r62f]",
            args.tag,
            "normalization fitted steps=",
            calibration["calibration_steps"],
            flush=True,
        )
        if args.init_mode == "bc" and args.warmstart_steps > 0:
            summary["warmstart"] = bc_warmstart(
                clients[0],
                policy,
                train_tasks,
                args.warmstart_steps,
                demo_seed_base,
                args.warmstart_epochs,
                layout=args.layout,
                rule_mode=args.rule_mode,
            )
            print(
                "[r62f]",
                args.tag,
                "warmstart",
                json.dumps(summary["warmstart"], ensure_ascii=False),
                flush=True,
            )
            log_json({"warmstart": summary["warmstart"]})
            summary["baselines_validation"]["bc_env_warmstart"] = evaluate_validation(
                clients[0],
                policy,
                val_tasks,
                val_seeds,
                layout=args.layout,
                rule_mode=args.rule_mode,
            )
            print(
                "[r62f]",
                args.tag,
                "bc warmstart validation",
                json.dumps(
                    summary["baselines_validation"]["bc_env_warmstart"]["aggregate"],
                    ensure_ascii=False,
                ),
                flush=True,
            )
            log_json(
                {
                    "bc_env_warmstart_validation": summary["baselines_validation"][
                        "bc_env_warmstart"
                    ]
                }
            )
        optimizer = torch.optim.Adam(
            list(policy.policy.parameters()) + list(policy.value_net.parameters()),
            lr=args.lr,
        )
        policy.train()
        env_count = args.envs
        episode_counts = [0] * env_count
        episode_tasks: list[tuple[str, str]] = [("", "")] * env_count
        episode_seeds = [0] * env_count
        env_returns = [0.0] * env_count
        env_steps = [0] * env_count
        env_blocked = [0] * env_count
        env_collisions = [0] * env_count
        env_stay = [0] * env_count
        env_stationary = [0] * env_count
        env_actions: list[Counter] = [Counter() for _ in range(env_count)]
        env_initial_distance = [1.0] * env_count
        total_steps = 0
        train_episode = 0
        train_successes = 0
        train_recent: deque[dict] = deque(maxlen=100)
        train_returns: list[float] = []
        train_blocked_total = 0
        train_collision_total = 0
        train_stay_total = 0
        train_steps_total = 0
        curve: list[dict] = []
        checkpoints: dict[str, dict] = {}
        updates = 0
        reset_time_total = 0.0
        next_checkpoint_index = 0
        timing = {
            "policy_select_s": 0.0,
            "env_step_s": 0.0,
            "update_s": 0.0,
            "checkpoint_eval_s": 0.0,
            "reset_s": 0.0,
        }
        global_episode_index = 0

        def next_task() -> tuple[str, str]:
            nonlocal global_episode_index
            task = train_tasks[global_episode_index % len(train_tasks)]
            global_episode_index += 1
            return task

        def reset_env(index: int) -> tuple[np.ndarray, dict]:
            nonlocal reset_time_total
            level, map_id = next_task()
            episode_counts[index] += 1
            seed = train_seed_base + index * 30000 + episode_counts[index]
            began = time.time()
            obs, info = clients[index].reset(
                seed=seed,
                mode="fast",
                level=level,
                map_id=map_id,
                nav_mode="hybrid",
                layout=args.layout,
                rule_mode=args.rule_mode,
            )
            elapsed = time.time() - began
            reset_time_total += elapsed
            timing["reset_s"] += elapsed
            episode_tasks[index] = (level, map_id)
            episode_seeds[index] = seed
            env_returns[index] = 0.0
            env_steps[index] = 0
            env_blocked[index] = 0
            env_collisions[index] = 0
            env_stay[index] = 0
            env_stationary[index] = 0
            env_actions[index] = Counter()
            env_initial_distance[index] = float(info.get("distance_to_goal", 1.0))
            return obs, info

        obs_list = []
        for index in range(env_count):
            obs, _info = reset_env(index)
            obs_list.append(obs)
        obs = np.stack(obs_list, axis=0)
        started = time.time()
        last_print = started
        while total_steps < args.steps:
            steps_this_rollout = min(rollout_per_env, args.steps - total_steps)
            if steps_this_rollout <= 0:
                break
            buf_rewards = np.zeros((steps_this_rollout, env_count), dtype=np.float32)
            buf_values = np.zeros((steps_this_rollout, env_count), dtype=np.float32)
            buf_logprobs = np.zeros((steps_this_rollout, env_count), dtype=np.float32)
            buf_actions = np.zeros((steps_this_rollout, env_count), dtype=np.int64)
            buf_terminated = np.zeros((steps_this_rollout, env_count), dtype=np.float32)
            buf_truncated = np.zeros((steps_this_rollout, env_count), dtype=np.float32)
            buf_boot = np.zeros((steps_this_rollout, env_count), dtype=np.float32)
            buf_obs = np.zeros(
                (steps_this_rollout, env_count, TRAINING_FEATURE_DIM), dtype=np.float32
            )
            for step_index in range(steps_this_rollout):
                select_began = time.time()
                with torch.no_grad():
                    logits, value = policy(torch.from_numpy(obs).float())
                    dist = torch.distributions.Categorical(logits=logits)
                    sampled = dist.sample()
                    logprobs = dist.log_prob(sampled)
                actions = [int(action.item()) for action in sampled]
                timing["policy_select_s"] += time.time() - select_began
                step_began = time.time()
                results = vec_env.step_all(actions)
                timing["env_step_s"] += time.time() - step_began
                next_obs_list = []
                truncated_indices: list[int] = []
                truncated_obs: list[np.ndarray] = []
                for index, result in enumerate(results):
                    next_obs, reward, terminated, truncated, info = result
                    total_steps += 1
                    buf_obs[step_index, index] = obs[index]
                    buf_actions[step_index, index] = actions[index]
                    # Value targets use scaled rewards so huge cumulative
                    # waypoint bonuses cannot dominate the combined grad clip.
                    buf_rewards[step_index, index] = float(reward) * args.reward_scale
                    buf_values[step_index, index] = float(value[index].item())
                    buf_logprobs[step_index, index] = float(logprobs[index].item())
                    buf_terminated[step_index, index] = 1.0 if terminated else 0.0
                    buf_truncated[step_index, index] = 1.0 if truncated else 0.0
                    env_returns[index] += float(reward)
                    env_steps[index] += 1
                    train_steps_total += 1
                    if info.get("blocked"):
                        env_blocked[index] += 1
                        train_blocked_total += 1
                    if info.get("collision"):
                        env_collisions[index] += 1
                        train_collision_total += 1
                    used = int(info.get("action", actions[index]))
                    if used == 0:
                        env_stay[index] += 1
                        train_stay_total += 1
                    if float(info.get("horizontal_move", 0.0)) < 0.02:
                        env_stationary[index] += 1
                    env_actions[index][used] += 1
                    done = terminated or truncated
                    if truncated and not terminated:
                        truncated_indices.append(index)
                        truncated_obs.append(next_obs)
                    if done:
                        level, map_id = episode_tasks[index]
                        episode = {
                            "seed": episode_seeds[index],
                            "level": level,
                            "map_id": map_id,
                            "return": env_returns[index],
                            "steps": env_steps[index],
                            "success": bool(info.get("success", False)),
                            "blocked_steps": env_blocked[index],
                        }
                        train_recent.append(episode)
                        train_returns.append(episode["return"])
                        train_successes += 1 if episode["success"] else 0
                        train_episode += 1
                        level, map_id = next_task()
                        episode_counts[index] += 1
                        seed = train_seed_base + index * 30000 + episode_counts[index]
                        reset_began = time.time()
                        new_obs, new_info = clients[index].reset(
                            seed=seed,
                            mode="fast",
                            level=level,
                            map_id=map_id,
                            nav_mode="hybrid",
                            layout=args.layout,
                            rule_mode=args.rule_mode,
                        )
                        elapsed = time.time() - reset_began
                        reset_time_total += elapsed
                        timing["reset_s"] += elapsed
                        episode_tasks[index] = (level, map_id)
                        episode_seeds[index] = seed
                        env_returns[index] = 0.0
                        env_steps[index] = 0
                        env_blocked[index] = 0
                        env_collisions[index] = 0
                        env_stay[index] = 0
                        env_stationary[index] = 0
                        env_actions[index] = Counter()
                        env_initial_distance[index] = float(
                            new_info.get("distance_to_goal", 1.0)
                        )
                        next_obs_list.append(new_obs)
                    else:
                        next_obs_list.append(next_obs)
                if truncated_indices:
                    with torch.no_grad():
                        trunc_values = policy.values(
                            torch.from_numpy(
                                np.asarray(truncated_obs, dtype=np.float32)
                            ).float()
                        )
                        for local_index, env_index in enumerate(truncated_indices):
                            buf_boot[step_index, env_index] = float(
                                trunc_values[local_index].item()
                            )
                obs = np.stack(next_obs_list, axis=0)
            update_began = time.time()
            with torch.no_grad():
                last_values = (
                    policy.values(torch.from_numpy(obs).float())
                    .detach()
                    .cpu()
                    .numpy()
                    .astype(np.float32)
                )
            advantages, returns = compute_gae(
                buf_rewards,
                buf_values,
                buf_terminated,
                buf_truncated,
                buf_boot,
                last_values,
                args.gamma,
                args.gae_lambda,
            )
            flat_obs = buf_obs.reshape(-1, TRAINING_FEATURE_DIM)
            flat_actions = buf_actions.reshape(-1)
            flat_old_logprobs = buf_logprobs.reshape(-1)
            flat_advantages = advantages.reshape(-1)
            flat_returns = returns.reshape(-1)
            obs_t = torch.from_numpy(flat_obs)
            actions_t = torch.from_numpy(flat_actions)
            old_logprobs_t = torch.from_numpy(flat_old_logprobs)
            advantages_t = torch.from_numpy(flat_advantages)
            advantages_t = (advantages_t - advantages_t.mean()) / (
                advantages_t.std() + 1e-8
            )
            returns_t = torch.from_numpy(flat_returns)
            total_size = len(flat_obs)
            policy_losses = []
            value_losses = []
            entropies = []
            kls = []
            clip_fractions = []
            for _epoch in range(args.epochs):
                permutation = torch.randperm(total_size)
                for start in range(0, total_size, args.minibatch):
                    batch = permutation[start : start + args.minibatch]
                    logits, _values = policy(obs_t[batch])
                    dist = torch.distributions.Categorical(logits=logits)
                    new_logprobs = dist.log_prob(actions_t[batch])
                    entropy = dist.entropy().mean()
                    ratios = torch.exp(new_logprobs - old_logprobs_t[batch])
                    surr1 = ratios * advantages_t[batch]
                    surr2 = (
                        torch.clamp(ratios, 1.0 - args.clip, 1.0 + args.clip)
                        * advantages_t[batch]
                    )
                    policy_loss = -torch.min(surr1, surr2).mean()
                    value_pred = policy.values(obs_t[batch])
                    value_loss = 0.5 * (value_pred - returns_t[batch]).pow(2).mean()
                    loss = policy_loss + 0.5 * value_loss - args.entropy_coef * entropy
                    optimizer.zero_grad(set_to_none=True)
                    loss.backward()
                    torch.nn.utils.clip_grad_norm_(
                        list(policy.policy.parameters()), 0.5
                    )
                    torch.nn.utils.clip_grad_norm_(
                        list(policy.value_net.parameters()), 0.5
                    )
                    optimizer.step()
                    with torch.no_grad():
                        approx_kl = float(
                            (old_logprobs_t[batch] - new_logprobs).mean().item()
                        )
                        clip_fraction = float(
                            ((ratios - 1.0).abs() > args.clip).float().mean().item()
                        )
                    policy_losses.append(float(policy_loss.item()))
                    value_losses.append(float(value_loss.item()))
                    entropies.append(float(entropy.item()))
                    kls.append(approx_kl)
                    clip_fractions.append(clip_fraction)
            timing["update_s"] += time.time() - update_began
            updates += 1
            now = time.time()
            recent20 = list(train_recent)[-20:]
            recent_actions: Counter = Counter()
            for counter in env_actions:
                recent_actions.update(counter)
            total_recent_actions = max(1, sum(recent_actions.values()))
            row = {
                "env_steps": total_steps,
                "wall_s": round(now - started, 2),
                "steps_per_s": round(total_steps / max(now - started, 1e-6), 1),
                "policy_loss": round(float(np.mean(policy_losses)), 4),
                "value_loss": round(float(np.mean(value_losses)), 4),
                "entropy": round(float(np.mean(entropies)), 4),
                "approx_kl": round(float(np.mean(kls)), 5),
                "clip_fraction": round(float(np.mean(clip_fractions)), 4),
                "train_episodes": train_episode,
                "train_success_rate_cumulative": round(
                    train_successes / max(train_episode, 1), 4
                ),
                "recent_episodes": len(recent20),
                "recent_success_rate": round(
                    sum(1 for item in recent20 if item["success"])
                    / max(len(recent20), 1),
                    4,
                ),
                "recent_mean_return": round(
                    float(np.mean([item["return"] for item in recent20]))
                    if recent20
                    else 0.0,
                    3,
                ),
                "recent_mean_steps": round(
                    float(np.mean([item["steps"] for item in recent20]))
                    if recent20
                    else 0.0,
                    2,
                ),
                "recent_mean_blocked_steps": round(
                    float(np.mean([item["blocked_steps"] for item in recent20]))
                    if recent20
                    else 0.0,
                    2,
                ),
                "current_train_action_entropy": round(
                    float(
                        -sum(
                            (value / total_recent_actions)
                            * float(np.log(value / total_recent_actions))
                            for value in recent_actions.values()
                            if value > 0
                        )
                    ),
                    4,
                ),
            }
            curve.append(row)
            if now - last_print >= 15.0 or total_steps >= args.steps:
                print("[r62f]", args.tag, row, flush=True)
                log_json({"update": row})
                last_print = now
            while (
                next_checkpoint_index < len(checkpoint_steps)
                and total_steps >= checkpoint_steps[next_checkpoint_index]
            ):
                threshold = checkpoint_steps[next_checkpoint_index]
                next_checkpoint_index += 1
                policy.eval()
                eval_began = time.time()
                validation = evaluate_validation(
                    clients[0],
                    policy,
                    val_tasks,
                    val_seeds,
                    layout=args.layout,
                    rule_mode=args.rule_mode,
                )
                timing["checkpoint_eval_s"] += time.time() - eval_began
                checkpoint_row = {
                    "threshold": threshold,
                    "env_steps": total_steps,
                    "wall_s": round(time.time() - started, 2),
                    "validation_hybrid_greedy": validation,
                    "train_recent": row,
                }
                checkpoints[str(threshold)] = checkpoint_row
                print(
                    "[r62f]",
                    args.tag,
                    "checkpoint",
                    threshold,
                    "at",
                    total_steps,
                    "validation",
                    json.dumps(validation["aggregate"], ensure_ascii=False),
                    flush=True,
                )
                log_json({"checkpoint": {str(threshold): checkpoint_row}})
                policy.train()
            if total_steps >= args.steps:
                break
        training_wall = time.time() - started
        summary["training"] = {
            "env_steps": total_steps,
            "wall_seconds": round(training_wall, 3),
            "env_steps_per_real_second": round(
                total_steps / max(training_wall, 1e-6), 1
            ),
            "episodes": train_episode,
            "train_success_rate": round(train_successes / max(train_episode, 1), 4),
            "mean_train_return": round(float(np.mean(train_returns)), 4)
            if train_returns
            else 0.0,
            "train_blocked_step_rate": round(
                train_blocked_total / max(1, train_steps_total), 4
            ),
            "train_collision_step_rate": round(
                train_collision_total / max(1, train_steps_total), 4
            ),
            "train_stay_action_rate": round(
                train_stay_total / max(1, train_steps_total), 4
            ),
            "reset_wall_seconds": round(reset_time_total, 3),
            "reset_wall_fraction": round(
                reset_time_total / max(training_wall, 1e-6), 4
            ),
            "timing": {key: round(value, 3) for key, value in timing.items()},
            "updates": updates,
            "curve": curve,
        }
        summary["checkpoints"] = checkpoints
        policy.eval()
        summary["final_validation_hybrid_greedy"] = evaluate_validation(
            clients[0],
            policy,
            val_tasks,
            val_seeds,
            layout=args.layout,
            rule_mode=args.rule_mode,
        )
        weights_path = out_dir / f"policy_{args.tag}.json"
        save_policy_json(
            policy,
            weights_path,
            {
                "name": f"r62f_real_map_{args.tag}",
                "init_mode": args.init_mode,
                "hidden": hidden,
                "env_steps": total_steps,
                "seed": args.seed,
                "train_tasks": summary["train_tasks"],
                "val_tasks": summary["val_tasks"],
                "layout": args.layout,
                "rule_mode": args.rule_mode,
                "feature_spec": "move_training_v2_obstacle_probes",
                "val_success_rate": summary["final_validation_hybrid_greedy"][
                    "aggregate"
                ]["success_rate"],
            },
        )
        summary["policy_weights"] = {
            "path": str(weights_path),
            "bytes": weights_path.stat().st_size,
        }
        print(
            "[r62f]",
            args.tag,
            "final validation",
            json.dumps(
                summary["final_validation_hybrid_greedy"]["aggregate"],
                ensure_ascii=False,
            ),
            flush=True,
        )
    except Exception as exc:
        summary["error"] = f"{type(exc).__name__}: {exc}"
        print("[r62f] ERROR", summary["error"], flush=True)
        raise
    finally:
        if vec_env is not None:
            try:
                vec_env.close()
            except Exception:
                pass
        elif clients:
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
                except Exception:
                    pass
        for log_file in log_files:
            try:
                log_file.close()
            except Exception:
                pass
        try:
            run_log.close()
        except Exception:
            pass
        lock.release()
        summary_path = out_dir / f"summary_{args.tag}.json"
        summary_path.write_text(
            json.dumps(summary, ensure_ascii=False, indent=2), encoding="utf-8"
        )
        print("[r62f] summary", summary_path, flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
