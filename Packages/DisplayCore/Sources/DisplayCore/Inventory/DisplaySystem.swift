import CoreGraphics
import Foundation

/// Errors of the CoreGraphics/SkyLight seam. DisplayCore returns data, the app turns
/// cases into user text (docs/reference/core-api.md, «Правило про строки»).
public enum DisplaySystemError: Error, Equatable {
    case cgError(CGError)
    case skylightUnavailable
    case modeNotFound(displayID: CGDirectDisplayID, modeID: Int32)
    case transactionFinished
}

extension DisplaySystemError: CustomStringConvertible {
    /// `String(describing:)` of a `CGError` prints only the type name; error 1002 in a
    /// log is worth nothing, "invalidConnection (1002)" tells us the display id died.
    public var description: String {
        switch self {
        case .cgError(let error): "cgError(\(Self.cgErrorName(error.rawValue)) \(error.rawValue))"
        case .skylightUnavailable: "skylightUnavailable"
        case .modeNotFound(let displayID, let modeID):
            "modeNotFound(display 0x\(String(displayID, radix: 16)), mode \(modeID))"
        case .transactionFinished: "transactionFinished"
        }
    }

    private static func cgErrorName(_ code: Int32) -> String {
        switch code {
        case 0: "success"
        case 1000: "failure"
        case 1001: "illegalArgument"
        case 1002: "invalidConnection"
        case 1003: "invalidContext"
        case 1004: "cannotComplete"
        case 1006: "notImplemented"
        case 1007: "rangeCheck"
        case 1008: "typeCheck"
        case 1010: "invalidOperation"
        case 1011: "noneAvailable"
        default: "unknown"
        }
    }
}

/// Everything CG + CoreDisplay + IORegistry report about one display, before the
/// inventory folds it into a `DisplayState` (core-api.md «state(of)»).
public struct RawDisplayState: Sendable {
    public var id: CGDirectDisplayID
    public var isActive: Bool
    /// `CGDisplayIsAsleep`. Together with `isActive` it tells an idle-sleeping panel
    /// (asleep, cable in) from a ghost entry of an unplugged one (neither active nor
    /// asleep yet still online, hardware.md 2026-12-25). `CGDisplayIsConnected` no
    /// longer exists in the macOS 27 SDK, so this pair is the only link-state signal.
    public var isAsleep: Bool
    public var isMain: Bool
    public var isBuiltin: Bool
    public var mirrorOf: CGDirectDisplayID?
    public var bounds: CGRect
    public var rotation: Double
    public var vendorID: UInt32
    public var productID: UInt32
    public var serialNumber: UInt32
    public var coreDisplay: CoreDisplayInfo
    public var framebuffer: FramebufferInfo?
    public var currentMode: DisplayMode?

    public init(id: CGDirectDisplayID, isActive: Bool, isMain: Bool, isBuiltin: Bool,
                mirrorOf: CGDirectDisplayID?, bounds: CGRect, rotation: Double,
                vendorID: UInt32, productID: UInt32, serialNumber: UInt32,
                coreDisplay: CoreDisplayInfo, framebuffer: FramebufferInfo?, currentMode: DisplayMode?,
                isAsleep: Bool = false) {
        self.id = id
        self.isActive = isActive
        self.isMain = isMain
        self.isBuiltin = isBuiltin
        self.mirrorOf = mirrorOf
        self.bounds = bounds
        self.rotation = rotation
        self.vendorID = vendorID
        self.productID = productID
        self.serialNumber = serialNumber
        self.coreDisplay = coreDisplay
        self.framebuffer = framebuffer
        self.currentMode = currentMode
        self.isAsleep = isAsleep
    }
}

/// Reading display state and applying configuration through CoreGraphics
/// (docs/reference/core-api.md, «Системные швы»). Tests substitute a fake.
@MainActor
public protocol DisplaySystem: AnyObject {
    func onlineDisplayIDs() -> [CGDirectDisplayID]
    func state(of id: CGDirectDisplayID) -> RawDisplayState?
    func modes(of id: CGDirectDisplayID) -> [DisplayMode]
    func begin() throws -> any ConfigurationTransaction
    /// Promote a display to main (`CGDisplaySetDisplayMain`, removed on macOS 27);
    /// `.notImplemented` when the system offers no way — callers skip promotion.
    func setMain(_ id: CGDirectDisplayID) -> CGError
}

/// One `CGBeginDisplayConfiguration … Complete/Cancel` transaction.
@MainActor
public protocol ConfigurationTransaction: AnyObject {
    func setMode(_ mode: DisplayMode, for id: CGDirectDisplayID) throws
    func setOrigin(_ origin: Point, for id: CGDirectDisplayID) throws
    /// nil — drop mirroring.
    func setMirror(of id: CGDirectDisplayID, source: CGDirectDisplayID?) throws
    /// SkyLight; throws `.skylightUnavailable` when the symbol is missing.
    func setEnabled(_ enabled: Bool, for id: CGDirectDisplayID) throws
    func commit(_ option: CGConfigureOption) throws
    func cancel()
}

extension ConfigurationTransaction {
    /// Runs a `ConfigurationBatch` in the fixed order (docs/reference/core-api.md,
    /// «Applying configuration»): drop extra mirrors, assign the needed ones, set
    /// modes, then coordinates. Modes come as specs; `resolve` turns a spec into a
    /// concrete mode (from the display's catalog) — nil skips that mode. Does not
    /// commit.
    func apply(_ batch: ConfigurationBatch,
               modes resolve: (CGDirectDisplayID, ModeSpec) throws -> DisplayMode?) throws {
        for id in batch.unmirror {
            try setMirror(of: id, source: nil)
        }
        for pair in batch.mirror {
            try setMirror(of: pair.display, source: pair.source)
        }
        // Sorted so the transaction order is deterministic.
        for (id, spec) in batch.modes.sorted(by: { $0.key < $1.key }) {
            if let mode = try resolve(id, spec) {
                try setMode(mode, for: id)
            }
        }
        for (id, origin) in batch.origins.sorted(by: { $0.key < $1.key }) {
            try setOrigin(origin, for: id)
        }
    }
}
