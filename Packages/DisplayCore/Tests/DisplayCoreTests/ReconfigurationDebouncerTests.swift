import Foundation
import Testing

@testable import DisplayCore

struct ReconfigurationDebouncerTests {
    @Test func windowOpensOnceAndFireClosesIt() {
        var debouncer = ReconfigurationDebouncer()
        #expect(debouncer.fire() == false)        // nothing happened yet
        #expect(debouncer.event() == true)        // first event opens the window
        #expect(debouncer.event() == false)       // burst members merge
        #expect(debouncer.event() == false)
        #expect(debouncer.fire() == true)         // refresh due
        #expect(debouncer.fire() == false)        // already fired
        #expect(debouncer.event() == true)        // a new window opens
    }

    /// Collects `bursts()` on a background task so the test can assert counts over time.
    private actor BurstCounter {
        private(set) var count = 0
        func increment() { count += 1 }
    }

    private func waitUntil(_ condition: @escaping @Sendable () async -> Bool,
                           timeout: Duration = .seconds(2)) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw TimeoutError()
    }

    private struct TimeoutError: Error {}

    @Test("A burst produces one stream element", .timeLimit(.minutes(1)))
    func coalescerEmitsOneBurstPerWindow() async throws {
        let coalescer = ReconfigurationCoalescer(delay: .milliseconds(60), clock: ContinuousClock())
        let counter = BurstCounter()
        let consumer = Task {
            for await _ in await coalescer.bursts() { await counter.increment() }
        }

        await coalescer.event()
        await coalescer.event()
        await coalescer.event()
        try await waitUntil { await counter.count == 1 }

        // The window stays quiet: no further burst without new events.
        try await Task.sleep(for: .milliseconds(200))
        #expect(await counter.count == 1)

        // A new event after the burst opens a new window.
        await coalescer.event()
        try await waitUntil { await counter.count == 2 }
        #expect(await counter.count == 2)

        await coalescer.flush()      // finishes the stream; consumer returns
        _ = await consumer.value
    }

    @Test("Events while a burst is pending merge into it", .timeLimit(.minutes(1)))
    func lateEventsMerge() async throws {
        let coalescer = ReconfigurationCoalescer(delay: .milliseconds(250), clock: ContinuousClock())
        let counter = BurstCounter()
        let consumer = Task {
            for await _ in await coalescer.bursts() { await counter.increment() }
        }

        for _ in 0..<10 {
            await coalescer.event()
            try await Task.sleep(for: .milliseconds(10))   // still inside the 250 ms window
        }
        try await waitUntil { await counter.count == 1 }
        try await Task.sleep(for: .milliseconds(150))      // let a hypothetical second burst fire
        #expect(await counter.count == 1)

        await coalescer.flush()
        _ = await consumer.value
    }
}
