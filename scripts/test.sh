#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"

swift test --package-path "$REPO_ROOT/Packages/DisplayCore" "$@"

# xcodebuild test joins once the app gets its own tests
# (see docs/phases/, starting from phase 2).
