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

/// Everything CG + CoreDisplay + IORegistry report about one display, before the
/// inventory folds it into a `DisplayState` (core-api.md «state(of)»).
public struct RawDisplayState: Sendable {
    public var id: CGDirectDisplayID
    public var isActive: Bool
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
                coreDisplay: CoreDisplayInfo, framebuffer: FramebufferInfo?, currentMode: DisplayMode?) {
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
