import CoreGraphics
import Testing

@testable import DisplayCore

struct PowerGuardTests {
    private func states(_ displays: [DisplayState]) -> [CGDirectDisplayID: PowerState] {
        Dictionary(uniqueKeysWithValues: displays.map { ($0.id, $0.powerState) })
    }

    @Test func passesWhileOneDisplayStaysLit() {
        let built = makePowerDisplay(1, builtin: true)
        let external = makePowerDisplay(2, main: true)
        let snapshot = SystemSnapshot(displays: [built, external])
        #expect(isSuccess(PowerGuard.validate(final: [1: .offSkyLight, 2: .on], snapshot: snapshot)))
    }

    @Test func refusesWhenNothingWouldStayLit() {
        let built = makePowerDisplay(1, builtin: true)
        let snapshot = SystemSnapshot(displays: [built])
        #expect(isFailure(PowerGuard.validate(final: [1: .offSkyLight], snapshot: snapshot),
                          .wouldLeaveNoDisplays))
    }

    @Test func offMirrorDimDoesNotCountAsOn() {
        // Fallback path dims a mirror member: still zero lit pixels when it is the last.
        let built = makePowerDisplay(1, builtin: true, active: false, mirrorOf: 2)
        let external = makePowerDisplay(2, active: false, power: .offMirrorDim, main: true)
        let snapshot = SystemSnapshot(displays: [built, external])
        var final = states([built, external])
        final[2] = .offMirrorDim
        #expect(isFailure(PowerGuard.validate(final: final, snapshot: snapshot),
                          .wouldLeaveNoDisplays))
    }

    @Test func inactiveMirrorMemberDoesNotCountAsLit() {
        // The only display left "on" is a mirror slave — CG says inactive, no desktop.
        let slave = makePowerDisplay(1, active: false, mirrorOf: 2)
        let master = makePowerDisplay(2, active: false, power: .offSkyLight, main: true)
        let snapshot = SystemSnapshot(displays: [slave, master])
        #expect(isFailure(PowerGuard.validate(final: [1: .on, 2: .offSkyLight], snapshot: snapshot),
                          .wouldLeaveNoDisplays))
    }

    @Test func refusesBuiltinSwitchOffWithClosedLid() {
        let built = makePowerDisplay(1, builtin: true)
        let external = makePowerDisplay(2, main: true)
        let snapshot = SystemSnapshot(displays: [built, external], lidClosed: true)
        #expect(isFailure(PowerGuard.validate(final: [1: .offSkyLight, 2: .on], snapshot: snapshot),
                          .lidClosed))
    }

    @Test func keepsAlreadyOffBuiltinWithClosedLid() {
        // The lid rule blocks *switching off*, not plans that keep an off display off.
        let built = makePowerDisplay(1, builtin: true, active: false, power: .offSkyLight)
        let external = makePowerDisplay(2, main: true)
        let snapshot = SystemSnapshot(displays: [built, external], lidClosed: true)
        #expect(isSuccess(PowerGuard.validate(final: [1: .offSkyLight, 2: .on], snapshot: snapshot)))
    }

    @Test func closedLidStillDemandsALitDisplay() {
        // With the lid closed the guard must not let everything go dark either:
        // the built-in is inactive (mirrored off), the only external would switch off.
        let built = makePowerDisplay(1, builtin: true, active: false, mirrorOf: 2)
        let external = makePowerDisplay(2, main: true)
        let snapshot = SystemSnapshot(displays: [built, external], lidClosed: true)
        #expect(isFailure(PowerGuard.validate(final: [1: .on, 2: .offSkyLight], snapshot: snapshot),
                          .wouldLeaveNoDisplays))
    }

    @Test func unknownDisplaysCountAsActiveForTheGuard() {
        // Displays added by a plan but missing from the snapshot are newly connected.
        let snapshot = SystemSnapshot(displays: [makePowerDisplay(2, active: false, main: true)])
        #expect(isSuccess(PowerGuard.validate(final: [9: .on], snapshot: snapshot)))
    }

    @Test func disconnectedDisplayDoesNotCountAsLit() {
        // Our synthesized off-display: online false, active false.
        let off = makePowerDisplay(1, builtin: true, active: false, online: false, power: .offSkyLight)
        let snapshot = SystemSnapshot(displays: [off])
        #expect(isFailure(PowerGuard.validate(final: [1: .on], snapshot: snapshot),
                          .wouldLeaveNoDisplays))
    }

    @Test func ghostOfUnpluggedDisplayDoesNotAuthorizeTurningOffTheLastRealOne() {
        // CG still lists the unplugged external online (even active, hardware.md
        // 2026-12-25) while the port HPD says the cable is out; turning the built-in
        // off behind it would leave the user in the dark.
        let built = makePowerDisplay(1, builtin: true)
        let ghost = makePowerDisplay(2, cablePresent: false, main: true)
        let snapshot = SystemSnapshot(displays: [built, ghost])
        #expect(isFailure(PowerGuard.validate(final: [1: .offSkyLight, 2: .on], snapshot: snapshot),
                          .wouldLeaveNoDisplays))
    }

    @Test func headlessPhantomAuthorizesNothing() {
        // CG's invented EDID-less display is not pixels; the built-in must stay on.
        let built = makePowerDisplay(1, builtin: true)
        let snapshot = SystemSnapshot(displays: [built, makePhantomDisplay(0xf)])
        #expect(isFailure(PowerGuard.validate(final: [1: .offSkyLight, 0xf: .on], snapshot: snapshot),
                          .wouldLeaveNoDisplays))
    }

    @Test func sleepingExternalAuthorizesTurningTheBuiltinOff() {
        // Asleep is not gone: the external wakes with the panel and shows the desktop.
        let built = makePowerDisplay(1, builtin: true)
        let sleeping = makePowerDisplay(2, active: false, asleep: true, cablePresent: true, main: true)
        let snapshot = SystemSnapshot(displays: [built, sleeping])
        #expect(isSuccess(PowerGuard.validate(final: [1: .offSkyLight, 2: .on], snapshot: snapshot)))
    }

    @Test func emptyFinalSetFails() {
        let snapshot = SystemSnapshot(displays: [makePowerDisplay(1)])
        #expect(isFailure(PowerGuard.validate(final: [:], snapshot: snapshot),
                          .wouldLeaveNoDisplays))
    }
}
