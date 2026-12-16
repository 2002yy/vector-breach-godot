"""R62-B offline movement behavior-cloning experiment (CPU torch + ONNX Runtime).

Trains simple baselines (majority action, no parameters) and two small MLPs on
self-play 8 Hz trajectories, splitting by complete match/seed (never by frame).
Reports top-1/top-5 action agreement, action/direction/speed distribution
divergence, model size, CPU torch and ONNX Runtime latency, and data demand.
Exports ONNX + GDScript-readable JSON weights. Does not download any external
dataset or model and does not claim human-like behavior from rule-AI labels.
"""

from __future__ import annotations

import argparse
import json
import math
import time
from pathlib import Path

import numpy as np
import torch
import torch.nn as nn
from torch.utils.data import DataLoader, TensorDataset

from move_schema import (
    ACTION_COUNT,
    DIRECTION_BINS,
    FEATURE_DIM,
    extract_features,
    load_jsonl,
    split_matches,
)

SEED = 20261216


def action_direction_bin(action: int) -> int:
    if action <= 0:
        return 0
    return 1 + ((action - 1) // 2)


def action_speed_bin(action: int) -> int:
    if action <= 0:
        return 0
    return 1 + ((action - 1) % 2)


def distribution_metrics(p: np.ndarray, q: np.ndarray) -> dict:
    p = np.asarray(p, dtype=np.float64)
    q = np.asarray(q, dtype=np.float64)
    eps = 1e-9
    p = p + eps
    q = q + eps
    p = p / p.sum()
    q = q / q.sum()
    kl = float(np.sum(p * np.log(p / q)))
    m = 0.5 * (p + q)
    js = float(0.5 * np.sum(p * np.log(p / m)) + 0.5 * np.sum(q * np.log(q / m)))
    l1 = float(np.sum(np.abs(p - q)))
    emd = float(np.sum(np.abs(np.cumsum(p - q)[:-1])))
    return {"kl": round(kl, 4), "js": round(js, 4), "l1": round(l1, 4), "emd": round(emd, 4)}


def compute_metrics(probabilities: np.ndarray, labels: np.ndarray) -> dict:
    probabilities = np.asarray(probabilities, dtype=np.float64)
    labels = np.asarray(labels, dtype=np.int64)
    count = len(labels)
    pred = np.argmax(probabilities, axis=1)
    top5 = np.argsort(-probabilities, axis=1)[:, :5]
    top1_acc = float(np.mean(pred == labels))
    top5_acc = float(np.mean(np.any(top5 == labels[:, None], axis=1)))
    p_true = np.bincount(labels, minlength=ACTION_COUNT) / max(count, 1)
    p_pred = np.bincount(pred, minlength=ACTION_COUNT) / max(count, 1)
    p_soft = probabilities.mean(axis=0)
    direction_true = np.zeros(DIRECTION_BINS + 1)
    direction_pred = np.zeros(DIRECTION_BINS + 1)
    speed_true = np.zeros(3)
    speed_pred = np.zeros(3)
    for action in range(ACTION_COUNT):
        direction_true[action_direction_bin(action)] += p_true[action]
        direction_pred[action_direction_bin(action)] += p_pred[action]
        speed_true[action_speed_bin(action)] += p_true[action]
        speed_pred[action_speed_bin(action)] += p_pred[action]
    result = {
        "samples": int(count),
        "top1": round(top1_acc, 4),
        "top5": round(top5_acc, 4),
        "action_distribution": distribution_metrics(p_true, p_pred),
        "soft_marginal_vs_true": distribution_metrics(p_true, p_soft),
        "direction_distribution": distribution_metrics(direction_true, direction_pred),
        "speed_distribution": distribution_metrics(speed_true, speed_pred),
        "stay_fraction_true": round(float(p_true[0]), 4),
        "stay_fraction_pred": round(float(p_pred[0]), 4),
        "true_action_counts": {str(i): int(round(p_true[i] * count)) for i in range(ACTION_COUNT) if p_true[i] > 0},
        "most_common_true": [
            {"action": int(i), "count": int(round(p_true[i] * count))}
            for i in sorted(range(ACTION_COUNT), key=lambda idx: -p_true[idx])[:8]
        ],
    }
    return result


def majority_baseline_metrics(train_labels: np.ndarray, test_labels: np.ndarray) -> dict:
    counts = np.bincount(train_labels, minlength=ACTION_COUNT).astype(np.float64)
    probs = counts / max(counts.sum(), 1.0)
    probabilities = np.tile(probs, (len(test_labels), 1))
    metrics = compute_metrics(probabilities, test_labels)
    metrics["params"] = 0
    metrics["majority_action"] = int(np.argmax(counts))
    return metrics


class MLP(nn.Module):
    def __init__(self, input_dim: int, hidden: list[int], output_dim: int) -> None:
        super().__init__()
        dims = [input_dim] + list(hidden) + [output_dim]
        layers: list[nn.Module] = []
        for index in range(len(dims) - 1):
            layers.append(nn.Linear(dims[index], dims[index + 1]))
            if index < len(dims) - 2:
                layers.append(nn.ReLU())
        self.net = nn.Sequential(*layers)

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        return self.net(x)

    def parameter_count(self) -> int:
        return sum(parameter.numel() for parameter in self.parameters())


def train_mlp(
    x_train: np.ndarray,
    y_train: np.ndarray,
    hidden: list[int],
    epochs: int,
    seed: int,
    batch_size: int = 512,
    learning_rate: float = 0.002,
) -> tuple[MLP, nn.Module, float]:
    torch.manual_seed(seed)
    np.random.seed(seed)
    model = MLP(FEATURE_DIM, hidden, ACTION_COUNT)
    optimizer = torch.optim.Adam(model.parameters(), lr=learning_rate, weight_decay=1e-4)
    criterion = nn.CrossEntropyLoss()
    x_tensor = torch.from_numpy(x_train.astype(np.float32))
    y_tensor = torch.from_numpy(y_train.astype(np.int64))
    loader = DataLoader(TensorDataset(x_tensor, y_tensor), batch_size=batch_size, shuffle=True, drop_last=False)
    began = time.perf_counter()
    model.train()
    for _epoch in range(epochs):
        for x_batch, y_batch in loader:
            optimizer.zero_grad(set_to_none=True)
            logits = model(x_batch)
            loss = criterion(logits, y_batch)
            loss.backward()
            optimizer.step()
    elapsed = time.perf_counter() - began
    model.eval()
    return model, criterion, elapsed


@torch.no_grad()
def predict_torch(model: MLP, x: np.ndarray, batch_size: int = 1024) -> np.ndarray:
    model.eval()
    outputs = []
    for start in range(0, len(x), batch_size):
        batch = torch.from_numpy(x[start:start + batch_size].astype(np.float32))
        logits = model(batch)
        outputs.append(torch.softmax(logits, dim=1).cpu().numpy())
    return np.concatenate(outputs, axis=0)


def measure_torch_latency(model: MLP, batch_size: int, iterations: int = 200) -> dict:
    sample = torch.randn(batch_size, FEATURE_DIM, dtype=torch.float32)
    model.eval()
    with torch.no_grad():
        for _ in range(20):
            model(sample)
        samples = []
        for _ in range(iterations):
            began = time.perf_counter()
            model(sample)
            samples.append((time.perf_counter() - began) * 1000.0)
    return latency_stats(samples)


def latency_stats(samples: list[float]) -> dict:
    array = np.asarray(samples, dtype=np.float64)
    return {
        "median_ms": round(float(np.median(array)), 4),
        "p95_ms": round(float(np.percentile(array, 95)), 4),
    }


def export_onnx_and_measure(
    model: MLP,
    path: Path,
    test_x_raw: np.ndarray,
    mean: np.ndarray,
    std: np.ndarray,
) -> dict:
    import onnxruntime as ort

    from mini_onnx import write_mlp_onnx

    model.eval()
    linear_layers = [module for module in model.net if isinstance(module, nn.Linear)]
    layers = [
        (
            layer.weight.detach().cpu().numpy().astype(np.float64),
            layer.bias.detach().cpu().numpy().astype(np.float64),
        )
        for layer in linear_layers
    ]
    # Fold input standardization into the first layer so ONNX consumes raw
    # legal feature vectors exactly like the GDScript policy (which applies
    # mean/std itself).
    weight0, bias0 = layers[0]
    std_safe = np.where(np.abs(std) < 1e-6, 1.0, std)
    weight0_folded = weight0 / std_safe[None, :]
    bias0_folded = bias0 - weight0_folded @ mean
    layers[0] = (weight0_folded, bias0_folded)
    write_mlp_onnx(layers, FEATURE_DIM, ACTION_COUNT, path)
    session = ort.InferenceSession(str(path), providers=["CPUExecutionProvider"])
    sample_raw = test_x_raw[: min(len(test_x_raw), 256), :].astype(np.float32)
    sample_norm = ((sample_raw.astype(np.float64) - mean) / std_safe).astype(np.float32)
    torch_probs = predict_torch(model, sample_norm)
    onnx_logits = session.run(["logits"], {"features": sample_raw})[0]
    onnx_probs = np.exp(onnx_logits - onnx_logits.max(axis=1, keepdims=True))
    onnx_probs = onnx_probs / onnx_probs.sum(axis=1, keepdims=True)
    parity = float(np.max(np.abs(torch_probs - onnx_probs)))
    timings = {}
    for batch_size in [1, 5, 10, 64]:
        batch = np.random.default_rng(SEED).normal(size=(batch_size, FEATURE_DIM)).astype(np.float32)
        for _ in range(20):
            session.run(["logits"], {"features": batch})
        samples = []
        for _ in range(200):
            began = time.perf_counter()
            session.run(["logits"], {"features": batch})
            samples.append((time.perf_counter() - began) * 1000.0)
        timings[str(batch_size)] = latency_stats(samples)
    return {
        "path": str(path),
        "bytes": path.stat().st_size,
        "max_abs_probability_diff_vs_torch": round(parity, 7),
        "latency_ms": timings,
    }


def export_weights_json(
    model: MLP,
    mean: np.ndarray,
    std: np.ndarray,
    path: Path,
    metadata: dict,
) -> dict:
    layers = []
    linear_layers = [module for module in model.net if isinstance(module, nn.Linear)]
    for layer in linear_layers:
        weight = layer.weight.detach().cpu().numpy()
        bias = layer.bias.detach().cpu().numpy()
        layers.append({
            "weight": np.round(weight, 6).tolist(),
            "bias": np.round(bias, 6).tolist(),
        })
    payload = {
        "format": "mlp_v1",
        "input_dim": FEATURE_DIM,
        "output_dim": ACTION_COUNT,
        "activation": "relu",
        "normalization": {
            "mean": np.round(mean, 6).tolist(),
            "std": np.round(std, 6).tolist(),
        },
        "layers": layers,
        "feature_spec": "move_legal_v1",
        "action_space": "16dir_x_2speed_plus_stay",
        "action_count": ACTION_COUNT,
        "metadata": metadata,
    }
    path.write_text(json.dumps(payload, separators=(",", ":")), encoding="utf-8")
    return {"path": str(path), "bytes": path.stat().st_size, "params": model.parameter_count()}


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--data-dir", required=True)
    parser.add_argument("--out-dir", required=True)
    parser.add_argument("--test-match", default="")
    parser.add_argument("--epochs", type=int, default=40)
    parser.add_argument("--data-requirement-epochs", type=int, default=25)
    args = parser.parse_args()
    torch.set_num_threads(max(1, min(8, torch.get_num_threads())))
    data_dir = Path(args.data_dir).resolve()
    out_dir = Path(args.out_dir).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    records = []
    files = sorted(data_dir.glob("*.jsonl"))
    if not files:
        raise SystemExit(f"no .jsonl datasets in {data_dir}")
    per_file = {}
    for path in files:
        loaded = load_jsonl(path)
        per_file[path.name] = len(loaded)
        records.extend(loaded)
    test_matches = {args.test_match} if args.test_match else None
    train_records, test_records, match_ids = split_matches(records, test_matches)
    x_train_raw = np.asarray([extract_features(record) for record in train_records], dtype=np.float64)
    y_train = np.asarray([int(record["intent"]["action"]) for record in train_records], dtype=np.int64)
    x_test_raw = np.asarray([extract_features(record) for record in test_records], dtype=np.float64)
    y_test = np.asarray([int(record["intent"]["action"]) for record in test_records], dtype=np.int64)
    mean = x_train_raw.mean(axis=0)
    std = x_train_raw.std(axis=0)
    std = np.where(std < 1e-4, 1.0, std)
    x_train = (x_train_raw - mean) / std
    x_test = (x_test_raw - mean) / std

    summary: dict = {
        "kind": "r62b_move_offline",
        "device": "cpu",
        "torch_version": torch.__version__,
        "threads": torch.get_num_threads(),
        "feature_dim": FEATURE_DIM,
        "action_count": ACTION_COUNT,
        "votes": {"files": per_file, "records": len(records), "matches": match_ids},
        "split": {
            "train_matches": sorted({str(r["match_id"]) for r in train_records}),
            "test_matches": sorted({str(r["match_id"]) for r in test_records}),
            "train_samples": len(train_records),
            "test_samples": len(test_records),
            "train_rounds": sorted({f"{r['match_id']}:r{r['round']}" for r in train_records}),
            "test_rounds": sorted({f"{r['match_id']}:r{r['round']}" for r in test_records}),
        },
        "models": {},
        "data_requirement": {},
    }
    summary["models"]["majority_baseline"] = majority_baseline_metrics(y_train, y_test)

    architectures = {"small_mlp": [96, 96], "medium_mlp": [256, 192]}
    trained_models: dict[str, tuple[MLP, dict]] = {}
    for name, hidden in architectures.items():
        model, _criterion, elapsed = train_mlp(x_train, y_train, hidden, args.epochs, SEED)
        probabilities = predict_torch(model, x_test)
        metrics = compute_metrics(probabilities, y_test)
        metrics["params"] = model.parameter_count()
        metrics["hidden"] = hidden
        metrics["train_seconds"] = round(elapsed, 2)
        metrics["torch_latency_ms"] = {
            str(batch): measure_torch_latency(model, batch) for batch in [1, 5, 10, 64]
        }
        metadata = {
            "name": name, "hidden": hidden, "params": model.parameter_count(),
            "epochs": args.epochs, "train_samples": len(train_records),
            "train_matches": summary["split"]["train_matches"],
            "test_matches": summary["split"]["test_matches"],
            "test_top1": metrics["top1"], "test_top5": metrics["top5"],
            "seed": SEED, "feature_spec": "move_legal_v1",
        }
        weights_info = export_weights_json(model, mean, std, out_dir / f"model_{name}.json", metadata)
        metrics["weights_json"] = weights_info
        onnx_path = out_dir / f"model_{name}.onnx"
        metrics["onnx"] = export_onnx_and_measure(model, onnx_path, x_test_raw, mean, std)
        summary["models"][name] = metrics
        trained_models[name] = (model, metadata)
        print(
            f"[r62b] {name}: params={metrics['params']} top1={metrics['top1']} "
            f"top5={metrics['top5']} train_s={metrics['train_seconds']} "
            f"json_kb={weights_info['bytes']/1024:.1f} onnx_kb={metrics['onnx']['bytes']/1024:.1f}",
            flush=True,
        )

    # Data requirement: smallest architecture trained on one train match vs full train set.
    train_match_ids = sorted({str(r["match_id"]) for r in train_records})
    if len(train_match_ids) >= 2:
        single_match = train_match_ids[0]
        mask = np.asarray([str(r["match_id"]) == single_match for r in train_records], dtype=bool)
        if mask.sum() > 0:
            model_one, _criterion, elapsed_one = train_mlp(
                x_train[mask], y_train[mask], architectures["small_mlp"],
                args.data_requirement_epochs, SEED,
            )
            metrics_one = compute_metrics(predict_torch(model_one, x_test), y_test)
            summary["data_requirement"]["small_mlp_one_match"] = {
                "train_match": single_match,
                "train_samples": int(mask.sum()),
                "epochs": args.data_requirement_epochs,
                "top1": metrics_one["top1"],
                "top5": metrics_one["top5"],
                "params": model_one.parameter_count(),
                "train_seconds": round(elapsed_one, 2),
            }
            summary["data_requirement"]["small_mlp_full_train"] = {
                "train_samples": len(train_records),
                "epochs": args.epochs,
                "top1": summary["models"]["small_mlp"]["top1"],
                "top5": summary["models"]["small_mlp"]["top5"],
            }
            print(
                "[r62b] data_requirement: one_match="
                f"{summary['data_requirement']['small_mlp_one_match']}",
                flush=True,
            )

    best_mlp_top1 = max(
        summary["models"]["small_mlp"]["top1"],
        summary["models"]["medium_mlp"]["top1"],
    )
    small_top1 = summary["models"]["small_mlp"]["top1"]
    medium_top1 = summary["models"]["medium_mlp"]["top1"]
    summary["transformer_decision"] = {
        "attempted": False,
        "best_mlp_top1": best_mlp_top1,
        "criterion": "attempt <=500k transformer only if simple MLP is insufficient (best top1 < 0.60 or medium improves >0.03 while top1 < 0.75)",
        "reason": (
            "MLP sufficient; transformer skipped"
            if not (best_mlp_top1 < 0.60 or (medium_top1 - small_top1 > 0.03 and best_mlp_top1 < 0.75))
            else "MLP insufficient by predeclared criterion; transformer would be attempted next"
        ),
    }
    summary["decision"] = {
        "offline_learning_works": bool(
            summary["models"]["small_mlp"]["top1"] > summary["models"]["majority_baseline"]["top1"] + 0.10
            and summary["models"]["small_mlp"]["top5"] >= 0.80
        ),
        "rule_ai_distillation_not_human_like": True,
    }
    summary_path = out_dir / "offline_summary.json"
    summary_path.write_text(json.dumps(summary, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"[r62b] summary written to {summary_path}", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
