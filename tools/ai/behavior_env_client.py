"""Line-JSON TCP client for BehaviorSelectionEnv (R62-G P2).

Observations are plain dictionaries with a 40-dim feature vector, legal-action
mask over BotDecision.ACTIONS, existing rule candidate action and metrics.
No new dependency required.
"""

from __future__ import annotations

import json
import socket
import time
from typing import Any

ACTION_NAMES = [
    "objective",
    "engage",
    "support",
    "reload",
    "retreat",
    "save",
    "investigate",
    "hold",
]
FEATURE_DIM = 40
HISTORY_DIM = 8
TASK_MODES = ["objective", "scenario"]


class BehaviorEnvClient:
    def __init__(
        self, host: str = "127.0.0.1", port: int = 45873, timeout: float = 30.0
    ) -> None:
        self.host = host
        self.port = port
        self._socket = socket.create_connection((host, port), timeout=timeout)
        self._socket.settimeout(timeout)
        self._file = self._socket.makefile("rwb")

    def request(self, payload: dict[str, Any]) -> dict[str, Any]:
        raw = (json.dumps(payload, separators=(",", ":")) + "\n").encode("utf-8")
        self._file.write(raw)
        self._file.flush()
        line = self._file.readline()
        if not line:
            raise ConnectionError("behavior env server closed connection")
        response = json.loads(line.decode("utf-8"))
        if not response.get("ok", False):
            raise RuntimeError(f"behavior env error: {response}")
        return response

    def reset(
        self,
        seed: int = 0,
        scenario: str = "",
        map_id: str = "",
        task_mode: str = "",
    ) -> tuple[dict[str, Any], dict[str, Any]]:
        response = self.request(
            {
                "cmd": "reset",
                "seed": int(seed),
                "scenario": str(scenario),
                "map_id": str(map_id),
                "task_mode": str(task_mode),
            }
        )
        return response["observation"], dict(response.get("info", {}))

    def step(
        self, action_index: int
    ) -> tuple[dict[str, Any], float, bool, bool, dict[str, Any]]:
        response = self.request({"cmd": "step", "action": int(action_index)})
        return (
            response["observation"],
            float(response.get("reward", 0.0)),
            bool(response.get("terminated", False)),
            bool(response.get("truncated", False)),
            dict(response.get("info", {})),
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

    def __enter__(self) -> "BehaviorEnvClient":
        return self

    def __exit__(self, *_: object) -> None:
        self.close()


def connect_with_retry(
    port: int, host: str = "127.0.0.1", timeout: float = 45.0
) -> BehaviorEnvClient:
    deadline = time.time() + timeout
    last_error: Exception | None = None
    while time.time() < deadline:
        try:
            return BehaviorEnvClient(host, port)
        except OSError as exc:
            last_error = exc
            time.sleep(0.2)
    raise TimeoutError(f"behavior env server did not listen on {port}: {last_error}")


if __name__ == "__main__":
    print("BehaviorEnvClient ready; actions", len(ACTION_NAMES), "dim", FEATURE_DIM)
