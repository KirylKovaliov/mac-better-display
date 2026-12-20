#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"

APP="$("$REPO_ROOT/scripts/build.sh" Debug)"

# Quit the previous instance by bundle id from the built Info.plist
# (not killall by name: the id depends on Local.xcconfig).
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist" 2>/dev/null || true)"
if [[ -n "$BUNDLE_ID" ]]; then
  osascript -e "quit app id \"$BUNDLE_ID\"" >/dev/null 2>&1 || true
fi

exec open "$APP"
