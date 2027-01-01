import CoreGraphics
import Foundation
import Testing

@testable import DisplayCore

struct PowerControllerTests {
    @MainActor private func makeSubject(
        _ test: String, method: String? = nil,
        skyLight: FakePowerController = FakePowerController(),
        mirrorDim: FakePowerController = FakePowerController(method: .mirrorDim)
    ) -> (PowerController, FakeRegistry, FakePowerController, FakePowerController) {
        let settings = testSettings("mbd.tests.power-controller.\(test)")
        if let method { settings.set(method, forKey: AppSettings.Key.powerMethod) }
        let registry = FakeRegistry()
        let subject = PowerController(settings: settings, registry: registry,
                                      skyLight: skyLight, mirrorDim: mirrorDim)
        return (subject, registry, skyLight, mirrorDim)
    }

    private func pair() -> (DisplayState, DisplayState) {
        (makePowerDisplay(1, builtin: true), makePowerDisplay(2, main: true))
    }

    @MainActor @Test func guardRefusesBeforeAnySystemCall() {
        let (subject, registry, skyLight, _) = makeSubject("guard")
        let built = makePowerDisplay(1, builtin: true)
        let result = subject.setEnabled(false, displayID: 1, in: SystemSnapshot(displays: [built]))
        #expect(isFailure(result, .guardFailed(.wouldLeaveNoDisplays)))
        #expect(skyLight.calls.isEmpty)
        #expect(registry.records.isEmpty)
    }

    @MainActor @Test func disableStoresFullRecord() {
        let (subject, registry, skyLight, _) = makeSubject("record")
        let built = makePowerDisplay(1, builtin: true, mirrorOf: 2)
        let external = makePowerDisplay(2, main: true)

        #expect(isSuccess(subject.setEnabled(false, displayID: 1,
                                             in: SystemSnapshot(displays: [built, external]))))
        #expect(skyLight.calls == [.init(enabled: false, displayID: 1, savedBrightness: nil)])
        #expect(registry.records.count == 1)
        let record = registry.records[0]
        #expect(record.method == .offSkyLight)
        #expect(record.lastDisplayID == 1)
        #expect(record.savedMirrorSource == external.identity)
        #expect(record.savedBrightness == 0.42)  // decorate() filled it
    }

    @MainActor @Test func autoPrefersSkyLightThenMirrorDim() {
        let (subjectA, _, skyLightA, mirrorA) = makeSubject("auto-sky")
        _ = subjectA
        let built = makePowerDisplay(1, builtin: true)
        let external = makePowerDisplay(2, main: true)
        let snapshot = SystemSnapshot(displays: [built, external])
        #expect(isSuccess(subjectA.setEnabled(false, displayID: 1, in: snapshot)))
        #expect(skyLightA.calls.count == 1 && mirrorA.calls.isEmpty)

        let dimOnly = FakePowerController(isAvailable: false)
        let (subjectB, _, _, mirrorB) = makeSubject("auto-dim", skyLight: dimOnly)
        #expect(isSuccess(subjectB.setEnabled(false, displayID: 1, in: snapshot)))
        #expect(mirrorB.calls.count == 1)
    }

    @MainActor @Test func configuredMethodIsNotSubstitutedSilently() {
        let off = FakePowerController(isAvailable: false)
        let (subject, registry, _, mirrorDim) = makeSubject("configured", method: "skyLight", skyLight: off)
        let built = makePowerDisplay(1, builtin: true)
        let external = makePowerDisplay(2, main: true)
        let result = subject.setEnabled(false, displayID: 1,
                                        in: SystemSnapshot(displays: [built, external]))
        #expect(isFailure(result, .noMethodAvailable))
        #expect(mirrorDim.calls.isEmpty)
        #expect(registry.records.isEmpty)
    }

    @MainActor @Test func enableUsesRecordedMethodAndClearsRecord() {
        let (subject, registry, _, mirrorDim) = makeSubject(
            "enable", method: "mirrorDim",
            mirrorDim: FakePowerController(method: .mirrorDim))
        let built = makePowerDisplay(1, builtin: true, active: false, online: false, power: .offMirrorDim)
        let external = makePowerDisplay(2, main: true)
        registry.add(DisabledDisplayRecord(identity: built.identity, lastDisplayID: 1,
                                           method: .offMirrorDim, savedBrightness: 0.7))

        #expect(isSuccess(subject.setEnabled(true, displayID: 1,
                                             in: SystemSnapshot(displays: [built, external]))))
        #expect(mirrorDim.calls == [.init(enabled: true, displayID: 1, savedBrightness: 0.7)])
        #expect(registry.records.isEmpty)
    }

    @MainActor @Test func enableOfUnknownDisplayFails() {
        let (subject, _, _, _) = makeSubject("unknown")
        #expect(isFailure(subject.setEnabled(true, displayID: 9, in: .empty), .displayNotFound))
    }

    @MainActor @Test func unavailabilityReasonsForTheMenu() {
        let built = makePowerDisplay(1, builtin: true)
        let external = makePowerDisplay(2, main: true)

        let (subject, _, _, _) = makeSubject("ui")
        #expect(subject.disablingUnavailable(for: built, in: SystemSnapshot(displays: [built, external])) == nil)
        #expect(subject.disablingUnavailable(for: built, in: SystemSnapshot(displays: [built])) == .noOtherDisplay)
        #expect(subject.disablingUnavailable(for: built, in: SystemSnapshot(displays: [built, external], lidClosed: true)) == .lidClosed)

        let off = FakePowerController(isAvailable: false)
        let dimOff = FakePowerController(isAvailable: false, method: .mirrorDim)
        let (noMethod, _, _, _) = makeSubject("ui-nomethod", skyLight: off, mirrorDim: dimOff)
        #expect(noMethod.disablingUnavailable(for: built, in: SystemSnapshot(displays: [built, external])) == .noMethod)
    }

    @MainActor @Test func rescuePrefersTheBuiltinRecord() {
        let (subject, registry, skyLight, _) = makeSubject("rescue")
        let external = makePowerDisplay(2, main: true)
        let built = makePowerDisplay(1, builtin: true)
        registry.add(makePowerRecord(external))
        registry.add(makePowerRecord(built))

        let snapshot = SystemSnapshot(displays: [
            DisplayState(disabledRecord: makePowerRecord(external)),
            DisplayState(disabledRecord: makePowerRecord(built)),
        ])
        #expect(subject.rescueEnable(in: snapshot))
        #expect(skyLight.calls == [.init(enabled: true, displayID: 1, savedBrightness: nil)])
        #expect(registry.records.count == 1)  // only the built-in's record was consumed
    }

    @MainActor @Test func reenableAllSwitchesEverythingAndClears() {
        let (subject, registry, skyLight, _) = makeSubject("quit")
        let built = makePowerDisplay(1, builtin: true)
        let external = makePowerDisplay(2)
        registry.add(makePowerRecord(built))
        registry.add(makePowerRecord(external))

        subject.reenableAll(in: .empty)
        #expect(skyLight.calls.map(\.displayID) == [1, 2])
        #expect(registry.records.isEmpty)
    }

    /// A display that could not be lit must stay known, the others are forgotten.
    @MainActor @Test func reenableAllKeepsTheRecordOfADisplayThatStayedOff() {
        let (subject, registry, skyLight, _) = makeSubject("quit-fail")
        let built = makePowerDisplay(1, builtin: true)
        skyLight.failuresLeft = [1: .max]
        registry.add(makePowerRecord(built))
        registry.add(makePowerRecord(makePowerDisplay(2)))

        subject.reenableAll(in: .empty)
        #expect(skyLight.calls.map(\.displayID) == [2])
        #expect(registry.records.map(\.identity) == [built.identity])
    }

    @MainActor @Test func reenableAllRetriesATransientFailureOnce() {
        let (subject, registry, skyLight, _) = makeSubject("quit-retry")
        skyLight.failuresLeft = [1: 1]
        registry.add(makePowerRecord(makePowerDisplay(1, builtin: true)))

        subject.reenableAll(in: .empty)
        #expect(skyLight.calls == [.init(enabled: true, displayID: 1, savedBrightness: nil)])
        #expect(registry.records.isEmpty)
    }

    /// 2027-01-01: quitting while the displays slept failed to light the built-in; the
    /// next launch must still know about it and be able to switch it on.
    @MainActor @Test func failedReenableAtQuitIsRecoverableAfterRelaunch() {
        let settings = testSettings("mbd.tests.power-controller.quit-relaunch")
        let built = makePowerDisplay(1, builtin: true)
        let external = makePowerDisplay(2, main: true)
        let asleep = FakePowerController()
        asleep.error = DisplaySystemError.cgError(.cannotComplete)
        let beforeQuit = DisabledDisplaysStore(settings: settings)
        beforeQuit.add(makePowerRecord(built))
        PowerController(settings: settings, registry: beforeQuit, skyLight: asleep,
                        mirrorDim: FakePowerController(method: .mirrorDim))
            .reenableAll(in: SystemSnapshot(displays: [external]))

        // Relaunch: CG still lists only the external.
        let snapshot = SystemSnapshot(displays: [external])
        let afterLaunch = DisabledDisplaysStore(settings: settings)
        #expect(afterLaunch.purgeRelitAfterLaunch(with: snapshot) == 0)
        #expect(afterLaunch.records.map(\.identity) == [built.identity])

        let skyLight = FakePowerController()
        let relaunched = PowerController(settings: settings, registry: afterLaunch,
                                         skyLight: skyLight,
                                         mirrorDim: FakePowerController(method: .mirrorDim))
        #expect(isSuccess(relaunched.setEnabled(true, displayID: 1, in: snapshot)))
        #expect(skyLight.calls.map(\.displayID) == [1])
        #expect(afterLaunch.records.isEmpty)
    }
}
