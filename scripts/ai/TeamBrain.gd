extends RefCounted
## R59-A team plan: rules plus utility, no planner and no neural network.
##
## V1 covers three decisions and nothing else:
##   * which site the T squad attacks (carrier site, seeded for reproducibility)
##   * how the CT squad splits across both sites
##   * whether a defender should rotate to a reported site in time
##
## The functions are pure so the behaviour can be tested without a match, and so
## the old assignment can stay in place behind `GameState.team_brain_enabled`.

const AiProfile = preload("res://scripts/ai/AiProfile.gd")
const ROTATE_MARGIN_S := 3.0
const PRESSURE_WEIGHT := 12.0
const ROUTE_WEIGHT := 0.1
const ROUTE_SECONDS_WEIGHT := 1.2
const JITTER_SCORE := 3.0
const JITTER_M := 4.0
## R59-A dynamic layer: how much intel justifies stripping a defender.
const REINFORCE_MIN_INTEL := 2
const SUPPORT_MAX_TRAVEL_S := 10.0
const DEFUSE_SECONDS_WITH_KIT := 5.0
const DEFUSE_SECONDS_WITHOUT_KIT := 10.0


static func route_seconds(navigation, from: Vector3, to: Vector3, move_speed: float = 5.5) -> float:
	var profile_began := Time.get_ticks_usec() if AiProfile.enabled else 0
	var result := _route_seconds_impl(navigation, from, to, move_speed)
	if AiProfile.enabled:
		AiProfile.count("plan.route_seconds_calls")
		AiProfile.add_usec("plan.route_seconds_usec", Time.get_ticks_usec() - profile_began)
	return result


static func _route_seconds_impl(navigation, from: Vector3, to: Vector3, move_speed: float = 5.5) -> float:
	"""Estimated seconds to walk from `from` to `to` along the actor's own graph.

	Straight-line distance is only the fallback: walls and ramps are exactly what
	made the historical retake fail, so the utility must use path cost.
	"""
	if move_speed <= 0.01:
		return INF
	if navigation == null or not navigation.has_method("find_path"):
		return from.distance_to(to) / move_speed
	var start: int = int(navigation.call("nearest_index", from))
	var goal: int = int(navigation.call("nearest_index", to))
	if start < 0 or goal < 0:
		return from.distance_to(to) / move_speed
	var path: Array = navigation.call("find_path", start, goal, [] as Array[Dictionary])
	if path.is_empty():
		return INF
	var points: Array = navigation.get("points")
	var total := 0.0
	var previous := from
	for index in path:
		var point: Vector3 = points[int(index)]
		total += previous.distance_to(point)
		previous = point
	total += previous.distance_to(to)
	return total / move_speed


static func choose_attack_site_by_cost(
	costs: Dictionary, rng: RandomNumberGenerator, pressure: Dictionary = {}
) -> String:
	"""Same utility as `choose_attack_site`, but driven by travel seconds."""
	var labels: Array = []
	for label in ["A", "B"]:
		if costs.has(label):
			labels.append(label)
	if labels.is_empty():
		return ""
	if labels.size() == 1:
		return String(labels[0])
	var best := String(labels[0])
	var best_score := -INF
	for label in labels:
		var seconds := float(costs[label])
		if not is_finite(seconds):
			seconds = 600.0
		var score := (
			-seconds * ROUTE_SECONDS_WEIGHT
			- float(pressure.get(label, 0)) * PRESSURE_WEIGHT
			+ rng.randf_range(0.0, JITTER_SCORE)
		)
		if score > best_score:
			best_score = score
			best = String(label)
	return best


static func choose_defence_focus(match_serial: int) -> String:
	"""Defenders cannot see the attackers' plan, so their focus is their own
	seeded choice, never the T site."""
	return "A" if posmod(match_serial, 2) == 0 else "B"


static func choose_attack_site(
	origin: Vector3,
	sites: Dictionary,
	rng: RandomNumberGenerator,
	pressure: Dictionary = {}
) -> String:
	"""Attack where the approach is short and few enemies are known.

	`sites` maps "A"/"B" to a world position and `pressure` maps the same labels
	to a known-enemy count. The jitter is bounded in metres, so it breaks ties and
	varies between matches without turning the choice into a coin flip.
	"""
	var labels: Array = []
	for label in ["A", "B"]:
		if sites.has(label) and sites[label] is Vector3:
			labels.append(label)
	if labels.is_empty():
		return ""
	if labels.size() == 1:
		return String(labels[0])
	var best := String(labels[0])
	var best_score := -INF
	for label in labels:
		var cost := origin.distance_to(sites[label] as Vector3)
		var score := (
			-cost * ROUTE_WEIGHT
			- float(pressure.get(label, 0)) * PRESSURE_WEIGHT
			+ rng.randf_range(0.0, JITTER_M)
		)
		if score > best_score:
			best_score = score
			best = String(label)
	return best


static func support_site(attack_site: String) -> String:
	"""The other site; the support pair widens the threat instead of stacking."""
	return "B" if attack_site == "A" else "A"


static func split_defenders(count: int, focus: String) -> Array:
	"""Alternate sites starting from `focus`, so no site is ever left empty.

	Five defenders with focus A give A,B,A,B,A (3/2). The alternation is
	deliberate: it keeps a minimum presence everywhere instead of a 5/0 split,
	while still giving the focus site one extra body.
	"""
	var out: Array = []
	if count <= 0:
		return out
	var first := "A" if focus != "B" else "B"
	var second := "B" if first == "A" else "A"
	for index in range(count):
		out.append(first if index % 2 == 0 else second)
	return out


static func should_rotate(
	my_site: String,
	report_site: String,
	seconds_left: float,
	travel_seconds: float,
	has_defuse_kit: bool
) -> bool:
	"""Rotate only when the trip plus a full defuse still fits the clock."""
	if report_site.is_empty() or report_site == my_site:
		return false
	if travel_seconds < 0.0 or travel_seconds > 600.0:
		return false
	var need := travel_seconds + (5.0 if has_defuse_kit else 10.0) + ROTATE_MARGIN_S
	return seconds_left >= need


static func choose_reinforcement(members: Array, intel: Dictionary) -> Dictionary:
	"""Pick at most one defender to move to the site that actually has contact.

	`members` is `[{id, site, travel: {"A": seconds, "B": seconds}}]` built from
	live actors; `intel` is `{site: known_enemy_count}` fed only by teammate
	reports and teammate deaths. Rules:

	* the threatened site must be the one with the most intel and at least
	  `REINFORCE_MIN_INTEL` contacts (or be flagged by a death, which is passed
	  in as intel of at least that value);
	* the threatened site must have fewer defenders than the donor site, so the
	  move evens the split instead of stacking one side;
	* the donor site must keep at least one defender;
	* the donor closest by travel time goes.

	Returning `{}` means "do not change anything", which is the anti-thrash
	default.
	"""
	var counts := {"A": 0, "B": 0}
	for member in members:
		var site := String(member.get("site", ""))
		if counts.has(site):
			counts[site] += 1
	var threatened := ""
	var max_intel := 0
	for label in ["A", "B"]:
		var value := int(intel.get(label, 0))
		if value > max_intel:
			max_intel = value
			threatened = label
	if threatened.is_empty() or max_intel < REINFORCE_MIN_INTEL:
		return {}
	var donor := "B" if threatened == "A" else "A"
	if int(counts[threatened]) >= int(counts[donor]):
		return {}
	if int(counts[donor]) <= 1:
		return {}
	var best_id := 0
	var best_travel := INF
	for member in members:
		if String(member.get("site", "")) != donor:
			continue
		var travel_table: Dictionary = member.get("travel", {}) as Dictionary
		var travel := float(travel_table.get(threatened, INF))
		if travel < best_travel:
			best_travel = travel
			best_id = int(member.get("id", 0))
	if best_id == 0 or not is_finite(best_travel):
		return {}
	return {
		"id": best_id,
		"site": threatened,
		"travel_seconds": best_travel,
		"reason": "reinforce",
	}


static func choose_supporter(members: Array, max_travel: float = SUPPORT_MAX_TRAVEL_S) -> Dictionary:
	"""Pick one defender to join a teammate's fight, never the whole squad.

	`members` is `[{id, site, in_fight, fight_travel}]` from live actors. Rules:

	* somebody must actually be in a fight (`in_fight`), otherwise there is
	  nothing to support;
	* the supporter cannot be a fighter already;
	* its site must keep at least one defender, so support never empties a site;
	* the trip must be finite, more than half a second and within `max_travel`;
	* the closest candidate by path time goes, and only one is ever returned.

	`{}` means "no support task", which is the default and the anti-stacking
	result.
	"""
	var fighters := 0
	var counts := {"A": 0, "B": 0}
	for member in members:
		if bool(member.get("in_fight", false)):
			fighters += 1
		var site := String(member.get("site", ""))
		if counts.has(site):
			counts[site] += 1
	if fighters == 0:
		return {}
	var best_id := 0
	var best_travel := INF
	var best_site := ""
	for member in members:
		if bool(member.get("in_fight", false)) or bool(member.get("exclude", false)):
			continue
		var travel := float(member.get("fight_travel", INF))
		if not is_finite(travel) or travel < 0.5 or travel > max_travel:
			continue
		var site := String(member.get("site", ""))
		if counts.has(site) and int(counts[site]) <= 1:
			continue
		if travel < best_travel:
			best_travel = travel
			best_id = int(member.get("id", 0))
			best_site = site
	if best_id == 0:
		return {}
	return {"id": best_id, "travel_seconds": best_travel, "site": best_site}


static func plan_retake(members: Array, seconds_left: float) -> Dictionary:
	"""Split the surviving defenders into retakers and savers by the clock.

	`members` is `[{id, bomb_travel, has_kit}]`. A defender may retake only if
	the remaining clock covers the walk plus a full defuse plus the margin; the
	rest are told to save. `reason` is "clock" when nobody can make it, which is
	the honest signal that the round is lost rather than a retake that fails.
	"""
	var retake: Array = []
	var save: Array = []
	var eligible: Array = []
	for member in members:
		var id := int(member.get("id", 0))
		var travel := float(member.get("bomb_travel", INF))
		var defuse := DEFUSE_SECONDS_WITH_KIT if bool(member.get("has_kit", false)) else DEFUSE_SECONDS_WITHOUT_KIT
		if is_finite(travel) and seconds_left >= travel + defuse + ROTATE_MARGIN_S:
			eligible.append({"id": id, "travel": travel})
		else:
			save.append(id)
	eligible.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return float(a["travel"]) < float(b["travel"])
	)
	for entry in eligible:
		retake.append(int(entry["id"]))
	return {
		"retake": retake,
		"save": save,
		"reason": "retake" if not retake.is_empty() else "clock",
	}
