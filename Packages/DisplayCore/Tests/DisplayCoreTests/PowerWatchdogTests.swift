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

    @Test func rescueIgnoresSnapshotsPublishedByItsOwnRefresh() {
        // The real `DisplayInventory.refresh()` publishes through the hub, and we
        // subscribe to it: without the re-entry lock one dark snapshot recursed
        // `startRescue → refresh → publish → snapshotChanged → …` until the stack
        // overflowed (crash 2026-12-26 13:59). Exactly one enable must happen.
        let subject = makeSubject("reentry")
        let built = makePowerDisplay(1, builtin: true, active: false, online: false, power: .offSkyLight)
        let phantom = makePhantomDisplay(0x11)
        subject.registry.add(makePowerRecord(built))
        subject.refreshBox.handler = { [hub = subject.hub] in
            let snapshot = SystemSnapshot(displays: [phantom, built])
            hub.publish(SnapshotChange(previous: .empty, current: snapshot, displaySetChanged: false))
            return snapshot
        }
        subject.watchdog.start()
        subject.hub.publish(change(SystemSnapshot(displays: [phantom, built])))
        #expect(subject.skyLight.calls == [.init(enabled: true, displayID: 1, savedBrightness: nil)])
    }

    @Test func rescuesDisplayRelistedAsActiveButStampedOff() {
        // Unplugging the last external makes macOS relist the still-dark panel as
        // active; only the stamped `.off*` powerState shows the truth
        // (phase 3 acceptance, 2026-12-25).
        let subject = makeSubject("relisted")
        subject.watchdog.start()
        subject.registry.add(makePowerRecord(makePowerDisplay(1, builtin: true)))
        subject.hub.publish(change(SystemSnapshot(displays: [
            makePowerDisplay(1, builtin: true, power: .offSkyLight),
        ])))
        #expect(subject.skyLight.calls == [.init(enabled: true, displayID: 1, savedBrightness: nil)])
    }

    @Test func ghostsOfUnpluggedDisplaysDoNotBlockRescue() {
        // The cable is out but CG still lists the LG online *and active* (observed
        // 2026-12-25 20:54): only the port HPD (cablePresent false) unmasks the dark.
        let subject = makeSubject("ghost")
        subject.watchdog.start()
        subject.registry.add(makePowerRecord(makePowerDisplay(1, builtin: true)))
        subject.hub.publish(change(SystemSnapshot(displays: [
            makePowerDisplay(1, builtin: true, power: .offSkyLight),
            makePowerDisplay(2, cablePresent: false, main: true),
        ])))
        #expect(subject.skyLight.calls == [.init(enabled: true, displayID: 1, savedBrightness: nil)])
    }

    @Test func headlessPhantomDoesNotBlockRescue() {
        // Nothing is connected and CG shows its invented EDID-less fallback display
        // (0xf at 21:29:59) as online+active+main — the user sits in the dark.
        let subject = makeSubject("phantom")
        subject.watchdog.start()
        subject.registry.add(makePowerRecord(makePowerDisplay(1, builtin: true)))
        subject.hub.publish(change(SystemSnapshot(displays: [
            makePowerDisplay(1, builtin: true, power: .offSkyLight),
            makePhantomDisplay(0xf),
        ])))
        #expect(subject.skyLight.calls == [.init(enabled: true, displayID: 1, savedBrightness: nil)])
    }

    @Test func sleepingDisplaysCountAsLit() {
        // All externals asleep (asleep, cable in): nothing is lost, the panels wake
        // on a keypress — the watchdog must not force the built-in on at night
        // (false rescue observed 2026-12-25 20:03 over sleeping LGs).
        let subject = makeSubject("sleeping")
        subject.watchdog.start()
        subject.registry.add(makePowerRecord(makePowerDisplay(1, builtin: true)))
        subject.hub.publish(change(SystemSnapshot(displays: [
            makePowerDisplay(1, builtin: true, power: .offSkyLight),
            makePowerDisplay(2, active: false, asleep: true, main: true),
        ])))
        #expect(subject.skyLight.calls.isEmpty)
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

    @Test func wakeRescuesADarkBuiltinEvenWithNoRecordsLeft() {
        // The user's scenario (2026-12-27): sleep with the built-in disabled, unplug
        // the externals while asleep, wake up — nothing is lit and the registry may
        // have lost the record; zero lit displays after a wake is always wrong.
        let subject = makeSubject("wake-rescue")
        let darkBuilt = makePowerDisplay(1, builtin: true, active: false, power: .offSkyLight)
        subject.refreshBox.handler = { SystemSnapshot(displays: [darkBuilt]) }
        subject.watchdog.systemDidWake()
        #expect(subject.skyLight.calls == [.init(enabled: true, displayID: 1, savedBrightness: nil)])
    }

    @Test func wakeRescueStandsDownWithTheLidClosed() {
        // Clamshell with the lid shut: enabling the built-in saves nobody, the user
        // wakes with externals attached and the normal paths take over.
        let subject = makeSubject("wake-lid")
        let darkBuilt = makePowerDisplay(1, builtin: true, active: false, power: .offSkyLight)
        subject.refreshBox.handler = { SystemSnapshot(displays: [darkBuilt], lidClosed: true) }
        subject.watchdog.systemDidWake()
        #expect(subject.skyLight.calls.isEmpty)
    }
}
