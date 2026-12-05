extends Node

# ============================================================================
# Round Randomizer - Steam (Godot 4.1) port of RoundRandomizer 0.2.1
#
# Unity original: rewrote MPMatchCustomizationSetting at round start and pushed
# it to the table over the game's own match-customization RPC.
#
# Steam build: the host is the only peer that rolls shells
# (MP_RoundManager.GenerateRandomSequence) and the only peer that decides how
# many items a grab phase gives out (GetRandomItemGrabAmount) - and it ships the
# resulting sequence to everyone in packet 8. Writing the numbers into the same
# match-customization dictionary the lobby writes them into therefore reaches
# every peer, vanilla or not, with no client patch and no timing race.
#
# -1 in that dictionary means "roll from the hardcoded preset", so installing
# concrete numbers is exactly the path the lobby's own customizer uses.
#
# Host only. Nothing is required on the other players.
# ============================================================================

var mpe = null
var cfg = null

var enabled := true
var verbose := true
var overwrite_custom_loads := false
var items_min := 1
var items_max := 5
var shells_min := 2
var shells_max := 10
var min_live_percent := 35
var max_live_percent := 65
var avoid_even_split_percent := 65
var lopsided_percent := 30

var _rng := RandomNumberGenerator.new()

func default_config() -> Dictionary:
	return {
		"RoundRandomizer": {"Enabled": true, "Verbose": true, "OverwriteCustomLoads": false},
		"RoundRandomizer.Items": {"ItemsMin": 1, "ItemsMax": 5},
					"RoundRandomizer.Shells": {
				"ShellsMin": 2,
			"ShellsMax": 10,
			"MinLivePercent": 35,
			"MaxLivePercent": 65,
			"AvoidEvenSplitPercent": 65,
			"LopsidedPercent": 30,
		},
	}

func setup(manager, config) -> void:
	mpe = manager
	cfg = config
	enabled = cfg.get_value("RoundRandomizer", "Enabled", true)
	verbose = cfg.get_value("RoundRandomizer", "Verbose", true)
	overwrite_custom_loads = cfg.get_value("RoundRandomizer", "OverwriteCustomLoads", false)
	items_min = cfg.get_value("RoundRandomizer.Items", "ItemsMin", 1)
	items_max = cfg.get_value("RoundRandomizer.Items", "ItemsMax", 5)
	shells_min = cfg.get_value("RoundRandomizer.Shells", "ShellsMin", 2)
	shells_max = cfg.get_value("RoundRandomizer.Shells", "ShellsMax", 10)
	min_live_percent = cfg.get_value("RoundRandomizer.Shells", "MinLivePercent", 35)
	max_live_percent = cfg.get_value("RoundRandomizer.Shells", "MaxLivePercent", 65)
	avoid_even_split_percent = cfg.get_value("RoundRandomizer.Shells", "AvoidEvenSplitPercent", 65)
	lopsided_percent = cfg.get_value("RoundRandomizer.Shells", "LopsidedPercent", 30)
	_rng.randomize()
	print("[rr] Round Randomizer ready: shells %d-%d, live %d-%d%%, lopsided %d%%, items %d-%d per player, enabled=%s" % [
		shells_min, shells_max, min_live_percent, max_live_percent,
		lopsided_percent, items_min, items_max, str(enabled)])
	mpe.flog("[rr] ready: shells %d-%d, live %d-%d%%, items %d-%d, overwrite=%s, enabled=%s" % [
		shells_min, shells_max, min_live_percent, max_live_percent,
		items_min, items_max, str(overwrite_custom_loads), str(enabled)])

# Planning happens in the lobby, before a single shell is rolled, so there is
# no race with MP_RoundManager generating the sequence in the same frame.
func tick() -> void:
	if !enabled or !mpe.is_host():
		return
	# Loads are read one at a time as each is pulled, so filling a load late is
	# still correct for every load that has not been pulled yet. Planning is
	# normally finished in the lobby; this keeps working when the dictionary is
	# only filled once the match starts (host never opened the customiser).
	var dictionary = customization_dictionary()
	if dictionary == null or dictionary.is_empty():
		return
	if pending_load_count(dictionary) == 0:
		return
	plan_match(dictionary)

# --- planning --------------------------------------------------------------

func customization_dictionary():
	var globals = get_node_or_null("/root/GlobalVariables")
	if globals == null:
		return null
	return globals.get("active_match_customization_dictionary")

# A load left at -1 is the game's own "roll from the preset" marker.
func pending_load_count(dictionary) -> int:
	var pending := 0
	for round_property in dictionary.round_property_array:
		for shell_load in round_property.shell_load_properties:
			if overwrite_custom_loads or int(shell_load.number_of_lives) == -1 || int(shell_load.number_of_blanks) == -1:
				pending += 1
	return pending

func plan_match(dictionary) -> void:
	var planned := 0
	for round_property in dictionary.round_property_array:
		var round_index = int(round_property.round_index)
		for shell_load in round_property.shell_load_properties:
			if !overwrite_custom_loads && int(shell_load.number_of_lives) != -1 && int(shell_load.number_of_blanks) != -1:
				continue
			var pair = roll_shells()
			var items = roll_items()
			shell_load.number_of_lives = pair[0]
			shell_load.number_of_blanks = pair[1]
			shell_load.number_of_items = items
			planned += 1
			if verbose:
				print("[rr] round %d load %d: %d shells (%d live / %d blank), %d item(s) per player" % [
					round_index, int(shell_load.sequence_index), pair[0] + pair[1],
					pair[0], pair[1], items])
	if planned > 0:
		print("[rr] planned %d shell load(s) across the match" % planned)
		mpe.flog("[rr] planned %d shell load(s) across the match" % planned)

# --- rolling ---------------------------------------------------------------

func roll_shells() -> Array:
	var low = clampi(shells_min, 2, 10)
	var high = clampi(shells_max, low, 10)
	var total = _rng.randi_range(low, high)

	var live_low = maxi(1, int(ceil(total * clampi(min_live_percent, 1, 90) / 100.0)))
	var live_high = mini(total - 1, int(floor(total * clampi(max_live_percent, 10, 99) / 100.0)))
	if live_high < live_low:
		live_high = live_low

	var live = _rng.randi_range(live_low, live_high)

	# A wide total on its own still reads as "about half live". Force some loads
	# to be visibly lopsided so the table cannot count on autopilot.
	if _rng.randi_range(0, 99) < clampi(lopsided_percent, 0, 90):
		var few = maxi(1, int(floor(total * 0.3)))
		var many = mini(total - 1, int(ceil(total * 0.7)))
		if _rng.randi_range(0, 1) == 0:
			live = _rng.randi_range(1, few)
		else:
			live = _rng.randi_range(many, total - 1)
		return [live, total - live]

	if total % 2 == 0 and live * 2 == total and _rng.randi_range(0, 99) < avoid_even_split_percent:
		if live - 1 >= live_low:
			live -= 1
		elif live + 1 <= live_high:
			live += 1

	return [live, total - live]

func roll_items() -> int:
	var low = clampi(items_min, 0, 7)
	var high = clampi(items_max, low, 7)
	return _rng.randi_range(low, high)
