#!/usr/bin/env bash
# Builds the Nexus Mods upload archives into dist/ (one per plugin, plus the
# loader). Needs Python 3; see pack.py for what each archive contains.
#
#   ./pack.sh
#
# Environment:
#   PYTHON     python executable to use (default: python, then python3)
#   GAME_DIR   game root holding Content/BepInEx/core (default: parent folder)
set -euo pipefail
cd "$(dirname "$0")"

PYTHON="${PYTHON:-}"
if [ -z "$PYTHON" ]; then
    if command -v python >/dev/null 2>&1; then
        PYTHON=python
    elif command -v python3 >/dev/null 2>&1; then
        PYTHON=python3
    else
        echo "python not found. Install Python 3, or run pack.py with any Python 3." >&2
        exit 1
    fi
fi

exec "$PYTHON" pack.py "$@"
