import CoreGraphics

/// The invariant: never leave the user with zero lit displays (docs/PLAN.md rule,
/// CLAUDE.md «Безопасность дисплеев»). Pure check — `PowerController` does the executing
/// (docs/phases/03-builtin-power.md, task 3.2).
public enum PowerGuard {
    /// - Parameter final: intended power state per display after the plan is applied.
    /// - Parameter snapshot: current state; used to know which displays are actually active
    ///   (a display in our "on" set that CG reports inactive — e.g. a mirror slave —
    ///   does not light a pixel).
    public static func validate(final: [CGDirectDisplayID: PowerState],
                                snapshot: SystemSnapshot) -> Result<Void, PowerError> {
        // A closed lid already switched the built-in off system-wide: our own switch is
        // pointless there and interacts with clamshell logic in unclear ways. Only an
        // actual switch-off counts — keeping an already-off display off is fine.
        if snapshot.lidClosed {
            for (id, state) in final where state != .on {
                guard let display = snapshot.display(id), display.identity.isBuiltin else { continue }
                if display.powerState == .on { return .failure(.lidClosed) }
            }
        }
        let stillOn = final.filter { $0.value == .on }
        let active = stillOn.filter { id, _ in
            // Displays missing from the snapshot are newly connected ones: assume lit.
            // `isLit` keeps ghosts of unplugged displays and inactive mirror slaves
            // from authorizing an unsafe switch (hardware.md 2026-12-25).
            snapshot.display(id)?.isLit ?? true
        }
        return active.isEmpty ? .failure(.wouldLeaveNoDisplays) : .success(())
    }
}

public enum PowerError: Error, Sendable, Equatable {
    case wouldLeaveNoDisplays
    /// Trying to switch the built-in off while the lid is closed (docs/phases/03-builtin-power.md).
    case lidClosed
}
