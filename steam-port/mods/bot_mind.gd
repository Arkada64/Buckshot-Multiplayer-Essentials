extends RefCounted

# ============================================================================
# What one bot is allowed to know about the gun, and nothing more.
#
# Port of BotSeats/BotMind.cs, logic for logic. The host can see the whole shell
# sequence, but a bot that reads it is cheating, so this model only ever holds
# what a seated player could learn at the table:
#
#  - the load itself: the loader shows every shell that goes in, so the number of
#    live and blank rounds is public knowledge ("sequence_visible", not the
#    shuffled "sequence_in_shotgun");
#  - every round that leaves the gun: a fired shell flies out and a racked (beer)
#    shell is shown before it is discarded, so both are public;
#  - a magnifier: the bot looks at the shell in the chamber and knows that one
#    position;
#  - a phone: the bot learns one later position, exactly the index the game's own
#    dialog picks;
#  - an inverter: the chambered round is flipped, which everybody sees happen and
#    nobody sees go which way - but a flip is a flip, so a bot that already knew
#    the chamber still knows it, and one that did not has widened its count by a
#    single round;
#  - pure reasoning: if the unknown positions outnumber the remaining live rounds,
#    every unknown position must be blank, and the other way round.
#
# Anything else stays unknown, which is why the bot sometimes has to guess.
#
# The shell type is the game's own string ("live" / "blank") rather than an enum,
# because that is what sequence_in_shotgun and sequence_visible hold. A null slot
# means "could be either", exactly like ShellType? in the original.
# ============================================================================

const LIVE := "live"
const BLANK := "blank"

# int.MinValue in the original: "no value seen yet". -1 is a real round index,
# so the sentinel has to be outside that range.
const NONE := -2147483648

# Known shells by position in the gun; null means "could be either".
var _slots : Array = []

var _round := NONE

# Which load this model is counting.
#
# The round manager builds a new gun for every sequence, and that is the only
# moment the whole list - and with it the public live/blank split - is replaced.
# Watching the gun's length is not enough: a reload can hand over a gun no longer
# than the shells the bot thought were left, and then the old count, and every
# position it had looked at, survived into a gun it never described.
var _load_serial := NONE

# How many live rounds are left in the gun, as a range.
#
# Only two things move these numbers: a round leaving the barrel (seen by the
# whole table) and an inverter (seen used, not seen flipping one way or the
# other). Nothing else is allowed to touch them - in particular the blanks are not
# counted at all, they are what is left over. A separate blank counter is what let
# the two drift apart until a bot believed a gun full of blanks still had live
# rounds in it and went looking for somebody to shoot.
var _live_min := 0
var _live_max := 0

var items_used_this_turn := 0

# Beers drunk in this turn segment, counted apart from the general item budget.
var beers_used_this_turn := 0

func remaining() -> int:
	return _slots.size()

# Most live rounds that can still be in the gun. This is the number the endgame
# hangs on: while it is zero, whatever is chambered is a blank no matter which
# position it came from.
func live_at_most() -> int:
	return mini(_slots.size(), _live_max)

func live_at_least() -> int:
	return maxi(0, _live_min)

# Fewest blanks that must still be in the gun.
func blank_at_least() -> int:
	return maxi(0, _slots.size() - live_at_most())

func blank_at_most() -> int:
	return maxi(0, _slots.size() - live_at_least())

# True while the count has slack in it, so every claim about it has to be hedged.
func uncertain() -> bool:
	return _live_min != _live_max

# Live rounds still in the gun, on the most optimistic reading of the count.
func live_left() -> int:
	return live_at_most()

func blank_left() -> int:
	return blank_at_least()

# Chance the chambered round is live. C# exposes this as a property; a function
# keeps the call sites readable in GDScript.
func live_chance() -> float:
	var top = top_known()
	if bool(top["known"]):
		return 1.0 if top["type"] == LIVE else 0.0
	var total = _slots.size()
	if total <= 0:
		return 0.5
	return (_live_min + _live_max) * 0.5 / float(total)

func begin_turn() -> void:
	items_used_this_turn = 0
	beers_used_this_turn = 0

# Mirrors the gun. "observed" is the shell that was in the chamber before it was
# fired or racked out - the one the whole table just watched leave the barrel.
func sync(game_state, observed, load_serial : int, load_shells : int, load_live : int) -> void:
	# A reload replaces the gun outright and the loader showed every shell going
	# in, so the length and the split are public. Starting the count from the
	# table's own numbers is what keeps a bot that was dead, being revived or off
	# the gun for a moment from carrying a count - or a looked-at position - into
	# a sequence it never described.
	if load_serial != _load_serial:
		_load_serial = load_serial
		_round = int(game_state.get("MAIN_active_round_index"))
		_reset(load_shells, load_live)
		return

	var sequence_dict = game_state.get("MAIN_active_sequence_dict")
	if sequence_dict == null or !(sequence_dict is Dictionary):
		return
	var gun = sequence_dict.get("sequence_in_shotgun")
	if gun == null:
		return

	if int(game_state.get("MAIN_active_round_index")) != _round:
		_round = int(game_state.get("MAIN_active_round_index"))
		_fill(game_state)
		return

	if gun.size() > _slots.size():
		_fill(game_state)
		return

	# Only the first round out of the gun is the one the table watched leave the
	# barrel. If several left between two ticks, the rest were never seen, and an
	# unseen round may have been live - handing the same observed shell to every
	# pop counted one live round as several and left the bot believing a loaded
	# gun was nearly all blanks.
	var popped := 0
	while _slots.size() > gun.size():
		_pop(observed if popped == 0 else null)
		popped += 1

func _reset(shells : int, live : int) -> void:
	_slots.clear()
	for i in shells:
		_slots.append(null)
	if live < 0:
		# No public split for this gun: nothing about the count is certain.
		_live_min = 0
		_live_max = shells
		return
	live = maxi(0, mini(live, shells))
	_live_min = live
	_live_max = live

func _fill(game_state) -> void:
	_slots.clear()
	var sequence_dict = game_state.get("MAIN_active_sequence_dict")
	var gun = null
	if sequence_dict != null and sequence_dict is Dictionary:
		gun = sequence_dict.get("sequence_in_shotgun")
	var count = 0 if gun == null else gun.size()
	for i in count:
		_slots.append(null)

	# The loader shows the rounds that are going in, so the split is public. The
	# shuffled order is not, and is never read here. If the public list does not
	# describe this gun, nothing is known: the count stays wide open instead of
	# falling back on the shuffled sequence.
	var shown = null
	if sequence_dict != null and sequence_dict is Dictionary:
		shown = sequence_dict.get("sequence_visible")
		if shown == null:
			shown = sequence_dict.get("sequence")
	var live := 0
	if shown != null and shown.size() == count:
		for shell in shown:
			if shell == LIVE:
				live += 1
		_live_min = live
		_live_max = live
	else:
		_live_min = 0
		_live_max = count

func _pop(observed) -> void:
	if _slots.is_empty():
		return
	var actual = observed if observed != null else _slots[0]
	if actual == LIVE:
		_lower_live()
	elif actual == null:
		# Two rounds left the gun between two ticks and only the first one was
		# seen. The unseen one may have been live, so the count can only have gone
		# down.
		_live_min = maxi(0, _live_min - 1)
	_slots.remove_at(0)
	_clamp()

# A magnifier was just used: the bot saw the chambered round.
func learn_top(type : String) -> void:
	if _slots.is_empty():
		return
	_slots[0] = type
	_clamp()

# A phone was just used: the game reveals one position from index 2 onwards.
func learn_position(index : int, type : String) -> void:
	if index >= 0 and index < _slots.size():
		_slots[index] = type
		_clamp()

# The chambered shell was flipped - by this bot's inverter or anybody else's. An
# inverter always turns the shell in the chamber into the other kind, so a bot that
# knew what was in there still knows: one known blank is now a known live round
# and the other way round. Only a bot that had not looked has to widen its count,
# and by exactly one round.
func chamber_flipped() -> void:
	if _slots.is_empty():
		return
	# What the bot knows is the chambered round, whether it looked at it or the
	# count forced it: a deduced blank is still a blank, and the flip turns it
	# into a live round. Only a chamber it cannot name widens the count by one.
	var top = top_known()
	if bool(top["known"]):
		if str(top["type"]) == BLANK:
			_slots[0] = LIVE
			_live_min += 1
			_live_max += 1
		else:
			_slots[0] = BLANK
			_lower_live()
	else:
		# It flipped something nobody could name: it may have turned a blank live
		# or a live round blank, so both ends of the count move out by one.
		_live_min = maxi(0, _live_min - 1)
		_live_max += 1
	_clamp()

# True when the chambered round can be named without looking: seen directly, or
# forced by the remaining live/blank split. Returns {"known": bool, "type": str}
# in place of the original's out parameter.
func top_known() -> Dictionary:
	var result = {"known": false, "type": BLANK}
	if _slots.is_empty():
		return result
	if _slots[0] != null:
		result["known"] = true
		result["type"] = _slots[0]
		return result

	var unknown := 0
	var known_live := 0
	for slot in _slots:
		if slot == null:
			unknown += 1
		elif slot == LIVE:
			known_live += 1
	if unknown == 0:
		return result

	# Live rounds only exist in the unknown positions. If the most the gun can
	# still hold is already accounted for by the positions this bot has looked at,
	# the chamber is blank - and if the least it must still hold fills every
	# unknown position, it is live.
	if live_at_most() - known_live <= 0:
		result["known"] = true
		result["type"] = BLANK
		return result
	if live_at_least() - known_live >= unknown:
		result["known"] = true
		result["type"] = LIVE
		return result
	return result

# True while any position at or beyond "index" is still unknown.
func any_unknown_from(index : int) -> bool:
	var i = maxi(0, index)
	while i < _slots.size():
		if _slots[i] == null:
			return true
		i += 1
	return false

# True when the phone could actually name something the bot does not already know.
#
# The game reads out one round between index 2 and index 6, and it says "How
# unfortunate" instead of naming anything when the gun holds two shells or fewer.
# A call that names a position this bot could already account for is spent for
# nothing, which is what made bots burn phones on a gun whose split was already
# decided.
func phone_would_tell(shells : int) -> bool:
	var last = mini(6, shells - 1)
	if last < 2 or _slots.is_empty():
		return false
	var unknown := 0
	var known_live := 0
	for slot in _slots:
		if slot == null:
			unknown += 1
		elif slot == LIVE:
			known_live += 1
	# Every unknown position is already pinned down by arithmetic, so there is
	# nothing to call about even though the positions themselves are unlooked at.
	if live_at_most() - known_live <= 0 or live_at_least() - known_live >= unknown:
		return false
	var i := 2
	while i <= last and i < _slots.size():
		if _slots[i] == null:
			return true
		i += 1
	return false

func summary() -> String:
	var top = top_known()
	var top_text = str(top["type"]) if bool(top["known"]) else "unknown"
	var live_text = ("%dL" % _live_max) if _live_min == _live_max else ("%d..%dL" % [_live_min, _live_max])
	return "top=%s gun=%d live=%s" % [top_text, _slots.size(), live_text]

func _lower_live() -> void:
	_live_min = maxi(0, _live_min - 1)
	_live_max = maxi(0, _live_max - 1)

# Keeps the count inside the gun. A position this bot has looked at is a fact, so
# the count can never claim fewer live rounds than the known ones.
func _clamp() -> void:
	var count = _slots.size()
	var known_live := 0
	for slot in _slots:
		if slot == LIVE:
			known_live += 1
	_live_max = mini(count, maxi(_live_max, known_live))
	_live_min = maxi(0, mini(_live_min, _live_max))
