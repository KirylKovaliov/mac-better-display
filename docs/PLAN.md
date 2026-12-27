# MacBetterDisplay: development plan

A macOS menu bar utility that manages multiple monitors: modes, arrangement,
profiles with auto-applying, turning off the built-in display, DDC/CI brightness and
volume, global hotkeys. A hobby project, but the goal is a tool for daily work
that replaces the part of BetterDisplay you actually need.

This document is the entry point. It assumes the work will be continued by another
agent or person without access to the discussion history. Repository rules:
[`CLAUDE.md`](../CLAUDE.md).

## How to read the plan

1. This file: goals, decisions made, architecture, phase order.
2. Reference guides in [`docs/reference/`](reference/):
   - [`hardware.md`](reference/hardware.md) — facts about the developer's machine, verified on it;
   - [`private-apis.md`](reference/private-apis.md) — private and undocumented APIs:
     signatures, loading, verified symbol presence;
   - [`ddc.md`](reference/ddc.md) — the DDC/CI protocol, packets, VCP codes, matching
     services to displays;
   - [`data-model.md`](reference/data-model.md) — display identity, state snapshot,
     profiles and rules, JSON format, settings keys;
   - [`core-api.md`](reference/core-api.md) — DisplayCore internal protocols and types
     (system seams, snapshot dispatch, confirmation, applying, power, geometry).
3. Phases in [`docs/phases/`](phases/), strictly in order. Each one contains: goal,
   prerequisites, tasks with files, acceptance criteria, tests, pitfalls.

## Decisions

| Question | Decision |
|---|---|
| Platform | Apple Silicon, developing on M5 Pro. No Intel support (we don't do DDC via IOI2C) |
| Minimum macOS | 15.0 |
| Language and UI | Swift 6 (strict concurrency), SwiftUI, `MenuBarExtra` + `Settings` window |
| UI languages | String Catalog: English (development language) and Russian. Code, comments and `docs/` in English |
| Project | XcodeGen: `project.yml` in the repository, `.xcodeproj` is generated and not committed |
| Logic | Local Swift package `Packages/DisplayCore`, covered by tests (Swift Testing) |
| Dependencies | Only [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts) (MIT) |
| Sandbox, App Store | No. Local signing: Personal Team, ad-hoc if unavailable |
| Publishing | Public GitHub repository, MIT license. Borrowed MIT code (MonitorControl, m1ddc) — with attribution in `THIRD_PARTY_NOTICES.md` |
| Turning off the built-in display | Primary path: private `CGSConfigureDisplayEnabled` (SkyLight) — **confirmed on hardware 2026-12-22** (phase 3 spikes, `hardware.md`). Fallback: mirroring onto an external display + brightness 0 |
| DDC | `IOAVService` (undocumented, exported from IOKit), `DCPAVServiceProxy` services with `Location = External` |
| Built-in display brightness | Private DisplayServices |
| Brightness without DDC (docks, DisplayLink) | Software dimming via gamma |
| Profiles | Manual (menu, hotkey) and automatic by display set; include arrangement, modes, mirroring, display on/off, brightness, contrast, volume |
| Triggers | Display set, lid open/closed, power from wall/battery, wake |
| Hotkeys | Profiles, brightness and volume (plus media key interception), built-in display on/off, emergency reset, input switching — **deferred 2026-12-27: the user skipped phase 6**; revisit if a need appears |
| Input switching | Low priority: last phase — **skipped 2026-12-27 by the user (phase 9)** |
| CLI | Not doing it. Only the `mbd-probe` debug utility for development |
| DDC over HDMI | Verified in phase 1 (2026-12-22): works — read and write on LG HDR 4K via the HDMI port → phase 4 as planned, gamma remains a fallback path only for docks/DisplayLink |

### Out of scope

Virtual displays, flexible HiDPI, XDR/HDR upscaling, PiP and streaming, EDID spoofing,
screen rotation, DisplayLink as a standalone feature (only software dimming is
supported), Intel.

## Architecture

```
mac-better-display/
├── project.yml                  Xcode project description for XcodeGen
├── Config/
│   ├── Base.xcconfig            common build settings (committed)
│   └── Local.xcconfig           DEVELOPMENT_TEAM, BUNDLE_ID_PREFIX (in .gitignore)
├── App/                         the application (thin UI layer)
│   ├── Sources/
│   │   ├── MacBetterDisplayApp.swift
│   │   ├── AppModel.swift       @MainActor @Observable: state and service wiring
│   │   ├── MenuBar/             MenuBarExtra content
│   │   ├── Settings/            settings window: tabs
│   │   ├── HUD/                 "Keep changes?" panel, brightness and volume OSD
│   │   └── Hotkeys/             KeyboardShortcuts, media key interception
│   ├── Resources/Assets.xcassets
│   └── MacBetterDisplay.entitlements
├── Packages/DisplayCore/        all the logic, no SwiftUI
│   ├── Package.swift
│   ├── Sources/
│   │   ├── DisplayCore/
│   │   │   ├── Support/         logging, dlsym loader, errors
│   │   │   ├── Inventory/       DisplayIdentity, SystemSnapshot, DisplayInventory, IORegistry
│   │   │   ├── Modes/           ModeCatalog, ModeController
│   │   │   ├── Arrangement/     ArrangementMath, ConfigurationTransaction
│   │   │   ├── Power/           PowerController: SkyLight and the fallback path
│   │   │   ├── DDC/             DDCPacket, DDCTransport, DDCChannel, service matching
│   │   │   ├── Brightness/      BrightnessRouter: DDC, DisplayServices, gamma
│   │   │   ├── Profiles/        Profile, ProfileStore, DisplayMatcher, ProfilePlanner, ProfileApplier
│   │   │   └── Triggers/        event sources, TriggerEngine
│   │   └── mbd-probe/           command line debug utility
│   └── Tests/DisplayCoreTests/  unit tests and fixtures
├── scripts/                     env.sh, generate.sh, build.sh, run.sh, test.sh
└── docs/
```

### Layers and dependencies

- `DisplayCore` knows nothing about the UI. Public model types are values
  (`struct`, `enum`), `Sendable`.
- Everything that touches the system is hidden behind protocols so the logic can be
  tested with fakes:
  - `DisplaySystem`: state snapshot and applying a configuration transaction (CoreGraphics);
  - `PowerControlling`: display on/off;
  - `DDCTransport`: raw I2C read and write;
  - `BrightnessControlling`: normalized brightness 0…1 for a display;
  - `EventSource`: lid, power, wake, configuration events.
- Pure side-effect-free components that must be covered by tests:
  `ModeCatalog`, `ArrangementMath`, `DisplayMatcher`, `ProfilePlanner`, `DDCPacket`,
  `EDIDUUID`, `TriggerEngine`, `ProfileStore` (encoding and migrations), `MediaKeyDecoder`.
- `App` holds a single `AppModel` (`@MainActor @Observable`) which creates the
  DisplayCore services, subscribes to their events and hands state to the views.

### Concurrency

- CoreGraphics configuration, IORegistry, reconfiguration callbacks: `@MainActor`.
- DDC: a separate `actor DDCChannel` per monitor with its own serial executor on a
  `DispatchSerialQueue`, because I2C calls are blocking and involve pauses. Blocking
  the Swift concurrency cooperative pool is not allowed (see `ddc.md`).
- C callbacks (`CGDisplayRegisterReconfigurationCallback`, IOKit, IOPS) capture no
  context: pass an `Unmanaged` pointer via `userInfo` and hop over to `MainActor`.

### Configuration safety (cross-cutting requirements)

1. Never leave zero displays turned on. Any operation after which no displays would
   remain on is rejected before the system call.
2. If the built-in display is off and the last external display is gone, the built-in
   one turns on immediately, regardless of profiles and rules.
3. Any manual change (menu, hotkey, settings window) that changes a mode or turns a
   display off requires confirmation within 15 seconds, otherwise it reverts.
   Auto-applying and rules do not require confirmation. Handled by
   `ApplyCoordinator` (`core-api.md`).
4. Before confirmation the mode is applied with `.forSession`; `.permanently` — only
   after "Keep". The app crashing while waiting does not persist a wrong mode.
5. Emergency reset (menu, hotkey, launching with Option held) turns on all displays we
   turned off and restores working modes.
6. Turning a display off is done with `CGConfigureOption.forSession`: logging out or
   rebooting always brings the display back.
7. On normal termination the app turns back on the displays it turned off (`reenableOnQuit`
   setting, on by default): without a running watchdog, unplugged external monitors
   would leave the user without a screen. The system's behavior in this case is
   verified in phase 1.
8. A missing private symbol disables the feature, the app does not crash.

## Phases

| № | Phase | Result | Depends on |
|---|---|---|---|
| 0 | [Skeleton](phases/00-setup.md) | An empty menu bar app builds, package tests run | — |
| 1 | [Inventory and reconnaissance](phases/01-inventory-and-spikes.md) | Display list in the menu; basic DDC, SkyLight, DisplayServices wrappers; `mbd-probe` verified them on real hardware | 0 |
| 2 | [Modes](phases/02-modes.md) | Resolution and refresh rate switching; the shared `PendingChange` confirmation mechanism; basic `ArrangementMath` | 1 |
| 3 | [Built-in display](phases/03-builtin-power.md) | Built-in display on/off with guards and emergency reset | 1, 2 |
| 4 | [DDC and brightness](phases/04-ddc-and-brightness.md) | Brightness, contrast and volume sliders for all displays | 1 |
| 5 | [Profiles and triggers](phases/05-profiles-and-triggers.md) | Saving, manual and automatic profile applying, event-driven rules | 2, 3, 4 |
| 6 | [Hotkeys](phases/06-hotkeys.md) | ~~Global hotkeys, media keys for external monitors, OSD~~ — **skipped (2026-12-27, user's decision)** | 4, 5 |
| 7 | [Settings window](phases/07-settings-window.md) | Visual arrangement, editors for profiles and rules (hotkey parts cut with phase 6) | 5 |
| 8 | [Polish and release](phases/08-polish-and-release.md) | Launch at login, permission onboarding, diagnostics, README, CI | 7 |
| 9 | [Input switching](phases/09-input-switching.md) | ~~LG input switching, with a hotkey~~ — **skipped (2026-12-27, user's decision)** | 4, 6 |

Phases 2 and 4 are independent and can proceed in parallel (the `Modes/` +
`Arrangement/` folders versus `DDC/` + `Brightness/`; only `AppModel` and the menu are
shared). Phase 3 comes after 2: it needs `PendingChange`, `ModeController` (for the
emergency reset) and `ArrangementMath.makeMain`. The DisplayServices wrapper for
built-in brightness is created in phase 1 and is needed by phase 3 for the fallback
path.

## Process

- One phase — one `phase-N-<slug>` branch and one PR. Within a phase, commits per task.
- A phase is considered done when all acceptance criteria are met, the package tests
  are green, the app builds with the script, and a human has confirmed the items
  marked **[user]**: the agent cannot see the monitors and cannot tell whether the
  screen went black.
- Everything learned about the hardware or the APIs along the way (especially in
  phase 1) is written down in `docs/reference/hardware.md` or `private-apis.md`. The
  plan is updated if a decision changed: the decisions table above is the source of
  truth.
- Debug experiments that could turn a screen off are run by the agent only after
  warning the user and only with an automatic revert.

## Deferred tasks

- **Media keys spike (phase 1, item 1.6.8)** — deferred on 2026-12-22 by the user's
  decision; **abandoned with phase 6 on 2026-12-27** (phase skipped). Keep the recipe
  in case hotkeys return: run `mbd-probe keys` from a regular terminal window, approve
  the Accessibility dialog, capture the `NX_SYSDEFINED` codes.
- **Display-disconnect spikes (phase 1, items 1.6.4–1.6.6)** — ✅ completed at the
  start of phase 3 (2026-12-22, with the user, with `--revert-after`): SkyLight works
  both in mirroring and for the main display; a disconnected one disappears from the
  online list; sleep does not bring it back; macOS itself **does not** turn the
  built-in display back on — `reenableOnQuit` stays on by default. Details —
  `hardware.md`.

## Risks

| Risk | Likelihood | What we do |
|---|---|---|
| DDC does not work over the built-in HDMI | ~~Medium~~ **Cleared 2026-12-22**: verified in phase 1 — read and write work | Gamma remains for docks/DisplayLink |
| `CGSConfigureDisplayEnabled` behaves differently on macOS 27 (does not turn displays back on, breaks mirroring) | ~~Medium~~ **Cleared 2026-12-22**: phase 3 spikes — turns off/on correctly, mirroring and the mode restore themselves (see `hardware.md`) | Watch closely on macOS version changes |
| A macOS update removes a private symbol | Low within a version, medium between versions | Loading via `dlsym`, the feature is hidden, fallback paths |
| macOS restores the saved arrangement itself and overrides profile auto-applying | High | 1.5 s delay after the event, verify the result, one retry |
| A monitor hangs from frequent DDC commands | Medium | Per-monitor queue, write coalescing, pauses, retries |
| Accessibility permission resets after every build | High with ad-hoc signing | Personal Team signing |
| Two identical monitors without serial numbers | Low right now (the LGs have different ProductIDs and have serial numbers) | Matching by port as the last criterion, see `data-model.md` |
