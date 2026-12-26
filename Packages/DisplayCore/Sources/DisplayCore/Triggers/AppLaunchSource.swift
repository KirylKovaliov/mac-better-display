import Foundation

/// Fires `.appLaunched` once, when the app finished starting
/// (docs/phases/05 §5.6). The stream buffers, so the event survives a consumer
/// that attaches a moment later.
@MainActor
public final class AppLaunchSource: EventSource {
    public let events: AsyncStream<SystemEvent>
    private let publisher = EventPublisher()
    private var fired = false

    public init() {
        events = publisher.events
    }

    /// The App calls this once after the menu bar and the hub are up.
    public func launched() {
        guard !fired else { return }
        fired = true
        publisher.send(.appLaunched)
    }

    public func stop() {
        publisher.finish()
    }
}
