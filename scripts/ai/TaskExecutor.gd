extends RefCounted
## Lightweight task lifecycle for the personal AI.
##
## The executor never reads game state on its own: the brain reports what it
## observed for the current action, and the executor turns that into
## running/succeeded/failed/interrupted. It also owns the resume slot for a team
## task that was interrupted by a temporary fight, reload or retreat.

var action := ""
var status := "idle"
var failure_reason := ""
var plan_version := 0
var attempts := 0
var elapsed := 0.0
var interrupted_action := ""
var interruptions := 0
var resumes := 0
var _last_failed_action := ""


func reset() -> void:
	action = ""
	status = "idle"
	failure_reason = ""
	plan_version = 0
	attempts = 0
	elapsed = 0.0
	interrupted_action = ""
	interruptions = 0
	resumes = 0
	_last_failed_action = ""


func begin(next_action: String, version: int) -> void:
	if next_action == action and status == "running":
		plan_version = version
		return
	if next_action == interrupted_action and (status != "running" or action != next_action):
		action = next_action
		status = "running"
		failure_reason = ""
		plan_version = version
		elapsed = 0.0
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
	if next_action != _last_failed_action:
		attempts = 0
	action = next_action
	status = "running"
	failure_reason = ""
	plan_version = version
	elapsed = 0.0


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
	if bool(observed.get("timeout", false)):
		fail("timeout")


func succeed() -> void:
	if status != "running":
		return
	status = "succeeded"
	failure_reason = ""
	attempts = 0


func fail(reason: String) -> void:
	if status != "running":
		return
	status = "failed"
	failure_reason = reason
	attempts += 1
	_last_failed_action = action


func interrupt(reason: String) -> void:
	if status != "running":
		return
	interrupted_action = action
	status = "interrupted"
	failure_reason = reason
	interruptions += 1


func observe_plan(version: int) -> void:
	if status != "running":
		return
	if version != plan_version:
		fail("plan_stale")


func snapshot() -> Dictionary:
	return {
		"action": action,
		"status": status,
		"failure_reason": failure_reason,
		"attempts": attempts,
		"elapsed": elapsed,
		"interrupted_action": interrupted_action,
		"interruptions": interruptions,
		"resumes": resumes,
		"plan_version": plan_version,
	}
