"""R63-A P3 supervised behavior-value correction baseline.

Trains a small 48 -> 64 -> 32 -> 1 MLP to predict the counterfactual advantage
of a legal candidate action (state features + action one-hot). No PPO fine-tune
unless the supervised baseline justifies it; no runtime integration.
"""

from __future__ import annotations

import argparse
import json
import sys
from collections import defaultdict
from pathlib import Path

import numpy as np
import torch
import torch.nn as nn

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "ai"))

from behavior_env_client import ACTION_NAMES  # noqa: E402
from behavior_value import (  # noqa: E402
    VALUE_FEATURE_DIM,
    value_inputs,
)
from rl_metrics import mlp_parameter_count  # noqa: E402


class ValueNet(nn.Module):
    def __init__(self, hidden: list[int]) -> None:
        super().__init__()
        layers: list[nn.Module] = []
        previous = VALUE_FEATURE_DIM
        for width in hidden:
            layers.append(nn.Linear(previous, width))
            layers.append(nn.ReLU())
            previous = width
        layers.append(nn.Linear(previous, 1))
        self.net = nn.Sequential(*layers)

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        return self.net(x).squeeze(-1)


def build_dataset(rows: list[dict]) -> tuple[np.ndarray, np.ndarray, list[dict]]:
    inputs = []
    targets = []
    by_state: dict[str, list[dict]] = defaultdict(list)
    for row in rows:
        obs_like = {"features": row["features"]}
        action_index = int(row["action_index"])
        inputs.append(value_inputs(obs_like, action_index))
        targets.append(float(row["advantage_vs_rule"]))
        by_state[str(row["state_id"])].append(row)
    return (
        np.asarray(inputs, dtype=np.float32),
        np.asarray(targets, dtype=np.float32),
        [{"state_id": key, "rows": value} for key, value in by_state.items()],
    )


def ranking_accuracy(
    net: ValueNet, state_groups: list[dict], mean: np.ndarray, std: np.ndarray
) -> dict:
    correct = 0
    total = 0
    for group in state_groups:
        rows = group["rows"]
        obs_like = {"features": rows[0]["features"]}
        batch = np.stack(
            [value_inputs(obs_like, int(row["action_index"])) for row in rows],
            axis=0,
        )
        normalized = (batch - mean) / std
        with torch.no_grad():
            predicted = net(torch.from_numpy(normalized).float()).numpy()
        actual = [float(row["counterfactual_return"]) for row in rows]
        predicted_best = rows[int(np.argmax(predicted))]["action_index"]
        actual_best = rows[int(np.argmax(actual))]["action_index"]
        if predicted_best == actual_best:
            correct += 1
        total += 1
    return {
        "states": total,
        "predicted_best_matches_actual_best": correct,
        "ranking_accuracy": round(correct / max(1, total), 4),
    }


def evaluate_mse(
    net: ValueNet, x: np.ndarray, y: np.ndarray, mean: np.ndarray, std: np.ndarray
) -> float:
    normalized = (x - mean) / std
    with torch.no_grad():
        predicted = net(torch.from_numpy(normalized).float()).numpy()
    return round(float(np.mean((predicted - y) ** 2)), 4)


def save_value_policy(net: ValueNet, path: Path, metadata: dict) -> None:
    layers = []
    for module in net.net:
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
    path.write_text(
        json.dumps(
            {
                "input_dim": VALUE_FEATURE_DIM,
                "output_dim": 1,
                "action_names": ACTION_NAMES,
                "layers": layers,
                "metadata": metadata,
            },
            ensure_ascii=False,
        ),
        encoding="utf-8",
    )


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--train-data", type=Path, required=True)
    parser.add_argument("--val-data", type=Path, default=None)
    parser.add_argument("--out-dir", type=Path, required=True)
    parser.add_argument("--hidden", default="64,32")
    parser.add_argument("--epochs", type=int, default=80)
    parser.add_argument("--batch", type=int, default=64)
    parser.add_argument("--lr", type=float, default=1e-3)
    parser.add_argument("--weight-decay", type=float, default=1e-4)
    parser.add_argument("--seed", type=int, default=101)
    parser.add_argument("--tag", default="r63a_value_mlp")
    args = parser.parse_args()
    torch.set_num_threads(1)
    torch.manual_seed(args.seed)
    np.random.seed(args.seed)
    hidden = [int(item.strip()) for item in args.hidden.split(",") if item.strip()]
    train = json.loads(args.train_data.read_text(encoding="utf-8"))
    x_train, y_train, train_states = build_dataset(train["rows"])
    val = None
    x_val = y_val = None
    val_states = None
    if args.val_data is not None:
        val = json.loads(args.val_data.read_text(encoding="utf-8"))
        x_val, y_val, val_states = build_dataset(val["rows"])
    mean = x_train.mean(axis=0)
    std = x_train.std(axis=0)
    std = np.where(std < 1e-6, 1.0, std).astype(np.float32)
    x_train_n = (x_train - mean) / std
    x_tensor = torch.from_numpy(x_train_n).float()
    y_tensor = torch.from_numpy(y_train).float()
    net = ValueNet(hidden)
    optimizer = torch.optim.Adam(
        net.parameters(), lr=args.lr, weight_decay=args.weight_decay
    )
    loss_fn = nn.MSELoss()
    best_val = None
    best_state = None
    target_std = float(y_train.std() + 1e-6)
    # Simple baseline: predict training mean advantage.
    for epoch in range(args.epochs):
        permutation = torch.randperm(len(x_tensor))
        losses = []
        for start in range(0, len(x_tensor), args.batch):
            batch = permutation[start : start + args.batch]
            prediction = net(x_tensor[batch])
            loss = loss_fn(prediction, y_tensor[batch])
            optimizer.zero_grad(set_to_none=True)
            loss.backward()
            optimizer.step()
            losses.append(float(loss.item()))
        if x_val is not None and (epoch + 1) % 5 == 0:
            val_mse = evaluate_mse(net, x_val, y_val, mean, std)
            if best_val is None or val_mse < best_val:
                best_val = val_mse
                best_state = {
                    k: v.detach().clone() for k, v in net.state_dict().items()
                }
    if best_state is not None:
        net.load_state_dict(best_state)
    out_dir = args.out_dir.resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    weights_path = out_dir / f"value_{args.tag}.json"
    summary = {
        "schema": 1,
        "kind": "r63a_behavior_value_supervised",
        "tag": args.tag,
        "hidden": hidden,
        "input_dim": VALUE_FEATURE_DIM,
        "model_params": mlp_parameter_count(VALUE_FEATURE_DIM, hidden, 1),
        "epochs": args.epochs,
        "learning_rate": args.lr,
        "weight_decay": args.weight_decay,
        "seed": args.seed,
        "train": {
            "rows": int(len(x_train)),
            "states": len(train_states),
            "target_mean": round(float(y_train.mean()), 4),
            "target_std": round(float(y_train.std()), 4),
            "target_min": round(float(y_train.min()), 4),
            "target_max": round(float(y_train.max()), 4),
            "mse": evaluate_mse(net, x_train, y_train, mean, std),
            "mean_baseline_mse": round(float(target_std**2), 4),
            "ranking": ranking_accuracy(net, train_states, mean, std),
        },
        "normalization": {
            "mean": np.round(mean.astype(np.float64), 6).tolist(),
            "std": np.round(std.astype(np.float64), 6).tolist(),
        },
    }
    metadata = {
        "name": f"r63a_value_{args.tag}",
        "hidden": hidden,
        "normalization": summary["normalization"],
        "train_rows": summary["train"]["rows"],
    }
    if x_val is not None:
        summary["validation"] = {
            "rows": int(len(x_val)),
            "states": len(val_states),
            "mse": evaluate_mse(net, x_val, y_val, mean, std),
            "mean_baseline_mse": round(float(np.var(y_val)), 4),
            "ranking": ranking_accuracy(net, val_states, mean, std),
        }
    # Attach normalization to the exported value policy so eval can apply it.
    save_value_policy(net, weights_path, metadata)
    payload = json.loads(weights_path.read_text(encoding="utf-8"))
    payload["normalization"] = summary["normalization"]
    weights_path.write_text(json.dumps(payload, ensure_ascii=False), encoding="utf-8")
    summary["weights_path"] = str(weights_path)
    summary_path = out_dir / f"summary_{args.tag}.json"
    summary_path.write_text(
        json.dumps(summary, ensure_ascii=False, indent=2), encoding="utf-8"
    )
    print("BEHAVIOR_VALUE_TRAINED", summary_path, flush=True)
    print(json.dumps(summary, ensure_ascii=False), flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
