"""R62-D RL movement quality/scale experiments on MovementTrainingEnv (PPO, CPU torch).

Extends the R62-C first experiment with:
- corrected PPO bootstrap: terminated vs truncated (time-limit) are distinct in
  GAE/value targets;
- observation normalization fitted independently on the training environment;
- 102-dim training features = R62-B 94 legal features + 8 obstacle probe
  distances from the legal observation;
- curriculum levels L0 (no obstacle), L1 (single obstacle), L2 (random
  obstacles), L3 (real Gatehouse local crop) with legacy r62c as control;
- corrected path-efficiency / progress / stationary metrics;
- multi-env concurrent scheduling (--envs N), checkpoints, validation and final
  test sets, greedy vs stochastic evaluation, BC warm-start diagnostics.

No new dependency: minimal PPO with existing torch/numpy; Godot env servers run
headless fixed-fps 60 under the cross-window heavy lock. No product AI /
runtime / release package changes.
"""

from __future__ import annotations

import argparse
import json
import socket
import subprocess
import sys
import threading
import time
from collections import Counter, deque
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import numpy as np
import torch
import torch.nn as nn

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "authoring"))
sys.path.insert(0, str(ROOT / "tools" / "ai"))

from heavy_run_lock import HeavyRunLock  # noqa: E402
from move_schema import (  # noqa: E402
    ACTION_COUNT,
    TRAINING_FEATURE_DIM,
    extract_features,
)
from movement_env_client import connect_with_retry  # noqa: E402
from rl_metrics import (  # noqa: E402
    aggregate_episode_summaries,
    compute_gae,
    episode_metrics,
    mlp_parameter_count,
    stage_level_for_progress,
    summarize_episodes,
)

GODOT_EXE = r"D:\Godot\4.7.1\Godot_v4.7.1-stable_win64_console.exe"
VALIDATION_SEED_START = 50000
TEST_SEED_START = 60000
MAX_EVAL_STEPS = 140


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


class PolicyValue(nn.Module):
    """Small actor-critic MLP with fixed observation normalization buffers."""

    def __init__(
        self,
        input_dim: int,
        output_dim: int,
        hidden: list[int],
        mean: np.ndarray,
        std: np.ndarray,
    ) -> None:
        super().__init__()
        self.input_dim = input_dim
        self.output_dim = output_dim
        self.register_buffer("mean", torch.tensor(mean, dtype=torch.float32))
        self.register_buffer("std", torch.tensor(std, dtype=torch.float32))
        self.policy = build_layers(input_dim, hidden, output_dim)
        self.value_net = build_layers(input_dim, hidden, 1)

    def normalize(self, x: torch.Tensor) -> torch.Tensor:
        std = torch.where(
            torch.abs(self.std) < 1e-6, torch.ones_like(self.std), self.std
        )
        return (x - self.mean) / std

    def logits(self, x: torch.Tensor) -> torch.Tensor:
        if x.dim() == 1:
            x = x.unsqueeze(0)
        return self.policy(self.normalize(x))

    def values(self, x: torch.Tensor) -> torch.Tensor:
        if x.dim() == 1:
            x = x.unsqueeze(0)
        return self.value_net(self.normalize(x)).squeeze(-1)

    def forward(self, x: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
        if x.dim() == 1:
            x = x.unsqueeze(0)
        norm = self.normalize(x)
        return self.policy(norm), self.value_net(norm).squeeze(-1)


def load_legacy_bc(path: Path) -> dict:
    """Load the existing R62-B 94-dim imitation MLP as zero-shot baseline."""
    data = json.loads(path.read_text(encoding="utf-8"))
    mean = np.asarray(data["normalization"]["mean"], dtype=np.float32)
    std = np.asarray(data["normalization"]["std"], dtype=np.float32)
    input_dim = int(data.get("input_dim", 94))
    output_dim = int(len(data["layers"][-1]["weight"]))
    net = build_layers(input_dim, [], output_dim)
    linears = [module for module in net if isinstance(module, nn.Linear)]
    for module, layer in zip(linears, data["layers"]):
        with torch.no_grad():
            module.weight.copy_(torch.tensor(layer["weight"], dtype=torch.float32))
            module.bias.copy_(torch.tensor(layer["bias"], dtype=torch.float32))
    net.eval()
    return {"mean": mean, "std": std, "net": net}


def legacy_forward(model: dict, raw_obs: np.ndarray) -> int:
    std = np.where(np.abs(model["std"]) < 1e-6, 1.0, model["std"])
    normalized = (raw_obs - model["mean"]) / std
    with torch.no_grad():
        logits = model["net"](torch.from_numpy(normalized.astype(np.float32)))
        return int(torch.argmax(logits, dim=-1).item())


def launch_servers(
    count: int, out_dir: Path, tag: str, log_files: list
) -> list[subprocess.Popen]:
    processes: list[subprocess.Popen] = []
    for index in range(count):
        port = free_port()
        log_path = out_dir / f"server_{tag}_e{index}.log"
        log_file = log_path.open("w", encoding="utf-8")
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
                "tools/authoring/movement_env_server.gd",
                "--",
                "--port",
                str(port),
            ],
            cwd=str(ROOT),
            stdout=log_file,
            stderr=subprocess.STDOUT,
        )
        proc._r62d_port = port  # type: ignore[attr-defined]
        processes.append(proc)
    return processes


def connect_servers(processes: list[subprocess.Popen], timeout: float = 45.0) -> list:
    clients = []
    for proc in processes:
        port = int(proc._r62d_port)  # type: ignore[attr-defined]
        clients.append(connect_with_retry(port, timeout=timeout))
    return clients


class VecEnv:
    def __init__(self, clients: list) -> None:
        self.clients = clients
        self.count = len(clients)
        self.pool = ThreadPoolExecutor(max_workers=self.count)

    def reset_all(
        self, seeds: list[int], levels: list[str], mode: str = "fast"
    ) -> list[tuple[np.ndarray, dict]]:
        futures = [
            self.pool.submit(
                self.clients[index].reset,
                seed=seeds[index],
                mode=mode,
                level=levels[index],
            )
            for index in range(self.count)
        ]
        return [future.result() for future in futures]

    def step_all(self, actions: list[int]) -> list[tuple]:
        futures = [
            self.pool.submit(self.clients[index].step, int(actions[index]))
            for index in range(self.count)
        ]
        return [future.result() for future in futures]

    def reset_one(self, index: int, seed: int, level: str) -> tuple[np.ndarray, dict]:
        return self.clients[index].reset(seed=seed, mode="fast", level=level)

    def close(self) -> None:
        self.pool.shutdown(wait=True)
        for client in self.clients:
            try:
                client.close()
            except Exception:
                pass


def policy_action(
    policy: PolicyValue,
    raw_obs: np.ndarray,
    greedy: bool,
    generator: torch.Generator | None = None,
) -> tuple[int, float, float]:
    with torch.no_grad():
        logits = policy.logits(torch.from_numpy(raw_obs).float())
        dist = torch.distributions.Categorical(logits=logits)
        if greedy:
            action = torch.argmax(logits, dim=-1)
        else:
            action = (
                dist.sample()
                if generator is None
                else torch.multinomial(
                    torch.softmax(logits, dim=-1), 1, generator=generator
                ).squeeze(-1)
            )
        logprob = float(dist.log_prob(action).item())
        return int(action.item()), logprob, float(dist.entropy().item())


def run_eval_episode(
    env,
    level: str,
    seed: int,
    policy_mode: str,
    policy: PolicyValue | None = None,
    legacy_bc: dict | None = None,
    rng_seed: int = 1234,
    greedy: bool = True,
    random_action_count: int = ACTION_COUNT,
) -> dict:
    rng = np.random.default_rng(rng_seed)
    torch_generator = torch.Generator()
    torch_generator.manual_seed(int(rng_seed) & 0x7FFFFFFF)
    obs, info = env.reset(seed=seed, mode="fast", level=level)
    initial_distance = float(info.get("distance", 1.0))
    episode_return = 0.0
    steps = 0
    done = False
    last_info = info
    blocked_steps = 0
    collision_steps = 0
    stay_actions = 0
    stationary_steps = 0
    actions: Counter = Counter()
    while not done and steps < MAX_EVAL_STEPS:
        if policy_mode == "random":
            action = int(rng.integers(0, random_action_count))
        elif policy_mode == "rule":
            action = -1
        elif policy_mode == "model":
            assert policy is not None
            action, _logprob, _entropy = policy_action(
                policy, obs, greedy=greedy, generator=torch_generator
            )
        elif policy_mode == "legacy_bc":
            assert legacy_bc is not None
            raw = np.asarray(extract_features(env.last_legal), dtype=np.float32)
            action = legacy_forward(legacy_bc, raw)
        else:
            raise ValueError(policy_mode)
        obs, reward, terminated, truncated, last_info = env.step(action)
        episode_return += float(reward)
        steps += 1
        done = terminated or truncated
        blocked_steps += 1 if last_info.get("blocked") else 0
        collision_steps += 1 if last_info.get("collision") else 0
        used = int(last_info.get("action", action))
        if used == 0:
            stay_actions += 1
        if float(last_info.get("horizontal_move", 0.0)) < 0.02:
            stationary_steps += 1
        actions[used] += 1
    last_info = dict(last_info)
    last_info["truncated"] = bool(truncated)
    return episode_metrics(
        bool(last_info.get("success", False)),
        episode_return,
        steps,
        initial_distance,
        last_info,
        blocked_steps,
        collision_steps,
        stay_actions,
        stationary_steps,
        actions,
    )


def evaluate_parallel(
    clients: list,
    levels: list[str],
    seeds: list[int],
    policy_mode: str,
    policy: PolicyValue | None = None,
    legacy_bc: dict | None = None,
    greedy: bool = True,
    rng_seed: int = 1234,
) -> dict[str, dict]:
    """Evaluate a policy across clients concurrently.

    Returns per-level summaries (plus an aggregate row). Each (level, seed)
    task runs on one client/thread, so rule/random/model rollouts use the same
    fixed seed list regardless of env_count.
    """
    tasks = [
        (level, seed, rng_seed + level_index * 100000 + seed)
        for level_index, level in enumerate(levels)
        for seed in seeds
    ]
    buckets: list[list[dict]] = [[] for _ in clients]
    lock = threading.Lock()
    task_index = 0
    errors: list[Exception] = []

    def worker(client_index: int) -> None:
        nonlocal task_index
        client = clients[client_index]
        while True:
            with lock:
                if task_index >= len(tasks):
                    return
                level, seed, episode_rng_seed = tasks[task_index]
                task_index += 1
            try:
                record = run_eval_episode(
                    client,
                    level,
                    seed,
                    policy_mode,
                    policy=policy,
                    legacy_bc=legacy_bc,
                    rng_seed=episode_rng_seed,
                    greedy=greedy,
                )
                buckets[client_index].append({"level": level, "record": record})
            except Exception as exc:  # pragma: no cover - surfaced to caller
                errors.append(exc)
                return

    threads = [
        threading.Thread(target=worker, args=(index,), daemon=True)
        for index in range(len(clients))
    ]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    if errors:
        raise errors[0]
    by_level: dict[str, list[dict]] = {level: [] for level in levels}
    for bucket in buckets:
        for item in bucket:
            by_level[item["level"]].append(item["record"])
    result: dict[str, dict] = {}
    per_level_summaries: list[dict] = []
    for level in levels:
        summary = summarize_episodes(by_level[level])
        result[level] = summary
        per_level_summaries.append(summary)
    result["aggregate"] = aggregate_episode_summaries(per_level_summaries)
    return result


def calibrate_normalization(
    env,
    levels: list[str],
    seed_start: int,
    max_steps: int,
) -> dict:
    """Fit observation mean/std from the current training environment only."""
    observations: list[np.ndarray] = []
    rng = np.random.default_rng(seed_start + 17)
    episode = 0
    collected = 0
    while collected < max_steps:
        level = levels[episode % len(levels)]
        obs, _info = env.reset(seed=seed_start + episode, mode="fast", level=level)
        # Half the calibration episodes follow the rule policy for on-path
        # states; the other half mix random actions to cover off-path states.
        use_random = episode % 2 == 1
        done = False
        steps = 0
        observations.append(obs.copy())
        collected += 1
        while not done and steps < 120 and collected < max_steps:
            if use_random and rng.random() < 0.5:
                action = int(rng.integers(0, ACTION_COUNT))
            elif use_random:
                action = int(rng.integers(0, ACTION_COUNT))
            else:
                action = -1
            if not use_random and steps > 0 and rng.random() < 0.1:
                action = int(rng.integers(0, ACTION_COUNT))
            obs, _reward, terminated, truncated, _info = env.step(action)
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
        "source": "training_env_calibration",
        "calibration_steps": int(collected),
        "calibration_episodes": int(episode),
        "levels": list(levels),
        "seed_start": int(seed_start),
        "mean": np.round(mean.astype(np.float64), 6).tolist(),
        "std": np.round(std.astype(np.float64), 6).tolist(),
        "mean_array": mean,
        "std_array": std,
    }


def bc_warmstart(
    env,
    policy: PolicyValue,
    levels: list[str],
    demo_steps: int,
    demo_seed_base: int,
    epochs: int,
    summary: dict,
    log,
) -> dict:
    demo_obs: list[np.ndarray] = []
    demo_actions: list[int] = []
    label_mismatches = 0
    stay_labels = 0
    episode = 0
    started = time.time()
    collected = 0
    while collected < demo_steps:
        level = levels[episode % len(levels)]
        obs, _info = env.reset(seed=demo_seed_base + episode, mode="fast", level=level)
        done = False
        steps = 0
        while not done and steps < 120 and collected < demo_steps:
            next_obs, _reward, terminated, truncated, info = env.step(-1)
            effective = int(info.get("action", info.get("rule_action", 0)))
            rule = int(info.get("rule_action", effective))
            if effective != rule:
                label_mismatches += 1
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
    total_labels = max(1, len(demo_actions))
    label_entropy = 0.0
    for value in label_counts.values():
        prob = value / total_labels
        label_entropy -= prob * float(np.log(prob))
    optimizer = torch.optim.Adam(policy.policy.parameters(), lr=1e-3)
    ce_loss = nn.CrossEntropyLoss()
    policy.train()
    epoch_losses: list[float] = []
    for _epoch in range(epochs):
        permutation = torch.randperm(len(obs_t))
        losses = []
        for start in range(0, len(obs_t), 128):
            batch = permutation[start : start + 128]
            logits = policy.logits(obs_t[batch])
            loss = ce_loss(logits, actions_t[batch])
            optimizer.zero_grad(set_to_none=True)
            loss.backward()
            optimizer.step()
            losses.append(float(loss.item()))
        epoch_losses.append(float(np.mean(losses)))
    policy.eval()
    with torch.no_grad():
        all_logits = policy.logits(obs_t)
        predicted = torch.argmax(all_logits, dim=-1)
        train_accuracy = float((predicted == actions_t).float().mean().item())
        all_dist = torch.distributions.Categorical(logits=all_logits)
        mean_entropy = float(all_dist.entropy().mean().item())
        mean_ce = float(ce_loss(all_logits, actions_t).item())
    result = {
        "demo_steps": len(demo_actions),
        "demo_episodes": episode,
        "demo_seed_base": demo_seed_base,
        "levels": list(levels),
        "epochs": epochs,
        "final_train_ce_loss": round(epoch_losses[-1] if epoch_losses else 0.0, 4),
        "full_dataset_ce_loss": round(mean_ce, 4),
        "train_accuracy": round(train_accuracy, 4),
        "policy_entropy_on_demos": round(mean_entropy, 4),
        "label_unique_count": len(label_counts),
        "label_entropy": round(label_entropy, 4),
        "label_stay_count": stay_labels,
        "label_action_vs_rule_mismatches": label_mismatches,
        "label_top": dict(label_counts.most_common(10)),
        "collect_and_train_wall_s": round(time.time() - started, 3),
    }
    summary["warmstart"] = result
    print(
        "[r62d]",
        summary["tag"],
        "warmstart",
        json.dumps(result, ensure_ascii=False),
        flush=True,
    )
    log.write(json.dumps({"warmstart": result}) + "\n")
    log.flush()
    return result


def save_policy_json(policy: PolicyValue, path: Path, metadata: dict) -> None:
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
    payload = {
        "format": "mlp_v1",
        "input_dim": int(policy.input_dim),
        "output_dim": int(policy.output_dim),
        "activation": "relu",
        "normalization": {
            "mean": np.round(policy.mean.cpu().numpy(), 6).tolist(),
            "std": np.round(policy.std.cpu().numpy(), 6).tolist(),
        },
        "layers": layers_out,
        "feature_spec": "move_training_v2_obstacle_probes",
        "action_space": "16dir_x_2speed_plus_stay",
        "metadata": metadata,
    }
    path.write_text(json.dumps(payload, separators=(",", ":")), encoding="utf-8")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--bc-model", type=Path, default=None)
    parser.add_argument("--init-mode", choices=["bc", "scratch"], default="scratch")
    parser.add_argument(
        "--hidden",
        default="96,96",
        help="comma list of hidden widths, e.g. 96,96 or 256,256 or 512,512",
    )
    parser.add_argument("--levels", default="L2", help="comma list: r62c,L0,L1,L2,L3")
    parser.add_argument("--level-mix", choices=["staged", "uniform"], default="staged")
    parser.add_argument("--envs", type=int, default=1)
    parser.add_argument("--steps", type=int, default=12000)
    parser.add_argument("--warmstart-steps", type=int, default=0)
    parser.add_argument("--warmstart-epochs", type=int, default=20)
    parser.add_argument("--norm-steps", type=int, default=2400)
    parser.add_argument("--rollout-steps", type=int, default=2048)
    parser.add_argument("--epochs", type=int, default=4)
    parser.add_argument("--minibatch", type=int, default=128)
    parser.add_argument("--lr", type=float, default=3e-4)
    parser.add_argument("--gamma", type=float, default=0.99)
    parser.add_argument("--gae-lambda", type=float, default=0.95)
    parser.add_argument("--clip", type=float, default=0.2)
    parser.add_argument("--entropy-coef", type=float, default=0.01)
    parser.add_argument("--eval-seeds-per-level", type=int, default=20)
    parser.add_argument("--test-seeds-per-level", type=int, default=40)
    parser.add_argument("--checkpoints", default="10000,100000,300000")
    parser.add_argument("--eval-levels", default="")
    parser.add_argument("--seed", type=int, default=101)
    parser.add_argument("--run-index", type=int, default=0)
    parser.add_argument("--tag", default="bc_init")
    parser.add_argument("--out-dir", type=Path, required=True)
    args = parser.parse_args()

    torch.set_num_threads(1)
    torch.manual_seed(args.seed)
    hidden = [int(item.strip()) for item in args.hidden.split(",") if item.strip()]
    if not hidden or any(width <= 0 for width in hidden) or len(hidden) > 3:
        parser.error("--hidden must be 1-3 positive widths, e.g. 96,96")
    levels = [item.strip() for item in args.levels.split(",") if item.strip()]
    if not levels:
        parser.error("--levels cannot be empty")
    eval_levels = (
        [item.strip() for item in args.eval_levels.split(",") if item.strip()]
        if args.eval_levels
        else list(levels)
    )
    checkpoint_steps = sorted(
        int(item.strip()) for item in args.checkpoints.split(",") if item.strip()
    )
    if args.envs not in (1, 2, 3, 4, 5, 6):
        parser.error("--envs must be between 1 and 6")
    rollout_total = args.rollout_steps
    if rollout_total % args.envs != 0:
        rollout_total = (rollout_total // args.envs) * args.envs
        if rollout_total <= 0:
            parser.error("--rollout-steps must be >= --envs")
    rollout_per_env = rollout_total // args.envs
    validation_seeds = [
        VALIDATION_SEED_START + index for index in range(args.eval_seeds_per_level)
    ]
    test_seeds = [TEST_SEED_START + index for index in range(args.test_seeds_per_level)]
    train_seed_base = 1000 + args.run_index * 200000
    demo_seed_base = 700000 + args.run_index * 20000
    calibration_seed_base = 900000 + args.run_index * 20000

    out_dir = args.out_dir.resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    summary: dict = {
        "kind": "r62d_rl_movement",
        "tag": args.tag,
        "seed": args.seed,
        "run_index": args.run_index,
        "init_mode": args.init_mode,
        "levels": levels,
        "eval_levels": eval_levels,
        "level_mix": args.level_mix if len(levels) > 1 else "single",
        "env_count": args.envs,
        "steps_requested": args.steps,
        "feature_dim": TRAINING_FEATURE_DIM,
        "model": {
            "hidden": hidden,
            "input_dim": TRAINING_FEATURE_DIM,
            "output_dim": ACTION_COUNT,
            "policy_params": mlp_parameter_count(
                TRAINING_FEATURE_DIM, hidden, ACTION_COUNT
            ),
            "value_params": mlp_parameter_count(TRAINING_FEATURE_DIM, hidden, 1),
        },
        "model_params_total": mlp_parameter_count(
            TRAINING_FEATURE_DIM, hidden, ACTION_COUNT
        )
        + mlp_parameter_count(TRAINING_FEATURE_DIM, hidden, 1),
        "bc_model": str(args.bc_model) if args.bc_model else None,
        "warmstart_steps": args.warmstart_steps,
        "warmstart_epochs": args.warmstart_epochs,
        "seeds": {
            "validation": validation_seeds,
            "test": test_seeds,
            "validation_seeds_per_level": args.eval_seeds_per_level,
            "test_seeds_per_level": args.test_seeds_per_level,
            "train_seed_base": train_seed_base,
            "demo_seed_base": demo_seed_base,
            "calibration_seed_base": calibration_seed_base,
        },
        "hyperparameters": {
            "rollout_steps": rollout_total,
            "rollout_per_env": rollout_per_env,
            "epochs": args.epochs,
            "minibatch": args.minibatch,
            "lr": args.lr,
            "gamma": args.gamma,
            "gae_lambda": args.gae_lambda,
            "clip": args.clip,
            "entropy_coef": args.entropy_coef,
            "policy_hidden": hidden,
            "value_shared_normalization": True,
            "truncation_bootstrap": True,
            "train_action_selection": "stochastic",
            "eval_action_selection_default": "greedy",
        },
        "checkpoints_requested": checkpoint_steps,
    }
    log_files: list = []
    processes: list[subprocess.Popen] = []
    clients: list = []
    vec_env: VecEnv | None = None
    lock = HeavyRunLock(
        task=f"r62d-rl-{args.tag}",
        project=str(ROOT),
        need_gb=1.2 + 0.5 * args.envs,
        timeout_s=1800,
    )
    if not lock.acquire():
        print("[r62d] failed to acquire heavy lock", flush=True)
        return 2
    log_path = out_dir / f"run_{args.tag}.log"
    run_log = log_path.open("w", encoding="utf-8")

    def log_json(payload: dict) -> None:
        run_log.write(json.dumps(payload, ensure_ascii=False) + "\n")
        run_log.flush()

    try:
        processes = launch_servers(args.envs, out_dir, args.tag, log_files)
        clients = connect_servers(processes)
        vec_env = VecEnv(clients)
        print(
            "[r62d]",
            args.tag,
            "servers ready",
            args.envs,
            "levels",
            levels,
            flush=True,
        )
        # Baselines on fixed validation seeds.
        baselines_validation: dict[str, dict] = {}
        baselines_test: dict[str, dict] = {}
        for eval_name, seeds in (
            ("validation", validation_seeds),
            ("test", test_seeds),
        ):
            target = (
                baselines_validation if eval_name == "validation" else baselines_test
            )
            target["rule"] = evaluate_parallel(clients, eval_levels, seeds, "rule")
            target["random"] = evaluate_parallel(clients, eval_levels, seeds, "random")
            if args.bc_model is not None:
                legacy = load_legacy_bc(args.bc_model.resolve())
                target["bc_imitation_zero_shot"] = evaluate_parallel(
                    clients,
                    eval_levels,
                    seeds,
                    "legacy_bc",
                    legacy_bc=legacy,
                )
        summary["baselines_validation"] = baselines_validation
        summary["baselines_test"] = baselines_test
        print(
            "[r62d]",
            args.tag,
            "baselines validation aggregate",
            json.dumps(
                {
                    name: data.get("aggregate", {})
                    for name, data in baselines_validation.items()
                },
                ensure_ascii=False,
            ),
            flush=True,
        )
        log_json({"baselines_validation": baselines_validation})

        # P0: fit normalization independently from the current env.
        calibration = calibrate_normalization(
            clients[0], levels, calibration_seed_base, args.norm_steps
        )
        summary["normalization"] = {
            key: value
            for key, value in calibration.items()
            if not key.endswith("_array")
        }
        mean_arr = calibration["mean_array"]
        std_arr = calibration["std_array"]
        policy = PolicyValue(
            TRAINING_FEATURE_DIM, ACTION_COUNT, hidden, mean_arr, std_arr
        )
        print(
            "[r62d]",
            args.tag,
            "normalization fitted steps=",
            calibration["calibration_steps"],
            "episodes=",
            calibration["calibration_episodes"],
            flush=True,
        )
        if args.init_mode == "bc" and args.warmstart_steps > 0:
            bc_warmstart(
                clients[0],
                policy,
                levels,
                args.warmstart_steps,
                demo_seed_base,
                args.warmstart_epochs,
                summary,
                run_log,
            )
            summary["baselines_validation"]["bc_env_warmstart"] = evaluate_parallel(
                clients,
                eval_levels,
                validation_seeds,
                "model",
                policy=policy,
                greedy=True,
            )
            print(
                "[r62d]",
                args.tag,
                "bc_warmstart validation aggregate",
                json.dumps(
                    summary["baselines_validation"]["bc_env_warmstart"]["aggregate"],
                    ensure_ascii=False,
                ),
                flush=True,
            )
            log_json(
                {
                    "bc_warmstart_eval": summary["baselines_validation"][
                        "bc_env_warmstart"
                    ]
                }
            )

        optimizer = torch.optim.Adam(
            list(policy.policy.parameters()) + list(policy.value_net.parameters()),
            lr=args.lr,
        )
        policy.train()

        # Multi-env rollout state.
        env_count = args.envs
        episode_counts = [0] * env_count
        current_levels = [""] * env_count
        current_seeds = [0] * env_count
        env_episode_returns = [0.0] * env_count
        env_episode_steps = [0] * env_count
        env_blocked = [0] * env_count
        env_collisions = [0] * env_count
        env_stay = [0] * env_count
        env_stationary = [0] * env_count
        env_actions: list[Counter] = [Counter() for _ in range(env_count)]
        env_initial_distance = [1.0] * env_count

        total_steps = 0
        timing = {
            "policy_select_s": 0.0,
            "env_step_s": 0.0,
            "update_s": 0.0,
            "checkpoint_eval_s": 0.0,
            "reset_s": 0.0,
        }
        train_episode = 0
        train_successes = 0
        train_episodes_recent: deque[dict] = deque(maxlen=100)
        train_returns: list[float] = []
        train_blocked_total = 0
        train_collision_total = 0
        train_stay_total = 0
        train_steps_total = 0
        curve: list[dict] = []
        checkpoints: dict[str, dict] = {}
        reset_time_total = 0.0
        updates = 0
        next_checkpoint_index = 0
        episode_index_global = 0

        def next_level(progress: float) -> str:
            nonlocal episode_index_global
            level = stage_level_for_progress(
                levels, args.level_mix, progress, episode_index_global
            )
            episode_index_global += 1
            return level

        def initial_reset(index: int) -> tuple[np.ndarray, dict]:
            nonlocal reset_time_total
            reset_began = time.time()
            level = next_level(0.0)
            seed = train_seed_base + index * 30000 + episode_counts[index]
            obs, info = vec_env.reset_one(index, seed, level)
            reset_time_total += time.time() - reset_began
            current_levels[index] = level
            current_seeds[index] = seed
            env_episode_returns[index] = 0.0
            env_episode_steps[index] = 0
            env_blocked[index] = 0
            env_collisions[index] = 0
            env_stay[index] = 0
            env_stationary[index] = 0
            env_actions[index] = Counter()
            env_initial_distance[index] = float(info.get("distance", 1.0))
            return obs, info

        obs_list = []
        for index in range(env_count):
            obs, _info = initial_reset(index)
            obs_list.append(obs)
        obs = np.stack(obs_list, axis=0)
        started = time.time()
        last_print = started
        while total_steps < args.steps:
            steps_this_rollout = min(rollout_per_env, args.steps - total_steps)
            if steps_this_rollout <= 0:
                break
            # Buffer shapes (T, N).
            buf_rewards = np.zeros((steps_this_rollout, env_count), dtype=np.float32)
            buf_values = np.zeros((steps_this_rollout, env_count), dtype=np.float32)
            buf_logprobs = np.zeros((steps_this_rollout, env_count), dtype=np.float32)
            buf_actions = np.zeros((steps_this_rollout, env_count), dtype=np.int64)
            buf_terminated = np.zeros((steps_this_rollout, env_count), dtype=np.float32)
            buf_truncated = np.zeros((steps_this_rollout, env_count), dtype=np.float32)
            buf_boot = np.zeros((steps_this_rollout, env_count), dtype=np.float32)
            buf_obs = np.zeros(
                (steps_this_rollout, env_count, TRAINING_FEATURE_DIM),
                dtype=np.float32,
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
                    buf_rewards[step_index, index] = float(reward)
                    buf_values[step_index, index] = float(value[index].item())
                    buf_logprobs[step_index, index] = float(logprobs[index].item())
                    buf_terminated[step_index, index] = 1.0 if terminated else 0.0
                    buf_truncated[step_index, index] = 1.0 if truncated else 0.0
                    env_episode_returns[index] += float(reward)
                    env_episode_steps[index] += 1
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
                        episode = {
                            "seed": current_seeds[index],
                            "level": current_levels[index],
                            "return": env_episode_returns[index],
                            "steps": env_episode_steps[index],
                            "success": bool(info.get("success", False)),
                            "blocked_steps": env_blocked[index],
                        }
                        train_episodes_recent.append(episode)
                        train_returns.append(episode["return"])
                        train_successes += 1 if episode["success"] else 0
                        train_episode += 1
                        reset_began = time.time()
                        level = next_level(total_steps / max(args.steps, 1))
                        episode_counts[index] += 1
                        seed = train_seed_base + index * 30000 + episode_counts[index]
                        new_obs, new_info = vec_env.reset_one(index, seed, level)
                        reset_wall = time.time() - reset_began
                        timing["reset_s"] += reset_wall
                        reset_time_total += reset_wall
                        current_levels[index] = level
                        current_seeds[index] = seed
                        env_episode_returns[index] = 0.0
                        env_episode_steps[index] = 0
                        env_blocked[index] = 0
                        env_collisions[index] = 0
                        env_stay[index] = 0
                        env_stationary[index] = 0
                        env_actions[index] = Counter()
                        env_initial_distance[index] = float(
                            new_info.get("distance", 1.0)
                        )
                        next_obs_list.append(new_obs)
                    else:
                        next_obs_list.append(next_obs)
                if truncated_indices:
                    with torch.no_grad():
                        trunc_batch = np.asarray(truncated_obs, dtype=np.float32)
                        trunc_values = policy.values(
                            torch.from_numpy(trunc_batch).float()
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
            recent = list(train_episodes_recent)
            recent20 = recent[-20:]
            recent_actions: Counter = Counter()
            for counter in env_actions:
                recent_actions.update(counter)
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
                            (value / max(1, sum(recent_actions.values())))
                            * float(
                                np.log(value / max(1, sum(recent_actions.values())))
                            )
                            for value in recent_actions.values()
                            if value > 0
                        )
                    ),
                    4,
                ),
            }
            curve.append(row)
            if now - last_print >= 15.0 or total_steps >= args.steps:
                print("[r62d]", args.tag, row, flush=True)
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
                validation = evaluate_parallel(
                    clients,
                    eval_levels,
                    validation_seeds,
                    "model",
                    policy=policy,
                    greedy=True,
                )
                timing["checkpoint_eval_s"] += time.time() - eval_began
                checkpoint_row = {
                    "threshold": threshold,
                    "env_steps": total_steps,
                    "wall_s": round(time.time() - started, 2),
                    "validation_greedy": validation,
                    "train_recent": row,
                }
                checkpoints[str(threshold)] = checkpoint_row
                print(
                    "[r62d]",
                    args.tag,
                    "checkpoint",
                    threshold,
                    "at",
                    total_steps,
                    "validation aggregate",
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
        summary["final_validation_greedy"] = evaluate_parallel(
            clients,
            eval_levels,
            validation_seeds,
            "model",
            policy=policy,
            greedy=True,
        )
        summary["final_test_greedy"] = evaluate_parallel(
            clients, eval_levels, test_seeds, "model", policy=policy, greedy=True
        )
        summary["final_test_stochastic"] = evaluate_parallel(
            clients,
            eval_levels,
            test_seeds,
            "model",
            policy=policy,
            greedy=False,
            rng_seed=4242,
        )
        weights_path = out_dir / f"policy_{args.tag}.json"
        save_policy_json(
            policy,
            weights_path,
            {
                "name": f"r62d_ppo_{args.tag}",
                "init_mode": args.init_mode,
                "levels": levels,
                "level_mix": args.level_mix if len(levels) > 1 else "single",
                "env_count": args.envs,
                "env_steps": total_steps,
                "seed": args.seed,
                "hidden": hidden,
                "policy_params": summary["model"]["policy_params"],
                "feature_spec": "move_training_v2_obstacle_probes",
                "test_success_rate": summary["final_test_greedy"]["aggregate"][
                    "success_rate"
                ],
                "test_mean_return": summary["final_test_greedy"]["aggregate"][
                    "mean_return"
                ],
            },
        )
        summary["policy_weights"] = {
            "path": str(weights_path),
            "bytes": weights_path.stat().st_size,
        }
        print(
            "[r62d]",
            args.tag,
            "final test greedy",
            json.dumps(summary["final_test_greedy"]["aggregate"], ensure_ascii=False),
            flush=True,
        )
    except Exception as exc:
        summary["error"] = f"{type(exc).__name__}: {exc}"
        print("[r62d] ERROR", summary["error"], flush=True)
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
        print("[r62d] summary", summary_path, flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
