# DDC/CI on Apple Silicon

Reference for `Packages/DisplayCore/Sources/DisplayCore/DDC/`. Sources: the VESA DDC/CI and
MCCS standard and the [MonitorControl](https://github.com/MonitorControl/MonitorControl)
(`Arm64DDC.swift`) and [m1ddc](https://github.com/waydabber/m1ddc) sources. Both are MIT.
If code is carried over close to the original, add an entry to `THIRD_PARTY_NOTICES.md`.

Before implementing, read `Arm64DDC.swift` from MonitorControl in full: it accounts for
delays, retries and service matching. The values below are a starting point that phase 1
confirms on the real LGs.

## Finding services

1. `IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iter)`.
2. Keep services with the `Location == "External"` property (the built-in one is `Embedded`
   and is not DDC-controlled).
3. For each: `IOAVServiceCreateWithService(kCFAllocatorDefault, service)` →
   `takeRetainedValue()`. Keep the `CFTypeRef` in the `DDCChannel` for as long as the
   monitor is connected.
4. Recreate on every display-reconfiguration event: services appear and disappear along
   with the monitors.

## Matching a service to a CGDirectDisplayID

Primary method — by IORegistry path:

1. For each online display: `CoreDisplay_DisplayCreateInfoDictionary(id)["IODisplayLocation"]`
   — the path of its `IOMobileFramebufferShim`, e.g.
   `IOService:/AppleARMPE/arm-io@10F00000/AppleSoCIO/dispext0@B0000000/IOMobileFramebufferShim`.
2. Verified on macOS 27.3 (`mbd-probe ddc services`): the service node name contains the
   same port token as the framebuffer path — `…/dispext0:dcpav-service-epic:0/DCPAVServiceProxy`
   ↔ `…/dispext0@B0000000/IOMobileFramebufferShim`. Matching: extract the token
   (`disp0`/`dispext0`/`dispext1`) from both sides and compare — no deep IORegistry walk
   needed. The built-in display yields the pair `disp0` ↔ `disp0:dcpav-service-epic:0`
   (`Location == Embedded`); DDC does not apply to it.
3. Fallback matcher (implemented in `DDCServiceLocator`): if the token cannot be extracted
   and there is exactly one unmatched display and one free service — force a 1:1 pair,
   checking that the framebuffer's `EDID UUID` and `CGDisplayVendorNumber` agree on the
   same vendor. Any ambiguity — the service stays unmatched.

Fallback method if the path did not match (another macOS version, docks): compare the
framebuffer's `EDID UUID` against CoreGraphics data. `EDID UUID` format: the first 4 bytes
are `vendor (2 bytes, big-endian) + product (2 bytes, little-endian)`, e.g.
`1E6D0677…` → vendor `0x1E6D` (7789, `GSM`), product `0x7706` (30470). The following bytes
contain the manufacture week and year; implement parsing in `EDIDUUID.swift` and cover it
with tests using the two real strings phase 1 saves as fixtures (they are truncated in
`hardware.md`). Match scoring: vendor and product are mandatory, a serial number or
week/year raise the score; on a tie — do not match (no DDC is better than writing to
someone else's monitor).

## Packets

Addresses: monitor I2C address `0x37`; the "offset" (first transmitted byte, the host
source address) `0x51`; the destination address in the checksum `0x6E`.

Checksum: XOR of all bytes, including `0x6E` and `0x51`:
`checksum = 0x6E ^ 0x51 ^ payload[0] ^ … ^ payload[n-1]`.

### Writing a value (Set VCP Feature)

```
payload = [0x84, 0x03, vcp, value >> 8, value & 0xFF]
packet  = payload + [checksum]                         // 6 bytes
IOAVServiceWriteI2C(service, 0x37, 0x51, packet, 6)
```

`0x84` = `0x80 | length` (4 data bytes follow it).

### Reading a value (Get VCP Feature)

```
request = [0x82, 0x01, vcp]  + [checksum]              // 4 bytes
IOAVServiceWriteI2C(service, 0x37, 0x51, request, 4)   // ← write it TWICE!
usleep(50_000)
IOAVServiceReadI2C(service, 0x37, 0x51, &reply, 11)
```

Verified in phase 1 (LG HDR 4K ×2, macOS 27.3): **writing the request once is not
enough** — the monitor does not answer, `IOAVServiceReadI2C` returns garbage
(`6E 80 BE 00 20 20 …`, where `0x20` is the pulled-up bus) or zeros. The working scheme
(as in MonitorControl, `Arm64DDC.readData`): write the request twice with a 10 ms pause,
pause 50 ms before reading; if the reply fails parsing/checksum, repeat the whole cycle,
up to 5 attempts total with a 20 ms pause between them. In practice a second attempt
rarely helps — the first one usually works. Read 11 meaningful bytes (m1ddc reads 12 —
that works too).

The reply (11 meaningful bytes):

| Byte | Meaning |
|---|---|
| 0 | `0x6E` (source address — the monitor) |
| 1 | `0x88` (`0x80 \| 8`) |
| 2 | `0x02` (Get VCP Feature reply code) |
| 3 | result: `0x00` OK, `0x01` code unsupported |
| 4 | VCP code (must match the requested one) |
| 5 | type (0 — set parameter, 1 — momentary) |
| 6–7 | maximum (big-endian) |
| 8–9 | current value (big-endian) |
| 10 | checksum: `0x50 ^ bytes 0…9` |

Checks when parsing: length, byte 2, VCP code match, result `0x00`, checksum. Any
mismatch — `DDCError.badReply`, retry. Format confirmed in phase 1 on both LG HDR 4Ks;
live replies live in
`Packages/DisplayCore/Tests/DisplayCoreTests/Fixtures/ddc/lg-hdr-4k.hex` (used as
fixtures in `DDCPacketTests`). The built-in Retina XDR display does not answer on DDC/CI
(the `disp0` service is found, but reads return zeros) — its brightness only goes through
DisplayServices.

## VCP codes

| Code | Purpose | Values |
|---|---|---|
| `0x10` | Brightness | 0…max (usually 100) |
| `0x12` | Contrast | 0…max |
| `0x62` | Volume | 0…max |
| `0x8D` | Mute | 1 — mute, 2 — unmute (some monitors invert this: verify) |
| `0x60` | Input (MCCS standard) | `0x0F` DP1, `0x10` DP2, `0x11` HDMI1, `0x12` HDMI2, `0x1B` USB-C (varies by model) |
| `0xD6` | Power mode | 1 — on, 4 — standby, 5 — off (not used for the built-in) |
| `0xF4` | LG: input switch (vendor) | see phase 9 |

The `max` values are read from the monitor at connect time, not taken from a table.

## Timings and reliability

Initial values, to be refined in phase 1 and recorded in `hardware.md`:

- Write: send the packet twice with a 10 ms pause (MonitorControl does this: some monitors
  lose the first write).
- Read: 40–50 ms pause between request and read; up to 3 attempts on a parse error.
- Pause between any two commands to one monitor: at least 50 ms.
- Write coalescing: while dragging a slider, the queue keeps only the latest value per VCP
  code; write no more often than once per 50–100 ms per monitor.
- Do not send commands while the screens are asleep
  (`NSWorkspace.screensDidSleepNotification` … `screensDidWakeNotification`) and for 2 s
  after wake.
- Cache the last read and written values so the UI does not read the monitor on every menu
  open. Re-read on connect and wake.

## `DDCChannel` design

```swift
/// Raw I2C operations. The source address is a parameter: 0x51 usually,
/// 0x50 for LG 0xF4 (phase 9).
public protocol DDCTransport: Sendable {
    func write(_ bytes: [UInt8], chipAddress: UInt8, offset: UInt8) throws
    func read(count: Int, chipAddress: UInt8, offset: UInt8) throws -> [UInt8]
}

/// The service's CFTypeRef is not Sendable but is only used on its own DDCChannel queue.
final class IOAVServiceTransport: DDCTransport, @unchecked Sendable { … }

public actor DDCChannel {
    private let queue: DispatchSerialQueue
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let transport: any DDCTransport
    private nonisolated let mailbox = Mutex<[UInt8: UInt16]>([:])   // import Synchronization (macOS 15)
    private var isDraining = false

    public func read(_ vcp: UInt8) throws -> DDCValue               // current + max
    public nonisolated func write(_ vcp: UInt8, value: UInt16)      // does not wait; latest value wins
}
```

**Write coalescing.** `write` is `nonisolated` and does not block the caller: it puts the
value into the `mailbox` (overwriting the previous value for this VCP code) and, if no
drain is running, starts `Task { await self.drain() }`. `drain()` runs on the actor's
queue: in a loop it takes the whole `mailbox` contents, sends one write per code with the
pauses, and repeats until the `mailbox` is empty; then it resets `isDraining`. While a
drain is running, new slider values pile up in the `mailbox` and replace each other, so 60
drag events turn into a handful of sends. `read` queues on the actor after the current
drain.

The blocking `usleep` and I2C calls run on the actor's own queue, so they do not occupy the
Swift concurrency cooperative pool. `DDCTransport` is replaced in tests with a fake that
records packets and returns canned replies. The service locator runs on `MainActor` and
hands the transport to the actor — for that the transport is `Sendable`.

## When DDC will not work

- DisplayLink and most USB video adapters: no `DCPAVServiceProxy`.
- Many docks and MST hubs: DDC does not pass through, or only to the first monitor.
- A monitor with DDC/CI turned off in its OSD.
- The built-in display and AirPlay.

In all these cases `BrightnessRouter` switches the display to software dimming (gamma),
and volume and input controls are hidden.
