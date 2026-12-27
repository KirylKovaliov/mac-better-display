import CoreGraphics
import Foundation

/// Why a profile is being applied (docs/reference/core-api.md, «Applying
/// configuration»); decides confirmation and whether rules may react to the
/// resulting events.
public enum ApplyReason: Equatable, Sendable {
    case manualMenu
    case hotkey
    case settings
    case rule(UUID)
    case autoApply
    case launch

    /// Auto-apply additionally demands `MatchResult.exact` (data-model.md).
    public var isAutoApply: Bool { self == .autoApply }
}

/// Where application failed or what a pending confirmation is about.
public enum ApplyStage: String, Equatable, Sendable {
    case enable, configure, makeMain, disable
}

public enum ApplyError: Error, Equatable, Sendable {
    /// Another application is in flight (core-api.md: one at a time).
    case busy
    /// `MatchResult.ambiguous` — never applied without the user overridding.
    case ambiguousMatch
    /// `autoApply` only takes `MatchResult.exact` (docs/reference/data-model.md,
    /// «Partial profile semantics»); extra connected displays block auto-apply.
    case notExactMatch
    /// Nothing from the profile is connected.
    case noDisplaysMatched
    /// `PowerGuard` refused the final state.
    case power(PowerError)
    /// A CG/SkyLight call failed; the plan was reverted first when possible.
    case configuration(stage: ApplyStage, cgCode: Int?)
    /// Execution failed at `stage`; the «before» state was restored.
    case reverted(stage: ApplyStage, cgCode: Int?)
}

/// What one application did (docs/reference/data-model.md, «Partial profile
/// semantics»: missing displays get an entry in the report).
public struct ApplyReport: Equatable, Sendable {
    public var profileID: UUID
    /// Profile displays that were not connected.
    public var missing: [DisplayIdentity]
    /// Connected external displays the profile does not know about.
    public var extra: [CGDirectDisplayID]
    public var stepsExecuted: Int
    /// A `PendingChange` panel was shown.
    public var confirmationShown: Bool
    /// nil — no panel; true — «Keep»; false — «Revert»/timeout (state restored).
    public var kept: Bool?
    /// Configuration was pushed a second time because macOS restored its own
    /// arrangement after ours (docs/phases/05 §5.5).
    public var arrangementRetried: Bool

    public init(profileID: UUID, missing: [DisplayIdentity] = [], extra: [CGDirectDisplayID] = [],
                stepsExecuted: Int = 0, confirmationShown: Bool = false, kept: Bool? = nil,
                arrangementRetried: Bool = false) {
        self.profileID = profileID
        self.missing = missing
        self.extra = extra
        self.stepsExecuted = stepsExecuted
        self.confirmationShown = confirmationShown
        self.kept = kept
        self.arrangementRetried = arrangementRetried
    }
}

/// Confirmation policy (docs/reference/core-api.md): manual paths confirm plans
/// that change modes or switch displays off; rule/auto-apply/launch do not —
/// `PowerGuard` and `PowerWatchdog` are their safety net.
public enum ApplyPolicy {
    public static func requiresConfirmation(reason: ApplyReason, plan: [PlanStep]) -> Bool {
        switch reason {
        case .rule, .autoApply, .launch:
            return false
        case .manualMenu, .hotkey, .settings:
            return plan.contains { step in
                switch step {
                case .configure(let batch): !batch.modes.isEmpty
                case .disable: true
                default: false
                }
            }
        }
    }
}

/// The execution seam of `ApplyCoordinator`: matching, planning and hardware
/// work live in `ProfileApplier`; tests inject a fake.
@MainActor
public protocol ProfileApplying: AnyObject {
    func apply(_ profile: Profile, reason: ApplyReason) async throws -> ApplyReport
}

/// Notifies the user when an application failed and was rolled back
/// (docs/phases/05 §5.5). The App implements this with `UNUserNotificationCenter`
/// and assembles the text — DisplayCore returns data only.
@MainActor
public protocol ApplyNotifier: AnyObject {
    func profileApplyFailed(profile: Profile, stage: ApplyStage, cgCode: Int?)
    func profileApplyReverted(profile: Profile, stage: ApplyStage, cgCode: Int?)
}

extension ApplyNotifier {
    public func profileApplyReverted(profile: Profile, stage: ApplyStage, cgCode: Int?) {}
}

/// The «Keep?» panel seam of `ProfileApplier`: returns whether the change stays.
/// Injected so tests do not race on the static `PendingChange.current`.
@MainActor
public protocol ApplyConfirming: AnyObject {
    func keep(description: ChangeDescription, displayToShowOn: CGDirectDisplayID,
              timeout: Duration) async -> Bool
}

/// Production confirmer: shows `PendingChange` and waits for its outcome.
/// The panel buttons settle it; «Revert» and the timeout both mean «not kept».
@MainActor
public final class PendingChangeConfirmer: ApplyConfirming {
    /// Shows the panel for the created `PendingChange` (the app passes its
    /// `ConfirmChangePanelController.present`). Without a presenter nobody can
    /// answer and the timeout reverts — legal for tests only, so it warns.
    public typealias Presenter = @MainActor (PendingChange) -> Void

    private let present: Presenter?

    public init(present: Presenter? = nil) { self.present = present }

    public func keep(description: ChangeDescription, displayToShowOn: CGDirectDisplayID,
                     timeout: Duration) async -> Bool {
        // The applier acts on the returned outcome itself; the actions are empty.
        let pending = PendingChange(description: description, displayToShowOn: displayToShowOn,
                                    timeout: timeout, commit: {}, revert: {})
        if let present {
            present(pending)
        } else {
            Log.profiles.error("No panel presenter: the change will revert on timeout")
        }
        let outcome = await pending.waitForOutcome(limit: timeout + .seconds(5))
        // `.cancelled` (the display vanished mid-wait) counts as kept — nothing
        // to revert on (the phase-2 lesson).
        return outcome != .reverted
    }
}

/// Current-snapshot source for the applier.
@MainActor
public protocol SnapshotProviding: AnyObject {
    var currentSnapshot: SystemSnapshot { get }
}

extension DisplayInventory: SnapshotProviding {
    public var currentSnapshot: SystemSnapshot { snapshot }
}

/// Waits until the display set stops changing (macOS finishes its own
/// reconfiguration after an enable or an apply — docs/phases/05 §5.5).
@MainActor
public protocol ReconfigurationWaiting: AnyObject {
    func waitUntilSettled(quiet: Duration, timeout: Duration) async
}

/// `SnapshotHub`-backed waiter: done when no snapshot arrived for `quiet` or
/// `timeout` elapsed.
@MainActor
public final class HubReconfigurationWaiter: ReconfigurationWaiting {
    private let hub: SnapshotHub

    public init(hub: SnapshotHub) {
        self.hub = hub
    }

    public func waitUntilSettled(quiet: Duration, timeout: Duration) async {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        var lastChange = clock.now
        let token = hub.subscribe(.automation) { _ in lastChange = clock.now }
        defer { token.cancel() }
        while clock.now < deadline {
            try? await clock.sleep(for: .milliseconds(50))
            if lastChange.duration(to: clock.now) >= quiet { return }
        }
    }
}
