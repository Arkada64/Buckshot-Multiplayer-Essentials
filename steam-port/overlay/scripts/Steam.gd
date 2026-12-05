extends Node

# ============================================================================
# Steam (Godot 4.1) port of the Microsoft Store plugins.
#
# This is the decompiled original autoload with one addition: BootMods() at the
# end of _ready(). It mirrors res:// mods out of a folder on disk and loads the
# manager from there, so this file is the *only* piece of the game that is
# patched. Everything else lives in <game>/mods/*.gd and is edited without
# repacking anything.
# ============================================================================

var appid : int = 2835570

const PACKET_READ_LIMIT: int = 32

var DATA
var LOBBY_ID = 0
var LOBBY_MEMBERS = []
var USER_ID_LIST_TO_IGNORE : Array[int]
var LOBBY_INVITE_ARG = false
var STEAM_ID = 0
var STEAM_NAME = ""
var ONLINE = false
var HOST_ID = 0

var is_lobby_friends_only = true
var lobby_player_limit = 4

func _ready():
	process_priority = 1000
	set_process_internal(true)
	InitializeSteam()
	
	ONLINE = Steam.loggedOn()
	STEAM_ID = Steam.getSteamID()
	STEAM_NAME = Steam.getPersonaName()
	if GlobalVariables.mp_debugging: STEAM_ID = 1234
	print("online ... ", ONLINE, " ... steam id ... ", STEAM_ID, " ... steam name ... ", STEAM_NAME)
	BootMods()

func _process(_delta: float) -> void:
	#OS.delay_msec(17)
	Steam.run_callbacks()

func InitializeSteam():
	if GlobalVariables.using_steam:
		OS.set_environment("SteamAppId", str(appid))
		OS.set_environment("SteamGameId", str(appid))
	
		var INIT: Dictionary = Steam.steamInit(false)
		print("steam init: ", str(INIT))
	else: print("steam not initialized - not running steam version")

# ---------------------------------------------------------------------------
# Mod bootstrap.
#
# Mods are plain .gd files in a folder next to the game:
#     <game>/mods/*.gd          (installed)
#     <game>/../steam-port/mods (this repo, for development)
#
# They are copied into user:// and loaded from there, because that is a
# resource path the engine will always accept at runtime in an export.
# ---------------------------------------------------------------------------
# A windowed export throws its stdout away, so mods also keep a log file at
# user://mpe.log (next to the game's save data).
func log_mod(text : String) -> void:
	print(text)
	var file = FileAccess.open("user://mpe.log", FileAccess.READ_WRITE)
	if file == null:
		file = FileAccess.open("user://mpe.log", FileAccess.WRITE)
	if file == null:
		return
	file.seek_end()
	file.store_line("%s  %s" % [Time.get_time_string_from_system(), text])
	file.close()

func BootMods():
	var base = OS.get_executable_path().get_base_dir()
	var folders = [base + "/mods", base + "/../steam-port/mods"]
	var sources = []
	for folder in folders:
		var dir = DirAccess.open(folder)
		if dir == null:
			continue
		dir.list_dir_begin()
		var entry = dir.get_next()
		while entry != "":
			if !dir.current_is_dir() && entry.ends_with(".gd") && !entry.begins_with("."):
				sources.append([folder + "/" + entry, entry])
			entry = dir.get_next()
		dir.list_dir_end()

	if sources.is_empty():
		log_mod("[mpe] no mods folder next to the game - running vanilla")
		return

	DirAccess.make_dir_recursive_absolute("user://mpe_mods")
	# Clear the staging folder first: a mod the player chose not to install must
	# not survive from an earlier setup, or "bots only" would still load the
	# randomizer.
	var stale = []
	var staged = DirAccess.open("user://mpe_mods")
	if staged != null:
		staged.list_dir_begin()
		var old = staged.get_next()
		while old != "":
			if !staged.current_is_dir() && old.ends_with(".gd"):
				stale.append(old)
			old = staged.get_next()
		staged.list_dir_end()
	for old in stale:
		DirAccess.remove_absolute("user://mpe_mods/" + old)
	for source in sources:
		var destination = "user://mpe_mods/" + source[1]
		DirAccess.remove_absolute(destination)
		var err = DirAccess.copy_absolute(source[0], destination)
		if err != OK:
			push_warning("[mpe] could not stage " + source[0])

	print("[mpe] %d mod file(s) staged from %s" % [sources.size(), sources[0][0].get_base_dir()])

	var manager_path = "user://mpe_mods/mp_essentials.gd"
	if !ResourceLoader.exists(manager_path):
		push_warning("[mpe] mp_essentials.gd is missing from the mods folder")
		return
	var manager_script = load(manager_path)
	if manager_script == null:
		log_mod("[mpe] mp_essentials.gd failed to load")
		return
	var manager = manager_script.new()
	manager.name = "MPEssentials"
	get_tree().root.add_child.call_deferred(manager)
