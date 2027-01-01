# Phase 3. Turning off the built-in display

**Goal:** turn the built-in display off and on when external displays are connected, without
mirroring or physically closing the lid. With safeguards that keep you from ending up without
a screen.

**Prerequisites:** phases 1 and 2 (`PendingChange`, `ModeController`, `ArrangementMath.makeMain`);
the reconnaissance results of phase 1 items 4–6 in `hardware.md`.

## Tasks

### 3.1 Protocol and implementations (`Power/`)

```swift
@MainActor
public protocol PowerControlling: AnyObject {
    var isAvailable: Bool { get }
    var method: PowerMethod { get }                       // .skyLight, .mirrorAndDim
    func setEnabled(_ enabled: Bool, display: DisplayState, in snapshot: SystemSnapshot) throws
}
```

- `SkyLightPowerController` — the primary path, `CGSConfigureDisplayEnabled` per
  `private-apis.md`, completing the transaction with `.forSession`.
  If the display is in a mirror set — first remove the mirroring with a separate transaction.
- `MirrorDimPowerController` — the fallback path: make the built-in a mirror of the main
  external display (`CGConfigureDisplayMirrorOfDisplay`) and set brightness to 0 via
  DisplayServices, remembering the previous brightness and arrangement; turn it back on by
  restoring them.
- Choosing the implementation: `AppSettings.powerMethod` (`auto` — SkyLight if the symbol
  exists and reconnaissance confirmed it works; otherwise the fallback path); the user can
  switch the method in settings (phase 7).
- Both implementations give the display a `PowerState` (`core-api.md`): `.offSkyLight` or
  `.offMirrorDim`. For the watchdog, the guard and the UI both states mean "turned off by us",
  although with `.offMirrorDim` the system considers the display active.

### 3.2 Guard (`Power/PowerGuard.swift`, pure code)

`PowerGuard.validate(final:snapshot:) -> Result<Void, PowerError>` checks the **final** power
state of all displays, not a single action. This way the same guard checks both a menu button
and an entire profile plan (phase 5).

- Error if the final result has not a single display with `PowerState.on` that is active
  (not a mirror) and connected.
- `lidClosed` error when trying to turn the built-in off with the lid closed (the UI shows
  this as unavailability, not as a failure).
- The guard executes nothing. If the display being turned off is the main one,
  `PowerController` itself plans a separate `ArrangementMath.makeMain` transaction for another
  powered-on display before the turn-off.
- Any display may be turned off, but in the UI at this phase the button exists only for the
  built-in.

### 3.3 Memory of disabled displays (`Power/DisabledDisplaysStore.swift`)

- A list of `DisabledDisplayRecord` (`data-model.md`) in `UserDefaults` (`disabledDisplays`).
- `DisplayInventory` adds these displays to the snapshot with the corresponding `powerState`,
  even if the system no longer lists them.
- On app launch: if the list contains displays — check their actual state; immediately offer
  "Turn built-in display on" in the menu. For `.forSession`, after a reboot the display is
  already on — clear the record.

### 3.4 Watchdog (`Power/PowerWatchdog.swift`)

Subscribed to `SnapshotHub` with `safety` priority (before everyone). Fires **without** the
auto-profile delay, but after coalescing the burst of events (300 ms):

- if not a single display with `PowerState.on` that is active and connected remains
  (`.offMirrorDim` does not count as on) → turn the built-in on (or any disabled display,
  if there is no built-in); the lit test is `DisplayState.isLit`, which also rejects CG
  ghosts and phantoms through port HPD (task 3.8);
- the rescue retries the enable up to three times a second apart (a single enable right
  after launch failed once with a transient CG error) and runs under a re-entry lock:
  its own `refresh()` publishes through the hub it subscribes to;
- after wake: compare the actual state with the intent in `DisabledDisplaysStore`; if the
  system returned the built-in and the external displays are in place — turn it off again
  (the behavior is controlled by the "Keep built-in off after sleep" setting, on by default);
- opening the lid while the built-in is disabled: do not turn it on (by default), but a phase
  5 rule can override this.

### 3.5 Confirmation and emergency reset

- Turning off from the menu shows the confirmation panel from phase 2 on the main external
  display: "Built-in display is off. Keep it? 15 s".
- `EmergencyReset` (`Power/EmergencyReset.swift`): turn everything from
  `DisabledDisplaysStore` on, remove the remembered mirroring, restore the built-in
  brightness, and for each display with an unusable mode — set the `isDefault` mode.
- Entry points: the "Emergency Reset" menu item (with Option in the menu), a hotkey (phase 6),
  launching the app with Option held (`NSEvent.modifierFlags.contains(.option)` in
  `applicationDidFinishLaunching`).

### 3.6 App termination

- `AppDelegate.applicationWillTerminate`: if `reenableOnQuit` (on by default) — turn on all
  displays from `DisabledDisplaysStore`. Reason: without a running
  watchdog, unplugged external monitors would leave the user without a screen until logout.
  A display leaves the list only once it was actually turned on: a failed enable is retried
  once, and if it still fails the record stays, so the next launch shows the display and can
  turn it on (changed 2027-01-01, `hardware.md`; the list used to be cleared regardless).
- If the reconnaissance (phase 1, item 6) shows that macOS itself turns the built-in on when
  no external displays are left, the default can be changed to "off" — record the decision in
  `PLAN.md`.
- If the app crashes, the display stays off; on the next launch `DisabledDisplaysStore`
  offers to turn it on (task 3.3). This is a known limitation, describe it in the README.

### 3.7 Menu

- In the built-in display's section: an "On" toggle. Inactive with a tooltip if there are no
  external displays, if the lid is closed, or if the method is unavailable.
- Disabled displays are shown in the menu grayed out with a "Turn On" button.

### 3.8 Cable presence via port HPD (added during acceptance)

Acceptance criterion 2 failed on the first tries because **CG lies during cable storms**
(`hardware.md`, storms of 2026-12-25/26): unplugged displays linger online+active as ghosts,
and when nothing is left CG invents a headless phantom (vendor "unkn", product "virt") that
looks lit. The truth is the electrical hot-plug state of the video ports:

- `IORegistryReading.portLinks()` reads `IOPortTransportStateDisplayPort` nodes
  (`HPD_State == 2` = cable present; nodes without EDID metadata stay *anonymous* links);
- `PortLinkIndex` joins nodes to displays by EDID and answers `DisplayState.cablePresent`
  (rules in `core-api.md`); `isLit` requires `cablePresent != false`;
- `DisplayInventory` re-reads the ports every 2 s while we keep any display off
  (`pollPortLinks()`) — CG may post no event at all for a physical unplug.

Measured end-to-end on 2026-12-26 14:08: both cables out → phantom stamped disconnected →
built-in lit again by the watchdog in **0.66 s**.

## Tests

- `PowerGuardTests`: final state with no displays on, lid closed, `.offMirrorDim` does not
  count as on, a mirror does not count as active, no external displays.
- `SkyLightPowerControllerTests` with `FakeDisplaySystem`: turning off the main display first
  does `makeMain`; turning off a display in a mirror first removes the mirror; a resolver
  without the symbol → `isAvailable == false`.
- `PowerWatchdogTests` with fakes: external unplugged while the built-in is off → a turn-on
  call; wake with an "off" intent → turning off again; setting disabled → nothing; ghosts
  and the headless phantom do not block the rescue; a refresh that publishes must not
  re-enter the rescue (the 2026-12-26 stack overflow).
- `DisabledDisplaysStoreTests`: saving, restoring, clearing after a reboot.
- `PortLinkIndexTests`: all join rules (task 3.8), anonymous nodes, node parsing,
  PNP vendor packing.
- `DisplayInventoryTests`: the safety poll refreshes only when the port state moved and
  only while we keep a display off.

## Acceptance criteria

- [x] **[user]** The built-in turns off from the menu, windows move to the external displays,
      the built-in is gone from System Settings → Displays; it turns back on with the previous
      mode (confirmed by the user during acceptance).
- [x] **[user]** Built-in off → both external cables unplugged → the built-in
      lights up by itself in ≤ 2 s (2026-12-26, measured 0.66 s; required task 3.8).
- [x] **[user]** Sleep and wake do not bring the built-in back (with the setting enabled)
      (confirmed by the user during acceptance).
- [x] **[user]** Launching with Option held turns everything back on (confirmed by the user
      during acceptance).
- [x] **[user]** "Quit" from the menu with the built-in off turns it back on
      (with `reenableOnQuit`) (confirmed by the user during acceptance).
- [x] If `CGSConfigureDisplayEnabled` is unavailable (a test with a `SymbolResolver` that
      returns `nil`), the fallback method is used, the app does not crash
      (`missingSymbolDisablesThePath`, controller fallback selection tests).

## Pitfalls

- After turning off, the built-in's ID may not come back in `CGGetOnlineDisplayList` until we
  turn it on: the ID comes from `DisabledDisplaysStore`.
- The user's current habit — hardware mirroring of the built-in onto the LG. The first
  turn-off via SkyLight must correctly dismantle this mirror (the order was verified in
  phase 1).
- The burst of reconfiguration events after turning off may briefly show "zero displays".
  The watchdog must not turn the built-in back on because of an intermediate snapshot:
  check the state after event coalescing (300 ms), but before the auto-profile delay.
- CG may post **no** reconfiguration event for a physical unplug — a watchdog fed only by
  events can sleep through the darkness; the 2 s HPD poll (task 3.8) is the fix.
- `SnapshotHub.publish` is synchronous, so a subscriber that triggers a refresh re-enters
  itself: without the rescue lock one dark snapshot recursed
  `startRescue → refresh → publish → snapshotChanged → …` until the stack overflowed
  (crash 2026-12-26 13:59, regression-tested).
