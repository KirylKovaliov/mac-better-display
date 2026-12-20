import CoreGraphics

/// Снимок одного режима дисплея (без ссылки на CGDisplayMode, чтобы модель была Sendable).
struct DisplayModeInfo: Identifiable, Hashable, Sendable {
    /// IOKit-идентификатор режима: стабилен для данного дисплея.
    let id: Int32
    /// Размер в точках (то, что «выглядит как»).
    let width: Int
    let height: Int
    /// Реальный размер в пикселях.
    let pixelWidth: Int
    let pixelHeight: Int
    let refreshRate: Double
    let isUsableForDesktopGUI: Bool

    var isHiDPI: Bool { pixelWidth > width }

    var resolutionText: String { "\(width) × \(height)" }

    var refreshText: String {
        refreshRate > 0 ? String(format: "%g Гц", (refreshRate * 100).rounded() / 100) : "—"
    }
}

struct DisplayInfo: Identifiable, Sendable {
    let id: CGDirectDisplayID
    let name: String
    let isMain: Bool
    let isBuiltin: Bool
    let isActive: Bool
    /// Если дисплей зеркалит другой: ID дисплея-источника.
    let mirrorsDisplay: CGDirectDisplayID?
    let bounds: CGRect
    let rotation: Double
    let vendorID: UInt32
    let modelID: UInt32
    let currentMode: DisplayModeInfo?
    let modes: [DisplayModeInfo]
}
