import CoreGraphics
import Foundation

/// Panel brightness seam used by the fallback power path; `DisplayServicesBrightness`
/// is the production conformance, tests substitute a fake.
public protocol PanelBrightness: Sendable {
    var isAvailable: Bool { get }
    func brightness(for id: CGDirectDisplayID) -> Float?
    @discardableResult func setBrightness(_ value: Float, for id: CGDirectDisplayID) -> Bool
    /// False for panels this API cannot control (third-party monitors answer no).
    func canChangeBrightness(for id: CGDirectDisplayID) -> Bool
}

extension DisplayServicesBrightness: PanelBrightness {}

/// Fallback power path (docs/phases/03-builtin-power.md, task 3.1): mirror the display
/// onto a lit external and dim its panel to zero brightness. The display stays in the
/// CG lists (as a mirror member), so the store and guard treat `PowerState.offMirrorDim`
/// as off regardless of what the system reports.
@MainActor
public final class MirrorDimPowerController: PowerControlling {
    private let system: any DisplaySystem
    private let brightness: any PanelBrightness

    public init(system: any DisplaySystem, resolver: SymbolResolver = DlsymResolver()) {
        self.system = system
        self.brightness = DisplayServicesBrightness(resolver: resolver)
    }

    /// For tests and injection of the brightness seam.
    public init(system: any DisplaySystem, brightness: any PanelBrightness) {
        self.system = system
        self.brightness = brightness
    }

    public var isAvailable: Bool { brightness.isAvailable }
    public var method: PowerMethod { .mirrorDim }

    public func setEnabled(_ enabled: Bool, display: DisplayState, in snapshot: SystemSnapshot,
                           saved: DisabledDisplayRecord?) throws {
        guard brightness.isAvailable else { throw PowerControllerError.methodUnavailable }

        if enabled {
            // Restore the mirror the display had before we touched it (nil drops ours).
            let sourceID = saved?.savedMirrorSource.flatMap { identity in
                snapshot.displays.first { $0.identity == identity }?.id
            }
            try inTransaction { try $0.setMirror(of: display.id, source: sourceID) }
            let value = saved?.savedBrightness ?? 0.5
            if !brightness.setBrightness(Float(value), for: display.id) {
                Log.power.warning("mirrorDim: failed to restore brightness on 0x\(String(format: "%x", display.id), privacy: .public)")
            }
            return
        }

        guard let target = Self.mirrorTarget(for: display, in: snapshot) else {
            throw PowerControllerError.noMirrorTarget
        }
        try inTransaction { try $0.setMirror(of: display.id, source: target.id) }
        guard brightness.setBrightness(0, for: display.id) else {
            // Without dimming the fallback achieves nothing — undo the mirror.
            try? inTransaction { try $0.setMirror(of: display.id, source: display.mirrorOf) }
            throw PowerControllerError.methodUnavailable
        }
    }

    public func decorate(_ record: inout DisabledDisplayRecord, for display: DisplayState) {
        record.savedBrightness = brightness.brightness(for: display.id).map(Double.init)
    }

    /// Prefer the lit external that is currently main, then any lit external.
    static func mirrorTarget(for display: DisplayState,
                             in snapshot: SystemSnapshot) -> DisplayState? {
        let others = snapshot.displays.filter {
            $0.id != display.id && $0.powerState == .on && $0.isActive && !$0.identity.isBuiltin
        }
        return others.first { $0.isMain } ?? others.first
    }

    private func inTransaction(_ body: (any ConfigurationTransaction) throws -> Void) throws {
        let transaction = try system.begin()
        do {
            try body(transaction)
            try transaction.commit(.forSession)
        } catch {
            transaction.cancel()
            throw error
        }
    }
}
