# Phase 5. Profiles and triggers

**Goal:** save the current state into a profile, apply a profile manually and automatically
when the set of displays changes, and also on events: lid, power, wake.

**Prerequisites:** stages 2, 3, 4. Model and file format: `docs/reference/data-model.md`.

## Tasks

### 5.1 Model and store (`Profiles/Profile.swift`, `Profiles/ProfileStore.swift`)

- The `Profile`, `DisplayConfig`, `ModeSpec`, `TriggerRule` types per `data-model.md`.
- `ProfileStore` (`@MainActor`): loading, saving (atomic + `.bak`), encoder configuration
  and manual encoding of `MirrorSetting`/`TriggerCondition` per `data-model.md`,
  migrations by `schemaVersion`, read-only mode for a future version, import and export.
- Semantics of `nil` fields and partial profiles — `data-model.md`, section "Partial profile
  semantics". This is the source of truth for the planner.
- Observable state for the UI (`profiles`, `rules`, `lastAppliedProfileID`).

### 5.2 Snapshot into a profile (`Profiles/ProfileCapture.swift`, pure code)

`ProfileCapture.make(from snapshot: SystemSnapshot, brightness: [DisplayIdentity: Double], options:) -> Profile`:

- for every connected display all fields are filled in: `enabled`, `isMain`, `origin`
  relative to the main one, `mode` → `ModeSpec`, `mirrorOf` (`.none` or `.of`),
  brightness/contrast/volume (per the `options` flags: what to include in the profile).
- The profile name is set by the caller (the app); DisplayCore does not build strings.

### 5.3 Matching (`Profiles/DisplayMatcher.swift`, pure code)

Per `data-model.md`: scoring, brute-force assignment, ambiguity.
`DisplayMatcher.match(profile:snapshot:) -> MatchResult` (`.exact(assignment)`,
`.partial(missing:)`, `.ambiguous`, `.extraDisplays`).

A profile is eligible for auto-apply only on `.exact`: all profile displays are found
and there are no extra connected external displays. Manual application and rules accept `.partial` and
`.extraDisplays` (it is applied to the ones found; missing ones are listed in `ApplyReport`).
`.ambiguous` is never applied automatically; manually — after a warning.

### 5.4 Planner (`Profiles/ProfilePlanner.swift`, pure code)

The main tested part of the stage. Inputs — a snapshot, a profile, an assignment; the output is an
ordered plan of steps:

```swift
public enum PlanStep: Equatable, Sendable {
    case enable(CGDirectDisplayID)
    case configure(ConfigurationBatch)       // one CG transaction: mirrors, modes, origins
    case disable(CGDirectDisplayID)
    case setBrightness(CGDirectDisplayID, Double)
    case setContrast(CGDirectDisplayID, Double)
    case setVolume(CGDirectDisplayID, Double)
}
```

Order (important):

1. `enable` for displays the profile wants enabled but which are currently off.
2. `configure`: remove extra mirrors → assign the needed ones → modes → coordinates.
   Coordinates are recomputed after mode changes, because sizes change
   (`ArrangementMath.layout(relativeOrigins:sizes:main:)`): the main display at (0, 0), the others at their saved
   offsets, with snapping to edges so there are no gaps or overlaps.
3. `disable` for displays the profile wants turned off. Last, so as to
   never end up without a screen. If the display being turned off is the main one and the profile did not assign
   another, add `makeMain` for any enabled display before `disable`.
4. DDC and brightness — asynchronously, after a successful configuration.

Before starting, the planner builds the final power state and calls
`PowerGuard.validate(final:snapshot:)`; on error the plan is not executed at all.

Steps that change nothing (the mode is already the same) do not make it into the plan. An empty plan =
the profile is already applied. `nil` fields in the profile produce no steps.

**Staged planning.** After `enable` a display's ID may change, and the display itself may
appear with a delay. Therefore the planner is called twice:

- stage A: only `enable` steps (from the "before" snapshot);
- wait for the `displaysReconfigured` event (no longer than 3 s), take a new snapshot, re-run
  `DisplayMatcher`;
- stage B: `configure`, `disable`, DDC — from the new snapshot.

If stage A is empty, go straight to stage B.

### 5.5 Applier (`Profiles/ProfileApplier.swift`)

- Executes the plan via `ModeController`, `ConfigurationTransaction` (a single transaction
  for `configure`, `.permanently`), `PowerControlling`, `BrightnessRouter`.
- An error at step 1–3 → revert to the "before" snapshot (a reverse plan from the "before" snapshot), a log entry,
  a notification to the user (`UNUserNotificationCenter`, ask for permission at the first
  profile application).
- After applying: wait for events to settle, take a snapshot, compare with the desired state
  (`ProfileVerifier`). If macOS overrode the arrangement with its own saved one — repeat once.
- All applications go through `ApplyCoordinator` (`core-api.md`). While an application is in progress and for 2 s
  after it, auto-apply and rules ignore events so as not to loop.
- Confirmation: for `ApplyReason.manualMenu`, `.hotkey`, `.settings` — if the plan changes
  modes or turns displays off, apply the modes with `.forSession` and show
  `PendingChange`; "Keep" re-applies the modes with `.permanently`; "Revert" or
  a timeout — the reverse plan from the "before" snapshot. For `.rule`, `.autoApply`, `.launch` —
  no confirmation, straight to `.permanently`.

### 5.6 Event sources (`Triggers/`)

- `DisplaySetSource` — from `DisplayInventory` (a change of `DisplaySetSignature`).
- `LidSource` — IOKit notifications of `AppleClamshellState` changes: interest in
  `IOPMrootDomain` via `IOServiceAddInterestNotification` and the
  `kIOPMMessageClamshellStateChange` message; plus reconciling the state at every inventory
  event (in case one is missed).
- `PowerSourceSource` — `IOPSNotificationCreateRunLoopSource` +
  `IOPSGetProvidingPowerSourceType`.
- `WakeSource` — `NSWorkspace.didWakeNotification` (in the app) forwarded into
  DisplayCore via the `EventSource` protocol.
- `AppLaunchSource` — once at startup.

### 5.7 Rule engine (`Triggers/TriggerEngine.swift`, pure code)

- Input: event + snapshot + profiles + rules + state (recent firings).
- Output: which profile to apply, or nothing.
- Priority: an explicit rule for the event (with a satisfied condition) → for
  `displaySetChanged` — the best `autoApply` profile with an `.exact` match (if there are several —
  the last one applied manually, then the most recent by `updatedAt`).
- `autoApplyDelaySeconds` (1.5 s) delay after the last event so macOS finishes
  its own reconfiguration.
- Loop protection: the same rule no more than once in 5 s; events during an application
  are ignored.

### 5.8 Menu

- The "Profiles" section: a list, the current one marked (if the snapshot matches a profile per
  `ProfileVerifier`), apply on click (`ApplyReason.manualMenu`, with confirmation per
  the rule above).
- "Save Current as Profile…" — a small window with a name and checkboxes
  "include brightness", "auto-apply". The default name is assembled by the app (a localizable
  string); DisplayCore returns only the list of displays.
- The "Auto-apply profiles" toggle (`autoApplyEnabled`, a global pause for
  auto-apply and rules).

## Tests

- `ProfileCaptureTests`: snapshot of three displays → profile; relative coordinates.
- `DisplayMatcherTests`: all cases from `data-model.md`.
- `ProfilePlannerTests`: step order; empty plan for an already-applied profile; turning the
  built-in display off last; enabling before configuring; coordinate recomputation after a mode
  change; refusal if the result has no displays.
- `ArrangementMathTests`: main display at (0, 0); snapping; no overlaps;
  vertical arrangement.
- `TriggerEngineTests`: rule priority, delay, loop protection, conditions.
- `ProfileStoreTests`: round-trip encoding (the JSON shape matches the example in
  `data-model.md`, ISO 8601 dates, `Point` as an object), the migration mechanism on a synthetic
  "version 0", a future version → read-only, a corrupted file → restore from `.bak`.
- Extend `ProfilePlannerTests`: a partial profile (brightness only) produces no configuration
  steps; staging when enabling a disabled display with a new ID;
  `PowerGuard` rejects a plan after which no displays remain enabled.
- `ApplyCoordinatorTests`: which reasons require confirmation; event suppression during an
  application and 2 s after.

## Acceptance criteria

- [x] **[user]** Saved a profile "two LGs + built-in off", changed
      the arrangement manually, applied the profile from the menu — everything came back, including brightness
      (confirmed 2026-12-27).
- [x] **[user]** Unplugged one LG and plugged it back in — the profile with `autoApply`
      applied itself within ≤ 3 s (confirmed 2026-12-27, `apply … (autoApply)` in the log).
- [x] **[user]** The rule "lid opened → profile X" fires (confirmed 2026-12-27
      through the phase-7 Rules tab).
- [ ] **[user]** The rule "running on battery → brightness 50 %" (partial profile)
      fires and does not touch the arrangement. (Optional check; the Rules editor
      from phase 7 makes it easy — not run on 2026-12-27.)
- [x] Applying a profile does not trigger another auto-apply (`DisplaySetSource` skips
      `causedByApply`, the coordinator suppresses events for 2 s after an apply, the engine
      adds a 5 s per-rule cooldown; covered by `TriggerRunnerTests` and
      `DisplaySetSourceTests`).
- [x] An ambiguous profile is not applied automatically (auto-apply requires `.exact`,
      `TriggerEngineTests`); the skip reason goes to the `triggers` log.

## Gotchas

- macOS stores its own arrangement for each set of monitors and restores it on
  reconnect — hence the delay and the check-with-retry.
- Coordinates in CoreGraphics are in points, the Y axis pointing down from the top-left corner of the main
  display; on NSScreen the Y axis points up. The model uses CoreGraphics coordinates only.
- Mirroring and turning off the same display in one profile are mutually exclusive:
  profile validation on save.
