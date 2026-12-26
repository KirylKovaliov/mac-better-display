import Foundation

/// What the engine decided about one event (docs/phases/05 §5.7).
public enum TriggerDecision: Equatable, Sendable {
    /// Apply this profile with this reason; the runner records `cooldownKey` as
    /// fired now (loop protection).
    case apply(profileID: UUID, reason: ApplyReason, cooldownKey: UUID)
    case skip(Skip)

    public enum Skip: Equatable, Sendable {
        /// Nothing listens to screen sleep/wake or UPS power.
        case notATriggerEvent
        /// No enabled rule for the event and no auto-apply fallback fired.
        case noRule
        /// The only candidates fired less than the cooldown ago.
        case coolingDown
        /// auto-apply is switched off globally.
        case autoApplyDisabled
        /// No `autoApply` profile matched the snapshot exactly.
        case noExactAutoApply
    }
}

/// The rule decision, pure (docs/phases/05 §5.7): event + snapshot + profiles +
/// rules + recent firings in, decision out. Debouncing, the apply suppression and
/// the actual application live in `TriggerRunner`.
///
/// Priority: the first enabled explicit rule for the event whose condition holds
/// (and whose profile still exists) → for `displaySetChanged`/`appLaunch`, the
/// best `autoApply` profile with an exact match: the manually applied one wins,
/// otherwise the newest by `updatedAt`.
public enum TriggerEngine {
    /// Cooldown bookkeeping key for the auto-apply fallback — «the same rule no
    /// more than once in 5 s» applies to it too.
    public static let autoApplyCooldownKey =
        UUID(uuidString: "00000000-0000-0000-0000-00000000a700")!

    public struct Input: Sendable {
        public var event: SystemEvent
        public var now: Date
        public var snapshot: SystemSnapshot
        public var profiles: [Profile]
        public var rules: [TriggerRule]
        /// The global «Auto-apply» switch (`AppSettings.autoApplyEnabled`).
        public var autoApplyEnabled: Bool
        public var lastAppliedProfileID: UUID?
        /// Rule id (or `autoApplyCooldownKey`) → when it last fired.
        public var lastFiredAt: [UUID: Date]
        /// Loop protection window; `AppSettings` default 5 s.
        public var ruleCooldown: TimeInterval

        public init(event: SystemEvent, now: Date = .now, snapshot: SystemSnapshot,
                    profiles: [Profile], rules: [TriggerRule], autoApplyEnabled: Bool,
                    lastAppliedProfileID: UUID?, lastFiredAt: [UUID: Date] = [:],
                    ruleCooldown: TimeInterval = 5) {
            self.event = event
            self.now = now
            self.snapshot = snapshot
            self.profiles = profiles
            self.rules = rules
            self.autoApplyEnabled = autoApplyEnabled
            self.lastAppliedProfileID = lastAppliedProfileID
            self.lastFiredAt = lastFiredAt
            self.ruleCooldown = ruleCooldown
        }
    }

    public static func decide(_ input: Input) -> TriggerDecision {
        guard let trigger = input.event.triggerEvent else { return .skip(.notATriggerEvent) }

        var cooling = false
        for rule in input.rules where rule.isEnabled && rule.event == trigger {
            guard input.profiles.contains(where: { $0.id == rule.profileID }) else { continue }
            if isCooling(rule.id, in: input) {
                cooling = true
                continue
            }
            if let condition = rule.condition, !condition.isSatisfied(by: input.snapshot) {
                continue
            }
            return .apply(profileID: rule.profileID, reason: .rule(rule.id), cooldownKey: rule.id)
        }

        // auto-apply fallback: only for events that mean «the desk changed».
        guard trigger == .displaySetChanged || trigger == .appLaunch else {
            return .skip(cooling ? .coolingDown : .noRule)
        }
        guard input.autoApplyEnabled else {
            return .skip(cooling ? .coolingDown : .autoApplyDisabled)
        }
        guard !isCooling(autoApplyCooldownKey, in: input) else { return .skip(.coolingDown) }

        let exact = input.profiles.filter { profile in
            guard profile.autoApply else { return false }
            if case .exact = DisplayMatcher.match(profile: profile, snapshot: input.snapshot) {
                return true
            }
            return false
        }
        guard let chosen = exact.first(where: { $0.id == input.lastAppliedProfileID })
            ?? exact.max(by: { $0.updatedAt < $1.updatedAt })
        else {
            return .skip(cooling ? .coolingDown : .noExactAutoApply)
        }
        let reason: ApplyReason = trigger == .appLaunch ? .launch : .autoApply
        return .apply(profileID: chosen.id, reason: reason, cooldownKey: autoApplyCooldownKey)
    }

    private static func isCooling(_ key: UUID, in input: Input) -> Bool {
        guard let fired = input.lastFiredAt[key] else { return false }
        return input.now.timeIntervalSince(fired) < input.ruleCooldown
    }
}
