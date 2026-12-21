import Foundation

/// Collapses a burst of CG reconfiguration callbacks (two per display) into one refresh.
///
/// Pure state machine: `event()` opens the window (returns `true` only for the opening
/// event — the caller schedules a timer once), `fire()` closes it and reports whether a
/// refresh is due. Events that arrive while the window is open merge into it.
public struct ReconfigurationDebouncer: Sendable {
    private var windowOpen = false

    public init() {}

    /// Returns `true` when this event opened a new window: schedule the timer now.
    public mutating func event() -> Bool {
        defer { windowOpen = true }
        return !windowOpen
    }

    /// Returns `true` when events arrived since the last fire; closes the window.
    public mutating func fire() -> Bool {
        defer { windowOpen = false }
        return windowOpen
    }
}

/// Drives a `ReconfigurationDebouncer` with an injectable clock so tests run without
/// sleeping (docs/phases/01-inventory-and-spikes.md, «ReconfigurationDebouncerTests»).
///
/// Consumers get one element per burst from `bursts()`; the buffer keeps at most one
/// pending element, so a slow consumer naturally coalesces bursts further.
public actor ReconfigurationCoalescer<C: Clock & Sendable> {
    private var debouncer = ReconfigurationDebouncer()
    private var timer: Task<Void, Never>?
    private let delay: C.Duration
    private let clock: C
    private let stream: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation

    public init(delay: C.Duration, clock: C) {
        self.delay = delay
        self.clock = clock
        var captured: AsyncStream<Void>.Continuation?
        self.stream = AsyncStream(bufferingPolicy: .bufferingNewest(1)) { captured = $0 }
        self.continuation = captured!
    }

    /// Yields once per coalesced burst of events.
    public func bursts() -> AsyncStream<Void> { stream }

    public func event() {
        guard debouncer.event() else { return }
        timer = Task { [delay, clock] in
            try? await clock.sleep(for: delay)
            noteFire()
        }
    }

    /// Test hook: fires the pending window immediately (if any) and completes `bursts()`.
    public func flush() {
        timer?.cancel()
        timer = nil
        if debouncer.fire() { continuation.yield(()) }
        continuation.finish()
    }

    /// Test/teardown hook: drops the pending window without delivering.
    public func cancel() {
        timer?.cancel()
        timer = nil
        _ = debouncer.fire()
    }

    /// The timer task inherits this actor's isolation, so this is a plain call.
    private func noteFire() {
        timer = nil
        if debouncer.fire() { continuation.yield(()) }
    }
}
