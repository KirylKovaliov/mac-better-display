import Dispatch
import Foundation
import Synchronization

/// I/O pacing for one `DDCChannel` (docs/reference/ddc.md, «Timing and reliability»).
/// Values in microseconds; `zero` is for tests with a fake transport.
public struct DDCChannelTiming: Sendable, Equatable {
    public var writeRepeatPause: UInt64
    /// Pause after the second request write, before reading the reply.
    public var readRequestPause: UInt64
    /// Request written twice; pause between the two writes.
    public var requestRepeatPause: UInt64
    /// Minimum gap between any two commands to one monitor.
    public var interCommandPause: UInt64
    /// Pause before repeating a failed read cycle.
    public var retryPause: UInt64
    /// Total attempts for one read (the ddc.md working scheme: 5).
    public var readAttempts: Int

    public init(writeRepeatPause: UInt64, readRequestPause: UInt64, requestRepeatPause: UInt64,
                interCommandPause: UInt64, retryPause: UInt64, readAttempts: Int) {
        self.writeRepeatPause = writeRepeatPause
        self.readRequestPause = readRequestPause
        self.requestRepeatPause = requestRepeatPause
        self.interCommandPause = interCommandPause
        self.retryPause = retryPause
        self.readAttempts = readAttempts
    }

    public static let `default` = DDCChannelTiming(
        writeRepeatPause: 10_000, readRequestPause: 50_000, requestRepeatPause: 10_000,
        interCommandPause: 50_000, retryPause: 20_000, readAttempts: 5
    )

    public static let zero = DDCChannelTiming(
        writeRepeatPause: 0, readRequestPause: 0, requestRepeatPause: 0,
        interCommandPause: 0, retryPause: 0, readAttempts: 3
    )
}

/// One monitor's serialized DDC/CI access (docs/reference/ddc.md, «DDCChannel design»).
///
/// All blocking I2C I/O and `usleep` pacing happen on the actor's own serial queue, so
/// neither MainActor nor the cooperative pool is ever blocked. Writes are `nonisolated`
/// and coalesced: the mailbox keeps only the latest value per VCP code, so dragging a
/// slider produces a handful of sends, not one per event. Reads queue after the pending
/// writes. The channel caches every read and write so the UI never has to touch the bus.
public actor DDCChannel {
    private let queue: DispatchSerialQueue
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let transport: any DDCTransport
    private let timing: DDCChannelTiming

    /// Latest pending value per VCP code; newest wins (docs/reference/ddc.md).
    private nonisolated let mailbox = Mutex<[UInt8: UInt16]>([:])
    private var isDraining = false
    private var isPaused = false
    private var cache: [UInt8: DDCValue] = [:]

    public init(transport: any DDCTransport, label: String = "ddc", timing: DDCChannelTiming = .default) {
        self.queue = DispatchSerialQueue(label: "MacBetterDisplay." + label)
        self.transport = transport
        self.timing = timing
    }

    /// Last known value without touching the bus.
    public func cached(_ vcp: UInt8) -> DDCValue? { cache[vcp] }

    /// Screens asleep → nothing may hit the bus (the monitor can wake up or hang).
    /// Pending writes wait in the mailbox; reads answer from cache.
    public func setPaused(_ paused: Bool) {
        isPaused = paused
        if !paused { drain() }
    }

    /// Get VCP Feature with the ddc.md retry cycle; the result lands in the cache.
    /// While paused, answers from cache or throws `.paused` — never writes.
    public func read(_ vcp: UInt8) throws -> DDCValue {
        if isPaused {
            if let cached = cache[vcp] { return cached }
            throw DDCError.paused
        }
        // Pending slider values go out before the read, or the read would report
        // a value the user has already changed.
        drain()
        var lastError = DDCError.malformedReply
        for attempt in 0 ..< timing.readAttempts {
            if attempt > 0 { nap(timing.retryPause) }
            do {
                let reply = try readCycle(vcp)
                switch DDCPacket.parseGetReply(reply, expectedVCP: vcp) {
                case let .success(parsed):
                    let value = DDCValue(current: parsed.current, max: parsed.max)
                    cache[vcp] = value
                    return value
                case let .failure(error):
                    // «Code unsupported» is an answer, not a glitch — no retry.
                    if case .unsupportedFeature = error { throw error }
                    lastError = error
                }
            } catch let error as DDCError {
                if case .unsupportedFeature = error { throw error }
                lastError = error
            }
        }
        throw lastError
    }

    /// Queue a Set VCP Feature; does not wait. A newer value for the same code replaces
    /// the pending one (write coalescing). The spawned drain is a no-op when another
    /// drain still picks the value up — an extra task beats a stranded write.
    public nonisolated func write(_ vcp: UInt8, value: UInt16) {
        mailbox.withLock { $0[vcp] = value }
        Task { await self.drain() }
    }

    /// Normalized 0…1 write against the cached (or given) maximum; skipped when the
    /// maximum is unknown (a read must come first).
    public func writeNormalized(_ vcp: UInt8, fraction: Double, max knownMax: UInt16? = nil) {
        guard let maximum = knownMax ?? cache[vcp]?.max, maximum > 0 else { return }
        let scaled = min(max(fraction, 0), 1) * Double(maximum)
        write(vcp, value: UInt16(scaled.rounded()))
    }

    /// Send everything still in the mailbox right now (used before app termination
    /// and by tests); a no-op while paused — the values wait for resume.
    public func flush() { drain() }

    // MARK: - Drain

    /// Sends everything in the mailbox, one pass at a time; re-entry from `read` or
    /// the drain task is prevented by `isDraining` (the actor guarantees no interleaving
    /// because this method never suspends).
    private func drain() {
        guard !isPaused, !isDraining else { return }
        isDraining = true
        while true {
            let pending = mailbox.withLock { box -> [(UInt8, UInt16)] in
                guard !box.isEmpty else { return [] }
                let items = box.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
                box.removeAll()
                return items
            }
            guard !pending.isEmpty else { break }
            for (vcp, value) in pending {
                let packet = DDCPacket.setFeatureRequest(vcp: vcp, value: value)
                do {
                    try transport.write(packet)
                    nap(timing.writeRepeatPause)
                    // Some monitors lose the first write (ddc.md).
                    try transport.write(packet)
                    cache[vcp] = DDCValue(current: value, max: cache[vcp]?.max ?? 0)
                } catch {
                    Log.ddc.error("write vcp=\(vcp, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                }
                nap(timing.interCommandPause)
            }
        }
        isDraining = false
    }

    /// One Get VCP Feature cycle: request twice, pause, read 11 bytes.
    private func readCycle(_ vcp: UInt8) throws -> [UInt8] {
        let request = DDCPacket.getFeatureRequest(vcp: vcp)
        try transport.write(request)
        nap(timing.requestRepeatPause)
        try transport.write(request)
        nap(timing.readRequestPause)
        return try transport.read(count: 11)
    }

    private func nap(_ microseconds: UInt64) {
        guard microseconds > 0 else { return }
        usleep(useconds_t(microseconds))
    }
}
