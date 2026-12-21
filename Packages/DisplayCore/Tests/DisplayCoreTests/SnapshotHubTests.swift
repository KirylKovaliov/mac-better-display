import CoreGraphics
import Foundation
import Testing

@testable import DisplayCore

@MainActor
struct SnapshotHubTests {
    private func snapshot(_ ids: [CGDirectDisplayID]) -> SystemSnapshot {
        SystemSnapshot(displays: ids.map { id in
            DisplayState(id: id,
                         identity: DisplayIdentity(vendorID: 1, productID: id, serialNumber: id,
                                                   alphanumericSerial: nil, uuid: nil, isBuiltin: false,
                                                   productName: "", manufactureYear: nil,
                                                   manufactureWeek: nil, portHint: nil),
                         isOnline: true, isActive: true, isMain: id == ids.first,
                         mirrorOf: nil, bounds: .zero, rotation: 0,
                         currentMode: nil, availableModes: [])
        }, capturedAt: Date(timeIntervalSince1970: 0))
    }

    @Test func handlersRunInPriorityThenSubscriptionOrder() {
        let hub = SnapshotHub()
        var order: [String] = []
        _ = hub.subscribe(.ui) { _ in order.append("ui") }
        _ = hub.subscribe(.hardware) { _ in order.append("ddc") }
        _ = hub.subscribe(.safety) { _ in order.append("watchdog-1") }
        _ = hub.subscribe(.safety) { _ in order.append("watchdog-2") }
        _ = hub.subscribe(.automation) { _ in order.append("triggers") }

        hub.publish(SnapshotChange(previous: nil, current: snapshot([1]), displaySetChanged: true))
        #expect(order == ["watchdog-1", "watchdog-2", "ddc", "triggers", "ui"])
    }

    @Test func tokenUnsubscribeStopsDelivery() {
        let hub = SnapshotHub()
        var hits = 0
        let token = hub.subscribe(.ui) { _ in hits += 1 }
        _ = hub.subscribe(.hardware) { _ in hits += 100 }

        let change = SnapshotChange(previous: nil, current: snapshot([1]), displaySetChanged: false)
        hub.publish(change)
        #expect(hits == 101)
        token.cancel()
        hub.publish(change)
        #expect(hits == 201)
        token.cancel()   // double cancel is harmless
        hub.publish(change)
        #expect(hits == 301)
    }

    @Test func changeCarriesPreviousAndFlags() throws {
        let hub = SnapshotHub()
        var received: [SnapshotChange] = []
        _ = hub.subscribe(.ui) { received.append($0) }

        let first = snapshot([1, 2])
        hub.publish(SnapshotChange(previous: nil, current: first, displaySetChanged: true))
        let second = snapshot([1])
        hub.publish(SnapshotChange(previous: first, current: second,
                                   displaySetChanged: true, causedByApply: true))

        #expect(received.count == 2)
        #expect(received[0].previous == nil)
        #expect(received[0].current == first)
        #expect(received[1].previous == first)
        #expect(received[1].causedByApply)
    }

    @Test func priorityOrderingIsStrict() {
        #expect(SnapshotHub.Priority.safety < .hardware)
        #expect(SnapshotHub.Priority.hardware < .brightness)
        #expect(SnapshotHub.Priority.brightness < .automation)
        #expect(SnapshotHub.Priority.automation < .ui)
    }
}
