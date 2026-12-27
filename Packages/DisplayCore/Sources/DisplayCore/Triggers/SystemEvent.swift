import Foundation

/// A system event the rule engine can react to (docs/reference/core-api.md,
/// «System events»).
public enum SystemEvent: Sendable, Equatable {
    /// The display set changed — produced after the hub merged a reconfiguration burst.
    case displaysReconfigured
    case lidOpened
    case lidClosed
    case powerSourceChanged(PowerSource)
    case screensDidSleep
    case screensDidWake
    /// The machine woke from sleep (not just the display).
    case systemDidWake
    /// The app finished starting; fires once.
    case appLaunched
}

extension SystemEvent {
    /// The rule event this maps to; nil for events no rule can listen to
    /// (screen sleep/wake, UPS power).
    public var triggerEvent: TriggerEvent? {
        switch self {
        case .displaysReconfigured: .displaySetChanged
        case .lidOpened: .lidOpened
        case .lidClosed: .lidClosed
        case .powerSourceChanged(.ac): .powerAC
        case .powerSourceChanged(.battery): .powerBattery
        // A UPS is neither «on the road» nor wall-powered in the sense the user
        // means; better no trigger than a wrong one.
        case .powerSourceChanged(.ups): nil
        case .systemDidWake: .wake
        case .appLaunched: .appLaunch
        case .screensDidSleep, .screensDidWake: nil
        }
    }
}

/// Something that produces system events (docs/reference/core-api.md). The App
/// implements the workspace-backed ones (`NSWorkspace` sleep/wake) and passes them
/// in as sources.
@MainActor
public protocol EventSource: AnyObject {
    var events: AsyncStream<SystemEvent> { get }
}

/// The plumbing behind the sources in this module: owns one `AsyncStream` and lets
/// the owner push events into it. Buffering keeps the newest event if nobody is
/// consuming yet (so `AppLaunchSource` is not lost).
@MainActor
public final class EventPublisher: EventSource {
    private let continuation: AsyncStream<SystemEvent>.Continuation
    public let events: AsyncStream<SystemEvent>

    public init() {
        var captured: AsyncStream<SystemEvent>.Continuation?
        events = AsyncStream(bufferingPolicy: .bufferingNewest(16)) { continuation in
            captured = continuation
        }
        continuation = captured!
    }

    public func send(_ event: SystemEvent) {
        continuation.yield(event)
    }

    /// Ends the stream; consumers finish their loops.
    public func finish() {
        continuation.finish()
    }
}
