extends RefCounted
## Opt-in static instrumentation for the AI performance probe.
##
## Every hook is guarded by `enabled`, which stays false in normal gameplay
## and tests. The probe turns it on for one round at a time so CPU hotspots,
## path/ray query counts and reaction latencies can be compared between two
## scheduling implementations under the same map and seed.

static var enabled := false
static var counters: Dictionary = {}
static var timers: Dictionary = {}
static var samples: Dictionary = {}


static func reset() -> void:
	counters.clear()
	timers.clear()
	samples.clear()


static func count(key: String, amount: int = 1) -> void:
	counters[key] = int(counters.get(key, 0)) + amount


static func add_usec(key: String, usec: int) -> void:
	timers[key] = int(timers.get(key, 0)) + usec


static func add_sample(key: String, value: float) -> void:
	var entry: Dictionary = samples.get(key, {}) as Dictionary
	if entry.is_empty():
		entry = {"count": 0, "sum": 0.0, "min": value, "max": value}
	entry["count"] = int(entry.get("count", 0)) + 1
	entry["sum"] = float(entry.get("sum", 0.0)) + value
	entry["min"] = minf(float(entry.get("min", value)), value)
	entry["max"] = maxf(float(entry.get("max", value)), value)
	samples[key] = entry


static func snapshot() -> Dictionary:
	var sample_out := {}
	for key in samples:
		var entry: Dictionary = samples[key] as Dictionary
		var count := maxi(1, int(entry.get("count", 1)))
		sample_out[key] = {
			"count": int(entry.get("count", 0)),
			"mean": float(entry.get("sum", 0.0)) / float(count),
			"min": float(entry.get("min", 0.0)),
			"max": float(entry.get("max", 0.0)),
		}
	return {
		"counters": counters.duplicate(true),
		"timers_usec": timers.duplicate(true),
		"samples": sample_out,
	}
