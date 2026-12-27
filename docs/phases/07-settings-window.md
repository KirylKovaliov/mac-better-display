# Phase 7. Settings window

**Goal:** a full settings window: visual drag-and-drop arrangement, editors for profiles,
rules, and hotkeys, display settings.

**Prerequisites:** stages 5 and 6.

> **Scope adjustment (2026-12-27, user's decision).** Phase 6 (hotkeys) is skipped,
> so this phase is done without hotkeys: task 7.7 is dropped; the "General" tab has
> no hotkey target and no media-key interception; the Profiles tab has no shortcut
> recorder; the "Audio" block of 7.3 (which leaned on phase 6's
> `audioDeviceDisplayMap`) is dropped too. The dependency is only phase 5.

## Tasks

### 7.1 Window skeleton

- `Settings { SettingsView() }`, a `TabView` with the tabs below, minimum size 720 × 520.
- Opening from the menu via `SettingsLink`; activating the app without a Dock icon:
  when the window appears, `NSApp.setActivationPolicy(.regular)` + `NSApp.activate()`;
  when the last window closes — back to `.accessory`. Track via
  `NSWindow.willCloseNotification` for the settings window.

### 7.2 "General" tab

Launch at login (stage 8 implements the service; here it is just the toggle), brightness step, brightness sync with the built-in display,
"Keep built-in display off after sleep", confirmation time,
auto-apply delay.

### 7.3 "Displays" tab

For each display (including disabled ones): name alias, brightness method (auto / DDC /
system / software), power-off method (for the built-in one), a "Test DDC" button
(reads 0x10 and shows the result), details: vendor:product, port, mode, capabilities.
The "Audio" block (`audioDeviceDisplayMap`) is dropped with phase 6.

### 7.4 "Arrangement" tab (`App/Sources/Settings/Arrangement/`)

- Canvas: display rectangles to scale (from `bounds` in points), labels, the menu
  bar on the main display.
- Dragging with snapping to the edges of other displays (threshold 12 px of the canvas), overlaps
  forbidden; the computations live in `ArrangementMath` in DisplayCore (`snap`, `resolveOverlaps`,
  `normalize`) — the canvas only draws and forwards gestures.
- Main display: drag the menu bar onto another display, or the "Make Main" button.
- Mirroring: a context menu "Mirror On…".
- "Apply" — through the same `ProfileApplier` (a temporary profile without DDC) with the confirmation
  from stage 2; "Reset" — restore the current system state.
- A "Save as Profile…" button.

### 7.5 "Profiles" tab

- List on the left (add, duplicate, delete, rename), details on the right:
  - "Auto-apply" and the match status against the current set of displays;
  - a table of the profile's displays: enabled, main, mode (a picker over `ModeCatalog` if
    the display is connected), mirror, brightness/contrast/volume with a "do not change" checkbox;
  - a mini arrangement canvas (reuse the 7.4 component in profile-editing mode);
  - "Update from Current State", "Apply Now".
- Each display field can be left as "do not change" (`nil`) — partial profiles.
- Validation on save — per `data-model.md`: no more than one main display, not simultaneously
  "off" and "mirror". "At least one enabled" is checked at apply time
  (`PowerGuard`), but the editor warns if the profile turns off all known displays.

### 7.6 "Rules" tab

A table: event, condition (display sets from connected and known ones), profile,
enabled. Adding and removing. A hint about built-in auto-apply.

### 7.7 "Hotkeys" tab

*Dropped with phase 6 (2026-12-27).*

### 7.8 "About" tab

Version, link to the repository, licenses (`THIRD_PARTY_NOTICES.md` in the bundle), a button
to export diagnostics (stage 8).

## Tests

- Extend `ArrangementMathTests`: snapping while dragging, resolving overlaps,
  normalization after changing the main display, converting canvas coordinates to CG and back.
- `ProfileValidationTests`.
- SwiftUI snapshots are not required; the logic lives in DisplayCore and is tested there.

## Acceptance criteria

- [x] **[user]** The arrangement can be changed by dragging and applied; the result
      matches System Settings → Displays (confirmed 2026-12-27).
- [x] **[user]** A profile is created, edited (mode, brightness) and
      applied from the window (confirmed 2026-12-27).
- [x] **[user]** The window opens above other apps; the Dock icon appears
      only while the window is open (confirmed 2026-12-27).
- [x] All settings survive an app restart (confirmed 2026-12-27).
