#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"

CONFIG="${1:-Debug}"
if [[ "$CONFIG" != "Debug" && "$CONFIG" != "Release" ]]; then
  echo "usage: $0 [Debug|Release]" >&2
  exit 2
fi

# Interface: stdout carries only the built .app path (run.sh captures it),
# all build output goes to stderr.
"$REPO_ROOT/scripts/generate.sh" 1>&2

xcodebuild \
  -project "$REPO_ROOT/MacBetterDisplay.xcodeproj" \
  -scheme MacBetterDisplay \
  -configuration "$CONFIG" \
  -destination "platform=macOS,arch=arm64" \
  -derivedDataPath "$REPO_ROOT/build/DerivedData" \
  build 1>&2

APP="$REPO_ROOT/build/DerivedData/Build/Products/$CONFIG/MacBetterDisplay.app"
if [[ ! -d "$APP" ]]; then
  echo "build produced no app at $APP" >&2
  exit 1
fi
echo "$APP"
