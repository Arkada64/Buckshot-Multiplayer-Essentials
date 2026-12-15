extends Node

# ============================================================================
# Bot Seats - Steam (Godot 4.1) port of BotSeats 0.8.12
#          (BotSeatManager + BotNames + LobbyBotButton + LobbyGate)
#
# Unity original: every bot was a second Photon Fusion client inside the host
# process, joined to the host's own session with its own connection token, and
# a Harmony patch re-enabled the lobby's START button because the bot joins
# skipped the "a player is joining" sequence.
#
# Steam build: there is no second peer to run. The Steam lobby *is* a member
# list the game paints straight onto its own player rows, and the host is the
# only peer that reads it when it seats everybody - so a bot here is:
#
#   1. a lobby member. It is added to GlobalSteam.LOBBY_MEMBERS while the host
#      sits in the lobby, so the game's own player list shows it by name, and
#      its Steam id is put into GlobalVariables.steam_id_version_checked_array,
#      which is the only thing the lobby's START button waits on (the Store
#      build needed a Harmony patch for the same gate).
#   2. an arrival report. When the host reaches mp_main, MemberChecker waits for
#      one "member joined" per lobby member. Nothing will ever send one for a
#      fake id, so this mod feeds it host-side, and the game seats the bots with
#      everybody else in SetupDictionary/SetupInstances.
#   3. a client-shaped request stream. Bot Brain (bot_brain.gd) builds exactly
#      the dictionary a human client sends and pushes it through the host's own
#      verifier, the same way a packet from Steam would arrive.
#
# Nothing is faked in the game state: if a request would be illegal the verifier
# drops it, the same as it would for a person.
#
# Host only for the game state. A client that has the mod installed gets the
# bot roster from the host on a side channel, so it can show the bot rows in
# the lobby and the bot names in the match; a client without the mod still
# joins and plays normally, it just cannot draw rows for players Steam has never
# heard of. Nothing the client sends can change the match.
# ============================================================================

# BotNames.Pool, unchanged.
const BOT_NAMES := [
	"Kolya Voronin", "Zhenya Nine Lives", "Tolya Two Shells",
	"Vadim No Refund", "Grisha Bookie", "Sasha Cold Hands",
	"Boris Ten Percent", "Yura the Grease", "Pasha Underpass",
	"Ilya Nightshift", "Dima Deadbolt", "Maks Collateral",
	"Sergei Shortchange", "Roman Rouble", "Lyonya Last Call",
	"Kostya Black Tooth", "Misha the Ledger", "Anton Grey Market",
	"Stepan Backroom", "Vitya Half Bottle", "Slava Cash Only",
	"Gena the Doorman", "Timur No Questions", "Arkady Wiretap",
	"Oleg Quiet Money", "Fyodor Night Bus", "Vasya Three Aces",
	"Ruslan Back Alley", "Igor Kerosene", "Bogdan Dead Chamber",
	"Lev the Curtain", "Petya One Shot", "Kirill Blackjack",
	"Senyak the Loop", "Artem Payday", "Yefim Quiet Table",
]

const MAX_SEATS := 4

# Fake Steam ids: a real id for this account is 76561198..., so nothing here
# can ever collide with a player who joins the lobby.
const FIRST_FAKE_ID := 76561190000100001

# The item phase is played through the game's own third-person hand
# animations, so it has to keep pace with them.
const GRAB_OPEN_SECONDS := 2.0
const GRAB_STEP_SECONDS := 0.85
const GRAB_PLACE_SECONDS := 0.85
const GRAB_PHASE_TIMEOUT := 20.0

# The lobby button is a clone of the game's own "start game" row, so it lands in
# the same column, in the same font and at the same size as the options around
# it, instead of floating over them.
const BUTTON_TEXT_ADD := "ADD BOTS"
const BUTTON_TEXT_REMOVE := "REMOVE BOTS"
const BUTTON_ROW_STEP := 26.0

# Side channel for the bot roster. The game reads P2P channel 0 only, so a
# packet on channel 1 is invisible to a client without the mod and can be read
# by a client that has it without touching the game's own packet stream.
const MOD_CHANNEL := 1
const ROSTER_HEARTBEAT := 1.5

var mpe = null
var cfg = null

var enabled := true
var max_bots := 3
var reserve_seats := 0
var verbose := true

var _rng := RandomNumberGenerator.new()

# --- the lobby button ------------------------------------------------------
var _label : Label = null
# "shown", or why it is not: logged once per state so "there is no button" is
# always answerable from mpe.log.
var _ui_state := ""

# --- seat bookkeeping ------------------------------------------------------
# _known_ids is every fake id this session has minted (so a leftover member row
# is still recognised as a bot); _bot_ids is the ones it currently seats.
var _known_ids : Array = []
var _bot_ids : Array = []
var _names := {}
var _next_id := FIRST_FAKE_ID
var _next_number := 1
var _wanted := false
var _away_since := -1.0

# --- match bookkeeping -----------------------------------------------------
var _members_cleaned := false
var _checker = null
var _arrived_fed := {}
var _named_ids := {}
var _grab := {}

# --- roster sync (host sends, a modded client reads) ------------------------
var _roster_sent_at := -100.0
var _roster_signature := ""
var _client_bots := {}      # bot id -> name, as told by the host
var _client_seen_ids := {}  # every id the host has ever called a bot
var _client_total := 0      # host's player count including the bots

func default_config() -> Dictionary:
	return {
		"Bots": {
			"Enabled": true,
			"MaxBots": 3,
			"ReserveSeats": 0,
			"ThinkDelay": 1.2,
			"TurnTimeout": 15.0,
			"Verbose": true,
		},
	}

func setup(manager, config) -> void:
	mpe = manager
	cfg = config
	enabled = cfg.get_value("Bots", "Enabled", true)
	max_bots = cfg.get_value("Bots", "MaxBots", 3)
	reserve_seats = cfg.get_value("Bots", "ReserveSeats", 0)
	verbose = cfg.get_value("Bots", "Verbose", true)
	_rng.randomize()
	print("[bots] Bot Seats ready (host side): max %d, reserve %d, enabled=%s" % [
		max_bots, reserve_seats, str(enabled)])
	mpe.flog("[bots] Bot Seats ready (host side): max %d, reserve %d, enabled=%s" % [
		max_bots, reserve_seats, str(enabled)])

func tick() -> void:
	if !enabled:
		_hide_button("bots are disabled in buckshot.mpe.cfg")
		return
	if mpe.intermediary == null:
		_reset_match()
		if mpe.is_host():
			_lobby_tick()
		else:
			_hide_button("this player is not the host")
			_client_lobby_tick()
		return
	_hide_button()
	if !mpe.is_host():
		_client_match_tick()
		return
	_feed_arrivals()
	_sync_seats()
	_cleanup_members()
	_drive_items()
	_send_roster()

# --- the lobby button ------------------------------------------------------

func _lobby_tick() -> void:
	var steam = mpe.steam_node()
	var ui = mpe.lobby_ui()
	if steam == null or ui == null:
		_hide_button("no lobby UI yet (steam %s, ui %s)" % [str(steam != null), str(ui != null)])
		var now = _now()
		if _away_since < 0.0:
			_away_since = now
		elif now - _away_since > 2.5:
			_forget_table()
		return
	_away_since = -1.0

	if int(steam.get("LOBBY_ID")) == 0:
		_hide_button("not in a Steam lobby")
		_forget_table()
		return

	if mpe.get_steam_id() != mpe.get_host_id():
		_hide_button("this player is not the host (%d, host %d)" % [mpe.get_steam_id(), mpe.get_host_id()])
		return

	if _wanted:
		_ensure_bots(ui)
	else:
		_clear_bots(ui)
	_show_button(ui)
	_send_roster()

func _show_button(ui) -> void:
	if !is_instance_valid(_label) or _label.get_parent() == null:
		_build_button(ui)
	if !is_instance_valid(_label):
		return
	_label.visible = true
	var label = BUTTON_TEXT_REMOVE if !_bot_ids.is_empty() else BUTTON_TEXT_ADD
	if _label.text != label:
		_label.text = label
	_set_ui_state("shown as %s" % label)

# state is "shown …", or the reason it is hidden. Logged on change only, so the
# mod can explain a missing button without filling the log.
func _set_ui_state(state : String) -> void:
	if state == _ui_state:
		return
	_ui_state = state
	mpe.flog("[lobby] bot button %s" % state)

func _hide_button(reason : String = "") -> void:
	if is_instance_valid(_label):
		_label.visible = false
	if reason != "":
		_set_ui_state("hidden - %s" % reason)

# Clone the game's own "start game" row - a Label with a Button child - one row
# down in the same column, so it has the lobby's font, outline, scale, left edge
# and hover behaviour instead of being an overlay on top of them.
func _build_button(ui) -> void:
	_label = null
	var start = ui.get("ui_button_start_game")
	if start == null or !is_instance_valid(start) or start.get_parent() == null:
		_set_ui_state("hidden - the lobby has no start game row to sit under")
		return
	var row := start.duplicate() as Label
	# duplicate() brings the row's hover/press helper along, and that helper
	# sends "start game" when the row is clicked. Drop it before the clone
	# enters the tree, then wire our own handler to the row's button.
	for child in row.get_children():
		for helper in child.get_children():
			helper.free()
	row.name = "MPE_BotSeats"
	row.text = BUTTON_TEXT_ADD
	row.visible = false
	row.offset_top += BUTTON_ROW_STEP
	row.offset_bottom += BUTTON_ROW_STEP
	start.get_parent().add_child(row)
	for child in row.get_children():
		var button := child as Button
		if button != null:
			button.focus_mode = Control.FOCUS_NONE
			button.pressed.connect(_on_button_pressed)
	_label = row
	mpe.flog("[lobby] bot button added as a lobby row under start game")

func _on_button_pressed() -> void:
	var ui = mpe.lobby_ui()
	if ui == null:
		return
	if !_bot_ids.is_empty():
		mpe.flog("[lobby] button: removing bots")
		_wanted = false
		_clear_bots(ui)
	else:
		mpe.flog("[lobby] button: adding bots")
		_wanted = true
		_ensure_bots(ui)
	_show_button(ui)

# --- lobby membership ------------------------------------------------------

func _ensure_bots(ui) -> void:
	var steam = mpe.steam_node()
	if steam == null:
		return
	var members = mpe.lobby_members()
	var versions = mpe.versions_checked()
	if members == null or versions == null:
		return

	var humans := 0
	for member in members:
		if !(int(member.get("steam_id")) in _known_ids):
			humans += 1

	var free = maxi(0, MAX_SEATS - humans - clampi(reserve_seats, 0, MAX_SEATS - 1))
	var want = clampi(max_bots, 0, free)

	while _bot_ids.size() > want:
		var dropped = _bot_ids.pop_back()
		_names.erase(dropped)
	while _bot_ids.size() < want:
		var id = _next_free_id(members)
		if id == 0:
			break
		_bot_ids.append(id)
		_names[id] = _pick_name()

	var changed := false
	for id in _bot_ids:
		if _member_index(members, id) < 0:
			members.append({"steam_id": id, "steam_name": str(_names.get(id, "Bot"))})
			changed = true
		if !(id in versions):
			versions.append(id)
			changed = true

	for member in members.duplicate():
		var id = int(member.get("steam_id"))
		if (id in _known_ids) and !(id in _bot_ids):
			members.erase(member)
			if id in versions:
				versions.erase(id)
			changed = true

	if changed:
		ui.UpdatePlayerList()
		if verbose:
			mpe.flog("[lobby] %d bot(s) seated: %s" % [_bot_ids.size(), _name_list()])

func _clear_bots(ui) -> void:
	var members = mpe.lobby_members()
	var versions = mpe.versions_checked()
	if members == null:
		return
	var changed := false
	for member in members.duplicate():
		var id = int(member.get("steam_id"))
		if id in _known_ids:
			members.erase(member)
			changed = true
	for id in _bot_ids:
		if versions != null and id in versions:
			versions.erase(id)
			changed = true
	_bot_ids.clear()
	_names.clear()
	if changed:
		ui.UpdatePlayerList()
		mpe.flog("[lobby] bots removed from the table")

func _forget_table() -> void:
	if mpe.intermediary != null:
		return
	# Still in a Steam lobby: the table is only forgotten when the host leaves it.
	var steam = mpe.steam_node()
	if steam != null and int(steam.get("LOBBY_ID")) != 0:
		return
	_wanted = false
	_label = null
	_bot_ids.clear()
	_names.clear()
	_known_ids.clear()
	_named_ids.clear()
	_roster_signature = ""
	_roster_sent_at = -100.0
	_away_since = -1.0

func _next_free_id(members) -> int:
	var guard := 0
	while guard < 1000:
		guard += 1
		var id = _next_id
		_next_id += 1
		if id in _known_ids:
			continue
		if _member_index(members, id) >= 0:
			continue
		_known_ids.append(id)
		return id
	return 0

# BotNames.Pick: a name nobody at the table is using, or a numbered fallback
# once the pool runs dry.
func _pick_name() -> String:
	var used = _names.values()
	var free := []
	for candidate_name in BOT_NAMES:
		if !(candidate_name in used):
			free.append(candidate_name)
	if free.is_empty():
		while true:
			var candidate = "BOT %d" % _next_number
			_next_number += 1
			if !(candidate in used):
				return candidate
	return free[_rng.randi_range(0, free.size() - 1)]

func _member_index(members, id : int) -> int:
	for i in range(members.size()):
		if int(members[i].get("steam_id")) == id:
			return i
	return -1

func _name_list() -> String:
	var parts := []
	for id in _bot_ids:
		parts.append(str(_names.get(id, "?")))
	return ", ".join(parts)

# --- the match -------------------------------------------------------------

# MemberChecker waits for one report per lobby member before it hands the table
# to SetupDictionary. A fake id will never send one, so the host sends it for
# them - the same thing the "member joined list" packet does.
func _feed_arrivals() -> void:
	var checker = mpe.member_checker()
	if checker == null:
		return
	# A new mp_main means a new gate: nothing has arrived for this one yet.
	if !is_same(checker, _checker):
		_checker = checker
		_arrived_fed.clear()
	if bool(checker.get("fs")):
		return
	var members = mpe.lobby_members()
	if members == null:
		return
	for id in _bot_ids:
		if _arrived_fed.has(id):
			continue
		if _member_index(members, id) < 0:
			continue
		# The same bookkeeping MemberJoinedList does, without its broadcast. That
		# broadcast carries the host's arrived count (humans + bots), and a client
		# compares it with its own Steam member list, which holds real players
		# only: that mismatch is what showed "4 / 2" on the client's waiting
		# screen while the host read "4 / 4". Feeding the count here leaves the
		# host's own screen correct and lets the host's gate open on its own.
		var here = checker.get("membersHere_list")
		if here != null and !(id in here):
			here.append(id)
		checker.set("amountOfPlayers_here", int(checker.get("amountOfPlayers_here")) + 1)
		checker.UpdateMemberList()
		_arrived_fed[id] = true
		mpe.flog("[lobby] %s reached the table" % str(_names.get(id, "bot")))

func _sync_seats() -> void:
	for props in mpe.seats():
		if props == null or !is_instance_valid(props):
			continue
		var id = int(props.get("user_id"))
		if !(id in _bot_ids):
			continue
		# SetupInstances names every seat from Steam, which cannot answer for a
		# made-up id, so the name is written again here.
		var wanted_name = str(_names.get(id, "Bot"))
		if str(props.get("user_name")) != wanted_name:
			props.set("user_name", wanted_name)
		_nametag(props, wanted_name)
		props.set("cpu_enabled", true)
		if !_named_ids.has(id):
			_named_ids[id] = true
			mpe.flog("[bots] seat %d is %s" % [int(props.get("socket_number")), wanted_name])

# The label above a seat is filled by MP_UserStateManager.SetState from
# Steam.getFriendPersonaName(user_id), and Steam has never heard of a bot's
# made-up id - so it reads "[unknown]" and the bots look anonymous. The label is
# a plain Label3D on the seat's state manager, so the bot's name is written into
# it here, cut to the same 19 characters the game uses.
func _nametag(props, wanted_name : String) -> void:
	var state = props.get("state_manager")
	if state == null or !is_instance_valid(state):
		return
	var tag = state.get("nametag")
	if tag == null or !is_instance_valid(tag):
		return
	var shown = wanted_name.left(19)
	if str(tag.text) != shown:
		tag.text = shown

# Bots are not real Steam peers. Leaving them in LOBBY_MEMBERS would make every
# broadcast in the match try to send P2P packets to ids Steam has never heard of,
# and a lobby refresh (get_lobby_members rebuilds the list from Steam) would look
# like all the bots left at once and tear their seats down. Once the game has
# read the list and seated everybody, they only need to exist as seats.
func _cleanup_members() -> void:
	if _members_cleaned or _bot_ids.is_empty():
		return
	var has_seats := false
	for props in mpe.seats():
		if props != null and int(props.get("user_id")) in _bot_ids:
			has_seats = true
			break
	if !has_seats:
		return
	var members = mpe.lobby_members()
	if members != null:
		for member in members.duplicate():
			if int(member.get("steam_id")) in _known_ids:
				members.erase(member)
	_members_cleaned = true
	mpe.flog("[bots] %d bot(s) playing host side" % _bot_ids.size())

func _reset_match() -> void:
	if mpe.intermediary == null and _members_cleaned:
		_members_cleaned = false
		_arrived_fed.clear()
		_named_ids.clear()
		_grab.clear()

# --- roster sync ------------------------------------------------------------

# The real Steam peers at this table: lobby members that are not this machine
# and not one of the bot ids.
func _human_member_ids() -> Array:
	var out := []
	var members = mpe.lobby_members()
	if members == null:
		return out
	var self_id = mpe.get_steam_id()
	for member in members:
		var id = int(member.get("steam_id"))
		if id == self_id or id in _known_ids or id in out:
			continue
		out.append(id)
	return out

func _roster_signature_now() -> String:
	var parts := []
	for id in _bot_ids:
		parts.append("%d:%s" % [int(id), str(_names.get(id, "Bot"))])
	return "|".join(parts)

func _send_roster() -> void:
	var api = _steam_api()
	if api == null:
		return
	var now = _now()
	var signature = _roster_signature_now()
	if signature == _roster_signature and now - _roster_sent_at < ROSTER_HEARTBEAT:
		return
	var targets = _human_member_ids()
	if targets.is_empty():
		return
	_roster_signature = signature
	_roster_sent_at = now
	var bots := []
	for id in _bot_ids:
		bots.append([int(id), str(_names.get(id, "Bot"))])
	var humans := 0
	var members = mpe.lobby_members()
	if members != null:
		for member in members:
			if !(int(member.get("steam_id")) in _known_ids):
				humans += 1
	var payload = {
		"mpe": "roster",
		"bots": bots,
		"total": humans + _bot_ids.size(),
	}
	var data : PackedByteArray = var_to_bytes(payload).compress(FileAccess.COMPRESSION_GZIP)
	# Unreliable: the roster is idempotent and repeated on a heartbeat, so a lost
	# packet costs a frame of staleness and nothing else. A vanilla client never
	# reads the channel, so it must not queue reliable data it will never drain.
	var send_type = 0
	for target in targets:
		api.call("sendP2PPacket", int(target), data, send_type, MOD_CHANNEL)

# --- client side (only on a machine that has the mod installed) -------------

func _steam_api():
	if Engine.has_singleton("Steam"):
		return Engine.get_singleton("Steam")
	return null

func _poll_mod_packets() -> void:
	var api = _steam_api()
	if api == null:
		return
	var guard := 0
	while guard < 8:
		guard += 1
		var size = int(api.call("getAvailableP2PPacketSize", MOD_CHANNEL))
		if size <= 0:
			break
		var packet = api.call("readP2PPacket", size, MOD_CHANNEL)
		if !(packet is Dictionary) or !packet.has("data"):
			continue
		var bytes = packet["data"]
		if !(bytes is PackedByteArray) or bytes.is_empty():
			continue
		var raw = bytes.decompress_dynamic(-1, FileAccess.COMPRESSION_GZIP)
		if raw == null or raw.is_empty():
			continue
		var data = bytes_to_var(raw)
		if !(data is Dictionary) or str(data.get("mpe", "")) != "roster":
			continue
		_apply_roster(data.get("bots", []), int(data.get("total", 0)))

func _apply_roster(bots, total : int) -> void:
	var fresh := {}
	if bots is Array:
		for entry in bots:
			if entry is Array and entry.size() >= 2:
				fresh[int(entry[0])] = str(entry[1])
	_client_total = total
	if fresh == _client_bots:
		return
	for id in fresh:
		_client_seen_ids[int(id)] = true
	_client_bots = fresh
	mpe.flog("[lobby] host roster: %d bot(s)" % _client_bots.size())

func _clear_client_roster() -> void:
	_client_bots.clear()
	_client_seen_ids.clear()
	_client_total = 0

# Makes the client's lobby list hold the host's bot rows under the names the
# host gave them, so both screens show the same table.
func _apply_client_members(members) -> bool:
	var changed := false
	for member in members.duplicate():
		var id = int(member.get("steam_id"))
		if (id in _client_seen_ids) and !_client_bots.has(id):
			members.erase(member)
			changed = true
	for id in _client_bots:
		var idx = _member_index(members, int(id))
		var wanted_name = str(_client_bots[id])
		if idx < 0:
			members.append({"steam_id": int(id), "steam_name": wanted_name})
			changed = true
		elif str(members[idx].get("steam_name")) != wanted_name:
			members[idx]["steam_name"] = wanted_name
			changed = true
	return changed

func _client_lobby_tick() -> void:
	_poll_mod_packets()
	var steam = mpe.steam_node()
	if steam == null or int(steam.get("LOBBY_ID")) == 0:
		_clear_client_roster()
		return
	var members = mpe.lobby_members()
	var ui = mpe.lobby_ui()
	if members == null or ui == null:
		return
	if _apply_client_members(members):
		ui.UpdatePlayerList()

func _client_match_tick() -> void:
	_poll_mod_packets()
	# CheckLobbyMemberArray compares the lobby list with the seats; a bot row
	# left in the client's list here would look like a player who left and tear
	# the bot's seat down, so the in-match list holds real players only.
	var members = mpe.lobby_members()
	if members != null:
		for member in members.duplicate():
			if int(member.get("steam_id")) in _client_seen_ids:
				members.erase(member)
	_sync_client_seats()
	_client_waiting_label()

func _sync_client_seats() -> void:
	if _client_bots.is_empty():
		return
	for props in mpe.seats():
		if props == null or !is_instance_valid(props):
			continue
		var id = int(props.get("user_id"))
		if !_client_bots.has(id):
			continue
		var wanted_name = str(_client_bots[id])
		if str(props.get("user_name")) != wanted_name:
			props.set("user_name", wanted_name)
		_nametag(props, wanted_name)

# The waiting screen counts arrivals against the client's own Steam member list.
# The host's roster knows the real table size, so the client prints that instead
# of the "4 / 2" the bot arrivals used to produce.
func _client_waiting_label() -> void:
	if _client_total <= 0:
		return
	var checker = mpe.member_checker()
	if checker == null or bool(checker.get("fs")):
		return
	var label = checker.get("ui")
	if label == null or !is_instance_valid(label):
		return
	var wanted = tr("MP_UI WAITING FOR PLAYERS") + " (%d/%d)" % [_client_total, _client_total]
	if str(label.text) != wanted:
		label.text = wanted

# --- item phases -----------------------------------------------------------

# A human client calls GrabItemRequest / PlaceItemRequest from its briefcase UI.
# The host can issue the same requests for a bot's socket, and the game's
# non-owner branch then plays the hands, moves the item out of the case, fills
# the bot's grid and registers the inventory - so bots really take items.
func _drive_items() -> void:
	var gs = mpe.game_state
	if gs == null:
		return
	if !bool(gs.get("MAIN_item_grabbing_in_progress")):
		if !_grab.is_empty():
			mpe.flog("[items] grab phase closed")
		_grab.clear()
		return

	var now = _now()
	for props in mpe.seats():
		if props == null or !is_instance_valid(props):
			continue
		if !(int(props.get("user_id")) in _bot_ids):
			continue
		var socket = int(props.get("socket_number"))

		# The item phase also runs when the shotgun is reloaded mid-round, and a
		# dead seat can still be flagged. Driving grabs there plays the briefcase
		# and hand animations, which stands the corpse back up.
		if int(props.get("health_current")) <= 0:
			if bool(props.get("is_grabbing_items")):
				props.set("is_grabbing_items", false)
				mpe.flog("[items] dead bot on socket %d - leaving its briefcase alone" % socket)
			_grab.erase(socket)
			continue

		if !bool(props.get("is_grabbing_items")):
			_grab.erase(socket)
			continue

		if !_grab.has(socket):
			_grab[socket] = {"since": now, "next_at": now + GRAB_OPEN_SECONDS}
			mpe.flog("[items] bot on socket %d starts to grab" % socket)
			continue

		var state = _grab[socket]
		if now - float(state["since"]) > GRAB_PHASE_TIMEOUT:
			mpe.flog("[items] bot on socket %d did not finish its grab phase - closing it" % socket)
			props.set("is_grabbing_items", false)
			_grab.erase(socket)
			continue
		if now < float(state["next_at"]):
			continue

		if !bool(props.get("is_holding_item_to_place")):
			if gs.GetItemToGrab(props, false) == null:
				mpe.flog("[items] bot on socket %d has nothing left to take" % socket)
				props.set("is_grabbing_items", false)
				var manager = props.get("item_manager")
				if manager != null and manager.has_method("EndItemGrabbingAfterNonEligible"):
					manager.EndItemGrabbingAfterNonEligible()
				_grab.erase(socket)
				gs.CheckIfItemGrabbingFinishedForAllUsers()
				continue
			if mpe.request("grab item request", 17, {"sent_from_socket": socket}):
				state["next_at"] = now + GRAB_STEP_SECONDS
			else:
				state["next_at"] = now + 1.5
			continue

		var grid = _first_free_grid(gs, socket)
		if grid < 0:
			mpe.flog("[items] bot on socket %d has no free grid slot - closing its grab phase" % socket)
			props.set("is_grabbing_items", false)
			_grab.erase(socket)
			continue
		if mpe.request("place item request", 19, {"sent_from_socket": socket, "local_grid_index": grid}):
			# The game closes the phase itself on the last placement; that one runs
			# the briefcase return too, so it needs a beat longer.
			var was_last = !bool(props.get("is_grabbing_items"))
			state["next_at"] = now + GRAB_PLACE_SECONDS + (0.3 if was_last else 0.0)
		else:
			state["next_at"] = now + 1.5

func _first_free_grid(gs, socket : int) -> int:
	var inventory = gs.get("MAIN_inventory_by_socket")
	if inventory == null or socket < 0 or socket >= inventory.size():
		return -1
	for i in range(inventory[socket].size()):
		var slot = inventory[socket][i]
		if slot == null or (slot is Dictionary and slot.is_empty()):
			return i
	return -1

# --- small helpers ---------------------------------------------------------

func _now() -> float:
	return Time.get_ticks_msec() / 1000.0

func bot_ids() -> Array:
	return _bot_ids.duplicate()

func is_bot_id(user_id : int) -> bool:
	return user_id in _bot_ids

func bot_name(user_id : int) -> String:
	return str(_names.get(user_id, "Bot"))

func bot_properties() -> Array:
	var out := []
	for props in mpe.seats():
		if props != null and is_instance_valid(props) and int(props.get("user_id")) in _bot_ids:
			out.append(props)
	return out
