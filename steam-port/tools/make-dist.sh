#!/usr/bin/env bash
# Builds the Nexus download: one zip, no executables, plain scripts + mod text.
#
#   ./tools/make-dist.sh
#
# Output: dist/Buckshot-Multiplayer-Essentials-Steam-<version>.zip
# Contents: Install.bat, Uninstall.bat, README.txt, mods/*.gd,
#           overlay/scripts/Steam.gd, tools/install.ps1
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="$(cat VERSION 2>/dev/null || echo 0.0.0)"
NAME="Buckshot-Multiplayer-Essentials-Steam-$VERSION"

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

ROOT="$STAGE/$NAME"
mkdir -p "$ROOT/mods" "$ROOT/overlay/scripts" "$ROOT/tools"

cp Install.bat Uninstall.bat "$ROOT/"
cp tools/dist-readme.txt "$ROOT/README.txt"
cp mods/*.gd "$ROOT/mods/"
cp overlay/scripts/Steam.gd "$ROOT/overlay/scripts/"
cp tools/install.ps1 "$ROOT/tools/"

mkdir -p dist
ZIP="$PWD/dist/$NAME.zip"
rm -f "$ZIP"

# Compress-Archive ships with Windows PowerShell 5.1, so this needs nothing else.
powershell.exe -NoProfile -Command \
    "Compress-Archive -Path '$(cygpath -w "$ROOT")' -DestinationPath '$(cygpath -w "$ZIP")' -Force"

echo "built dist/$NAME.zip ($(stat -c%s "$ZIP" | numfmt --to=iec 2>/dev/null || stat -c%s "$ZIP") bytes)"
echo "sha256 $(sha256sum "$ZIP" | cut -d' ' -f1)"
echo "contents:"
unzip -Z1 "$ZIP" 2>/dev/null | sed 's/^/  /' || powershell.exe -NoProfile -Command \
    "Add-Type -AssemblyName System.IO.Compression.FileSystem; [IO.Compression.ZipFile]::OpenRead('$(cygpath -w "$ZIP")').Entries | ForEach-Object { '  ' + \$_.FullName }"
