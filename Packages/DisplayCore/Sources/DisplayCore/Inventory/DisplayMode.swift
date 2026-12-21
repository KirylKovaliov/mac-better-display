/// One display mode: pixel size, the "looks like" size and refresh rate.
///
/// A value type: `CGDisplayMode` is a CF object and never stored in the model
/// (docs/reference/data-model.md, «Снимок состояния»).
public struct DisplayMode: Codable, Hashable, Sendable {
    /// `CGDisplayModeGetIODisplayModeID`; only valid inside the current session.
    public var ioModeID: Int32
    /// Size in points (what the mode "looks like").
    public var width: Int
    public var height: Int
    /// Real size in pixels.
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var refreshRate: Double
    public var isUsableForDesktop: Bool
    /// `kDisplayModeNativeFlag`.
    public var isNative: Bool
    /// `kDisplayModeDefaultFlag` — the recommended mode.
    public var isDefault: Bool

    public var isHiDPI: Bool { pixelWidth > width }

    public init(ioModeID: Int32, width: Int, height: Int, pixelWidth: Int, pixelHeight: Int,
                refreshRate: Double, isUsableForDesktop: Bool, isNative: Bool, isDefault: Bool) {
        self.ioModeID = ioModeID
        self.width = width
        self.height = height
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.refreshRate = refreshRate
        self.isUsableForDesktop = isUsableForDesktop
        self.isNative = isNative
        self.isDefault = isDefault
    }
}

/// A mode reference stored in profiles: same as `DisplayMode` without the session-local
/// `ioModeID` (docs/reference/data-model.md, «Снимок состояния»).
public struct ModeSpec: Codable, Hashable, Sendable {
    public var width: Int
    public var height: Int
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var refreshRate: Double

    public init(width: Int, height: Int, pixelWidth: Int, pixelHeight: Int, refreshRate: Double) {
        self.width = width
        self.height = height
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.refreshRate = refreshRate
    }

    public init(mode: DisplayMode) {
        self.init(width: mode.width, height: mode.height, pixelWidth: mode.pixelWidth,
                  pixelHeight: mode.pixelHeight, refreshRate: mode.refreshRate)
    }

    /// Exact size match; refresh rate within ±0.5 Hz (docs/reference/data-model.md).
    public func matches(_ mode: DisplayMode) -> Bool {
        width == mode.width && height == mode.height
            && pixelWidth == mode.pixelWidth && pixelHeight == mode.pixelHeight
            && abs(refreshRate - mode.refreshRate) <= 0.5
    }
}
