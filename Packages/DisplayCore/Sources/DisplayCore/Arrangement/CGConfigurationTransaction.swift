import CoreGraphics

/// One open `CGBeginDisplayConfiguration … Complete/Cancel` transaction
/// (docs/reference/core-api.md, «Системные швы»).
@MainActor
final class CGConfigurationTransaction: ConfigurationTransaction {
    /// `CGDisplayConfigRef` is an `OpaquePointer` (non-Sendable), but `deinit` must read
    /// it to cancel an uncommitted transaction. Safe: instances are used from one actor.
    private struct ConfigHandle: @unchecked Sendable {
        let pointer: CGDisplayConfigRef
    }

    private var config: ConfigHandle?
    private let skyLight: SkyLightDisplayControl

    init(skyLight: SkyLightDisplayControl) throws {
        var config: CGDisplayConfigRef?
        let error = CGBeginDisplayConfiguration(&config)
        guard error == .success, let config else { throw DisplaySystemError.cgError(error) }
        self.config = ConfigHandle(pointer: config)
        self.skyLight = skyLight
    }

    private var active: CGDisplayConfigRef {
        get throws {
            guard let config else { throw DisplaySystemError.transactionFinished }
            return config.pointer
        }
    }

    func setMode(_ mode: DisplayMode, for id: CGDirectDisplayID) throws {
        guard let cgMode = CGDisplaySystem.cgMode(for: mode, of: id) else {
            throw DisplaySystemError.modeNotFound(displayID: id, modeID: mode.ioModeID)
        }
        let error = CGConfigureDisplayWithDisplayMode(try active, id, cgMode, nil)
        guard error == .success else { throw DisplaySystemError.cgError(error) }
    }

    func setOrigin(_ origin: Point, for id: CGDirectDisplayID) throws {
        let error = CGConfigureDisplayOrigin(try active, id, Int32(origin.x), Int32(origin.y))
        guard error == .success else { throw DisplaySystemError.cgError(error) }
    }

    func setMirror(of id: CGDirectDisplayID, source: CGDirectDisplayID?) throws {
        let error = CGConfigureDisplayMirrorOfDisplay(try active, id, source ?? kCGNullDirectDisplay)
        guard error == .success else { throw DisplaySystemError.cgError(error) }
    }

    func setEnabled(_ enabled: Bool, for id: CGDirectDisplayID) throws {
        guard let configureEnabled = skyLight.configureEnabled else {
            throw DisplaySystemError.skylightUnavailable
        }
        let error = configureEnabled(try active, id, enabled)
        guard error == .success else { throw DisplaySystemError.cgError(error) }
    }

    func commit(_ option: CGConfigureOption) throws {
        let config = try active
        self.config = nil
        let error = CGCompleteDisplayConfiguration(config, option)
        guard error == .success else { throw DisplaySystemError.cgError(error) }
    }

    func cancel() {
        guard let config else { return }
        self.config = nil
        CGCancelDisplayConfiguration(config.pointer)
    }

    deinit {
        // Forgetting to commit/cancel must not leak the configuration lock.
        if let config { CGCancelDisplayConfiguration(config.pointer) }
    }
}
