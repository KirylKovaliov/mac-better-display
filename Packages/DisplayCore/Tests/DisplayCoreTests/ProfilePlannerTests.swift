import CoreGraphics
import Foundation
import Testing

@testable import DisplayCore

/// Fixtures for the planner: two LGs + built-in, bench-like but fictional serials.
private func pIdentity(_ product: UInt32, serial: UInt32?, builtin: Bool = false) -> DisplayIdentity {
    DisplayIdentity(vendorID: builtin ? 0x610 : 0x1E6D, productID: product, serialNumber: serial,
                    alphanumericSerial: nil, uuid: nil, isBuiltin: builtin,
                    productName: builtin ? "Color LCD" : "LG HDR 4K",
                    manufactureYear: nil, manufactureWeek: nil, portHint: nil)
}

private func pState(_ id: CGDirectDisplayID, _ identity: DisplayIdentity, main: Bool = false,
                    bounds: CGRect = .zero, mirrorOf: CGDirectDisplayID? = nil,
                    power: PowerState = .on, mode: DisplayMode? = nil) -> DisplayState {
    DisplayState(id: id, identity: identity, isOnline: true, isActive: power == .on,
                 powerState: power, isMain: main, mirrorOf: mirrorOf, bounds: bounds,
                 rotation: 0, currentMode: mode, availableModes: [])
}

private let fhd = DisplayMode(ioModeID: 32, width: 1920, height: 1080, pixelWidth: 1920,
                              pixelHeight: 1080, refreshRate: 60, isUsableForDesktop: true,
                              isNative: true, isDefault: true)
private let uhd = DisplayMode(ioModeID: 37, width: 3840, height: 2160, pixelWidth: 3840,
                              pixelHeight: 2160, refreshRate: 60, isUsableForDesktop: true,
                              isNative: true, isDefault: false)

private func config(_ identity: DisplayIdentity, enabled: Bool? = nil, isMain: Bool? = nil,
                    origin: Point? = nil, mode: ModeSpec? = nil,
                    mirrorOf: MirrorSetting? = nil, brightness: Double? = nil,
                    volume: Double? = nil) -> DisplayConfig {
    DisplayConfig(identity: identity, enabled: enabled, isMain: isMain, origin: origin,
                  mode: mode, mirrorOf: mirrorOf, brightness: brightness, volume: volume)
}

private func spec(_ mode: DisplayMode) -> ModeSpec { ModeSpec(mode: mode) }

@Suite("ProfilePlanner")
struct ProfilePlannerTests {
    private let left = pIdentity(30470, serial: 111)
    private let right = pIdentity(30471, serial: 222)
    private let builtin = pIdentity(41055, serial: nil, builtin: true)

    /// Desk: LG left main at (0,0), LG right at (1920,0), built-in off.
    private func desk() -> SystemSnapshot {
        SystemSnapshot(displays: [
            pState(0x2, left, main: true, bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                   mode: fhd),
            pState(0x4, right, bounds: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                   mode: fhd),
            pState(0x1, builtin, bounds: CGRect(x: 0, y: 1080, width: 1710, height: 1112),
                   power: .offSkyLight),
        ])
    }

    private func assign(_ pairs: [(DisplayIdentity, CGDirectDisplayID)]) -> Assignment {
        Dictionary(uniqueKeysWithValues: pairs)
    }

    @Test("a profile that matches the desk produces no steps")
    func noOpPlan() throws {
        let profile = Profile(name: "Desk", autoApply: false, displays: [
            config(left, enabled: true, isMain: true, origin: Point(x: 0, y: 0), mode: spec(fhd)),
            config(right, enabled: true, isMain: false, origin: Point(x: 1920, y: 0), mode: spec(fhd)),
            config(builtin, enabled: false),
        ])
        let plan = try ProfilePlanner.plan(
            from: desk(), profile: profile,
            assignment: assign([(left, 0x2), (right, 0x4), (builtin, 0x1)])
        ).get()
        // Only the DDC steps can remain — no brightness in the profile: nothing at all.
        #expect(plan.isEmpty)
    }

    @Test("enable comes before configure, disable after; DDC last")
    func stepOrder() throws {
        // Built-in back on at (0, 1080), left switched to UHD, right gets brightness.
        let profile = Profile(name: "P", autoApply: false, displays: [
            config(left, enabled: true, isMain: true, origin: Point(x: 0, y: 0), mode: spec(uhd)),
            config(right, enabled: true, origin: Point(x: 1920, y: 0), mode: spec(fhd),
                   brightness: 0.5),
            config(builtin, enabled: true, origin: Point(x: 0, y: 1080), volume: 0.3),
        ])
        let plan = try ProfilePlanner.plan(
            from: desk(), profile: profile,
            assignment: assign([(left, 0x2), (right, 0x4), (builtin, 0x1)])
        ).get()

        #expect(plan.kinds == ["enable", "configure", "setBrightness", "setVolume"])
        let batch = try #require(plan.configureBatch())
        #expect(batch.modes == [0x2: spec(uhd)])
        // UHD is 3840 wide: the right neighbor moves to the new edge (snap keeps it
        // adjacent, no gap).
        #expect(batch.origins[0x4] == Point(x: 3840, y: 0))
        #expect(batch.origins[0x2] == nil)  // main stays at (0, 0)
    }

    @Test("disabling the current main promotes another enabled display first")
    func disableMainPromotes() throws {
        // Left (current main) off, right stays on and is not named main.
        let profile = Profile(name: "P", autoApply: false, displays: [
            config(left, enabled: false),
            config(right, enabled: true),
        ])
        let plan = try ProfilePlanner.plan(
            from: desk(), profile: profile,
            assignment: assign([(left, 0x2), (right, 0x4)])
        ).get()
        #expect(plan.kinds == ["makeMain", "disable"])
        #expect(plan.first == .makeMain(0x4))
        #expect(plan.last == .disable(0x2))
    }

    @Test("a profile naming a new main promotes it after configuration")
    func promoteNamedMain() throws {
        // Coordinates are main-relative: with the right LG becoming main, the left
        // one sits at (-1920, 0) — where it physically already is, so only the
        // promotion step remains.
        let profile = Profile(name: "P", autoApply: false, displays: [
            config(left, enabled: true, origin: Point(x: -1920, y: 0)),
            config(right, enabled: true, isMain: true, origin: Point(x: 0, y: 0)),
        ])
        let plan = try ProfilePlanner.plan(
            from: desk(), profile: profile,
            assignment: assign([(left, 0x2), (right, 0x4)])
        ).get()
        #expect(plan.kinds == ["makeMain"])
        #expect(plan.first == .makeMain(0x4))
    }

    @Test("a plan that would leave no lit display is refused")
    func powerGuardRefuses() {
        let profile = Profile(name: "P", autoApply: false, displays: [
            config(left, enabled: false),
            config(right, enabled: false),
            config(builtin, enabled: false),
        ])
        let result = ProfilePlanner.plan(from: desk(), profile: profile,
                                         assignment: assign([(left, 0x2), (right, 0x4),
                                                             (builtin, 0x1)]))
        guard case .failure(let error) = result else {
            Issue.record("expected failure"); return
        }
        #expect(error == .wouldLeaveNoDisplays)
    }

    @Test("nil fields touch nothing; explicit .none breaks the mirror")
    func nilFieldsAndUnmirror() throws {
        // Left mirrors right on the desk; the profile says .none for left, nil for right.
        var snapshot = desk()
        snapshot = SystemSnapshot(displays: [
            pState(0x2, left, bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                   mirrorOf: 0x4, mode: fhd),
            pState(0x4, right, main: true, bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                   mode: fhd),
        ])
        let profile = Profile(name: "P", autoApply: false, displays: [
            config(left, mirrorOf: MirrorSetting.none),
            config(right, isMain: true),
        ])
        let plan = try ProfilePlanner.plan(
            from: snapshot, profile: profile,
            assignment: assign([(left, 0x2), (right, 0x4)])
        ).get()
        let batch = try #require(plan.configureBatch())
        #expect(batch.unmirror == [0x2])
        #expect(batch.modes.isEmpty)
        #expect(batch.origins.isEmpty)
    }

    @Test("mirror .of assigns the mirror pair; no mode steps for slaves")
    func mirrorAssignment() throws {
        let profile = Profile(name: "P", autoApply: false, displays: [
            config(left, enabled: true, isMain: true, origin: Point(x: 0, y: 0), mode: spec(uhd)),
            config(right, mirrorOf: .of(left)),
        ])
        let plan = try ProfilePlanner.plan(
            from: desk(), profile: profile,
            assignment: assign([(left, 0x2), (right, 0x4)])
        ).get()
        let batch = try #require(plan.configureBatch())
        #expect(batch.mirror == [MirrorPair(display: 0x4, source: 0x2)])
        #expect(Array(batch.modes.keys) == [0x2])
        #expect(batch.origins[0x4] == nil)  // a mirror slave gets no own coordinates
    }

    @Test("a display missing from the assignment is skipped (partial profile)")
    func partialSkipsMissing() throws {
        let profile = Profile(name: "P", autoApply: false, displays: [
            config(left, enabled: true, isMain: true, origin: Point(x: 0, y: 0), mode: spec(uhd)),
            config(right, enabled: true, origin: Point(x: 3840, y: 0)),
        ])
        let plan = try ProfilePlanner.plan(
            from: desk(), profile: profile,
            assignment: assign([(left, 0x2)])  // right not connected
        ).get()
        let batch = try #require(plan.configureBatch())
        #expect(batch.modes == [0x2: spec(uhd)])
        #expect(batch.origins.isEmpty)  // only the main is placed, it stays at (0, 0)
    }

    @Test("coordinates are recomputed with the new size, gaps closed, no overlap")
    func layoutAfterModeChange() throws {
        // Three displays in a row; the main switches from FHD (1920) to UHD (3840 wide).
        let profile = Profile(name: "P", autoApply: false, displays: [
            config(left, enabled: true, isMain: true, origin: Point(x: 0, y: 0), mode: spec(uhd)),
            config(right, enabled: true, origin: Point(x: 1920, y: 0)),
        ])
        let plan = try ProfilePlanner.plan(
            from: desk(), profile: profile,
            assignment: assign([(left, 0x2), (right, 0x4)])
        ).get()
        let batch = try #require(plan.configureBatch())
        // The saved 1920 would now overlap the UHD main: pushed to its right edge.
        #expect(batch.origins[0x4] == Point(x: 3840, y: 0))
    }
}

extension Array where Element == PlanStep {
    /// Step case names in order, e.g. ["enable", "configure", "setVolume"].
    var kinds: [String] {
        map { step in
            switch step {
            case .enable: "enable"
            case .makeMain: "makeMain"
            case .configure: "configure"
            case .disable: "disable"
            case .setBrightness: "setBrightness"
            case .setContrast: "setContrast"
            case .setVolume: "setVolume"
            }
        }
    }

    /// The single `.configure` batch of the plan, if any.
    func configureBatch() -> ConfigurationBatch? {
        let batches = compactMap { step -> ConfigurationBatch? in
            if case .configure(let batch) = step { batch } else { nil }
        }
        return batches.count == 1 ? batches[0] : nil
    }
}

@Suite("ArrangementMath.layout")
struct LayoutTests {
    private let main: CGDirectDisplayID = 0x2
    private let other: CGDirectDisplayID = 0x4
    private let fhd = Size(width: 1920, height: 1080)

    @Test("the main display is pinned to (0, 0)")
    func mainAnchored() {
        let placed = ArrangementMath.layout(
            relativeOrigins: [main: Point(x: 100, y: 100)],
            sizes: [main: fhd], main: main)
        #expect(placed == [main: Point(x: 0, y: 0)])
    }

    @Test("a small gap is closed, a large one is kept")
    func gapSnapping() {
        // Gap of 20 points (≤ tolerance 24): closed.
        var placed = ArrangementMath.layout(
            relativeOrigins: [main: Point(x: 0, y: 0), other: Point(x: 1940, y: 0)],
            sizes: [main: fhd, other: fhd], main: main)
        #expect(placed[other] == Point(x: 1920, y: 0))
        // Gap of 200: left as is.
        placed = ArrangementMath.layout(
            relativeOrigins: [main: Point(x: 0, y: 0), other: Point(x: 2120, y: 0)],
            sizes: [main: fhd, other: fhd], main: main)
        #expect(placed[other] == Point(x: 2120, y: 0))
    }

    @Test("an overlap is resolved by the smallest push")
    func overlapPushed() {
        // 1900 overlaps the 1920-wide main by 20 → pushed right to the main's edge.
        let placed = ArrangementMath.layout(
            relativeOrigins: [main: Point(x: 0, y: 0), other: Point(x: 1900, y: 0)],
            sizes: [main: fhd, other: fhd], main: main)
        #expect(placed[other] == Point(x: 1920, y: 0))
    }

    @Test("a display under the main snaps by its bottom edge")
    func verticalSnap() {
        let placed = ArrangementMath.layout(
            relativeOrigins: [main: Point(x: 0, y: 0), other: Point(x: 100, y: 1092)],
            sizes: [main: fhd, other: fhd], main: main)
        #expect(placed[other] == Point(x: 100, y: 1080))
    }
}
