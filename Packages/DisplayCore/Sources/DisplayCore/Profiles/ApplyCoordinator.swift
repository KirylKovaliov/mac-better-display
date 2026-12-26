import Foundation

/// The single point through which all profile applications go — menu, hotkey,
/// rule, auto-apply, launch, settings (docs/reference/core-api.md, «Applying
/// configuration»). Serializes applies and keeps the suppression window open
/// for two seconds after each one so `TriggerEngine` ignores the events our own
/// apply caused.
@MainActor
public final class ApplyCoordinator: ProfileApplying {
    /// How long after an apply its aftershock events keep arriving.
    public static let suppressionTail: Duration = .seconds(2)

    public private(set) var isApplying = false
    /// The last profile that finished applying successfully — the `lastAppliedProfileID`
    /// fallback of the rule engine (docs/phases/05 §5.7). In memory only: after a
    /// restart the desk state may have changed behind our back.
    public private(set) var lastAppliedProfileID: UUID?

    private(set) var suppressionEnd: ContinuousClock.Instant?
    private let applier: any ProfileApplying
    private let clock: ContinuousClock

    public init(applier: any ProfileApplying) {
        self.applier = applier
        self.clock = ContinuousClock()
    }

    /// Convenience for the common «right now» check.
    public var isSuppressed: Bool { isSuppressed(at: clock.now) }

    /// True while applying and for `suppressionTail` after — subscribers of the
    /// snapshot hub must not react to changes from our own apply.
    public func isSuppressed(at date: ContinuousClock.Instant) -> Bool {
        isApplying || (suppressionEnd.map { date < $0 } ?? false)
    }

    public func apply(_ profile: Profile, reason: ApplyReason) async throws -> ApplyReport {
        guard !isApplying else { throw ApplyError.busy }
        isApplying = true
        defer {
            isApplying = false
            suppressionEnd = clock.now + Self.suppressionTail
        }
        do {
            let report = try await applier.apply(profile, reason: reason)
            lastAppliedProfileID = profile.id
            Log.profiles.info("profile \(profile.id, privacy: .public) applied (\(String(describing: reason), privacy: .public)): \(report.stepsExecuted, privacy: .public) steps, missing \(report.missing.count, privacy: .public)")
            return report
        } catch let error as ApplyError {
            Log.profiles.error("profile \(profile.id, privacy: .public) apply failed (\(String(describing: reason), privacy: .public)): \(String(describing: error), privacy: .public)")
            throw error
        } catch {
            Log.profiles.error("profile \(profile.id, privacy: .public) apply failed: \(String(describing: error), privacy: .public)")
            throw ApplyError.configuration(stage: .configure, cgCode: nil)
        }
    }
}
