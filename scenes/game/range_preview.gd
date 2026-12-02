extends RefCounted

# Phone layout: "would this hand card hit if I struck with it right now?"
#
# A read-only estimate built from the current arena state. It does not run the game engine; it
# replays the parts of a strike that decide whether the attack reaches the opponent:
#  * the card's "before" effects, plus "before" effects from your boosts and character (advance,
#    close, retreat, push, pull, choices, force / gauge spent for movement or range), moving both
#    fighters the way Player.move_in_direction_by_amount does (passing through the opponent,
#    the arena walls, extra widths, movement limits, can't-move / can't-be-pushed effects);
#  * range changes from the card, your boosts and character, and the opponent's boosts that
#    change your range (rangeup with "opponent", rangeup_both_players);
#  * the opponent's dodges from their boosts and character: dodge_at_range (measured from where
#    your attack comes from after your before effects), dodge_attacks, dodge_normals.
# Choices you make (choice effects, how much force / gauge to spend, Critical, EX) are all tried:
# the card counts as in range if any way of playing it reaches.
# Things that depend on the opponent's attack (their speed, their own before movement) are
# unknown and ignored. Conditions this doesn't know count as not met.

const MAX_STATES := 256

# (buddies: Player.get_buddy_location() is -1 when there is none in play, or no buddy at all;
# is_buddy_in_play() can't be used for characters without one)
# Returns true if the card can hit. `lg` is the LocalGame (or a RemoteGame's local copy).
static func card_can_hit(lg, me, opp, card) -> bool:
	if lg == null or me == null or opp == null or card == null:
		return false
	var defn : Dictionary = card.definition
	if str(defn.get("range_min", -1)) == "-1" or str(defn.get("type", "")) == "":
		return false
	if defn.get("gauge_cost", 0) is int and int(defn.get("gauge_cost", 0)) > me.gauge.size():
		return false # (can't pay for it)
	var gauge_cost : int = int(defn.get("gauge_cost", 0)) if defn.get("gauge_cost", 0) is int else 0
	var ctx := {
		"lg": lg, "me": me, "opp": opp, "card": card, "defn": defn,
		"is_special": str(defn.get("type", "")) == "special",
		"is_normal": str(defn.get("type", "")) == "normal",
		"is_ultra": str(defn.get("type", "")) == "ultra",
		"can_crit": me.gauge.size() > gauge_cost,
		"can_ex": _has_copy_in_hand(me, card),
	}
	var start := {
		"me": int(me.arena_location), "opp": int(opp.arena_location),
		"passed": false, "rmin": 0, "rmax": 0, "no_hit": false, "from_buddy": false,
		"force": _force_available(me, card), "gauge": maxi(0, me.gauge.size() - gauge_cost),
	}
	var states : Array = [start]
	for effect in _effects(lg, "before", me, card):
		var next : Array = []
		for st in states:
			next += _apply(effect, st, ctx)
			if next.size() > MAX_STATES:
				break
		states = next
	var mods : Array = _effects(lg, "during_strike", me, card)
	# (effects your character adds to the attack when it is set: Chun-Li's "+0-1 Range per
	# boost", Cammy's "your range includes the opponent if you moved past them")
	for se in _effects(lg, "set_strike", me, card):
		var se_added = se.get("added_effect")
		if str(se.get("effect_type", "")) == "add_attack_effect" and se_added is Dictionary \
				and str(se_added.get("timing", "")) == "during_strike":
			var ae : Dictionary = se_added.duplicate(true)
			if se.has("condition") and not ae.has("condition"):
				ae["condition"] = se["condition"]
			mods.append(ae)
	var opp_effects : Array = _effects(lg, "during_strike", opp, null)
	for st in states:
		if _hits(st, mods, opp_effects, ctx):
			return true
	return false

# The card's Speed if you struck with it now: its printed Speed plus the speedups that certainly
# apply from your boosts, character and the card itself (during the strike or when set; choices,
# EX and Critical aren't counted), less the opponent's boosts that lower your Speed. -1 if the
# card's Speed isn't a number.
static func card_speed(lg, me, opp, card) -> int:
	if lg == null or me == null or opp == null or card == null:
		return -1
	var defn : Dictionary = card.definition
	var spd = defn.get("speed", null)
	if not (spd is int or spd is float):
		return -1
	var total := int(spd)
	var gauge_cost : int = int(defn.get("gauge_cost", 0)) if defn.get("gauge_cost", 0) is int else 0
	var ctx := {
		"lg": lg, "me": me, "opp": opp, "card": card, "defn": defn,
		"is_special": str(defn.get("type", "")) == "special",
		"is_normal": str(defn.get("type", "")) == "normal",
		"is_ultra": str(defn.get("type", "")) == "ultra",
		"can_crit": false, "can_ex": false,
	}
	var st := {
		"me": int(me.arena_location), "opp": int(opp.arena_location),
		"passed": false, "rmin": 0, "rmax": 0, "no_hit": false, "from_buddy": false,
		"force": 0, "gauge": maxi(0, me.gauge.size() - gauge_cost),
	}
	for timing in ["during_strike", "set_strike"]:
		for e in _effects(lg, timing, me, card):
			total += _speed_of(e, st, ctx, false)
		for e in _effects(lg, timing, opp, null):
			total += _speed_of(e, st, ctx, true)
	return total

# The Speed an effect (and what's chained to it) certainly gives you; `from_opp`: an effect of
# the opponent's (only those aimed at you count).
static func _speed_of(e, st : Dictionary, ctx : Dictionary, from_opp : bool) -> int:
	if not e is Dictionary:
		return 0
	if str(e.get("condition", "")) != "" and _cond(e, st, ctx) != 1:
		return 0
	var out := 0
	if str(e.get("effect_type", "")) == "speedup" and (e.get("amount", 0) is int or e.get("amount", 0) is float):
		if bool(e.get("opponent", false)) == from_opp:
			out += int(e["amount"])
	if e.has("and"):
		out += _speed_of(e["and"], st, ctx, from_opp)
	return out

static func _effects(lg, timing : String, player, card) -> Array:
	var out : Array = []
	for e in lg.get_all_effects_for_timing(timing, player, card, true):
		if e is Dictionary:
			out.append(e)
	return out

static func _has_copy_in_hand(me, card) -> bool:
	for c in me.hand:
		if c != card and c.id != card.id and str(c.definition.get("id", "")) == str(card.definition.get("id", "")):
			return true
	return false

# Force you could spend besides the attack itself: 1 per hand card (2 for ultras) plus 1 per gauge card.
static func _force_available(me, card) -> int:
	var f := 0
	for c in me.hand:
		if c == card or c.id == card.id:
			continue
		f += 2 if str(c.definition.get("type", "")) == "ultra" else 1
	return f + me.gauge.size()

# ---- conditions ------------------------------------------------------------------------------
# 1 = met, 0 = not met, 2 = your choice (try both).
static func _cond(effect : Dictionary, st : Dictionary, ctx : Dictionary) -> int:
	var cond := str(effect.get("condition", ""))
	if cond == "":
		return 1
	var me = ctx["me"]
	var opp = ctx["opp"]
	var amt = effect.get("condition_amount", 0)
	match cond:
		"advanced_through": return 1 if st["passed"] else 0
		"not_advanced_through": return 0 if st["passed"] else 1
		"initiated_strike": return 1
		"not_initiated_strike": return 0
		"exceeded": return 1 if me.exceeded else 0
		"not_exceeded": return 0 if me.exceeded else 1
		"is_critical": return 2 if ctx["can_crit"] else 0
		"is_not_critical": return 2 if ctx["can_crit"] else 1
		"is_ex_strike": return 2 if ctx["can_ex"] else 0
		"is_infused": return 1 if me.is_infused() else 0
		"is_not_infused": return 0 if me.is_infused() else 1
		"is_normal_attack": return 1 if ctx["is_normal"] else 0
		"is_special_attack": return 1 if ctx["is_special"] else 0
		"is_special_or_ultra_attack": return 1 if (ctx["is_special"] or ctx["is_ultra"]) else 0
		"boost_in_play": return 1 if me.get_boosts().size() > 0 else 0
		"min_cards_in_hand": return 1 if amt is int and me.hand.size() - 1 >= amt else 0
		"min_cards_in_gauge": return 1 if amt is int and me.gauge.size() >= amt else 0
		"at_edge_of_arena": return 1 if _at_edge(st["me"], me.extra_width) else 0
		"opponent_at_edge_of_arena": return 1 if _at_edge(st["opp"], opp.extra_width) else 0
		"range":
			if not amt is int: return 0
			return 1 if _dist(st, ctx) == amt else 0
		"range_greater_or_equal":
			if not amt is int: return 0
			return 1 if _far_dist(st, ctx) >= amt else 0
	return 0

static func _at_edge(loc : int, w : int) -> bool:
	return loc - w == Enums.MinArenaLocation or loc + w == Enums.MaxArenaLocation

# ---- movement --------------------------------------------------------------------------------
static func _overlap(a : int, aw : int, b : int, bw : int) -> bool:
	return (b - bw) <= (a + aw) and (b + bw) >= (a - aw)

# Port of Player.move_in_direction_by_amount (without buddies / stop-on-boost spaces).
static func _move(loc : int, w : int, other : int, ow : int, go_left : bool, amount : int,
		stop_at_other : bool, cannot_pass : bool) -> int:
	var dir := -1 if go_left else 1
	var lo := Enums.MinArenaLocation + w
	var hi := Enums.MaxArenaLocation - w
	var new_loc := loc
	for i in range(amount):
		var target := new_loc + dir
		if _overlap(target, w, other, ow):
			if stop_at_other or cannot_pass:
				break
			var test := clampi(target + dir, lo, hi)
			var no_open := false
			while _overlap(test, w, other, ow):
				var upd := clampi(test + dir, lo, hi)
				if upd == test:
					no_open = true
					break
				test = upd
			if no_open:
				break
			target = test
		var upd2 := clampi(target, lo, hi)
		if upd2 == new_loc:
			break
		new_loc = upd2
	return new_loc

static func _limit(me, amount : int) -> int:
	if me.exceeded and me.movement_limit_optional_exceeded:
		return amount
	return mini(amount, me.movement_limit)

static func _self_move(st : Dictionary, ctx : Dictionary, amount : int, kind : String) -> Dictionary:
	var me = ctx["me"]
	var opp = ctx["opp"]
	if me.cannot_move or (me.cannot_advance_or_close and (kind == "advance" or kind == "close")):
		return st
	amount = _limit(me, amount)
	var toward_left : bool = st["opp"] < st["me"]
	var go_left := toward_left if kind != "retreat" else not toward_left
	var n := st.duplicate()
	n["me"] = _move(st["me"], me.extra_width, st["opp"], opp.extra_width, go_left, amount,
		kind == "close", me.cannot_move_past_opponent)
	if (n["me"] < n["opp"]) != (st["me"] < st["opp"]):
		n["passed"] = true
	return n

static func _opp_move(st : Dictionary, ctx : Dictionary, amount : int, kind : String) -> Dictionary:
	var me = ctx["me"]
	var opp = ctx["opp"]
	if opp.ignore_push_and_pull or opp.strike_stat_boosts.ignore_push_and_pull:
		return st
	var opp_is_right : bool = st["opp"] > st["me"]
	var go_left := not opp_is_right if kind == "push" else opp_is_right
	var n := st.duplicate()
	n["opp"] = _move(st["opp"], opp.extra_width, st["me"], me.extra_width, go_left, amount,
		kind == "pull_not_past", false)
	return n

# ---- effects ---------------------------------------------------------------------------------
# Applies one effect (and its "and" chain) to a state; returns the possible resulting states.
static func _apply(effect, st : Dictionary, ctx : Dictionary) -> Array:
	if not effect is Dictionary:
		return [st]
	var c := _cond(effect, st, ctx)
	if c == 0:
		if effect.has("negative_condition_effect"):
			return _apply(effect["negative_condition_effect"], st, ctx)
		return [st]
	var results : Array = _apply_body(effect, st, ctx)
	if effect.has("and"):
		var chained : Array = []
		for r in results:
			chained += _apply(effect["and"], r, ctx)
		results = chained
	if c == 2:
		results.append(st) # (you may also play it the other way)
	return results

static func _apply_body(effect : Dictionary, st : Dictionary, ctx : Dictionary) -> Array:
	var t := str(effect.get("effect_type", ""))
	var amount = effect.get("amount", 0)
	match t:
		"advance", "close", "retreat":
			if amount is int:
				return [_self_move(st, ctx, amount, t)]
		"push", "pull", "pull_not_past":
			if amount is int:
				return [_opp_move(st, ctx, amount, t)]
		"rangeup":
			if effect.get("opponent", false):
				return [st]
			var a = effect.get("amount", 0)
			var b = effect.get("amount2", 0)
			if a is int and b is int:
				var n := st.duplicate()
				n["rmin"] += a
				n["rmax"] += b
				return [n]
		"attack_does_not_hit":
			var n := st.duplicate()
			n["no_hit"] = true
			return [n]
		"calculate_range_from_buddy":
			var n := st.duplicate()
			n["from_buddy"] = true
			return [n]
		"move_to_any_space":
			var out : Array = []
			var me = ctx["me"]
			var opp = ctx["opp"]
			for loc in range(Enums.MinArenaLocation + me.extra_width, Enums.MaxArenaLocation - me.extra_width + 1):
				if not _overlap(loc, me.extra_width, st["opp"], opp.extra_width):
					var n := st.duplicate()
					n["me"] = loc
					if (loc < st["opp"]) != (st["me"] < st["opp"]):
						n["passed"] = true
					out.append(n)
			return out if out.size() > 0 else [st]
		"choice":
			var out : Array = []
			for option in effect.get("choice", []):
				out += _apply(option, st, ctx)
			return out if out.size() > 0 else [st]
		"force_for_effect":
			return _pay_for_effect(effect, st, ctx, "force", "per_force_effect", "force_max")
		"gauge_for_effect":
			return _pay_for_effect(effect, st, ctx, "gauge", "per_gauge_effect", "gauge_max")
	return [st]

# Spend 0..N force / gauge: the per-unit effect N times, then the overall effect if anything was spent.
static func _pay_for_effect(effect : Dictionary, st : Dictionary, ctx : Dictionary, pool : String,
		per_key : String, max_key : String) -> Array:
	var cap : int = int(st[pool])
	var mx = effect.get(max_key, -1)
	if mx is int and mx >= 0:
		cap = mini(cap, mx)
	var per = effect.get(per_key)
	var overall = effect.get("overall_effect")
	var out : Array = []
	var lo := 1 if effect.get("required", false) and cap > 0 else 0
	for n in range(lo, cap + 1):
		var cur : Array = [st.duplicate()]
		cur[0][pool] = int(st[pool]) - n
		if per is Dictionary:
			for i in range(n):
				var nxt : Array = []
				for s in cur:
					nxt += _apply(per, s, ctx)
				cur = nxt
		if n > 0 and overall is Dictionary:
			var nxt2 : Array = []
			for s in cur:
				nxt2 += _apply(overall, s, ctx)
			cur = nxt2
		out += cur
		if out.size() > MAX_STATES:
			break
	return out

# ---- the hit test ----------------------------------------------------------------------------
static func _origin(st : Dictionary, ctx : Dictionary, target : int) -> int:
	var me = ctx["me"]
	if st["from_buddy"]:
		var bl0 : int = int(me.get_buddy_location())
		return bl0 if bl0 != -1 else -100
	var w : int = me.extra_width
	if target >= st["me"] - w and target <= st["me"] + w:
		return target
	return st["me"] - w if target < st["me"] else st["me"] + w

static func _dist(st : Dictionary, ctx : Dictionary) -> int:
	var opp = ctx["opp"]
	var best := 99
	for s in range(st["opp"] - opp.extra_width, st["opp"] + opp.extra_width + 1):
		best = mini(best, absi(_origin(st, ctx, s) - s))
	return best

static func _far_dist(st : Dictionary, ctx : Dictionary) -> int:
	var opp = ctx["opp"]
	var o := _origin(st, ctx, st["opp"])
	return maxi(absi(o - (st["opp"] - opp.extra_width)), absi(o - (st["opp"] + opp.extra_width)))

static func _base_range(value, st : Dictionary, ctx : Dictionary):
	if value is int:
		return value
	var me = ctx["me"]
	match str(value):
		"CARDS_IN_HAND": return me.hand.size() - 1
		"CARDS_IN_HAND_MAX_7": return mini(me.hand.size() - 1, 7)
		"TOTAL_POWER":
			var p = ctx["defn"].get("power", 0)
			return p if p is int else null
		"RANGE_TO_OPPONENT": return _dist(st, ctx)
		"INCLUDE_OPPONENT_IF_MOVED_PAST": return _dist(st, ctx) if st["passed"] else -1
	return null # (X and the like: unknown)

static func _hits(st : Dictionary, mods : Array, opp_effects : Array, ctx : Dictionary) -> bool:
	if st["no_hit"]:
		return false
	var me = ctx["me"]
	var opp = ctx["opp"]
	var defn : Dictionary = ctx["defn"]
	var rmin = _base_range(defn.get("range_min", -1), st, ctx)
	var rmax = _base_range(defn.get("range_max", -1), st, ctx)
	if rmin == null or rmax == null or rmin < 0:
		return false
	var lo : int = rmin + int(st["rmin"])
	var hi : int = rmax + int(st["rmax"])
	var from_buddy : bool = st["from_buddy"]
	var invert := false
	var include_opp := false
	# Range changes while striking: the card, your boosts / character, effects given to you.
	for e in mods:
		if _cond(e, st, ctx) == 0:
			continue
		var t := str(e.get("effect_type", ""))
		var a = e.get("amount", 0)
		var b = e.get("amount2", 0)
		if (t == "rangeup" and not e.get("opponent", false)) or t == "rangeup_both_players":
			if a is int and b is int and (not e.get("special_only", false) or ctx["is_special"]):
				lo += a
				hi += b
		elif t == "range_includes_if_moved_past":
			if st["passed"]:
				include_opp = true
		elif t in ["rangeup_per_boost_in_play", "rangeup_per_boost_modifier"] and a is int and b is int:
			var n : int = me.get_boosts().size()
			if e.get("all_boosts", false):
				n += opp.get_boosts().size()
			lo += a * n
			hi += b * n
		elif t == "rangeup_per_card_in_hand" and a is int and b is int:
			var hn : int = me.hand.size() - 1
			lo += a * hn
			hi += b * hn
		elif t == "attack_does_not_hit":
			return false
		elif t == "calculate_range_from_buddy":
			from_buddy = true
		elif t == "invert_range":
			invert = true
	# The opponent's boosts / character: changes to your range, and their dodges.
	var dodges : Array = []
	for e in opp_effects:
		if str(e.get("condition", "")) != "":
			continue # (conditions on their side: unknown here)
		var t := str(e.get("effect_type", ""))
		var a = e.get("amount", 0)
		var b = e.get("amount2", 0)
		match t:
			"rangeup":
				if e.get("opponent", false) and a is int and b is int \
						and (not e.get("special_only", false) or ctx["is_special"]):
					lo += a
					hi += b
			"rangeup_both_players":
				if a is int and b is int:
					lo += a
					hi += b
			"dodge_attacks":
				return false
			"dodge_normals":
				if ctx["is_normal"]:
					return false
			"dodge_at_range":
				if str(e.get("special_range", "")) == "OVERDRIVE_COUNT":
					var oc : int = opp.overdrive.size()
					dodges.append([oc, oc, false])
				elif e.get("range_min") is int and e.get("range_max") is int:
					dodges.append([int(e["range_min"]), int(e["range_max"]), e.has("from_buddy")])
	var s2 := st.duplicate()
	s2["from_buddy"] = from_buddy
	# In range?
	var in_range := false
	for s in range(st["opp"] - opp.extra_width, st["opp"] + opp.extra_width + 1):
		var d := absi(_origin(s2, ctx, s) - s)
		if lo <= d and d <= hi:
			in_range = true
			break
	if invert:
		in_range = not in_range
	if include_opp:
		in_range = true
	if not in_range:
		return false
	# Range dodges, measured from where the attack comes from.
	var origin := _origin(s2, ctx, st["opp"])
	for dg in dodges:
		if dg[2]:
			var bl : int = int(opp.get_buddy_location())
			if bl == -1:
				continue
			var bd := absi(_origin(s2, ctx, bl) - bl)
			if dg[0] <= bd and bd <= dg[1]:
				return false
		else:
			for s in range(st["opp"] - opp.extra_width, st["opp"] + opp.extra_width + 1):
				var dd := absi(origin - s)
				if dg[0] <= dd and dd <= dg[1]:
					return false
	return true
