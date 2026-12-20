#!/usr/bin/env bash
set -euo pipefail
# xcode-select may point at Command Line Tools; pick full Xcode via DEVELOPER_DIR, no sudo.
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export REPO_ROOT
