extends RefCounted
## Lightweight task lifecycle for the personal AI.
##
## The executor never reads game state on its own: the brain reports what it
## observed for the current action, and the executor turns that into
## running/succeeded/failed/interrupted. It also owns the resume slot for a team
## task that was interrupted by a temporary fight, reload or retreat.
##
## Failures are counted per task key (action + target), not per current action
## name: switching to a temporary behaviour and coming back must not reset the
## retry budget. A finished task leaves one pending result that the brain
## consumes exactly once.

var action := ""
var task_key := ""
var status := "idle"
var failure_reason := ""
var plan_version := 0
var attempts := 0
var elapsed := 0.0
var timeout_seconds := 0.0
var interrupted_action := ""
var interruptions := 0
var resumes := 0
var _failure_counts: Dictionary = {}
var _pending_result: Dictionary = {}


func reset() -> void:
	action = ""
	task_key = ""
	status = "idle"
	failure_reason = ""
	plan_version = 0
	attempts = 0
	elapsed = 0.0
	timeout_seconds = 0.0
	interrupted_action = ""
	interruptions = 0
	resumes = 0
	_failure_counts.clear()
	_pending_result.clear()


func begin(
	next_action: String,
	version: int,
	key: String = "",
	timeout: float = 0.0
) -> void:
	if next_action == action and status == "running" and key == task_key:
		plan_version = version
		return
	if next_action == interrupted_action and (status != "running" or action != next_action):
		action = next_action
		task_key = key
		timeout_seconds = timeout
		status = "running"
		failure_reason = ""
		plan_version = version
		elapsed = 0.0
		attempts = int(_failure_counts.get(task_key, 0))
		interrupted_action = ""
		resumes += 1
		return
	if (
		status == "running"
		and action in ["objective", "support"]
		and next_action in ["engage", "retreat", "reload", "save"]
	):
		# A temporary personal action interrupts the team task but never
		# deletes it; the plan target is restored when the action ends.
		interrupted_action = action
		interruptions += 1
	action = next_action
	task_key = key
	timeout_seconds = timeout
	status = "running"
	failure_reason = ""
	plan_version = version
	elapsed = 0.0
	attempts = int(_failure_counts.get(task_key, 0))


func tick(delta: float, observed: Dictionary) -> void:
	if status != "running":
		return
	elapsed += delta
	if bool(observed.get("reached", false)):
		succeed()
		return
	if bool(observed.get("invalid", false)):
		fail("target_invalid")
		return
	if bool(observed.get("unreachable", false)):
		fail("unreachable")
		return
	if float(observed.get("blocked_seconds", 0.0)) >= 4.0:
		fail("blocked")
		return
	if timeout_seconds > 0.0 and elapsed >= timeout_seconds:
		fail("timeout")
		return
	if bool(observed.get("timeout", false)):
		fail("timeout")


func succeed() -> void:
	if status != "running":
		return
	status = "succeeded"
	failure_reason = ""
	attempts = 0
	_failure_counts.erase(task_key)
	_pending_result = {
		"status": "succeeded",
		"action": action,
		"task_key": task_key,
		"failure_reason": "",
		"attempts": 0,
	}


func fail(reason: String) -> void:
	if status != "running":
		return
	status = "failed"
	failure_reason = reason
	if reason != "plan_stale":
		# A plan update is not an execution failure: it must not consume the
		# task's retry budget. Only real execution failures accumulate.
		_failure_counts[task_key] = int(_failure_counts.get(task_key, 0)) + 1
		attempts = int(_failure_counts[task_key])
	_pending_result = {
		"status": "failed",
		"action": action,
		"task_key": task_key,
		"failure_reason": reason,
		"attempts": attempts,
	}


func consume_result() -> Dictionary:
	if _pending_result.is_empty():
		return {}
	var result := _pending_result.duplicate(true)
	_pending_result.clear()
	return result


func interrupt(reason: String) -> void:
	if status != "running":
		return
	interrupted_action = action
	status = "interrupted"
	failure_reason = reason
	interruptions += 1


func observe_plan(version: int, current_key: String = "") -> void:
	if status != "running":
		return
	if version == plan_version:
		return
	# An unrelated plan update (a support task, a reinforcement, an expired
	# support order) must not cancel a task whose own key did not change.
	# Only a new key means this task's target actually moved.
	if not current_key.is_empty() and current_key == task_key:
		plan_version = version
		return
	fail("plan_stale")


func snapshot() -> Dictionary:
	return {
		"action": action,
		"task_key": task_key,
		"status": status,
		"failure_reason": failure_reason,
		"attempts": attempts,
		"elapsed": elapsed,
		"timeout_seconds": timeout_seconds,
		"interrupted_action": interrupted_action,
		"interruptions": interruptions,
		"resumes": resumes,
		"plan_version": plan_version,
	}
