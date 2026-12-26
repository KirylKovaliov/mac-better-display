import CoreGraphics
import Foundation
import Testing

@testable import DisplayCore

@MainActor
struct DisabledDisplaysStoreTests {
    private func makeStore(_ test: String) -> DisabledDisplaysStore {
        let suite = "mbd.tests.store.\(test)"
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        return DisabledDisplaysStore(settings: AppSettings(defaults: UserDefaults(suiteName: suite)!))
    }

    private func reopen(_ test: String) -> DisabledDisplaysStore {
        let suite = "mbd.tests.store.\(test)"
        return DisabledDisplaysStore(settings: AppSettings(defaults: UserDefaults(suiteName: suite)!))
    }

    @Test func persistsAcrossInstances() {
        let built = makePowerDisplay(1, builtin: true)
        let store = makeStore("persist")
        store.add(makePowerRecord(built, method: .offSkyLight, savedBrightness: 0.3))

        let reloaded = reopen("persist")
        #expect(reloaded.records.count == 1)
        #expect(reloaded.records[0].identity == built.identity)
        #expect(reloaded.records[0].method == .offSkyLight)
        #expect(reloaded.records[0].savedBrightness == 0.3)
    }

    @Test func addReplacesRecordForSameIdentity() {
        let store = makeStore("replace")
        let built = makePowerDisplay(1, builtin: true)
        store.add(makePowerRecord(built, method: .offSkyLight))
        store.add(makePowerRecord(built, method: .offMirrorDim))
        #expect(store.records.count == 1)
        #expect(store.records[0].method == .offMirrorDim)
    }

    @Test func removeKeepsOthersAndClearsKeyWhenEmpty() {
        let store = makeStore("remove")
        let built = makePowerDisplay(1, builtin: true)
        let external = makePowerDisplay(2)
        store.add(makePowerRecord(built))
        store.add(makePowerRecord(external))

        #expect(store.remove(identity: built.identity) != nil)
        #expect(store.records.map(\.lastDisplayID) == [2])
        store.removeAll()
        #expect(store.records.isEmpty)
        #expect(reopen("remove").records.isEmpty)
    }

    @Test func updateDisplayIDFollowsReplug() {
        let store = makeStore("replug")
        let built = makePowerDisplay(1, builtin: true)
        store.add(makePowerRecord(built))
        store.updateDisplayID(7, for: built.identity)
        #expect(store.records[0].lastDisplayID == 7)
        #expect(store.record(for: 7) != nil)
        #expect(reopen("replug").records[0].lastDisplayID == 7)
    }

    @Test func corruptPayloadClearsItself() {
        let suite = "mbd.tests.store.corrupt"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set("not json {{{", forKey: AppSettings.Key.disabledDisplays)
        let store = DisabledDisplaysStore(settings: AppSettings(defaults: defaults))
        #expect(store.records.isEmpty)
        #expect(defaults.string(forKey: AppSettings.Key.disabledDisplays) == nil)
    }

    // MARK: - reconcile

    @Test func reconcileKeepsSkyLightRecordEvenWhenListedActiveAgain() {
        let store = makeStore("reconcile-sky")
        let built = makePowerDisplay(1, builtin: true, power: .offSkyLight)
        store.add(makePowerRecord(built, method: .offSkyLight))
        // A disabled panel cannot light itself up: macOS relists it (still dark) while
        // reconfiguring, and only a reboot — which restarts the app and runs
        // `purgeRelitAfterLaunch` — truly resets it. Dropping the record here is what
        // left the user in the dark when the last cable was pulled (2026-12-25).
        let relisted = makePowerDisplay(1, builtin: true)
        store.reconcile(with: SystemSnapshot(displays: [relisted, makePowerDisplay(2, main: true)]))
        #expect(store.records.count == 1)
    }

    @Test func reconcileKeepsSkyLightRecordWhileInactive() {
        let store = makeStore("reconcile-keep")
        let built = makePowerDisplay(1, builtin: true, active: false, power: .offSkyLight)
        store.add(makePowerRecord(built, method: .offSkyLight))
        // The mirrorDim fallback stays active+mirrored; a SkyLight record about a display
        // that is still not active must survive.
        store.reconcile(with: SystemSnapshot(displays: [built, makePowerDisplay(2, main: true)]))
        #expect(store.records.count == 1)
    }

    @Test func reconcileKeepsRecordWhenRelistedAsTheOnlyDisplay() {
        let store = makeStore("reconcile-dark-last")
        let built = makePowerDisplay(1, builtin: true, power: .offMirrorDim)
        store.add(makePowerRecord(built, method: .offMirrorDim))
        // Unplugging the last external makes macOS relist the still-dark panel as
        // unmirrored and active (the session needs one display). With nothing else lit
        // the mirrorDim record must survive too, or the watchdog loses the display
        // (phase 3 acceptance, 2026-12-25).
        let relisted = makePowerDisplay(1, builtin: true)
        store.reconcile(with: SystemSnapshot(displays: [relisted]))
        #expect(store.records.count == 1)
    }

    // MARK: - purgeRelitAfterLaunch

    @Test func purgeAfterLaunchDropsRecordsForListedDisplaysOnly() {
        let store = makeStore("purge-launch")
        let built = makePowerDisplay(1, builtin: true)
        let external = makePowerDisplay(2)
        store.add(makePowerRecord(built, method: .offSkyLight))
        store.add(makePowerRecord(external, method: .offSkyLight))
        // A reboot brought the built-in back lit; the unplugged external is still ours.
        #expect(store.purgeRelitAfterLaunch(with: SystemSnapshot(displays: [makePowerDisplay(1, builtin: true, main: true)])) == 1)
        #expect(store.records.map(\.lastDisplayID) == [2])
        #expect(reopen("purge-launch").records.map(\.lastDisplayID) == [2])
    }

    @Test func purgeAfterLaunchKeepsRecordsForSynthesizedDisplays() {
        let store = makeStore("purge-synth")
        let built = makePowerDisplay(1, builtin: true)
        store.add(makePowerRecord(built, method: .offSkyLight))
        // An app relaunch (no reboot): the panel is still off, in the snapshot only as
        // the synthesis from the record (offline) — the intent must survive.
        let synthesized = DisplayState(disabledRecord: makePowerRecord(built, method: .offSkyLight))
        #expect(store.purgeRelitAfterLaunch(with: SystemSnapshot(displays: [synthesized])) == 0)
        #expect(store.records.count == 1)
    }

    @Test func reconcileDropsMirrorDimRecordWithoutMirror() {
        let store = makeStore("reconcile-dim")
        let built = makePowerDisplay(1, builtin: true, power: .offMirrorDim)
        store.add(makePowerRecord(built, method: .offMirrorDim))
        // System (or the user in System Settings) dropped our mirror → intent is gone.
        let unmirrored = makePowerDisplay(1, builtin: true, power: .offMirrorDim)
        store.reconcile(with: SystemSnapshot(displays: [unmirrored, makePowerDisplay(2, main: true)]))
        #expect(store.records.isEmpty)
    }

    @Test func reconcileKeepsMirrorDimRecordWhileMirrored() {
        let store = makeStore("reconcile-dim-keep")
        let built = makePowerDisplay(1, builtin: true, active: false, power: .offMirrorDim, mirrorOf: 2)
        store.add(makePowerRecord(built, method: .offMirrorDim))
        store.reconcile(with: SystemSnapshot(displays: [built, makePowerDisplay(2, main: true)]))
        #expect(store.records.count == 1)
    }

    @Test func reconcileIgnoresMissingDisplays() {
        let store = makeStore("reconcile-absent")
        let built = makePowerDisplay(1, builtin: true)
        store.add(makePowerRecord(built))
        // Unplugged entirely: the record must wait for the display to come back.
        store.reconcile(with: SystemSnapshot(displays: [makePowerDisplay(2, main: true)]))
        #expect(store.records.count == 1)
    }

    @Test func syntheticStateFromRecordReadsAsOff() {
        let built = makePowerDisplay(1, builtin: true)
        let state = DisplayState(disabledRecord: makePowerRecord(built, method: .offSkyLight))
        #expect(state.id == 1)
        #expect(state.identity == built.identity)
        #expect(!state.isOnline && !state.isActive && !state.isMain)
        #expect(state.powerState == .offSkyLight)
        #expect(state.bounds == .zero)
        #expect(state.availableModes.isEmpty)
    }
}
