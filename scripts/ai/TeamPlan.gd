extends RefCounted
## R59-A plan authority: the one place that owns a squad's strategic targets.
##
## `TeamBrain` stays pure rules; this object keeps the per-match state that makes
## a plan a plan: version, reason, assignment, intel age and a re-plan cooldown.
## A plan change is only published when the desired assignment really differs,
## so the individual brains cannot be nudged back and forth every frame.
##
## Scope of V1 (rules plus utility, no planner):
##   * CT: initial split, one-defender reinforcement on real intel or a
##     teammate death, then a retake/save split by the clock after the plant.
##   * T: initial site, plus one site switch when scouted intel shows the chosen
##     site is defended and the other one is not.
##
## The individual brain may still fight, reload and disengage; it just cannot
## rewrite the strategic target while an order is active.

const TeamBrain = preload("res://scripts/ai/TeamBrain.gd")

const REPLAN_COOLDOWN_S := 4.0
const INTEL_MEMORY_S := 12.0
const DEATH_INTEL := 2
const MAX_REINFORCEMENTS := 2
const T_SWITCH_MIN_SECONDS := 45.0
const T_SWITCH_INTEL_GAP := 2
## If the carrier can reach the current site inside this travel window, keep
## the plan: switching then throws away a plant that is already close.
const T_SWITCH_COMMIT_TRAVEL_S := 8.0
## Plant plus safety margin that must still fit after crossing to the new site.
const T_SWITCH_PLANT_BUFFER_S := 8.0
const SUPPORT_MAX_TRAVEL_S := 10.0
const SUPPORT_DURATION_S := 8.0
const SUPPORT_COOLDOWN_S := 10.0
const MAX_SUPPORT_TASKS := 3

var team: String = "CT"
var version: int = 1
var reason: String = "initial"
var orders: Dictionary = {}
## The T plan owns the attack site even if the carrier changes or the plan is
## exposed to a teammate's plant_site_label; derived per-tick targets never
## rewrite this value.
var attack_site: String = ""

var _base_orders: Dictionary = {}
var _tactical: Dictionary = {}
var _tactical_expires_at: float = -1.0
var _support_cooldown_until: float = 0.0
var _support_count := 0
var _last_change_at: float = -1000.0
var _intel: Dictionary = {}
var _deaths: Dictionary = {}
var _phase: String = "live"
var _rotations := 0
var _site_switch_used := false
var _pending_switch := false
var _pending_switch_site: String = ""


func configure(team_name: String) -> void:
	team = "T" if team_name == "T" else "CT"
	version = 1
	reason = "initial"
	orders.clear()
	attack_site = ""
	_base_orders.clear()
	_tactical.clear()
	_tactical_expires_at = -1.0
	_support_cooldown_until = 0.0
	_last_change_at = -1000.0
	_intel.clear()
	_deaths.clear()
	_phase = "live"
	_rotations = 0
	_site_switch_used = false
	_pending_switch = false
	_pending_switch_site = ""


func note_report(site: String, at_seconds: float) -> void:
	if site not in ["A", "B"]:
		return
	var entry: Dictionary = _intel.get(site, {}) as Dictionary
	if entry.is_empty() or at_seconds - float(entry.get("at", -999.0)) > INTEL_MEMORY_S:
		# A report older than the memory window must not carry its count into the
		# new window, or one fresh report would look like a whole squad.
		entry = {"count": 0, "at": at_seconds}
	entry["count"] = int(entry.get("count", 0)) + 1
	entry["at"] = at_seconds
	_intel[site] = entry


func intel_count(now: float, site: String) -> int:
	var counts := _intel_counts(now, false)
	return int(counts.get(site, 0))


func note_death(site: String, at_seconds: float) -> void:
	if site not in ["A", "B"]:
		return
	_deaths[site] = at_seconds


func has_intel(now: float) -> bool:
	var counts := _intel_counts(now, false)
	return int(counts.get("A", 0)) + int(counts.get("B", 0)) > 0


func register_initial(members: Array) -> Dictionary:
	orders.clear()
	for member in members:
		orders[int(member.get("id", 0))] = {
			"role": String(member.get("role", "defend_site")),
			"site": String(member.get("site", "")),
			"reason": "initial",
		}
	_base_orders = orders.duplicate(true)
	_tactical.clear()
	_tactical_expires_at = -1.0
	_support_cooldown_until = 0.0
	_support_count = 0
	version = 1
	reason = "initial"
	_last_change_at = -1000.0
	_rotations = 0
	_site_switch_used = false
	_pending_switch_site = ""
	attack_site = ""
	if team == "T":
		for member in members:
			if String(member.get("role", "")) == "plant":
				attack_site = String(member.get("site", ""))
				break
		if attack_site not in ["A", "B"]:
			attack_site = ""
			for member in members:
				var site := String(member.get("site", ""))
				if site in ["A", "B"]:
					attack_site = site
					break
	return orders


func update(now: float, ctx: Dictionary) -> Dictionary:
	var phase := String(ctx.get("phase", "live"))
	var urgent := phase != _phase and phase == "planted"
	_phase = phase
	_pending_switch = false
	_pending_switch_site = ""
	var changed := false
	var next_reason := reason

	var desired := _desired_orders(now, ctx)
	if String(ctx.get("reason", "")) == "carrier_reassigned":
		# A living carrier taking over must not wait behind an unrelated
		# reinforcement cooldown; the old carrier already died in this cycle.
		urgent = true
	if not desired.is_empty() and not _same_orders(desired):
		if urgent or now - _last_change_at >= REPLAN_COOLDOWN_S:
			_base_orders = desired
			_last_change_at = now
			changed = true
			next_reason = String(ctx.get("reason", phase))
			if team == "CT" and phase == "live":
				_rotations += 1
				# A used report must not justify a second rotation; that is the
				# thrash this clears for.
				_intel.clear()
				_deaths.clear()
			if _pending_switch:
				_site_switch_used = true
				if _pending_switch_site in ["A", "B"]:
					attack_site = _pending_switch_site

	var tactical_change := _update_tactical(now, ctx)
	if not tactical_change.is_empty():
		changed = true
		next_reason = tactical_change

	if not changed:
		return {"changed": false, "version": version, "orders": orders, "reason": reason}
	orders = _merged_orders()
	version += 1
	reason = next_reason
	return {"changed": true, "version": version, "orders": orders, "reason": reason}


func snapshot() -> Dictionary:
	return {
		"team": team,
		"version": version,
		"reason": reason,
		"attack_site": attack_site,
		"site_switch_used": _site_switch_used,
		"rotations": _rotations,
		"tactical": _tactical.duplicate(true),
		"orders": orders.duplicate(true),
	}


func _update_tactical(now: float, ctx: Dictionary) -> String:
	if not _tactical.is_empty():
		var living_ids := {}
		var carrier_ids := {}
		for member in ctx.get("members", []) as Array:
			var member_id := int(member.get("id", 0))
			living_ids[member_id] = true
			if bool(member.get("carrier", false)):
				carrier_ids[member_id] = true
		for tactical_id in _tactical:
			var tid := int(tactical_id)
			var base: Dictionary = _base_orders.get(tid, {}) as Dictionary
			var stale := (
				not living_ids.has(tid)
				or bool(carrier_ids.get(tid, false))
				or String(base.get("role", "")) == "plant"
			)
			if stale:
				_tactical.clear()
				_tactical_expires_at = -1.0
				_support_cooldown_until = now + SUPPORT_COOLDOWN_S
				_last_change_at = now
				return "support_cancelled"
	if not _tactical.is_empty() and now >= _tactical_expires_at:
		_tactical.clear()
		_tactical_expires_at = -1.0
		_support_cooldown_until = now + SUPPORT_COOLDOWN_S
		_last_change_at = now
		return "support_expired"
	if String(ctx.get("phase", "live")) != "live":
		if not _tactical.is_empty():
			_tactical.clear()
			_tactical_expires_at = -1.0
			_last_change_at = now
			return "support_cancelled"
		return ""
	if not _tactical.is_empty() or now < _support_cooldown_until:
		return ""
	if _support_count >= MAX_SUPPORT_TASKS:
		return ""
	if now - _last_change_at < REPLAN_COOLDOWN_S:
		# Share one publication cooldown with the strategic layer so a support
		# task and a reinforcement/switch cannot stack within a few ticks.
		return ""
	var members: Array = ctx.get("members", []) as Array
	var choice := TeamBrain.choose_supporter(members, SUPPORT_MAX_TRAVEL_S)
	if choice.is_empty():
		return ""
	var fight_position: Vector3 = ctx.get("fight_position", Vector3.INF)
	if not fight_position.is_finite():
		return ""
	var id := int(choice.get("id", 0))
	var base: Dictionary = _base_orders.get(id, {}) as Dictionary
	_tactical[id] = {
		"role": "support_fight",
		"site": String(base.get("site", "")),
		"target": fight_position,
		"reason": "support_fight",
	}
	_tactical_expires_at = now + SUPPORT_DURATION_S
	_support_count += 1
	_last_change_at = now
	return "support_fight"


func _merged_orders() -> Dictionary:
	var out := _base_orders.duplicate(true)
	for id in _tactical:
		out[int(id)] = (_tactical[id] as Dictionary).duplicate(true)
	return out


func _desired_orders(now: float, ctx: Dictionary) -> Dictionary:
	if String(ctx.get("phase", "live")) == "planted":
		if team == "CT":
			return _desired_retake(ctx)
		# After the plant T only defends the bomb; keep the existing orders and
		# let the tactical layer clear any temporary task instead of switching
		# sites or issuing new support work.
		return {}
	if team == "CT":
		return _desired_reinforcement(now, ctx)
	var reassigned := _desired_carrier_reconcile(ctx)
	if not reassigned.is_empty():
		return reassigned
	return _desired_t_switch(now, ctx)


func _desired_carrier_reconcile(ctx: Dictionary) -> Dictionary:
	"""Keep the living carrier and the plan's T attack site in sync.

	When the original carrier dies and a teammate picks up C4, that teammate
	still has a support/diversion order in `_base_orders`. Without this rule the
	individual brain carries the bomb to a different site than the one the plan
	is steering the rest of the squad toward.
	"""
	var members: Array = ctx.get("members", []) as Array
	if members.is_empty():
		return {}
	var living := {}
	var carrier_id := 0
	for member in members:
		var id := int(member.get("id", 0))
		if id == 0:
			continue
		living[id] = true
		if bool(member.get("carrier", false)):
			carrier_id = id
	if carrier_id == 0:
		return {}
	var planned := attack_site if attack_site in ["A", "B"] else String(ctx.get("attack_site", ""))
	if planned not in ["A", "B"]:
		planned = ""
	var carrier_order: Dictionary = (_base_orders.get(carrier_id, {}) as Dictionary).duplicate(true)
	var needs_change := (
		carrier_order.is_empty()
		or String(carrier_order.get("role", "")) != "plant"
		or (planned != "" and String(carrier_order.get("site", "")) != planned)
	)
	if not needs_change:
		# A non-carrier death is handled by the tactical layer; it must not
		# look like a carrier reassignment and bypass the replan cooldown.
		for member in members:
			var member_id := int(member.get("id", 0))
			if member_id == carrier_id:
				continue
			var member_order: Dictionary = _base_orders.get(member_id, {}) as Dictionary
			if String(member_order.get("role", "")) == "plant":
				needs_change = true
				break
	if not needs_change:
		return {}
	var desired := {}
	for id in _base_orders:
		if living.has(int(id)):
			desired[int(id)] = (_base_orders[id] as Dictionary).duplicate(true)
	for id in desired:
		var order: Dictionary = desired[id] as Dictionary
		if int(id) == carrier_id:
			continue
		if String(order.get("role", "")) == "plant":
			order["role"] = "support" if String(order.get("site", "")) == planned else "diversion"
			order["reason"] = "carrier_reassigned"
	if carrier_order.is_empty():
		carrier_order = {"role": "plant", "site": planned, "reason": "carrier_reassigned"}
	else:
		carrier_order["role"] = "plant"
		if planned != "":
			carrier_order["site"] = planned
		carrier_order["reason"] = "carrier_reassigned"
	desired[carrier_id] = carrier_order
	if _tactical.has(carrier_id):
		# A temporary support task must never outrank the new carrier's plant
		# order in `_merged_orders()`.
		_tactical.erase(carrier_id)
		if _tactical.is_empty():
			_tactical_expires_at = -1.0
	ctx["reason"] = "carrier_reassigned"
	return desired


func _desired_retake(ctx: Dictionary) -> Dictionary:
	var members: Array = ctx.get("members", []) as Array
	if members.is_empty():
		return {}
	var result := TeamBrain.plan_retake(members, float(ctx.get("seconds_left", 0.0)))
	var bomb_site := String(ctx.get("bomb_site", ""))
	ctx["reason"] = String(result.get("reason", "retake"))
	var desired := {}
	for id in result.get("retake", []) as Array:
		desired[int(id)] = {"role": "retake", "site": bomb_site, "reason": "retake"}
	for id in result.get("save", []) as Array:
		desired[int(id)] = {"role": "save", "site": "", "reason": "clock"}
	return desired


func _desired_reinforcement(now: float, ctx: Dictionary) -> Dictionary:
	if _rotations >= MAX_REINFORCEMENTS:
		return {}
	var members: Array = ctx.get("members", []) as Array
	if members.is_empty():
		return {}
	var intel := _intel_counts(now, false)
	var move := TeamBrain.choose_reinforcement(members, intel)
	if move.is_empty():
		return {}
	var mover_id := int(move.get("id", 0))
	if mover_id == 0:
		return {}
	var desired := _copy_orders()
	var existing: Dictionary = desired.get(mover_id, {}) as Dictionary
	if String(existing.get("site", "")) == String(move.get("site", "")):
		return {}
	desired[mover_id] = {
		"role": "defend_site",
		"site": String(move.get("site", "")),
		"reason": "reinforce",
	}
	ctx["reason"] = "reinforce:%s" % String(move.get("site", ""))
	return desired


func _desired_t_switch(now: float, ctx: Dictionary) -> Dictionary:
	if _site_switch_used:
		return {}
	var planned := attack_site if attack_site in ["A", "B"] else String(ctx.get("attack_site", ""))
	if planned not in ["A", "B"]:
		return {}
	if float(ctx.get("seconds_left", 0.0)) <= T_SWITCH_MIN_SECONDS:
		return {}
	var intel := _intel_counts(now, false)
	var other := "B" if planned == "A" else "A"
	if int(intel.get(planned, 0)) - int(intel.get(other, 0)) < T_SWITCH_INTEL_GAP:
		return {}
	var members: Array = ctx.get("members", []) as Array
	var carrier_id := 0
	var carrier_travel: Dictionary = {}
	var support_id := 0
	var support_travel := INF
	for member in members:
		var id := int(member.get("id", 0))
		if bool(member.get("carrier", false)):
			carrier_id = id
			carrier_travel = member.get("travel", {}) as Dictionary
			continue
		var travel_table: Dictionary = member.get("travel", {}) as Dictionary
		var travel := float(travel_table.get(other, INF))
		if travel < support_travel:
			support_travel = travel
			support_id = id
	if carrier_id == 0:
		return {}
	# A carrier already close to the current plant keeps the plan; a switch that
	# cannot finish the crossing plus a plant inside the clock is not a plan.
	# Missing travel data is not proof of unreachability: never switch on it.
	if not carrier_travel.has(planned) or not carrier_travel.has(other):
		return {}
	var current_travel := float(carrier_travel.get(planned, INF))
	var other_travel := float(carrier_travel.get(other, INF))
	if current_travel <= T_SWITCH_COMMIT_TRAVEL_S:
		return {}
	if other_travel + T_SWITCH_PLANT_BUFFER_S > float(ctx.get("seconds_left", 0.0)):
		return {}
	var desired := _copy_orders()
	desired[carrier_id] = {"role": "plant", "site": other, "reason": "scouted_switch"}
	if support_id != 0:
		desired[support_id] = {"role": "support", "site": other, "reason": "scouted_switch"}
	for member in members:
		var id := int(member.get("id", 0))
		if id == carrier_id or id == support_id:
			continue
		desired[id] = {"role": "diversion", "site": planned, "reason": "scouted_switch"}
	_pending_switch = true
	_pending_switch_site = other
	ctx["reason"] = "scouted_switch:%s" % other
	return desired


func _intel_counts(now: float, consume_deaths: bool = true) -> Dictionary:
	var counts := {"A": 0, "B": 0}
	for label in ["A", "B"]:
		var entry: Dictionary = _intel.get(label, {}) as Dictionary
		if not entry.is_empty() and now - float(entry.get("at", -999.0)) <= INTEL_MEMORY_S:
			counts[label] = int(counts.get(label, 0)) + int(entry.get("count", 0))
		if _deaths.has(label) and now - float(_deaths[label]) <= INTEL_MEMORY_S:
			counts[label] = int(counts.get(label, 0)) + DEATH_INTEL
			if consume_deaths:
				_deaths.erase(label)
	return counts


func _copy_orders() -> Dictionary:
	return _base_orders.duplicate(true)


func _same_orders(other: Dictionary) -> bool:
	if other.size() != _base_orders.size():
		return false
	for id in other:
		var mine: Dictionary = _base_orders.get(id, {}) as Dictionary
		var theirs: Dictionary = other[id] as Dictionary
		if String(mine.get("role", "")) != String(theirs.get("role", "")):
			return false
		if String(mine.get("site", "")) != String(theirs.get("site", "")):
			return false
	return true
