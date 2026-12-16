"""R62-C P3 first RL experiment on MovementTrainingEnv (PPO, CPU torch).

Compares random policy, rule AI (real actor blocked-steering baseline), the
existing R62-B imitation MLP as zero-shot baseline, and PPO (optionally
initialized from the imitation weights). No new dependency: minimal PPO,
existing torch/numpy; Godot env server runs headless fixed-fps 60 under the
cross-window heavy lock. Rewards: progress toward goal, reach bonus, small
step penalty, blocked/collision penalty.
"""

from __future__ import annotations

import argparse
import json
import socket
import subprocess
import sys
import time
from pathlib import Path

import numpy as np
import torch
import torch.nn as nn

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "authoring"))
sys.path.insert(0, str(ROOT / "tools" / "ai"))

from heavy_run_lock import HeavyRunLock  # noqa: E402
from movement_env_client import connect_with_retry  # noqa: E402


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def build_layers(input_dim: int, hidden: list[int], output_dim: int) -> nn.Sequential:
    dims = [input_dim] + list(hidden) + [output_dim]
    layers: list[nn.Module] = []
    for index in range(len(dims) - 1):
        layers.append(nn.Linear(dims[index], dims[index + 1]))
        if index < len(dims) - 2:
            layers.append(nn.ReLU())
    return nn.Sequential(*layers)


def load_bc_model(path: Path) -> dict:
    data = json.loads(path.read_text(encoding="utf-8"))
    return {
        "mean": np.asarray(data["normalization"]["mean"], dtype=np.float32),
        "std": np.asarray(data["normalization"]["std"], dtype=np.float32),
        "layers": data["layers"],
        "raw": data,
    }


class PolicyValue(nn.Module):
    def __init__(
        self,
        bc: dict | None,
        hidden: list[int],
        seed: int,
        input_dim: int = 94,
        output_dim: int = 33,
    ) -> None:
        super().__init__()
        torch.manual_seed(seed)
        mean = bc["mean"] if bc is not None else np.zeros(input_dim, dtype=np.float32)
        std = bc["std"] if bc is not None else np.ones(input_dim, dtype=np.float32)
        self.register_buffer("mean", torch.tensor(mean, dtype=torch.float32))
        self.register_buffer("std", torch.tensor(std, dtype=torch.float32))
        self.policy = build_layers(input_dim, hidden, output_dim)
        self.value_net = build_layers(input_dim, hidden, 1)
        if bc is not None:
            linears = [m for m in self.policy if isinstance(m, nn.Linear)]
            for module, layer in zip(linears, bc["layers"]):
                with torch.no_grad():
                    weight = torch.tensor(layer["weight"], dtype=torch.float32)
                    bias = torch.tensor(layer["bias"], dtype=torch.float32)
                    module.weight.copy_(weight)
                    module.bias.copy_(bias)

    def normalize(self, x: torch.Tensor) -> torch.Tensor:
        std = torch.where(
            torch.abs(self.std) < 1e-6, torch.ones_like(self.std), self.std
        )
        return (x - self.mean) / std

    def forward(self, x: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
        if x.dim() == 1:
            x = x.unsqueeze(0)
        norm = self.normalize(x)
        logits = self.policy(norm)
        value = self.value_net(norm).squeeze(-1)
        return logits, value


def eval_policy(
    env,
    policy_name: str,
    seeds: list[int],
    model: PolicyValue | None = None,
    rng_seed: int = 1234,
) -> dict:
    rng = np.random.default_rng(rng_seed)
    successes = 0
    returns = []
    lengths = []
    efficiencies = []
    blocked_total = 0
    collision_steps = 0
    timeout_count = 0
    final_progress = []
    actions = {}
    for seed in seeds:
        obs, info = env.reset(seed=seed, mode="fast")
        initial_distance = float(info.get("distance", 1.0))
        episode_return = 0.0
        steps = 0
        done = False
        last_info = info
        while not done and steps < 140:
            if policy_name == "random":
                action = int(rng.integers(0, 33))
            elif policy_name == "rule":
                action = -1
            elif policy_name == "model":
                with torch.no_grad():
                    logits, _value = model(torch.from_numpy(obs).float())
                    action = int(torch.argmax(logits, dim=-1).item())
            else:
                raise ValueError(policy_name)
            obs, reward, terminated, truncated, last_info = env.step(action)
            episode_return += reward
            steps += 1
            done = terminated or truncated
            blocked_total += 1 if last_info.get("blocked") else 0
            collision_steps += 1 if last_info.get("collision") else 0
            used_action = str(
                int(
                    last_info.get(
                        "rule_action" if policy_name == "rule" else "action", action
                    )
                )
            )
            actions[used_action] = actions.get(used_action, 0) + 1
        success = bool(last_info.get("success", False))
        successes += 1 if success else 0
        returns.append(episode_return)
        lengths.append(steps)
        path_length = max(float(last_info.get("path_length", 0.0)), 1e-6)
        efficiencies.append(min(1.0, initial_distance / path_length))
        final_distance = float(last_info.get("distance", 0.0))
        final_progress.append(
            max(0.0, 1.0 - final_distance / max(initial_distance, 1e-6))
        )
        if not success and steps >= 140:
            timeout_count += 1
    count = max(1, len(seeds))
    return {
        "policy": policy_name,
        "episodes": len(seeds),
        "success_rate": round(successes / count, 4),
        "mean_return": round(float(np.mean(returns)), 3) if returns else 0.0,
        "mean_steps": round(float(np.mean(lengths)), 2) if lengths else 0.0,
        "timeout_rate": round(timeout_count / count, 4),
        "mean_path_efficiency": round(float(np.mean(efficiencies)), 4)
        if efficiencies
        else 0.0,
        "mean_final_progress": round(float(np.mean(final_progress)), 4)
        if final_progress
        else 0.0,
        "blocked_steps_total": int(blocked_total),
        "collision_steps_total": int(collision_steps),
        "action_counts": dict(
            sorted(actions.items(), key=lambda item: (-item[1], item[0]))[:12]
        ),
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--bc-model", type=Path, required=True)
    parser.add_argument("--init-mode", choices=["bc", "scratch"], default="bc")
    parser.add_argument("--steps", type=int, default=12000)
    parser.add_argument("--warmstart-steps", type=int, default=0)
    parser.add_argument("--warmstart-epochs", type=int, default=20)
    parser.add_argument("--rollout-steps", type=int, default=512)
    parser.add_argument("--epochs", type=int, default=4)
    parser.add_argument("--minibatch", type=int, default=128)
    parser.add_argument("--lr", type=float, default=2e-4)
    parser.add_argument("--gamma", type=float, default=0.99)
    parser.add_argument("--gae-lambda", type=float, default=0.95)
    parser.add_argument("--clip", type=float, default=0.2)
    parser.add_argument("--entropy-coef", type=float, default=0.01)
    parser.add_argument("--eval-episodes", type=int, default=40)
    parser.add_argument("--seed", type=int, default=20261216)
    parser.add_argument("--tag", default="bc_init")
    parser.add_argument("--out-dir", type=Path, required=True)
    args = parser.parse_args()

    torch.set_num_threads(max(1, min(8, torch.get_num_threads())))
    out_dir = args.out_dir.resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    bc = load_bc_model(args.bc_model.resolve())
    model_seed = args.seed if args.init_mode == "scratch" else args.seed + 1
    if args.init_mode == "bc":
        policy = PolicyValue(bc, [96, 96], model_seed)
    else:
        policy = PolicyValue(
            {"mean": bc["mean"], "std": bc["std"], "layers": []}, [96, 96], model_seed
        )
    value_net = build_layers(94, [96, 96], 1)
    bc_policy = PolicyValue(bc, [96, 96], args.seed)

    # Value network is bundled in a small wrapper for shared normalization.
    class ValueModel(nn.Module):
        def __init__(
            self, net: nn.Sequential, mean: torch.Tensor, std: torch.Tensor
        ) -> None:
            super().__init__()
            self.net = net
            self.register_buffer("mean", mean)
            self.register_buffer("std", std)

        def forward(self, x: torch.Tensor) -> torch.Tensor:
            if x.dim() == 1:
                x = x.unsqueeze(0)
            std = torch.where(
                torch.abs(self.std) < 1e-6, torch.ones_like(self.std), self.std
            )
            return self.net((x - self.mean) / std).squeeze(-1)

    value_model = ValueModel(value_net, policy.mean.clone(), policy.std.clone())
    optimizer = torch.optim.Adam(
        list(policy.policy.parameters()) + list(value_model.parameters()), lr=args.lr
    )

    port = free_port()
    log_path = out_dir / f"server_{args.tag}.log"
    log_file = log_path.open("w", encoding="utf-8")
    lock = HeavyRunLock(
        task=f"r62c-rl-{args.tag}", project=str(ROOT), need_gb=1.0, timeout_s=1800
    )
    if not lock.acquire():
        print("failed to acquire heavy lock")
        return 2
    server = subprocess.Popen(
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
    summary: dict = {
        "kind": "r62c_rl_movement",
        "tag": args.tag,
        "init_mode": args.init_mode,
        "steps_requested": args.steps,
        "bc_model": str(args.bc_model),
        "warmstart_steps": args.warmstart_steps,
        "warmstart_epochs": args.warmstart_epochs,
        "eval_seeds": [50000 + index for index in range(args.eval_episodes)],
        "train_seed_base": 1000,
        "hyperparameters": {
            "rollout_steps": args.rollout_steps,
            "epochs": args.epochs,
            "minibatch": args.minibatch,
            "lr": args.lr,
            "gamma": args.gamma,
            "gae_lambda": args.gae_lambda,
            "clip": args.clip,
            "entropy_coef": args.entropy_coef,
            "policy_hidden": [96, 96],
        },
    }
    try:
        env = connect_with_retry(port, timeout=30)
        eval_seeds = summary["eval_seeds"]
        summary["baselines"] = {
            "random": eval_policy(env, "random", eval_seeds),
            "rule": eval_policy(env, "rule", eval_seeds),
            "bc_imitation_zero_shot": eval_policy(env, "model", eval_seeds, bc_policy),
        }
        print(
            "[r62c] baselines",
            json.dumps(summary["baselines"], ensure_ascii=False),
            flush=True,
        )

        policy_net = policy.policy
        params = list(policy_net.parameters()) + list(value_model.parameters())
        if args.warmstart_steps > 0:
            # Behavior cloning warm-start from rule-policy demonstrations on
            # this movement task (separate from zero-shot R62-B BC baseline).
            demo_obs: list[np.ndarray] = []
            demo_actions: list[int] = []
            demo_episode = 0
            demo_started = time.time()
            obs, info = env.reset(seed=demo_episode, mode="fast")
            while len(demo_obs) < args.warmstart_steps:
                next_obs, _reward, terminated, truncated, last_info = env.step(-1)
                demo_obs.append(obs)
                demo_actions.append(
                    int(last_info.get("action", last_info.get("rule_action", 0)))
                )
                if terminated or truncated:
                    demo_episode += 1
                    obs, info = env.reset(seed=demo_episode, mode="fast")
                else:
                    obs = next_obs
            demo_obs_t = torch.from_numpy(np.asarray(demo_obs, dtype=np.float32))
            demo_actions_t = torch.tensor(demo_actions, dtype=torch.long)
            bc_optimizer = torch.optim.Adam(policy.policy.parameters(), lr=1e-3)
            ce_loss = nn.CrossEntropyLoss()
            policy.policy.train()
            final_bc_loss = 0.0
            for _epoch in range(args.warmstart_epochs):
                permutation = torch.randperm(len(demo_obs_t))
                for start in range(0, len(demo_obs_t), 128):
                    batch = permutation[start : start + 128]
                    logits_bc, _ = policy(demo_obs_t[batch])
                    loss_bc = ce_loss(logits_bc, demo_actions_t[batch])
                    bc_optimizer.zero_grad(set_to_none=True)
                    loss_bc.backward()
                    bc_optimizer.step()
                    final_bc_loss = float(loss_bc.item())
            policy.policy.eval()
            summary["warmstart"] = {
                "demo_steps": len(demo_obs),
                "demo_episodes": demo_episode,
                "epochs": args.warmstart_epochs,
                "final_train_ce_loss": round(final_bc_loss, 4),
                "collect_and_train_wall_s": round(time.time() - demo_started, 3),
            }
            summary["baselines"]["bc_env_warmstart"] = eval_policy(
                env, "model", eval_seeds, policy
            )
            policy.policy.train()
            print(
                "[r62c] warmstart",
                json.dumps(
                    summary["baselines"]["bc_env_warmstart"], ensure_ascii=False
                ),
                flush=True,
            )
        optimizer = torch.optim.Adam(params, lr=args.lr)

        # PPO rollout / update loop.
        buffer_obs: list[np.ndarray] = []
        buffer_actions: list[int] = []
        buffer_logprobs: list[float] = []
        buffer_rewards: list[float] = []
        buffer_dones: list[float] = []
        buffer_values: list[float] = []
        train_episode = 0
        train_successes = 0
        train_episodes_recent: list[dict] = []
        train_returns: list[float] = []
        curve: list[dict] = []
        total_steps = 0
        started = time.time()
        reset_began = time.time()
        obs, info = env.reset(
            seed=summary["train_seed_base"] + train_episode, mode="fast"
        )
        reset_time_total = time.time() - reset_began
        episode_return = 0.0
        episode_steps = 0
        updates = 0

        def recent_stats() -> dict:
            recent = train_episodes_recent[-20:]
            if not recent:
                return {"recent_episodes": 0}
            return {
                "recent_episodes": len(recent),
                "recent_success_rate": round(
                    sum(1 for row in recent if row["success"]) / len(recent), 4
                ),
                "recent_mean_return": round(
                    float(np.mean([row["return"] for row in recent])), 3
                ),
                "recent_mean_steps": round(
                    float(np.mean([row["steps"] for row in recent])), 2
                ),
            }

        while total_steps < args.steps:
            with torch.no_grad():
                x = torch.from_numpy(obs).float()
                logits, value = policy(x)
                value = value_model(x).item()
                dist = torch.distributions.Categorical(logits=logits)
                action = dist.sample()
                logprob = dist.log_prob(action).item()
            action_int = int(action.item())
            next_obs, reward, terminated, truncated, last_info = env.step(action_int)
            done = terminated or truncated
            buffer_obs.append(obs)
            buffer_actions.append(action_int)
            buffer_logprobs.append(float(logprob))
            buffer_rewards.append(float(reward))
            buffer_dones.append(1.0 if done else 0.0)
            buffer_values.append(float(value))
            total_steps += 1
            episode_return += float(reward)
            episode_steps += 1
            if done:
                episode = {
                    "seed": summary["train_seed_base"] + train_episode,
                    "return": episode_return,
                    "steps": episode_steps,
                    "success": bool(last_info.get("success", False)),
                }
                train_episodes_recent.append(episode)
                train_returns.append(episode_return)
                train_successes += 1 if episode["success"] else 0
                train_episode += 1
                reset_began = time.time()
                obs, info = env.reset(
                    seed=summary["train_seed_base"] + train_episode, mode="fast"
                )
                reset_time_total += time.time() - reset_began
                episode_return = 0.0
                episode_steps = 0
            else:
                obs = next_obs
            if len(buffer_obs) >= args.rollout_steps:
                with torch.no_grad():
                    _, last_value = policy(torch.from_numpy(obs).float())
                    last_val = value_model(torch.from_numpy(obs).float()).item()
                advantages = np.zeros(len(buffer_rewards), dtype=np.float32)
                gae = 0.0
                for index in range(len(buffer_rewards) - 1, -1, -1):
                    next_val = (
                        last_val
                        if index == len(buffer_rewards) - 1
                        else buffer_values[index + 1]
                    )
                    nonterminal = 1.0 - buffer_dones[index]
                    delta = (
                        buffer_rewards[index]
                        + args.gamma * next_val * nonterminal
                        - buffer_values[index]
                    )
                    gae = delta + args.gamma * args.gae_lambda * nonterminal * gae
                    advantages[index] = gae
                returns = advantages + np.asarray(buffer_values, dtype=np.float32)
                obs_t = torch.from_numpy(np.asarray(buffer_obs, dtype=np.float32))
                actions_t = torch.tensor(buffer_actions, dtype=torch.long)
                old_logprobs_t = torch.tensor(buffer_logprobs, dtype=torch.float32)
                advantages_t = torch.from_numpy(advantages)
                advantages_t = (advantages_t - advantages_t.mean()) / (
                    advantages_t.std() + 1e-8
                )
                returns_t = torch.from_numpy(returns.astype(np.float32))
                total_size = len(buffer_obs)
                policy_losses = []
                value_losses = []
                entropies = []
                kls = []
                for _epoch in range(args.epochs):
                    permutation = torch.randperm(total_size)
                    for start in range(0, total_size, args.minibatch):
                        batch_indices = permutation[start : start + args.minibatch]
                        new_logits, _ = policy(obs_t[batch_indices])
                        dist = torch.distributions.Categorical(logits=new_logits)
                        new_logprobs = dist.log_prob(actions_t[batch_indices])
                        entropy = dist.entropy().mean()
                        ratios = torch.exp(new_logprobs - old_logprobs_t[batch_indices])
                        surr1 = ratios * advantages_t[batch_indices]
                        surr2 = (
                            torch.clamp(ratios, 1.0 - args.clip, 1.0 + args.clip)
                            * advantages_t[batch_indices]
                        )
                        policy_loss = -torch.min(surr1, surr2).mean()
                        value_pred = value_model(obs_t[batch_indices])
                        value_loss = (
                            0.5 * (value_pred - returns_t[batch_indices]).pow(2).mean()
                        )
                        loss = (
                            policy_loss + 0.5 * value_loss - args.entropy_coef * entropy
                        )
                        optimizer.zero_grad(set_to_none=True)
                        loss.backward()
                        nn.utils.clip_grad_norm_(params, 0.5)
                        optimizer.step()
                        with torch.no_grad():
                            approx_kl = (
                                (old_logprobs_t[batch_indices] - new_logprobs)
                                .mean()
                                .item()
                            )
                        policy_losses.append(float(policy_loss.item()))
                        value_losses.append(float(value_loss.item()))
                        entropies.append(float(entropy.item()))
                        kls.append(float(approx_kl))
                updates += 1
                now = time.time()
                curve.append(
                    {
                        "env_steps": total_steps,
                        "wall_s": round(now - started, 2),
                        "steps_per_s": round(total_steps / max(now - started, 1e-6), 1),
                        "policy_loss": round(float(np.mean(policy_losses)), 4),
                        "value_loss": round(float(np.mean(value_losses)), 4),
                        "entropy": round(float(np.mean(entropies)), 4),
                        "approx_kl": round(float(np.mean(kls)), 5),
                        "train_success_rate_cumulative": round(
                            train_successes / max(train_episode, 1), 4
                        ),
                        "train_episodes": train_episode,
                        **recent_stats(),
                    }
                )
                print("[r62c]", args.tag, "update", updates, curve[-1], flush=True)
                buffer_obs.clear()
                buffer_actions.clear()
                buffer_logprobs.clear()
                buffer_rewards.clear()
                buffer_dones.clear()
                buffer_values.clear()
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
            "mean_train_return": round(float(np.mean(train_returns)), 3)
            if train_returns
            else 0.0,
            "reset_wall_seconds": round(reset_time_total, 3),
            "reset_wall_fraction": round(
                reset_time_total / max(training_wall, 1e-6), 4
            ),
            "updates": updates,
            "curve": curve,
        }
        # Evaluate the trained policy deterministically on held-out seeds.
        summary["ppo_trained"] = eval_policy(env, "model", eval_seeds, policy)
        # Save policy weights in the same JSON format for later inspection.
        layers_out = []
        linear_layers = [m for m in policy.policy if isinstance(m, nn.Linear)]
        for layer in linear_layers:
            weight = layer.weight.detach().cpu().numpy()
            bias = layer.bias.detach().cpu().numpy()
            layers_out.append(
                {
                    "weight": np.round(weight, 6).tolist(),
                    "bias": np.round(bias, 6).tolist(),
                }
            )
        weights_payload = {
            "format": "mlp_v1",
            "input_dim": 94,
            "output_dim": 33,
            "activation": "relu",
            "normalization": {
                "mean": np.round(policy.mean.cpu().numpy(), 6).tolist(),
                "std": np.round(policy.std.cpu().numpy(), 6).tolist(),
            },
            "layers": layers_out,
            "feature_spec": "move_legal_v1",
            "action_space": "16dir_x_2speed_plus_stay",
            "metadata": {
                "name": f"r62c_ppo_{args.tag}",
                "init_mode": args.init_mode,
                "env_steps": total_steps,
                "eval_success_rate": summary["ppo_trained"]["success_rate"],
                "eval_mean_return": summary["ppo_trained"]["mean_return"],
            },
        }
        weights_path = out_dir / f"policy_{args.tag}.json"
        weights_path.write_text(
            json.dumps(weights_payload, separators=(",", ":")), encoding="utf-8"
        )
        summary["policy_weights"] = {
            "path": str(weights_path),
            "bytes": weights_path.stat().st_size,
        }
        env.close()
    except Exception as exc:
        summary["error"] = f"{type(exc).__name__}: {exc}"
        print("[r62c] ERROR", summary["error"], flush=True)
        raise
    finally:
        try:
            server.wait(timeout=5)
        except Exception:
            server.kill()
        log_file.close()
        lock.release()
        summary_path = out_dir / f"summary_{args.tag}.json"
        summary_path.write_text(
            json.dumps(summary, ensure_ascii=False, indent=2), encoding="utf-8"
        )
        print("[r62c] summary", summary_path, flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
