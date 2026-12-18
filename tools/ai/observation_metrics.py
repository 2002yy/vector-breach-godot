"""R64-A P0 observation-behavior evaluation metrics.

Pure functions over ObservationBehaviorEnv step info rows:
- view smoothness (yaw rate/acceleration/jerk, direction reversals, fixation);
- scan naturalness (dominant-frequency periodicity, gaze coverage/entropy,
  path-facing vs side/wide attention allocation);
- memory/freshness attention response (latency, holding, angular error);
- threat detection under FOV/LOS limits (detection rate, latency, alert exposure).
"""

from __future__ import annotations

import math

import numpy as np

YAW_BIN_COUNT = 12
FIXATION_RATE_THRESHOLD = 0.08
ATTENTION_ACQUIRE_RADIANS = math.radians(15.0)
ATTENTION_HOLD_RADIANS = math.radians(20.0)
ALERT_EXPOSURE_TOLERANCE = 0.5


def _stats(values: list[float]) -> dict:
    if not values:
        return {"n": 0, "mean": 0.0, "p90": 0.0, "max": 0.0}
    arr = np.asarray(values, dtype=np.float64)
    ordered = np.sort(arr)
    p90_index = min(len(ordered) - 1, max(0, int(round((len(ordered) - 1) * 0.9))))
    return {
        "n": len(values),
        "mean": round(float(arr.mean()), 4),
        "p90": round(float(ordered[p90_index]), 4),
        "max": round(float(arr.max()), 4),
    }


def _wrap_angle(value: float) -> float:
    return float((value + math.pi) % (2.0 * math.pi) - math.pi)


def view_smoothness(rows: list[dict], dt: float = 0.1) -> dict:
    rates = [float(row.get("yaw_rate", 0.0)) for row in rows[1:]]
    if len(rates) < 2:
        return {
            "duration": round(float(rows[-1].get("sim_time", 0.0)), 3) if rows else 0.0,
            "mean_abs_turn_rate": 0.0,
            "p90_abs_turn_rate": 0.0,
            "max_abs_turn_rate": 0.0,
            "mean_abs_turn_accel": 0.0,
            "mean_abs_turn_jerk": 0.0,
            "direction_reversals_per_second": 0.0,
            "fixation_fraction": 0.0,
            "fixation_segments": 0,
            "mean_fixation_seconds": 0.0,
            "longest_fixation_seconds": 0.0,
            "periodicity": 0.0,
            "dominant_frequency_hz": 0.0,
        }
    rate_arr = np.asarray(rates, dtype=np.float64)
    accel = np.diff(rate_arr) / dt if len(rate_arr) > 1 else np.zeros(0)
    jerk = np.diff(accel) / dt if len(accel) > 1 else np.zeros(0)
    abs_rates = np.abs(rate_arr)
    duration = max(dt * len(rate_arr), 1e-6)
    reversals = 0
    for index in range(1, len(rate_arr)):
        if abs(rate_arr[index]) > 0.05 and abs(rate_arr[index - 1]) > 0.05:
            if rate_arr[index] * rate_arr[index - 1] < 0.0:
                reversals += 1
    centered = rate_arr - float(rate_arr.mean())
    periodicity = 0.0
    dominant_hz = 0.0
    if float(np.std(centered)) > 1e-6 and len(centered) >= 8:
        spectrum = np.fft.rfft(centered)
        power = np.abs(spectrum[1:]) ** 2
        total = float(power.sum())
        if total > 1e-12:
            peak_index = int(np.argmax(power))
            periodicity = float(power[peak_index] / total)
            freqs = np.fft.rfftfreq(len(centered), d=dt)
            dominant_hz = float(freqs[peak_index + 1])
    rate_stats = _stats([float(value) for value in abs_rates])
    fixation_segments = 0
    current_segment = 0
    segment_lengths: list[int] = []
    for is_fixation in abs_rates < FIXATION_RATE_THRESHOLD:
        if bool(is_fixation):
            current_segment += 1
        elif current_segment > 0:
            segment_lengths.append(current_segment)
            current_segment = 0
    if current_segment > 0:
        segment_lengths.append(current_segment)
    fixation_segments = len(segment_lengths)
    return {
        "duration": round(duration, 3),
        "mean_abs_turn_rate": rate_stats["mean"],
        "p90_abs_turn_rate": rate_stats["p90"],
        "max_abs_turn_rate": rate_stats["max"],
        "mean_abs_turn_accel": round(float(np.mean(np.abs(accel))), 4)
        if len(accel)
        else 0.0,
        "mean_abs_turn_jerk": round(float(np.mean(np.abs(jerk))), 4)
        if len(jerk)
        else 0.0,
        "direction_reversals_per_second": round(reversals / duration, 4),
        "fixation_fraction": round(
            float(np.mean(abs_rates < FIXATION_RATE_THRESHOLD)), 4
        ),
        "fixation_segments": fixation_segments,
        "mean_fixation_seconds": round(float(np.mean(segment_lengths)) * dt, 4)
        if segment_lengths
        else 0.0,
        "longest_fixation_seconds": round(float(max(segment_lengths)) * dt, 4)
        if segment_lengths
        else 0.0,
        "periodicity": round(periodicity, 4),
        "dominant_frequency_hz": round(dominant_hz, 4),
    }


def gaze_coverage(rows: list[dict]) -> dict:
    offsets = [
        _wrap_angle(float(row.get("yaw_relative_to_path", 0.0))) for row in rows[1:]
    ]
    if not offsets:
        return {
            "occupied_bins": 0,
            "normalized_entropy": 0.0,
            "ahead_fraction": 0.0,
            "side_fraction": 0.0,
            "wide_fraction": 0.0,
            "mean_abs_gaze_offset": 0.0,
            "max_abs_gaze_offset": 0.0,
        }
    arr = np.asarray(offsets, dtype=np.float64)
    histogram = np.zeros(YAW_BIN_COUNT, dtype=np.float64)
    for value in arr:
        index = int(np.floor((value + math.pi) / (2.0 * math.pi) * YAW_BIN_COUNT))
        index = min(YAW_BIN_COUNT - 1, max(0, index))
        histogram[index] += 1.0
    total = float(histogram.sum())
    occupied = int(np.count_nonzero(histogram))
    probs = histogram[histogram > 0] / total
    entropy = float(-sum(p * math.log(p) for p in probs)) if len(probs) else 0.0
    max_entropy = math.log(YAW_BIN_COUNT)
    abs_arr = np.abs(arr)
    ahead = float(np.mean(abs_arr <= math.pi / 6.0))
    side = float(np.mean((abs_arr > math.pi / 6.0) & (abs_arr <= math.pi / 3.0)))
    wide = float(np.mean(abs_arr > math.pi / 3.0))
    return {
        "occupied_bins": occupied,
        "normalized_entropy": round(entropy / max_entropy, 4) if max_entropy else 0.0,
        "ahead_fraction": round(ahead, 4),
        "side_fraction": round(side, 4),
        "wide_fraction": round(wide, 4),
        "mean_abs_gaze_offset": round(float(abs_arr.mean()), 4),
        "max_abs_gaze_offset": round(float(abs_arr.max()), 4),
    }


def memory_attention(rows: list[dict]) -> dict:
    event_rows = [row for row in rows if bool(row.get("memory_active", False))]
    if not event_rows:
        return {
            "memory_active_steps": 0,
            "memory_active_fraction": 0.0,
            "attention_acquired": False,
            "attention_latency_seconds": None,
            "min_attention_error": None,
            "mean_attention_error": None,
            "attention_hold_fraction": 0.0,
        }
    first = event_rows[0]
    memory = first.get("memory") or {}
    event_time = float(first.get("sim_time", 0.0)) - float(memory.get("age", 0.0))
    ttl = float(memory.get("ttl", 0.0))
    window_end = event_time + ttl
    window_rows = [
        row
        for row in rows
        if event_time - 1e-6 <= float(row.get("sim_time", 0.0)) <= window_end + 1e-6
    ]
    if not window_rows:
        window_rows = event_rows
    errors: list[float] = []
    acquire_latency: float | None = None
    hold_steps = 0
    for row in window_rows:
        mem = row.get("memory")
        if not bool(row.get("memory_active", False)) or not mem:
            continue
        error = abs(float(mem.get("bearing_relative", 0.0)))
        errors.append(error)
        if error <= ATTENTION_HOLD_RADIANS:
            hold_steps += 1
        if acquire_latency is None and error <= ATTENTION_ACQUIRE_RADIANS:
            acquire_latency = float(row.get("sim_time", 0.0)) - event_time
    total_rows = max(1, len(rows) - 1)
    return {
        "memory_active_steps": len(event_rows),
        "memory_active_fraction": round(len(event_rows) / total_rows, 4),
        "attention_acquired": acquire_latency is not None,
        "attention_latency_seconds": (
            round(max(0.0, acquire_latency), 3) if acquire_latency is not None else None
        ),
        "min_attention_error": round(min(errors), 4) if errors else None,
        "mean_attention_error": (
            round(float(sum(errors) / len(errors)), 4) if errors else None
        ),
        "attention_hold_fraction": round(hold_steps / max(1, len(errors)), 4)
        if errors
        else 0.0,
    }


def threat_detection(rows: list[dict]) -> dict:
    last = rows[-1] if rows else {}
    threats = last.get("threats", []) or []
    active = [threat for threat in threats if bool(threat.get("active", False))]
    detected = [threat for threat in active if bool(threat.get("detected", False))]
    latencies: list[float] = []
    alert_exposures: list[float] = []
    before_alert = 0
    for threat in active:
        exposure = float(threat.get("alert_exposure", 0.0))
        alert_exposures.append(exposure)
        if bool(threat.get("detected", False)):
            latency = float(threat.get("first_detection_time", -1.0)) - float(
                threat.get("active_time", 0.0)
            )
            latencies.append(max(0.0, latency))
            if exposure <= 1e-6:
                before_alert += 1
    detection_rate = len(detected) / len(active) if active else 0.0
    alert_exposure_total = float(sum(alert_exposures))
    safe_detection = (
        len(active) > 0
        and len(detected) == len(active)
        and alert_exposure_total <= ALERT_EXPOSURE_TOLERANCE
    )
    return {
        "active_threats": len(active),
        "detected_threats": len(detected),
        "detection_rate": round(detection_rate, 4),
        "all_detected": len(active) > 0 and len(detected) == len(active),
        "mean_detection_latency": (
            round(float(sum(latencies) / len(latencies)), 4) if latencies else None
        ),
        "max_detection_latency": round(max(latencies), 4) if latencies else None,
        "alert_exposure_total": round(alert_exposure_total, 4),
        "detected_before_alert_rate": round(before_alert / max(1, len(active)), 4),
        "safe_detection": safe_detection,
    }


def episode_metrics(rows: list[dict], dt: float = 0.1) -> dict:
    """Compute all observation-behavior metrics for one episode trajectory."""
    last = rows[-1] if rows else {}
    smoothness = view_smoothness(rows, dt)
    coverage = gaze_coverage(rows)
    attention = memory_attention(rows)
    detection = threat_detection(rows)
    memory_required = attention["memory_active_steps"] > 0
    task_success = bool(detection["safe_detection"]) and (
        attention["attention_acquired"] if memory_required else True
    )
    return {
        "scenario": str(last.get("scenario", "")),
        "control": str(last.get("control", "")),
        "seed": int(last.get("seed", 0)),
        "duration": round(float(last.get("sim_time", 0.0)), 3),
        "space_class": str(last.get("space_class", "")),
        "smoothness": smoothness,
        "coverage": coverage,
        "attention": attention,
        "detection": detection,
        "task_success": task_success,
    }


def summarize_metrics(episodes: list[dict]) -> dict:
    if not episodes:
        return {"episodes": 0}
    count = max(1, len(episodes))

    def mean_key(section: str, key: str) -> float | None:
        values = [
            float(episode[section][key])
            for episode in episodes
            if episode.get(section, {}).get(key) is not None
        ]
        if not values:
            return None
        return round(sum(values) / len(values), 4)

    def rate(key: str) -> float:
        return round(
            sum(1 for episode in episodes if bool(episode.get(key))) / count, 4
        )

    return {
        "episodes": len(episodes),
        "task_success_rate": rate("task_success"),
        "detection_rate": mean_key("detection", "detection_rate"),
        "all_detected_rate": round(
            sum(1 for e in episodes if e["detection"]["all_detected"]) / count, 4
        ),
        "safe_detection_rate": round(
            sum(1 for e in episodes if e["detection"]["safe_detection"]) / count, 4
        ),
        "mean_detection_latency": mean_key("detection", "mean_detection_latency"),
        "mean_alert_exposure": mean_key("detection", "alert_exposure_total"),
        "mean_abs_turn_rate": mean_key("smoothness", "mean_abs_turn_rate"),
        "p90_abs_turn_rate": mean_key("smoothness", "p90_abs_turn_rate"),
        "max_abs_turn_rate": mean_key("smoothness", "max_abs_turn_rate"),
        "view_periodicity": mean_key("smoothness", "periodicity"),
        "mean_abs_turn_accel": mean_key("smoothness", "mean_abs_turn_accel"),
        "mean_abs_turn_jerk": mean_key("smoothness", "mean_abs_turn_jerk"),
        "direction_reversals_per_second": mean_key(
            "smoothness", "direction_reversals_per_second"
        ),
        "fixation_fraction": mean_key("smoothness", "fixation_fraction"),
        "fixation_segments": mean_key("smoothness", "fixation_segments"),
        "mean_fixation_seconds": mean_key("smoothness", "mean_fixation_seconds"),
        "longest_fixation_seconds": mean_key("smoothness", "longest_fixation_seconds"),
        "occupied_bins": mean_key("coverage", "occupied_bins"),
        "gaze_entropy": mean_key("coverage", "normalized_entropy"),
        "ahead_fraction": mean_key("coverage", "ahead_fraction"),
        "side_fraction": mean_key("coverage", "side_fraction"),
        "wide_fraction": mean_key("coverage", "wide_fraction"),
        "memory_active_fraction": mean_key("attention", "memory_active_fraction"),
        "attention_acquired_rate": round(
            sum(1 for e in episodes if e["attention"]["attention_acquired"]) / count,
            4,
        ),
        "attention_latency": mean_key("attention", "attention_latency_seconds"),
        "attention_hold_fraction": mean_key("attention", "attention_hold_fraction"),
        "mean_attention_error": mean_key("attention", "mean_attention_error"),
    }
