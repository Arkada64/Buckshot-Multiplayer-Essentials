#!/usr/bin/env bash
# Runs the mod checks: every mod must compile, then the BotMind and BotBrain
# unit tests. Uses a throwaway Godot 4.1 project; nothing in the game is touched.
#
#   ./tools/run-tests.sh
#   GODOT=/path/to/Godot_v4.1.1-stable_win64_console.exe ./tools/run-tests.sh
set -uo pipefail
cd "$(dirname "$0")/.."

GODOT="${GODOT:-godot}"
if ! command -v "$GODOT" >/dev/null 2>&1 && [ ! -x "$GODOT" ]; then
    echo "Godot not found. Set GODOT to a Godot 4.1 binary." >&2
    exit 1
fi

PROJECT="$(mktemp -d)"
trap 'rm -rf "$PROJECT"' EXIT

# Godot is a native binary: on Windows it cannot open an MSYS path like /tmp/x.
PROJECT_PATH="$PROJECT"
if command -v cygpath >/dev/null 2>&1; then
    PROJECT_PATH="$(cygpath -w "$PROJECT")"
fi

mkdir -p "$PROJECT/mods"
cp mods/*.gd "$PROJECT/mods/"
cp tools/load-check.gd "$PROJECT/load_check.gd"
cp tools/mind-test.gd "$PROJECT/mind_test.gd"
cp tools/brain-test.gd "$PROJECT/brain_test.gd"
cp tools/lobby-test.gd "$PROJECT/lobby_test.gd"
cat > "$PROJECT/project.godot" <<'EOF'
config_version=5

[application]

config/name="mpe unit tests"
config/features=PackedStringArray("4.1")
EOF

status=0
for suite in load_check mind_test brain_test lobby_test; do
    echo "=== $suite ==="
    "$GODOT" --headless --path "$PROJECT_PATH" --script "res://$suite.gd"
    suite_status=$?
    echo "$suite exit: $suite_status"
    if [ "$suite_status" -ne 0 ]; then status=1; fi
done

exit "$status"
