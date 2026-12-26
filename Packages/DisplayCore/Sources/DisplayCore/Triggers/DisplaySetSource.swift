import Foundation

/// Emits `.displaysReconfigured` whenever the `DisplaySetSignature` changes
/// (docs/phases/05 §5.6) — monitors physically connected or disconnected, as
/// opposed to a mode or arrangement change within the same set.
@MainActor
public final class DisplaySetSource: EventSource {
    public let events: AsyncStream<SystemEvent>
    private let subscription: SubscriptionToken

    public init(hub: SnapshotHub) {
        let publisher = EventPublisher()
        events = publisher.events
        subscription = hub.subscribe(.automation) { change in
            // Our own apply also changes the set sometimes; reacting to that would
            // loop (docs/phases/05 §5.7 loop protection).
            guard change.displaySetChanged, !change.causedByApply else { return }
            publisher.send(.displaysReconfigured)
        }
    }

    public func stop() {
        subscription.cancel()
    }
}
