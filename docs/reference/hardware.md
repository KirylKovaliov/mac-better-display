# Developer hardware

Facts captured on the developer machine on 2026-12-20 with `system_profiler`, `ioreg`
and verification scripts via `dlsym`. Serial numbers are deliberately not recorded:
the repository is public. Keep adding to this file as things get verified (especially
during phase 1).

## Machine

- MacBook Pro 16" (by the display icon in CoreDisplay), Apple M5 Pro, arm64.
- macOS 27.3 (build 26C62).
- Xcode 27.3 is installed in `/Applications/Xcode.app`, but `xcode-select -p` points to
  `/Library/Developer/CommandLineTools`. Scripts must set
  `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` themselves; only the user
  may switch `xcode-select` via `sudo`.
- XcodeGen is not installed (`brew install xcodegen` — run by the user or by the agent
  with their consent). Homebrew is available.

## Displays

| | Built-in | LG HDR 4K (USB-C) | LG HDR 4K (HDMI) |
|---|---|---|---|
| Connection | internal | USB-C (DP Alt Mode), `dispext0` | HDMI (MacBook port, DisplayPort inside via a converter: `Port-HDMI@1/DisplayPort`), `dispext1` |
| `CGDirectDisplayID` | 0x1 | 0x4 | 0x2 |
| Vendor ID | 1552 (`610`, Apple) | 7789 (`1E6D`, `GSM` LG) | 7789 (`1E6D`, `GSM` LG) |
| Product ID | 41055 (`A05F`) | **30471** (`7707`) | **30470** (`7706`) |
| `kDisplayTransportType` | 0 (built-in) | 1 (DP/USB-C) | 3 (HDMI; plus `IODisplayIsHDMISink = 1`) |
| Pixels | 3456 × 2234 | 3840 × 2160 | 3840 × 2160 |
| Refresh rate | ProMotion | 56–61 Hz | 56–61 Hz |
| Year/week of manufacture | — | 2020 / 11 | 2020 / 11 |
| Serial number | present | present, but the serial field in EDID is **zeros** | present (plus alphanumeric), also zeros in EDID |
| `EDID UUID` string | — | `1E6D0777-0000-0000-0B1E-0104B53C2278` | `1E6D0677-0000-0000-0B1E-0103803C2278` |

Established during phase 1: USB-C is the LG with Product ID 30471 (`dispext0`), HDMI is
30470 (`dispext1`). The two LGs have **different** Product IDs, so profile matching is
unambiguous even without serial numbers. In the `EDID UUID` of both monitors the serial
number field (EDID bytes 12–15) is zeroed — the strings are safe for the repository
(`Fixtures/edid-uuid.txt`). `kDisplayTransportType`: 0 — built-in, 1 — DP (USB-C/TB),
3 — HDMI; the HDMI monitor's CoreDisplay dictionary additionally has
`IODisplayIsHDMISink = 1`.

State at the time of capture: one of the LGs is the main display, "looks like" mode
1920 × 1080 HiDPI at 60 Hz; the built-in display **hardware-mirrors** the main LG
(this is how the user currently "disables" the built-in display); the second LG is a
separate display at 1920 × 1080 HiDPI. Which of the two LGs is the main one was not
recorded.

## IORegistry

- Framebuffers: class `IOMobileFramebufferShim`. Built-in —
  `IOService:/AppleARMPE/arm-io@10F00000/AppleSoCIO/disp0@88000000/IOMobileFramebufferShim`,
  external ones — under `dispext0@B0000000`, `dispext1@90000000`, etc.
- The `DisplayAttributes` property of a framebuffer contains `ProductAttributes`
  (`ManufacturerID`, `ProductID`, `SerialNumber`, `AlphanumericSerialNumber`,
  `ProductName`, `YearOfManufacture`, `WeekOfManufacture`), as well as `MaximumRefreshRate`,
  `SupportsActiveOff`, `PortID` and others.
- The `EDID UUID` property looks like `1E6D0677-0000-0000-0B1E-0…`: the first bytes encode the
  vendor (0x1E6D = `GSM`) and product (0x7706 in little-endian = 30470), then week and year.
- DDC services: class `DCPAVServiceProxy`, three of them — one with `Location = Embedded`
  (built-in) and two with `Location = External` (both LGs, **including HDMI**). When walking
  the IOService tree, each `DCPAVServiceProxy` comes after its `IOMobileFramebufferShim`
  in the same `dispN` / `dispextN` subtree.
- `CoreDisplay_DisplayCreateInfoDictionary(displayID)` returns `IODisplayLocation` — the
  framebuffer's path in IORegistry. This is the primary key for matching a DDC service to a
  `CGDirectDisplayID` (see `ddc.md`). Also there: `kCGDisplayUUID`, `DisplayVendorID`,
  `DisplayProductID`, `DisplaySerialNumber`, `kDisplayTransportType`.

## Verified symbols (macOS 27.3)

All found via `dlsym`, except where noted:

| Symbol | Library | Present |
|---|---|---|
| `CGSConfigureDisplayEnabled`, `SLSConfigureDisplayEnabled` | SkyLight | yes |
| `CGSConfigureDisplayEnabled` | CoreGraphics (re-export) | yes |
| `CGSGetDisplayList`, `SLSGetDisplayList`, `CGSMainConnectionID` | SkyLight | yes |
| `CGDisplayCreateUUIDFromDisplayID` | ColorSync (**not** in CoreGraphics) | yes |
| `DisplayServicesGetBrightness`, `DisplayServicesSetBrightness`, `DisplayServicesCanChangeBrightness` | DisplayServices | yes |
| `DisplayServicesBrightnessChanged` | DisplayServices | **no** |
| `IOAVServiceCreateWithService`, `IOAVServiceReadI2C`, `IOAVServiceWriteI2C`, `IOAVServiceCreate` | IOKit | yes |
| `CoreDisplay_DisplayCreateInfoDictionary`, `CoreDisplay_Display_SetUserBrightness` | CoreDisplay | yes |

## Verified in phase 1 (spikes, 2026-12-22)

- [x] Product ID: USB-C = 30471 (`dispext0`, CG 0x4), HDMI = 30470 (`dispext1`, CG 0x2).
- [x] DDC brightness read (VCP 0x10): USB-C 100/100, HDMI 100/100 — both work.
- [x] DDC brightness write: both monitors accept `SetFeatureRequest` (60 → back to 100),
      read-back matches. Wire format confirmed byte-for-byte (`Fixtures/ddc/lg-hdr-4k.hex`).
- [x] VCP support (both LGs reply with a proper structure): contrast 0x12 — present
      (replies 70/100 although there is no sensor — do not use), volume 0x62 — present
      (units 29 and 100), mute-like 0x8D — present (2), input 0x60 — present (list, max=18;
      current ML=0x11 on the HDMI unit), power 0xD6 — present (momentary, max=5).
- [x] DDC timings: a single request write is not enough (the reply is garbage
      `6E 80 BE 20…` or zeros). Working scheme as in MonitorControl arm64: write the request
      **twice** (10 ms pause), pause 50 ms, read 11 bytes; on checksum mismatch,
      repeat the whole cycle up to 5 times (20 ms pause). Usually 1 attempt is enough,
      rarely 2.
- [x] `DisplayServicesGetBrightness` / `SetBrightness` for the built-in display: works
      (read 0.333, write 0.6 → back). `DisplayServicesCanChangeBrightness` = true.
      The built-in display does not respond to DDC/CI (readers return zeros) — built-in
      brightness only via DisplayServices.
- [x] Finding (2026-12-26): one LG visually looks darker than the other with both at
      DDC 100/100 and byte-identical neutral transfer tables (`mbd-probe gamma get`).
      The difference is monitor-side — LG keeps OSD picture settings per input, and the
      two units are interface variants (product IDs 7706/7707) — not an app bug.
      To rule out software: `mbd-probe ddc get <id> 0x10` + `mbd-probe gamma get <id>`.
- [x] Full `EDID UUID` strings of both LGs saved in `Fixtures/edid-uuid.txt`
      (the serial fields are zeroed by the monitor itself).
- [x] Monitor audio devices in CoreAudio: two devices with the same name
      `LG HDR 4K`, transports `HDMI` and `DisplayPort`, 2 channels. system_profiler
      does not return a UID — distinguish via AudioObject `DeviceUID`/`Name` (phase 9).
- [x] Cable re-plug (2026-12-22, test with the user): the menu updated in <1 s,
      the log shows exactly one `refresh()` per event (bursts are absorbed by debounce),
      the LG (HDMI) identity matched before and after. **System behavior: when the
      secondary external monitor was unplugged, macOS reassigned the main display to the
      built-in one** (0x4 → 0x1), and back after the cable was reconnected. Take this into
      account in phases 3 and 5 (a "main display" profile setting can move on its own).
- [x] `CGSConfigureDisplayEnabled(false)` for the built-in display both while mirroring and
      without: works in both cases (macOS 27.3, verified 2026-12-22 with the spikes). In
      mirroring, only the built-in display blanks; the other mirroring participants are
      unchanged. **Without mirroring you can even turn off the main display** — macOS moves
      `main` to another active display itself, and on return the built-in display becomes
      main again. Removing mirroring (`CGConfigureDisplayMirrorOfDisplay(id, nil)`) also
      reassigns the main display — to the built-in one.
- [x] Turning back on: a disabled built-in display **disappears from `CGGetOnlineDisplayList`**
      while at least one external display is online (exception: when the disabled built-in
      display is left as the only display, it is in the online list but the screen is dark).
      `CGSConfigureDisplayEnabled(true)`
      turns it on with the same ID and the same mode, and **mirroring is restored on its
      own**; after cables are re-plugged, macOS also recreates the mirror by itself.
- [x] Behavior after sleep and wake with the built-in display disabled: sleep and wake
      **do not bring back** a disabled display — the state persists (verified 2026-12-22).
- [x] Built-in disabled, external displays unplugged, no watchdog: **macOS does not re-enable
      the built-in display on its own** — darkness until the revert timer fires (2026-12-22).
      Hence `reenableOnQuit` stays on by default and the watchdog is the only safeguard.
- [x] "Back in the online list" is **not** a signal that the system turned a display on:
      while pulling cables (2026-12-25, acceptance) a disabled built-in was relisted as
      `active` mid-event while an external was still online, panel dark; at that moment
      another lit display existed, so any "active again ⇒ drop our record" rule loses the
      display and the watchdog cannot rescue it. A SkyLight-disabled display never lights
      up on its own while the app runs — records go stale only at a reboot, which restarts
      the app (`purgeRelitAfterLaunch`).
- [x] `CGDisplayIsConnected` is **gone** from the macOS 27 SDK headers *and* from the
      CoreGraphics binary (no dlsym either). `CGDisplayIsAsleep` remains. An unplugged
      display can linger in the online list as a ghost for a very long time (observed
      25+ min): online, not active, **not asleep** — the (active, asleep) pair is the
      only CG signal that the cable is out (2026-12-25).
- [x] Idle display sleep keeps externals **online + asleep (inactive)** — "inactive"
      alone does not mean "gone"; treating it as such triggered a false rescue that
      forced the built-in on at night (2026-12-25 20:03). `DisplayState.isLit` counts
      `isActive || isAsleep` and rejects the (false, false) ghosts.
- [x] `CGSConfigureDisplayEnabled(true, staleID)` revives the disabled built-in even
      after sleep/wake and cable storms: it reappears in the online list under the same
      id 0x1, inactive until the config completes (probe, 2026-12-25).
- [x] A single enable right after app start can fail with a transient CG error while the
      same call a minute later succeeds — the watchdog rescue retries three times,
      one second apart (2026-12-25 20:03).
- [x] Additional (2026-12-22): after re-plugging both LGs, their `CGDirectDisplayID`s
      **swapped places** (USB-C became 0x2, HDMI became 0x4) — CG identifiers are unstable,
      match only by identity (`data-model.md`).
- [x] When nothing is connected CG invents a **headless phantom display** (observed ids
      0xf, 0x10, 0x11, 0x12): online + active + main, and its "EDID" is ASCII filler —
      vendor `0x756E6B6E` ("unkn"), product `0x76697274` ("virt"), serial 0, size 677×381 mm,
      unit 0. It shows nothing and must never count as lit; `PortLinkIndex` treats any
      EDID-less "external" as disconnected while the real ports are observable
      (storms 2026-12-25/26, acceptance criterion 2).
- [x] Port hot-plug nodes `IOPortTransportStateDisplayPort`: `HPD_State` 2 = cable present,
      1 = absent, **0 observed during re-plug negotiation** (2026-12-26 13:59:41) — only
      `== 2` means present. HPD reacts within one second of the plug move, when CG is
      silent or lying.
- [x] A pulled **USB-C** port removes its node entirely and it may come back under another
      name (`Port-USB-C@2` → `@1`) — join ports to displays by EDID, never by port name.
      A pulled **HDMI** port keeps its node with `HPD_State = 1`, usually with stale EDID
      metadata but sometimes with the metadata gone — such a node is still an observable
      port (an *anonymous* link) and keeps the phantom rule working even when it is the
      only node left (2026-12-26).
- [x] An anonymous node with `HPD_State = 2` is somebody's live cable — the EDID read lags
      HPD on plug, so nothing may be called disconnected while it stands
      (`PortLinkIndex`, tests 2026-12-26).
- [x] During cable storms CG **may post no reconfiguration event at all**; the safety poll
      in `DisplayInventory` (port HPD re-read every 2 s while we keep a display off) is
      what makes the rescue independent of CG noticing. Measured 2026-12-26 14:08: both
      cables out → phantom stamped disconnected → built-in lit again in **0.66 s**.
- [x] Dark wake (2026-12-27, user report): built-in disabled, sleep, externals unplugged
      during sleep, wake → panel stayed off. Two facts: the unplugged LGs linger as ghosts
      `online + on` with `cablePresent = false` until the HPD refresh lands, and the
      registry can be legitimately empty at wake when the disable was carried across app
      restarts (quit re-enables, launch purges — the record dies, the CG disable does
      not). A record-carrying watchdog is then blind, so `systemDidWake()` runs its own
      «something must be lit» net. Fixed wake trace 16:46: the HPD-triggered snapshot beat
      `didWakeNotification` by ~2 s and the mid-session rescue fired first; the wake net
      then confirmed `lit: true`.
- [x] Enable can fail while the displays sleep (2027-01-01, app trace): built-in disabled,
      displays idle-asleep since 13:15:04, app quit → SkyLight logged "Waiting for previous
      reconfig to complete" for about 8 s, then `CGSConfigureDisplayEnabled(true)` returned
      the undocumented CG error **1014** and the panel stayed off. `reenableAll` cleared the
      registry anyway, so nothing knew about the built-in any more: it was missing from the
      online list, from the menu, and the profile containing it stopped auto-applying
      (`noExactAutoApply`) across relaunches. `mbd-probe power on 0x1` brought it back.
      Since then a record is dropped only after a successful enable.
- [ ] Built-in keyboard brightness media keys arrive as `NX_SYSDEFINED` subtype 8: ___.
      (Accessibility is needed for iTerm — see below)

## Verified in phase 2 (modes, 2026-12-22)

Inventory from `mbd-probe modes <id> --json` with `kCGDisplayShowDuplicateLowResolutionModes`
(fixtures in `Fixtures/modes/`):

- Total modes: built-in 138, LG USB-C 104, LG HDMI 210; of those
  `!isUsableForDesktop` (not usable for the desktop, kept out of the menu):
  0 / 27 / 52.
- Among usable modes there are no duplicates by `(width, height, pixelWidth, pixelHeight,
  refresh rate to 0.01)` — duplicates of this API appear only among unusable modes.
- "Looks like" groups with the HiDPI flag: 23 / 40 / 34; on all three displays
  the system default look — HiDPI only (regular variants are hidden behind
  "Show All Resolutions").
- In the built-in display's 1920 × 1080 HiDPI group there are both 60 and 59.94 Hz — these
  are different modes and must not be merged. On the LG HDMI, 1920 × 1080 HiDPI has
  refresh rates [60, 50, 30, 25, 24].
- ProMotion: CG **does not return** a separate adaptive pseudo-mode — the built-in list has
  fixed 120/60/50/48/…; the "ProMotion" label is attached by the app to the highest
  refresh rate (as in the System Settings menu).
- Manual change from the menu with confirmation (`.forSession` → "Keep" → `.permanently`):
  after "Keep", the mode survives a cable re-plug; the timeout revert
  works (verified by the user).
- After a mode change, macOS itself shifts neighboring displays (`bounds` change) —
  confirmed on hardware; do not fix before phase 5.

## Media keys: Accessibility requirement (verified 2026-12-22, postponed)

The global event monitor (`NSEvent.addGlobalMonitorForEvents`, `.systemDefined`)
sees nothing without Accessibility: `AXIsProcessTrusted()` = false for processes
launched from iTerm. `mbd-probe keys` now calls
`AXIsProcessTrustedWithOptions(prompt: true)` itself; without permission it does not
crash, it just stays silent.

macOS 26+ nuances (this is where the spike got stuck):
- the Accessibility list has **no "+" button** — an app appears there only after
  its own system request;
- a process launched via `opencode-pty` (not an `.app`) is the TCC "responsible" party, but
  it is not added to the list and no prompt is shown from it;
- the working path: run the binary from a regular terminal window (iTerm/Terminal), approve
  the dialog, restart. Do this before phase 6.
