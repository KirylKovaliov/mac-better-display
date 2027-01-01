#!/usr/bin/env bash
# Install the Release build to /Applications (docs/phases/08-polish-and-release.md,
# task 8.1). `SMAppService.mainApp` registers the app by its current path, so
# launch-at-login only works from the installed copy; General shows a hint when the
# app runs from anywhere else.
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/build.sh Release

SRC="build/DerivedData/Build/Products/Release/MacBetterDisplay.app"
DEST="/Applications/MacBetterDisplay.app"

osascript -e 'quit app id "dev.local.MacBetterDisplay"' 2>/dev/null || true
sleep 1
rm -rf "$DEST"
cp -R "$SRC" "$DEST"
open "$DEST"
echo "Installed $DEST"
