extends SceneTree

# Unit tests for mods/bot_brain.gd (the BotBrain.cs port).
#
# The decisions are pure functions of a table snapshot and a mind, so they can be
# exercised without the game: a Dictionary stands in for MP_GameStateManager and
# a stub stands in for BotMind. Anything that sends a request needs the live host
# funnel and is not covered here.
#
# Run it with tools/run-tests.sh, or by hand from a throwaway Godot 4.1 project
# that has this file at res://brain_test.gd and the mods at res://mods/:
#
#   godot --headless --path <project> --script res://brain_test.gd

# A mind whose count can be dictated, so a decision can be tested for its exact
# reasons rather than for luck.
class FakeMind:
	var live := 1
	var blank := 1
	var is_uncertain := false
	var known := false
	var known_type := "blank"
	var phone_tells := true
	var items_used_this_turn := 0
	var beers_used_this_turn := 0

	func live_left() -> int: return live
	func blank_left() -> int: return blank
	func live_at_most() -> int: return live
	func live_at_least() -> int: return live
	func blank_at_least() -> int: return blank
	func blank_at_most() -> int: return blank
	func remaining() -> int: return live + blank
	func uncertain() -> bool: return is_uncertain
	func live_chance() -> float: return 0.5
	func top_known() -> Dictionary: return {"known": known, "type": known_type}
	func phone_would_tell(_shells : int) -> bool: return phone_tells
	func summary() -> String: return "fake"
	func begin_turn() -> void: pass
	func learn_top(_type : String) -> void: pass
	func learn_position(_index : int, _type : String) -> void: pass

# --- stands-in for the live host, so the packets the brain builds can be read ---

# A seat, and a game state, with the handful of properties the brain reads. Both
# are Nodes so the brain's gs.get(...) / props.get(...) take the engine's own
# lookup instead of a hand-written get().
class StubSeat extends Node:
	var socket_number := 0
	var user_name := "Bot"
	var health_current := 2
	var health_on_round_start := 2
	var is_jammed := false
	var is_stealing_item := false
	var state_manager = null

class StubGameState extends Node:
	var MAIN_inventory_by_socket := []
	var MAIN_active_sequence_dict := {"sequence_in_shotgun": ["blank", "live"]}
	var MAIN_barrel_sawed_off := false

	# Nothing is invalid here: the item rules are covered by test_choose_item.
	func GetPropertyInvalidItems(_props) -> Array:
		var invalid := []
		for i in range(12):
			invalid.append(false)
		return invalid

# The manager: whatever the brain sends is recorded, so a packet can be checked
# against what MP_PacketVerification demands of it.
class StubManager extends Node:
	var game_state = null
	var sent := []
	var _seats := []

	func seats() -> Array:
		return _seats

	func properties_of_socket(socket : int):
		for p in _seats:
			if int(p.socket_number) == socket:
				return p
		return null

	func request(alias : String, packet_id : int, extra : Dictionary) -> bool:
		sent.append({"alias": alias, "id": packet_id, "extra": extra})
		return true

	func flog(_text : String) -> void:
		pass

const HANDSaw := 1
const MAGNIFIER := 2
const JAMMER := 3
const CIGARETTE := 4
const BEER := 5
const PHONE := 6
const MEDICINE := 7
const ADRENALINE := 8
const INVERTER := 9
const REMOTE := 10

var brain = null
var failures := 0
var checks := 0

func _init() -> void:
	var script = load("res://mods/bot_brain.gd")
	if script == null:
		print("could not load bot_brain.gd")
		quit(2)
		return
	brain = script.new()
	brain.verbose = false

	test_magnifier_chance()
	test_choose_shot_target()
	test_pick_opponent()
	test_pick_glances()
	test_find_steal_target()
	test_find_jammer_target()
	test_next_player_dangerous()
	test_choose_item()
	test_glance_seconds()
	test_visible_split()
	test_request_shape()

	print("")
	print("%d checks, %d failure(s)" % [checks, failures])

	# The brain is a Node; freeing it keeps the engine's shutdown quiet.
	if brain != null:
		brain.free()
	quit(0 if failures == 0 else 1)

# --- helpers ---------------------------------------------------------------

func check(condition : bool, label : String) -> void:
	checks += 1
	if !condition:
		failures += 1
		print("FAIL: " + label)

func near(a : float, b : float) -> bool:
	return absf(a - b) < 0.0001

func mind(live : int, blank : int, known := false, known_type := "blank", uncertain := false) -> FakeMind:
	var m = FakeMind.new()
	m.live = live
	m.blank = blank
	m.known = known
	m.known_type = known_type
	m.is_uncertain = uncertain
	return m

# socket, health, items, jammed, health_start
func seat(socket : int, health : int, items := [], jammed := false, health_start := -1) -> Dictionary:
	var slots := {}
	for i in range(items.size()):
		if int(items[i]) > 0:
			slots[i] = int(items[i])
	return {
		"socket": socket,
		"health": health,
		"health_start": health if health_start < 0 else health_start,
		"dead": health <= 0,
		"jammed": jammed,
		"slots": slots,
	}

func game_state(gun : Array, sawed := false, order := "CW", turn := 0) -> Dictionary:
	return {
		"MAIN_active_sequence_dict": {"sequence_in_shotgun": gun},
		"MAIN_barrel_sawed_off": sawed,
		"MAIN_active_turn_order": order,
		"MAIN_active_current_turn_socket": turn,
	}

# --- magnifier -------------------------------------------------------------

func test_magnifier_chance() -> void:
	check(near(brain.magnifier_chance(mind(2, 2)), 0.95), "level count makes the glass a sure thing")
	check(near(brain.magnifier_chance(mind(3, 2)), 0.45), "one round apart halves the glass")
	check(near(brain.magnifier_chance(mind(4, 2)), 0.2), "two apart keeps the glass for later")
	check(near(brain.magnifier_chance(mind(5, 2)), 0.08), "a lopsided count saves the glass")
	check(near(brain.magnifier_chance(mind(2, 3, false, "blank", true)), 0.55),
		"an uncertain count still looks")

# --- choosing a target -----------------------------------------------------

func test_choose_shot_target() -> void:
	var table = [seat(0, 2), seat(1, 2), seat(2, 2)]

	check(brain.choose_shot_target(mind(1, 1, true, "blank"), {}, 0, table) == 0,
		"a named blank is fired at its own head")
	var live_target = brain.choose_shot_target(mind(1, 1, true, "live"), {}, 0, table)
	check(live_target != 0, "a named live round goes at somebody else")

	var empty_gun = mind(0, 2, false, "blank", true)
	check(brain.choose_shot_target(empty_gun, {}, 0, [seat(0, 1), seat(1, 2)]) == 0,
		"with no live rounds left a one-health bot still shoots itself")

	var risky = [seat(0, 1), seat(1, 2), seat(2, 2)]
	check(brain.choose_shot_target(mind(1, 1, false, "blank", true), {}, 0, risky) != 0,
		"a one-health bot never gambles on itself")

	var blank_heavy = [seat(0, 2), seat(1, 2), seat(2, 2)]
	check(brain.choose_shot_target(mind(1, 3, false, "blank", true), {}, 0, blank_heavy) == 0,
		"blanks outnumbering live rounds is worth its own head")

	# A dead seat is not a target.
	var with_dead = [seat(0, 2), seat(1, 0), seat(2, 2), seat(3, 2)]
	var pick = brain.choose_shot_target(mind(1, 1, true, "live"), {}, 0, with_dead)
	check(pick != 1 and pick != 0, "dead seats are never shot at")

# --- opponent scoring ------------------------------------------------------

func test_pick_opponent() -> void:
	var table = [seat(0, 2), seat(1, 0), seat(2, 3), seat(3, 2)]
	for i in range(30):
		var pick = brain.pick_opponent(table, 0)
		check(pick != 0 and pick != 1, "pick_opponent avoids itself and the dead")
	check(brain.pick_opponent([seat(0, 2), seat(1, 0)], 0) == 0,
		"with only dead opponents the bot falls back to itself")

# --- looking around --------------------------------------------------------

func test_pick_glances() -> void:
	# Two seats besides the victim, so a sweep can always be steered off it: the
	# original only swaps the last look when another seat is available to take it.
	var table = [seat(0, 2), seat(1, 2), seat(2, 2), seat(3, 2)]
	var bad := 0
	var bad_target := 0
	var bad_repeat := 0
	var too_many := 0
	for i in range(400):
		var glances = brain.pick_glances(0, 2, table)
		if glances.size() > 3:
			too_many += 1
		for g in glances:
			if int(g) == 0:
				bad += 1
		if glances.size() > 0 and int(glances[glances.size() - 1]) == 2:
			bad_target += 1
		for j in range(1, glances.size()):
			if int(glances[j]) == int(glances[j - 1]):
				bad_repeat += 1
	check(bad == 0, "a sweep never looks at itself")
	check(too_many == 0, "a sweep is at most three looks")
	check(bad_target == 0, "a sweep does not come to rest on the victim")
	# The original retries a repeat up to six times, so a repeat is possible, just rare.
	check(bad_repeat < 15, "consecutive looks almost never repeat a seat (%d in 400 sweeps)" % bad_repeat)
	check(brain.pick_glances(0, 1, [seat(0, 2)]) == [], "alone at the table there is nothing to sweep")
	var with_dead = [seat(0, 2), seat(1, 2), seat(2, 0), seat(3, 2)]
	var dead_bad := 0
	for i in range(200):
		for g in brain.pick_glances(0, 1, with_dead):
			if int(g) == 2:
				dead_bad += 1
	check(dead_bad == 0, "a sweep never looks at a dead seat")

func test_glance_seconds() -> void:
	var low := 99.0
	var high := 0.0
	for i in range(200):
		var value = brain.glance_seconds()
		low = minf(low, value)
		high = maxf(high, value)
	check(low >= 0.3 and high <= 3.0, "glances last between a flick and a long look")

# --- stealing --------------------------------------------------------------

func test_find_steal_target() -> void:
	var live_top = mind(1, 1, true, "live")

	var victim_with_saw = [seat(0, 2), seat(1, 2, [HANDSaw, 0])]
	var steal = brain.find_steal_target(live_top, 0, victim_with_saw, false)
	check(bool(steal["found"]) and int(steal["type"]) == HANDSaw, "a saw is worth taking for a known live round")
	check(int(steal["victim"]) == 1 and int(steal["grid"]) == 0, "the steal names the victim and the slot")

	var sawed_steal = brain.find_steal_target(live_top, 0, victim_with_saw, true)
	check(!bool(sawed_steal["found"]), "a saw is not taken when the barrel is already cut")

	var blank_top = mind(1, 1, true, "blank")
	var victim_with_inverter = [seat(0, 2), seat(1, 2, [INVERTER])]
	var inverter_steal = brain.find_steal_target(blank_top, 0, victim_with_inverter, false)
	check(bool(inverter_steal["found"]) and int(inverter_steal["type"]) == INVERTER,
		"an inverter is worth taking for a known blank")

	var blind = mind(2, 2, false, "blank", true)
	var victim_with_beer = [seat(0, 2), seat(1, 2, [BEER])]
	var beer_steal = brain.find_steal_target(blind, 0, victim_with_beer, false)
	check(bool(beer_steal["found"]) and int(beer_steal["type"]) == BEER,
		"a beer is worth taking while the chamber is unknown")

	var junk = [seat(0, 2), seat(1, 2, [ADRENALINE, JAMMER, MEDICINE])]
	check(!bool(brain.find_steal_target(blind, 0, junk, false)["found"]),
		"adrenaline, jammers and medicine are never stolen")

	var own_items = [seat(0, 2, [BEER]), seat(1, 2)]
	check(!bool(brain.find_steal_target(blind, 0, own_items, false)["found"]),
		"a bot does not steal from itself")

	var scratch = [seat(0, 3), seat(1, 2, [CIGARETTE])]
	check(!bool(brain.find_steal_target(blind, 0, scratch, false)["found"]),
		"a full-health bot does not spend adrenaline on a cigarette")

# --- jamming ---------------------------------------------------------------

func test_find_jammer_target() -> void:
	var gs = game_state(["live", "blank"], false, "CW", 0)
	var table = [seat(0, 2), seat(1, 3, [BEER, BEER, BEER, BEER]), seat(2, 1), seat(3, 0)]
	var jam = brain.find_jammer_target(gs, 0, table)
	check(bool(jam["found"]) and int(jam["target"]) == 1, "the jammer takes the loaded player next in order")

	var jammed = [seat(0, 2), seat(1, 3, [BEER], true), seat(2, 1), seat(3, 0)]
	var other = brain.find_jammer_target(gs, 0, jammed)
	check(bool(other["found"]) and int(other["target"]) == 2, "an already jammed seat is skipped")

	var nobody = [seat(0, 2), seat(1, 3, [BEER], true), seat(2, 1, [], true)]
	check(!bool(brain.find_jammer_target(gs, 0, nobody)["found"]), "no eligible target means no jam")

# --- turn order ------------------------------------------------------------

func test_next_player_dangerous() -> void:
	var clockwise = game_state(["live"], false, "CW", 0)
	var counter = game_state(["live"], false, "CCW", 0)

	check(bool(brain.next_player_is_dangerous(clockwise, 0, [seat(0, 2), seat(1, 2, [BEER, BEER, BEER, BEER])])["found"]),
		"a full case makes the next player dangerous")
	check(bool(brain.next_player_is_dangerous(clockwise, 0, [seat(0, 2), seat(1, 3)])["found"]),
		"three health makes the next player dangerous")
	check(!bool(brain.next_player_is_dangerous(clockwise, 0, [seat(0, 2), seat(1, 1, [BEER])])["found"]),
		"a healthy nobody is not worth flipping the order for")
	check(!bool(brain.next_player_is_dangerous(clockwise, 0, [seat(0, 2), seat(1, 0)])["found"]),
		"the dead are not dangerous")
	check(bool(brain.next_player_is_dangerous(counter, 0, [seat(0, 2), seat(3, 3)])["found"]),
		"a counter-clockwise table hands the turn backwards")

# --- item choice -----------------------------------------------------------

# Which slot the brain points at, for a case and a table.
func pick_item(case : Array, m, gs, table : Array, socket := 0) -> int:
	var held := []
	for i in range(case.size()):
		if int(case[i]) > 0:
			held.append({"grid": i, "id": int(case[i])})
	var index = brain.choose_item(held, m, gs, socket, table)
	return -1 if index < 0 else int(held[index]["id"])

func test_choose_item() -> void:
	var gs = game_state(["live", "blank", "blank"])
	var table = [seat(0, 2, [], false, 3), seat(1, 2), seat(2, 2)]
	check(pick_item([CIGARETTE], mind(1, 1, false, "blank", true), gs, table, 0) == CIGARETTE,
		"a wounded bot smokes")

	var healthy = [seat(0, 3, [], false, 3), seat(1, 2), seat(2, 2)]
	check(pick_item([CIGARETTE], mind(1, 1, true, "live"), gs, healthy, 0) == -1,
		"a scratch on three health is not worth a cigarette first")

	var live_top = mind(1, 1, true, "live")
	check(pick_item([HANDSaw], live_top, gs, [seat(0, 2), seat(1, 3)], 0) == HANDSaw,
		"a known live round and a saw is damage nobody can argue with")

	var sawed_gs = game_state(["live", "blank"], true)
	check(pick_item([HANDSaw], live_top, sawed_gs, [seat(0, 2), seat(1, 3)], 0) == -1,
		"a cut barrel is not cut twice")

	var blank_top = mind(1, 1, true, "blank")
	check(pick_item([INVERTER], blank_top, gs, [seat(0, 2), seat(1, 2)], 0) == INVERTER,
		"a known blank is turned live")

	# Even money, unseen chamber, cut barrel: the gamble shot goes at somebody
	# else, never at the bot's own head.
	var even = mind(1, 1)
	var sawed_even = game_state(["live", "blank"], true)
	var table2 = [seat(0, 2), seat(1, 2)]
	check(brain.choose_shot_target(even, sawed_even, 0, table2) == 1,
		"a sawed barrel on an unknown round is never fired at itself")
	check(brain.choose_shot_target(mind(0, 1, true, "blank"), sawed_even, 0, table2) == 0,
		"a known blank with a sawed barrel still goes at itself")

	var blind = mind(2, 2, false, "blank", true)

	# Both of these are deliberate habits, not rules, so they are checked as a rate.
	var level = mind(2, 2)
	var looks := 0
	for i in range(400):
		if pick_item([MAGNIFIER], level, gs, [seat(0, 2), seat(1, 2)], 0) == MAGNIFIER:
			looks += 1
	check(looks > 300, "a level count is exactly what the glass settles")

	var long_gun = game_state(["live", "blank", "blank", "live"])
	var calls := 0
	for i in range(400):
		if pick_item([PHONE], blind, long_gun, [seat(0, 2), seat(1, 2)], 0) == PHONE:
			calls += 1
	check(calls > 250, "a phone is used when it can actually name a round")

	var short_gun = game_state(["live", "blank"])
	check(pick_item([PHONE, BEER], blind, short_gun, [seat(0, 2), seat(1, 2)], 0) == BEER,
		"with two shells left the phone is a wasted call, and the beer is not")

	check(pick_item([BEER], mind(1, 1, true, "live"), gs, [seat(0, 2), seat(1, 2)], 0) == -1,
		"a beer is kept when the chamber is named")

	var loaded_bench = [seat(0, 2), seat(1, 3, [BEER])]
	var flip_gs = game_state(["blank", "blank"], true)
	check(pick_item([BEER, REMOTE], mind(1, 1, true, "live"), flip_gs, loaded_bench, 0) == REMOTE,
		"the remote flips the order away from whoever is running the table")

	var thief_table = [seat(0, 2), seat(1, 2, [MAGNIFIER])]
	var jammed_table = [seat(0, 2), seat(1, 2, [MAGNIFIER], true), seat(2, 2, [], true)]
	check(pick_item([ADRENALINE], blind, gs, jammed_table, 0) == ADRENALINE,
		"adrenaline is spent when there is something worth taking")

	check(pick_item([], blind, gs, table, 0) == -1, "an empty case asks for nothing")
	check(pick_item([MEDICINE], blind, gs, table, 0) == -1, "medicine is not in this build and is never spent")

# --- the packets themselves -------------------------------------------------

# VerifyPacket looks a request's seat up by sent_from_socket and returns {} when
# it is missing, so a request without one is dropped before the game sees it and
# the action never happens. That is how bots came to never spend an item.
func test_visible_split() -> void:
	var good = {"sequence_visible": ["live", "blank", "live"], "sequence_in_shotgun": ["live", "live", "blank"]}
	check(brain._count_visible_live(good, 3) == 2, "count reads the public loader list")
	var bad = {"sequence_visible": ["live"], "sequence_in_shotgun": ["live", "live", "live"]}
	check(brain._count_visible_live(bad, 3) == -1, "a mismatched visible list is unknown, not read from the gun")

func test_request_shape() -> void:
	var manager = StubManager.new()
	var gs = StubGameState.new()
	var me = StubSeat.new()
	me.socket_number = 0
	var them = StubSeat.new()
	them.socket_number = 1
	gs.MAIN_inventory_by_socket = [[{"item_id": INVERTER}], [{"item_id": MAGNIFIER}], [], []]
	manager.game_state = gs
	manager._seats = [me, them]
	brain.mpe = manager
	brain._turn_budget[0] = 2

	var m = mind(1, 1, true, "blank")
	check(brain._try_use_item(me, 0, m, 0.0), "a bot holding an inverter with a known blank spends it")
	check(manager.sent.size() == 1, "the item use is one request")
	if manager.sent.size() > 0:
		var extra = manager.sent[0]["extra"]
		check(int(manager.sent[0]["id"]) == 22, "the item use goes out as an interact with item request")
		check(extra.has("sent_from_socket") and int(extra["sent_from_socket"]) == 0,
			"the item request names the seat that is acting")
		check(int(extra["local_grid_index"]) == 0 and int(extra["item_id"]) == INVERTER,
			"the item request names the slot and the item")
		check(extra["stealing_item"] == false, "using its own item is not a steal")

	manager.sent.clear()
	var steal = brain._send_steal(me, 0, m, {"victim": 1, "grid": 0, "type": MAGNIFIER}, 0.0)
	check(steal, "an adrenaline turns into a steal of a live item")
	if manager.sent.size() > 0:
		var steal_extra = manager.sent[0]["extra"]
		check(steal_extra.has("sent_from_socket") and int(steal_extra["sent_from_socket"]) == 0,
			"the steal request names the seat that is acting")
		check(int(steal_extra["item_socket_number"]) == 1 and int(steal_extra["item_id"]) == MAGNIFIER,
			"the steal request names the victim, its slot and the item")
		check(steal_extra["stealing_item"] == true, "a steal is flagged as one")
