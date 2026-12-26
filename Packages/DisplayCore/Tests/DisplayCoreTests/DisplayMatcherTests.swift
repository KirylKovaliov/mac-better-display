import CoreGraphics
import Foundation
import Testing

@testable import DisplayCore

/// Fixtures for docs/reference/data-model.md «Matching» test list: two identical LGs
/// with different serials, identical units without serials, port changes, built-in,
/// LG 30470 vs 30471.
private func lg(product: UInt32, serial: UInt32?, uuid: String? = nil,
                port: String? = nil, year: Int? = 2020, week: Int? = 11) -> DisplayIdentity {
    DisplayIdentity(vendorID: 0x1E6D, productID: product, serialNumber: serial,
                    alphanumericSerial: nil, uuid: uuid, isBuiltin: false,
                    productName: "LG HDR 4K", manufactureYear: year, manufactureWeek: week,
                    portHint: port)
}

private func builtin() -> DisplayIdentity {
    DisplayIdentity(vendorID: 0x610, productID: 41055, serialNumber: nil, alphanumericSerial: nil,
                    uuid: nil, isBuiltin: true, productName: "Color LCD", manufactureYear: nil,
                    manufactureWeek: nil, portHint: nil)
}

private func state(_ id: CGDirectDisplayID, _ identity: DisplayIdentity, main: Bool = false,
                   bounds: CGRect = .zero, mirrorOf: CGDirectDisplayID? = nil,
                   power: PowerState = .on) -> DisplayState {
    DisplayState(id: id, identity: identity, isOnline: true, isActive: true, powerState: power,
                 isMain: main, mirrorOf: mirrorOf, bounds: bounds, rotation: 0,
                 currentMode: nil, availableModes: [])
}

private func profile(_ configs: [DisplayConfig], autoApply: Bool = false) -> Profile {
    Profile(name: "Test", autoApply: autoApply, displays: configs)
}

@Suite("DisplayMatcher")
struct DisplayMatcherTests {
    @Test("score table rows from data-model.md")
    func scores() {
        // Both built-in: immediate match.
        #expect(DisplayMatcher.score(builtin(), builtin()) == 1000)
        #expect(DisplayMatcher.score(builtin(), lg(product: 30470, serial: 1)) == 0)
        // Different product (the LG 30470 vs 30471 pair): mandatory condition fails.
        #expect(DisplayMatcher.score(lg(product: 30470, serial: 1), lg(product: 30471, serial: 1)) == 0)
        // Serials differ: definitely another monitor.
        #expect(DisplayMatcher.score(lg(product: 30470, serial: 1), lg(product: 30470, serial: 2)) == 0)
        // uuid dominates: base 1 + serial 50 + uuid 100 + year/week 5 = 156.
        let stored = lg(product: 30470, serial: 1, uuid: "A87B")
        #expect(DisplayMatcher.score(stored, lg(product: 30470, serial: 1, uuid: "A87B")) == 156)
        // Same serial, no uuid: 1 + 50 + 5.
        #expect(DisplayMatcher.score(lg(product: 30470, serial: 1), lg(product: 30470, serial: 1)) == 56)
        // No serials on either side: year+week only, but above the threshold.
        #expect(DisplayMatcher.score(lg(product: 30470, serial: nil), lg(product: 30470, serial: nil)) == 6)
        // One serial nil: no serial bonus, still a candidate.
        #expect(DisplayMatcher.score(lg(product: 30470, serial: 1), lg(product: 30470, serial: nil)) == 6)
        // portHint adds 3.
        #expect(DisplayMatcher.score(lg(product: 30470, serial: nil, port: "dispext0"),
                                     lg(product: 30470, serial: nil, port: "dispext0")) == 9)
    }

    @Test("two identical LGs with different serials do not swap")
    func identicalModelsDifferentSerials() {
        let left = lg(product: 30470, serial: 111, port: "dispext0")
        let right = lg(product: 30470, serial: 222, port: "dispext1")
        let system = SystemSnapshot(displays: [
            state(0x2, right, main: true),   // swapped order on purpose
            state(0x4, left),
        ])
        let result = DisplayMatcher.match(
            profile: profile([DisplayConfig(identity: left), DisplayConfig(identity: right)]),
            snapshot: system)
        guard case .exact(let map) = result else {
            Issue.record("expected exact, got \(result)"); return
        }
        #expect(map[left] == 0x4)
        #expect(map[right] == 0x2)
    }

    @Test("identical units without serials: the port decides which display a row gets")
    func noSerialsPortDecides() {
        // Without serials the two units are one identity (the known limitation in
        // data-model.md); the port hint picks the display for that single row.
        let row = lg(product: 30470, serial: nil, port: "dispext1", year: nil, week: nil)
        let onPort0 = state(0x2, lg(product: 30470, serial: nil, port: "dispext0", year: nil, week: nil))
        let onPort1 = state(0x4, lg(product: 30470, serial: nil, port: "dispext1", year: nil, week: nil))
        let result = DisplayMatcher.match(profile: profile([DisplayConfig(identity: row)]),
                                          snapshot: SystemSnapshot(displays: [onPort0, onPort1]))
        guard case .extraDisplays(let map, let extra) = result else {
            Issue.record("expected extraDisplays, got \(result)"); return
        }
        #expect(map[row] == 0x4)
        #expect(extra == [0x2])
    }

    @Test("no serials and no ports: ambiguous, never auto-applied")
    func ambiguousWithoutTieBreakers() {
        // Two rows that fit both displays with equal scores: both assignments tie.
        let a = DisplayIdentity(vendorID: 0x1E6D, productID: 30470, serialNumber: nil,
                                alphanumericSerial: "A", uuid: nil, isBuiltin: false,
                                productName: "LG", manufactureYear: nil, manufactureWeek: nil,
                                portHint: nil)
        let b = DisplayIdentity(vendorID: 0x1E6D, productID: 30470, serialNumber: nil,
                                alphanumericSerial: "B", uuid: nil, isBuiltin: false,
                                productName: "LG", manufactureYear: nil, manufactureWeek: nil,
                                portHint: nil)
        let displayA = state(0x2, lg(product: 30470, serial: nil, year: nil, week: nil))
        let displayB = state(0x4, lg(product: 30470, serial: nil, year: nil, week: nil))
        let result = DisplayMatcher.match(
            profile: profile([DisplayConfig(identity: a), DisplayConfig(identity: b)]),
            snapshot: SystemSnapshot(displays: [displayA, displayB]))
        #expect(result == .ambiguous)
    }

    @Test("a monitor moved to another port still matches by serial")
    func changedPort() {
        let stored = lg(product: 30470, serial: 111, port: "dispext0")
        let now = lg(product: 30470, serial: 111, port: "dispext1")
        let result = DisplayMatcher.match(
            profile: profile([DisplayConfig(identity: stored)]),
            snapshot: SystemSnapshot(displays: [state(0x4, now)]))
        guard case .exact(let map) = result else {
            Issue.record("expected exact, got \(result)"); return
        }
        #expect(map[stored] == 0x4)
    }

    @Test("the built-in display matches itself")
    func builtinMatches() {
        let result = DisplayMatcher.match(
            profile: profile([DisplayConfig(identity: builtin()),
                                     DisplayConfig(identity: lg(product: 30470, serial: 1))]),
            snapshot: SystemSnapshot(displays: [state(0x1, builtin(), main: true),
                                                state(0x2, lg(product: 30470, serial: 1))]))
        guard case .exact(let map) = result else {
            Issue.record("expected exact, got \(result)"); return
        }
        #expect(map[builtin()] == 0x1)
    }

    @Test("a profile display that is not connected gives .partial")
    func partialMatch() {
        let left = lg(product: 30470, serial: 111)
        let right = lg(product: 30471, serial: 222)
        let result = DisplayMatcher.match(
            profile: profile([DisplayConfig(identity: left), DisplayConfig(identity: right)]),
            snapshot: SystemSnapshot(displays: [state(0x2, left, main: true)]))
        guard case .partial(let map, let missing) = result else {
            Issue.record("expected partial, got \(result)"); return
        }
        #expect(map[left] == 0x2)
        #expect(missing == [right])
    }

    @Test("an extra connected monitor gives .extraDisplays")
    func extraDisplays() {
        let left = lg(product: 30470, serial: 111)
        let third = lg(product: 30471, serial: 333)
        let result = DisplayMatcher.match(
            profile: profile([DisplayConfig(identity: left)]),
            snapshot: SystemSnapshot(displays: [state(0x2, left, main: true), state(0x6, third)]))
        guard case .extraDisplays(let map, let extra) = result else {
            Issue.record("expected extraDisplays, got \(result)"); return
        }
        #expect(map[left] == 0x2)
        #expect(extra == [0x6])
    }

    @Test("unplugged ghosts and our disabled displays do not count as extra")
    func ghostsAndDisabledAreNotExtra() {
        let left = lg(product: 30470, serial: 111)
        var ghost = state(0x8, lg(product: 30471, serial: 333))
        ghost.cablePresent = false
        let disabled = state(0x9, lg(product: 30471, serial: 444), power: .offSkyLight)
        // A disabled display of a model the profile does not know is still connected,
        // so it is extra; the ghost is not.
        let result = DisplayMatcher.match(
            profile: profile([DisplayConfig(identity: left)]),
            snapshot: SystemSnapshot(displays: [state(0x2, left, main: true), ghost, disabled]))
        guard case .extraDisplays(_, let extra) = result else {
            Issue.record("expected extraDisplays, got \(result)"); return
        }
        #expect(extra == [0x9])
    }
}

@MainActor
@Suite("ProfileCapture")
struct ProfileCaptureTests {
    @Test("three displays: all fields filled, coordinates relative to the main one")
    func captureThreeDisplays() throws {
        let built = builtin()
        let left = lg(product: 30470, serial: 111)
        let right = lg(product: 30471, serial: 222)
        let mode = DisplayMode(ioModeID: 77, width: 1920, height: 1080, pixelWidth: 3840,
                               pixelHeight: 2160, refreshRate: 60, isUsableForDesktop: true,
                               isNative: true, isDefault: true)
        var leftState = state(0x2, left, bounds: CGRect(x: 1920, y: 0, width: 1920, height: 1080))
        leftState.currentMode = mode
        let snapshot = SystemSnapshot(displays: [
            state(0x1, built, main: true, bounds: CGRect(x: 0, y: 0, width: 1710, height: 1112)),
            leftState,
            state(0x4, right, bounds: CGRect(x: 3840, y: 0, width: 1920, height: 1080),
                  mirrorOf: 0x2, power: .offMirrorDim),
        ])
        let captured = ProfileCapture.make(name: "Desk", autoApply: true, from: snapshot,
                                           brightness: [left: 0.7, built: 0.4])

        #expect(captured.name == "Desk" && captured.autoApply)
        #expect(captured.displays.count == 3)
        #expect(captured.validate().isEmpty)
        #expect(captured.mainDisplay?.identity == built)

        let leftConfig = try #require(captured.display(left))
        #expect(leftConfig.enabled == true)
        #expect(leftConfig.origin == Point(x: 1920, y: 0))
        #expect(leftConfig.mode == ModeSpec(mode: mode))
        #expect(leftConfig.brightness == 0.7)
        // Mirrored onto 0x2 — the LG at 0x2. Explicit .none, not nil: nil would mean
        // «do not touch» when the profile is applied.
        #expect(leftConfig.mirrorOf == MirrorSetting.none)

        let rightConfig = try #require(captured.display(right))
        #expect(rightConfig.enabled == false)  // power .offMirrorDim
        #expect(rightConfig.mirrorOf == nil)   // disabled rows save no mirror
        #expect(rightConfig.volume == nil)

        let builtConfig = try #require(captured.display(built))
        #expect(builtConfig.origin == Point(x: 0, y: 0))
        #expect(builtConfig.brightness == 0.4)
        #expect(builtConfig.isMain == true)
    }

    @Test("options flags drop brightness and volume")
    func optionsFlags() throws {
        let left = lg(product: 30470, serial: 111)
        let snapshot = SystemSnapshot(displays: [state(0x2, left, main: true)])
        let captured = ProfileCapture.make(name: "Night", autoApply: false, from: snapshot,
                                           brightness: [left: 0.2], volume: [left: 0.5],
                                           options: CaptureOptions(includeBrightness: false,
                                                                    includeVolume: false))
        #expect(captured.display(left)?.brightness == nil)
        #expect(captured.display(left)?.volume == nil)
    }

    @Test("ghost displays are not captured")
    func ghostsExcluded() {
        var ghost = state(0x8, lg(product: 30471, serial: 333))
        ghost.cablePresent = false
        let captured = ProfileCapture.make(name: "X", autoApply: false,
                                           from: SystemSnapshot(displays: [ghost]))
        #expect(captured.displays.isEmpty)
    }
}
