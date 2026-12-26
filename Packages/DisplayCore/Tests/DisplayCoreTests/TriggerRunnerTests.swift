import Foundation
import Testing

@testable import DisplayCore

@MainActor
private final class FakeTriggerApplier: ProfileApplying {
    var calls: [(Profile, ApplyReason)] = []
    func apply(_ profile: Profile, reason: ApplyReason) async throws -> ApplyReport {
        calls.append((profile, reason))
        return ApplyReport(profileID: profile.id)
    }
}

@MainActor
private final class FakeTriggerSnapshot: SnapshotProviding {
    var snapshotValue = SystemSnapshot(displays: [])
    var currentSnapshot: SystemSnapshot { snapshotValue }
}

@Suite("TriggerRunner", .serialized)
@MainActor
struct TriggerRunnerTests {
    private func tempStore(_ name: String) -> ProfileStore {
        ProfileStore(fileURL: URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mbd.tests.triggers.\(name).json"))
    }

    private func settings(_ name: String) -> AppSettings {
        let suite = UserDefaults(suiteName: "mbd.tests.triggers.\(name)")!
        suite.removePersistentDomain(forName: "mbd.tests.triggers.\(name)")
        return AppSettings(defaults: suite)
    }

    private func waitUntil(_ timeout: Duration = .seconds(3),
                           _ condition: @MainActor () -> Bool) async {
        let deadline = ContinuousClock.now + timeout
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test("a rule event reaches the coordinator with the rule reason; a repeat is cooled down")
    func ruleFiringAndCooldown() async throws {
        let store = tempStore("rule")
        let profile = Profile(name: "Lid", autoApply: false, displays: [])
        #expect(store.save(profile: profile))
        #expect(store.save(rule: TriggerRule(event: .lidClosed, profileID: profile.id)))

        let applier = FakeTriggerApplier()
        let coordinator = ApplyCoordinator(applier: applier)
        let source = EventPublisher()
        let runner = TriggerRunner(coordinator: coordinator, store: store,
                                   snapshots: FakeTriggerSnapshot(),
                                   settings: settings("rule"), sources: [source])
        runner.start()
        defer { runner.stop() }

        source.send(.lidClosed)
        await waitUntil { applier.calls.count == 1 }
        #expect(applier.calls.first.map { kind($0.1) } == "rule")

        // Inside the 5 s cooldown the same rule must not fire again.
        source.send(.lidClosed)
        try await Task.sleep(for: .milliseconds(150))
        #expect(applier.calls.count == 1)
    }

    @Test("events inside the apply suppression window are dropped")
    func suppression() async throws {
        let store = tempStore("suppress")
        let profile = Profile(name: "Lid", autoApply: false, displays: [])
        #expect(store.save(profile: profile))
        #expect(store.save(rule: TriggerRule(event: .lidClosed, profileID: profile.id)))

        let applier = FakeTriggerApplier()
        let coordinator = ApplyCoordinator(applier: applier)
        let source = EventPublisher()
        let runner = TriggerRunner(coordinator: coordinator, store: store,
                                   snapshots: FakeTriggerSnapshot(),
                                   settings: settings("suppress"), sources: [source])
        runner.start()
        defer { runner.stop() }

        // Open the suppression window with an unrelated apply…
        _ = try await coordinator.apply(profile, reason: .manualMenu)
        #expect(coordinator.isSuppressed)
        source.send(.lidClosed)
        try await Task.sleep(for: .milliseconds(150))
        // …only the manual apply ran, the suppressed event was dropped.
        #expect(applier.calls.count == 1)
        #expect(applier.calls.first.map { kind($0.1) } == "manualMenu")
    }

    @Test("displaysReconfigured waits out the quiet delay, then auto-applies")
    func debounceAndAutoApply() async throws {
        let store = tempStore("debounce")
        let identity = DisplayIdentity(vendorID: 0x1E6D, productID: 30470, serialNumber: 111,
                                       alphanumericSerial: nil, uuid: nil, isBuiltin: false,
                                       productName: "LG HDR 4K", manufactureYear: nil,
                                       manufactureWeek: nil, portHint: nil)
        let profile = Profile(name: "Desk", autoApply: true,
                              displays: [DisplayConfig(identity: identity, enabled: true)])
        #expect(store.save(profile: profile))

        let snapshot = FakeTriggerSnapshot()
        snapshot.snapshotValue = SystemSnapshot(displays: [
            DisplayState(id: 0x2, identity: identity, isOnline: true, isActive: true,
                         powerState: .on, isMain: true, mirrorOf: nil,
                         bounds: .zero, rotation: 0, currentMode: nil, availableModes: []),
        ])

        let applier = FakeTriggerApplier()
        let coordinator = ApplyCoordinator(applier: applier)
        let source = EventPublisher()
        let env = settings("debounce")
        env.set(0.2, forKey: AppSettings.Key.autoApplyDelaySeconds)
        let runner = TriggerRunner(coordinator: coordinator, store: store,
                                   snapshots: snapshot, settings: env, sources: [source])
        runner.start()
        defer { runner.stop() }

        source.send(.displaysReconfigured)
        try await Task.sleep(for: .milliseconds(50))
        #expect(applier.calls.isEmpty)   // still inside the quiet period
        await waitUntil { !applier.calls.isEmpty }
        #expect(applier.calls.count == 1)
        #expect(applier.calls.first?.0.id == profile.id)
        #expect(applier.calls.first.map { kind($0.1) } == "autoApply")
    }
}

private func kind(_ reason: ApplyReason) -> String {
    switch reason {
    case .manualMenu: "manualMenu"
    case .hotkey: "hotkey"
    case .settings: "settings"
    case .rule: "rule"
    case .autoApply: "autoApply"
    case .launch: "launch"
    }
}
