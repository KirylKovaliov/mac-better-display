import Foundation
import Synchronization
import Testing

@testable import DisplayCore

/// Scripted fake `DDCTransport`: records every write, answers reads from a queue
/// (docs/reference/ddc.md, «Device» — the transport is replaced in tests).
final class FakeDDCTransport: DDCTransport, @unchecked Sendable {
    struct Read {
        var count: Int
        /// nil — the bus fails.
        var reply: [UInt8]?
    }

    let writes = Mutex<[[UInt8]]>([])
    let reads = Mutex<[Read]>([])
    /// Replies to hand out, in order; a read with an empty script fails the bus.
    private let script = Mutex<[[UInt8]?]>([])

    init(replies: [[UInt8]?] = []) {
        script.withLock { $0 = replies }
    }

    func write(_ bytes: [UInt8], chipAddress: UInt8, offset: UInt8) throws {
        writes.withLock { $0.append(bytes) }
    }

    func read(count: Int, chipAddress: UInt8, offset: UInt8) throws -> [UInt8] {
        let next = reads.withLock { history -> Read? in
            let reply = script.withLock { $0.isEmpty ? nil : $0.removeFirst() }
            let entry = Read(count: count, reply: reply)
            history.append(entry)
            return entry
        }
        guard let reply = next?.reply else { throw DDCError.ioError(code: -1) }
        return reply
    }

    var writeCalls: [[UInt8]] { writes.withLock { $0 } }
    var readCalls: [Read] { reads.withLock { $0 } }
    var readCount: Int { reads.withLock { $0.count } }
}

struct DDCChannelTests {
    /// The channel queue serializes jobs: a flush hop runs after every write issued
    /// before it and sends the mailbox synchronously — the drain-completion barrier.
    private func settle(_ channel: DDCChannel) async {
        await channel.flush()
    }

    @Test func writeSendsTheSetPacketTwice() async {
        let transport = FakeDDCTransport()
        let channel = DDCChannel(transport: transport, timing: .zero)
        channel.write(0x10, value: 60)
        await settle(channel)

        let packet = DDCPacket.setFeatureRequest(vcp: 0x10, value: 60)
        #expect(transport.writeCalls == [packet, packet])
    }

    @Test func rapidWritesCoalesceToTheLatestValue() async {
        // A real pacing gap between commands lets one in-flight drain swallow the
        // following writes: values sent while the bus is busy replace each other.
        var timing = DDCChannelTiming.zero
        timing.interCommandPause = 80_000
        let transport = FakeDDCTransport()
        let channel = DDCChannel(transport: transport, timing: timing)
        for value in 1 ... 10 {
            channel.write(0x10, value: UInt16(value))
        }
        await settle(channel)

        // 20 packets would mean one send per slider event; coalesced, it is a handful.
        #expect(transport.writeCalls.count <= 4)
        let last = try? #require(transport.writeCalls.last)
        #expect(last == DDCPacket.setFeatureRequest(vcp: 0x10, value: 10))
    }

    @Test func readParsesTheReplyAndFillsTheCache() async throws {
        let transport = FakeDDCTransport(replies: [DDCPacket.syntheticGetReply(vcp: 0x10, max: 100, current: 42)])
        let channel = DDCChannel(transport: transport, timing: .zero)

        let value = try await channel.read(0x10)
        #expect(value == DDCValue(current: 42, max: 100))
        // The working scheme writes the request twice per cycle (ddc.md).
        let request = DDCPacket.getFeatureRequest(vcp: 0x10)
        #expect(transport.writeCalls == [request, request])
        #expect(transport.readCalls.first?.count == 11)
        let cached = await channel.cached(0x10)
        #expect(cached == value)
    }

    @Test func readRetriesAfterAGarbageReply() async throws {
        // The single-write noise from the fixtures: pulled-up bus bytes.
        let noise: [UInt8] = [0x6E, 0x80, 0xBE, 0x00, 0x20, 0x20, 0x20, 0x20, 0x20, 0x20, 0x20]
        let transport = FakeDDCTransport(replies: [
            noise,
            DDCPacket.syntheticGetReply(vcp: 0x10, max: 100, current: 55),
        ])
        let channel = DDCChannel(transport: transport, timing: .zero)

        let value = try await channel.read(0x10)
        #expect(value == DDCValue(current: 55, max: 100))
        #expect(transport.readCount == 2)
    }

    @Test func unsupportedFeatureIsNotRetried() async {
        var reply = DDCPacket.syntheticGetReply(vcp: 0x10, max: 100, current: 0)
        reply[3] = 0x01  // result: unsupported
        let transport = FakeDDCTransport(replies: [reply, reply, reply])
        let channel = DDCChannel(transport: transport, timing: .zero)

        await #expect(throws: DDCError.unsupportedFeature(0x10)) {
            _ = try await channel.read(0x10)
        }
        #expect(transport.readCount == 1)
    }

    @Test func busErrorsAreRetriedThenThrown() async {
        let transport = FakeDDCTransport(replies: [nil, nil, nil])  // timing.zero → 3 attempts
        let channel = DDCChannel(transport: transport, timing: .zero)

        await #expect(throws: DDCError.ioError(code: -1)) {
            _ = try await channel.read(0x10)
        }
        #expect(transport.readCount == 3)
    }

    @Test func pausedChannelSendsNothingUntilResumed() async {
        let transport = FakeDDCTransport()
        let channel = DDCChannel(transport: transport, timing: .zero)
        await channel.setPaused(true)
        channel.write(0x10, value: 50)
        await settle(channel)
        #expect(transport.writeCalls.isEmpty)

        await channel.setPaused(false)
        await settle(channel)
        let packet = DDCPacket.setFeatureRequest(vcp: 0x10, value: 50)
        #expect(transport.writeCalls == [packet, packet])
    }

    @Test func readWhilePausedAnswersFromCacheOrThrows() async throws {
        let transport = FakeDDCTransport(replies: [DDCPacket.syntheticGetReply(vcp: 0x10, max: 100, current: 42)])
        let channel = DDCChannel(transport: transport, timing: .zero)
        let value = try await channel.read(0x10)

        await channel.setPaused(true)
        let cachedAgain = try await channel.read(0x10)
        #expect(cachedAgain == value)  // from cache, bus untouched
        await #expect(throws: DDCError.paused) {
            _ = try await channel.read(0x62)            // never read, no cache
        }
        #expect(transport.readCount == 1)
    }

    @Test func pendingWriteGoesOutBeforeRead() async throws {
        let transport = FakeDDCTransport(replies: [DDCPacket.syntheticGetReply(vcp: 0x10, max: 100, current: 50)])
        let channel = DDCChannel(transport: transport, timing: .zero)
        channel.write(0x10, value: 50)
        _ = try await channel.read(0x10)  // must flush the mailbox first

        // Order on the wire: set-packet pair, then the two request writes.
        let packet = DDCPacket.setFeatureRequest(vcp: 0x10, value: 50)
        let request = DDCPacket.getFeatureRequest(vcp: 0x10)
        #expect(transport.writeCalls == [packet, packet, request, request])
    }

    @Test func writeNormalizedUsesTheCachedMaximum() async {
        let transport = FakeDDCTransport(replies: [DDCPacket.syntheticGetReply(vcp: 0x10, max: 100, current: 42)])
        let channel = DDCChannel(transport: transport, timing: .zero)
        _ = try? await channel.read(0x10)
        await channel.writeNormalized(0x10, fraction: 0.3)
        await settle(channel)

        let packet = DDCPacket.setFeatureRequest(vcp: 0x10, value: 30)
        #expect(transport.writeCalls.suffix(2).map { $0 } == [packet, packet])
    }

    @Test func writeNormalizedWithoutAMaximumIsDropped() async {
        let transport = FakeDDCTransport()
        let channel = DDCChannel(transport: transport, timing: .zero)
        await channel.writeNormalized(0x10, fraction: 0.3)
        await settle(channel)
        #expect(transport.writeCalls.isEmpty)
    }
}
