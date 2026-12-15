class_name BotNavigationState
extends RefCounted
## Per-bot navigation runtime: route progress, blocked-point bookkeeping and
## the local recovery budget.
##
## It answers *how* the bot keeps moving toward the destination it was given.
## The strategic destination stays with the brain and the team plan; this class
## never picks a new site, objective or role.

const RouteProgress = preload("res://scripts/ai/BotRouteProgress.gd")

var model: BotNavigationModel
var progress = RouteProgress.new()
## Nav point index -> remaining seconds it stays rejected.
var blocked_points: Dictionary = {}
## Recovery cooldown: while positive the bot holds instead of re-pathing.
var blocked_seconds := 0.0
var replans := 0
var unreachable := false
## Why the last find_path returned empty: invalid_node, start_blocked,
## goal_blocked or no_route. Cleared when a route is found.
var last_unreachable_reason := ""
## Time the current task has spent blocked, consumed by the decision layer.
var blocked_total_seconds := 0.0


func configure(navigation: BotNavigationModel) -> void:
	model = navigation
	reset()


func reset() -> void:
	if model != null:
		for index in blocked_points:
			model.set_point_blocked(int(index), false)
	blocked_points.clear()
	progress.reset()
	blocked_seconds = 0.0
	replans = 0
	unreachable = false
	last_unreachable_reason = ""
	blocked_total_seconds = 0.0


## Advance the recovery clocks. Returns true when the brain should re-path now.
func tick(delta: float) -> bool:
	var was_blocked := blocked_seconds > 0.0
	blocked_seconds = maxf(0.0, blocked_seconds - delta)
	if was_blocked:
		blocked_total_seconds += delta
	var repath := false
	if was_blocked and blocked_seconds == 0.0:
		progress.reset()
		repath = true
	for index in blocked_points.keys():
		blocked_points[index] = float(blocked_points[index]) - delta
		if float(blocked_points[index]) <= 0.0:
			if model != null:
				model.set_point_blocked(int(index), false)
			blocked_points.erase(index)
			repath = true
	return repath


func is_blocked() -> bool:
	return blocked_seconds > 0.0


## Release the temporary recovery blockers. Used when they cut the only route:
## a detour blocker must never turn a passable route into "unreachable".
func clear_blocked_points() -> void:
	if model != null:
		for index in blocked_points:
			model.set_point_blocked(int(index), false)
	blocked_points.clear()


## The route stopped making progress. Reject the stalled waypoint and, once the
## retry budget is exhausted, report blocked so the brain can yield or escalate.
func note_stalled(steering_target: Vector3) -> bool:
	replans += 1
	# Reject the actual stalled waypoint, including its tiny adjacent grid
	# cells. A finite cost penalty alone still reselected the same bad step.
	if model != null:
		for index in range(model.points.size()):
			if model.points[index].distance_to(steering_target) <= 0.8:
				model.set_point_blocked(index, true)
				blocked_points[index] = 12.0
	if progress.attempts < 3:
		return false
	blocked_seconds = 3.0
	return true
