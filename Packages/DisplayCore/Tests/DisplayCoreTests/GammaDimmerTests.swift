import CoreGraphics
import Foundation
import Testing

@testable import DisplayCore

final class FakeGammaControl: GammaControlling, @unchecked Sendable {
    var tables: [CGDirectDisplayID: GammaTables] = [:]
    var missingOriginals: Set<CGDirectDisplayID> = []
    private(set) var readCounts: [CGDirectDisplayID: Int] = [:]
    private(set) var writes: [(id: CGDirectDisplayID, tables: GammaTables)] = []
    private(set) var restoreColorSyncCalls = 0

    func transferTable(for id: CGDirectDisplayID) -> GammaTables? {
        readCounts[id, default: 0] += 1
        guard !missingOriginals.contains(id) else { return nil }
        return tables[id]
    }

    func setTransferTable(_ tables: GammaTables, for id: CGDirectDisplayID) -> Bool {
        writes.append((id, tables))
        return true
    }

    func restoreColorSync() { restoreColorSyncCalls += 1 }

    func resetWrites() { writes.removeAll() }
}

struct GammaDimmerTests {
    /// A linear ramp, exact halves when scaled.
    private var ramp: GammaTables {
        GammaTables(red: [0, 0.5, 1], green: [0, 0.5, 1], blue: [0, 0.5, 1])
    }

    @Test func scaledMultipliesEveryChannelAndKeepsTheFloor() {
        let half = GammaMath.scaled(ramp, brightness: 0.5)
        #expect(half.red == [0, 0.25, 0.5])
        #expect(half.blue == [0, 0.25, 0.5])

        // The floor keeps the panel visible at slider zero: never below 0.15.
        let black = GammaMath.scaled(ramp, brightness: 0)
        #expect(black.red == [0, 0.075, 0.15])
        // Values above 1 clamp to the original curve.
        #expect(GammaMath.scaled(ramp, brightness: 2).red == ramp.red)
    }

    @MainActor @Test func readsTheOriginalTableOnceAndWritesTheScaledCopy() {
        let hub = SnapshotHub()
        let control = FakeGammaControl()
        control.tables = [2: ramp]
        let dimmer = GammaDimmer(hub: hub, control: control)

        #expect(dimmer.setBrightness(0.5, for: 2))
        #expect(dimmer.setBrightness(0.4, for: 2))
        #expect(control.readCounts[2] == 1)
        #expect(control.writes.map(\.tables.red) == [[0, 0.25, 0.5], [0, 0.2, 0.4]])
        #expect(dimmer.brightness(for: 2) == 0.4)
    }

    @MainActor @Test func levelOnePutsTheOriginalTableBack() {
        let hub = SnapshotHub()
        let control = FakeGammaControl()
        control.tables = [2: ramp]
        let dimmer = GammaDimmer(hub: hub, control: control)

        dimmer.setBrightness(0.5, for: 2)
        dimmer.setBrightness(1.0, for: 2)
        #expect(control.writes.last?.tables == ramp)
        #expect(dimmer.brightness(for: 2) == nil)
    }

    @MainActor @Test func displaySetChangesReapplyStoredLevels() {
        let hub = SnapshotHub()
        let control = FakeGammaControl()
        control.tables = [2: ramp]
        let dimmer = GammaDimmer(hub: hub, control: control)
        dimmer.start()

        dimmer.setBrightness(0.5, for: 2)
        let afterSet = control.writes.count

        // A reconfiguration resets the tables — the level must be pushed again.
        let snapshot = SystemSnapshot(displays: [makePowerDisplay(2)])
        hub.publish(SnapshotChange(previous: .empty, current: snapshot, displaySetChanged: true))
        #expect(control.writes.count == afterSet + 1)
        #expect(control.writes.last?.tables.red == [0, 0.25, 0.5])

        // The same set without a reconfiguration changes nothing.
        hub.publish(SnapshotChange(previous: snapshot, current: snapshot, displaySetChanged: false))
        #expect(control.writes.count == afterSet + 1)
    }

    @MainActor @Test func vanishedDisplaysAreForgotten() {
        let hub = SnapshotHub()
        let control = FakeGammaControl()
        control.tables = [2: ramp]
        let dimmer = GammaDimmer(hub: hub, control: control)
        dimmer.start()
        dimmer.setBrightness(0.5, for: 2)

        hub.publish(SnapshotChange(previous: .empty, current: SystemSnapshot(displays: [makePowerDisplay(1, builtin: true)]),
                                   displaySetChanged: true))
        #expect(dimmer.brightness(for: 2) == nil)

        // Coming back, the dimmer starts clean — no ghost level re-applied to a stranger.
        control.resetWrites()
        hub.publish(SnapshotChange(previous: .empty, current: SystemSnapshot(displays: [makePowerDisplay(2)]),
                                   displaySetChanged: true))
        #expect(control.writes.isEmpty)
    }

    @MainActor @Test func restoreAllReturnsFactoryTables() {
        let hub = SnapshotHub()
        let control = FakeGammaControl()
        control.tables = [2: ramp]
        let dimmer = GammaDimmer(hub: hub, control: control)
        dimmer.setBrightness(0.3, for: 2)
        control.resetWrites()

        dimmer.restoreAll()
        #expect(control.writes.map(\.tables) == [ramp])
        #expect(control.restoreColorSyncCalls == 1)
    }

    @MainActor @Test func displayWithoutAReadableTableCannotBeDimmed() {
        let hub = SnapshotHub()
        let control = FakeGammaControl()
        control.missingOriginals = [2]
        let dimmer = GammaDimmer(hub: hub, control: control)

        #expect(!dimmer.setBrightness(0.5, for: 2))
        #expect(control.writes.isEmpty)
    }
}
