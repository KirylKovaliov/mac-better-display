import CoreGraphics
import Foundation
import Testing

@testable import DisplayCore

private func vIdentity(_ product: UInt32, serial: UInt32, builtin: Bool = false) -> DisplayIdentity {
    DisplayIdentity(vendorID: builtin ? 0x610 : 0x1E6D, productID: product, serialNumber: serial,
                    alphanumericSerial: nil, uuid: nil, isBuiltin: builtin,
                    productName: builtin ? "Color LCD" : "LG HDR 4K",
                    manufactureYear: nil, manufactureWeek: nil, portHint: nil)
}

private func vState(_ id: CGDirectDisplayID, _ identity: DisplayIdentity, main: Bool = false,
                    bounds: CGRect = .zero, mirrorOf: CGDirectDisplayID? = nil,
                    power: PowerState = .on, mode: DisplayMode? = nil) -> DisplayState {
    DisplayState(id: id, identity: identity, isOnline: true, isActive: power == .on,
                 powerState: power, isMain: main, mirrorOf: mirrorOf, bounds: bounds,
                 rotation: 0, currentMode: mode, availableModes: [])
}

private let vFhd = DisplayMode(ioModeID: 32, width: 1920, height: 1080, pixelWidth: 1920,
                               pixelHeight: 1080, refreshRate: 60, isUsableForDesktop: true,
                               isNative: true, isDefault: true)
private let vUhd = DisplayMode(ioModeID: 37, width: 3840, height: 2160, pixelWidth: 3840,
                               pixelHeight: 2160, refreshRate: 60, isUsableForDesktop: true,
                               isNative: true, isDefault: false)

@Suite("ProfileVerifier")
struct ProfileVerifierTests {
    private let left = vIdentity(30470, serial: 111)
    private let right = vIdentity(30471, serial: 222)

    private func desk() -> SystemSnapshot {
        SystemSnapshot(displays: [
            vState(0x2, left, main: true, bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                   mode: vFhd),
            vState(0x4, right, bounds: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                   mode: vFhd),
        ])
    }

    private var assignment: Assignment {
        [left: 0x2, right: 0x4]
    }

    private func row(_ identity: DisplayIdentity, enabled: Bool? = nil, isMain: Bool? = nil,
                     origin: Point? = nil, mode: ModeSpec? = nil,
                     mirrorOf: MirrorSetting? = nil) -> DisplayConfig {
        DisplayConfig(identity: identity, enabled: enabled, isMain: isMain, origin: origin,
                      mode: mode, mirrorOf: mirrorOf)
    }

    @Test("a snapshot matching the profile yields an empty diff")
    func matching() {
        let profile = Profile(name: "Desk", autoApply: false, displays: [
            row(left, enabled: true, isMain: true, origin: Point(x: 0, y: 0),
                mode: ModeSpec(mode: vFhd), mirrorOf: MirrorSetting.none),
            row(right, enabled: true, origin: Point(x: 1920, y: 0),
                mode: ModeSpec(mode: vFhd), mirrorOf: MirrorSetting.none),
        ])
        #expect(ProfileVerifier.diff(profile: profile, assignment: assignment,
                                     snapshot: desk()).isEmpty)
    }

    @Test("nil fields are «do not touch» — never deviations")
    func partialProfile() {
        // The desk is at FHD in another arrangement; a brightness-only-ish profile
        // (no mode/origin/main/power fields) still matches.
        let profile = Profile(name: "Night", autoApply: false, displays: [
            row(right),
        ])
        #expect(ProfileVerifier.diff(profile: profile, assignment: assignment,
                                     snapshot: desk()).isEmpty)
    }

    @Test("mode, power and main mismatches are reported")
    func mismatches() {
        let profile = Profile(name: "P", autoApply: false, displays: [
            row(left, enabled: false),                                  // on → .power
            row(right, isMain: true, mode: ModeSpec(mode: vUhd)),       // not main, fhd → .main + .mode
        ])
        let deviations = ProfileVerifier.diff(profile: profile, assignment: assignment,
                                              snapshot: desk())
        #expect(deviations.contains(.power(id: 0x2, expected: false, actual: .on)))
        #expect(deviations.contains(.main(id: 0x4, expected: true, actual: false)))
        #expect(deviations.contains {
            if case .mode(0x4, let spec, let actual) = $0 {
                return spec == ModeSpec(mode: vUhd) && actual == vFhd
            }
            return false
        })
    }

    @Test("origin deviation uses the layout result, not the raw saved offset")
    func originDeviation() {
        let profile = Profile(name: "P", autoApply: false, displays: [
            row(left, isMain: true, origin: Point(x: 0, y: 0)),
            row(right, origin: Point(x: 3000, y: 0)),   // saved further right than now
        ])
        let deviations = ProfileVerifier.diff(profile: profile, assignment: assignment,
                                              snapshot: desk())
        #expect(deviations.contains(.origin(id: 0x4, expected: Point(x: 3000, y: 0),
                                            actual: Point(x: 1920, y: 0))))
    }

    @Test("mirror expectations on both directions")
    func mirrors() {
        // The profile wants 0x4 mirroring 0x2; the desk is extended.
        let wantsMirror = Profile(name: "Mirror", autoApply: false, displays: [
            row(left, isMain: true),
            row(right, mirrorOf: .of(left)),
        ])
        let deviations = ProfileVerifier.diff(profile: wantsMirror, assignment: assignment,
                                              snapshot: desk())
        #expect(deviations.contains(.mirror(id: 0x4, expected: .of(left), actual: nil)))

        // The desk mirrors, the profile says explicitly «do not mirror».
        let mirrored = SystemSnapshot(displays: [
            vState(0x2, left, main: true, bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                   mode: vFhd),
            vState(0x4, right, bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                   mirrorOf: 0x2, mode: vFhd),
        ])
        let wantsExtended = Profile(name: "Extend", autoApply: false, displays: [
            row(right, mirrorOf: MirrorSetting.none),
        ])
        #expect(ProfileVerifier.diff(profile: wantsExtended, assignment: assignment,
                                     snapshot: mirrored)
            .contains(.mirror(id: 0x4, expected: MirrorSetting.none, actual: 0x2)))
    }

    @Test("a mirror slave is not checked for its own mode or origin")
    func slaveSkipped() {
        let mirrored = SystemSnapshot(displays: [
            vState(0x2, left, main: true, bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                   mode: vFhd),
            // The slave reports the source's frame; the profile stored its old one.
            vState(0x4, right, bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                   mirrorOf: 0x2, mode: vFhd),
        ])
        let profile = Profile(name: "Mirror", autoApply: false, displays: [
            row(left, isMain: true, origin: Point(x: 0, y: 0)),
            row(right, origin: Point(x: 1920, y: 0), mode: ModeSpec(mode: vUhd),
                mirrorOf: .of(left)),
        ])
        #expect(ProfileVerifier.diff(profile: profile, assignment: assignment,
                                     snapshot: mirrored).isEmpty)
    }

    @Test("unassigned identities are not checked")
    func unassignedSkipped() {
        let gone = vIdentity(30472, serial: 333)
        let profile = Profile(name: "P", autoApply: false, displays: [
            row(gone, enabled: true, mode: ModeSpec(mode: vUhd)),
        ])
        #expect(ProfileVerifier.diff(profile: profile,
                                     assignment: [gone: 0x9],   // not in the snapshot
                                     snapshot: desk()).isEmpty)
    }
}
