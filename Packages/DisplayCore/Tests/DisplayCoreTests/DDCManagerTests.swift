import CoreGraphics
import Foundation
import Synchronization
import Testing

@testable import DisplayCore

/// Maps display ids to scripted fake transports (phase 1 fake, reused from channel tests).
final class FakeTransportProvider: DDCTransportProviding, @unchecked Sendable {
    private let transports = Mutex<[CGDirectDisplayID: FakeDDCTransport]>([:])

    func add(_ transport: FakeDDCTransport, for id: CGDirectDisplayID) {
        transports.withLock { $0[id] = transport }
    }

    func transport(for display: DisplayState) -> (any DDCTransport)? {
        transports.withLock { $0[display.id] }
    }

    func transport(forID id: CGDirectDisplayID) -> FakeDDCTransport? {
        transports.withLock { $0[id] }
    }
}

@MainActor
struct DDCManagerTests {
    private func makeHub() -> SnapshotHub { SnapshotHub() }

    private func publish(_ hub: SnapshotHub, _ displays: [DisplayState]) {
        let snapshot = SystemSnapshot(displays: displays)
        hub.publish(SnapshotChange(previous: .empty, current: snapshot, displaySetChanged: true))
    }

    /// The capability read is a background task; poll until it lands (or give up).
    private func waitForSupport(_ manager: DDCManager, _ identity: DisplayIdentity) async {
        for _ in 0 ..< 100 {
            if manager.support(for: identity) != nil { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func settle() async {
        try? await Task.sleep(for: .milliseconds(30))
    }

    /// Scripts one LG-like monitor: brightness 100/100, volume 29/100, mute 2 (off).
    private func scriptLG() -> FakeDDCTransport {
        FakeDDCTransport(replies: [
            DDCPacket.syntheticGetReply(vcp: VCPCode.brightness.rawValue, max: 100, current: 100),
            DDCPacket.syntheticGetReply(vcp: VCPCode.volume.rawValue, max: 100, current: 29),
            DDCPacket.syntheticGetReply(vcp: VCPCode.mute.rawValue, max: 100, current: 2),
        ])
    }

    @Test func createsChannelsForOnlineExternalsOnly() async {
        let hub = makeHub()
        let provider = FakeTransportProvider()
        provider.add(scriptLG(), for: 2)
        provider.add(FakeDDCTransport(), for: 0x11)  // the phantom would take one — if it got here
        let manager = DDCManager(hub: hub, provider: provider, timing: .zero)
        manager.start()

        publish(hub, [makePowerDisplay(1, builtin: true),
                      makePowerDisplay(2),
                      makePhantomDisplay(0x11),
                      makePowerDisplay(4, online: false, cablePresent: false)])  // ghost
        let external = makePowerDisplay(2).identity

        #expect(manager.channel(for: external) != nil)
        #expect(manager.channel(for: makePowerDisplay(1, builtin: true).identity) == nil)
        #expect(manager.channel(for: makePhantomDisplay(0x11).identity) == nil)

        // Unplugged → the channel goes; writes must never reach a dead service.
        let transport = provider.transport(forID: 2)
        publish(hub, [makePowerDisplay(1, builtin: true), makePhantomDisplay(0x11)])
        #expect(manager.channel(for: external) == nil)
        let writesAfterRemoval = transport?.writeCalls.count ?? -1
        manager.setBrightness(0.5, for: external)
        #expect(transport?.writeCalls.count == writesAfterRemoval)
    }

    @Test func readsCapabilitiesOnConnect() async throws {
        let hub = makeHub()
        let provider = FakeTransportProvider()
        provider.add(scriptLG(), for: 2)
        let manager = DDCManager(hub: hub, provider: provider, timing: .zero)
        let external = makePowerDisplay(2).identity
        manager.start()
        publish(hub, [makePowerDisplay(2)])
        await waitForSupport(manager, external)

        let support = try #require(manager.support(for: external))
        #expect(support.brightness == DDCValue(current: 100, max: 100))
        #expect(support.volume == DDCValue(current: 29, max: 100))
        #expect(support.mute == false)  // 0x8D answered 2 = unmuted (hardware.md)
    }

    @Test func unsupportedFeaturesStayNil() async throws {
        let hub = makeHub()
        let provider = FakeTransportProvider()
        var unsupportedVolume = DDCPacket.syntheticGetReply(vcp: VCPCode.volume.rawValue, max: 0, current: 0)
        unsupportedVolume[3] = 0x01
        var unsupportedMute = DDCPacket.syntheticGetReply(vcp: VCPCode.mute.rawValue, max: 0, current: 0)
        unsupportedMute[3] = 0x01
        provider.add(FakeDDCTransport(replies: [
            DDCPacket.syntheticGetReply(vcp: VCPCode.brightness.rawValue, max: 100, current: 50),
            unsupportedVolume,
            unsupportedMute,
        ]), for: 2)
        let manager = DDCManager(hub: hub, provider: provider, timing: .zero)
        let external = makePowerDisplay(2).identity
        manager.start()
        publish(hub, [makePowerDisplay(2)])
        await waitForSupport(manager, external)

        let support = try #require(manager.support(for: external))
        #expect(support.brightness == DDCValue(current: 50, max: 100))
        #expect(support.volume == nil)
        #expect(support.mute == nil)
    }

    @Test func controlWritesScaleToTheMonitorMaximum() async {
        let hub = makeHub()
        let provider = FakeTransportProvider()
        let transport = scriptLG()
        provider.add(transport, for: 2)
        let manager = DDCManager(hub: hub, provider: provider, timing: .zero)
        let external = makePowerDisplay(2).identity
        manager.start()
        publish(hub, [makePowerDisplay(2)])
        await waitForSupport(manager, external)
        let readsDone = transport.writeCalls.count

        manager.setBrightness(0.5, for: external)
        manager.setVolume(0.3, for: external)
        manager.setMute(true, for: external)
        await settle()

        let writes = transport.writeCalls[readsDone...]
        #expect(writes.contains(DDCPacket.setFeatureRequest(vcp: VCPCode.brightness.rawValue, value: 50)))
        #expect(writes.contains(DDCPacket.setFeatureRequest(vcp: VCPCode.volume.rawValue, value: 30)))
        #expect(writes.contains(DDCPacket.setFeatureRequest(vcp: VCPCode.mute.rawValue, value: 1)))
        #expect(manager.support(for: external)?.mute == true)
    }

    @Test func sleepPausesChannelsAndWakeupFlushesAndRereads() async {
        let hub = makeHub()
        let provider = FakeTransportProvider()
        let transport = scriptLG()
        provider.add(transport, for: 2)
        let manager = DDCManager(hub: hub, provider: provider, timing: .zero)
        let external = makePowerDisplay(2).identity
        manager.start()
        publish(hub, [makePowerDisplay(2)])
        await waitForSupport(manager, external)
        let connectedWrites = transport.writeCalls.count

        manager.setScreenSleepPaused(true)
        await settle()
        manager.setBrightness(0.2, for: external)
        await settle()
        #expect(transport.writeCalls.count == connectedWrites)  // nothing on the bus while asleep

        // Wake: the pending value goes out; the capability re-read finds an empty bus,
        // so the known capability set must survive.
        manager.setScreenSleepPaused(false)
        await settle()
        let packet = DDCPacket.setFeatureRequest(vcp: VCPCode.brightness.rawValue, value: 20)
        #expect(transport.writeCalls.count > connectedWrites)
        #expect(transport.writeCalls.contains(packet))
        #expect(manager.support(for: external)?.brightness == DDCValue(current: 100, max: 100))
    }

    @Test func rePluggingCreatesAFreshChannel() async {
        let hub = makeHub()
        let provider = FakeTransportProvider()
        provider.add(scriptLG(), for: 2)
        let manager = DDCManager(hub: hub, provider: provider, timing: .zero)
        let external = makePowerDisplay(2).identity
        manager.start()

        publish(hub, [makePowerDisplay(2)])
        let first = manager.channel(for: external)
        publish(hub, [makePowerDisplay(1, builtin: true)])
        publish(hub, [makePowerDisplay(2)])
        #expect(manager.channel(for: external) !== first)
    }
}
