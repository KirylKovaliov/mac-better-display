import Foundation
import Testing

@testable import DisplayCore

/// A registry whose lid/power answers the test flips to drive the reconcile paths
/// without touching real hardware state.
private final class FakeEventRegistry: IORegistryReading, @unchecked Sendable {
    var clamshell: Bool?
    var power: PowerSource?
    init(clamshell: Bool? = false, power: PowerSource? = .ac) {
        self.clamshell = clamshell
        self.power = power
    }

    func framebufferInfo(for location: String) -> FramebufferInfo? { nil }
    func clamshellClosed() -> Bool? { clamshell }
    func powerSource() -> PowerSource? { power }
    func portLinks() -> [PortLink] { [] }
}

@MainActor
private final class Collector {
    private(set) var events: [SystemEvent] = []

    func consume(_ stream: AsyncStream<SystemEvent>) {
        Task { [weak self] in
            for await event in stream {
                self?.events.append(event)
            }
        }
    }
}

private func settle() async throws {
    // The stream hops through the cooperative pool; a beat is enough to drain it.
    try await Task.sleep(for: .milliseconds(100))
}

@Suite("DisplaySetSource", .serialized)
@MainActor
struct DisplaySetSourceTests {
    @Test("only a display-set change that is not our own apply emits")
    func filtering() async throws {
        let hub = SnapshotHub()
        let source = DisplaySetSource(hub: hub)
        let collector = Collector()
        collector.consume(source.events)

        let snapshot = SystemSnapshot(displays: [])
        // Same set, different modes: nothing.
        hub.publish(.init(previous: snapshot, current: snapshot, displaySetChanged: false))
        // Set changed by an apply of ours: loop protection.
        hub.publish(.init(previous: snapshot, current: snapshot,
                          displaySetChanged: true, causedByApply: true))
        // Real connect/disconnect.
        hub.publish(.init(previous: snapshot, current: snapshot, displaySetChanged: true))
        try await settle()
        #expect(collector.events == [.displaysReconfigured])

        // After `stop` nothing arrives.
        source.stop()
        hub.publish(.init(previous: snapshot, current: snapshot, displaySetChanged: true))
        try await settle()
        #expect(collector.events == [.displaysReconfigured])
    }
}

@Suite("LidSource reconcile", .serialized)
@MainActor
struct LidSourceTests {
    @Test("the first read establishes the state; flips on snapshots reconcile")
    func reconcile() async throws {
        let hub = SnapshotHub()
        let registry = FakeEventRegistry(clamshell: false)
        let source = LidSource(hub: hub, registry: registry)
        let collector = Collector()
        collector.consume(source.events)
        try await settle()
        #expect(collector.events.isEmpty)  // establishing is silent

        registry.clamshell = true
        hub.publish(.init(previous: nil, current: SystemSnapshot(displays: []), displaySetChanged: false))
        try await settle()
        #expect(collector.events == [.lidClosed])

        registry.clamshell = false
        hub.publish(.init(previous: nil, current: SystemSnapshot(displays: []), displaySetChanged: false))
        try await settle()
        #expect(collector.events == [.lidClosed, .lidOpened])
        source.stop()
    }

    @Test("no lid: no events, no crash")
    func noLid() async throws {
        let hub = SnapshotHub()
        let registry = FakeEventRegistry(clamshell: nil)
        let source = LidSource(hub: hub, registry: registry)
        let collector = Collector()
        collector.consume(source.events)
        registry.clamshell = true
        hub.publish(.init(previous: nil, current: SystemSnapshot(displays: []), displaySetChanged: false))
        try await settle()
        // nil → true establishes the state without an edge; a nil reader stays silent.
        #expect(collector.events.isEmpty)
        source.stop()
    }
}

@Suite("PowerSourceSource reconcile", .serialized)
@MainActor
struct PowerSourceSourceTests {
    @Test("providing-source flips on snapshots reconcile to power events")
    func reconcile() async throws {
        let hub = SnapshotHub()
        let registry = FakeEventRegistry(power: .ac)
        let source = PowerSourceSource(hub: hub, registry: registry)
        let collector = Collector()
        collector.consume(source.events)
        try await settle()
        #expect(collector.events.isEmpty)

        registry.power = .battery
        hub.publish(.init(previous: nil, current: SystemSnapshot(displays: []), displaySetChanged: false))
        try await settle()
        #expect(collector.events == [.powerSourceChanged(.battery)])

        // Same source again: no edge.
        hub.publish(.init(previous: nil, current: SystemSnapshot(displays: []), displaySetChanged: false))
        try await settle()
        #expect(collector.events == [.powerSourceChanged(.battery)])
        source.stop()
    }
}

@Suite("AppLaunchSource", .serialized)
@MainActor
struct AppLaunchSourceTests {
    @Test("fires once; the buffer delivers it to a late consumer")
    func once() async throws {
        let source = AppLaunchSource()
        source.launched()
        source.launched()
        let collector = Collector()
        collector.consume(source.events)  // attaches after the sends
        try await settle()
        #expect(collector.events == [.appLaunched])
        source.stop()
    }
}
