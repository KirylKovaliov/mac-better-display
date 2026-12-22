# DisplayCore internal protocols and types

A reference for the types that phases refer to. The data model (identity, snapshot,
profile, rules) lives in `data-model.md`. This file covers the seams between components.
The signatures are a guide: names and fields may be refined, but the meaning and the
owner must stay.

## The strings rule

DisplayCore does not build user-facing strings. It returns data (`productName` from
IORegistry, `isBuiltin`, error enums), and the app turns it into text via the
String Catalog. This applies to display names ("Built-in Display" / «Встроенный дисплей»),
default profile names, and error texts.

## System seams

```swift
/// Reading state and applying configuration through CoreGraphics.
@MainActor
public protocol DisplaySystem: AnyObject {
    func onlineDisplayIDs() -> [CGDirectDisplayID]
    func state(of id: CGDirectDisplayID) -> RawDisplayState?        // everything from CG + CoreDisplay + IORegistry
    func modes(of id: CGDirectDisplayID) -> [DisplayMode]
    func begin() throws -> ConfigurationTransaction
}

/// One CGBeginDisplayConfiguration … Complete/Cancel transaction.
@MainActor
public protocol ConfigurationTransaction: AnyObject {
    func setMode(_ mode: DisplayMode, for id: CGDirectDisplayID) throws
    func setOrigin(_ origin: Point, for id: CGDirectDisplayID) throws
    func setMirror(of id: CGDirectDisplayID, source: CGDirectDisplayID?) throws   // nil — remove the mirroring
    func setEnabled(_ enabled: Bool, for id: CGDirectDisplayID) throws            // SkyLight; throws if unavailable
    func commit(_ option: CGConfigureOption) throws
    func cancel()
}

/// Source of system events (lid, power, sleep, wake, launch).
@MainActor
public protocol EventSource: AnyObject {
    var events: AsyncStream<SystemEvent> { get }
}

public enum SystemEvent: Sendable, Equatable {
    case displaysReconfigured          // already after merging a burst (300 ms)
    case lidOpened, lidClosed
    case powerSourceChanged(PowerSource)
    case screensDidSleep, screensDidWake, systemDidWake
    case appLaunched
}
```

Production implementations: `CGDisplaySystem`, `CGConfigurationTransaction`,
`IOKitEventSource` (lid, power) and `WorkspaceEventSource` (sleep and wake; lives in
`App` because it uses `NSWorkspace`, and is passed into DisplayCore as an `EventSource`).
In tests — `FakeDisplaySystem` with mutable state and a call log.

## Private symbol loading

```swift
public protocol SymbolResolver: Sendable {
    func resolve(_ name: String, in library: PrivateLibrary) -> UnsafeMutableRawPointer?
}
public struct DlsymResolver: SymbolResolver { … }      // production, caches dlopen handles
```

Every service that uses private APIs receives a `SymbolResolver` in its initializer.
Tests pass a resolver that returns `nil` and verify that the feature is properly
unavailable. Details in `private-apis.md`.

## Snapshot distribution

`DisplayInventory` publishes snapshots through `SnapshotHub` — not through a single closure.

```swift
@MainActor
public final class SnapshotHub {
    public enum Priority: Int, Comparable { case safety = 0, hardware = 10, brightness = 20, automation = 100, ui = 1000 }
    public func subscribe(_ priority: Priority, _ handler: @escaping @MainActor (SnapshotChange) -> Void) -> SubscriptionToken
    func publish(_ change: SnapshotChange)            // calls subscribers in ascending priority order
}

public struct SnapshotChange: Sendable {
    public var previous: SystemSnapshot?
    public var current: SystemSnapshot
    public var displaySetChanged: Bool               // DisplaySetSignature changed
    public var causedByApply: Bool                   // in the ApplyCoordinator suppression window
}
```

Subscriber order:

| Priority | Subscriber | Why here |
|---|---|---|
| `safety` | `PowerWatchdog` | must turn the displays on before anything else |
| `hardware` | `DDCManager` (recreate channels), `GammaDimmer` (re-apply gamma) | |
| `brightness` | `BrightnessRouter` (capabilities, cache) | |
| `automation` | `TriggerEngine` via `ApplyCoordinator` | only after the hardware has been recomputed |
| `ui` | `AppModel` | |

## Display capabilities

`DisplayCapabilities` is computed by `BrightnessRouter` from `DDCManager` and
DisplayServices data and put into the snapshot via
`DisplayInventory.updateCapabilities(_:for:)` (without a new `displaysReconfigured`
event, but with publication to `SnapshotHub`).

```swift
public struct DisplayCapabilities: Sendable, Equatable {
    public var brightnessMethod: BrightnessMethod     // .ddc, .displayServices, .gamma, .none
    public var ddc: DDCSupport?                       // nil — no DDC or no match
    public var canDisable: Bool                       // PowerController available and the display is not the last one
}
public struct DDCSupport: Sendable, Equatable {
    public var brightness: DDCValue?, contrast: DDCValue?, volume: DDCValue?
    public var mute: Bool?
    public var inputSource: UInt16?                   // phase 9
}
```

## Modes

```swift
public struct ResolutionKey: Hashable, Sendable { public var width: Int; public var height: Int; public var isHiDPI: Bool }
public struct ResolutionGroup: Sendable, Identifiable {
    public var key: ResolutionKey
    public var modes: [DisplayMode]                   // by refresh rate, descending
    public var isNative: Bool, isDefault: Bool, isCurrent: Bool
}
```

## Change confirmation

`PendingChange` (phase 2) is the shared mechanism for any manual change with a revert:
mode, disabling a display, arrangement from settings, a profile from the menu or via a
hotkey.

```swift
@MainActor
public final class PendingChange {
    public private(set) static var current: PendingChange?   // active pending change; the panel observes it
    public init(description: ChangeDescription, displayToShowOn: CGDirectDisplayID,
                timeout: Duration, commit: @escaping @MainActor () throws -> Void,
                revert: @escaping @MainActor () throws -> Void)
    public func confirm()          // calls commit (e.g. re-applying with .permanently)
    public func reject()           // calls revert
    public func cancelWithoutRevert()  // stop waiting without actions (e.g. the display disappeared)
    public var remaining: Duration { get }
    public func waitForOutcome(limit: Duration = .seconds(5)) async -> Outcome
}
```

A panel in `App` observes the active `PendingChange`. At most one is active at a time;
a new manual change confirms the previous one first.

## Applying configuration

```swift
/// One CG transaction: mirrors, modes, coordinates.
public struct ConfigurationBatch: Sendable, Equatable {
    public var unmirror: [CGDirectDisplayID]
    public var mirror: [(display: CGDirectDisplayID, source: CGDirectDisplayID)]
    public var modes: [CGDirectDisplayID: ModeSpec]
    public var origins: [CGDirectDisplayID: Point]
}

/// Compares the snapshot against the profile's desired state.
public enum ProfileVerifier {
    public static func diff(profile: Profile, assignment: Assignment, snapshot: SystemSnapshot) -> [ProfileDeviation]
}

/// The single point through which all applications go (menu, hotkey, rule, auto-apply, settings).
@MainActor
public final class ApplyCoordinator {
    public private(set) var isApplying: Bool
    public func apply(_ profile: Profile, reason: ApplyReason) async throws -> ApplyReport
    public func isSuppressed(at date: Date) -> Bool     // true while applying and for 2 s after
}
public enum ApplyReason: Sendable { case manualMenu, hotkey, settings, rule(UUID), autoApply, launch }
```

`ApplyCoordinator` decides whether confirmation is needed: yes for `manualMenu`, `hotkey`,
`settings` if the plan changes modes or disables displays; no for `rule`, `autoApply`,
`launch` (their safety is ensured by `PowerGuard` and `PowerWatchdog`).

## Power

```swift
public enum PowerState: String, Codable, Sendable {
    case on
    case offSkyLight          // disabled via CGSConfigureDisplayEnabled
    case offMirrorDim         // fallback: mirror + brightness 0; active as far as the system is concerned
}

extension PowerState {
    /// The method that produced this state; `.on` → nil.
    public var method: PowerMethod? { get }
}

public enum PowerMethod: String, Codable, Sendable, CaseIterable {
    case auto, skyLight, mirrorDim
}

public enum PowerGuard {
    /// Pure check of the final state: at least one display is on and active.
    /// Plus the lid rule: the built-in display must not be disabled with the lid closed.
    public static func validate(final: [CGDirectDisplayID: PowerState], snapshot: SystemSnapshot) -> Result<Void, PowerError>
}

/// Implementations only execute; the caller checks safety before calling them.
public protocol PowerControlling: AnyObject {
    var isAvailable: Bool { get }
    var method: PowerMethod { get }        // never .auto
    func setEnabled(_ enabled: Bool, display: DisplayState, in snapshot: SystemSnapshot,
                    saved: DisabledDisplayRecord?) throws
    /// Fill in the restoration data (brightness) BEFORE executing.
    func decorate(_ record: inout DisabledDisplayRecord, for display: DisplayState)
}

/// The coordinator: method, guard, registry. The single entry point for power changes.
public final class PowerController {
    public enum Failure: Error, Equatable { case displayNotFound, noMethodAvailable,
                                             guardFailed(PowerError), operationFailed }
    public enum Unavailability: Equatable, Sendable { case noMethod, lidClosed, noOtherDisplay }
    public func resolvedMethod() -> PowerMethod?         // nil — no path available, the UI disables the toggle
    public func disablingUnavailable(for:in:) -> Unavailability?   // reason for the tooltip
    @discardableResult
    public func setEnabled(_ enabled: Bool, displayID: CGDirectDisplayID,
                           in: SystemSnapshot) -> Result<Void, Failure>
    @discardableResult public func rescueEnable(in: SystemSnapshot) -> Bool  // watchdog: built-in first
    public func reenableAll(in: SystemSnapshot)          // quit / emergency reset
}

/// Registry of displays disabled by us (survives restart, keyed by DisplayIdentity).
public protocol DisabledDisplayRegistry: AnyObject {
    var records: [DisabledDisplayRecord] { get }
    func record(for id: CGDirectDisplayID) -> DisabledDisplayRecord?
    func record(matching identity: DisplayIdentity) -> DisabledDisplayRecord?
    func add(_ record: DisabledDisplayRecord)
    @discardableResult func remove(identity: DisplayIdentity) -> DisabledDisplayRecord?
    func removeAll()
    func updateDisplayID(_ id: CGDirectDisplayID, for identity: DisplayIdentity)
    /// Drop records that the system has undone (reboot, mirror that moved away).
    func reconcile(with snapshot: SystemSnapshot)
}
// Implementation: DisabledDisplaysStore (UserDefaults). Synthetic DisplayState — init(disabledRecord:).

public final class PowerWatchdog {
    public init(hub:controller:registry:settings:refresh:)   // subscribes at .safety, first
    public func start(); public func stop()
    public func systemDidWake()      // the app calls this on NSWorkspace.didWakeNotification
}

public enum EmergencyReset {
    public static func execute(controller: PowerController, modes: ModeController?,
                               snapshot: SystemSnapshot)
}
```

`PowerGuard` performs nothing: the main-display switch before disabling is planned by
`SkyLightPowerController` via `ArrangementMath.makeMain` (the candidate is an external
display; mirroring followers are skipped). The watchdog does no debouncing of its own:
`DisplayInventory` already merges bursts of CG callbacks into one update per 300 ms.

## Geometry

```swift
public struct Point: Codable, Hashable, Sendable { public var x: Double; public var y: Double }   // CG coordinates, in points
public struct Size: Codable, Hashable, Sendable { public var width: Double; public var height: Double }

public enum ArrangementMath {
    public static func normalize(_ frames: [CGDirectDisplayID: CGRect], main: CGDirectDisplayID) -> [CGDirectDisplayID: Point]
    public static func makeMain(_ id: CGDirectDisplayID, frames: [CGDirectDisplayID: CGRect]) -> [CGDirectDisplayID: Point]
    public static func layout(relativeOrigins: [CGDirectDisplayID: Point], sizes: [CGDirectDisplayID: Size],
                              main: CGDirectDisplayID) -> [CGDirectDisplayID: Point]    // phase 5
    public static func snap(_ frame: CGRect, to others: [CGRect], threshold: Double) -> CGRect   // phase 7
    public static func resolveOverlaps(_ frames: [CGDirectDisplayID: CGRect], fixed: CGDirectDisplayID) -> [CGDirectDisplayID: CGRect]
}
```

`CGPoint` and `CGSize` are not used in persisted models: their `Codable` encodes an
array `[x, y]`, not an object.
