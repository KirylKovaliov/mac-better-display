# Phase 1. Display inventory and API reconnaissance

**Goal:** a reliable snapshot of the state of all displays with stable identity and event-driven
updates; a read-only menu. In parallel — a debug utility `mbd-probe`, which confirms DDC,
SkyLight and DisplayServices on real hardware. The reconnaissance results determine the
implementation of phases 3 and 4.

**Prerequisites:** phase 0.

## Tasks

### 1.1 Identity (`Inventory/DisplayIdentity.swift`, `Inventory/IORegistryReader.swift`)

- `DisplayIdentity` per `data-model.md`.
- `IORegistryReader`:
  - `framebufferInfo(for location: String) -> FramebufferInfo?` — reads
    `DisplayAttributes.ProductAttributes` (`AlphanumericSerialNumber`, `ProductName`,
    `YearOfManufacture`, `WeekOfManufacture`) and `EDID UUID` via the path from
    `IODisplayLocation`;
  - works through `IORegistryEntryFromPath`, `IORegistryEntryCreateCFProperty`,
    mandatory `IOObjectRelease`.
- `CoreDisplayInfo` (via `CoreDisplay_DisplayCreateInfoDictionary`) provides `IODisplayLocation`,
  `kCGDisplayUUID`, `kDisplayTransportType`. If the symbol is missing — identity is built from
  CoreGraphics only (`uuid` from ColorSync, vendor/product/serial), `portHint` is empty.
- Name: DisplayCore puts the `ProductName` value from IORegistry into `productName` (or an empty
  string). The app assembles the displayed name: user alias → `NSScreen.localizedName`
  → `productName` → localized "Built-in Display" / "Display vendor:product". DisplayCore
  does not build user-facing strings and does not depend on AppKit.
- `EDIDUUID.swift`: parsing the `EDID UUID` string (vendor, product, week, year). Tests on
  two real values, which are saved as fixtures in task 1.6 (item 9).

### 1.2 Inventory (`Inventory/DisplayInventory.swift`)

```swift
@MainActor
public final class DisplayInventory {
    public private(set) var snapshot: SystemSnapshot
    public let hub: SnapshotHub            // dispatches changes with priorities (core-api.md)
    public init(system: DisplaySystem, resolver: SymbolResolver = DlsymResolver())
    public func refresh()
    public func start()    // registers CGDisplayRegisterReconfigurationCallback
    public func stop()
}
```

- Reading the system goes through the `DisplaySystem` protocol (the production `CGDisplaySystem`),
  so the inventory can be tested with a fake.
- Source of IDs: `CGGetOnlineDisplayList` (includes mirrored ones). Plus IDs disabled by us
  (passed by `DisabledDisplaysStore` in phase 3), with `powerState = .offSkyLight`;
  at this phase all have `powerState = .on`.
- For each display: `CGDisplayIsActive`, `CGDisplayIsMain`, `CGDisplayIsBuiltin`,
  `CGDisplayMirrorsDisplay`, `CGDisplayBounds`, `CGDisplayRotation`,
  `CGDisplayCopyDisplayMode`, the mode list (a `ModeCatalog` skeleton from phase 2:
  for now just a list of `DisplayMode`).
- Always request modes with `[kCGDisplayShowDuplicateLowResolutionModes: true]`, otherwise
  HiDPI variants are not visible.
- `lidClosed`: `IORegistryEntryCreateCFProperty` on `IOPMrootDomain`, key
  `AppleClamshellState`.
- The reconfiguration callback: ignore calls with the `.beginConfigurationFlag`; coalesce the
  rest with a 300 ms delay (events arrive in bursts, two per display) and call `refresh()`
  once. The C function call captures no context, the object pointer is passed via
  `Unmanaged` (as in the starter `DisplayStore`).
- Log every change of the display set (`DisplaySetSignature`) and of the main screen.

### 1.3 Read-only menu (`App/Sources/MenuBar/`)

- A section for each display: name (or alias), "main", "built-in",
  "mirrors X", "disabled" icons; the current mode "1920 × 1080 HiDPI · 60 Hz";
  the resolution in pixels.
- A disclosure list of all modes (view only), the current one checked.
- At the bottom: "Refresh", "Copy Diagnostics" (the snapshot JSON to the clipboard, without
  serial numbers), "Settings…", "Quit".
- A `ScrollView` with `maxHeight` ≈ 600 pt: 4K monitors have dozens of modes.

### 1.4 Basic system API wrappers (in DisplayCore)

`mbd-probe` must use the same code as the app, so the minimal versions are created here,
and phases 2–4 extend them:

| File | What it does at this phase | Who extends it |
|---|---|---|
| `Inventory/CGDisplaySystem.swift`, `Arrangement/CGConfigurationTransaction.swift` | `DisplaySystem` and the transaction (`core-api.md`): reading state, `setMode`, `setEnabled` via SkyLight, `commit`, `cancel` | phases 2, 3, 5 |
| `DDC/DDCPacket.swift` + `DDCPacketTests` | Packets and reply parsing (`ddc.md`) | phase 4 (tests on fixtures), phase 9 (address `0x50`) |
| `DDC/DDCTransport.swift`, `DDC/IOAVServiceTransport.swift` | Protocol and production implementation | phase 4 |
| `DDC/DDCServiceLocator.swift` | Finding `DCPAVServiceProxy` and matching by `IODisplayLocation` | phase 4 (fallback by EDID UUID) |
| `Brightness/DisplayServicesBrightness.swift` | Get/Set/CanChange for the built-in | phases 3 (fallback for turning off), 4 |

`DDCChannel` with a queue and write coalescing comes in phase 4; `mbd-probe` calls the
transport directly with fixed pauses.

### 1.5 The `mbd-probe` utility (`Sources/mbd-probe/`)

Argument parsing by hand (no dependencies). Commands:

| Command | What it does |
|---|---|
| `displays` | Table: ID, name, vendor:product, built-in, main, mirroring, bounds, current mode, `IODisplayLocation`, whether a DDC service exists |
| `modes <id> [--json]` | All modes of a display; with `--json` — for phase 2 test fixtures |
| `ddc services` | All `DCPAVServiceProxy`: Location, path, matched display |
| `ddc get <id> <vcp>` | Read a VCP (hex or decimal), print current/max and the raw reply bytes |
| `ddc set <id> <vcp> <value>` | Write a VCP |
| `power off <id> --revert-after <sec>` | Turn the display off via SkyLight (`.forSession`), wait, turn it back on. Refuses to run without `--revert-after` |
| `power on <id>` | Turn the display on |
| `brightness get/set <id> [0…1]` | DisplayServices for the built-in |
| `events` | Print reconfiguration, lid, power, sleep/wake events until Ctrl-C |
| `keys` | Print `NX_SYSDEFINED` media key events (the terminal needs Accessibility) |

Before running, `power off` prints a warning and what to do if the screen does not come back:
open and close the lid, reconnect the cable, log out (`.forSession` resets).
While the screen is disabled, `mbd-probe` intercepts `SIGINT` and `SIGTERM`
(`DispatchSource.makeSignalSource`, `signal(SIGINT, SIG_IGN)`) and turns the screen back on
before exiting, so Ctrl-C also brings the screen back.

### 1.6 Hardware reconnaissance (together with the user)

Each item is performed by the user or by the agent with the user's consent; the result is
recorded in the checklist in `docs/reference/hardware.md`. Items 4–6 blank the screen: warn
the user before each one.

1. `mbd-probe displays`: which Product ID on USB-C, which on HDMI; did both DDC services
   match to displays by `IODisplayLocation`.
2. `ddc get` brightness (0x10) on both LGs; `ddc set` brightness to 30 and back. Find the
   pause before reading (start at 50 ms, decrease it). Save the raw replies as fixtures
   `Tests/DisplayCoreTests/Fixtures/ddc/*.hex` (this is not personal data).
3. `ddc get` for 0x12, 0x62, 0x8D, 0x60, 0xD6: what is supported.
4. `power off <built-in> --revert-after 10` in three states: the built-in as a separate
   screen; the built-in in mirroring (the user's current state); afterwards check that the
   windows returned and the arrangement did not break.
5. Turn the built-in off (`--revert-after 60`), and during that time put the Mac to sleep and
   wake it up: does the screen stay disabled after wake.
6. Turn the built-in off (`--revert-after 30`) and during that time unplug both external
   cables: does macOS turn the built-in back on by itself, without our watchdog. This
   determines how dangerous quitting the app with a disabled screen is (rule 7 in `PLAN.md`).
   Warn the user: up to 30 s without an image, then `mbd-probe` brings the screen back.
7. `brightness get/set` for the built-in.
8. `keys`: what events the brightness and volume keys on the built-in keyboard produce.
   **Deferred (2026-12-22, user decision):** on macOS 26+ the Accessibility list has no "+"
   button — an app gets into it only by itself via a system prompt, and a process under
   `opencode-pty` does not appear in the list. Running it from a regular terminal window with
   Accessibility granted is required; do this before phase 6 (media keys). `mbd-probe keys`
   already calls `AXIsProcessTrustedWithOptions(prompt: true)` and waits correctly.
9. Save the full `EDID UUID` strings of both LGs to
   `Tests/DisplayCoreTests/Fixtures/edid-uuid.txt` (these are not serial numbers, but check
   that the string contains no serial number; if it does — replace those bytes with
   fictional ones).

**Decisions from the results (record in `PLAN.md`, decisions table):**

- DDC over HDMI works → phase 4 as planned; does not work → gamma for this monitor.
- SkyLight works and brings the screen back → phase 3 on the primary path; otherwise the
  fallback path (mirroring + brightness 0) becomes the primary one.

## Tests

- `EDIDUUIDTests`: parsing real strings, garbage strings → `nil`.
- `DisplayIdentityTests`: building from a fake `DisplaySystem` and IORegistry dictionary.
- `ReconfigurationDebouncerTests`: a burst of events → one `refresh` (the clock is substituted).
- `SnapshotDiffTests`: a change of the display set and of the main screen is detected; a
  mirroring change does not change `DisplaySetSignature`.
- `SnapshotHubTests`: subscribers are called by priority; unsubscription by token.
- `DDCPacketTests`: checksums of known packets, parsing a synthetic reply (real replies are
  added after reconnaissance).

## Acceptance criteria

- [x] The snapshot contains all three displays with correct flags in the user's current
      configuration (main LG + built-in in mirroring + second LG) — verified with
      `mbd-probe displays` 2026-12-22.
- [x] Connecting and disconnecting a monitor updates the menu in ≤ 1 s, with no double
      refreshes in the log — verified 2026-12-22: one `refresh()` per unplug and per replug,
      one `Display set changed` line per event in the unified log.
- [x] The `DisplayIdentity` of the same monitor matches before and after reconnection
      (verified via `mbd-probe displays`: LG HDMI — one identity before and after).
- [x] The reconnaissance checklist in `hardware.md` is filled in (items 4–6 and 8 moved to
      "Deferred tasks" in `PLAN.md`), the decisions are recorded in `PLAN.md`.
- [x] **[user]** The menu shows the correct names and modes — confirmed by
      screenshot 2026-12-22.

## Known issues

- `mbd-probe events` is unverified live: during a real cable unplug (2026-12-22) the listener
  printed not a single event, although the app was updating at the same time — i.e.
  `CGDisplayRegisterReconfigurationCallback` in a CLI process under `script`/from a non-GUI
  session does not fire (adding `NSApplication.shared` did not help). Figure this out in
  phase 2, when `events` is needed for sleep/wake.

## Pitfalls

- `CGDisplayBounds` of a mirrored display is the same as the source's bounds.
- A mirrored display has no `NSScreen`: the name comes from IORegistry.
- `CGDisplayModelNumber` and `CGDisplaySerialNumber` return Apple values for the built-in;
  `isBuiltin` is more reliable.
- Do not keep `CGDisplayMode` in the model: it is a CF-object, not `Sendable`. Values only.
