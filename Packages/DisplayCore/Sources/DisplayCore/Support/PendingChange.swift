import CoreGraphics
import Foundation

/// What a `PendingChange` is about; the app turns it into panel text
/// (core-api.md «Подтверждение изменений»). `.power` arrives with phase 3,
/// layout/profile cases with phases 5 and 7.
public enum ChangeDescription: Sendable {
    case mode(displayID: CGDirectDisplayID, mode: ModeSpec)
    /// A display was switched off and awaits Keep/Revert (phase 3). `name` is the
    /// display name the app resolved — data for the panel, not a formatted UI string.
    case power(displayID: CGDirectDisplayID, name: String)
    /// A whole profile was applied and awaits Keep/Revert (phase 5). `name` is the
    /// profile's own name — data for the panel, not a UI string.
    case profile(displayID: CGDirectDisplayID, name: String)
}

extension ChangeDescription {
    /// The display the confirmation panel should appear on.
    public var displayID: CGDirectDisplayID {
        switch self {
        case .mode(let id, _): id
        case .power(let id, _): id
        case .profile(let id, _): id
        }
    }
}

/// One manual change awaiting «Keep»/«Revert»: applies `commit` on confirmation,
/// `revert` on rejection and when the timeout expires (docs/phases/02-modes.md,
/// task 2.3). At most one change is pending at a time — creating a new one
/// confirms the previous. Timer logic lives here; the App panel only displays.
@MainActor
public final class PendingChange {
    public enum Outcome: Equatable, Sendable {
        case pending, committed, reverted, cancelled
    }

    /// The active change; the panel in App observes this.
    public private(set) static var current: PendingChange?

    public let description: ChangeDescription
    /// Show the panel on this (already reconfigured) display.
    public let displayToShowOn: CGDirectDisplayID
    public private(set) var outcome: Outcome = .pending

    /// Time left for the user to answer; `.zero` once settled.
    public var remaining: Duration {
        let left = ContinuousClock.now.duration(to: deadline)
        return left > .zero ? left : .zero
    }

    private let deadline: ContinuousClock.Instant
    private let commitAction: @MainActor () throws -> Void
    private let revertAction: @MainActor () throws -> Void
    private var timerTask: Task<Void, Never>?

    public init(description: ChangeDescription, displayToShowOn: CGDirectDisplayID, timeout: Duration,
                commit: @escaping @MainActor () throws -> Void,
                revert: @escaping @MainActor () throws -> Void) {
        self.description = description
        self.displayToShowOn = displayToShowOn
        self.commitAction = commit
        self.revertAction = revert

        let clock = ContinuousClock()
        self.deadline = clock.now + timeout

        // No more than one pending change (core-api.md): a new manual change
        // first commits whatever the user has not answered yet.
        PendingChange.current?.confirm()
        PendingChange.current = self

        timerTask = Task { [weak self] in
            try? await clock.sleep(for: timeout)
            guard let self, !Task.isCancelled else { return }
            self.expireIfNeeded()
        }
    }

    /// «Keep»: e.g. re-apply the same mode with `.permanently`.
    public func confirm() {
        settle(.committed, action: commitAction)
    }

    /// «Revert» (also used on timeout).
    public func reject() {
        settle(.reverted, action: revertAction)
    }

    /// Stop waiting without running either action — e.g. the display went away
    /// while waiting, so there is nothing to revert on (docs/phases/02-modes.md).
    public func cancelWithoutRevert() {
        settle(.cancelled, action: nil)
    }

    /// Polls until the change settles; for tests and the panel countdown.
    public func waitForOutcome(limit: Duration = .seconds(5)) async -> Outcome {
        let clock = ContinuousClock()
        let until = clock.now + limit
        while outcome == .pending, clock.now < until {
            try? await clock.sleep(for: .milliseconds(2))
        }
        return outcome
    }

    // MARK: - Internals

    private func expireIfNeeded() {
        guard outcome == .pending else { return }
        Log.pending.info("Pending change timed out, reverting")
        settle(.reverted, action: revertAction)
    }

    private func settle(_ result: Outcome, action: (@MainActor () throws -> Void)?) {
        guard outcome == .pending else { return }
        outcome = result
        timerTask?.cancel()
        timerTask = nil
        if PendingChange.current === self { PendingChange.current = nil }
        do {
            try action?()
        } catch {
            Log.pending.error("\(String(describing: result), privacy: .public) action failed: \(String(describing: error), privacy: .public)")
        }
    }
}
