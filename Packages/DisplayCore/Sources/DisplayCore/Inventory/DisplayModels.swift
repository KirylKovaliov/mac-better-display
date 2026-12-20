import CoreGraphics

/// Snapshot of one display mode (no `CGDisplayMode` reference so the model stays `Sendable`).
///
/// Starter code migrated from the initial scaffold; phase 1 refines it into the
/// `DisplayMode`/`DisplayState` model of docs/reference/data-model.md.
public struct DisplayModeInfo: Identifiable, Hashable, Sendable {
    /// IOKit mode id: stable for this display.
    public let id: Int32
    /// Size in points (what it "looks like").
    public let width: Int
    public let height: Int
    /// Real size in pixels.
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let refreshRate: Double
    public let isUsableForDesktopGUI: Bool

    public var isHiDPI: Bool { pixelWidth > width }

    public init(id: Int32, width: Int, height: Int, pixelWidth: Int, pixelHeight: Int,
                refreshRate: Double, isUsableForDesktopGUI: Bool) {
        self.id = id
        self.width = width
        self.height = height
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.refreshRate = refreshRate
        self.isUsableForDesktopGUI = isUsableForDesktopGUI
    }
}

/// Snapshot of one display.
///
/// No display name here: DisplayCore returns data only, the app composes display
/// names itself (docs/reference/core-api.md, «Правило про строки»).
public struct DisplayInfo: Identifiable, Sendable {
    public let id: CGDirectDisplayID
    public let isMain: Bool
    public let isBuiltin: Bool
    public let isActive: Bool
    /// If the display mirrors another one: id of the source display.
    public let mirrorsDisplay: CGDirectDisplayID?
    public let bounds: CGRect
    public let rotation: Double
    public let vendorID: UInt32
    public let modelID: UInt32
    public let currentMode: DisplayModeInfo?
    public let modes: [DisplayModeInfo]

    public init(id: CGDirectDisplayID, isMain: Bool, isBuiltin: Bool, isActive: Bool,
                mirrorsDisplay: CGDirectDisplayID?, bounds: CGRect, rotation: Double,
                vendorID: UInt32, modelID: UInt32, currentMode: DisplayModeInfo?,
                modes: [DisplayModeInfo]) {
        self.id = id
        self.isMain = isMain
        self.isBuiltin = isBuiltin
        self.isActive = isActive
        self.mirrorsDisplay = mirrorsDisplay
        self.bounds = bounds
        self.rotation = rotation
        self.vendorID = vendorID
        self.modelID = modelID
        self.currentMode = currentMode
        self.modes = modes
    }
}
