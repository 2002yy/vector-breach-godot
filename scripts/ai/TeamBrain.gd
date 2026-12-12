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

const ROTATE_MARGIN_S := 3.0
const PRESSURE_WEIGHT := 12.0
const ROUTE_WEIGHT := 0.1
const ROUTE_SECONDS_WEIGHT := 1.2
const JITTER_SCORE := 3.0
const JITTER_M := 4.0


static func route_seconds(navigation, from: Vector3, to: Vector3, move_speed: float = 5.5) -> float:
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
