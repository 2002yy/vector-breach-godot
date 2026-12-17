"""R62-G P2 hierarchical behavior-selection experiment (PPO / BC+PPO).

The environment is the limited non-full-match BehaviorSelectionEnv: a real
TacticalBotBrain executes the existing navigation/combat/task systems while a
small policy selects among the existing legal BotDecision action candidates.
TeamBrain supplies the fragment plan; TaskExecutor/navigation/combat are not
replaced. This script only trains the selector; no product AI defaults change.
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
import torch
import torch.nn as nn

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "authoring"))
sys.path.insert(0, str(ROOT / "tools" / "ai"))

from behavior_env_client import (  # noqa: E402
    ACTION_NAMES,
    FEATURE_DIM,
    connect_with_retry,
)
from behavior_rl import (  # noqa: E402
    ACTION_COUNT,
    legal_action_indices,
    summarize_behavior_episodes,
    validate_observation,
)
from heavy_run_lock import HeavyRunLock  # noqa: E402
from rl_metrics import compute_gae, mlp_parameter_count  # noqa: E402

GODOT_EXE = r"D:\Godot\4.7.1\Godot_v4.7.1-stable_win64_console.exe"
VAL_SEED_START = 50000
TEST_SEED_START = 60000


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


class BehaviorPolicy(nn.Module):
    def __init__(self, hidden: list[int]) -> None:
        super().__init__()
        layers: list[nn.Module] = []
        previous = FEATURE_DIM
        for width in hidden:
            layers.append(nn.Linear(previous, width))
            layers.append(nn.ReLU())
            previous = width
        layers.append(nn.Linear(previous, ACTION_COUNT))
        self.policy = nn.Sequential(*layers)
        value_layers: list[nn.Module] = []
        previous = FEATURE_DIM
        for width in hidden:
            value_layers.append(nn.Linear(previous, width))
            value_layers.append(nn.ReLU())
            previous = width
        value_layers.append(nn.Linear(previous, 1))
        self.value_net = nn.Sequential(*value_layers)

    def logits(self, features: torch.Tensor) -> torch.Tensor:
        return self.policy(features)

    def values(self, features: torch.Tensor) -> torch.Tensor:
        return self.value_net(features).squeeze(-1)


def masked_logits_torch(logits: torch.Tensor, allowed: torch.Tensor) -> torch.Tensor:
    return torch.where(allowed, logits, torch.full_like(logits, -1e9))


def policy_select(
    policy: BehaviorPolicy,
    obs: dict,
    greedy: bool = False,
    generator: torch.Generator | None = None,
) -> tuple[int, float, float, list[float]]:
    validate_observation(obs)
    features = torch.from_numpy(np.asarray(obs["features"], dtype=np.float32)).float()[
        None, :
    ]
    allowed = torch.from_numpy(np.asarray(obs["allowed"], dtype=bool))[None, :]
    with torch.no_grad():
        logits = masked_logits_torch(policy.logits(features), allowed)
        value = float(policy.values(features).item())
        dist = torch.distributions.Categorical(logits=logits)
        if greedy:
            action = int(torch.argmax(logits, dim=-1).item())
        else:
            action = int(dist.sample().item())
        logprob = float(dist.log_prob(torch.tensor([action])).item())
    return action, logprob, value, logits[0].tolist()


def run_episode(
    client,
    mode: str,
    seed: int,
    policy: BehaviorPolicy | None = None,
    greedy: bool = True,
    rng: np.random.Generator | None = None,
) -> dict:
    obs, reset_info = client.reset(seed)
    validate_observation(obs)
    steps = 0
    total_reward = 0.0
    done = False
    actions: Counter = Counter()
    executed_actions: Counter = Counter()
    override_applied = 0
    override_rejected = 0
    illegal_actions = 0
    decision_switches = 0
    last_info = reset_info
    while not done and steps < 25:
        if mode == "rule":
            action = -1
        elif mode == "random":
            legal = legal_action_indices(obs["allowed"])
            assert rng is not None
            action = int(legal[int(rng.integers(0, len(legal)))])
        else:
            assert policy is not None
            action, _logprob, _value, _logits = policy_select(
                policy, obs, greedy=greedy
            )
        obs, reward, terminated, truncated, info = client.step(action)
        total_reward += float(reward)
        steps += 1
        done = bool(terminated or truncated)
        actions[str(info.get("action_name", "rule"))] += 1
        executed_actions[str(info.get("executed_action", ""))] += 1
        override_applied += 1 if bool(info.get("override_applied", False)) else 0
        override_rejected += 1 if bool(info.get("override_rejected", False)) else 0
        illegal_actions += 1 if bool(info.get("illegal_action", False)) else 0
        decision_switches = int(info.get("decision_switches", decision_switches))
        last_info = info
    initial_distance = max(float(reset_info.get("objective_start_distance", 1.0)), 1e-6)
    final_distance = float(last_info.get("objective_distance", initial_distance))
    return {
        "seed": seed,
        "mode": mode,
        "success": bool(last_info.get("objective_reached", False)),
        "steps": steps,
        "return": round(total_reward, 4),
        "progress": round((initial_distance - final_distance) / initial_distance, 4),
        "final_objective_distance": round(final_distance, 3),
        "bot_health": round(float(last_info.get("bot_health", 0.0)), 2),
        "enemy_health": round(float(last_info.get("enemy_health", 0.0)), 2),
        "enemy_killed": bool(last_info.get("enemy_killed", False)),
        "bot_dead": bool(last_info.get("bot_dead", False)),
        "illegal_actions": illegal_actions,
        "override_applied_steps": override_applied,
        "override_rejected_steps": override_rejected,
        "decision_switches": decision_switches,
        "actions": dict(actions),
        "executed_actions": dict(executed_actions),
        "plan_site": str(reset_info.get("plan_site", "")),
        "plan_role": str(reset_info.get("plan_role", "")),
        "enemy_visible_scenario": bool(reset_info.get("enemy_visible_scenario", False)),
        "report_seeded": bool(reset_info.get("report_seeded", False)),
        "initial_bot_health": float(reset_info.get("initial_bot_health", 100.0)),
    }


def evaluate_seed_set(
    client,
    seeds: list[int],
    mode: str,
    policy: BehaviorPolicy | None = None,
    greedy: bool = True,
    rng_seed: int = 12345,
) -> dict:
    rng = np.random.default_rng(rng_seed)
    rows = [
        run_episode(client, mode, seed, policy=policy, greedy=greedy, rng=rng)
        for seed in seeds
    ]
    report = summarize_behavior_episodes(rows)
    by_scenario: dict[str, dict] = {}
    flags = {
        "visible_enemy": [row for row in rows if row["enemy_visible_scenario"]],
        "hidden_enemy": [row for row in rows if not row["enemy_visible_scenario"]],
        "support_order": [row for row in rows if row["plan_role"] == "support_fight"],
        "plant_order": [row for row in rows if row["plan_role"] == "plant"],
        "low_health": [row for row in rows if row["initial_bot_health"] <= 55.0],
    }
    for name, subset in flags.items():
        if subset:
            by_scenario[name] = summarize_behavior_episodes(subset)
    report["by_scenario"] = by_scenario
    return report


def collect_bc_demos(
    client, steps: int, seed_base: int
) -> tuple[np.ndarray, np.ndarray, np.ndarray, dict]:
    obs_list: list[np.ndarray] = []
    allowed_list: list[np.ndarray] = []
    action_list: list[int] = []
    mismatches = 0
    episode = 0
    collected = 0
    while collected < steps:
        obs, _info = client.reset(seed_base + episode)
        done = False
        while not done and collected < steps:
            validate_observation(obs)
            allowed = np.asarray(obs["allowed"], dtype=bool)
            label = int(obs["rule_action_index"])
            if not bool(allowed[label]):
                mismatches += 1
                legal = legal_action_indices(allowed)
                label = int(legal[0])
            obs_list.append(np.asarray(obs["features"], dtype=np.float32))
            allowed_list.append(allowed)
            action_list.append(label)
            obs, _reward, terminated, truncated, _info = client.step(-1)
            done = bool(terminated or truncated)
            collected += 1
        episode += 1
    return (
        np.asarray(obs_list, dtype=np.float32),
        np.asarray(allowed_list, dtype=bool),
        np.asarray(action_list, dtype=np.int64),
        {"demo_steps": collected, "episodes": episode, "label_mismatches": mismatches},
    )


def bc_warmstart(
    policy: BehaviorPolicy,
    features: np.ndarray,
    allowed: np.ndarray,
    labels: np.ndarray,
    epochs: int,
) -> dict:
    obs_t = torch.from_numpy(features).float()
    allowed_t = torch.from_numpy(allowed).bool()
    labels_t = torch.from_numpy(labels).long()
    optimizer = torch.optim.Adam(policy.policy.parameters(), lr=1e-3)
    loss_fn = torch.nn.CrossEntropyLoss()
    policy.train()
    final_loss = 0.0
    for _epoch in range(epochs):
        permutation = torch.randperm(len(obs_t))
        losses = []
        for start in range(0, len(obs_t), 64):
            batch = permutation[start : start + 64]
            logits = masked_logits_torch(policy.logits(obs_t[batch]), allowed_t[batch])
            loss = loss_fn(logits, labels_t[batch])
            optimizer.zero_grad(set_to_none=True)
            loss.backward()
            optimizer.step()
            losses.append(float(loss.item()))
        final_loss = float(np.mean(losses))
    policy.eval()
    with torch.no_grad():
        logits = masked_logits_torch(policy.logits(obs_t), allowed_t)
        accuracy = float(
            (torch.argmax(logits, dim=-1) == labels_t).float().mean().item()
        )
        entropy = float(
            torch.distributions.Categorical(logits=logits).entropy().mean().item()
        )
    counts = Counter(int(item) for item in labels)
    return {
        "epochs": epochs,
        "final_train_ce_loss": round(final_loss, 4),
        "train_accuracy": round(accuracy, 4),
        "policy_entropy_on_demos": round(entropy, 4),
        "label_counts": {ACTION_NAMES[int(k)]: int(v) for k, v in counts.items()},
    }


def save_policy_json(policy: BehaviorPolicy, path: Path, metadata: dict) -> None:
    layers = []
    for module in policy.policy:
        if isinstance(module, nn.Linear):
            layers.append(
                {
                    "weight": np.round(
                        module.weight.detach().cpu().numpy().astype(np.float64), 8
                    ).tolist(),
                    "bias": np.round(
                        module.bias.detach().cpu().numpy().astype(np.float64), 8
                    ).tolist(),
                }
            )
    payload = {
        "input_dim": FEATURE_DIM,
        "output_dim": ACTION_COUNT,
        "action_names": ACTION_NAMES,
        "layers": layers,
        "metadata": metadata,
    }
    path.write_text(json.dumps(payload, ensure_ascii=False), encoding="utf-8")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--hidden", default="64,64")
    parser.add_argument("--init-mode", choices=["bc", "scratch"], default="bc")
    parser.add_argument("--warmstart-steps", type=int, default=512)
    parser.add_argument("--warmstart-epochs", type=int, default=12)
    parser.add_argument("--steps", type=int, default=4096)
    parser.add_argument("--rollout-steps", type=int, default=512)
    parser.add_argument("--epochs", type=int, default=4)
    parser.add_argument("--minibatch", type=int, default=64)
    parser.add_argument("--lr", type=float, default=3e-4)
    parser.add_argument("--gamma", type=float, default=0.99)
    parser.add_argument("--gae-lambda", type=float, default=0.95)
    parser.add_argument("--clip", type=float, default=0.2)
    parser.add_argument("--entropy-coef", type=float, default=0.01)
    parser.add_argument("--value-coef", type=float, default=0.5)
    parser.add_argument("--checkpoints", default="1024,2048,4096")
    parser.add_argument("--val-seeds", type=int, default=20)
    parser.add_argument("--test-seeds", type=int, default=40)
    parser.add_argument("--seed", type=int, default=101)
    parser.add_argument("--run-index", type=int, default=0)
    parser.add_argument("--tag", default="behavior_bc_s0")
    parser.add_argument("--out-dir", type=Path, required=True)
    args = parser.parse_args()

    torch.set_num_threads(1)
    torch.manual_seed(args.seed)
    hidden = [int(item.strip()) for item in args.hidden.split(",") if item.strip()]
    checkpoint_steps = sorted(
        int(item.strip()) for item in args.checkpoints.split(",") if item.strip()
    )
    val_seeds = [VAL_SEED_START + index for index in range(args.val_seeds)]
    test_seeds = [TEST_SEED_START + index for index in range(args.test_seeds)]
    train_seed_base = 1000 + args.run_index * 10000
    out_dir = args.out_dir.resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    port = free_port()
    log_file = (out_dir / f"server_{args.tag}.log").open("w", encoding="utf-8")
    lock = HeavyRunLock(
        task=f"r62g-behavior-{args.tag}",
        project=str(ROOT),
        need_gb=1.5,
        timeout_s=1800,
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
            "tools/authoring/behavior_env_server.gd",
            "--",
            "--port",
            str(port),
        ],
        cwd=str(ROOT),
        stdout=log_file,
        stderr=subprocess.STDOUT,
    )
    summary: dict = {
        "kind": "r62g_behavior_rl",
        "tag": args.tag,
        "seed": args.seed,
        "run_index": args.run_index,
        "feature_dim": FEATURE_DIM,
        "action_names": ACTION_NAMES,
        "hidden": hidden,
        "model": {
            "hidden": hidden,
            "input_dim": FEATURE_DIM,
            "output_dim": ACTION_COUNT,
            "policy_params": mlp_parameter_count(FEATURE_DIM, hidden, ACTION_COUNT),
            "value_params": mlp_parameter_count(FEATURE_DIM, hidden, 1),
        },
        "init_mode": args.init_mode,
        "steps_requested": args.steps,
        "hyperparameters": {
            "rollout_steps": args.rollout_steps,
            "epochs": args.epochs,
            "minibatch": args.minibatch,
            "lr": args.lr,
            "gamma": args.gamma,
            "gae_lambda": args.gae_lambda,
            "clip": args.clip,
            "entropy_coef": args.entropy_coef,
            "value_coef": args.value_coef,
            "train_action_selection": "masked_stochastic",
            "eval_action_selection_default": "masked_greedy",
            "team_brain_plan": True,
            "task_executor_reused": True,
            "navigation_and_combat_reused": True,
        },
    }
    try:
        client = connect_with_retry(port, timeout=60)
        print(f"[r62g-behavior] {args.tag} server ready", flush=True)
        baselines_val = {
            "rule": evaluate_seed_set(client, val_seeds, "rule"),
            "random": evaluate_seed_set(client, val_seeds, "random"),
        }
        baselines_test = {
            "rule": evaluate_seed_set(client, test_seeds, "rule"),
            "random": evaluate_seed_set(client, test_seeds, "random"),
        }
        summary["baselines_validation"] = baselines_val
        summary["baselines_test"] = baselines_test
        print(
            "[r62g-behavior] rule val",
            json.dumps(baselines_val["rule"]),
            flush=True,
        )
        policy = BehaviorPolicy(hidden)
        if args.init_mode == "bc":
            features, allowed, labels, demo_meta = collect_bc_demos(
                client, args.warmstart_steps, train_seed_base
            )
            summary["warmstart"] = {
                **demo_meta,
                **bc_warmstart(
                    policy, features, allowed, labels, args.warmstart_epochs
                ),
            }
            print(
                "[r62g-behavior] warmstart",
                json.dumps(summary["warmstart"]),
                flush=True,
            )
            summary["baselines_validation"]["policy_before_ppo"] = evaluate_seed_set(
                client, val_seeds, "policy", policy=policy, greedy=True
            )
        optimizer = torch.optim.Adam(
            list(policy.policy.parameters()) + list(policy.value_net.parameters()),
            lr=args.lr,
        )
        episode_counter = 0
        checkpoint_index = 0
        total_steps = 0
        checkpoints: dict[str, dict] = {}
        curve: list[dict] = []
        train_episodes: list[dict] = []
        policy.train()
        current_seed = train_seed_base + episode_counter
        obs, reset_info = client.reset(current_seed)
        current_reset_info = reset_info
        episode_started_steps = 0
        started = time.time()
        while total_steps < args.steps:
            rollout_steps = min(args.rollout_steps, args.steps - total_steps)
            obs_buf = np.zeros((rollout_steps, FEATURE_DIM), dtype=np.float32)
            allowed_buf = np.zeros((rollout_steps, ACTION_COUNT), dtype=bool)
            action_buf = np.zeros(rollout_steps, dtype=np.int64)
            logprob_buf = np.zeros(rollout_steps, dtype=np.float32)
            value_buf = np.zeros(rollout_steps, dtype=np.float32)
            reward_buf = np.zeros((rollout_steps, 1), dtype=np.float32)
            terminated_buf = np.zeros((rollout_steps, 1), dtype=np.float32)
            truncated_buf = np.zeros((rollout_steps, 1), dtype=np.float32)
            next_obs_buf = np.zeros((rollout_steps, FEATURE_DIM), dtype=np.float32)
            episode_reward = 0.0
            episode_actions: Counter = Counter()
            episode_executed: Counter = Counter()
            for step_index in range(rollout_steps):
                validate_observation(obs)
                action, logprob, value, _logits = policy_select(
                    policy, obs, greedy=False
                )
                obs_buf[step_index] = np.asarray(obs["features"], dtype=np.float32)
                allowed_buf[step_index] = np.asarray(obs["allowed"], dtype=bool)
                action_buf[step_index] = action
                logprob_buf[step_index] = logprob
                value_buf[step_index] = value
                next_obs, reward, terminated, truncated, info = client.step(action)
                episode_reward += float(reward)
                episode_actions[str(info.get("action_name", ""))] += 1
                episode_executed[str(info.get("executed_action", ""))] += 1
                reward_buf[step_index, 0] = float(reward)
                terminated_buf[step_index, 0] = 1.0 if terminated else 0.0
                truncated_buf[step_index, 0] = 1.0 if truncated else 0.0
                next_obs_buf[step_index] = np.asarray(
                    next_obs["features"], dtype=np.float32
                )
                total_steps += 1
                done = bool(terminated or truncated)
                if done:
                    steps_in_episode = total_steps - episode_started_steps
                    initial_distance = max(
                        float(current_reset_info.get("objective_start_distance", 1.0)),
                        1e-6,
                    )
                    final_distance = float(
                        info.get("objective_distance", initial_distance)
                    )
                    train_episodes.append(
                        {
                            "seed": current_seed,
                            "success": bool(info.get("objective_reached", False)),
                            "bot_dead": bool(info.get("bot_dead", False)),
                            "enemy_killed": bool(info.get("enemy_killed", False)),
                            "steps": steps_in_episode,
                            "return": round(episode_reward, 4),
                            "progress": round(
                                (initial_distance - final_distance) / initial_distance,
                                4,
                            ),
                            "final_objective_distance": round(final_distance, 3),
                            "bot_health": round(float(info.get("bot_health", 0.0)), 2),
                            "illegal_actions": 1
                            if bool(info.get("illegal_action", False))
                            else 0,
                            "override_rejected_steps": 1
                            if bool(info.get("override_rejected", False))
                            else 0,
                            "decision_switches": int(info.get("decision_switches", 0)),
                            "actions": dict(episode_actions),
                            "executed_actions": dict(episode_executed),
                            "plan_site": str(current_reset_info.get("plan_site", "")),
                            "plan_role": str(current_reset_info.get("plan_role", "")),
                            "enemy_visible_scenario": bool(
                                current_reset_info.get("enemy_visible_scenario", False)
                            ),
                            "report_seeded": bool(
                                current_reset_info.get("report_seeded", False)
                            ),
                            "initial_bot_health": float(
                                current_reset_info.get("initial_bot_health", 100.0)
                            ),
                        }
                    )
                    episode_counter += 1
                    current_seed = train_seed_base + episode_counter
                    obs, current_reset_info = client.reset(current_seed)
                    episode_reward = 0.0
                    episode_actions = Counter()
                    episode_executed = Counter()
                    episode_started_steps = total_steps
                else:
                    obs = next_obs
            # GAE with truncation bootstrap at the stored next observation.
            next_features = torch.from_numpy(next_obs_buf).float()
            with torch.no_grad():
                boot_values = policy.values(next_features).numpy()[:, None]
                last_features = torch.from_numpy(
                    np.asarray(obs["features"], dtype=np.float32)
                ).float()[None, :]
                last_values = policy.values(last_features).numpy().astype(np.float32)
            advantages, returns = compute_gae(
                reward_buf,
                value_buf[:, None],
                terminated_buf,
                truncated_buf,
                boot_values,
                last_values,
                args.gamma,
                args.gae_lambda,
            )
            adv_flat = advantages.reshape(-1).astype(np.float32)
            returns_flat = returns.reshape(-1).astype(np.float32)
            if adv_flat.size > 1:
                adv_flat = (adv_flat - adv_flat.mean()) / (adv_flat.std() + 1e-8)
            obs_t = torch.from_numpy(obs_buf).float()
            allowed_t = torch.from_numpy(allowed_buf).bool()
            actions_t = torch.from_numpy(action_buf).long()
            old_logprobs_t = torch.from_numpy(logprob_buf).float()
            returns_t = torch.from_numpy(returns_flat).float()
            advantages_t = torch.from_numpy(adv_flat).float()
            update_stats: dict[str, float] = {
                "policy_loss": 0.0,
                "value_loss": 0.0,
                "entropy": 0.0,
                "approx_kl": 0.0,
                "clip_fraction": 0.0,
            }
            batches = 0
            for _epoch in range(args.epochs):
                permutation = torch.randperm(rollout_steps)
                for start in range(0, rollout_steps, args.minibatch):
                    batch = permutation[start : start + args.minibatch]
                    logits = masked_logits_torch(
                        policy.logits(obs_t[batch]), allowed_t[batch]
                    )
                    dist = torch.distributions.Categorical(logits=logits)
                    new_logprobs = dist.log_prob(actions_t[batch])
                    entropy = dist.entropy().mean()
                    ratio = torch.exp(new_logprobs - old_logprobs_t[batch])
                    surr1 = ratio * advantages_t[batch]
                    surr2 = (
                        torch.clamp(ratio, 1.0 - args.clip, 1.0 + args.clip)
                        * advantages_t[batch]
                    )
                    policy_loss = -torch.min(surr1, surr2).mean()
                    values = policy.values(obs_t[batch])
                    value_loss = ((values - returns_t[batch]) ** 2).mean()
                    loss = (
                        policy_loss
                        + args.value_coef * value_loss
                        - args.entropy_coef * entropy
                    )
                    optimizer.zero_grad(set_to_none=True)
                    loss.backward()
                    nn.utils.clip_grad_norm_(
                        list(policy.policy.parameters())
                        + list(policy.value_net.parameters()),
                        0.5,
                    )
                    optimizer.step()
                    with torch.no_grad():
                        approx_kl = float(
                            (old_logprobs_t[batch] - new_logprobs).mean().item()
                        )
                        clip_fraction = float(
                            ((ratio - 1.0).abs() > args.clip).float().mean().item()
                        )
                    update_stats["policy_loss"] += float(policy_loss.item())
                    update_stats["value_loss"] += float(value_loss.item())
                    update_stats["entropy"] += float(entropy.item())
                    update_stats["approx_kl"] += approx_kl
                    update_stats["clip_fraction"] += clip_fraction
                    batches += 1
            for key in update_stats:
                update_stats[key] = round(update_stats[key] / max(1, batches), 5)
            recent = train_episodes[-20:]
            curve_row = {
                "env_steps": total_steps,
                "updates": len(curve) + 1,
                "recent_episodes": len(recent),
                "recent_success_rate": round(
                    sum(1 for row in recent if row["success"]) / max(1, len(recent)), 4
                ),
                "recent_mean_return": round(
                    sum(row["return"] for row in recent) / max(1, len(recent)), 4
                ),
                "recent_bot_death_rate": round(
                    sum(1 for row in recent if row["bot_dead"]) / max(1, len(recent)),
                    4,
                ),
                "recent_enemy_kill_rate": round(
                    sum(1 for row in recent if row["enemy_killed"])
                    / max(1, len(recent)),
                    4,
                ),
                **update_stats,
            }
            curve.append(curve_row)
            print(
                f"[r62g-behavior] {args.tag} steps={total_steps} "
                f"train_recent_success={curve_row['recent_success_rate']} "
                f"return={curve_row['recent_mean_return']}",
                flush=True,
            )
            if (
                checkpoint_index < len(checkpoint_steps)
                and total_steps >= checkpoint_steps[checkpoint_index]
            ):
                threshold = checkpoint_steps[checkpoint_index]
                checkpoint_index += 1
                policy.eval()
                validation = evaluate_seed_set(
                    client, val_seeds, "policy", policy=policy, greedy=True
                )
                checkpoints[str(threshold)] = {
                    "threshold": threshold,
                    "env_steps": total_steps,
                    "wall_s": round(time.time() - started, 2),
                    "validation_policy_greedy": validation,
                }
                print(
                    f"[r62g-behavior] {args.tag} checkpoint {threshold} "
                    f"val_success={validation['success_rate']}",
                    flush=True,
                )
                policy.train()
        policy.eval()
        summary["training"] = {
            "env_steps": total_steps,
            "wall_seconds": round(time.time() - started, 2),
            "episodes": len(train_episodes),
            "episode_success_rate": round(
                sum(1 for row in train_episodes if row["success"])
                / max(1, len(train_episodes)),
                4,
            ),
            "episode_bot_death_rate": round(
                sum(1 for row in train_episodes if row["bot_dead"])
                / max(1, len(train_episodes)),
                4,
            ),
            "episode_enemy_kill_rate": round(
                sum(1 for row in train_episodes if row["enemy_killed"])
                / max(1, len(train_episodes)),
                4,
            ),
            "mean_episode_return": round(
                sum(row["return"] for row in train_episodes)
                / max(1, len(train_episodes)),
                4,
            ),
            "curve": curve,
        }
        summary["checkpoints"] = checkpoints
        summary["final_validation_policy_greedy"] = evaluate_seed_set(
            client, val_seeds, "policy", policy=policy, greedy=True
        )
        summary["final_test_policy_greedy"] = evaluate_seed_set(
            client, test_seeds, "policy", policy=policy, greedy=True
        )
        summary["final_test_policy_stochastic"] = evaluate_seed_set(
            client, test_seeds, "policy", policy=policy, greedy=False
        )
        policy_path = out_dir / f"policy_{args.tag}.json"
        save_policy_json(
            policy,
            policy_path,
            {
                "name": f"r62g_behavior_{args.tag}",
                "env_steps": total_steps,
                "init_mode": args.init_mode,
                "seed": args.seed,
            },
        )
        summary["policy_weights"] = str(policy_path)
        summary_path = out_dir / f"summary_{args.tag}.json"
        summary_path.write_text(
            json.dumps(summary, ensure_ascii=False, indent=2), encoding="utf-8"
        )
        print(
            "[r62g-behavior] final val",
            json.dumps(summary["final_validation_policy_greedy"]),
            flush=True,
        )
        print(
            "[r62g-behavior] final test",
            json.dumps(summary["final_test_policy_greedy"]),
            flush=True,
        )
        print("BEHAVIOR_RL_WRITTEN", summary_path, flush=True)
        client.close()
        return 0
    except Exception as exc:
        summary["error"] = f"{type(exc).__name__}: {exc}"
        summary_path = out_dir / f"summary_{args.tag}.json"
        summary_path.write_text(
            json.dumps(summary, ensure_ascii=False, indent=2), encoding="utf-8"
        )
        print("[r62g-behavior] ERROR", summary["error"], flush=True)
        return 1
    finally:
        try:
            proc.wait(timeout=5)
        except Exception:
            proc.kill()
        log_file.close()
        lock.release()


if __name__ == "__main__":
    raise SystemExit(main())
