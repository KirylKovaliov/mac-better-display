import CoreGraphics
import Foundation

/// Subscribes to `SnapshotHub` at `.safety` priority — before every other consumer
/// (docs/phases/03-builtin-power.md, task 3.4). Two duties:
///
/// 1. **Rescue:** if no display is lit (on, active, connected) but we disabled one
///    ourselves, switch it back immediately — the user must not sit in the dark.
/// 2. **Wake reconciliation:** sleep does not reset our `.forSession` disable
///    (hardware.md, 2026-12-22), but it may; if the system brought a display back
///    while externals are still connected, re-apply the user's intent.
///
/// No extra debounce here: `DisplayInventory` already merges CG callback bursts into
/// one refresh per 300 ms quiet period before publishing, which satisfies both the
/// intermediate-snapshot pitfall and the ≤ 2 s rescue budget.
@MainActor
public final class PowerWatchdog {
    private let hub: SnapshotHub
    private let controller: PowerController
    private let registry: any DisabledDisplayRegistry
    private let settings: AppSettings
    /// The app injects: re-read the inventory and return the fresh snapshot
    /// (`reconcile(with:)` inside drops records the system invalidated).
    private let refresh: @MainActor () -> SystemSnapshot

    private var token: SubscriptionToken?
    /// Wake-time «something must be lit» retries (2026-12-27).
    private var wakeLitTask: Task<Void, Never>?
    /// In-flight rescue with retries (2026-12-25: one enable right after launch failed
    /// with a transient CG error while the same call a minute later succeeded).
    private var rescueTask: Task<Void, Never>?
    /// Re-entry lock for the whole rescue lifetime: the retry's `refresh()` publishes
    /// snapshots synchronously and we subscribe to them — without this lock one dark
    /// snapshot recursed `startRescue → refresh → publish → snapshotChanged → …`
    /// until the stack overflowed (crash 2026-12-26 13:59).
    private var isRescuing = false

    public init(hub: SnapshotHub, controller: PowerController,
                registry: any DisabledDisplayRegistry, settings: AppSettings = AppSettings(),
                refresh: @escaping @MainActor () -> SystemSnapshot) {
        self.hub = hub
        self.controller = controller
        self.registry = registry
        self.settings = settings
        self.refresh = refresh
    }

    public func start() {
        guard token == nil else { return }
        token = hub.subscribe(.safety) { [weak self] change in
            self?.snapshotChanged(change)
        }
    }

    public func stop() {
        token?.cancel()
        token = nil
        wakeLitTask?.cancel()
        wakeLitTask = nil
    }

    /// Called by the app on `NSWorkspace.didWakeNotification`.
    public func systemDidWake() {
        let intent = registry.records
        let snapshot = refresh()
        let lit = snapshot.displays.contains(where: \.isLit)
        Log.power.info("after wake: \(snapshot.displays.count, privacy: .public) displays, lit: \(lit, privacy: .public), records: \(intent.count, privacy: .public)")
        if settings.bool(forKey: AppSettings.Key.keepBuiltinOffAfterWake, default: true) {
            for record in intent {
                // Still off (record survived the reconcile) — nothing the system did to undo.
                guard registry.record(matching: record.identity) == nil else { continue }
                guard let display = snapshot.display(record.lastDisplayID), display.isActive else { continue }
                // Without a lit partner re-disabling would leave zero displays; the record
                // is already gone, so the display simply stays on.
                let hasLitPartner = snapshot.displays.contains {
                    $0.identity != record.identity && $0.isLit
                }
                guard hasLitPartner else { continue }
                Log.power.info("after wake: system re-enabled 0x\(String(format: "%x", record.lastDisplayID), privacy: .public), re-applying the off intent")
                _ = controller.setEnabled(false, displayID: record.lastDisplayID, in: snapshot)
            }
        }
        // The safety net for the user's scenario (2026-12-27): sleep with a disabled
        // built-in, pull the externals while asleep, wake up — CG can keep the panel
        // off and the registry may no longer remember why. Zero lit displays after
        // a wake is always wrong, records or not.
        if !wakeLitCheck(snapshot) { scheduleWakeRetries() }
    }

    /// One «something must be lit» check; true when there is nothing to do.
    /// Skipped with the lid closed — enabling the built-in behind a shut lid saves
    /// nobody, and clamshell users wake with externals attached.
    @discardableResult
    private func wakeLitCheck(_ snapshot: SystemSnapshot) -> Bool {
        guard !snapshot.lidClosed else { return true }
        guard !snapshot.displays.contains(where: \.isLit) else { return true }
        Log.power.warning("after wake: no lit display left, forcing one on")
        return controller.rescueEnable(in: snapshot)
    }

    private func scheduleWakeRetries() {
        wakeLitTask?.cancel()
        wakeLitTask = Task { [weak self] in
            guard let self else { return }
            for _ in 0 ..< 2 {
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled else { return }
                if self.wakeLitCheck(self.refresh()) { return }
            }
        }
    }

    // MARK: - Internals

    private func snapshotChanged(_ change: SnapshotChange) {
        // A sleeping panel (asleep, cable in) counts as lit: it wakes on a keypress,
        // forcing the built-in on at night would be noise. What must not count is a
        // ghost of an unplugged display (online, neither active nor asleep) or an
        // inactive mirror slave — `isLit` encodes exactly that (hardware.md 2026-12-25).
        let lit = change.current.displays.contains(where: \.isLit)
        guard !lit else { return }
        // A snapshot with zero lit displays that we did not cause is not our accident;
        // with nothing in the registry there is also nothing we could switch back on.
        guard !registry.records.isEmpty else { return }
        startRescue()
    }

    /// Enable a disabled display back, retrying a few times: a rescue must not give up
    /// on one transient `CGSConfigureDisplayEnabled` error (observed 2026-12-25 right
    /// after launch), and every second in the dark counts. Between attempts the fresh
    /// snapshot is re-checked — if something lit appeared, we are no longer needed.
    private func startRescue() {
        guard !isRescuing else { return }
        isRescuing = true
        Log.power.warning("watchdog: no lit display left, switching one back on")
        if controller.rescueEnable(in: refresh()) {
            isRescuing = false
            return
        }
        rescueTask = Task { [weak self] in
            guard let self else { return }
            var succeeded = false
            for _ in 2 ... 3 {
                try? await Task.sleep(for: .seconds(1))
                let fresh = self.refresh()
                if fresh.displays.contains(where: \.isLit) {
                    Log.power.info("watchdog: rescue cancelled, something is lit again")
                    succeeded = true
                    break
                }
                if self.controller.rescueEnable(in: fresh) {
                    succeeded = true
                    break
                }
                Log.power.warning("watchdog: rescue attempt failed")
            }
            if !succeeded {
                Log.power.error("watchdog: rescue enable failed")
            }
            self.rescueTask = nil
            self.isRescuing = false
        }
    }
}
