extends SceneTree
## R60-A personal decision contract: rules filter, scores order, hysteresis holds.

const Decision = preload("res://scripts/ai/BotDecision.gd")
var checks := 0
var failures := 0


func _initialize() -> void:
	_run.call_deferred()


func _check(value: bool, label: String) -> void:
	checks += 1
	if not value:
		failures += 1
		print("BOT_DECISION_FAIL ", label)


func _ctx(overrides: Dictionary = {}) -> Dictionary:
	var base := {
		"visible_target": false,
		"target_distance": INF,
		"ammo_ratio": 1.0,
		"reserve": 90,
		"health_ratio": 1.0,
		"bomb_planted": false,
		"bomb_seconds": INF,
		"must_defuse": false,
		"objective_available": true,
		"support_available": false,
		"support_urgent": false,
		"site_anchor": false,
		"bomb_carrier": false,
		"save_gun": false,
		"report_available": false,
		"route_blocked_seconds": 0.0,
		"navigation_unreachable": false,
		"damage_seconds": 99.0,
		"team_order_active": false,
	}
	base.merge(overrides, true)
	return base


func _row(result: Dictionary, action: String) -> Dictionary:
	for row in result.get("candidates", []):
		if String(row.action) == action:
			return row
	return {}


func _run() -> void:
	var engage := Decision.decide(_ctx({"visible_target": true, "target_distance": 10.0}), "", 0.0)
	_check(String(engage.action) == "engage", "visible target engages")

	var defuse := Decision.decide(
		_ctx(
			{
				"visible_target": true,
				"target_distance": 20.0,
				"bomb_planted": true,
				"bomb_seconds": 25.0,
				"must_defuse": true,
			}
		),
		"",
		0.0
	)
	_check(String(defuse.action) == "objective", "defuse window refuses a far fight")
	_check(not bool(_row(defuse, "engage").get("allowed", true)), "far engage is filtered")

	var reload := Decision.decide(
		_ctx({"ammo_ratio": 0.1, "reserve": 90, "objective_available": false}), "", 0.0
	)
	_check(String(reload.action) == "reload", "low magazine reloads when no task")

	var no_reload := Decision.decide(
		_ctx({"ammo_ratio": 0.1, "reserve": 0, "objective_available": false}), "", 0.0
	)
	_check(String(no_reload.action) != "reload", "empty reserve cannot reload")

	var retreat := Decision.decide(
		_ctx({"health_ratio": 0.15, "damage_seconds": 1.0, "objective_available": false}),
		"",
		0.0
	)
	_check(String(retreat.action) == "retreat", "low health under fire retreats")

	var anchor := Decision.decide(
		_ctx({"support_available": true, "support_urgent": true, "site_anchor": true}),
		"",
		1.0
	)
	_check(String(anchor.action) == "objective", "site anchor does not abandon the site")
	_check(not bool(_row(anchor, "support").get("allowed", true)), "anchor support is filtered")

	var support := Decision.decide(
		_ctx({"support_available": true, "support_urgent": true}), "", 1.0
	)
	_check(String(support.action) == "support", "free bot joins the support task")

	var held := Decision.decide(
		_ctx({"visible_target": true, "target_distance": 10.0}), "objective", 0.2
	)
	_check(String(held.action) == "objective", "dwell blocks an early switch")
	_check(not bool(held.switched), "held action is not a switch")

	var switched := Decision.decide(
		_ctx({"visible_target": true, "target_distance": 10.0}), "objective", 1.0
	)
	_check(String(switched.action) == "engage", "dwell expiry allows the better action")
	_check(bool(switched.switched), "dwell expiry reports the switch")

	var margin := Decision.decide(
		_ctx({"support_available": true, "support_urgent": true}), "objective", 1.0
	)
	_check(String(margin.action) == "objective", "switch margin keeps a close current action")

	var emergency := Decision.decide(
		_ctx({"health_ratio": 0.15, "damage_seconds": 1.0}), "objective", 0.0
	)
	_check(String(emergency.action) == "retreat", "emergency interrupts the dwell")
	_check(String(emergency.emergency) == "retreat", "emergency reason is reported")

	var blocked := Decision.decide(_ctx({"route_blocked_seconds": 3.0}), "", 1.0)
	_check(bool(blocked.replan), "blocked route asks for a replan")
	_check(float(_row(blocked, "objective").score) < 62.0, "blocked objective loses score")

	var hold := Decision.decide(
		_ctx({"objective_available": false, "ammo_ratio": 1.0, "health_ratio": 1.0}), "", 1.0
	)
	_check(String(hold.action) == "hold", "no legal action falls back to hold")

	var far_fight := Decision.decide(
		_ctx({"visible_target": true, "target_distance": 30.0}), "", 1.0
	)
	_check(String(far_fight.action) == "objective", "task outranks a distant fight")

	var blocked_emergency := Decision.decide(
		_ctx(
			{
				"health_ratio": 0.15,
				"damage_seconds": 1.0,
				"must_defuse": true,
				"bomb_planted": true,
				"bomb_seconds": 20.0,
			}
		),
		"objective",
		0.0
	)
	_check(String(blocked_emergency.emergency) == "", "illegal emergency is not reported")
	_check(String(blocked_emergency.action) == "objective", "defuse window keeps the objective")

	var avoided := Decision.decide(
		_ctx(
			{
				"avoid_key": "objective|A",
				"avoid_seconds": 3.0,
				"avoid_attempts": 2,
				"action_keys": {"objective": "objective|A"},
			}
		),
		"objective",
		0.0
	)
	_check(String(avoided.action) == "hold", "repeated failures make that task illegal")

	var avoided_once := Decision.decide(
		_ctx(
			{
				"avoid_key": "objective|A",
				"avoid_seconds": 3.0,
				"avoid_attempts": 0,
				"action_keys": {"objective": "objective|A"},
			}
		),
		"",
		0.0
	)
	_check(float(_row(avoided_once, "objective").score) < 62.0, "first failure lowers the task score")

	var other_target := Decision.decide(
		_ctx(
			{
				"avoid_key": "objective|A",
				"avoid_seconds": 3.0,
				"avoid_attempts": 2,
				"action_keys": {"objective": "objective|B"},
			}
		),
		"",
		0.0
	)
	_check(
		bool(_row(other_target, "objective").get("allowed", false))
		and float(_row(other_target, "objective").score) == 62.0,
		"another target keeps its own budget"
	)

	# R61-B/C profile hooks: neutral values equal the old baseline exactly,
	# continuous aggression/teamwork/patience/threshold change decisions.
	var neutral_ctx := _ctx({"visible_target": true, "target_distance": 18.0})
	neutral_ctx.merge(
		{"aggression": 0.5, "patience": 0.5, "teamwork": 0.5, "retreat_threshold": 0.35}
	)
	var baseline_far := Decision.decide(
		_ctx({"visible_target": true, "target_distance": 18.0}), "", 0.0
	)
	var neutral_far := Decision.decide(neutral_ctx, "", 0.0)
	_check(String(neutral_far.action) == String(baseline_far.action), "neutral profile keeps baseline action")
	_check(
		float(_row(neutral_far, "engage").score) == float(_row(baseline_far, "engage").score),
		"neutral profile keeps baseline engage score"
	)
	var assault_far := Decision.decide(
		_ctx(
			{
				"visible_target": true, "target_distance": 18.0,
				"aggression": 0.85, "patience": 0.22, "teamwork": 0.3,
				"retreat_threshold": 0.31,
			}
		),
		"",
		0.0
	)
	_check(String(assault_far.action) == "engage", "high aggression takes a distant fair fight")
	var cautious_far := Decision.decide(
		_ctx(
			{
				"visible_target": true, "target_distance": 18.0,
				"aggression": 0.22, "patience": 0.8, "teamwork": 0.45,
				"retreat_threshold": 0.37,
			}
		),
		"",
		0.0
	)
	_check(String(cautious_far.action) == "objective", "low aggression keeps the objective")
	var cooperative_support := Decision.decide(
		_ctx(
			{
				"support_available": true, "support_urgent": true,
				"aggression": 0.5, "patience": 0.55, "teamwork": 0.85,
				"retreat_threshold": 0.35,
			}
		),
		"",
		0.0
	)
	_check(String(cooperative_support.action) == "support", "high teamwork takes support")
	var assault_support := Decision.decide(
		_ctx(
			{
				"support_available": true, "support_urgent": true,
				"aggression": 0.85, "patience": 0.22, "teamwork": 0.3,
				"retreat_threshold": 0.31,
			}
		),
		"",
		0.0
	)
	_check(String(assault_support.action) == "objective", "low teamwork keeps pushing the objective")
	var patient_dwell := Decision.decide(
		_ctx(
			{
				"visible_target": true, "target_distance": 10.0,
				"aggression": 0.25, "patience": 0.82,
			}
		),
		"objective",
		0.70
	)
	_check(String(patient_dwell.action) == "objective", "high patience extends the dwell window")
	var impatient_dwell := Decision.decide(
		_ctx(
			{
				"visible_target": true, "target_distance": 10.0,
				"aggression": 0.85, "patience": 0.22,
			}
		),
		"objective",
		0.70
	)
	_check(String(impatient_dwell.action) == "engage", "low patience shortens the dwell window")
	var cautious_retreat := Decision.decide(
		_ctx({"health_ratio": 0.33, "objective_available": false, "retreat_threshold": 0.38}),
		"",
		0.0
	)
	_check(String(cautious_retreat.action) == "retreat", "higher retreat threshold retreats at 33% health")
	var assault_retreat := Decision.decide(
		_ctx({"health_ratio": 0.33, "objective_available": false, "retreat_threshold": 0.30}),
		"",
		0.0
	)
	_check(String(assault_retreat.action) != "retreat", "lower retreat threshold holds at 33% health")

	print("BOT_DECISION_OK checks=", checks, " failures=", failures)
	quit(0 if failures == 0 else 1)
