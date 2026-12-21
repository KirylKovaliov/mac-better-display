import CoreGraphics
import Foundation

/// One display in the snapshot (docs/reference/data-model.md, «Снимок состояния»).
public struct DisplayState: Sendable, Equatable, Identifiable {
    public var id: CGDirectDisplayID
    public var identity: DisplayIdentity
    public var isOnline: Bool
    public var isActive: Bool
    public var powerState: PowerState
    public var isMain: Bool
    /// `CGDisplayMirrorsDisplay`: the display this one mirrors, nil when standalone.
    public var mirrorOf: CGDirectDisplayID?
    /// `CGDisplayBounds`, global point coordinates. Not persisted.
    public var bounds: CGRect
    public var rotation: Double
    public var currentMode: DisplayMode?
    public var availableModes: [DisplayMode]
    public var capabilities: DisplayCapabilities

    public init(id: CGDirectDisplayID, identity: DisplayIdentity, isOnline: Bool, isActive: Bool,
                powerState: PowerState = .on, isMain: Bool, mirrorOf: CGDirectDisplayID?,
                bounds: CGRect, rotation: Double, currentMode: DisplayMode?,
                availableModes: [DisplayMode], capabilities: DisplayCapabilities = DisplayCapabilities()) {
        self.id = id
        self.identity = identity
        self.isOnline = isOnline
        self.isActive = isActive
        self.powerState = powerState
        self.isMain = isMain
        self.mirrorOf = mirrorOf
        self.bounds = bounds
        self.rotation = rotation
        self.currentMode = currentMode
        self.availableModes = availableModes
        self.capabilities = capabilities
    }
}

/// Everything the app knows about the display hardware at one moment.
public struct SystemSnapshot: Sendable, Equatable {
    public var displays: [DisplayState]
    public var lidClosed: Bool
    public var powerSource: PowerSource
    public var capturedAt: Date

    public init(displays: [DisplayState] = [], lidClosed: Bool = false,
                powerSource: PowerSource = .ac, capturedAt: Date = .now) {
        self.displays = displays
        self.lidClosed = lidClosed
        self.powerSource = powerSource
        self.capturedAt = capturedAt
    }

    public static let empty = SystemSnapshot()

    public func display(_ id: CGDirectDisplayID) -> DisplayState? {
        displays.first { $0.id == id }
    }

    public var mainDisplay: DisplayState? {
        displays.first { $0.isMain }
    }

    /// Copy without serials, for diagnostics export (menu «Скопировать диагностику»).
    public func redacted() -> SystemSnapshot {
        var copy = self
        copy.displays = displays.map { state in
            var state = state
            state.identity.serialNumber = nil
            state.identity.alphanumericSerial = nil
            return state
        }
        return copy
    }
}

/// Sorted identity keys of the *connected* display set (docs/reference/data-model.md,
/// «Подпись набора дисплеев»): built-in always in, displays we disabled still in
/// (added in phase 3 with `PowerState != .on`), mirrored displays in.
/// Changing mirroring or our own power toggles therefore does not change the signature.
public struct DisplaySetSignature: Sendable, Equatable, CustomStringConvertible {
    public var keys: [String]

    public init(snapshot: SystemSnapshot) {
        keys = snapshot.displays.map(\.identity.key).sorted()
    }

    public var description: String { keys.joined(separator: ", ") }
}
