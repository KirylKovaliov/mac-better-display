# Phase 6. Hotkeys and media keys

**Goal:** global shortcuts for profiles, brightness and volume, the built-in display, and
emergency reset; intercepting the physical brightness and volume keys for external monitors;
a custom OSD.

**Prerequisites:** stages 4 and 5. Recon item 8 of stage 1 in `hardware.md`.

## Tasks

### 6.1 KeyboardShortcuts

- Add the package to the app target in `project.yml`, pin the exact latest 2.x
  version (`exactVersion`). Add it to `THIRD_PARTY_NOTICES.md` (MIT).
- `App/Sources/Hotkeys/HotkeyNames.swift`:

```swift
extension KeyboardShortcuts.Name {
    static let brightnessUp    = Self("brightnessUp")
    static let brightnessDown  = Self("brightnessDown")
    static let volumeUp        = Self("volumeUp")
    static let volumeDown      = Self("volumeDown")
    static let volumeMute      = Self("volumeMute")
    static let toggleBuiltin   = Self("toggleBuiltin")
    static let emergencyReset  = Self("emergencyReset")
    static func profile(_ id: UUID) -> Self { Self("profile.\(id.uuidString)") }
    // stage 9: static func input(_ displayKey: String, _ input: String) -> Self
}
```

- There are no default shortcuts, except emergency reset: ⌃⌥⌘R (a suggestion; the user
  can change it).
- `HotkeyController` (`@MainActor`) registers `KeyboardShortcuts.onKeyDown`/`onKeyUp`
  and calls `AppModel` actions. When a profile is deleted — `KeyboardShortcuts.reset(.profile(id))`.
- Auto-repeat for brightness and volume: global hotkeys (Carbon) do not repeat while
  held. On `onKeyDown` — one step and start a timer (400 ms delay, then a step every
  80 ms); on `onKeyUp` — stop the timer. Check the package's behavior during the stage: if it
  already provides repeat, no timer is needed.

### 6.2 Action target

The `hotkeyTarget` setting: "display under the cursor" (the default) or "all displays".
Display under the cursor: `NSEvent.mouseLocation` → `NSScreen` → `NSScreenNumber` →
`CGDirectDisplayID`.

The brightness and volume step `brightnessStep` (1/16). A fine step of 1/64 with ⇧⌥ — only for
intercepted media keys (as in macOS); for recorded shortcuts the modifiers are part of the
combination, there is no fine step.

### 6.3 Media key interception (`App/Sources/Hotkeys/MediaKeyTap.swift`)

- Enabled by the `interceptMediaKeys` setting (off by default), requires Accessibility:
  `AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt: true])`; while there is no permission —
  an explanation in settings and a button that opens
  `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility`.
- `CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
  eventsOfInterest: 1 << 14 /* NX_SYSDEFINED */, callback:…, userInfo:…)`, source added to the
  main run loop.
- `MediaKeyDecoder` (pure, in DisplayCore, without AppKit):
  `decode(subtype: Int16, data1: Int) -> MediaKeyEvent?`. The app gets `subtype` and
  `data1` from `NSEvent(cgEvent:)` and passes the numbers. Parsing when `subtype == 8`:
  `keyCode = (data1 & 0xFFFF0000) >> 16`, `isDown = ((data1 & 0xFF00) >> 8) == 0x0A`,
  `isRepeat = (data1 & 0x1) != 0`. Codes: `NX_KEYTYPE_SOUND_UP = 0`, `SOUND_DOWN = 1`,
  `BRIGHTNESS_UP = 2`, `BRIGHTNESS_DOWN = 3`, `MUTE = 7`.
- Policy:
  - brightness: cursor on an external display → eat the event (return `nil`) and change the
    brightness of that display; on the built-in one → let the event through to the system;
  - volume: the current audio output device is a monitor (CoreAudio:
    `kAudioHardwarePropertyDefaultOutputDevice`, transport
    `kAudioDeviceTransportTypeDisplayPort`/`HDMI`) and the monitor has DDC volume →
    eat the event and change it over DDC; otherwise let it through.
    Note: macOS does not change the volume of HDMI/DP output anyway, so interception is useful.
  - which monitor an audio device belongs to: first `audioDeviceDisplayMap`
    (`kAudioDevicePropertyDeviceUID` → `DisplayIdentity.key`); if there is no entry — by device
    name (`kAudioObjectPropertyName` matches `productName`), but only if
    the match is unique. The user has two "LG HDR 4K", so when the match is ambiguous
    the volume is not intercepted, and the "Displays" tab (stage 7) offers to pick
    a monitor for the audio device; the choice is saved in `audioDeviceDisplayMap`.
- Handle `kCGEventTapDisabledByTimeout` and `…ByUserInput`: re-enable the tap.
- Handling in the callback is fast: only decoding and enqueuing an action on the
  `MainActor`; DDC — asynchronously.

### 6.4 OSD (`App/Sources/HUD/OSDPanel.swift`)

- A custom panel in the system style (rounded rectangle, icon, 16 ticks),
  on the display the change applies to, bottom center; disappears after 1.5 s.
- Borderless `NSPanel`, `ignoresMouseEvents = true`, level `.statusBar`,
  `collectionBehavior: [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]`.
- The private OSD.framework is not used.

## Tests

- `MediaKeyDecoderTests`: parsing `data1` for all codes, press/release/repeat,
  `subtype != 8` → `nil`.
- `AudioDisplayResolverTests`: explicit entry, a single name match, two
  identical names → `nil`.
- `HotkeyActionTests` (in DisplayCore — an action dispatcher without KeyboardShortcuts):
  brightness step, fine step, bounds 0…1, target "under the cursor"/"all".

## Acceptance criteria

- [ ] **[user]** Shortcuts assigned in settings work from any
      app, including in full screen.
- [ ] **[user]** A profile hotkey applies the profile; the built-in display hotkey
      toggles it; emergency reset works.
- [ ] **[user]** With key interception on, the brightness keys on the built-in keyboard
      change the LG's brightness when the cursor is on it, and the built-in display's — when it is on the built-in one.
- [ ] **[user]** The OSD appears on the right display.
- [ ] After a rebuild, the Accessibility permission persists (signed with a Personal Team).

## Gotchas

- With ad-hoc signing, every build is a "new" app for TCC: the permission is reset.
  If `Local.xcconfig` is missing — warn in the settings UI.
- A tap with `.defaultTap` blocks events until the callback returns: no synchronous DDC.
- On some keyboards (external, non-Apple) brightness arrives as F14/F15 — those are
  ordinary hotkeys; the user assigns them themselves.
