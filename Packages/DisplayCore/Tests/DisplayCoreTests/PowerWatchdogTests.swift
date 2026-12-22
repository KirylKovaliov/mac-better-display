import CoreGraphics
import Foundation
import Testing

@testable import DisplayCore

@MainActor
struct PowerWatchdogTests {
    /// Lets tests define the refresh behaviour after the subject exists.
    private final class RefreshBox {
        var handler: @MainActor () -> SystemSnapshot = { .empty }
    }

    private struct Subject {
        var watchdog: PowerWatchdog
        var registry: FakeRegistry
        var skyLight: FakePowerController
        var hub: SnapshotHub
        var refreshBox: RefreshBox
    }

    private func makeSubject(_ test: String, keepBuiltinOffAfterWake: Bool? = nil) -> Subject {
        let settings = testSettings("mbd.tests.watchdog.\(test)")
        if let keepBuiltinOffAfterWake {
            settings.set(keepBuiltinOffAfterWake, forKey: AppSettings.Key.keepBuiltinOffAfterWake)
        }
        let hub = SnapshotHub()
        let registry = FakeRegistry()
        let skyLight = FakePowerController()
        let controller = PowerController(settings: settings, registry: registry,
                                         skyLight: skyLight, mirrorDim: FakePowerController(method: .mirrorDim))
        let box = RefreshBox()
        let watchdog = PowerWatchdog(hub: hub, controller: controller, registry: registry,
                                     settings: settings, refresh: { box.handler() })
        return Subject(watchdog: watchdog, registry: registry, skyLight: skyLight, hub: hub, refreshBox: box)
    }

    private func change(_ snapshot: SystemSnapshot) -> SnapshotChange {
        SnapshotChange(previous: .empty, current: snapshot, displaySetChanged: false)
    }

    @Test func rescuesWhenNothingStaysLit() {
        let subject = makeSubject("rescue")
        subject.watchdog.start()
        let built = makePowerDisplay(1, builtin: true, active: false, online: false, power: .offSkyLight)
        let external = makePowerDisplay(2, active: false, online: false, power: .offSkyLight, main: true)
        subject.registry.add(makePowerRecord(built))
        subject.registry.add(makePowerRecord(external))

        subject.hub.publish(change(SystemSnapshot(displays: [built, external])))
        // The built-in record goes first (hardware.md: it is the display that can save
        // the session when the externals are gone).
        #expect(subject.skyLight.calls == [.init(enabled: true, displayID: 1, savedBrightness: nil)])
    }

    @Test func staysQuietWhileSomethingIsLit() {
        let subject = makeSubject("lit")
        subject.watchdog.start()
        subject.registry.add(makePowerRecord(makePowerDisplay(1, builtin: true)))
        subject.hub.publish(change(SystemSnapshot(displays: [
            makePowerDisplay(1, builtin: true, active: false, online: false, power: .offSkyLight),
            makePowerDisplay(2, main: true),
        ])))
        #expect(subject.skyLight.calls.isEmpty)
    }

    @Test func doesNotInventDisplaysWeNeverDisabled() {
        // Zero lit displays without our records is not an accident we caused — and we
        // have nothing to switch on anyway.
        let subject = makeSubject("empty")
        subject.watchdog.start()
        subject.hub.publish(change(SystemSnapshot(displays: [
            makePowerDisplay(2, active: false, main: true),
        ])))
        #expect(subject.skyLight.calls.isEmpty)
    }

    @Test func wakeReappliesTheOffIntentWhenSystemBroughtThePanelBack() {
        let built = makePowerDisplay(1, builtin: true)
        let external = makePowerDisplay(2, main: true)
        let subject = makeSubject("wake")
        subject.registry.add(makePowerRecord(built))
        // Simulated refresh: `reconcile` finds the panel lit again and drops the record;
        // the fresh snapshot shows it active.
        subject.refreshBox.handler = { [registry = subject.registry] in
            registry.remove(identity: built.identity)
            return SystemSnapshot(displays: [built, external])
        }

        subject.watchdog.systemDidWake()
        #expect(subject.skyLight.calls == [.init(enabled: false, displayID: 1, savedBrightness: nil)])
    }

    @Test func wakeRespectsTheOffSetting() {
        let built = makePowerDisplay(1, builtin: true)
        let external = makePowerDisplay(2, main: true)
        let subject = makeSubject("wake-off", keepBuiltinOffAfterWake: false)
        subject.registry.add(makePowerRecord(built))
        subject.refreshBox.handler = { [registry = subject.registry] in
            registry.remove(identity: built.identity)
            return SystemSnapshot(displays: [built, external])
        }

        subject.watchdog.systemDidWake()
        #expect(subject.skyLight.calls.isEmpty)
    }

    @Test func wakeWithoutLitPartnerLeavesThePanelOn() {
        let built = makePowerDisplay(1, builtin: true)
        let subject = makeSubject("wake-alone")
        subject.registry.add(makePowerRecord(built))
        subject.refreshBox.handler = { [registry = subject.registry] in
            registry.remove(identity: built.identity)
            return SystemSnapshot(displays: [built])
        }

        subject.watchdog.systemDidWake()
        #expect(subject.skyLight.calls.isEmpty)  // re-disabling would leave zero displays
    }
}
