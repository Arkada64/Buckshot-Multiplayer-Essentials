extends SceneTree

# Every mod is loaded the way the game loads it, which is a stricter check than
# --check-only: a script that fails to compile still passes the parse-only pass
# but cannot be instantiated, and the game would silently run without it.
#
# Run it with tools/run-tests.sh.

const FILES := [
	"mp_essentials.gd",
	"bot_seats.gd",
	"bot_brain.gd",
	"bot_mind.gd",
	"rr_round_randomizer.gd",
]

func _init() -> void:
	var failures := 0
	for file_name in FILES:
		var path = "res://mods/" + file_name
		var script = load(path)
		if script == null:
			failures += 1
			print("FAIL: %s could not be loaded" % file_name)
			continue
		if !script.can_instantiate():
			failures += 1
			print("FAIL: %s does not compile" % file_name)
			script.reload()
			continue
		print("ok: %s" % file_name)

	print("")
	print("%d file(s) failed" % failures)
	quit(0 if failures == 0 else 1)
