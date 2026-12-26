import CoreGraphics
import Foundation
import Testing

@testable import DisplayCore

// MARK: - Fakes

@MainActor
private final class FakeSnapshotProvider: SnapshotProviding {
    var snapshotValue: SystemSnapshot
    init(_ snapshot: SystemSnapshot) { snapshotValue = snapshot }
    var currentSnapshot: SystemSnapshot { snapshotValue }
}

@MainActor
private final class FakeWaiter: ReconfigurationWaiting {
    private(set) var waits = 0
    func waitUntilSettled(quiet: Duration, timeout: Duration) async { waits += 1 }
}

@MainActor
private final class FakePower: PowerSwitching {
    var calls: [(enabled: Bool, id: CGDirectDisplayID)] = []
    var failIDs: Set<CGDirectDisplayID> = []
    var onChange: (@MainActor (CGDirectDisplayID, Bool) -> Void)?

    @discardableResult
    func setEnabled(_ enabled: Bool, displayID: CGDirectDisplayID, in snapshot: SystemSnapshot)
        -> Result<Void, PowerController.Failure> {
        if failIDs.contains(displayID) { return .failure(.operationFailed) }
        calls.append((enabled, displayID))
        onChange?(displayID, enabled)
        return .success(())
    }
}

@MainActor
private final class FakeBrightness: ProfileBrightnessSetting {
    var calls: [(Double, CGDirectDisplayID)] = []
    func setBrightness(_ value: Double, for display: DisplayState) {
        calls.append((value, display.id))
    }
}

@MainActor
private final class FakeVolume: ProfileVolumeSetting {
    var calls: [(Double, DisplayIdentity)] = []
    func setVolume(_ fraction: Double, for identity: DisplayIdentity) {
        calls.append((fraction, identity))
    }
}

@MainActor
private final class FakeConfirmer: ApplyConfirming {
    var keepAnswer = true
    var asked: [ChangeDescription] = []
    func keep(description: ChangeDescription, displayToShowOn: CGDirectDisplayID,
              timeout: Duration) async -> Bool {
        asked.append(description)
        return keepAnswer
    }
}

@MainActor
private final class FakeNotifier: ApplyNotifier {
    var failures: [(Profile, ApplyStage, Int?)] = []
    var reverts: [(Profile, ApplyStage, Int?)] = []
    func profileApplyFailed(profile: Profile, stage: ApplyStage, cgCode: Int?) {
        failures.append((profile, stage, cgCode))
    }
    func profileApplyReverted(profile: Profile, stage: ApplyStage, cgCode: Int?) {
        reverts.append((profile, stage, cgCode))
    }
}

// MARK: - Fixtures

private func aIdentity(_ product: UInt32, serial: UInt32?, builtin: Bool = false) -> DisplayIdentity {
    DisplayIdentity(vendorID: builtin ? 0x610 : 0x1E6D, productID: product, serialNumber: serial,
                    alphanumericSerial: nil, uuid: nil, isBuiltin: builtin,
                    productName: builtin ? "Color LCD" : "LG HDR 4K",
                    manufactureYear: nil, manufactureWeek: nil, portHint: nil)
}

private func aState(_ id: CGDirectDisplayID, _ identity: DisplayIdentity, main: Bool = false,
                    bounds: CGRect = .zero, mirrorOf: CGDirectDisplayID? = nil,
                    power: PowerState = .on, mode: DisplayMode? = nil,
                    modes: [DisplayMode] = []) -> DisplayState {
    DisplayState(id: id, identity: identity, isOnline: true, isActive: power == .on,
                 powerState: power, isMain: main, mirrorOf: mirrorOf, bounds: bounds,
                 rotation: 0, currentMode: mode, availableModes: modes)
}

private let aFhd = DisplayMode(ioModeID: 32, width: 1920, height: 1080, pixelWidth: 1920,
                               pixelHeight: 1080, refreshRate: 60, isUsableForDesktop: true,
                               isNative: true, isDefault: true)
private let aUhd = DisplayMode(ioModeID: 37, width: 3840, height: 2160, pixelWidth: 3840,
                               pixelHeight: 2160, refreshRate: 60, isUsableForDesktop: true,
                               isNative: true, isDefault: false)

// `PendingChange.current` is static state shared with `PendingChangeTests`; the
// confirmation tests would commit each other's changes when run in parallel.
@Suite("ProfileApplier", .serialized)
@MainActor
struct ProfileApplierTests {
    private let left = aIdentity(30470, serial: 111)
    private let right = aIdentity(30471, serial: 222)
    private let builtin = aIdentity(41055, serial: nil, builtin: true)

    private func desk(twin: Bool = false) -> SystemSnapshot {
        SystemSnapshot(displays: [
            aState(0x2, left, main: true, bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                   mode: aFhd, modes: [aFhd, aUhd]),
            aState(0x4, right, bounds: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                   mode: aFhd, modes: [aFhd, aUhd]),
            // Twin: the same identity twice — matching turns ambiguous.
            twin ? aState(0x6, right, bounds: CGRect(x: 3840, y: 0, width: 1920, height: 1080),
                          mode: aFhd, modes: [aFhd]) : nil,
            aState(0x1, builtin, bounds: CGRect(x: 0, y: 1080, width: 1710, height: 1112),
                   power: .offSkyLight, mode: nil),
        ].compactMap { $0 })
    }

    @MainActor
    private final class Bundle1 {
        let system = FakeDisplaySystem()
        let power = FakePower()
        let provider: FakeSnapshotProvider
        let waiter = FakeWaiter()
        let brightness = FakeBrightness()
        let volume = FakeVolume()
        let notifier = FakeNotifier()
        let confirmer = FakeConfirmer()
        let settings: AppSettings
        init(_ snapshot: SystemSnapshot, name: String = #function) {
            provider = FakeSnapshotProvider(snapshot)
            // A separate suite per test: Swift Testing runs them in parallel.
            let suite = UserDefaults(suiteName: "mbd.tests.applier.\(name)")!
            suite.removePersistentDomain(forName: "mbd.tests.applier.\(name)")
            settings = AppSettings(defaults: suite)
        }
        func make() -> ProfileApplier {
            ProfileApplier(system: system, power: power, snapshots: provider, waiter: waiter,
                           brightness: brightness, volume: volume, notifier: notifier,
                           confirmer: confirmer, settings: settings)
        }
    }

    private func deskModeProfile(mode: DisplayMode, brightness: Double? = nil) -> Profile {
        Profile(name: "Desk", autoApply: false, displays: [
            DisplayConfig(identity: left, enabled: true, isMain: true, origin: Point(x: 0, y: 0),
                          mode: ModeSpec(mode: aFhd)),
            DisplayConfig(identity: right, enabled: true, origin: Point(x: 1920, y: 0),
                          mode: ModeSpec(mode: mode), brightness: brightness),
        ])
    }

    @Test("mode change applies permanently without confirmation for autoApply")
    func autoApplyModeChange() async throws {
        let env = Bundle1(desk())
        // The desk echo: after a commit the snapshot shows the new mode, so the
        // post-apply verification finds nothing to retry.
        env.system.onCommit = {
            env.provider.snapshotValue = SystemSnapshot(displays: [
                aState(0x2, self.left, main: true,
                       bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080), mode: aFhd,
                       modes: [aFhd, aUhd]),
                aState(0x4, self.right, bounds: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                       mode: aUhd, modes: [aFhd, aUhd]),
                aState(0x1, self.builtin, power: .offSkyLight),
            ])
        }
        let report = try await env.make().apply(deskModeProfile(mode: aUhd), reason: .autoApply)
        #expect(env.system.applied == [
            FakeDisplaySystem.Applied(displayID: 0x4, mode: aUhd, option: .permanently),
        ])
        #expect(report.stepsExecuted == 1)
        #expect(!report.confirmationShown)
        #expect(report.arrangementRetried == false)
    }

    @Test("a brightness-only profile just pushes DDC")
    func brightnessOnly() async throws {
        let env = Bundle1(desk())
        let report = try await env.make().apply(deskModeProfile(mode: aFhd, brightness: 0.5),
                                                reason: .autoApply)
        #expect(env.brightness.calls.count == 1)
        #expect(env.brightness.calls.first?.0 == 0.5)
        #expect(env.brightness.calls.first?.1 == 0x4)
        #expect(env.system.applied.isEmpty)
        #expect(report.stepsExecuted == 0)
    }

    @Test("manual apply of a mode change shows the confirmation panel")
    func manualConfirmationKeep() async throws {
        let env = Bundle1(desk())
        env.system.onCommit = {
            env.provider.snapshotValue = SystemSnapshot(displays: [
                aState(0x2, self.left, main: true,
                       bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080), mode: aFhd,
                       modes: [aFhd, aUhd]),
                aState(0x4, self.right, bounds: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                       mode: aUhd, modes: [aFhd, aUhd]),
                aState(0x1, self.builtin, power: .offSkyLight),
            ])
        }
        let report = try await env.make().apply(deskModeProfile(mode: aUhd), reason: .manualMenu)
        #expect(report.confirmationShown)
        #expect(report.kept == true)
        #expect(env.confirmer.asked.count == 1)
        // First the session-scoped push, then «Keep» commits it permanently.
        #expect(env.system.applied.map(\.option) == [.forSession, .permanently])
    }

    @Test("«Revert» answers the panel and the session-scoped change is rolled back")
    func manualConfirmationRevert() async throws {
        let env = Bundle1(desk())
        env.confirmer.keepAnswer = false
        let report = try await env.make().apply(deskModeProfile(mode: aUhd), reason: .hotkey)
        #expect(report.confirmationShown)
        #expect(report.kept == false)
        // Only the session-scoped attempt was pushed; revert() restores, but the
        // fake snapshot never changed, so the revert batch finds nothing to redo.
        #expect(env.system.applied.map(\.option) == [.forSession])
    }

    @Test("stage A enables a switched-off display and re-matches by identity")
    func enableStageRematches() async throws {
        let env = Bundle1(desk())
        // The built-in reappears under a new id when powered on.
        env.power.onChange = { id, enabled in
            guard id == 0x1, enabled else { return }
            env.provider.snapshotValue = SystemSnapshot(displays: [
                aState(0x2, self.left, main: true,
                       bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080), mode: aFhd,
                       modes: [aFhd, aUhd]),
                aState(0x4, self.right, bounds: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                       mode: aFhd, modes: [aFhd, aUhd]),
                aState(0x9, self.builtin,
                       bounds: CGRect(x: 0, y: 1080, width: 1710, height: 1112), mode: aFhd),
            ])
        }
        let profile = Profile(name: "Full", autoApply: false, displays: [
            DisplayConfig(identity: left, enabled: true, isMain: true, origin: Point(x: 0, y: 0)),
            DisplayConfig(identity: right, enabled: true, origin: Point(x: 1920, y: 0)),
            DisplayConfig(identity: builtin, enabled: true, origin: Point(x: 0, y: 1080)),
        ])
        let report = try await env.make().apply(profile, reason: .rule(UUID()))
        #expect(env.power.calls.count == 1)
        #expect(env.power.calls.first?.enabled == true)
        #expect(env.power.calls.first?.id == 0x1)
        #expect(report.stepsExecuted == 1)
        // After the rematch the desk already is what the profile wants: no more steps.
        #expect(env.system.applied.isEmpty)
    }

    @Test("a failed transaction reverts and reports")
    func revertOnFailure() async throws {
        let env = Bundle1(desk())
        env.system.commitError = DisplaySystemError.cgError(.failure)
        await #expect(throws: ApplyError.reverted(stage: .configure, cgCode: Int(CGError.failure.rawValue))) {
            _ = try await env.make().apply(deskModeProfile(mode: aUhd), reason: .autoApply)
        }
        #expect(env.notifier.reverts.count == 1)
    }

    @Test("ambiguous matches are refused")
    func ambiguous() async throws {
        let env = Bundle1(desk(twin: true))
        let profile = Profile(name: "P", autoApply: false, displays: [
            DisplayConfig(identity: right, enabled: true),
        ])
        await #expect(throws: ApplyError.ambiguousMatch) {
            _ = try await env.make().apply(profile, reason: .manualMenu)
        }
    }

    @Test("autoApply refuses when the match is not exact")
    func autoApplyNeedsExact() async throws {
        // A third, unknown external display is connected: everything the profile
        // knows is found, but the set is not exact (built-ins do not count).
        let other = aIdentity(30472, serial: 333)
        var displays = desk().displays
        displays.append(aState(0x6, other, bounds: CGRect(x: 3840, y: 0, width: 1920, height: 1080),
                               mode: aFhd))
        let env = Bundle1(SystemSnapshot(displays: displays))
        let profile = Profile(name: "Two LGs", autoApply: false, displays: [
            DisplayConfig(identity: left, enabled: true, isMain: true, origin: Point(x: 0, y: 0)),
            DisplayConfig(identity: right, enabled: true, origin: Point(x: 1920, y: 0)),
        ])
        await #expect(throws: ApplyError.notExactMatch) {
            _ = try await env.make().apply(profile, reason: .autoApply)
        }
        // The same profile applies manually to the displays it knows.
        let report = try await env.make().apply(profile, reason: .manualMenu)
        #expect(report.missing.isEmpty)
        #expect(report.extra == [0x6])
    }

    @Test("macOS pushing its own arrangement back triggers one retry")
    func arrangementRetry() async throws {
        let env = Bundle1(desk())
        // The fake never echoes: the snapshot keeps the old mode, like macOS
        // restoring its own arrangement after our commit.
        let report = try await env.make().apply(deskModeProfile(mode: aUhd), reason: .autoApply)
        #expect(report.arrangementRetried)
        #expect(env.system.applied.count == 2)
    }
}

// MARK: - ApplyPolicy

struct ApplyPolicyTests {
    private func configureBatch(modes: [CGDirectDisplayID: ModeSpec] = [:],
                                origins: [CGDirectDisplayID: Point] = [:]) -> PlanStep {
        .configure(ConfigurationBatch(modes: modes, origins: origins))
    }

    @Test("manual reasons confirm mode and disable plans; rule/autoApply never do")
    func reasons() {
        let fhd = ModeSpec(width: 1920, height: 1080, pixelWidth: 1920, pixelHeight: 1080,
                           refreshRate: 60)
        let modePlan = [configureBatch(modes: [2: fhd])]
        let disablePlan: [PlanStep] = [.disable(2)]
        let originPlan = [configureBatch(origins: [2: Point(x: 0, y: 0)])]
        let ddcPlan: [PlanStep] = [.setBrightness(2, 0.5)]

        #expect(ApplyPolicy.requiresConfirmation(reason: .manualMenu, plan: modePlan))
        #expect(ApplyPolicy.requiresConfirmation(reason: .hotkey, plan: disablePlan))
        #expect(ApplyPolicy.requiresConfirmation(reason: .settings, plan: modePlan))
        #expect(!ApplyPolicy.requiresConfirmation(reason: .rule(UUID()), plan: modePlan))
        #expect(!ApplyPolicy.requiresConfirmation(reason: .autoApply, plan: disablePlan))
        #expect(!ApplyPolicy.requiresConfirmation(reason: .launch, plan: modePlan))
        // Positions and brightness alone never confirm.
        #expect(!ApplyPolicy.requiresConfirmation(reason: .manualMenu, plan: originPlan))
        #expect(!ApplyPolicy.requiresConfirmation(reason: .manualMenu, plan: ddcPlan))
    }
}

// MARK: - ApplyCoordinator

@Suite("ApplyCoordinator")
@MainActor
struct ApplyCoordinatorTests {
    /// A one-shot «hold until opened» gate, MainActor-bound.
    @MainActor
    private final class Gate {
        private(set) var parked = false
        private var continuation: CheckedContinuation<Void, Never>?
        func wait() async {
            await withCheckedContinuation { continuation = $0; parked = true }
        }
        func open() {
            parked = false
            continuation?.resume()
            continuation = nil
        }
    }

    @MainActor
    private final class RecordingApplier: ProfileApplying {
        var calls: [(Profile, ApplyReason)] = []
        let gate: Gate?
        var error: Error?
        init(gate: Gate? = nil) { self.gate = gate }

        func apply(_ profile: Profile, reason: ApplyReason) async throws -> ApplyReport {
            calls.append((profile, reason))
            await gate?.wait()
            if let error { throw error }
            return ApplyReport(profileID: profile.id)
        }
    }

    private let profile = Profile(name: "P", autoApply: false, displays: [])

    @Test("serializes applies: a second one while busy gets .busy")
    func busy() async throws {
        let gate = Gate()
        let fake = RecordingApplier(gate: gate)
        let coordinator = ApplyCoordinator(applier: fake)
        let first = Task { try await coordinator.apply(profile, reason: .manualMenu) }
        while !gate.parked { try? await Task.sleep(for: .milliseconds(2)) }
        #expect(coordinator.isApplying)
        #expect(coordinator.isSuppressed)
        await #expect(throws: ApplyError.busy) {
            _ = try await coordinator.apply(profile, reason: .autoApply)
        }
        gate.open()
        _ = try await first.value
        #expect(fake.calls.count == 1)
    }

    @Test("suppression stays on for two seconds after the apply and tracks failures")
    func suppression() async throws {
        let fake = RecordingApplier()
        let coordinator = ApplyCoordinator(applier: fake)
        #expect(!coordinator.isSuppressed)
        _ = try await coordinator.apply(profile, reason: .manualMenu)
        #expect(coordinator.lastAppliedProfileID == profile.id)
        #expect(coordinator.isSuppressed)
        // A second clock instant inside the tail is still suppressed; past it — not.
        let now = ContinuousClock.now
        #expect(coordinator.isSuppressed(at: now + .seconds(1)))
        #expect(!coordinator.isSuppressed(at: now + .seconds(3)))

        // A failed apply does not steal `lastAppliedProfileID`.
        let other = Profile(name: "Q", autoApply: false, displays: [])
        fake.error = ApplyError.noDisplaysMatched
        await #expect(throws: ApplyError.noDisplaysMatched) {
            _ = try await coordinator.apply(other, reason: .autoApply)
        }
        #expect(coordinator.lastAppliedProfileID == profile.id)
    }
}
