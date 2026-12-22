import CoreGraphics
import Testing

@testable import DisplayCore

/// Dummy `CGSConfigureDisplayEnabled` so availability is true without dlopen;
/// transactions come from `FakeDisplaySystem`, so it is never invoked.
private func stubConfigureEnabled(_ connection: OpaquePointer?,
                                  _ displayUnit: UInt32,
                                  _ enabled: Bool) -> CGError { .success }

struct SkyLightPowerControllerTests {
    @MainActor private func controller(_ system: FakeDisplaySystem, available: Bool = true)
        -> SkyLightPowerController {
        SkyLightPowerController(system: system,
                                control: SkyLightDisplayControl(
                                    configureEnabled: available ? stubConfigureEnabled : nil))
    }

    @MainActor @Test func missingSymbolDisablesThePath() throws {
        let subject = controller(FakeDisplaySystem(), available: false)
        #expect(!subject.isAvailable)
        #expect(throws: PowerControllerError.methodUnavailable) {
            try subject.setEnabled(false, display: makePowerDisplay(1), in: SystemSnapshot(), saved: nil)
        }
    }

    @MainActor @Test func disablingMainPromotesAnotherDisplayFirst() throws {
        let system = FakeDisplaySystem()
        let built = makePowerDisplay(1, builtin: true, main: true,
                                     bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        let external = makePowerDisplay(2, main: false,
                                        bounds: CGRect(x: 1920, y: 0, width: 1920, height: 1080))
        let snapshot = SystemSnapshot(displays: [built, external])

        try controller(system).setEnabled(false, display: built, in: snapshot, saved: nil)

        // The candidate is re-anchored to (0,0) first, then the old main goes down.
        #expect(system.journal == [
            "origin:2:0,0", "commit",       // makeMain first, on session-only basis
            "enabled:1:false", "commit",
        ])
    }

    @MainActor @Test func disablingNonMainSkipsPromotion() throws {
        let system = FakeDisplaySystem()
        let external = makePowerDisplay(2, main: true)
        let built = makePowerDisplay(1, builtin: true)
        try controller(system).setEnabled(false, display: built,
                                          in: SystemSnapshot(displays: [built, external]), saved: nil)
        #expect(system.journal == ["enabled:1:false", "commit"])
    }

    @MainActor @Test func mirrorMembersAreDetachedBeforeTheMasterGoesDown() throws {
        let system = FakeDisplaySystem()
        let master = makePowerDisplay(2, main: true, bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        let member = makePowerDisplay(1, builtin: true, active: false, mirrorOf: 2)
        // Promoting runs before detaching members (hardware.md order).
        try controller(system).setEnabled(false, display: master,
                                          in: SystemSnapshot(displays: [master, member]), saved: nil)
        let detach = try #require(system.journal.firstIndex(of: "mirror:1<-nil"))
        let disable = try #require(system.journal.firstIndex(of: "enabled:2:false"))
        #expect(detach < disable)
    }

    @MainActor @Test func inactiveMirrorMemberDisablesDirectly() throws {
        // The user's habit: built-in mirrors the main external. S1 (hardware.md): it
        // disables without touching the mirror set.
        let system = FakeDisplaySystem()
        let master = makePowerDisplay(4, main: true)
        let member = makePowerDisplay(1, builtin: true, active: false, mirrorOf: 4)
        try controller(system).setEnabled(false, display: member,
                                          in: SystemSnapshot(displays: [master, member]), saved: nil)
        #expect(system.journal == ["enabled:1:false", "commit"])
    }

    @MainActor @Test func enablingIsASingleCall() throws {
        let system = FakeDisplaySystem()
        let built = makePowerDisplay(1, builtin: true, active: false, online: false, power: .offSkyLight)
        try controller(system).setEnabled(true, display: built, in: SystemSnapshot(displays: [built]), saved: nil)
        #expect(system.journal == ["enabled:1:true", "commit"])
    }
}

struct MirrorDimPowerControllerTests {
    @MainActor @Test func disableMirrorsOntoMainAndDims() throws {
        let system = FakeDisplaySystem()
        let brightness = FakePanelBrightness()
        brightness.values[1] = 0.75
        let subject = MirrorDimPowerController(system: system, brightness: brightness)
        let built = makePowerDisplay(1, builtin: true)
        let external = makePowerDisplay(2, main: true)

        var record = makePowerRecord(built, method: .offMirrorDim)
        subject.decorate(&record, for: built)
        #expect(record.savedBrightness == 0.75)

        try subject.setEnabled(false, display: built,
                               in: SystemSnapshot(displays: [built, external]), saved: nil)
        #expect(system.journal == ["mirror:1<-2", "commit"])
        #expect(brightness.values[1] == 0)
    }

    @MainActor @Test func disableWithoutMirrorTargetFails() {
        let system = FakeDisplaySystem()
        let subject = MirrorDimPowerController(system: system, brightness: FakePanelBrightness())
        let built = makePowerDisplay(1, builtin: true)
        #expect(throws: PowerControllerError.noMirrorTarget) {
            try subject.setEnabled(false, display: built, in: SystemSnapshot(displays: [built]), saved: nil)
        }
        #expect(system.journal.isEmpty)
    }

    @MainActor @Test func enableRestoresMirrorAndBrightness() throws {
        let system = FakeDisplaySystem()
        let brightness = FakePanelBrightness()
        brightness.values[1] = 0  // we dimmed it
        let subject = MirrorDimPowerController(system: system, brightness: brightness)

        let built = makePowerDisplay(1, builtin: true, active: false, power: .offMirrorDim, mirrorOf: 4)
        let master = makePowerDisplay(4, main: true)
        let saved = DisabledDisplayRecord(identity: built.identity, lastDisplayID: 1,
                                          method: .offMirrorDim, savedBrightness: 0.7,
                                          savedMirrorSource: master.identity)
        try subject.setEnabled(true, display: built,
                               in: SystemSnapshot(displays: [built, master]), saved: saved)
        #expect(system.journal == ["mirror:1<-4", "commit"])
        #expect(brightness.values[1] == 0.7)
    }

    @MainActor @Test func enableWithoutSavedMirrorDropsOurs() throws {
        let system = FakeDisplaySystem()
        let brightness = FakePanelBrightness()
        let subject = MirrorDimPowerController(system: system, brightness: brightness)
        let built = makePowerDisplay(1, builtin: true, active: false, power: .offMirrorDim, mirrorOf: 4)
        let master = makePowerDisplay(4, main: true)
        try subject.setEnabled(true, display: built,
                               in: SystemSnapshot(displays: [built, master]), saved: nil)
        #expect(system.journal == ["mirror:1<-nil", "commit"])
        #expect(brightness.setCalls == [.init(id: 1, value: 0.5)])  // middle-of-range fallback
    }
}
