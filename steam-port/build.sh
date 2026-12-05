#!/usr/bin/env bash
# Patch the Steam build once and leave it moddable from disk.
#
#   ./build.sh                          use ../Buckshot Roulette_windows
#   GAME=/path/to/game ./build.sh
#   SKIP_VERIFY=1 ./build.sh
#
# Output: build/BuckshotRoulette-modded.exe
#
# The only thing baked in is overlay/scripts/Steam.gd, the autoload whose
# _ready() looks for a mods folder next to the executable and loads what it
# finds. Everything in mods/ is read at launch, so changing a mod needs no
# rebuild - just relaunch (run-modded.bat restages them every time).
set -euo pipefail
cd "$(dirname "$0")"

PYTHON="${PYTHON:-python}"
GAME="${GAME:-../Buckshot Roulette_windows}"
# After install-steam.bat the game's own exe IS the patched build, so patch from
# the untouched original kept beside it instead of patching a patched pack.
VANILLA="$GAME/Buckshot Roulette (vanilla).exe"
EXE="$GAME/Buckshot Roulette.exe"
if [ -f "$VANILLA" ]; then
    EXE="$VANILLA"
fi
OUT="build/BuckshotRoulette-modded.exe"

if [ ! -f "$EXE" ]; then
    echo "no game at: $EXE" >&2
    echo "Point GAME at the folder holding 'Buckshot Roulette.exe'." >&2
    exit 1
fi

if [ ! -f overlay/scripts/Steam.gd ]; then
    echo "missing overlay/scripts/Steam.gd" >&2
    exit 1
fi

mkdir -p build
echo "patching $(basename "$EXE") ..."
"$PYTHON" tools/pck.py build "$EXE" "$OUT" --overlay overlay

if [ "${SKIP_VERIFY:-0}" != "1" ]; then
    echo "verifying every entry against the original ..."
    "$PYTHON" tools/pck.py verify "$EXE" "$OUT" --overlay overlay
fi

echo
echo "built -> $OUT"
echo "mods are loaded at launch from:"
echo "  <game>/mods/*.gd"
echo "  <game>/../steam-port/mods/*.gd"
echo "Install it into Steam's Play button with ./install-steam.bat"
echo "(run-modded.bat does the same install and starts the game)."
