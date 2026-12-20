#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"

CONFIG="${1:-Debug}"
if [[ "$CONFIG" != "Debug" && "$CONFIG" != "Release" ]]; then
  echo "usage: $0 [Debug|Release]" >&2
  exit 2
fi

"$REPO_ROOT/scripts/generate.sh"

xcodebuild \
  -project "$REPO_ROOT/MacBetterDisplay.xcodeproj" \
  -scheme MacBetterDisplay \
  -configuration "$CONFIG" \
  -derivedDataPath "$REPO_ROOT/build/DerivedData" \
  build

APP="$REPO_ROOT/build/DerivedData/Build/Products/$CONFIG/MacBetterDisplay.app"
if [[ ! -d "$APP" ]]; then
  echo "build produced no app at $APP" >&2
  exit 1
fi
echo "$APP"
