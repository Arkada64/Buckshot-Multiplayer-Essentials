#!/usr/bin/env bash
# Boot test: starts the patched exe from the game folder for 30 s, then reports
# what the mods logged. A windowed export throws stdout away, so user://mpe.log
# is the real source; stdout is only kept in case the pack fails to open.
# Cleans up after itself and never touches the Steam install.
set -u
cd "$(dirname "$0")/.." || exit 1
ROOT="$PWD"
GAME="${GAME:-../Buckshot Roulette_windows}"
GAME="$(cd "$GAME" 2>/dev/null && pwd)" || { echo "no game folder at: ${GAME:-?}" >&2; exit 1; }
SRC="$ROOT/build/BuckshotRoulette-modded.exe"
MOD_LOG="${APPDATA:-/c/Users/$USER/AppData/Roaming}/Godot/app_userdata/Buckshot Roulette/mpe.log"
STDOUT_LOG="${TMPDIR:-/tmp}/mpe_stdout.log"

if [ ! -f "$SRC" ]; then
    echo "no patched exe at $SRC - run ./build.sh first" >&2
    exit 1
fi
cp "$SRC" "$GAME/_mpe_test.exe" || exit 1
rm -f "$MOD_LOG" "$STDOUT_LOG"

cd "$GAME" || exit 1
timeout -k 10 30 ./_mpe_test.exe > "$STDOUT_LOG" 2>&1
echo "launcher exit: $?"

echo "=== [mpe] / [bots] / [brain] / [rr] lines ==="
grep -ahE "\[(mpe|bots|brain|rr)\]" "$MOD_LOG" "$STDOUT_LOG" 2>/dev/null | head -40

echo "=== errors / project.binary ==="
grep -aiE "project\.binary|corrupted|SCRIPT ERROR|Parse Error" "$MOD_LOG" "$STDOUT_LOG" 2>/dev/null | head -20

echo "=== mpe.log ==="
cat "$MOD_LOG" 2>/dev/null

rm -f "$GAME/_mpe_test.exe" "$STDOUT_LOG"
echo "=== test exe removed: $(ls "$GAME/_mpe_test.exe" 2>/dev/null || echo yes) ==="
