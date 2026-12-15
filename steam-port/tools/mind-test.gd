extends SceneTree

# Unit tests for mods/bot_mind.gd (the BotMind.cs port).
#
# The model is pure logic, so it can be exercised without the game: a Dictionary
# stands in for MP_GameStateManager, since the port only ever calls get() on it.
#
# Run it with tools/run-mind-test.sh, or by hand from a throwaway Godot 4.1
# project that has this file at res://mind_test.gd and the mods at res://mods/:
#
#   godot --headless --path <project> --script res://mind_test.gd

var mind_script = null
var failures := 0
var checks := 0

func _init() -> void:
	mind_script = load("res://mods/bot_mind.gd")
	if mind_script == null:
		print("could not load bot_mind.gd")
		quit(2)
		return

	test_scaling_and_counts()
	test_pop_with_observed()
	test_unseen_pops_only_lower_min()
	test_forced_blank()
	test_forced_live()
	test_learn_top_and_bottom()
	test_learn_position_and_phone()
	test_chamber_flipped()
	test_chamber_flip_follows_deduction()
	test_missing_visible_split_is_not_read_from_gun()
	test_reload_forgets_position()
	test_empty_mind()

	print("")
	print("%d checks, %d failure(s)" % [checks, failures])
	quit(0 if failures == 0 else 1)

# --- helpers ---------------------------------------------------------------

func state(root_index : int, gun : Array, visible : Array = []) -> Dictionary:
	return {
		"MAIN_active_round_index": root_index,
		"MAIN_active_sequence_dict": {
			"sequence_in_shotgun": gun,
			"sequence_visible": visible if visible.size() > 0 else gun.duplicate(),
			"sequence": visible if visible.size() > 0 else gun.duplicate(),
		},
	}

func fresh():
	return mind_script.new()

func check(name : String, condition : bool, detail : String = "") -> void:
	checks += 1
	if condition:
		print("PASS  " + name)
	else:
		failures += 1
		print("FAIL  " + name + ("" if detail == "" else "  <- " + detail))

# --- tests -----------------------------------------------------------------

func test_scaling_and_counts() -> void:
	var m = fresh()
	m.sync(state(0, ["live", "blank", "live", "blank"]), null, 1, 4, 2)
	check("load: 4 shells tracked", m.remaining() == 4, m.summary())
	check("load: live count is 2", m.live_at_least() == 2 and m.live_at_most() == 2, m.summary())
	check("load: count is not uncertain", !m.uncertain(), m.summary())
	check("load: chamber unknown", !bool(m.top_known()["known"]), m.summary())
	check("load: chance is half", is_equal_approx(m.live_chance(), 0.5), str(m.live_chance()))
	check("load: blanks at least 2", m.blank_at_least() == 2, m.summary())

func test_pop_with_observed() -> void:
	var m = fresh()
	m.sync(state(0, ["live", "blank", "blank"]), null, 1, 3, 1)
	m.sync(state(0, ["blank", "blank"]), "live", 1, 3, 1)
	check("observed live lowers the count", m.live_at_least() == 0 and m.live_at_most() == 0, m.summary())
	check("observed live: two shells left", m.remaining() == 2, m.summary())
	check("observed live: chamber now forced blank", bool(m.top_known()["known"]) and m.top_known()["type"] == "blank", m.summary())

func test_unseen_pops_only_lower_min() -> void:
	var m = fresh()
	m.sync(state(0, ["live", "live", "blank", "blank"]), null, 1, 4, 2)
	# Two shells left the gun between ticks; the table only saw the first.
	m.sync(state(0, ["blank", "blank"]), "live", 1, 4, 2)
	check("two pops: one live known gone", m.live_at_least() == 0, m.summary())
	check("two pops: the unseen one may have been live", m.live_at_most() == 1, m.summary())
	check("two pops: count is uncertain", m.uncertain(), m.summary())
	check("two pops: chamber not knowable", !bool(m.top_known()["known"]), m.summary())

func test_forced_blank() -> void:
	var m = fresh()
	m.sync(state(0, ["blank", "blank"]), null, 1, 2, 0)
	check("no live rounds left: chamber is blank", bool(m.top_known()["known"]) and m.top_known()["type"] == "blank", m.summary())
	check("no live rounds left: chance is zero", is_equal_approx(m.live_chance(), 0.0), str(m.live_chance()))

func test_forced_live() -> void:
	var m = fresh()
	m.sync(state(0, ["live", "live"]), null, 1, 2, 2)
	check("all live: chamber must be live", bool(m.top_known()["known"]) and m.top_known()["type"] == "live", m.summary())
	check("all live: chance is one", is_equal_approx(m.live_chance(), 1.0), str(m.live_chance()))

func test_learn_top_and_bottom() -> void:
	var m = fresh()
	m.sync(state(0, ["live", "blank", "live", "blank"]), null, 1, 4, 2)
	m.learn_top("blank")
	check("magnifier: chamber known blank", bool(m.top_known()["known"]) and m.top_known()["type"] == "blank", m.summary())
	check("magnifier: chance drops to zero", is_equal_approx(m.live_chance(), 0.0), str(m.live_chance()))
	check("magnifier: still believes two live rounds exist", m.live_at_most() == 2, m.summary())
	m.learn_top("live")
	check("magnifier again: chamber known live", m.top_known()["type"] == "live", m.summary())
	# The gun still holds two live rounds and the bot has only named one of them,
	# so the count must not drop below two.
	check("magnifier again: known live kept in the count", m.live_at_least() == 2, m.summary())

func test_learn_position_and_phone() -> void:
	# One live round, and the phone named where it is: every other position is
	# forced blank, so another call would tell this bot nothing.
	var m = fresh()
	m.sync(state(0, ["blank", "blank", "blank", "live"]), null, 1, 4, 1)
	m.learn_position(3, "live")
	check("phone: position learned", m.live_at_least() == 1 and m.live_at_most() == 1, m.summary())
	check("phone: nothing left to reveal", !m.phone_would_tell(4), m.summary())

	var m2 = fresh()
	m2.sync(state(0, ["live", "blank", "live", "blank"]), null, 1, 4, 2)
	check("phone: would tell before a call", m2.phone_would_tell(4), m2.summary())
	check("phone: gun of two is not worth calling", !m2.phone_would_tell(2), m2.summary())
	check("phone: unknown from index 2", m2.any_unknown_from(2), m2.summary())
	m2.learn_position(2, "blank")
	m2.learn_position(3, "blank")
	check("phone: nothing unknown from index 2 after reveals", !m2.any_unknown_from(2), m2.summary())

func test_chamber_flipped() -> void:
	var known = fresh()
	known.sync(state(0, ["live", "blank"]), null, 1, 2, 1)
	known.learn_top("blank")
	known.chamber_flipped()
	check("inverter on a known blank makes it live", known.top_known()["type"] == "live", known.summary())
	check("inverter: the count follows the shell", known.live_at_most() == 2, known.summary())

	var unknown = fresh()
	unknown.sync(state(0, ["live", "live", "blank", "blank"]), null, 1, 4, 2)
	unknown.chamber_flipped()
	check("inverter on an unknown widens the count down", unknown.live_at_least() == 1, unknown.summary())
	check("inverter on an unknown widens the count up", unknown.live_at_most() == 3, unknown.summary())
	check("inverter: still uncertain", unknown.uncertain(), unknown.summary())

func test_chamber_flip_follows_deduction() -> void:
	var m = fresh()
	# No live rounds left in the count: the chamber is known blank without a look.
	m.sync(state(0, ["blank", "blank"]), null, 1, 2, 0)
	check("deduced blank before flip", bool(m.top_known()["known"]) and m.top_known()["type"] == "blank", m.summary())
	m.chamber_flipped()
	check("inverter on a deduced blank makes it live", bool(m.top_known()["known"]) and m.top_known()["type"] == "live", m.summary())
	check("count follows the deduced flip", m.live_at_most() == 1 and m.live_at_least() == 1, m.summary())

func test_missing_visible_split_is_not_read_from_gun() -> void:
	var m = fresh()
	# The public list does not describe this gun: nothing may be counted, and in
	# particular the shuffled sequence must not be used as a fallback.
	var bad = {
		"MAIN_active_round_index": 0,
		"MAIN_active_sequence_dict": {
			"sequence_in_shotgun": ["live", "live", "live"],
			"sequence_visible": ["live"],
		},
	}
	m.sync(bad, null, 1, 3, -1)
	check("bad visible split: count stays open", m.live_at_least() == 0 and m.live_at_most() == 3, m.summary())
	check("bad visible split: chamber unknown", !bool(m.top_known()["known"]), m.summary())

	var m2 = fresh()
	m2.sync(state(0, ["live", "blank"]), null, 1, 2, 1)
	var bad_next = bad.duplicate(true)
	bad_next["MAIN_active_round_index"] = 1
	m2.sync(bad_next, null, 1, 2, 1)
	check("refill with bad visible split: count stays open", m2.live_at_least() == 0 and m2.live_at_most() == 3, m2.summary())

func test_reload_forgets_position() -> void:
	var m = fresh()
	m.sync(state(0, ["live", "blank"]), null, 1, 2, 1)
	m.learn_top("live")
	check("before reload: chamber known", bool(m.top_known()["known"]), m.summary())
	# A new load: new serial, longer gun. Nothing from the old one may survive.
	m.sync(state(1, ["blank", "blank", "blank", "blank", "blank", "blank"]), null, 2, 6, 0)
	check("reload: gun replaced", m.remaining() == 6, m.summary())
	check("reload: old position forgotten", !bool(m.top_known()["known"]) or m.top_known()["type"] == "blank", m.summary())
	check("reload: count restarted from the loader", m.live_at_most() == 0, m.summary())

func test_empty_mind() -> void:
	var m = fresh()
	check("empty: chance is half", is_equal_approx(m.live_chance(), 0.5), str(m.live_chance()))
	check("empty: chamber unknown", !bool(m.top_known()["known"]), m.summary())
	check("empty: phone is pointless", !m.phone_would_tell(6), m.summary())
	m.chamber_flipped()
	m.learn_top("live")
	check("empty: no crash on use", m.remaining() == 0, m.summary())
