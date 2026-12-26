# Phase 4. DDC, brightness, contrast, volume

**Goal:** brightness sliders for all displays (DDC for external ones, DisplayServices for the
built-in, gamma as the fallback path), contrast and volume wherever the monitor supports them.

**Prerequisites:** phase 1 (which created `DDCPacket`, `DDCTransport`, `IOAVServiceTransport`,
the basic `DDCServiceLocator`, `DisplayServicesBrightness` — this phase extends them);
reconnaissance items 1–3, 7 and 9 filled in `hardware.md`; DDC reply fixtures saved.
Protocol: `docs/reference/ddc.md`.

## Tasks

### 4.1 Packets (`DDC/DDCPacket.swift`, pure code)

```swift
public enum DDCPacket {
    public static func setVCP(_ code: UInt8, value: UInt16) -> [UInt8]      // 6 bytes
    public static func getVCPRequest(_ code: UInt8) -> [UInt8]              // 4 bytes
    public static func parseGetVCPReply(_ bytes: [UInt8], expected code: UInt8) throws -> DDCValue
}
public struct DDCValue: Sendable, Equatable { public var current: UInt16; public var maximum: UInt16 }
```

### 4.2 Transport and services (`DDC/`)

- `DDCTransport` and `IOAVServiceTransport` were created in phase 1; signatures are in
  `ddc.md` (with the `chipAddress` and `offset` parameters, `Sendable`).
- Extend `DDCServiceLocator` (basic since phase 1) with fallback matching by `EDID UUID`
  and the ambiguity rule (`ddc.md`). Returns `[CGDirectDisplayID: any DDCTransport]`.
  Recomputed on every change of the display set (a `hardware` subscription on `SnapshotHub`).
- `DDCChannel` — an actor per monitor (`ddc.md`, "Device" section): queue, pauses, retries,
  write coalescing, cache.
- `DDCManager` (`@MainActor`): keeps channels keyed by `DisplayIdentity`, reads the
  capabilities (0x10, 0x12, 0x62, 0x8D) when a monitor connects and publishes
  `DisplayCapabilities`; pauses the channels while the screens sleep.

### 4.3 Built-in display (`Brightness/DisplayServicesBrightness.swift`)

Get/Set via DisplayServices; `CanChangeBrightness` to determine support (also fits
Apple displays).

### 4.4 Software dimming (`Brightness/GammaDimmer.swift`)

- Brightness `b` (0…1) → gamma table: the display's original table
  (`CGGetDisplayTransferByTable`, read on first use) × `max(b, 0.15)`
  (a lower bound so the screen does not go fully black). Applied with
  `CGSetDisplayTransferByTable`.
- On configuration changes and after wake the system resets gamma —
  re-apply on an inventory event.
- On app termination: `CGDisplayRestoreColorSyncSettings()`. If the app crashes, gamma
  stays until the next reconfiguration — acceptable, but note it in the README.
- Conflicts with Night Shift and f.lux are possible: note it in the README, do not fight it.

### 4.5 Router (`Brightness/BrightnessRouter.swift`)

```swift
@MainActor
public final class BrightnessRouter {
    public func method(for display: DisplayState) -> BrightnessMethod   // .ddc, .displayServices, .gamma, .none
    public func brightness(of display: DisplayState) async -> Double?
    public func setBrightness(_ value: Double, for display: DisplayState)
    public func setBrightnessForAll(_ value: Double)
    public func step(_ delta: Double, for display: DisplayState)        // for hotkeys (phase 6)
}
```

- Method choice: built-in or Apple → DisplayServices; DDC exists and brightness is readable →
  DDC; otherwise → gamma. User override (`brightnessMethodOverride`).
- The router collects `DisplayCapabilities` (`core-api.md`) and puts them into the snapshot
  via `DisplayInventory.updateCapabilities(_:for:)`.
- Values are normalized to 0…1; for DDC the conversion goes through the `maximum` read from
  the monitor.
- Syncing with the built-in (`syncBrightnessWithBuiltin`): poll the built-in once per second,
  on change — set the external displays to `clamp(builtin + offset, 0, 1)`, where `offset` is
  the monitor's offset from `brightnessSyncOffsets`; it is recomputed when the user moves an
  external monitor's slider while sync is enabled.

### 4.6 Volume and contrast

- `DDCManager.setVolume(_:for:)`, `setMute(_:for:)`, `setContrast(_:for:)` — only if the
  code is supported. Check the mute value (1 or 2) on the LG and record it in `hardware.md`.
- **Deviation (2026-12-26): contrast (VCP 0x12) is deliberately not implemented.** The LGs
  answer it with the ambient-light sensor reading (70/100 with no contrast sensor behind
  it — `hardware.md`: “do not use”), so a contrast slider built on it would lie; neither
  read nor write 0x12. Mute on the LG confirmed: `GetVCP(0x8D)` answers current 2 =
  unmuted; writes: 1 mutes, 2 unmutes.

### 4.7 Menu

- In each display's section: a brightness slider with a method badge (DDC / system /
  software); contrast and volume sliders, if supported; a mute button.
- At the top of the menu: a shared "All displays" slider.
- The slider does not read the monitor every time the menu opens: values come from the
  `DDCChannel` cache.

## Tests

- `DDCPacketTests`: checksums for known packets, parsing the real LG replies from fixtures,
  a wrong checksum, a foreign VCP code, a "not supported" result.
- `DDCChannelTests` with a fake transport: write coalescing (10 fast writes → 1–2
  sends), retry on a bad reply, pause during sleep, command order.
- `DDCServiceLocatorTests`: matching by path; by EDID UUID when paths differ;
  ambiguity → no match.
- `BrightnessRouterTests`: method choice, override, conversion to the monitor's scale,
  syncing with an offset.
- `GammaDimmerTests`: table construction (a pure function), lower bound.

## Acceptance criteria

- [x] **[user]** The brightness of both LGs changes smoothly with the slider, without the
      monitor's OSD freezing; the value in the menu matches the OSD. (2026-12-26)
- [x] **[user]** The built-in's brightness changes with the slider and matches the system one. (2026-12-26)
- [x] ~~If DDC over HDMI does not work, this monitor dims via software~~ — **N/A on the
      test bench**: reconnaissance showed DDC works on both ports (hardware.md), so both
      LGs use the DDC method and the software fallback is never selected here.
- [x] **[user]** Volume and mute work if the LG has speakers/an audio output. (2026-12-26)
- [x] **[user]** Disconnecting and connecting a monitor leaves no "dead" channels (no
      write-to-a disconnected-service errors in the log). (2026-12-26)
- [x] Quitting the app restores gamma — verified in unit tests and **N/A as a user check**:
      no display on this bench dims via gamma (both LGs are DDC, the built-in is
      DisplayServices), and DDC/system brightness intentionally stays where the user set
      it — it lives in the monitor/system, not in the app.
- [x] **[user]** The brightness sync setting is visible in the Settings window (the
      placeholder was replaced with a minimal form; full tabs in phase 7). (2026-12-26)

## Pitfalls

- Do not call blocking I2C functions on the `MainActor` or in a regular `Task` without
  its own executor.
- Some monitors answer a read with the previous reply: check the VCP code in the reply.
- Do not write DDC while the screens are asleep: the monitor may wake up or hang.
- Do not use `CGSetDisplayTransferByTable` for an XDR built-in display (it has
  DisplayServices).
