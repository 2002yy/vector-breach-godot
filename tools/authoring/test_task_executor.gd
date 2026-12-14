extends SceneTree
## R60-B executor contract: running/success/failure/interrupt/resume/plan stale.

const Executor = preload("res://scripts/ai/TaskExecutor.gd")
var checks := 0
var failures := 0


func _initialize() -> void:
	_run.call_deferred()


func _check(value: bool, label: String) -> void:
	checks += 1
	if not value:
		failures += 1
		print("TASK_EXECUTOR_FAIL ", label)


func _run() -> void:
	var executor = Executor.new()
	executor.begin("objective", 1)
	_check(String(executor.status) == "running", "begin starts the task")
	executor.tick(0.5, {"reached": false})
	_check(is_equal_approx(float(executor.elapsed), 0.5), "running task accumulates time")
	executor.tick(0.1, {"reached": true})
	_check(String(executor.status) == "succeeded", "reached marks success")
	_check(int(executor.attempts) == 0, "success clears attempts")

	executor.reset()
	executor.begin("objective", 1, "objective|A")
	executor.tick(0.1, {"unreachable": true})
	_check(String(executor.status) == "failed", "unreachable marks failure")
	_check(String(executor.failure_reason) == "unreachable", "failure reason is kept")
	_check(int(executor.attempts) == 1, "failure counts an attempt")
	executor.begin("objective", 1, "objective|A")
	_check(String(executor.status) == "running", "same task can retry")
	executor.tick(0.1, {"blocked_seconds": 4.0})
	_check(String(executor.failure_reason) == "blocked", "sustained block marks failure")
	_check(int(executor.attempts) == 2, "second failure counts another attempt")
	executor.begin("hold", 1, "hold|")
	_check(int(executor.attempts) == 0, "a different task key has its own budget")

	executor.reset()
	executor.begin("objective", 3)
	executor.observe_plan(4)
	_check(String(executor.status) == "failed", "plan version change fails the task")
	_check(String(executor.failure_reason) == "plan_stale", "plan staleness is reported")

	executor.reset()
	executor.begin("objective", 3, "objective|A")
	executor.observe_plan(4, "objective|A")
	_check(String(executor.status) == "running", "unrelated plan update keeps the task")
	_check(int(executor.plan_version) == 4, "unrelated plan update adopts the version")
	executor.observe_plan(5, "objective|B")
	_check(String(executor.status) == "failed", "a changed task key still cancels")
	_check(String(executor.failure_reason) == "plan_stale", "changed target reports plan staleness")

	executor.reset()
	executor.begin("objective", 1)
	executor.interrupt("engage")
	_check(String(executor.status) == "interrupted", "temporary action interrupts the task")
	_check(String(executor.interrupted_action) == "objective", "interrupted task is saved")
	executor.begin("objective", 1)
	_check(String(executor.status) == "running", "the saved task resumes")
	_check(int(executor.resumes) == 1, "resume is counted")

	executor.reset()
	executor.begin("objective", 1)
	executor.begin("engage", 1)
	_check(String(executor.interrupted_action) == "objective", "a temporary action saves the team task")
	_check(int(executor.interruptions) == 1, "brain-style interrupt is counted")
	executor.begin("objective", 1)
	_check(String(executor.status) == "running", "team task resumes after the temporary action")
	_check(int(executor.resumes) == 1, "brain-style resume is counted")

	executor.reset()
	executor.begin("investigate", 1)
	executor.tick(0.1, {"invalid": true})
	_check(String(executor.failure_reason) == "target_invalid", "invalid target is explicit")

	executor.reset()
	executor.begin("objective", 1, "objective|A")
	executor.tick(0.1, {"unreachable": true})
	_check(int(executor.attempts) == 1, "first failure counts on the task key")
	executor.begin("engage", 1, "engage|42")
	executor.begin("objective", 1, "objective|A")
	_check(int(executor.attempts) == 1, "switching actions does not reset the task budget")
	executor.tick(0.1, {"unreachable": true})
	_check(int(executor.attempts) == 2, "the same key keeps accumulating failures")
	executor.begin("objective", 1, "objective|B")
	_check(int(executor.attempts) == 0, "a different target has its own budget")

	executor.reset()
	executor.begin("objective", 1, "objective|A")
	executor.tick(0.1, {"unreachable": true})
	var first: Dictionary = executor.consume_result()
	_check(String(first.get("status", "")) == "failed", "a finished task leaves one result")
	_check(String(first.get("failure_reason", "")) == "unreachable", "the result carries the reason")
	_check(executor.consume_result().is_empty(), "the result is consumed only once")

	executor.reset()
	executor.begin("objective", 1, "objective|A", 1.0)
	executor.tick(1.1, {})
	_check(String(executor.failure_reason) == "timeout", "task timeout is enforced")

	executor.reset()
	executor.begin("objective", 1, "objective|A")
	executor.tick(0.1, {"unreachable": true})
	executor.consume_result()
	executor.begin("objective", 1, "objective|A")
	executor.observe_plan(2)
	_check(int(executor.attempts) == 1, "plan change does not consume the failure budget")
	var stale: Dictionary = executor.consume_result()
	_check(String(stale.get("failure_reason", "")) == "plan_stale", "plan stale is still reported")

	print("TASK_EXECUTOR_OK checks=", checks, " failures=", failures)
	quit(0 if failures == 0 else 1)
