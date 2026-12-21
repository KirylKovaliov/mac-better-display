import CoreGraphics

/// Loads `CGSConfigureDisplayEnabled` once (docs/reference/private-apis.md,
/// «SkyLight: включение и выключение дисплея»). Internal: used by
/// `CGConfigurationTransaction.setEnabled`.
struct SkyLightDisplayControl: Sendable {
    /// Takes the open CoreGraphics transaction; a missing symbol disables power control.
    typealias ConfigureEnabledFn =
        @convention(c) (_ config: CGDisplayConfigRef?, _ displayID: CGDirectDisplayID, _ enabled: Bool) -> CGError

    let configureEnabled: ConfigureEnabledFn?

    init(resolver: SymbolResolver = DlsymResolver()) {
        configureEnabled = resolver.load("CGSConfigureDisplayEnabled", from: .skyLight,
                                         as: ConfigureEnabledFn.self)
    }

    var isAvailable: Bool { configureEnabled != nil }
}
