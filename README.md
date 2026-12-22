# MacBetterDisplay

A macOS menu bar utility: display modes, arrangement, profiles with auto-applying,
turning off the built-in display, DDC/CI brightness and volume, global hotkeys.
A hobby project aiming to replace the part of BetterDisplay you actually need.

**Project under development.** Development order and architecture — see [`docs/PLAN.md`](docs/PLAN.md).

## Requirements

- Apple Silicon, macOS 15+
- Xcode (current development version — 27.3)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

## Build and run

```bash
scripts/generate.sh            # generate MacBetterDisplay.xcodeproj
scripts/build.sh [Debug|Release]
scripts/run.sh                 # build Debug and launch
scripts/test.sh                # tests for Packages/DisplayCore
```

Signing defaults to ad-hoc. For Personal Team signing (required for stable
Accessibility permissions), copy `Config/Local.xcconfig.example` to
`Config/Local.xcconfig` and fill in your Team ID.
