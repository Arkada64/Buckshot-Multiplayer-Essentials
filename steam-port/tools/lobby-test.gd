extends SceneTree

# Unit tests for the lobby half of mods/bot_seats.gd: where the ADD BOTS row
# lands, that it behaves like the game's own rows, and that removing the bots
# keeps them removed.
#
# No game and no Steam: a Label holding a Button stands in for the lobby's
# "start game" row, and stubs stand in for the manager and for GlobalSteam.
# That covers the placement clone and the seating bookkeeping. It cannot show
# what the row looks like on screen - only that it is built the same way as the
# row it is cloned from.
#
# Run it with tools/run-tests.sh, or by hand from a throwaway Godot 4.1 project
# that has this file at res://lobby_test.gd and the mods at res://mods/:
#
#   godot --headless --path <project> --script res://lobby_test.gd

const BotSeats = preload("res://mods/bot_seats.gd")

var checks := 0
var failures := 0

func check(ok : bool, what : String) -> void:
	checks += 1
	if !ok:
		failures += 1
		print("FAIL: ", what)

# The lobby's "start game" row as the scene builds it: a Label with a Button
# child, and the Button carries the game's hover/press helper node - the one
# that would send "start game" if it came along with the clone.
class Row:
	static func make() -> Label:
		var label := Label.new()
		label.name = "start game"
		label.text = "MP_LOBBY START GAME"
		label.offset_left = 129.0
		label.offset_top = 295.0
		label.offset_right = 155.0
		label.offset_bottom = 353.0
		label.scale = Vector2(0.40064, 0.627268)
		label.add_theme_font_size_override("font_size", 39)
		var button := Button.new()
		button.name = "button_start game"
		var helper := Node.new()
		helper.name = "button class_start game"
		button.add_child(helper)
		label.add_child(button)
		return label

class FakeUi extends Node:
	var ui_button_start_game : Control = null
	var repaints := 0

	func UpdatePlayerList() -> void:
		repaints += 1

class FakeSteam extends Node:
	var LOBBY_ID := 765611900000000
	var members : Array = []
	var versions : Array = []

class FakeChecker extends Node:
	var membersHere_list : Array = []
	var amountOfPlayers_here := 1
	var fs := false
	var ui := Label.new()
	var updates := 0
	var broadcast_joins := 0

	func UpdateMemberList() -> void:
		updates += 1
		ui.text = "WAITING (%d/%d)" % [amountOfPlayers_here, amountOfPlayers_here]

	func MemberJoinedList(_id : int) -> void:
		broadcast_joins += 1

class FakeManager extends Node:
	var steam_ref : Node = null
	var ui_ref : Node = null
	var checker : Node = null
	var self_id := 1
	var host_id := 1
	var intermediary = null
	var log_lines : Array = []

	func member_checker() -> Node:
		return checker

	func flog(message : String) -> void:
		log_lines.append(message)

	func steam_node() -> Node:
		return steam_ref

	func lobby_ui() -> Node:
		return ui_ref

	func get_steam_id() -> int:
		return self_id

	func get_host_id() -> int:
		return host_id

	func is_host() -> bool:
		return self_id == host_id

	func lobby_members() -> Array:
		return steam_ref.members

	func versions_checked() -> Array:
		return steam_ref.versions

# A host sitting in a Steam lobby, ready for a mod to be dropped into it.
class Lobby:
	var manager := FakeManager.new()
	var steam := FakeSteam.new()
	var ui := FakeUi.new()
	var column := Control.new()
	var start : Label = null
	var mod = null

	func _init() -> void:
		start = Row.make()
		column.add_child(start)
		ui.ui_button_start_game = start
		manager.steam_ref = steam
		manager.ui_ref = ui
		mod = BotSeats.new()
		mod.mpe = manager
		mod.max_bots = 3

# The lobby's own column holds one row more, one row lower, in its own style.
func test_placement() -> void:
	var lobby := Lobby.new()
	lobby.mod._build_button(lobby.ui)
	var row = lobby.mod._label

	check(row != null, "the ADD BOTS row is built")
	if row == null:
		return
	check(row.get_parent() == lobby.column, "it lives in the lobby's own column")
	check(lobby.column.get_child_count() == 2, "one row added beside start game")
	check(row.text == "ADD BOTS", "it reads ADD BOTS")
	check(row.scale == lobby.start.scale, "same scale as the row it was cloned from")
	check(row.get_theme_font("font") == lobby.start.get_theme_font("font"), "same font")
	check(row.get_theme_font_size("font_size") == 39, "same font size")
	check(row.offset_left == lobby.start.offset_left, "same left edge")
	check(row.offset_top == lobby.start.offset_top + 26.0, "exactly one row lower")
	check(!row.visible, "hidden until the host asks to see it")

	var button : Button = null
	for child in row.get_children():
		button = child as Button
	check(button != null, "the row has a click target")
	if button == null:
		return
	check(button.get_child_count() == 0, "the start-game helper did not come along")
	var wired := false
	for connection in button.pressed.get_connections():
		if connection["callable"].get_method() == "_on_button_pressed":
			wired = true
	check(wired, "pressing it runs the bot button, not start game")

# The row seats them on request, and nothing seats them again afterwards.
func test_remove_sticks() -> void:
	var lobby := Lobby.new()
	lobby.mod._build_button(lobby.ui)

	lobby.mod._on_button_pressed()
	check(lobby.mod._bot_ids.size() == 3, "ADD BOTS seats three")
	check(lobby.mod._label.text == "REMOVE BOTS", "the row turns into REMOVE BOTS")
	check(lobby.steam.members.size() == 3, "the player list shows them")

	lobby.mod._lobby_tick()
	check(lobby.mod._bot_ids.size() == 3, "they stay seated while the lobby is open")

	lobby.mod._on_button_pressed()
	check(lobby.mod._bot_ids.is_empty(), "REMOVE BOTS empties the seats")
	check(lobby.steam.members.is_empty(), "the player list is empty again")
	check(lobby.mod._label.text == "ADD BOTS", "the row offers them again")
	check(lobby.ui.repaints >= 1, "the player list was repainted")

	for i in 5:
		lobby.mod._lobby_tick()
	check(lobby.mod._bot_ids.is_empty(), "and nothing seats them again on its own")

	lobby.mod._on_button_pressed()
	check(lobby.mod._bot_ids.size() == 3, "ADD BOTS seats them again on demand")

# Bot arrivals are fed into the host's own gate directly: the game's
# MemberJoinedList would broadcast the host's count to clients, which is what
# put "4 / 2" on a client's waiting screen.
func test_arrivals_do_not_broadcast() -> void:
	var lobby := Lobby.new()
	lobby.manager.checker = FakeChecker.new()
	lobby.mod._build_button(lobby.ui)
	lobby.mod._on_button_pressed()
	var checker = lobby.manager.checker
	var before = checker.amountOfPlayers_here

	lobby.mod._feed_arrivals()
	check(checker.broadcast_joins == 0, "bot arrivals do not use the broadcast path")
	check(checker.amountOfPlayers_here == before + 3, "all three bots counted as arrived")
	check(checker.membersHere_list.size() == 3, "bot ids are in the arrived list")
	check(checker.updates >= 1, "the host's waiting label is refreshed")
	check(lobby.manager.log_lines.size() >= 3, "each bot arrival is logged")

	var again = checker.amountOfPlayers_here
	lobby.mod._feed_arrivals()
	check(checker.amountOfPlayers_here == again, "a bot is only counted once")

# A client with the mod mirrors the host's roster in its lobby list and clears
# the rows again when the host removes the bots.
func test_client_roster() -> void:
	var lobby := Lobby.new()
	var members = [{"steam_id": 76561198000000001, "steam_name": "Host"}]
	lobby.mod._apply_roster([[76561190000100001, "Kolya Voronin"]], 4)
	check(lobby.mod._apply_client_members(members), "the client list changes")
	check(members.size() == 2, "the bot row is added")
	check(members[1]["steam_name"] == "Kolya Voronin", "under the host's name")
	check(!lobby.mod._apply_client_members(members), "a second pass changes nothing")

	lobby.mod._apply_roster([], 1)
	check(lobby.mod._apply_client_members(members), "the client list changes again")
	check(members.size() == 1, "the bot row is removed when the host drops it")

# Every lobby opens empty: there is no auto-seat to fill the seats first.
func test_opens_empty() -> void:
	var lobby := Lobby.new()
	lobby.mod._build_button(lobby.ui)

	lobby.mod._lobby_tick()
	check(lobby.mod._bot_ids.is_empty(), "the lobby opens with no bots")
	check(lobby.mod._label.visible, "but the row is offered")

	lobby.mod._on_button_pressed()
	check(lobby.mod._bot_ids.size() == 3, "ADD BOTS fills the free seats")

# A human at the table keeps their seat; the bots only take what is left.
func test_humans_first() -> void:
	var lobby := Lobby.new()
	lobby.steam.members.append({"steam_id": 76561198000000001, "steam_name": "Arkada"})
	lobby.steam.versions.append(76561198000000001)
	lobby.mod._build_button(lobby.ui)

	lobby.mod._on_button_pressed()
	check(lobby.mod._bot_ids.size() == 3, "three bots beside one human at four seats")
	check(lobby.steam.members.size() == 4, "the list is full, not overflowing")

func _initialize() -> void:
	test_placement()
	test_remove_sticks()
	test_opens_empty()
	test_humans_first()
	test_arrivals_do_not_broadcast()
	test_client_roster()
	print("%d checks, %d failure(s)" % [checks, failures])
	quit(1 if failures > 0 else 0)
