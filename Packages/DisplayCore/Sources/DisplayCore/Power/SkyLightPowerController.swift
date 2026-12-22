import CoreGraphics
import Foundation

/// Main power path: `CGSConfigureDisplayEnabled` inside a CG transaction
/// (docs/reference/private-apis.md, «SkyLight: включение и выключение дисплея»).
/// Spike findings that shaped the sequence (hardware.md, 2026-12-22): an inactive mirror
/// member disables directly and the mirror comes back by itself; disabling the *main*
/// display works but macOS picks the new main — we promote our own candidate first via
/// `ArrangementMath.makeMain` so the choice is controlled.
@MainActor
public final class SkyLightPowerController: PowerControlling {
    private let system: any DisplaySystem
    private let control: SkyLightDisplayControl

    public init(system: any DisplaySystem, resolver: SymbolResolver = DlsymResolver()) {
        self.system = system
        self.control = SkyLightDisplayControl(resolver: resolver)
    }

    /// Test seam: pre-baked SkyLight symbol.
    init(system: any DisplaySystem, control: SkyLightDisplayControl) {
        self.system = system
        self.control = control
    }

    public var isAvailable: Bool { control.isAvailable }
    public var method: PowerMethod { .skyLight }

    public func setEnabled(_ enabled: Bool, display: DisplayState, in snapshot: SystemSnapshot,
                           saved: DisabledDisplayRecord?) throws {
        guard control.isAvailable else { throw PowerControllerError.methodUnavailable }

        if enabled {
            // Spikes kept the CG id across our own disable/enable cycles; re-plugs are
            // reconciled by identity in `DisabledDisplaysStore.reconcile(with:)`.
            try inTransaction { try $0.setEnabled(true, for: display.id) }
            return
        }

        if display.isMain, let candidate = Self.mainCandidate(for: display, in: snapshot) {
            try promote(candidate, over: display, in: snapshot)
        }
        // Disabling the active master of a mirror set takes its members down with it;
        // drop that mirroring first (hardware.md: inactive members disable directly, so
        // only members mirroring *this* display need the un-mirror).
        let members = snapshot.displays.filter { $0.mirrorOf == display.id && $0.id != display.id }
        if !members.isEmpty {
            try inTransaction { transaction in
                for member in members { try transaction.setMirror(of: member.id, source: nil) }
            }
        }
        try inTransaction { try $0.setEnabled(false, for: display.id) }
    }

    public func decorate(_ record: inout DisabledDisplayRecord, for display: DisplayState) {}

    /// Prefer a lit external, then any other lit display.
    static func mainCandidate(for display: DisplayState,
                              in snapshot: SystemSnapshot) -> CGDirectDisplayID? {
        let others = snapshot.displays.filter {
            $0.id != display.id && $0.powerState == .on && $0.isActive
        }
        return (others.first { !$0.identity.isBuiltin } ?? others.first)?.id
    }

    /// Re-anchor CG coordinates to `candidate` (the main display sits at (0, 0)) before
    /// the current main disappears. Mirror slaves follow their master — repositioning
    /// them directly can fail, so only active displays are moved.
    private func promote(_ candidate: CGDirectDisplayID, over display: DisplayState,
                         in snapshot: SystemSnapshot) throws {
        let movable = snapshot.displays.filter {
            $0.id != display.id && ($0.isActive || $0.id == candidate)
        }
        let frames = Dictionary(uniqueKeysWithValues: movable.map { ($0.id, $0.bounds) })
        let origins = ArrangementMath.makeMain(candidate, frames: frames)
        try inTransaction { transaction in
            // Sorted for a deterministic call order (tests assert the sequence).
            for id in origins.keys.sorted() { try transaction.setOrigin(origins[id]!, for: id) }
        }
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
