extends RefCounted
## Personal utility layer: rules filter first, scores only order legal actions.
##
## The caller owns the actor state, navigation and combat execution. This module
## never queries hidden enemies and keeps no state beyond the dwell timer the
## caller passes in, so every decision can be replayed from its context.
##
## Scores are relative weights for comparing actions in the same tick, not
## claims about balance or win rate. A legal action with a lower score still
## wins when every higher-scoring action is filtered out by a rule.

const ACTIONS := [
	"objective", "engage", "support", "reload", "retreat", "save", "investigate", "hold"
]

## Keep a working action unless a rival clears this margin, so two nearly equal
## scores cannot alternate every tick.
const SWITCH_MARGIN := 8.0
## Never change the action twice inside this window unless an emergency fires.
const MIN_DWELL_SECONDS := 0.75

const BASE_SCORE := {
	"objective": 62.0,
	"engage": 55.0,
	"support": 46.0,
	"reload": 30.0,
	"retreat": 26.0,
	"save": 22.0,
	"investigate": 18.0,
	"hold": 8.0,
}


static func decide(context: Dictionary, current: String, dwell: float) -> Dictionary:
	var rows := _candidates(context)
	var best: Dictionary = {}
	for row in rows:
		if not bool(row.allowed):
			continue
		if best.is_empty() or float(row.score) > float(best.score):
			best = row
	if best.is_empty():
		best = _row("hold", true, BASE_SCORE.hold, "没有可执行行为")
	var emergency := _emergency(context)
	var emergency_applied := ""
	if not emergency.is_empty():
		for row in rows:
			if String(row.action) == emergency and bool(row.allowed):
				best = row
				emergency_applied = emergency
				break
	var action := String(best.action)
	# Personality patience scales hysteresis continuously; neutral 0.5 is the
	# exact pre-profile behaviour (margin 8.0, minimum dwell 0.75 s).
	var patience := clampf(float(context.get("patience", 0.5)), 0.0, 1.0)
	var switch_margin := SWITCH_MARGIN * (0.7 + 0.6 * patience)
	var min_dwell := MIN_DWELL_SECONDS * (0.6 + 0.8 * patience)
	if emergency_applied.is_empty() and current in ACTIONS and action != current:
		for row in rows:
			if String(row.action) != current or not bool(row.allowed):
				continue
			# Hold a legal current action inside the dwell window, or when its
			# score is within the switch margin of the best candidate.
			if dwell < min_dwell or float(row.score) + switch_margin >= float(best.score):
				best = row
				action = current
			break
	return {
		"action": action,
		"score": float(best.score),
		"reason": String(best.reason),
		"switched": action != current,
		"emergency": emergency_applied,
		"replan": float(context.get("route_blocked_seconds", 0.0)) >= 2.0
		or bool(context.get("navigation_unreachable", false)),
		"candidates": rows,
	}


static func _row(action: String, allowed: bool, score: float, reason: String) -> Dictionary:
	return {"action": action, "allowed": allowed, "score": score, "reason": reason}


static func _candidates(c: Dictionary) -> Array:
	var visible := bool(c.get("visible_target", false))
	var distance := float(c.get("target_distance", INF))
	var ammo := clampf(float(c.get("ammo_ratio", 1.0)), 0.0, 1.0)
	var reserve := int(c.get("reserve", 0))
	var health := clampf(float(c.get("health_ratio", 1.0)), 0.0, 1.0)
	var bomb_planted := bool(c.get("bomb_planted", false))
	var bomb_seconds := float(c.get("bomb_seconds", INF))
	var must_defuse := bool(c.get("must_defuse", false))
	var objective := bool(c.get("objective_available", false))
	var support := bool(c.get("support_available", false))
	var anchor := bool(c.get("site_anchor", false))
	var carrier := bool(c.get("bomb_carrier", false))
	var save_gun := bool(c.get("save_gun", false))
	var report := bool(c.get("report_available", false))
	var blocked := float(c.get("route_blocked_seconds", 0.0))
	var unreachable := bool(c.get("navigation_unreachable", false))
	var under_fire := float(c.get("damage_seconds", 99.0)) < 2.0
	var aggression := clampf(float(c.get("aggression", 0.5)), 0.0, 1.0)
	var teamwork := clampf(float(c.get("teamwork", 0.5)), 0.0, 1.0)
	var retreat_threshold := clampf(float(c.get("retreat_threshold", 0.35)), 0.05, 0.95)
	var rows: Array = []

	# Engage: a visible target, some way to hurt it, and not a defuse window
	# where the target is far from the bomb.
	var engage_allowed := visible and (ammo > 0.0 or distance <= 2.4)
	if must_defuse and distance > 8.0:
		engage_allowed = false
	var engage_score := BASE_SCORE.engage
	if distance <= 12.0:
		engage_score += 26.0
	if distance <= 6.0:
		engage_score += 10.0
	if under_fire:
		engage_score += 8.0
	if ammo < 0.15:
		engage_score -= 25.0
	if health < 0.3:
		engage_score -= 15.0
	engage_score += (aggression - 0.5) * 30.0
	rows.append(_row("engage", engage_allowed, engage_score, "交战：可见目标"))

	# Objective: the team task stays available; a stalled route lowers it so a
	# blocked bot can do something useful instead of grinding the same waypoint.
	var objective_score := BASE_SCORE.objective
	if carrier:
		objective_score += 12.0
	if bomb_planted and bomb_seconds < 35.0:
		objective_score += 10.0
	if blocked >= 2.0:
		objective_score -= 18.0
	if unreachable:
		objective_score -= 10.0
	rows.append(_row("objective", objective, objective_score, "执行团队任务"))

	# Support: legal only when the plan offers it and this bot is not the site
	# anchor, the carrier or the only defuser.
	var support_allowed := support and not anchor and not carrier and not must_defuse
	var support_score := BASE_SCORE.support
	if bool(c.get("support_urgent", false)):
		support_score += 18.0
	if anchor:
		support_score -= 25.0
	if must_defuse:
		support_score -= 30.0
	support_score += (teamwork - 0.5) * 24.0
	rows.append(_row("support", support_allowed, support_score, "支援：计划给出的临时任务"))

	# Reload: only when the magazine is low, reserve exists, and no close
	# target makes the reload a free kill for the enemy.
	var reload_allowed := (
		ammo < 0.34 and reserve > 0 and not must_defuse and (not visible or distance > 14.0)
	)
	var reload_score := BASE_SCORE.reload
	if ammo < 0.2:
		reload_score += 22.0
	if not visible:
		reload_score += 10.0
	if under_fire:
		reload_score -= 12.0
	rows.append(_row("reload", reload_allowed, reload_score, "换弹：弹匣低且无近距目标"))

	# Retreat: low health; never during a defuse window or while the carrier can
	# still plant inside the round clock.
	var retreat_allowed := health < retreat_threshold and not must_defuse
	if carrier and objective and bomb_seconds < 20.0:
		retreat_allowed = false
	var retreat_score := BASE_SCORE.retreat
	if health < retreat_threshold * 0.57:
		retreat_score += 30.0
	if under_fire:
		retreat_score += 12.0
	rows.append(_row("retreat", retreat_allowed, retreat_score, "撤退：生命值过低"))

	# Save: the existing economy rule already encodes eco/health/role limits.
	var save_score := BASE_SCORE.save
	if save_gun and health < 0.3:
		save_score += 25.0
	rows.append(_row("save", save_gun, save_score, "保枪：经济局且生命值低"))

	var investigate_score := BASE_SCORE.investigate
	if report:
		investigate_score += 12.0
	investigate_score += (teamwork - 0.5) * 16.0
	rows.append(
		_row("investigate", report or under_fire, investigate_score, "调查：报点或近期受击")
	)
	rows.append(_row("hold", true, BASE_SCORE.hold, "原地观察"))
	# A task that just failed loses priority for a short window, so repeated
	# unreachable/blocked targets do not monopolise the decision. The window is
	# bound to the task key (action + target), not the action name: a different
	# target of the same action keeps its own budget and is not penalised.
	var avoid_key := String(c.get("avoid_key", ""))
	var action_keys: Dictionary = c.get("action_keys", {})
	var avoid_attempts := int(c.get("avoid_attempts", 0))
	if float(c.get("avoid_seconds", 0.0)) > 0.0 and not avoid_key.is_empty():
		for row in rows:
			if String(row.action) == "hold":
				continue
			if String(action_keys.get(String(row.action), "")) != avoid_key:
				continue
			if avoid_attempts >= 2:
				row.allowed = false
			else:
				row.score = float(row.score) - 40.0
	return rows


static func _emergency(c: Dictionary) -> String:
	var health := clampf(float(c.get("health_ratio", 1.0)), 0.0, 1.0)
	var under_fire := float(c.get("damage_seconds", 99.0)) < 1.5
	if health < 0.18 and under_fire:
		return "retreat"
	var visible := bool(c.get("visible_target", false))
	var distance := float(c.get("target_distance", INF))
	if visible and distance <= 5.0:
		return "engage"
	return ""
