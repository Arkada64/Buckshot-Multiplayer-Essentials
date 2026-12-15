extends Node

# ============================================================================
# Bot Brain - Steam (Godot 4.1) port of BotSeats/BotBrain.cs
#
# The brain runs on the host, not inside the bot. The bot seat is a dumb seat:
# it owns nothing. Every decision is pushed through the host's own request
# funnel with the bot's socket as the requesting player, so the host validates
# and executes it exactly like a human request and every peer receives the same
# broadcast.
#
# Play style is Double or Nothing: count the gun, act on what is actually known,
# and spend items when they convert into a shot the bot would otherwise have to
# gamble on.
#
# What a bot is allowed to know lives in bot_mind.gd (a port of BotMind.cs).
# This file is the decisions: turn gating, item choice, stealing, jamming,
# looking around and shooting.
#
# Host only. Nothing is required on the other players.
# ============================================================================

const MIND_PATH := "user://mpe_mods/bot_mind.gd"

# How long each third-person animation needs before the next action.
const PICKUP_SECONDS := 2.6
const SHOT_SECONDS := 4.6
const QUICK_AIM_SECONDS := 0.55
const LOOK_SETTLE_SECONDS := 1.0
const ITEM_SECONDS := 4.6
const STEAL_DELAY_SECONDS := 3.0
const JAMMER_BOOT_SECONDS := 5.0
const JAMMER_EXIT_SECONDS := 3.2

# A two-step item whose second half can never run must not hold the table.
const STALL_SECONDS := 12.0

# Beers a bot may drink in one turn segment. The dealer in Double or Nothing
# drinks every beer it can while the chamber is unknown.
const MAX_BEERS_PER_TURN := 3

# The loader shows the shells going in before it hands out turns; nothing on the
# table should be touched until the camera has come back from that.
const LOAD_SETTLE_SECONDS := 3.2

# A seat that keeps being held back logs why once the wait gets this long, so a
# turn that takes seconds can be read back from mpe.log instead of guessed at.
const BLOCK_LOG_SECONDS := 2.5

# Item ids, from MP_ItemManager's own table.
const ITEM_HANDSAW := 1
const ITEM_MAGNIFIER := 2
const ITEM_JAMMER := 3
const ITEM_CIGARETTE := 4
const ITEM_BEER := 5
const ITEM_PHONE := 6
const ITEM_MEDICINE := 7
const ITEM_ADRENALINE := 8
const ITEM_INVERTER := 9
const ITEM_REMOTE := 10

var mpe = null
var cfg = null
var enabled := true
var verbose := true
var think_delay := 1.2
var turn_timeout := 15.0

var _mind_script = null
var _seats_mod = null

var _minds := {}            # socket -> BotMind
var _busy_until := {}       # socket -> unix seconds
var _actionable_since := {} # socket -> unix seconds
var _turn_budget := {}      # socket -> items it plans to use
var _hits_on := {}          # socket -> times it has been shot at
var _wounded_at := {}       # socket -> when it last took damage
var _dead := {}             # socket -> true
var _steals := {}           # socket -> {victim, grid, type, send_at}
var _jams := {}             # socket -> {target, send_at}
var _aims := {}             # socket -> PendingAim dictionary

var _load_dict = null
var _load_serial := 0
var _load_shells := 0
var _load_live := 0
var _load_at := -1000.0

var _last_gun_count := -1
var _last_top := ""
var _last_health := {}
var _last_turn_socket := -999
var _turn_started_at := 0.0
var _turn_seen_at := 0.0
# The seat each bot shot at last, keyed by the shooter. This used to be one value
# for the whole table, which let every bot add its "press the advantage" bonus to
# whoever anybody had just shot - a dogpile that reads as the bots ganging up on
# one player.
var _last_shot_target := {}
var _adrenaline_broken := false

# Why each seat is waiting and since when: [reason, since], plus whether that
# wait has already been written to the log.
var _block := {}
var _block_logged := {}
var _item_bail_reason := {}

func default_config() -> Dictionary:
	return {}

func setup(manager, config) -> void:
	mpe = manager
	cfg = config
	enabled = cfg.get_value("Bots", "BrainEnabled", true)
	think_delay = cfg.get_value("Bots", "ThinkDelay", 1.2)
	turn_timeout = cfg.get_value("Bots", "TurnTimeout", 15.0)
	verbose = cfg.get_value("Bots", "Verbose", true)
	mpe.flog("[brain] ready: think %.1fs, stuck-turn timeout %.0fs, enabled=%s" % [
		think_delay, turn_timeout, str(enabled)])

func tick() -> void:
	if !enabled:
		return
	if mpe.intermediary == null or mpe.game_state == null:
		_reset()
		return
	if !mpe.is_host():
		return

	var bots = _bot_seats()
	if bots.is_empty():
		_dead.clear()
		return

	var seats = _seats_plugin()
	if seats == null:
		return

	var gs = mpe.game_state
	var now = _now()

	# The round that was chambered last frame is the one that has just left the
	# barrel. A fired shell and a beer-racked shell are both shown to the table,
	# so every bot is allowed to count it.
	var gun = _gun(gs)
	var gun_count = 0 if gun == null else gun.size()
	var left_the_gun = null
	if _last_gun_count >= 0 and gun_count < _last_gun_count and _last_top != "":
		left_the_gun = _last_top
	var previous_top = _last_top
	var previous_count = _last_gun_count
	if gun != null and gun.size() > 0:
		_last_top = str(gun[0])
	else:
		_last_top = ""
	_last_gun_count = gun_count

	_watch_load(gs, gun, now)
	_track_turn(gs, now)
	_track_damage(now)
	_watch_chamber(previous_top, previous_count, gun_count)
	_recover_stuck_shotgun(bots)

	# Between sequences the boxes are open or the gun is being reloaded. A bot
	# grabbing the shotgun here is what produced a missing gun on the next load.
	var table_busy = bool(gs.get("MAIN_item_grabbing_in_progress")) \
		or bool(gs.get("MAIN_shotgun_loading_in_progress")) \
		or bool(gs.get("MAIN_running_win_routine")) \
		or gun == null or gun_count == 0
	var since_turn = now - _turn_seen_at

	for props in bots:
		if props == null or !is_instance_valid(props):
			continue
		var socket = int(props.get("socket_number"))
		if socket < 0:
			continue

		# Counting is kept up for every seat before anything else: a bot that is
		# dead or being revived still watches the gun it will be handed when it
		# is back. A mind that falls behind shifts every position it looked at.
		var mind = _mind_for(socket)
		if mind == null:
			continue
		mind.sync(gs, left_the_gun, _load_serial, _load_shells, _load_live)

		if int(props.get("health_current")) <= 0:
			# A new load starts with ReviveAllDeadUsers, which plays a sit-up
			# animation. Until that finishes the dead flag is still set, and
			# writing the turn or the gun in that window fights the animation.
			if bool(props.get("is_being_revived")) \
				or bool(gs.get("MAIN_shotgun_loading_in_progress")) \
				or bool(gs.get("MAIN_item_grabbing_in_progress")) \
				or now - _load_at < LOAD_SETTLE_SECONDS:
				_actionable_since.erase(socket)
				continue
			_handle_dead_bot(props, socket)
			continue

		if _dead.erase(socket):
			_log("%s is back in the round (seat %d)" % [str(props.get("user_name")), socket])

		# Watchdogs outside the action gate: a two-step item whose second half
		# can no longer run would otherwise leave the table waiting on it.
		if _steals.has(socket) and now > float(_steals[socket]["send_at"]) + STALL_SECONDS:
			_steals.erase(socket)
			_release_stalled(props, "adrenaline")
		if _jams.has(socket) and now > float(_jams[socket]["send_at"]) + STALL_SECONDS:
			_jams.erase(socket)
			_release_stalled(props, "jammer")

		if int(gs.get("MAIN_active_current_turn_socket")) != socket:
			_actionable_since.erase(socket)
			continue

		# A jammed player is handed the gun and has the turn taken away again a
		# moment later. Acting inside that window grabs the gun the table is
		# about to take back.
		if bool(props.get("is_jammed")):
			_steals.erase(socket)
			_jams.erase(socket)
			_actionable_since.erase(socket)
			continue

		# "Actionable" is the whole gate: the gun has turned to this bot, nothing
		# is animating and no other request is in flight. The camera is not part
		# of it - a person clicks while it is still panning - and the gate names
		# its reason so a seat that waits says why.
		var waiting = _block_reason(socket, props, table_busy, since_turn, now)
		if waiting != "":
			_note_block(socket, waiting, now)
			_actionable_since.erase(socket)
			continue
		_note_block(socket, "", now)

		# Adrenaline and the jammer are two-step items: the use request only
		# plays the gesture and the table waits on the follow-up. That follow-up
		# has to run while the action is still open.
		if _run_follow_ups(props, socket, mind, now):
			_actionable_since.erase(socket)
			continue

		if !_actionable_since.has(socket):
			_actionable_since[socket] = now

		if now - float(_actionable_since[socket]) > turn_timeout:
			_forfeit(props, socket, now)
			_actionable_since.erase(socket)
			continue

		if !bool(props.get("is_holding_shotgun")):
			if _try_use_item(props, socket, mind, now):
				_actionable_since.erase(socket)
				continue
			_pickup(socket, now)
			_actionable_since.erase(socket)
			continue

		_aim(props, socket, mind, now)

# --- load / turn / damage bookkeeping ---------------------------------------

func _reset() -> void:
	_minds.clear()
	_busy_until.clear()
	_block.clear()
	_block_logged.clear()
	_item_bail_reason.clear()
	_actionable_since.clear()
	_turn_budget.clear()
	_hits_on.clear()
	_wounded_at.clear()
	_dead.clear()
	_steals.clear()
	_jams.clear()
	_aims.clear()
	_load_dict = null
	_load_serial = 0
	_load_at = -1000.0
	_last_gun_count = -1
	_last_top = ""
	_last_health.clear()
	_last_turn_socket = -999
	_last_shot_target.clear()
	_adrenaline_broken = false

func _watch_load(gs, gun, now : float) -> void:
	var dict = gs.get("MAIN_active_sequence_dict")
	if dict == null or !(dict is Dictionary):
		return
	# A new sequence dictionary is the loader handing the table a new gun, and it
	# showed every shell that went in, so nothing from the old gun survives.
	if is_same(dict, _load_dict):
		return
	_load_dict = dict
	_load_serial += 1
	_load_shells = 0 if gun == null else gun.size()
	_load_live = _count_visible_live(dict, _load_shells)
	_load_at = now
	var split = "split unknown" if _load_live < 0 else "%d live / %d blank" % [_load_live, _load_shells - _load_live]
	_log("[load] %d shells (%s) - every seat restarts its count" % [_load_shells, split])

func _count_visible_live(dict, expected : int) -> int:
	var shown = dict.get("sequence_visible")
	if shown == null:
		shown = dict.get("sequence")
	if shown == null:
		return 0
	if expected > 0 and shown.size() != expected:
		# sequence_visible is only trustworthy when it describes this gun. The
		# shuffled sequence is not a fallback: it is the cheating read.
		return -1
	var live := 0
	for shell in shown:
		if str(shell) == "live":
			live += 1
	return live

# An inverter always turns the shell in the chamber into the other kind. The
# table sees it used and nobody sees which way it went, but the flip itself is
# in the gun the host owns - so a top shell that changed type without the gun
# getting shorter is a flip, whoever played the inverter.
func _watch_chamber(previous_top : String, previous_count : int, gun_count : int) -> void:
	if previous_top == "" or _last_top == "":
		return
	if previous_count != gun_count or gun_count <= 0:
		return
	if previous_top == _last_top:
		return
	for socket in _minds:
		_minds[socket].chamber_flipped()
	_log("[brain] the chambered round was inverted - every bot re-counted the gun")

func _track_turn(gs, now : float) -> void:
	var current = int(gs.get("MAIN_active_current_turn_socket"))
	if current == _last_turn_socket:
		return

	_last_turn_socket = current
	_turn_started_at = now
	_turn_seen_at = now
	_actionable_since.clear()
	# A follow-up that never fired belongs to the turn that just ended; keeping
	# it would have the bot steal or jam out of turn.
	_steals.clear()
	_jams.clear()
	_aims.clear()

	var props = mpe.properties_of_socket(current)
	if props == null:
		return

	if _log_enabled():
		_log("%s turn begins (seat %d)" % [str(props.get("user_name")), current])

	var mind = _mind_for(current)
	if mind == null:
		return
	mind.begin_turn()

	# Double or Nothing's dealer keeps spending until nothing left in its case is
	# worth using. The cap is only a brake so a full case does not empty at once.
	var held = _count_items(_players(gs), current)
	var budget = 3 if held >= 5 else (2 if held >= 2 else 1)
	if held <= 1 and randf() < 0.15:
		budget = 0
	_turn_budget[current] = budget
	_log("%s holds %d item(s), plans up to %d (%s)" % [
		str(props.get("user_name")), held, budget, mind.summary()])

# Damage lands on whoever was shot, so a bot can see who the table is already
# working on and join in. Health is the only thing the host shows about it.
func _track_damage(now : float) -> void:
	for props in mpe.seats():
		if props == null or !is_instance_valid(props):
			continue
		var socket = int(props.get("socket_number"))
		var health = int(props.get("health_current"))
		if _last_health.has(socket) and health < int(_last_health[socket]):
			_wounded_at[socket] = now
		_last_health[socket] = health

func _recover_stuck_shotgun(bots : Array) -> void:
	var gs = mpe.game_state
	if !bool(gs.get("MAIN_item_grabbing_in_progress")) and !bool(gs.get("MAIN_shotgun_loading_in_progress")):
		return
	for props in bots:
		if props == null or !is_instance_valid(props):
			continue
		if bool(props.get("is_shooting")) or !bool(props.get("is_holding_shotgun")):
			continue
		_log("%s still held the shotgun into a table reset - dropping it" % str(props.get("user_name")))
		var shotgun = props.get("shotgun")
		if shotgun != null and shotgun.has_method("DropShotgun"):
			shotgun.DropShotgun()
		props.set("is_holding_shotgun", false)
		props.set("is_on_secondary_interaction", false)
		mpe.intermediary.SetShotgunVisible_Global(true)

# --- dead bots --------------------------------------------------------------

# A dead player is skipped by the turn order and sits out until the next round.
# A bot has nobody to click for it, so if the table ever lands on a dead bot's
# socket the turn has to be ended for it.
func _handle_dead_bot(props, socket : int) -> void:
	props.set("has_turn", false)
	if _dead.has(socket):
		return
	_dead[socket] = true

	_log("%s died - sitting out the round (seat %d)" % [str(props.get("user_name")), socket])

	if bool(props.get("is_holding_shotgun")):
		var shotgun = props.get("shotgun")
		if shotgun != null and shotgun.has_method("DropShotgun"):
			shotgun.DropShotgun()
		props.set("is_holding_shotgun", false)
		mpe.intermediary.SetShotgunVisible_Global(true)

	if int(mpe.game_state.get("MAIN_active_current_turn_socket")) != socket:
		return
	_log("dead %s still had the turn - ending it" % str(props.get("user_name")))
	_end_turn(socket)

# --- items ------------------------------------------------------------------

# Best item to spend this turn, by index into "held", or -1 to keep everything.
func choose_item(held : Array, mind, gs, socket : int, players : Array) -> int:
	var me = _player(players, socket)
	var health = 1 if me.is_empty() else int(me["health"])
	var health_start = 0 if me.is_empty() else int(me["health_start"])
	var hurt = health_start > 0 and health < health_start
	var top = mind.top_known()
	var top_known = bool(top["known"])
	var top_type = str(top["type"])
	var target_health = _healthiest_opponent(players, socket)
	var sawed = bool(gs.get("MAIN_barrel_sawed_off"))
	var count = held.size()

	# Do not light up on reflex. A scratch stays "hurt" until the round ends, so
	# always smoking when wounded is what made the case look like it only ever
	# held cigarettes. On two or less one live round is the round.
	var dire = health <= 2
	if hurt and (dire or randf() < 0.45):
		var cigarette = _find_item(held, ITEM_CIGARETTE)
		if cigarette >= 0:
			return cigarette

	# Information converts every later decision. How much the glass is worth
	# depends on the count: an even split is exactly the case it settles.
	if !top_known:
		var magnifier = _find_item(held, ITEM_MAGNIFIER)
		if magnifier >= 0 and randf() < magnifier_chance(mind):
			return magnifier

	# A known live round with a saw is two points of damage nobody can argue with.
	if top_known and top_type == "live" and !sawed and target_health >= 2:
		var saw = _find_item(held, ITEM_HANDSAW)
		if saw >= 0 and (count >= 2 or target_health >= 3):
			return saw

	# The dealer also cuts the barrel when the count leans live, and only from a
	# case that can spare it. The shot goes at somebody else: choose_shot_target
	# never tests a sawed barrel on the bot's own head.
	if !top_known and !sawed and count >= 2 and mind.remaining() >= 2 \
		and mind.live_chance() >= 0.5 and randf() < 0.3:
		var gamble_saw = _find_item(held, ITEM_HANDSAW)
		if gamble_saw >= 0:
			return gamble_saw

	# A known blank can be turned into a sure live round.
	if top_known and top_type == "blank" and target_health >= 1:
		var inverter = _find_item(held, ITEM_INVERTER)
		if inverter >= 0:
			return inverter

	# A phone names a round further down the gun - the positions the count cannot
	# resolve, and the ones the next few turns hinge on. The gun's own length is
	# used here, not the bot's model of it.
	var gun = _gun(gs)
	var gun_count = 0 if gun == null else gun.size()
	if gun_count >= 3 and mind.phone_would_tell(gun_count) and randf() < 0.85:
		var phone = _find_item(held, ITEM_PHONE)
		if phone >= 0:
			return phone

	# The jammer buys a whole turn: the target's next turn is spent clearing
	# their own screen.
	if randf() < 0.8 and bool(find_jammer_target(gs, socket, players)["found"]):
		var jammer = _find_item(held, ITEM_JAMMER)
		if jammer >= 0:
			return jammer

	# Depriving someone else of the item that answers this turn.
	if !_adrenaline_broken and bool(find_steal_target(mind, socket, players, bool(gs.get("MAIN_barrel_sawed_off")))["found"]):
		var adrenaline = _find_item(held, ITEM_ADRENALINE)
		if adrenaline >= 0:
			return adrenaline

	# Blind: rack the unknown round away and keep the turn.
	if !top_known and mind.remaining() >= 2:
		var beer = _find_item(held, ITEM_BEER)
		if beer >= 0:
			return beer

	# Flip the order away from whoever is closest to running the table.
	if count >= 2 and bool(next_player_is_dangerous(gs, socket, players)["found"]):
		var remote = _find_item(held, ITEM_REMOTE)
		if remote >= 0:
			return remote

	return -1

# A magnifier decides the turn outright when live and blank rounds are level, so
# that is when bots look. As the count leans, the odds already name the chamber.
func magnifier_chance(mind) -> float:
	if mind.uncertain():
		return 0.55
	match absi(mind.live_left() - mind.blank_left()):
		0:
			return 0.95
		1:
			return 0.45
		2:
			return 0.2
		_:
			return 0.08

func _try_use_item(props, socket : int, mind, now : float) -> bool:
	if mind.remaining() == 0:
		_item_bail(socket, "it has no count for this load")
		return false

	var gs = mpe.game_state
	var held = _held_items(gs, socket)
	if held.is_empty():
		_item_bail(socket, "its case is empty")
		return false

	var players = _players(gs)
	var pick = choose_item(held, mind, gs, socket, players)
	if pick < 0:
		_item_bail(socket, "nothing in its case of %d is worth using" % held.size())
		return false

	var choice = held[pick]
	var budget = int(_turn_budget.get(socket, 1))

	# A beer keeps paying after the turn's item budget is spent: it ejects a
	# shell, shows it to the table and hands the turn back.
	var budget_left = mind.items_used_this_turn < budget
	var beer_chain = int(choice["id"]) == ITEM_BEER \
		and mind.remaining() >= 2 \
		and mind.beers_used_this_turn < MAX_BEERS_PER_TURN \
		and mind.blank_at_least() > mind.live_at_most()

	if !budget_left and !beer_chain:
		_item_bail(socket, "the turn's item budget is spent")
		return false
	_item_bail(socket, "")

	mind.items_used_this_turn += 1
	if int(choice["id"]) == ITEM_BEER:
		mind.beers_used_this_turn += 1

	_busy_until[socket] = now + ITEM_SECONDS
	_log("%s uses item %d from slot %d (%s)" % [
		str(props.get("user_name")), int(choice["id"]), int(choice["grid"]), mind.summary()])

	var item_id = int(choice["id"])
	if item_id == ITEM_ADRENALINE:
		var steal = find_steal_target(mind, socket, players, bool(gs.get("MAIN_barrel_sawed_off")))
		if bool(steal["found"]):
			_steals[socket] = {
				"victim": int(steal["victim"]),
				"grid": int(steal["grid"]),
				"type": int(steal["type"]),
				"send_at": now + STEAL_DELAY_SECONDS,
			}
			_log("%s will take item %d from seat %d (slot %d)" % [
				str(props.get("user_name")), int(steal["type"]), int(steal["victim"]), int(steal["grid"])])
	elif item_id == ITEM_JAMMER:
		var jam = find_jammer_target(gs, socket, players)
		if bool(jam["found"]):
			_jams[socket] = {"target": int(jam["target"]), "send_at": now + JAMMER_BOOT_SECONDS}
			# Nothing else should happen while the box is booting.
			_busy_until[socket] = now + JAMMER_BOOT_SECONDS
			_log("%s boots the jammer for seat %d (score %.1f)" % [
				str(props.get("user_name")), int(jam["target"]), float(jam["score"])])

	# sent_from_socket is what the verifier looks the seat up by; without it
	# VerifyPacket drops the request before the game ever sees the item, so every
	# item use was silently refused.
	var sent = mpe.request("interact with item request", 22, {
		"sent_from_socket": socket,
		"item_socket_number": socket,
		"local_grid_index": int(choice["grid"]),
		"item_id": item_id,
		"stealing_item": false,
	})

	if !sent:
		# The game refused the request, so nothing happened on the table: give the
		# budget and the animation wait back instead of spending 4.6s on an action
		# that never took place (the refusal itself is logged by the request).
		mind.items_used_this_turn -= 1
		if item_id == ITEM_BEER:
			mind.beers_used_this_turn -= 1
		_busy_until.erase(socket)
		_steals.erase(socket)
		_jams.erase(socket)
		_item_bail(socket, "the game refused item %d" % item_id)
		return false

	if sent:
		# The magnifier shows the chambered round, and the phone's index is picked
		# by the game itself, so both are read from the state the host just set.
		if item_id == ITEM_MAGNIFIER:
			var gun = _gun(gs)
			if gun != null and gun.size() > 0:
				mind.learn_top(str(gun[0]))
		elif item_id == ITEM_PHONE:
			var index = gs.get("MAIN_phone_verbal_index")
			var shell = gs.get("MAIN_phone_verbal_shell")
			if index != null and int(index) > 0 and shell != null and str(shell) != "":
				mind.learn_position(int(index) - 1, str(shell))
				_log("%s heard round %d is %s" % [str(props.get("user_name")), int(index), str(shell)])

	return sent

# Runs the second half of a two-step item. Returns true when it handled this
# tick, so the brain does not start another action on top of a pending one.
func _run_follow_ups(props, socket : int, mind, now : float) -> bool:
	if _steals.has(socket) and now >= float(_steals[socket]["send_at"]):
		var steal = _steals[socket]
		_steals.erase(socket)
		if !_send_steal(props, socket, mind, steal, now):
			_release_stalled(props, "adrenaline")
		return true

	if _jams.has(socket) and now >= float(_jams[socket]["send_at"]):
		var jam = _jams[socket]
		_jams.erase(socket)
		if !_send_jam(props, socket, jam, now):
			_release_stalled(props, "jammer")
		return true

	return false

func _send_steal(props, socket : int, mind, steal : Dictionary, now : float) -> bool:
	var gs = mpe.game_state
	var victim = int(steal["victim"])
	var grid = int(steal["grid"])
	var type = int(steal["type"])

	var inventory = gs.get("MAIN_inventory_by_socket")
	var still_there := false
	if inventory != null and victim >= 0 and victim < inventory.size() \
		and grid >= 0 and grid < inventory[victim].size():
		var slot = inventory[victim][grid]
		if slot != null and slot is Dictionary and !slot.is_empty() and int(slot.get("item_id")) == type:
			still_there = true

	if !still_there:
		_log("%s's steal target changed - looking again" % str(props.get("user_name")))
		var again = find_steal_target(mind, socket, _players(gs), bool(gs.get("MAIN_barrel_sawed_off")))
		if !bool(again["found"]):
			# An adrenaline that never turns into a steal leaves the table waiting
			# on a selection that will never come. Stop spending it this session.
			_adrenaline_broken = true
			_log("%s has nothing left worth stealing - adrenaline disabled" % str(props.get("user_name")))
			return false
		victim = int(again["victim"])
		grid = int(again["grid"])
		type = int(again["type"])

	_log("%s steals item %d from seat %d (slot %d)" % [
		str(props.get("user_name")), type, victim, grid])

	var sent = mpe.request("interact with item request", 22, {
		"sent_from_socket": socket,
		"item_socket_number": victim,
		"local_grid_index": grid,
		"item_id": type,
		"stealing_item": true,
	})

	# A stolen item sits in the grid until it is used: taking a magnifier or an
	# inverter does not reveal or flip the chamber. Only using it later does.
	_busy_until[socket] = now + ITEM_SECONDS
	return sent

func _send_jam(props, socket : int, jam : Dictionary, now : float) -> bool:
	var gs = mpe.game_state
	var players = _players(gs)
	var target = int(jam["target"])

	var valid := false
	var victim = _player(players, target)
	if !victim.is_empty() and !bool(victim["dead"]) and !bool(victim["jammed"]):
		valid = true

	if !valid:
		_log("%s's jammer target is gone - picking another" % str(props.get("user_name")))
		var again = find_jammer_target(gs, socket, players)
		if !bool(again["found"]):
			return false
		target = int(again["target"])

	_log("%s jams seat %d" % [str(props.get("user_name")), target])

	var sent = mpe.request("secondary item interaction request", 24, {
		"sent_from_socket": socket,
		"item_id": ITEM_JAMMER,
		"has_exit_animation": true,
		"item_selected_socket_number": target,
		"item_selected_local_grid_index": 0,
	})

	# The jammer exit gesture and camera move need a moment before the bot acts.
	_busy_until[socket] = now + JAMMER_EXIT_SECONDS
	return sent

# The use of a two-step item leaves the table waiting on its second half. If
# that half has nowhere to go, the interaction has to be closed by hand or the
# seat keeps a screen that can no longer finish.
func _release_stalled(props, item : String) -> void:
	_log("%s's %s had no target left - closing the interaction" % [str(props.get("user_name")), item])
	if item == "jammer":
		props.set("is_viewing_jammer", false)
		props.set("is_on_secondary_interaction", false)
		var interaction = props.get("item_interaction")
		if interaction != null and interaction.has_method("ReturnJammerAfterTimeout"):
			interaction.ReturnJammerAfterTimeout()
	else:
		props.set("is_stealing_item", false)
		props.set("is_on_secondary_interaction", false)
		var cam = props.get("cam")
		if cam != null and cam.has_method("BeginLerp"):
			cam.BeginLerp("home")

func _held_items(gs, socket : int) -> Array:
	var out := []
	var inventory = gs.get("MAIN_inventory_by_socket")
	if inventory == null or socket < 0 or socket >= inventory.size():
		return out
	# The game's own notion of what can be used right now: the barrel already
	# sawed, no jammer targets left, nothing worth stealing.
	var invalid = null
	var props = mpe.properties_of_socket(socket)
	if props != null and gs.has_method("GetPropertyInvalidItems"):
		invalid = gs.GetPropertyInvalidItems(props)
	for grid in range(inventory[socket].size()):
		var slot = inventory[socket][grid]
		if slot == null or !(slot is Dictionary) or slot.is_empty():
			continue
		var item_id = int(slot.get("item_id"))
		if item_id <= 0 or item_id == ITEM_MEDICINE:
			continue
		if invalid != null and item_id < invalid.size() and bool(invalid[item_id]):
			continue
		out.append({"grid": grid, "id": item_id})
	return out

func _find_item(held : Array, item_id : int) -> int:
	for i in range(held.size()):
		if int(held[i]["id"]) == item_id:
			return i
	return -1

func _count_items(players : Array, socket : int) -> int:
	var me = _player(players, socket)
	if me.is_empty():
		return 0
	var slots = me["slots"]
	return slots.size()

# --- target picking ---------------------------------------------------------

func _healthiest_opponent(players : Array, socket : int) -> int:
	var best := 0
	for entry in players:
		if int(entry["socket"]) == socket:
			continue
		if bool(entry["dead"]):
			continue
		best = maxi(best, int(entry["health"]))
	return best

# Normally spreads the damage - the healthiest opponent is the best target and a
# seat that was already shot is a worse one. Sometimes, though, a bot presses an
# advantage instead.
func pick_opponent(players : Array, socket : int) -> int:
	var best := -1
	var best_score := -1.0e30
	var now = _now()
	var press = randf() < 0.35
	# This bot's own last target, so one bot pressing an advantage does not
	# recruit the rest of the table onto the same seat.
	var last = int(_last_shot_target.get(socket, -1))

	for entry in players:
		var other = int(entry["socket"])
		if other == socket or bool(entry["dead"]):
			continue

		var hits = int(_hits_on.get(other, 0))
		var wounded = false
		if _wounded_at.has(other):
			wounded = now - float(_wounded_at[other]) < 15.0

		var score = int(entry["health"]) * 2.0 \
			+ int(entry["slots"].size()) * 0.35 \
			+ randf() * 0.6

		if press:
			# Finish what this bot is already bleeding, including a seat somebody
			# else (bot or human) shot a moment ago.
			if other == last:
				score += 2.4
			if wounded:
				score += 1.8
			if int(entry["health"]) <= 2:
				score += 1.1
		else:
			# Otherwise keep the table honest: damage goes where it has not gone.
			score -= hits * 1.5
			if other == last:
				score -= 1.25
			if wounded:
				score += 0.4

		if score > best_score:
			best_score = score
			best = other

	return socket if best < 0 else best

func choose_shot_target(mind, gs, socket : int, players : Array) -> int:
	var me = _player(players, socket)
	var top = mind.top_known()

	if bool(top["known"]):
		if str(top["type"]) == "blank":
			return socket
		return pick_opponent(players, socket)

	# Nothing live can be left in the gun: shooting itself is a free turn
	# whatever its health is. That is a certainty, not a gamble, so it is decided
	# before the health rule.
	if mind.remaining() > 0 and mind.live_at_most() == 0:
		return socket

	# A cut barrel doubles the damage, so it is never tested on the bot's own
	# head while the round is still a guess: the saw gamble is for a shot at
	# somebody else, the same way the dealer only cuts the barrel to shoot the
	# player.
	if gs.get("MAIN_barrel_sawed_off") == true:
		return pick_opponent(players, socket)

	# On one health the bot never gambles on itself: a wrong guess there is the
	# end of its round, while a blank aimed at somebody else only costs the turn.
	if !me.is_empty() and int(me["health"]) <= 1:
		return pick_opponent(players, socket)

	# Shooting an opponent with a blank does nothing at all; shooting itself with
	# a blank keeps the turn.
	if !me.is_empty() and int(me["health"]) >= 2:
		if mind.blank_at_least() > mind.live_at_most():
			return socket
		# Even money: the game's own tempo argument still favours keeping the
		# turn, so it happens sometimes rather than every time.
		if !mind.uncertain() and mind.blank_left() == mind.live_left() and randf() < 0.35:
			return socket

	return pick_opponent(players, socket)

# Picks an item worth taking off somebody else, and prefers taking it from the
# player best able to spare it, so the same person is not picked clean.
func find_steal_target(mind, socket : int, players : Array, sawed : bool) -> Dictionary:
	var me = _player(players, socket)
	if me.is_empty():
		return {"found": false, "victim": -1, "grid": -1, "type": 0}
	var hurt = int(me["health_start"]) > 0 and int(me["health"]) < int(me["health_start"])
	var top = mind.top_known()
	var top_known = bool(top["known"])
	var top_type = str(top["type"])

	var best := {"found": false, "victim": -1, "grid": -1, "type": 0}
	var best_score := -1.0e30

	for entry in players:
		var other = int(entry["socket"])
		if other == socket or bool(entry["dead"]):
			continue

		# Taking from a player who is nearly out of the game turns a bot into a bully.
		var victim_score = int(entry["slots"].size()) * 1.2 + int(entry["health"]) * 0.8

		for grid in entry["slots"]:
			var candidate = int(entry["slots"][grid])
			if candidate == ITEM_ADRENALINE or candidate == ITEM_MEDICINE or candidate == ITEM_JAMMER:
				continue

			var value := 0.0
			if candidate == ITEM_HANDSAW:
				if sawed or !top_known or top_type != "live":
					continue
				value = 3.0
			elif candidate == ITEM_CIGARETTE:
				# Spending adrenaline on a cigarette is only worth it when the
				# health is actually short.
				if !hurt or int(me["health"]) > 2:
					continue
				value = 2.5
			elif candidate == ITEM_MAGNIFIER:
				if top_known:
					continue
				value = 2.2
			elif candidate == ITEM_INVERTER:
				if !top_known or top_type != "blank":
					continue
				value = 2.0
			elif candidate == ITEM_BEER:
				if top_known or mind.remaining() < 2:
					continue
				value = 1.4
			else:
				continue

			var score = value + victim_score + randf() * 0.4
			if score > best_score:
				best_score = score
				best = {"found": true, "victim": other, "grid": int(grid), "type": candidate}

	if bool(best["found"]):
		_log("[brain] steal option: item %d from seat %d slot %d" % [
			int(best["type"]), int(best["victim"]), int(best["grid"])])
	return best

# Who to jam: mostly the player holding the most items and health, with a nudge
# towards whoever takes the next turn and enough noise that the same seat is not
# always the victim.
func find_jammer_target(gs, socket : int, players : Array) -> Dictionary:
	var next = _next_socket(gs, socket)
	var current = int(gs.get("MAIN_active_current_turn_socket"))
	var best := {"found": false, "target": -1, "score": 0.0}
	var best_score := -1.0e30

	for entry in players:
		var other = int(entry["socket"])
		if other == socket or bool(entry["dead"]) or bool(entry["jammed"]):
			continue

		var score = int(entry["slots"].size()) * 1.2 \
			+ int(entry["health"]) * 1.2 \
			+ randf() * 2.5
		if other == next:
			score += 2.5
		if current == other:
			score += 1.2

		if score > best_score:
			best_score = score
			best = {"found": true, "target": other, "score": score}

	return best

func next_player_is_dangerous(gs, socket : int, players : Array) -> Dictionary:
	var next = _next_socket(gs, socket)
	if next < 0:
		return {"found": false}
	var entry = _player(players, next)
	if entry.is_empty() or bool(entry["dead"]):
		return {"found": false}
	return {"found": int(entry["slots"].size()) >= 4 or int(entry["health"]) >= 3}

func _next_socket(gs, socket : int) -> int:
	var order = str(gs.get("MAIN_active_turn_order"))
	var step = 1 if order == "CW" else 3
	return (socket + step) % 4

# --- shooting ---------------------------------------------------------------

# Deciding: some bots look around the table first, the way a player does before
# committing. It buys suspense, and the head is already turned at the target.
func _aim(props, socket : int, mind, now : float) -> void:
	var gs = mpe.game_state
	var players = _players(gs)

	if !_aims.has(socket):
		var target = choose_shot_target(mind, gs, socket, players)

		# Shooting its own head is not a choice that needs the table surveyed.
		if target == socket:
			_look_forward(socket)
			_aims[socket] = {
				"target": target,
				"glances": [],
				"next_glance": 0,
				"step_until": now + QUICK_AIM_SECONDS,
				"fire_at": now + QUICK_AIM_SECONDS,
				"facing": true,
			}
			_busy_until[socket] = now + QUICK_AIM_SECONDS
			return

		# Stage one: sweep the table, one seat per beat. Each bot picks its own
		# number of looks, so no two bots telegraph a shot the same way.
		var glances = pick_glances(socket, target, players)
		if glances.size() > 0:
			_look_at(socket, glances[0])
			_log("%s looks over seat %d before shooting (seat %d)" % [
				str(props.get("user_name")), int(glances[0]), socket])
		_aims[socket] = {
			"target": target,
			"glances": glances,
			"next_glance": 1 if glances.size() > 0 else 0,
			"step_until": now + (glance_seconds() if glances.size() > 0 else QUICK_AIM_SECONDS),
			"fire_at": 0.0,
			"facing": false,
		}
		_busy_until[socket] = _aims[socket]["step_until"]
		return

	var aim = _aims[socket]

	if !bool(aim["facing"]):
		# Stage one, continued: one seat per beat until the sweep is done.
		var glances = aim["glances"]
		if int(aim["next_glance"]) < glances.size():
			if now < float(aim["step_until"]):
				return
			var glance = int(glances[int(aim["next_glance"])])
			aim["next_glance"] = int(aim["next_glance"]) + 1
			_look_at(socket, glance)
			_log("%s looks over seat %d before shooting (seat %d)" % [
				str(props.get("user_name")), glance, socket])
			aim["step_until"] = now + glance_seconds()
			_busy_until[socket] = aim["step_until"]
			return

		if now < float(aim["step_until"]):
			return

		var target = int(aim["target"])
		var victim = _player(players, target)
		if target != socket and (victim.is_empty() or bool(victim["dead"])):
			target = choose_shot_target(mind, gs, socket, players)
			aim["target"] = target

		# Stage two: the head turns to whoever is actually going to be shot - the
		# same look a human's target button sends - and the shot waits for it.
		_look_at(socket, target)
		_log("%s turns to seat %d to shoot (seat %d)" % [str(props.get("user_name")), target, socket])
		aim["facing"] = true
		aim["fire_at"] = now + LOOK_SETTLE_SECONDS
		_busy_until[socket] = aim["fire_at"]
		return

	# Stage three: the head has been on the target for a full turn - shoot.
	if now < float(aim["fire_at"]):
		return

	_aims.erase(socket)

	var committed = int(aim["target"])
	var victim = _player(players, committed)
	if victim.is_empty() or bool(victim["dead"]):
		committed = choose_shot_target(mind, gs, socket, players)
		_look_at(socket, committed)

	_log("%s (socket %d) shoots socket %d [%s]" % [
		str(props.get("user_name")), socket, committed, mind.summary()])

	_note_shot_fired(socket, committed)
	mpe.request("shoot user request", 12, {"sent_from_socket": socket, "socket_to_shoot": committed})
	_busy_until[socket] = now + SHOT_SECONDS

	# A blank at its own head hands the turn straight back, and the bot picks the
	# gun up again for a fresh decision - the items it still has are not a
	# continuation of the decision the shot just ended.
	if committed == socket:
		mind.begin_turn()

# How long one look lasts before the bot moves on. Players do not stare on a
# stopwatch: a glance away, a beat on somebody, and now and then a long look.
func glance_seconds() -> float:
	var roll = randf()
	if roll < 0.35:
		return 0.3 + randf() * 0.4
	if roll < 0.75:
		return 0.7 + randf() * 0.9
	return 1.6 + randf() * 1.4

# The sweep a player makes while deciding: sometimes none at all, usually one or
# two seats, occasionally the whole table. Consecutive looks never repeat the
# same seat, and the sweep does not come to rest on the seat about to be shot.
func pick_glances(socket : int, real_target : int, players : Array) -> Array:
	var result := []
	var seats := []
	for entry in players:
		var other = int(entry["socket"])
		if other == socket or bool(entry["dead"]):
			continue
		seats.append(other)

	if seats.is_empty():
		return result

	var roll = randf()
	var count = 0 if roll < 0.2 else (1 if roll < 0.65 else (2 if roll < 0.9 else 3))

	var last := -1
	for i in range(count):
		var pick = int(seats[randi_range(0, seats.size() - 1)])
		var guard := 0
		while pick == last and seats.size() > 1 and guard < 6:
			guard += 1
			pick = int(seats[randi_range(0, seats.size() - 1)])
		last = pick
		result.append(pick)

	if result.size() > 0 and int(result[result.size() - 1]) == real_target:
		for other in seats:
			var previous_ok = result.size() < 2 or int(other) != int(result[result.size() - 2])
			if int(other) != real_target and previous_ok:
				result[result.size() - 1] = int(other)
				break

	return result

# Turns the bot's head toward a seat. This is the same request a human's target
# pick sends, so unmodded players see the bot look at them.
func _look_at(socket : int, target : int) -> void:
	var rm = mpe.round_manager()
	if rm == null:
		return
	_look(socket, str(rm.GetDirection(socket, target)))

# Puts the head back to the middle. A bot that shoots itself should be facing
# the gun, not the seat it happened to look at last.
func _look_forward(socket : int) -> void:
	_look(socket, "forward")

func _look(socket : int, direction : String) -> void:
	mpe.request("look at user request", 15, {
		"sent_from_socket": socket,
		"direction_to_look": direction,
	})

func _note_shot_fired(socket : int, target : int) -> void:
	if target == socket:
		return
	_hits_on[target] = int(_hits_on.get(target, 0)) + 1
	_last_shot_target[socket] = target

func _pickup(socket : int, now : float) -> void:
	mpe.request("pickup shotgun request", 10, {"sent_from_socket": socket})
	_busy_until[socket] = now + PICKUP_SECONDS

# If a bot's turn never resolves - a refused request, an animation that never
# ends - the table would sit there forever, because nobody can act for the bot.
func _forfeit(props, socket : int, now : float) -> void:
	_log("bot slot %d could not act for %.0fs - ending its turn" % [socket, turn_timeout])
	_end_turn(socket)
	_turn_started_at = now
	_busy_until[socket] = now + 3.0

func _end_turn(socket : int) -> void:
	var rm = mpe.round_manager()
	if rm == null:
		return
	var gun = _gun(mpe.game_state)
	var empty = gun == null or gun.size() == 0
	rm.UserEndTurn_Packet(socket, true, empty, -1)

# --- helpers ----------------------------------------------------------------

func _gun(gs):
	var dict = gs.get("MAIN_active_sequence_dict")
	if dict == null or !(dict is Dictionary):
		return null
	return dict.get("sequence_in_shotgun")

# Why a seat is passing on its items, logged when the reason changes: an empty
# case and a case it will not spend read very differently from the table.
func _item_bail(socket : int, reason : String) -> void:
	if str(_item_bail_reason.get(socket, "")) == reason:
		return
	_item_bail_reason[socket] = reason
	if reason != "" and _log_enabled():
		_log("seat %d uses no item: %s" % [socket, reason])

# The gate, as a sentence: "" means the seat may act now.
func _block_reason(socket : int, props, table_busy : bool, since_turn : float, now : float) -> String:
	if table_busy:
		return "the table is between loads"
	if !bool(props.get("has_turn")):
		return "the game has not handed the turn over"
	if since_turn < think_delay:
		return "thinking"
	if now - _load_at < LOAD_SETTLE_SECONDS:
		return "the new load is still going in"
	if _busy_until.has(socket) and now < float(_busy_until[socket]):
		return "its last action is still playing"
	return ""

# Logged once per continuous wait, and only once it is long enough to matter.
func _note_block(socket : int, reason : String, now : float) -> void:
	if reason == "":
		_block.erase(socket)
		_block_logged.erase(socket)
		return
	var entry = _block.get(socket)
	if entry == null or str(entry[0]) != reason:
		_block[socket] = [reason, now]
		_block_logged[socket] = false
		return
	if bool(_block_logged.get(socket, false)) or now - float(entry[1]) < BLOCK_LOG_SECONDS:
		return
	_block_logged[socket] = true
	if _log_enabled():
		_log("seat %d waited %.1fs: %s" % [socket, now - float(entry[1]), reason])

# A flat snapshot of the table: what a bot is allowed to know about everybody's
# health, items and jammer state, with its own items as {grid: item_id}.
func _players(gs) -> Array:
	var out := []
	var inventory = gs.get("MAIN_inventory_by_socket")
	for props in mpe.seats():
		if props == null or !is_instance_valid(props):
			continue
		var socket = int(props.get("socket_number"))
		var slots := {}
		if inventory != null and socket >= 0 and socket < inventory.size():
			for grid in range(inventory[socket].size()):
				var slot = inventory[socket][grid]
				if slot != null and slot is Dictionary and !slot.is_empty():
					slots[grid] = int(slot.get("item_id"))
		var health = int(props.get("health_current"))
		out.append({
			"socket": socket,
			"health": health,
			"health_start": int(props.get("health_on_round_start")),
			"dead": health <= 0,
			"jammed": bool(props.get("is_jammed")),
			"slots": slots,
		})
	return out

func _player(players : Array, socket : int) -> Dictionary:
	for entry in players:
		if int(entry["socket"]) == socket:
			return entry
	return {}

func _bot_seats() -> Array:
	var seats = _seats_plugin()
	if seats == null:
		return []
	return seats.bot_properties()

func _seats_plugin():
	if _seats_mod == null or !is_instance_valid(_seats_mod):
		_seats_mod = mpe.find_mod("bot_seats.gd")
	return _seats_mod

func _mind_for(socket : int):
	if _minds.has(socket):
		return _minds[socket]
	if _mind_script == null:
		if !ResourceLoader.exists(MIND_PATH):
			mpe.flog("[brain] mind not found: %s" % MIND_PATH)
			return null
		_mind_script = load(MIND_PATH)
		if _mind_script == null:
			return null
	var mind = _mind_script.new()
	_minds[socket] = mind
	return mind

func _now() -> float:
	return Time.get_ticks_msec() / 1000.0

func _log_enabled() -> bool:
	return verbose

func _log(text : String) -> void:
	if verbose and mpe != null:
		mpe.flog("[brain] " + text)
