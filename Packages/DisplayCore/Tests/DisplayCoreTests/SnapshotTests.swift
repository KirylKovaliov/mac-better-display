import CoreGraphics
import Foundation
import Testing

@testable import DisplayCore

struct SnapshotTests {
    private func display(_ id: CGDirectDisplayID,
                         serial: UInt32? = nil,
                         isActive: Bool = true,
                         isMain: Bool = false,
                         mirrorOf: CGDirectDisplayID? = nil,
                         power: PowerState = .on) -> DisplayState {
        DisplayState(id: id,
                     identity: DisplayIdentity(vendorID: 0x1E6D, productID: UInt32(id),
                                               serialNumber: serial ?? id * 100,
                                               alphanumericSerial: nil, uuid: nil, isBuiltin: false,
                                               productName: "LG", manufactureYear: nil,
                                               manufactureWeek: nil, portHint: nil),
                     isOnline: true, isActive: isActive, powerState: power, isMain: isMain,
                     mirrorOf: mirrorOf, bounds: .zero, rotation: 0,
                     currentMode: nil, availableModes: [])
    }

    // MARK: - Display set signature

    @Test func signatureIgnoresMirroringMainAndPowerChanges() {
        let before = SystemSnapshot(displays: [display(1, isMain: true), display(2)], capturedAt: .now)
        var mirrored = display(2)
        mirrored.mirrorOf = 1
        var poweredOff = display(1, isMain: true)
        poweredOff.powerState = .offSkyLight
        let after = SystemSnapshot(displays: [poweredOff, mirrored], capturedAt: .now)

        #expect(DisplaySetSignature(snapshot: before) == DisplaySetSignature(snapshot: after))
    }

    @Test func signatureChangesWhenDisplaysComeAndGo() {
        let two = SystemSnapshot(displays: [display(1), display(2)], capturedAt: .now)
        let one = SystemSnapshot(displays: [display(1)], capturedAt: .now)
        let replaced = SystemSnapshot(displays: [display(1), display(3)], capturedAt: .now)
        #expect(DisplaySetSignature(snapshot: two) != DisplaySetSignature(snapshot: one))
        #expect(DisplaySetSignature(snapshot: two) != DisplaySetSignature(snapshot: replaced))
        // Order of displays in the snapshot must not matter.
        let swapped = SystemSnapshot(displays: [display(2), display(1)], capturedAt: .now)
        #expect(DisplaySetSignature(snapshot: two) == DisplaySetSignature(snapshot: swapped))
    }

    @Test func builtinAlwaysPartOfSignature() {
        var builtin = display(0)
        builtin.identity = DisplayIdentity(vendorID: 0x610, productID: 0xA05F, serialNumber: nil,
                                           alphanumericSerial: nil, uuid: nil, isBuiltin: true,
                                           productName: "", manufactureYear: nil,
                                           manufactureWeek: nil, portHint: nil)
        let snapshot = SystemSnapshot(displays: [builtin, display(1)], capturedAt: .now)
        // "7789:1:100" is the external display's key, "builtin" the lid display.
        #expect(DisplaySetSignature(snapshot: snapshot).keys == ["7789:1:100", "builtin"])
    }

    // MARK: - Redaction

    @Test func redactedDropsSerials() {
        let snapshot = SystemSnapshot(displays: [display(1, serial: 111111)], capturedAt: .now)
        let redacted = snapshot.redacted()
        #expect(redacted.displays[0].identity.serialNumber == nil)
        #expect(redacted.displays[0].identity.alphanumericSerial == nil)
        // Everything else survives.
        #expect(redacted.displays[0].identity.productName == "LG")
        #expect(redacted.displays[0].id == 1)
        // The original is untouched.
        #expect(snapshot.displays[0].identity.serialNumber == 111111)
    }

    // MARK: - SystemSnapshot lookups

    @Test func mainDisplayAndLookup() throws {
        let snapshot = SystemSnapshot(displays: [display(1), display(2, isMain: true)], capturedAt: .now)
        #expect(snapshot.mainDisplay?.id == 2)
        #expect(snapshot.display(1)?.id == 1)
        #expect(snapshot.display(99) == nil)
        #expect(SystemSnapshot.empty.mainDisplay == nil)
    }
}

struct PowerGuardTests {
    private func snapshot(_ pairs: [(CGDirectDisplayID, Bool)]) -> SystemSnapshot {
        SystemSnapshot(displays: pairs.map { id, active in
            DisplayState(id: id,
                         identity: DisplayIdentity(vendorID: 1, productID: id, serialNumber: id,
                                                   alphanumericSerial: nil, uuid: nil, isBuiltin: false,
                                                   productName: "", manufactureYear: nil,
                                                   manufactureWeek: nil, portHint: nil),
                         isOnline: true, isActive: active, powerState: .on, isMain: active,
                         mirrorOf: nil, bounds: .zero, rotation: 0,
                         currentMode: nil, availableModes: [])
        }, capturedAt: .now)
    }

    private func isNoDisplays(_ result: Result<Void, PowerError>) -> Bool {
        if case .failure(.wouldLeaveNoDisplays) = result { return true }
        return false
    }

    @Test func turningOffOneOfTwoActivePasses() throws {
        let current = snapshot([(1, true), (2, true)])
        #expect(try PowerGuard.validate(final: [1: .on, 2: .offSkyLight], snapshot: current).get() == ())
    }

    @Test func turningOffTheOnlyActiveDisplayFails() {
        let current = snapshot([(1, true), (2, false)])   // 2 is an inactive mirror slave
        #expect(isNoDisplays(PowerGuard.validate(final: [1: .offSkyLight, 2: .on], snapshot: current)))
    }

    @Test func emptyFinalSetFails() {
        let current = snapshot([(1, true)])
        #expect(isNoDisplays(PowerGuard.validate(final: [:], snapshot: current)))
        #expect(isNoDisplays(PowerGuard.validate(final: [1: .offMirrorDim], snapshot: current)))
    }

    @Test func newlyConnectedDisplayAssumedActive() throws {
        // id 9 not in snapshot yet: must count as a lit display.
        let current = snapshot([(1, true)])
        #expect(try PowerGuard.validate(final: [1: .offSkyLight, 9: .on], snapshot: current).get() == ())
    }
}
