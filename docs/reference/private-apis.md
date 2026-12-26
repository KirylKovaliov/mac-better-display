# Private and undocumented APIs

All functions below are loaded at runtime via `dlopen` + `dlsym`. No `@_silgen_name`,
no bridging headers declaring private functions, no linking against private frameworks:
if a symbol is missing, we must find out about it without crashing.

Symbol availability on macOS 27.3 has been verified, see `hardware.md`. Signatures were
taken from open-source projects (MonitorControl, m1ddc, DisableMonitor, displayplacer)
and are not guaranteed by Apple. Whenever behavior diverges, record the finding here.

## Loader

`Packages/DisplayCore/Sources/DisplayCore/Support/PrivateSymbols.swift`:

```swift
import Darwin

enum PrivateLibrary: String {
    case skyLight        = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
    case displayServices = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
    case coreDisplay     = "/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay"
    case ioKit           = "/System/Library/Frameworks/IOKit.framework/IOKit"

    /// macOS 27 moved CoreDisplay from PrivateFrameworks to the public directory; on
    /// older systems the old path is kept as a fallback. Record what is found here.
    var alternatePaths: [String] {
        switch self {
        case .coreDisplay: ["/System/Library/PrivateFrameworks/CoreDisplay.framework/CoreDisplay"]
        default: []
        }
    }
}

public protocol SymbolResolver: Sendable {
    func resolve(_ name: String, in library: PrivateLibrary) -> UnsafeMutableRawPointer?
}

/// Production resolver. dlopen handles are never closed: the libraries are system ones.
public struct DlsymResolver: SymbolResolver {
    public init() {}
    public func resolve(_ name: String, in library: PrivateLibrary) -> UnsafeMutableRawPointer? {
        for path in [library.rawValue] + library.alternatePaths {
            if let handle = dlopen(path, RTLD_LAZY | RTLD_LOCAL), let sym = dlsym(handle, name) {
                return sym
            }
        }
        Log.privateAPI.error("Missing symbol \(name, privacy: .public) in \(library.rawValue, privacy: .public)")
        return nil
    }
}

extension SymbolResolver {
    func load<T>(_ name: String, from library: PrivateLibrary, as type: T.Type) -> T? {
        resolve(name, in: library).map { unsafeBitCast($0, to: type) }
    }
}
```

- Every service that uses private APIs receives a `SymbolResolver` in its initializer
  (default `DlsymResolver()`) and loads its functions once, in `init`, into stored
  properties. No global `static let`: otherwise a test could not substitute the loading.
- Tests pass a resolver that returns `nil` (or only some of the symbols) and verify that
  the feature is unavailable while the app keeps working.
- Each group of functions has an `isAvailable`, based on which the UI hides the feature
  and writes the reason into diagnostics.

## SkyLight: enabling and disabling a display

```swift
typealias CGSConfigureDisplayEnabledFn =
    @convention(c) (CGDisplayConfigRef?, CGDirectDisplayID, Bool) -> CGError
// resolver.load("CGSConfigureDisplayEnabled", from: .skyLight, as: CGSConfigureDisplayEnabledFn.self)
```

Usage: inside a CoreGraphics transaction.

```swift
var config: CGDisplayConfigRef?
guard CGBeginDisplayConfiguration(&config) == .success else { throw … }
let err = configureEnabled(config, displayID, false)
guard err == .success else { CGCancelDisplayConfiguration(config); throw … }
CGCompleteDisplayConfiguration(config, .forSession)   // NOT .permanently
```

Known behavior (verified by the phase 3 spikes, 2026-12-22, details in `hardware.md`):

- A disabled display disappears from `CGGetActiveDisplayList` **and from**
  `CGGetOnlineDisplayList` (exception — when it is left as the only display: it stays in
  the online list, but dark). That is why we store the IDs of disabled displays and their
  `DisplayIdentity` ourselves (in memory and in `UserDefaults`), otherwise there would be
  nothing to re-enable.
- To turn it back on — the same call with `true`: the ID is preserved, the mode is the
  previous one, and mirroring is restored by the system on its own. `CGSGetDisplayList` /
  `SLSGetDisplayList` (signature
  `@convention(c) (UInt32, UnsafeMutablePointer<CGDirectDisplayID>?, UnsafeMutablePointer<UInt32>?) -> CGError`)
  turned out unnecessary; keep it as a fallback in case the behavior changes.
- **An inactive mirroring participant can be disabled without removing the mirroring** —
  only it blanks; the set and the mirror are restored when it is turned back on (S1).
  Removing the mirroring
  (`CGConfigureDisplayMirrorOfDisplay(config, id, kCGNullDirectDisplay)`) in a separate
  transaction is needed only when disabling the **active** master of the set (unverified —
  do not remove by default; after removal macOS reassigns the main display itself).
- The main display can also be turned off: `main` moves to another active display
  automatically, and moves back on return (S2). We keep an explicit `makeMain` to choose
  which display becomes the main one.
- **`CGDisplaySetDisplayMain` does not exist on macOS 27 (arm64)** — probed with `dlsym`
  against CoreGraphics and with `dyld_info -exports` against CoreGraphics and SkyLight
  (2026-12-26); the SkyLight candidates (`CGSSetMainDisplayID`, `SLSSetMainDisplayID`,
  `CGSConfigureDisplayMain`, `CGSAssignMainDisplay`) are absent too. `DisplaySystem.setMain`
  still tries to load it (from CoreGraphics, then SkyLight) and returns `.notImplemented`
  when it is missing: the applier logs and skips the promotion — macOS promotes another
  display itself when the main one goes off, so this degrades, it does not break.
- Sleep/wake does not reset the disabled state; **if no external displays are left, macOS
  does not turn the built-in display back on itself** — hence `reenableOnQuit` on by
  default and the watchdog.
- A closed lid already "disables" the built-in display at the system level: in that state
  our disabling is unnecessary and is not applied.

## DisplayServices: built-in display brightness

```swift
typealias DSGetBrightnessFn       = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
typealias DSSetBrightnessFn       = @convention(c) (CGDirectDisplayID, Float) -> Int32
typealias DSCanChangeBrightnessFn = @convention(c) (CGDirectDisplayID) -> Bool
```

- Return value `0` means success. Brightness is 0.0…1.0.
- Works for the built-in display and for Apple displays (Studio Display, Pro Display XDR).
  For all others `CanChangeBrightness` returns `false`.
- `DisplayServicesBrightnessChanged` is **absent** on macOS 27.3. To track changes of the
  built-in display brightness (syncing external displays with the built-in one),
  poll `GetBrightness` once per second, only when synchronization is enabled.
- Brightness 0.0 does not fully blank the backlight of the built-in display on all models.
  That is acceptable for the "disable" fallback: the display mirrors the external one.

## CoreDisplay: display information dictionary

```swift
typealias CDCreateInfoDictionaryFn = @convention(c) (CGDirectDisplayID) -> Unmanaged<CFDictionary>?
// the result follows the Create rule: takeRetainedValue()
```

Useful keys (verified, see `hardware.md`): `IODisplayLocation` (the framebuffer's path in
IORegistry), `kCGDisplayUUID`, `DisplayVendorID`, `DisplayProductID`, `DisplaySerialNumber`,
`DisplayYearManufacture`, `DisplayWeekManufacture`, `DisplayProductName` (a dictionary of
localizations), `kDisplayTransportType`, `kCGDisplayIsVirtualDevice`, `kCGDisplayIsAirPlay`.

Finding (macOS 27.3): the framework has moved — the file lives in
`/System/Library/Frameworks/CoreDisplay.framework/`, `dlopen` no longer opens the old path
in `PrivateFrameworks` (`not in dyld cache`), so `.coreDisplay` has two paths
in `PrivateLibrary.alternatePaths`. `IOService:/…/IOMobileFramebufferShim` from
`IODisplayLocation` resolves via `IORegistryEntryFromPath` without options.

## IOKit: IOAVService (DDC on Apple Silicon)

The functions are exported from IOKit but are not declared in the headers.

```swift
typealias IOAVServiceCreateWithServiceFn =
    @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?          // Create rule
typealias IOAVServiceReadI2CFn =
    @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    // (service, chipAddress, offset, outputBuffer, outputBufferSize)
typealias IOAVServiceWriteI2CFn =
    @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeRawPointer, UInt32) -> IOReturn
    // (service, chipAddress, dataAddress, inputBuffer, inputBufferSize)
```

Finding (macOS 27.3, 2026-12-26): `IOAVServiceStartSession` is **not** exported from
IOKit — and is not needed: reads and writes on a freshly created service work without it
(phase 1 fixtures were captured exactly this way). Do not try to load it: the resolver
logs a missing symbol as an error, and two fake errors per launch pollute the console.

Protocol details and service-to-display matching: `ddc.md`.

## IOKit: lid (clamshell) notifications

`LidSource` subscribes with `IOServiceAddInterestNotification(kIOGeneralInterest)` on
`IOPMrootDomain`. Findings (macOS 27.3, 2026-12-26):

- `kIOPMMessageClamshellStateChange` **does not exist in the SDK** (not in
  `IOPMLib.h`, not exported). There is no message constant to filter on, so the source
  re-reads `AppleClamshellState` from `IOPMrootDomain` on *every* interest message and
  emits only when the value actually flipped; hub snapshots reconcile a missed edge.
- Swift imports the interest callback **without** the C `target` argument:
  `(refcon, service, messageType, messageArgument)`.
- There is no `IOServiceRemoveInterestNotification` in scope: the token is an
  `io_object_t`, `IOObjectRelease(token)` removes the subscription.
- Feeding `IONotificationPortGetRunLoopSource` to `CFRunLoopGetMain()` lets the C
  callback use `MainActor.assumeIsolated`.

## Public APIs that are easy to mistake for private ones

- `CGDisplayCreateUUIDFromDisplayID` — public, declared in ColorSync
  (`import ColorSync`), no such symbol in CoreGraphics.
- `CGDisplayModeGetIOFlags` — public; flags `kDisplayModeNativeFlag = 0x0200_0000`,
  `kDisplayModeDefaultFlag = 0x0000_0004` (IOKit graphics types). Used to mark the native
  and the recommended modes.
- `IORegistryEntryCreateCFProperty`, `IOServiceMatching("DCPAVServiceProxy")` — public.

## Signing and hardened runtime

Apple's private frameworks are signed by Apple, so `dlopen` passes library validation
even with a hardened runtime. The hardened runtime is turned off in the project (no
notarization needed), but enabling it must not break loading. The sandbox is
incompatible with these APIs: do not enable it.
