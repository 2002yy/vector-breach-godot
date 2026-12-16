"""Gymnasium-style Python client for the Godot MovementTrainingEnv (R62-C/D).

No new dependency is required: the interface follows Gymnasium's
reset(seed, options) -> (obs, info) and step(action) -> (obs, reward,
terminated, truncated, info) convention, with observation as the 102-dim
training feature vector (R62-B 94 legal features + 8 obstacle-probe distances)
from tools/ai/move_schema.py.
"""

from __future__ import annotations

import json
import socket
import time
from typing import Any

import numpy as np

from move_schema import TRAINING_FEATURE_DIM, extract_training_features


class MovementEnvClient:
    def __init__(
        self, host: str = "127.0.0.1", port: int = 45871, timeout: float = 20.0
    ) -> None:
        self.host = host
        self.port = port
        self._socket = socket.create_connection((host, port), timeout=timeout)
        self._socket.settimeout(timeout)
        self._file = self._socket.makefile("rwb")
        self.last_legal: dict[str, Any] = {}
        self.action_size = 33

    def request(self, payload: dict[str, Any]) -> dict[str, Any]:
        raw = (json.dumps(payload, separators=(",", ":")) + "\n").encode("utf-8")
        self._file.write(raw)
        self._file.flush()
        line = self._file.readline()
        if not line:
            raise ConnectionError("movement env server closed connection")
        response = json.loads(line.decode("utf-8"))
        if not response.get("ok", False):
            raise RuntimeError(f"movement env error: {response}")
        return response

    def reset(
        self,
        seed: int = 0,
        mode: str = "fast",
        step_frames: int = 8,
        level: str = "r62c",
    ) -> tuple[np.ndarray, dict]:
        response = self.request(
            {
                "cmd": "reset",
                "seed": int(seed),
                "mode": mode,
                "level": str(level),
            }
        )
        self.last_legal = response["observation"]
        self.step_frames = int(step_frames)
        self.level = str(level)
        info = dict(response.get("info", {}))
        return (
            np.asarray(extract_training_features(self.last_legal), dtype=np.float32),
            info,
        )

    def step(
        self, action: int, frames: int | None = None
    ) -> tuple[np.ndarray, float, bool, bool, dict]:
        response = self.request(
            {
                "cmd": "step",
                "action": int(action),
                "frames": int(self.step_frames if frames is None else frames),
            }
        )
        self.last_legal = response["observation"]
        info = dict(response.get("info", {}))
        info["legal"] = self.last_legal
        return (
            np.asarray(extract_training_features(self.last_legal), dtype=np.float32),
            float(response.get("reward", 0.0)),
            bool(response.get("terminated", False)),
            bool(response.get("truncated", False)),
            info,
        )

    def raw_step(self, action: int, frames: int = 8) -> dict[str, Any]:
        return self.request(
            {"cmd": "step", "action": int(action), "frames": int(frames)}
        )

    def close(self) -> None:
        try:
            if self._socket.fileno() >= 0:
                self.request({"cmd": "close"})
        except Exception:
            pass
        try:
            self._file.close()
        except Exception:
            pass
        try:
            self._socket.close()
        except Exception:
            pass

    def __enter__(self) -> "MovementEnvClient":
        return self

    def __exit__(self, *_: object) -> None:
        self.close()


def connect_with_retry(
    port: int, host: str = "127.0.0.1", timeout: float = 30.0
) -> MovementEnvClient:
    deadline = time.time() + timeout
    last_error: Exception | None = None
    while time.time() < deadline:
        try:
            return MovementEnvClient(host, port)
        except OSError as exc:
            last_error = exc
            time.sleep(0.2)
    raise TimeoutError(f"movement env server did not listen on {port}: {last_error}")


if __name__ == "__main__":
    print("MovementEnvClient ready; feature dim", TRAINING_FEATURE_DIM)
