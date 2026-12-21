import CoreGraphics

/// The invariant: never leave the user with zero lit displays (docs/PLAN.md rule,
/// CLAUDE.md «Безопасность дисплеев»). Pure check — `PowerController` does the executing.
public enum PowerGuard {
    /// - Parameter final: intended power state per display after the plan is applied.
    /// - Parameter snapshot: current state; used to know which displays are actually active
    ///   (a display in our "on" set that CG reports inactive — e.g. a mirror slave —
    ///   does not light a pixel).
    public static func validate(final: [CGDirectDisplayID: PowerState],
                                snapshot: SystemSnapshot) -> Result<Void, PowerError> {
        let stillOn = final.filter { $0.value == .on }
        let active = stillOn.filter { id, _ in
            // Displays missing from the snapshot are newly connected ones: assume active.
            snapshot.display(id)?.isActive ?? true
        }
        return active.isEmpty ? .failure(.wouldLeaveNoDisplays) : .success(())
    }
}

public enum PowerError: Error, Sendable, Equatable {
    case wouldLeaveNoDisplays
}
