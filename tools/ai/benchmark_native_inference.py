"""R62-F P3 native ONNX Runtime inference vs GDScript benchmark harness.

Exports a 102-dim policy JSON to ONNX (folded observation normalization),
verifies NumPy/ONNX parity, measures single-thread CPU ONNX Runtime latency and
runs the same real-map tasks/seeds as benchmark_gs_policy_102.gd end-to-end
(RealMapTrainingEnv TCP step + feature extraction + native ONNX forward).
Experimental only; no formal AI/runtime replacement.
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

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "authoring"))
sys.path.insert(0, str(ROOT / "tools" / "ai"))

from heavy_run_lock import HeavyRunLock  # noqa: E402
from mini_onnx import write_mlp_onnx  # noqa: E402
from move_schema import extract_training_features  # noqa: E402
from real_map_env_client import connect_with_retry  # noqa: E402

GODOT_EXE = r"D:\Godot\4.7.1\Godot_v4.7.1-stable_win64_console.exe"
TASKS = [
    ("L4", "gatehouse", 50000),
    ("L5", "mirage-classic-local", 50000),
    ("L6", "mirage-classic-local", 50000),
    ("L7", "mirage-classic-local", 50000),
]


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def load_policy(path: Path) -> dict:
    data = json.loads(path.read_text(encoding="utf-8"))
    input_dim = int(data.get("input_dim", 0))
    if input_dim != 102:
        raise ValueError(f"expected 102-dim policy, got {input_dim}")
    layers = []
    for layer in data["layers"]:
        layers.append(
            (
                np.asarray(layer["weight"], dtype=np.float32),
                np.asarray(layer["bias"], dtype=np.float32),
            )
        )
    mean = np.asarray(data["normalization"]["mean"], dtype=np.float32)
    std = np.asarray(data["normalization"]["std"], dtype=np.float32)
    std = np.where(np.abs(std) < 1e-6, 1.0, std).astype(np.float32)
    return {
        "input_dim": input_dim,
        "mean": mean,
        "std": std,
        "layers": layers,
        "raw": data,
    }


def numpy_logits(policy: dict, raw: np.ndarray) -> np.ndarray:
    x = (np.asarray(raw, dtype=np.float32) - policy["mean"]) / policy["std"]
    for index, (weight, bias) in enumerate(policy["layers"]):
        x = x @ weight.T + bias
        if index < len(policy["layers"]) - 1:
            x = np.maximum(x, 0.0)
    return x


def export_onnx(policy: dict, path: Path) -> dict:
    first_weight, first_bias = policy["layers"][0]
    folded_weight = first_weight / policy["std"][None, :]
    folded_bias = first_bias - folded_weight @ policy["mean"]
    layers = [(folded_weight, folded_bias)] + policy["layers"][1:]
    write_mlp_onnx(layers, policy["input_dim"], 33, path)
    return {"path": str(path), "bytes": path.stat().st_size}


def percentile(values: list[float], fraction: float) -> float:
    if not values:
        return 0.0
    ordered = sorted(values)
    index = min(len(ordered) - 1, max(0, int((len(ordered) - 1) * fraction)))
    return float(ordered[index])


def latency_stats(samples_ms: list[float]) -> dict:
    return {
        "runs": len(samples_ms),
        "mean_ms": round(float(np.mean(samples_ms)), 4) if samples_ms else 0.0,
        "p50_ms": round(percentile(samples_ms, 0.5), 4),
        "p95_ms": round(percentile(samples_ms, 0.95), 4),
        "p99_ms": round(percentile(samples_ms, 0.99), 4),
    }


def benchmark_onnx(policy: dict, onnx_path: Path) -> tuple[object, dict, dict]:
    try:
        import onnxruntime as ort
    except ImportError as exc:  # pragma: no cover
        raise SystemExit(f"onnxruntime unavailable: {exc}") from exc
    options = ort.SessionOptions()
    options.intra_op_num_threads = 1
    options.inter_op_num_threads = 1
    create_began = time.perf_counter()
    session = ort.InferenceSession(
        str(onnx_path), sess_options=options, providers=["CPUExecutionProvider"]
    )
    session_create_ms = (time.perf_counter() - create_began) * 1000.0
    rng = np.random.default_rng(20261216)
    sample = rng.random((5, 102), dtype=np.float32)
    expected = numpy_logits(policy, sample)
    actual = session.run(["logits"], {"features": sample})[0]
    parity = {
        "max_abs_logit_diff": round(float(np.max(np.abs(expected - actual))), 7),
        "argmax_match": int(
            np.sum(np.argmax(expected, axis=1) == np.argmax(actual, axis=1))
        ),
        "samples": 5,
    }
    latencies = {}
    synthetic = rng.random((10, 102), dtype=np.float32)
    for batch_size in (1, 5, 10):
        batch = synthetic[:batch_size]
        for _warmup in range(50):
            session.run(["logits"], {"features": batch})
        samples_ms = []
        reps = 500 if batch_size == 1 else 200
        for _rep in range(reps):
            began = time.perf_counter()
            session.run(["logits"], {"features": batch})
            samples_ms.append((time.perf_counter() - began) * 1000.0)
        latencies[str(batch_size)] = latency_stats(samples_ms)
    # Per-row amortized latency for batch 10 (GDScript probe times batch total).
    latencies["batch_total_10_rows"] = latencies["10"]
    info = {
        "onnxruntime_version": ort.__version__,
        "session_create_ms": round(session_create_ms, 3),
        "providers": session.get_providers(),
        "intra_op_threads": 1,
        "inter_op_threads": 1,
        "parity": parity,
    }
    return session, latencies, info


def run_e2e(client, session) -> dict:
    rows = []
    total_steps = 0
    total_wall = 0.0
    total_env = 0.0
    total_infer = 0.0
    for level, map_id, seed in TASKS:
        reset_began = time.perf_counter()
        obs, info = client.reset(
            seed=seed, mode="fast", level=level, map_id=map_id, nav_mode="hybrid"
        )
        reset_ms = (time.perf_counter() - reset_began) * 1000.0
        done = False
        success = False
        steps = 0
        episode_infer = 0.0
        episode_began = time.perf_counter()
        last_info = info
        while not done and steps < 650:
            features = obs.reshape(1, -1)
            infer_began = time.perf_counter()
            logits = session.run(["logits"], {"features": features})[0]
            action = int(np.argmax(logits[0]))
            elapsed_infer = time.perf_counter() - infer_began
            episode_infer += elapsed_infer
            total_infer += elapsed_infer
            step_began = time.perf_counter()
            obs, _reward, terminated, truncated, last_info = client.step(action)
            total_env += time.perf_counter() - step_began
            steps += 1
            total_steps += 1
            done = terminated or truncated
            success = bool(terminated)
        episode_wall = time.perf_counter() - episode_began
        total_wall += episode_wall
        rows.append(
            {
                "level": level,
                "map_id": map_id,
                "seed": seed,
                "success": success,
                "steps": steps,
                "wall_seconds": round(episode_wall, 4),
                "steps_per_real_second": round(steps / max(episode_wall, 1e-6), 1),
                "reset_ms": round(reset_ms, 2),
                "mean_policy_ms_per_step": round(
                    episode_infer * 1000.0 / max(1, steps), 4
                ),
                "last_info": {
                    "waypoint_index": last_info.get("waypoint_index", -1),
                    "waypoints_total": last_info.get("waypoints_total", 0),
                    "distance_to_goal": last_info.get("distance_to_goal", -1.0),
                },
            }
        )
    return {
        "tasks": rows,
        "e2e": {
            "env_steps": total_steps,
            "env_steps_per_real_second": round(total_steps / max(total_wall, 1e-6), 1),
            "inference_ms_per_step": round(
                total_infer * 1000.0 / max(1, total_steps), 4
            ),
            "client_env_step_ms_per_step": round(
                total_env * 1000.0 / max(1, total_steps), 4
            ),
            "wall_seconds": round(total_wall, 3),
        },
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--policy", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--onnx", type=Path, required=True)
    parser.add_argument("--gs-report", type=Path, default=None)
    parser.add_argument("--tag", default="r62f-native-inference")
    args = parser.parse_args()
    policy_path = args.policy.resolve()
    out = args.out.resolve()
    out.parent.mkdir(parents=True, exist_ok=True)
    onnx_path = args.onnx.resolve()
    onnx_path.parent.mkdir(parents=True, exist_ok=True)
    policy = load_policy(policy_path)
    onnx_info = export_onnx(policy, onnx_path)
    session, latencies, ort_info = benchmark_onnx(policy, onnx_path)
    port = free_port()
    log_path = out.with_suffix(".server.log")
    lock = HeavyRunLock(
        task=f"{args.tag}-lock", project=str(ROOT), need_gb=2.5, timeout_s=900
    )
    if not lock.acquire():
        return 2
    log_file = log_path.open("w", encoding="utf-8")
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
        client = connect_with_retry(port, timeout=60)
        e2e = run_e2e(client, session)
        client.close()
        result = {
            "kind": "r62f_native_inference",
            "policy": str(policy_path),
            "onnx": onnx_info,
            "onnxruntime": ort_info,
            "inference_batches": latencies,
            "tasks": e2e["tasks"],
            "e2e": e2e["e2e"],
        }
        if args.gs_report and args.gs_report.exists():
            gs = json.loads(args.gs_report.read_text(encoding="utf-8"))
            sample = gs.get("feature_sample", {})
            legal = sample.get("legal", {})
            gs_features = sample.get("features", [])
            py_features = extract_training_features(legal) if legal else []
            if py_features and gs_features:
                result["feature_parity"] = {
                    "dim": len(py_features),
                    "max_abs_diff": round(
                        float(
                            np.max(
                                np.abs(
                                    np.asarray(py_features, dtype=np.float64)
                                    - np.asarray(gs_features, dtype=np.float64)
                                )
                            )
                        ),
                        8,
                    ),
                }
            result["gs_e2e"] = gs.get("e2e", {})
            result["gs_inference_batches"] = gs.get("inference_batches", {})
        out.write_text(
            json.dumps(result, ensure_ascii=False, indent=2), encoding="utf-8"
        )
        print(
            "NATIVE_INFERENCE_OK",
            json.dumps(
                {
                    "onnx_parity": ort_info["parity"],
                    "onnx_batch1_ms": latencies["1"]["p50_ms"],
                    "onnx_e2e": e2e["e2e"],
                    "feature_parity": result.get("feature_parity"),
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
