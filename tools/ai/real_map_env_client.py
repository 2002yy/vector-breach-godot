"""Gymnasium-style Python client for RealMapTrainingEnv (R62-F).

Returns the 102-dim training feature vector from move_schema
(extract_training_features) and preserves legal observation in last_legal.
No new dependency; same line-JSON TCP protocol as R62-C/D.
"""

from __future__ import annotations

import json
import socket
import time
from typing import Any

import numpy as np

from move_schema import TRAINING_FEATURE_DIM, extract_training_features


class RealMapEnvClient:
    def __init__(
        self, host: str = "127.0.0.1", port: int = 45872, timeout: float = 30.0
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
            raise ConnectionError("real map env server closed connection")
        response = json.loads(line.decode("utf-8"))
        if not response.get("ok", False):
            raise RuntimeError(f"real map env error: {response}")
        return response

    def reset(
        self,
        seed: int = 0,
        mode: str = "fast",
        step_frames: int = 8,
        level: str = "L5",
        map_id: str = "",
        nav_mode: str = "hybrid",
        layout: str = "legacy",
        rule_mode: str = "legacy",
    ) -> tuple[np.ndarray, dict]:
        response = self.request(
            {
                "cmd": "reset",
                "seed": int(seed),
                "mode": mode,
                "level": str(level),
                "map_id": str(map_id),
                "nav_mode": str(nav_mode),
                "layout": str(layout),
                "rule_mode": str(rule_mode),
            }
        )
        self.last_legal = response["observation"]
        self.step_frames = int(step_frames)
        self.level = str(level)
        self.map_id = str(map_id)
        self.nav_mode = str(nav_mode)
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

    def __enter__(self) -> "RealMapEnvClient":
        return self

    def __exit__(self, *_: object) -> None:
        self.close()


def connect_with_retry(
    port: int, host: str = "127.0.0.1", timeout: float = 45.0
) -> RealMapEnvClient:
    deadline = time.time() + timeout
    last_error: Exception | None = None
    while time.time() < deadline:
        try:
            return RealMapEnvClient(host, port)
        except OSError as exc:
            last_error = exc
            time.sleep(0.2)
    raise TimeoutError(f"real map env server did not listen on {port}: {last_error}")


if __name__ == "__main__":
    print("RealMapEnvClient ready; feature dim", TRAINING_FEATURE_DIM)
