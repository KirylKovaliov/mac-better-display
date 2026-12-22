# Phase 2. Resolution and refresh rate

**Goal:** choosing a display mode from the menu with confirmation and automatic revert.

**Prerequisites:** phase 1. Mode fixtures: `mbd-probe modes <id> --json` for each of the
three displays → `Tests/DisplayCoreTests/Fixtures/modes/{builtin,lg-usbc,lg-hdmi}.json`.

## Tasks

### 2.1 Mode catalog (`Modes/ModeCatalog.swift`, pure code)

Input — `[DisplayMode]`, output — a structure for the UI:

- remove `!isUsableForDesktop`;
- remove duplicates by `(width, height, pixelWidth, pixelHeight, refreshRate rounded to 0.01)`;
- group by "looks like" (`width × height`); inside a group — HiDPI and normal variants,
  inside a variant — a list of refresh rates in descending order;
- mark the native (`isNative`) and recommended (`isDefault`) modes;
- group sorting: by width, descending;
- a "HiDPI only" flag (by default, for Retina displays and 4K show HiDPI and the native
  resolution, the rest under "Show all modes").

Public API:

```swift
public struct ModeCatalog: Sendable {
    public init(modes: [DisplayMode], current: DisplayMode?)
    public var groups: [ResolutionGroup]          // for the menu
    public func refreshRates(for resolution: ResolutionKey) -> [Double]
    public func bestMatch(for spec: ModeSpec) -> DisplayMode?   // for profiles (phase 5)
}
```

### 2.2 Applying (`Modes/ModeController.swift`)

```swift
@MainActor
public final class ModeController {
    public init(system: DisplaySystem)
    public func apply(_ mode: DisplayMode, to display: CGDirectDisplayID,
                      option: CGConfigureOption) throws        // no default value
}
```

- Manual change from the menu: `.forSession` first; after "Keep" the same mode is applied
  again with `.permanently` (this is `PendingChange`'s `commit`). If the app crashes while
  waiting, the system will not remember the unsuitable mode.
- Profiles (phase 5) apply with `.permanently` right away, except manual application with
  confirmation — the same scheme there.

- Find the `CGDisplayMode` again: `CGDisplayCopyAllDisplayModes(id, options)` with the same
  options as when reading, matching by `ioModeID` first, then by dimensions and refresh rate.
- `CGBeginDisplayConfiguration` → `CGConfigureDisplayWithDisplayMode(config, id, mode, nil)` →
  `CGCompleteDisplayConfiguration(config, option)`; on error — `CGCancelDisplayConfiguration`.
- Errors are typed (`ModeError.modeNotFound`, `.configurationFailed(CGError)`).

### 2.3 Confirmation with revert (`App/Sources/HUD/ConfirmChangePanel.swift`)

- After a mode change from the menu, show a panel on the **changed** display: "Keep this
  mode? Reverting in 15 s", buttons "Keep" (Return) and "Revert" (Esc).
- `NSPanel`, `.nonactivatingPanel`, level `.modalPanel`, centered on the screen, on all
  Spaces (`collectionBehavior: [.canJoinAllSpaces, .fullScreenAuxiliary]`).
- Timer expired or "Revert" → apply the previous mode. The timer and state logic lives in
  DisplayCore (`PendingChange`, `core-api.md`), the panel only displays.
- `PendingChange` and the panel are made **shared**: the text and the `commit`/`revert`
  actions are passed in from outside. Phase 3 uses them for turning the screen off, phase 5 —
  for manual profile application, phase 7 — for the arrangement from settings.
- If the display disconnects while waiting — cancel the wait without a revert.
- Profile auto-apply and rules (phase 5) do not require confirmation.

### 2.5 Basic geometry (`Arrangement/ArrangementMath.swift`, pure code)

`normalize` (shift coordinates so that the main display is at (0, 0)) and `makeMain` (make
another display the main one, recomputing all coordinates). Needed by phase 3 (switching the
main display before turning one off) and by phase 5. `layout`, `snap`, `resolveOverlaps` are
added in phases 5 and 7. Signatures are in `core-api.md`.

### 2.4 Menu

Inside the display's section:

- "Resolution": a list of groups from `ModeCatalog` (HiDPI by default), the current one
  checked, a "native" badge; a "Show all modes" item expands the full list.
- "Refresh Rate": the refresh rates for the current resolution, if there is more than one.
- For a built-in display with ProMotion, show the refresh rate the way the system does
  ("ProMotion", 120, 60, 50, 48, 47.95) — the actual values from the modes.

## Tests

- `ModeCatalogTests` on the three fixtures: number of groups, no duplicates, the current mode
  is found, the native one is marked, HiDPI 1920 × 1080 is present on 4K.
- `bestMatch`: exact match, refresh rate 59.94 vs 60, a missing mode → `nil`.
- `PendingChangeTests`: confirmation, rejection, timer expiry, display disconnecting; a new
  change while a wait is active confirms the previous one.
- `ModeControllerTests` with `FakeDisplaySystem`: a manual change goes with `.forSession`,
  `commit` — with `.permanently`.
- `ArrangementMathTests`: `normalize`, `makeMain` for horizontal and vertical arrangements.

## Acceptance criteria

- [x] The mode list in the menu matches the system settings as a set
      (System Settings → Displays → "Show All Resolutions") — confirmed by the
      user 2026-12-22.
- [x] **[user]** Changing the LG resolution to 2560 × 1440 HiDPI and back works,
      the panel appears on the right monitor — confirmed 2026-12-22.
- [x] **[user]** Without confirmation the mode reverts after 15 s —
      confirmed 2026-12-22.
- [x] After "Keep" the mode survives monitor reconnection (`.permanently`);
      without confirmation it does not — confirmed by the user 2026-12-22 (replugging
      the cable after "Keep": the mode stayed).

## Pitfalls

- A mode obtained without `kCGDisplayShowDuplicateLowResolutionModes` will not be found in
  the list with this option, and vice versa: the options are the same everywhere.
- After a mode change, `bounds` change and neighboring displays may shift: macOS
  rearranges the arrangement itself. Do not try to fix it at this phase (that is phase 5).
- `refreshRate == 0` happens on built-in panels: show "—" and do not group by it.
