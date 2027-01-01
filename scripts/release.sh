#!/usr/bin/env bash
# Release build + ZIP with the version in its name (docs/phases/08-polish-and-release.md,
# task 8.6). No notarization: the README explains the Gatekeeper path instead.
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/build.sh Release

APP="build/DerivedData/Build/Products/Release/MacBetterDisplay.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' \
  "$APP/Contents/Info.plist")"
OUT="dist/MacBetterDisplay-$VERSION.zip"

mkdir -p dist
rm -f "$OUT"
ditto -c -k --keepParent "$APP" "$OUT"
echo "Created $OUT"
