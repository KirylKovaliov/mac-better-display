import CoreGraphics
import Foundation

/// Executes power changes: picks the method, checks `PowerGuard` first, executes through
/// a `PowerControlling` implementation and keeps `DisabledDisplayRegistry` in sync
/// (docs/phases/03-builtin-power.md, tasks 3.1–3.3). The watchdog and the menu go
/// through this object; nothing else switches power.
@MainActor
public final class PowerController {
    public enum Failure: Error, Equatable {
        case displayNotFound
        case noMethodAvailable
        case guardFailed(PowerError)
        /// The system rejected the change; details are in the log.
        case operationFailed
    }

    /// Why the menu disables the toggle (docs/phases/03-builtin-power.md, task 3.7).
    public enum Unavailability: Equatable, Sendable {
        case noMethod
        case lidClosed
        case noOtherDisplay
    }

    private let settings: AppSettings
    private let registry: any DisabledDisplayRegistry
    private let skyLight: any PowerControlling
    private let mirrorDim: any PowerControlling

    public init(system: any DisplaySystem, settings: AppSettings = AppSettings(),
                registry: any DisabledDisplayRegistry = DisabledDisplaysStore(),
                resolver: SymbolResolver = DlsymResolver()) {
        self.settings = settings
        self.registry = registry
        self.skyLight = SkyLightPowerController(system: system, resolver: resolver)
        self.mirrorDim = MirrorDimPowerController(system: system, resolver: resolver)
    }

    /// Injection point for tests and for forcing a method.
    init(settings: AppSettings, registry: any DisabledDisplayRegistry,
         skyLight: any PowerControlling, mirrorDim: any PowerControlling) {
        self.settings = settings
        self.registry = registry
        self.skyLight = skyLight
        self.mirrorDim = mirrorDim
    }

    /// `auto` prefers SkyLight (spikes confirmed it, hardware.md); the configured method
    /// that reports `isAvailable == false` falls back per settings — never silently:
    /// `nil` means no path exists and the UI shows the toggle as unavailable.
    public func resolvedMethod() -> PowerMethod? {
        let configured = settings.string(forKey: AppSettings.Key.powerMethod)
            .flatMap(PowerMethod.init(rawValue:)) ?? .auto
        switch configured {
        case .auto:
            if skyLight.isAvailable { return .skyLight }
            return mirrorDim.isAvailable ? .mirrorDim : nil
        case .skyLight:
            return skyLight.isAvailable ? .skyLight : nil
        case .mirrorDim:
            return mirrorDim.isAvailable ? .mirrorDim : nil
        }
    }

    /// UI pre-check with a reason for the tooltip; `nil` means the toggle is active.
    public func disablingUnavailable(for display: DisplayState,
                                     in snapshot: SystemSnapshot) -> Unavailability? {
        guard resolvedMethod() != nil else { return .noMethod }
        if snapshot.lidClosed, display.identity.isBuiltin, display.powerState == .on {
            return .lidClosed
        }
        let hasOther = snapshot.displays.contains {
            $0.id != display.id && $0.isLit
        }
        return hasOther ? nil : .noOtherDisplay
    }

    @discardableResult
    public func setEnabled(_ enabled: Bool, displayID: CGDirectDisplayID,
                           in snapshot: SystemSnapshot) -> Result<Void, Failure> {
        enabled ? enable(displayID: displayID, in: snapshot)
                : disable(displayID: displayID, in: snapshot)
    }

    // MARK: - Disable

    private func disable(displayID: CGDirectDisplayID,
                         in snapshot: SystemSnapshot) -> Result<Void, Failure> {
        guard let display = snapshot.display(displayID) else {
            Log.power.error("disable: display 0x\(String(format: "%x", displayID), privacy: .public) not in snapshot")
            return .failure(.displayNotFound)
        }
        guard let method = resolvedMethod() else { return .failure(.noMethodAvailable) }
        let offState: PowerState = method == .skyLight ? .offSkyLight : .offMirrorDim

        var final = Dictionary(uniqueKeysWithValues: snapshot.displays.map { ($0.id, $0.powerState) })
        final[displayID] = offState
        if case .failure(let error) = PowerGuard.validate(final: final, snapshot: snapshot) {
            Log.power.info("disable refused by guard: \(String(describing: error), privacy: .public)")
            return .failure(.guardFailed(error))
        }

        let controller = controller(for: method)
        var record = DisabledDisplayRecord(identity: display.identity,
                                           lastDisplayID: display.id,
                                           method: offState,
                                           savedWasMain: display.isMain)
        record.savedMirrorSource = display.mirrorOf.flatMap { snapshot.display($0)?.identity }
        // Fill restore data while the display is still in its original state.
        controller.decorate(&record, for: display)

        do {
            try controller.setEnabled(false, display: display, in: snapshot, saved: nil)
        } catch {
            Log.power.error("disable via \(method.rawValue, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            return .failure(.operationFailed)
        }
        registry.add(record)
        Log.power.info("display 0x\(String(format: "%x", displayID), privacy: .public) turned off via \(method.rawValue, privacy: .public)")
        return .success(())
    }

    // MARK: - Enable

    private func enable(displayID: CGDirectDisplayID,
                        in snapshot: SystemSnapshot) -> Result<Void, Failure> {
        let record = registry.record(for: displayID)
            ?? snapshot.display(displayID).flatMap { registry.record(matching: $0.identity) }
        // Prefer a live display over the remembered id: after storms the old id can be
        // dead while the same EDID is back under a new one (a stale id made the first
        // rescue fail with a CG error, hardware.md 2026-12-25).
        guard let display = snapshot.display(displayID)
                ?? record.flatMap({ r in snapshot.displays.first { $0.identity == r.identity } })
                ?? record.map({ DisplayState(disabledRecord: $0) }) else {
            Log.power.error("enable: display 0x\(String(format: "%x", displayID), privacy: .public) unknown")
            return .failure(.displayNotFound)
        }
        let method = record?.method.method ?? resolvedMethod()
        guard let method else { return .failure(.noMethodAvailable) }

        do {
            try controller(for: method).setEnabled(true, display: display, in: snapshot, saved: record)
        } catch {
            Log.power.error("enable via \(method.rawValue, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            return .failure(.operationFailed)
        }
        if let identity = record?.identity ?? snapshot.display(displayID)?.identity {
            registry.remove(identity: identity)
        }
        Log.power.info("display 0x\(String(format: "%x", displayID), privacy: .public) turned back on")
        return .success(())
    }

    // MARK: - Bulk paths (watchdog, quit, emergency reset)

    /// Rescue switch for `PowerWatchdog`: enable the built-in record first, then any
    /// other; stops at the first success. Returns whether a display was enabled.
    /// With an empty registry — the system can carry a disable across sleep after the
    /// record was forgotten, and wake is exactly when the user then sits in the dark —
    /// fall back to the built-in itself: when nothing is lit, lighting it is right.
    @discardableResult
    public func rescueEnable(in snapshot: SystemSnapshot) -> Bool {
        let candidates = registry.records
        if let pick = candidates.first(where: { $0.identity.isBuiltin }) ?? candidates.first {
            if case .success = enable(displayID: pick.lastDisplayID, in: snapshot) { return true }
            return false
        }
        guard let builtin = snapshot.displays.first(where: { $0.identity.isBuiltin && !$0.isLit }),
              case .success = enable(displayID: builtin.id, in: snapshot)
        else { return false }
        return true
    }

    /// Quit and emergency reset: switch every remembered display back on
    /// (docs/phases/03-builtin-power.md, tasks 3.5–3.6). `enable` drops the record of
    /// each display it lit; a display that stayed off keeps its record. CG does not list
    /// a disabled display, so the record is the only way the next launch can show it and
    /// switch it on (hardware.md, 2027-01-01: clearing it lost the built-in).
    ///
    /// One retry only: a failing call can block for seconds, and this runs at quit.
    public func reenableAll(in snapshot: SystemSnapshot) {
        for record in registry.records {
            var result = enable(displayID: record.lastDisplayID, in: snapshot)
            if case .failure(.operationFailed) = result {
                result = enable(displayID: record.lastDisplayID, in: snapshot)
            }
            if case .failure(let error) = result {
                Log.power.error("reenable 0x\(String(format: "%x", record.lastDisplayID), privacy: .public) failed, keeping the record: \(String(describing: error), privacy: .public)")
            }
        }
    }

    // MARK: - Internals

    private func controller(for method: PowerMethod) -> any PowerControlling {
        switch method {
        case .auto: fatalError("`auto` never reaches controller selection")
        case .skyLight: skyLight
        case .mirrorDim: mirrorDim
        }
    }
}
