import Foundation

/// Wires the event sources to the engine and the coordinator
/// (docs/phases/05 §5.7). Everything timing-related that the pure engine cannot
/// own lives here:
///
/// * `displaysReconfigured` is debounced by `autoApplyDelaySeconds` (1.5 s default)
///   so macOS finishes its own reconfiguration first;
/// * events during an apply and inside its suppression tail are dropped;
/// * firings are recorded per cooldown key — the same rule no more than once in
///   `ruleCooldown` (5 s default).
@MainActor
public final class TriggerRunner {
    private let coordinator: ApplyCoordinator
    private let store: ProfileStore
    private let snapshots: any SnapshotProviding
    private let settings: AppSettings
    private let sources: [any EventSource]

    private var lastFiredAt: [UUID: Date] = [:]
    private var consumers: [Task<Void, Never>] = []
    private var debounceTask: Task<Void, Never>?

    public init(coordinator: ApplyCoordinator, store: ProfileStore,
                snapshots: any SnapshotProviding, settings: AppSettings = AppSettings(),
                sources: [any EventSource]) {
        self.coordinator = coordinator
        self.store = store
        self.snapshots = snapshots
        self.settings = settings
        self.sources = sources
    }

    /// One consumer task per source; returns immediately.
    public func start() {
        guard consumers.isEmpty else { return }
        for source in sources {
            let events = source.events
            consumers.append(Task { [weak self] in
                for await event in events {
                    await self?.handle(event)
                }
            })
        }
    }

    public func stop() {
        debounceTask?.cancel()
        debounceTask = nil
        for consumer in consumers { consumer.cancel() }
        consumers = []
    }

    // MARK: - Pipeline

    private func handle(_ event: SystemEvent) async {
        guard event.triggerEvent != nil else { return }
        guard !coordinator.isApplying, !coordinator.isSuppressed else {
            Log.triggers.debug("event \(String(describing: event), privacy: .public) ignored: apply in progress or suppressed")
            return
        }
        if event == .displaysReconfigured {
            // Restart the quiet-period timer on every set change.
            debounceTask?.cancel()
            let delay = settings.double(forKey: AppSettings.Key.autoApplyDelaySeconds,
                                        default: 1.5)
            debounceTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                await self?.evaluate(event)
            }
        } else {
            await evaluate(event)
        }
    }

    private func evaluate(_ event: SystemEvent) async {
        // The state may have moved while the debounce was running.
        guard !coordinator.isApplying, !coordinator.isSuppressed else { return }
        let input = TriggerEngine.Input(
            event: event,
            snapshot: snapshots.currentSnapshot,
            profiles: store.profiles,
            rules: store.rules,
            autoApplyEnabled: settings.bool(forKey: AppSettings.Key.autoApplyEnabled,
                                            default: true),
            lastAppliedProfileID: coordinator.lastAppliedProfileID,
            lastFiredAt: lastFiredAt
        )
        switch TriggerEngine.decide(input) {
        case .apply(let profileID, let reason, let cooldownKey):
            guard let profile = store.profile(profileID) else { return }
            lastFiredAt[cooldownKey] = .now
            do {
                _ = try await coordinator.apply(profile, reason: reason)
            } catch {
                // `ApplyCoordinator` logged the reason; a failed trigger must not
                // kill the consumer loop.
            }
        case .skip(let reason):
            Log.triggers.debug("event \(String(describing: event), privacy: .public): \(String(describing: reason), privacy: .public)")
        }
    }
}
