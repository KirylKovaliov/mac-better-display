# Data model

The types live in `Packages/DisplayCore/Sources/DisplayCore/`. All of them are `struct`s
or `enum`s, `Sendable`, `Codable`, `Hashable`, unless stated otherwise.

## Display identity

`CGDirectDisplayID` is not suitable for storage: it changes after a re-plug and between
boots. For profiles and settings we use `DisplayIdentity`.

```swift
public struct DisplayIdentity: Codable, Hashable, Sendable {
    public var vendorID: UInt32            // CGDisplayVendorNumber
    public var productID: UInt32           // CGDisplayModelNumber
    public var serialNumber: UInt32?       // CGDisplaySerialNumber, nil if 0
    public var alphanumericSerial: String? // IORegistry ProductAttributes.AlphanumericSerialNumber
    public var uuid: String?               // CGDisplayCreateUUIDFromDisplayID (ColorSync)
    public var isBuiltin: Bool
    public var productName: String         // NSScreen.localizedName / ProductAttributes.ProductName
    public var manufactureYear: Int?
    public var manufactureWeek: Int?
    public var portHint: String?           // framebuffer path (dispext0…), only as a last-resort criterion
}
```

**Equality and key.** The synthesized `Equatable`/`Hashable` do not work: `productName`
depends on the source (NSScreen or IORegistry) and the language, `portHint` changes when
the port changes, `uuid` and the manufacture date are hints. `==` and `hash(into:)` are
implemented manually over the stable fields: `isBuiltin`, `vendorID`, `productID`,
`serialNumber`, `alphanumericSerial`.

String key for dictionaries in `UserDefaults` (aliases, overrides, input hotkeys):

```swift
extension DisplayIdentity {
    /// "builtin" for the built-in display, otherwise "<vendor>:<product>:<serial|alnum|->".
    public var key: String
}
```

Wherever the plan says `identityKey`, it means `DisplayIdentity.key`. For two identical
monitors without serial numbers the keys will collide — this is a known limitation: only
`DisplayMatcher` tells such monitors apart (by port), and their key-based settings are
shared.

### Matching (`DisplayMatcher`)

Comparing a stored `DisplayIdentity` against the current displays yields a score:

| Criterion | Score |
|---|---|
| Both built-in | immediate match, no other criteria needed |
| `uuid` matched | 100 |
| `vendorID` and `productID` matched | mandatory condition for all rows below, otherwise 0 |
| `serialNumber` matched (both non-nil) | +50 |
| `alphanumericSerial` matched | +50 |
| `serialNumber` or `alphanumericSerial` present on both and **different** | 0 (definitely a different monitor) |
| Year and week of manufacture matched | +5 |
| `portHint` matched | +3 |

Match threshold: 1 or higher provided the mandatory condition holds. The
profile → displays assignment is solved as an assignment problem: we iterate over
permutations (there are few displays, ≤ 6) and pick the assignment with the maximum sum;
if several best assignments tie, the profile is considered ambiguous and is not applied
automatically (manually — with a warning).

Tests: two identical monitors with different serials, identical ones without serials
(port decides), a monitor that changed port, the built-in display, comparing
LG 30470 and 30471.

### Display set signature

`DisplaySetSignature` is a sorted list of `DisplayIdentity.key` of the **connected**
displays. Membership rules:

- the built-in display is always included, regardless of the lid (lid state is a separate
  snapshot field and separate events);
- displays disabled by us (`PowerState != .on`) are included: physically they are
  connected;
- mirrored displays are included.

Therefore manually turning off the built-in display or changing mirroring **does not
change** the signature and does not trigger auto-applying. The signature changes only
from physically connecting and disconnecting monitors.

Used in logs, for fast profile lookup, and in rule conditions. The final decision on
"does this profile fit" is made by `DisplayMatcher`, not by string comparison.

## State snapshot

```swift
public struct SystemSnapshot: Sendable, Equatable {
    public var displays: [DisplayState]
    public var lidClosed: Bool
    public var powerSource: PowerSource        // .ac, .battery, .ups
    public var capturedAt: Date
}

public struct DisplayState: Sendable, Equatable, Identifiable {
    public var id: CGDirectDisplayID
    public var identity: DisplayIdentity
    public var isOnline: Bool
    public var isActive: Bool
    public var powerState: PowerState          // .on, .offSkyLight, .offMirrorDim (core-api.md)
    public var isMain: Bool
    public var mirrorOf: CGDirectDisplayID?    // CGDisplayMirrorsDisplay
    public var bounds: CGRect                  // CGDisplayBounds, global coordinates in points (not persisted)
    public var rotation: Double
    public var currentMode: DisplayMode?
    public var availableModes: [DisplayMode]
    public var capabilities: DisplayCapabilities // ddc, brightnessMethod, volume…
}

public struct DisplayMode: Codable, Hashable, Sendable {
    public var ioModeID: Int32                 // CGDisplayModeGetIODisplayModeID, valid within a session only
    public var width: Int                      // points
    public var height: Int
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var refreshRate: Double
    public var isUsableForDesktop: Bool
    public var isNative: Bool                  // kDisplayModeNativeFlag
    public var isDefault: Bool                 // kDisplayModeDefaultFlag
    public var isHiDPI: Bool { pixelWidth > width }
}
```

For storage in a profile, `ModeSpec` without `ioModeID` is used (it can differ between
connections): `width`, `height`, `pixelWidth`, `pixelHeight`, `refreshRate`. Mode lookup
by `ModeSpec`: exact size match, refresh rate within a ±0.5 Hz tolerance, if several
match — the closest refresh rate.

## Profile

```swift
public struct Profile: Codable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var autoApply: Bool                 // apply automatically when the display set matches
    public var displays: [DisplayConfig]
    public var createdAt: Date
    public var updatedAt: Date
}

public struct DisplayConfig: Codable, Sendable {
    public var identity: DisplayIdentity
    public var enabled: Bool?                  // false — disable; nil — leave unchanged
    public var isMain: Bool?                   // true — make main; nil/false — leave unchanged
    public var origin: Point?                  // relative to the main display (main = 0,0), points
    public var mode: ModeSpec?
    public var mirrorOf: MirrorSetting?        // nil — leave unchanged
    public var brightness: Double?             // 0…1, nil — leave unchanged
    public var contrast: Double?
    public var volume: Double?
}

public enum MirrorSetting: Codable, Sendable {
    case none                                  // remove the mirroring
    case of(DisplayIdentity)                   // mirror the specified display
}
```

### Partial profile semantics

- Any field with the value `nil` means "leave unchanged". This is how partial profiles
  are expressed, e.g. "brightness only, for the night".
- Displays that are not in the profile are left alone by the profile.
- A display from the profile that is not currently connected is skipped (with an entry in
  the `ApplyReport`).
- `origin` is taken into account only if the profile has a main display (`isMain == true`)
  and it is connected; otherwise the coordinates are skipped.
- A profile saved via "Save Current as Profile" is complete: all fields filled in for all
  connected displays.
- **Auto-applying** (`autoApply`) requires `MatchResult.exact`: all of the profile's
  displays are found and there are no extra connected external displays. **Manual
  applying and rules** accept `.partial`: it is applied to the displays that were found.
- Validation on save: at most one `isMain == true`; a display cannot be simultaneously
  `enabled == false` and `mirrorOf == .of(…)`. The "at least one enabled" requirement is
  checked not on save, but by `PowerGuard` on the final state during applying.

## Rules (triggers)

```swift
public struct TriggerRule: Codable, Identifiable, Sendable {
    public var id: UUID
    public var isEnabled: Bool
    public var event: TriggerEvent
    public var condition: TriggerCondition?    // optional: only for this display set
    public var profileID: UUID
}

public enum TriggerEvent: String, Codable, Sendable {
    case displaySetChanged, lidOpened, lidClosed, powerAC, powerBattery, wake, appLaunch
}

public enum TriggerCondition: Codable, Sendable {
    case displaysPresent([DisplayIdentity])    // all listed displays are connected
    case displaysAbsent([DisplayIdentity])     // none of the listed ones is connected
}
```

`TriggerCondition` and `MirrorSetting` are encoded manually into an explicit form, rather
than with the synthesized `Codable` for enums with associated values:

```json
{ "kind": "displaysPresent", "displays": [ { "vendorID": 7789, "productID": 30470, … } ] }
{ "kind": "none" }
{ "kind": "of", "display": { "vendorID": 7789, "productID": 30471, … } }
```

Auto-applying profiles with `autoApply = true` is a built-in rule
`displaySetChanged → best matching profile`, it does not need to be created manually.
Explicit rules take priority.

## Storage

- File: `~/Library/Application Support/MacBetterDisplay/profiles.json`.
- Root object:

```json
{
  "schemaVersion": 1,
  "profiles": [
    {
      "id": "6E0F7A52-1F43-4F7B-9C1D-2A0E5B1C9D11",
      "name": "Desk: two LGs, built-in off",
      "autoApply": true,
      "createdAt": "2026-12-20T18:00:00Z",
      "updatedAt": "2026-12-20T18:00:00Z",
      "displays": [
        {
          "identity": { "vendorID": 7789, "productID": 30470, "serialNumber": 123456,
                        "isBuiltin": false, "productName": "LG HDR 4K" },
          "enabled": true,
          "isMain": true,
          "origin": { "x": 0, "y": 0 },
          "mode": { "width": 1920, "height": 1080, "pixelWidth": 3840, "pixelHeight": 2160, "refreshRate": 60 },
          "brightness": 0.7
        },
        {
          "identity": { "vendorID": 7789, "productID": 30471, "serialNumber": 654321,
                        "isBuiltin": false, "productName": "LG HDR 4K" },
          "enabled": true,
          "isMain": false,
          "origin": { "x": 1920, "y": 0 },
          "mode": { "width": 1920, "height": 1080, "pixelWidth": 3840, "pixelHeight": 2160, "refreshRate": 60 },
          "brightness": 0.7
        },
        {
          "identity": { "vendorID": 1552, "productID": 41055, "isBuiltin": true, "productName": "Color LCD" },
          "enabled": false,
          "isMain": false
        }
      ]
    }
  ],
  "rules": [
    { "id": "0B6B3C1E-6A0A-4B57-8D8B-61F2C0B7E4A2", "isEnabled": true,
      "event": "lidOpened", "profileID": "6E0F7A52-1F43-4F7B-9C1D-2A0E5B1C9D11" }
  ]
}
```

- Encoder: `JSONEncoder` with `dateEncodingStrategy = .iso8601`,
  `outputFormatting = [.prettyPrinted, .sortedKeys]`; decoder with `.iso8601`. `nil`
  fields are not written (synthesized `encodeIfPresent`).
- Writing is atomic (`Data.write(to:options: .atomic)`), with a backup copy
  `profiles.json.bak` before overwriting.
- `schemaVersion` starts at 1. Migration function `migrate(from:json:)` with an empty set
  of migrations; the mechanism is covered by a test on a synthetic "version 0" fixture
  (the same format without `schemaVersion`). On an unknown future version — do not
  overwrite the file, work read-only and show a warning.
- Serial numbers in the file are fine: the file is local and not committed. In examples
  and test fixtures, use fictional numbers.

## Other settings

`UserDefaults` via the `AppSettings` wrapper in DisplayCore (not `Settings`: that name is
taken by the SwiftUI scene) and `@AppStorage` in the UI with the same keys. Keys are
constants in `AppSettings.Key` so they do not drift apart.

| Key | Type | Default | Phase |
|---|---|---|---|
| `brightnessStep` | Double | 1/16 | 4, 6 |
| `hotkeyTarget` | `allDisplays` / `displayUnderCursor` | `displayUnderCursor` | 6 |
| `syncBrightnessWithBuiltin` | Bool | false | 4 |
| `brightnessSyncOffsets` | `[DisplayIdentity.key: Double]` | [:] — offset of an external display relative to the built-in one | 4 |
| `brightnessMethodOverride` | `[DisplayIdentity.key: BrightnessMethod]` | [:] | 4 |
| `interceptMediaKeys` | Bool | false (requires Accessibility) | 6 |
| `audioDeviceDisplayMap` | `[audioDeviceUID: DisplayIdentity.key]` | [:] — which monitor belongs to an audio device | 6 |
| `confirmTimeoutSeconds` | Int | 15 | 2 |
| `powerMethod` | `auto` / `skyLight` / `mirrorDim` | `auto` (per the phase 1 results) | 3 |
| `keepBuiltinOffAfterWake` | Bool | true | 3 |
| `reenableOnQuit` | Bool | true | 3 |
| `disabledDisplays` | `[DisabledDisplayRecord]` | [] — for restoring after a restart | 3 |
| `autoApplyEnabled` | Bool | true — global pause for auto-applying and rules | 5 |
| `autoApplyDelaySeconds` | Double | 1.5 | 5 |
| `displayAliases` | `[DisplayIdentity.key: String]` | [:] — user-defined names | 7 |
| `inputSources` | `[DisplayIdentity.key: InputConfig]` | [:] | 9 |

```swift
public struct DisabledDisplayRecord: Codable, Sendable {
    public var identity: DisplayIdentity
    public var lastDisplayID: CGDirectDisplayID
    public var method: PowerState                   // .offSkyLight or .offMirrorDim
    public var savedBrightness: Double?             // for .offMirrorDim
    public var savedMirrorSource: DisplayIdentity?  // the mirror that was set before disabling (restore when enabling)
    public var savedWasMain: Bool
    public var disabledAt: Date
}
```
