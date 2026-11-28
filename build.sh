#!/usr/bin/env bash
# Builds the plugins from this folder and installs them into the game.
#
#   ./build.sh                 build all three, copy into plugins/ and the game
#   ./build.sh BotSeats        build one (BotSeats, RoundRandomizer, AdrenalineFix)
#   ./build.sh BotSeats --no-install    build only, do not touch the game folder
#
# Environment:
#   DOTNET     dotnet executable to use (default: `dotnet` on PATH, then tools/dotnet/dotnet)
#   GAME_DIR   game root, the folder holding Content/BuckshotRoulette_Data/Managed
#              (default: the parent of this repo, which is right when the repo is
#              cloned into the game folder)
set -euo pipefail
cd "$(dirname "$0")"

ALL_MODS=(BotSeats RoundRandomizer AdrenalineFix)
MODS=()
INSTALL=1

for arg in "$@"; do
    case "$arg" in
        --no-install) INSTALL=0 ;;
        -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
        *) MODS+=("$arg") ;;
    esac
done

if [ ${#MODS[@]} -eq 0 ]; then
    MODS=("${ALL_MODS[@]}")
fi

for mod in "${MODS[@]}"; do
    if [ ! -d "$mod" ]; then
        echo "unknown plugin: $mod (expected one of: ${ALL_MODS[*]})" >&2
        exit 1
    fi
done

DOTNET="${DOTNET:-}"
if [ -z "$DOTNET" ]; then
    if command -v dotnet >/dev/null 2>&1 && dotnet --list-sdks 2>/dev/null | grep -q .; then
        DOTNET=dotnet
    else
        DOTNET="$PWD/tools/dotnet/dotnet"
    fi
fi
if [ ! -x "$DOTNET" ] && ! command -v "$DOTNET" >/dev/null 2>&1; then
    echo "dotnet not found. Install the .NET SDK, or point DOTNET at one." >&2
    exit 1
fi

GAME_DIR="${GAME_DIR:-$(cd .. && pwd)}"
if [ ! -d "$GAME_DIR/Content/BuckshotRoulette_Data/Managed" ]; then
    echo "no game at: $GAME_DIR" >&2
    echo "Point GAME_DIR at the folder that holds Content/BuckshotRoulette_Data/Managed." >&2
    exit 1
fi

mkdir -p plugins

for mod in "${MODS[@]}"; do
    echo "=== $mod ==="
    DOTNET_ROLL_FORWARD=LatestMajor "$DOTNET" build "$mod/$mod.csproj" \
        -c Release -o "$mod/out" -p:GameDir="$GAME_DIR" -v m
    cp "$mod/out/$mod.dll" "plugins/$mod.dll"
    echo "built -> plugins/$mod.dll"

    if [ "$INSTALL" -eq 1 ] && [ -d "$GAME_DIR/Content/BepInEx/plugins" ]; then
        cp "$mod/out/$mod.dll" "$GAME_DIR/Content/BepInEx/plugins/$mod.dll"
        echo "installed -> $GAME_DIR/Content/BepInEx/plugins/$mod.dll"
    fi
done
