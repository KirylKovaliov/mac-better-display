import CoreGraphics

/// Loads `CGSConfigureDisplayEnabled` and `CGDisplaySetDisplayMain` once
/// (docs/reference/private-apis.md, «SkyLight: включение и выключение дисплея»).
/// Internal: used by `CGConfigurationTransaction.setEnabled` and
/// `CGDisplaySystem.setMain`.
struct SkyLightDisplayControl: Sendable {
    /// Takes the open CoreGraphics transaction; a missing symbol disables power control.
    typealias ConfigureEnabledFn =
        @convention(c) (_ config: CGDisplayConfigRef?, _ displayID: CGDirectDisplayID, _ enabled: Bool) -> CGError

    /// `CGDisplaySetDisplayMain` — undocumented, lived in CoreGraphics on older macOS;
    /// removed on macOS 27 (private-apis.md). nil disables main-display promotion.
    typealias SetMainDisplayFn =
        @convention(c) (_ displayID: CGDirectDisplayID, _ config: CGDisplayConfigRef?) -> CGError

    let configureEnabled: ConfigureEnabledFn?
    let setMainDisplay: SetMainDisplayFn?

    init(resolver: SymbolResolver = DlsymResolver()) {
        configureEnabled = resolver.load("CGSConfigureDisplayEnabled", from: .skyLight,
                                         as: ConfigureEnabledFn.self)
        setMainDisplay = resolver.load("CGDisplaySetDisplayMain", from: .coreGraphics,
                                       as: SetMainDisplayFn.self)
            ?? resolver.load("CGDisplaySetDisplayMain", from: .skyLight, as: SetMainDisplayFn.self)
    }

    /// Test seam: a pre-baked (or missing) symbol without touching dlopen.
    init(configureEnabled: ConfigureEnabledFn?, setMainDisplay: SetMainDisplayFn? = nil) {
        self.configureEnabled = configureEnabled
        self.setMainDisplay = setMainDisplay
    }

    var isAvailable: Bool { configureEnabled != nil }
}
