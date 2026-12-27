# MacBetterDisplay

A macOS menu bar utility (Swift 6, SwiftUI, Apple Silicon, macOS 15+): display modes,
arrangement, profiles with auto-applying, turning off the built-in display, DDC/CI
brightness and volume, global hotkeys.

**Start with [`docs/PLAN.md`](docs/PLAN.md).** It holds the decisions, architecture and
phase order; phase details live in `docs/phases/`, reference guides in `docs/reference/`
(hardware, private APIs, DDC, data model, internal protocols in `core-api.md`). If a
phase document and a reference guide disagree, `data-model.md`/`core-api.md` is the
source of truth for types and `PLAN.md` for decisions; fix the discrepancy in the same PR.

## Current state

Phase 7 is complete (branch `phase-7-settings-window`, merged): the settings window
(General / Displays / Arrangement / Profiles / Rules / About — hotkey parts cut by the
user's scope decision), `ArrangementEditor` snapping/push-out math, display aliases,
login-item toggle, profile and rule editors. Phase 5 (profiles, applier, triggers, menu
section) is merged. 253 tests. The user accepted both phases on 2026-12-27 (manual apply
with the Keep panel, auto-apply on replug, brightness restored by apply, lid rule via the
Rules tab, dragging arrangement matching System Settings, window/Dock behavior, settings
survive restart); the optional "battery → 50 %" rule check was not run. `CGDisplaySetDisplayMain`
does not exist on macOS 27 (private-apis.md) — main-display promotion is skipped. The wake
path has a «something must be lit» net after the dark-wake report of 2026-12-27
(PowerWatchdog). Signing is still ad-hoc: `Config/Local.xcconfig` with a Team ID has not
been created. Phases 6 (hotkeys) and 9 (input switching) are skipped by the user's
decision (2026-12-27). Next step: [phase 8](docs/phases/08-polish-and-release.md) —
polish, onboarding, diagnostics, release.

Update this section at the end of each phase: which phase is done, what comes next.

## Commands

```bash
scripts/generate.sh            # xcodegen → MacBetterDisplay.xcodeproj
scripts/build.sh [Release]     # build the app
scripts/run.sh                 # build Debug and launch
scripts/test.sh                # DisplayCore tests
swift run --package-path Packages/DisplayCore mbd-probe help
```

`xcode-select` on this machine points at the Command Line Tools. The scripts set
`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` themselves; do the same for
one-off commands. Do not run `sudo xcode-select -s …`: that is the user's decision.

## Rules

### Display safety

- No operation may leave zero displays turned on. Check before the system call
  (`PowerGuard`); the `PowerWatchdog` must be the first subscriber of `SnapshotHub`.
- Turning a display off — only via `CGConfigureOption.forSession`. A manual mode
  change — `.forSession` first, `.permanently` only after confirmation.
- Experiments that may black out the screen (`mbd-probe power off`, changing modes on
  real hardware) may only be run after warning the user and only with an automatic
  revert (`--revert-after`).
- The agent cannot see the monitors. Acceptance criteria items marked **[user]** are
  confirmed by a human; do not mark them done yourself.

### Private APIs

- Only `dlopen`/`dlsym` through the injectable `SymbolResolver` (`PrivateSymbols.swift`).
  No `@_silgen_name`, no declarations in bridging headers, no linking against private
  frameworks, no global `static let` holding loaded functions.
- A missing symbol disables the feature, it does not crash the app.
- New findings about API behavior go to `docs/reference/private-apis.md` or `hardware.md`.

### Code

- Logic lives in `Packages/DisplayCore` (no SwiftUI and no AppKit), UI in `App/`.
  DisplayCore does not build user-facing strings: it returns data, the app assembles
  the text.
- The `UserDefaults` wrapper is `AppSettings`, not `Settings` (conflicts with the
  SwiftUI scene).
- The model is value types, `Sendable`. Do not store `CGDisplayMode` or other
  CF-objects in the model.
- Strict Swift 6 concurrency with no warnings. Blocking DDC I/O only on the
  `DDCChannel` actor's own executor, never on `MainActor` or in the cooperative pool.
- Pure components (`ModeCatalog`, `ArrangementMath`, `DisplayMatcher`, `ProfilePlanner`,
  `DDCPacket`, `EDIDUUID`, `TriggerEngine`, `ProfileStore`, `MediaKeyDecoder`) are
  covered by Swift Testing tests. System dependencies sit behind protocols, with
  fakes in tests.
- Logging via `Log.<category>` (`os.Logger`). Serial numbers — `privacy: .private`.
- Identifiers and comments in code — in English (public repository).
  Documentation in `docs/` — in English. UI strings — via the String Catalog
  (`Localizable.xcstrings`): English as the development language, Russian translation.

### Repository

- Public, MIT license. Code from MonitorControl or m1ddc (MIT) — only with an entry in
  `THIRD_PARTY_NOTICES.md`.
- Do not commit monitor serial numbers or Team IDs. `Config/Local.xcconfig` is in `.gitignore`.
- One phase — one `phase-N-<slug>` branch. Commit and push only when the user asks.
- Installing anything (`brew install xcodegen`, etc.) — only after the user agrees.
- If a decision from the table in `docs/PLAN.md` changes, update the table in the same PR.
