extends Node

# ============================================================================
# Buckshot Multiplayer Essentials - Steam (Godot 4.1) port
#
# Manager. Loaded by the hook in the patched res://scripts/Steam.gd, then loads
# every *other* mod file from the same staged folder next to it.
#
# Every mod here is host-authoritative: none of the plugins need to be installed
# by the players who join. Each mod exposes:
#     setup(manager, cfg)  - once, when loaded
#     default_config()     - Dictionary of section -> key -> default
#     tick()               - every frame, in the lobby and in a match
# ============================================================================

const CONFIG_PATH := "user://buckshot.mpe.cfg"
const MOD_DIR := "user://mpe_mods/"
const MOD_FILES := ["bot_seats.gd", "bot_brain.gd", "rr_round_randomizer.gd"]

var cfg : ConfigFile = ConfigFile.new()
var intermediary = null
var game_state = null
var instance_handler = null
var local_properties = null
var mods : Array = []

# True while the mp_main scene is up and its managers resolved. The mods run in
# the lobby too (the bot button lives there), so this is a state flag rather than
# a gate on tick().
var in_match := false

# Same log file the bootstrap writes to, so a support report is one file.
func flog(text : String) -> void:
	print(text)
	var file = FileAccess.open("user://mpe.log", FileAccess.READ_WRITE)
	if file == null:
		file = FileAccess.open("user://mpe.log", FileAccess.WRITE)
	if file == null:
		return
	file.seek_end()
	file.store_line("%s  %s" % [Time.get_time_string_from_system(), text])
	file.close()

func _ready() -> void:
	process_priority = -100
	load_config()
	# Mods are optional: the installer lets a player take the bots, the
	# randomizer or both, and only what is in the staging folder exists here.
	var have_seats = ResourceLoader.exists(MOD_DIR + "bot_seats.gd")
	for file_name in MOD_FILES:
		if file_name == "bot_brain.gd" and !have_seats:
			flog("[mpe] bot_brain.gd skipped: it needs bot_seats.gd")
			continue
		var mod = load_mod(file_name)
		if mod != null:
			mods.append(mod)
	flog("[mpe] Buckshot Multiplayer Essentials (Steam) ready - %d mod(s) active" % mods.size())
	save_config()

func load_mod(file_name : String):
	var path : String = MOD_DIR + file_name
	if !ResourceLoader.exists(path):
		flog("[mpe] %s not installed" % file_name)
		return null
	var script = load(path)
	if script == null:
		flog("[mpe] %s failed to load" % path)
		return null
	var instance = script.new()
	if instance == null:
		return null
	add_child(instance)
	if instance.has_method("setup"):
		instance.setup(self, cfg)
	return instance

func load_config() -> void:
	var err = cfg.load(CONFIG_PATH)
	if err != OK:
		print("[mpe] no config yet, writing defaults to %s" % CONFIG_PATH)

func save_config() -> void:
	for m in mods:
		if m.has_method("default_config"):
			var defaults = m.default_config()
			for section in defaults:
				for key in defaults[section]:
					if !cfg.has_section_key(section, key):
						cfg.set_value(section, key, defaults[section][key])
	cfg.save(CONFIG_PATH)

func _process(_delta : float) -> void:
	in_match = resolve()
	for m in mods:
		if is_instance_valid(m) and m.has_method("tick"):
			m.tick()

# --- game wiring -----------------------------------------------------------

func resolve() -> bool:
	if is_instance_valid(intermediary) and is_instance_valid(game_state):
		local_properties = find_local_properties()
		return true
	intermediary = get_node_or_null("/root/mp_main/standalone managers/interactions/interaction intermediary")
	if intermediary == null:
		local_properties = null
		return false
	game_state = intermediary.get("game_state")
	instance_handler = intermediary.get("instance_handler")
	if game_state == null or instance_handler == null:
		intermediary = null
		return false
	local_properties = find_local_properties()
	return true

func find_local_properties():
	var steam_id = get_steam_id()
	var instances = instance_handler.get("instance_property_array")
	if instances == null:
		return null
	for p in instances:
		if p != null and p.get("user_id") == steam_id:
			return p
	return null

func get_steam_id() -> int:
	var global_steam = get_node_or_null("/root/GlobalSteam")
	if global_steam == null:
		return 0
	var value = global_steam.get("STEAM_ID")
	return 0 if value == null else int(value)

func get_host_id() -> int:
	var global_steam = get_node_or_null("/root/GlobalSteam")
	if global_steam == null:
		return 0
	var value = global_steam.get("HOST_ID")
	return 0 if value == null else int(value)

func is_host() -> bool:
	return get_steam_id() == get_host_id()

func packets():
	if intermediary == null:
		return null
	return intermediary.get("packets")

func round_manager():
	if intermediary == null:
		return null
	return intermediary.get("roundManager")

func seats() -> Array:
	if instance_handler == null:
		return []
	var value = instance_handler.get("instance_property_array")
	return [] if value == null else value

# The seat a socket number belongs to, or null.
func properties_of_socket(socket : int):
	for p in seats():
		if p != null and is_instance_valid(p) and int(p.get("socket_number")) == socket:
			return p
	return null

func properties_of_id(user_id : int):
	for p in seats():
		if p != null and is_instance_valid(p) and int(p.get("user_id")) == user_id:
			return p
	return null

# --- lobby helpers (they exist in both scenes) -----------------------------

func current_scene():
	return get_tree().current_scene

# The lobby's UI controller. It is the only node in either scene that can
# repaint the player rows, so finding it is also how the mods know whether the
# lobby scene is up.
func lobby_ui():
	var scene = current_scene()
	if scene == null:
		return null
	return find_node_with_method(scene, "UpdatePlayerList")

# The host's "waiting for players" gate in mp_main.
func member_checker():
	var scene = current_scene()
	if scene == null:
		return null
	return find_node_with_method(scene, "MemberJoinedList")

func steam_node():
	return get_node_or_null("/root/GlobalSteam")

func lobby_members():
	var steam = steam_node()
	if steam == null:
		return null
	return steam.get("LOBBY_MEMBERS")

func versions_checked():
	var globals = get_node_or_null("/root/GlobalVariables")
	if globals == null:
		return null
	return globals.get("steam_id_version_checked_array")

# --- requests -------------------------------------------------------------

# The game's own verifier. A request that would be illegal for a human is
# refused here, before it ever reaches PipeData - which indexes values()[0] on
# what it is given, so an unverified empty dictionary would be an error rather
# than a quiet refusal.
func verifier():
	var p = packets()
	if p == null:
		return null
	return p.get("verifier")

func verify(packet : Dictionary) -> Dictionary:
	var v = verifier()
	if v == null:
		return {}
	var result = v.VerifyPacket(packet)
	if result == null or !(result is Dictionary):
		return {}
	return result

# Sends a client-shaped request through the game's own verification funnel.
# On the host this runs VerifyPacket + PipeData locally, exactly as if the
# request had arrived over Steam, so every remote peer still gets the host's
# resulting broadcast.
func send_request(packet : Dictionary) -> bool:
	var p = packets()
	if p == null:
		return false
	if verify(packet).is_empty():
		return false
	p.send_p2p_packet_directly_to_host(get_steam_id(), packet)
	return true

# Builds a request in the key order the verifier depends on (it reads
# packet_data.values()[3] as the id) and sends it.
func request(alias : String, packet_id : int, extra : Dictionary) -> bool:
	var packet = {
		"packet category": "MP_PacketVerification",
		"packet alias": alias,
		"sent_from": "client",
		"packet_id": packet_id,
	}
	for key in extra:
		packet[key] = extra[key]
	if !send_request(packet):
		flog("[mpe] refused: %s %s" % [alias, str(extra)])
		return false
	return true

# --- node search -----------------------------------------------------------

func find_node_with_method(node : Node, method : String):
	if node.has_method(method):
		return node
	for child in node.get_children():
		var found = find_node_with_method(child, method)
		if found != null:
			return found
	return null

# A mod by its file name, for the ones that talk to each other.
func find_mod(file_name : String):
	for m in mods:
		if !is_instance_valid(m):
			continue
		var script = m.get_script()
		if script != null and String(script.resource_path).ends_with(file_name):
			return m
	return null
