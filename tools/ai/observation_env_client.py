"""Line-JSON TCP client for ObservationBehaviorEnv (R64-A P0)."""

from __future__ import annotations

import json
import socket
import time
from typing import Any

FEATURE_DIM = 24
OBSERVATION_SCENARIOS = [
    "corridor_flank",
    "open_flank",
    "junction_cross",
    "memory_fresh",
    "memory_stale",
    "rear_flank",
    "idle_watch",
    "cover_peek",
    "random_mix",
]
OBSERVATION_CONTROLS = [
    "rule_default",
    "rule_no_scan",
    "rule_calm",
    "rule_alert",
    "natural_calm",
    "natural_balanced",
    "natural_vigilant",
]


class ObservationEnvClient:
    def __init__(
        self, host: str = "127.0.0.1", port: int = 45874, timeout: float = 30.0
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
            raise ConnectionError("observation env server closed connection")
        response = json.loads(line.decode("utf-8"))
        if not response.get("ok", False):
            raise RuntimeError(f"observation env error: {response}")
        return response

    def reset(
        self,
        seed: int = 0,
        scenario: str = "",
        control: str = "rule_default",
    ) -> tuple[dict[str, Any], dict[str, Any]]:
        response = self.request(
            {
                "cmd": "reset",
                "seed": int(seed),
                "scenario": str(scenario),
                "control": str(control),
            }
        )
        return response["observation"], dict(response.get("info", {}))

    def step(
        self, yaw: float | None = None
    ) -> tuple[dict[str, Any], float, bool, bool, dict[str, Any]]:
        payload: dict[str, Any] = {"cmd": "step"}
        if yaw is not None:
            payload["yaw"] = float(yaw)
        response = self.request(payload)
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

    def __enter__(self) -> "ObservationEnvClient":
        return self

    def __exit__(self, *_: object) -> None:
        self.close()


def connect_with_retry(
    port: int, host: str = "127.0.0.1", timeout: float = 45.0
) -> ObservationEnvClient:
    deadline = time.time() + timeout
    last_error: Exception | None = None
    while time.time() < deadline:
        try:
            return ObservationEnvClient(host, port)
        except OSError as exc:
            last_error = exc
            time.sleep(0.2)
    raise TimeoutError(f"observation env server did not listen on {port}: {last_error}")


if __name__ == "__main__":
    print("ObservationEnvClient ready; scenarios", len(OBSERVATION_SCENARIOS))
