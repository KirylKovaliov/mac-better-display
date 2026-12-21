import Foundation

/// What changed in one snapshot update (docs/reference/core-api.md, «Раздача снимков»).
public struct SnapshotChange: Sendable {
    public var previous: SystemSnapshot?
    public var current: SystemSnapshot
    /// The `DisplaySetSignature` changed: monitors were physically connected/disconnected.
    public var displaySetChanged: Bool
    /// Inside the `ApplyCoordinator` suppression window (phase 5).
    public var causedByApply: Bool

    public init(previous: SystemSnapshot?, current: SystemSnapshot,
                displaySetChanged: Bool, causedByApply: Bool = false) {
        self.previous = previous
        self.current = current
        self.displaySetChanged = displaySetChanged
        self.causedByApply = causedByApply
    }
}

/// Opaque handle returned by `SnapshotHub.subscribe`; `cancel()` unsubscribes.
@MainActor
public final class SubscriptionToken {
    fileprivate var unsubscribe: (@MainActor () -> Void)?

    fileprivate init(unsubscribe: @escaping @MainActor () -> Void) {
        self.unsubscribe = unsubscribe
    }

    public func cancel() {
        unsubscribe?()
        unsubscribe = nil
    }
}

/// Fan-out of snapshot changes by subscriber priority (docs/reference/core-api.md).
@MainActor
public final class SnapshotHub {
    public enum Priority: Int, Comparable, Sendable {
        case safety = 0        // PowerWatchdog must turn the screen back on first
        case hardware = 10     // DDCManager, GammaDimmer
        case brightness = 20   // BrightnessRouter
        case automation = 100  // TriggerEngine via ApplyCoordinator
        case ui = 1000         // AppModel

        public static func < (lhs: Priority, rhs: Priority) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    private struct Subscriber {
        let priority: Priority
        let order: Int
        let handler: @MainActor (SnapshotChange) -> Void
    }

    private var subscribers: [UUID: Subscriber] = [:]
    private var insertionOrder = 0

    public init() {}

    public func subscribe(_ priority: Priority,
                          _ handler: @escaping @MainActor (SnapshotChange) -> Void) -> SubscriptionToken {
        insertionOrder += 1
        let id = UUID()
        subscribers[id] = Subscriber(priority: priority, order: insertionOrder, handler: handler)
        return SubscriptionToken { [weak self] in self?.subscribers[id] = nil }
    }

    /// Calls subscribers in ascending priority order; same priority — in subscription order.
    func publish(_ change: SnapshotChange) {
        let ordered = subscribers.values.sorted {
            $0.priority != $1.priority ? $0.priority < $1.priority : $0.order < $1.order
        }
        for subscriber in ordered { subscriber.handler(change) }
    }
}
