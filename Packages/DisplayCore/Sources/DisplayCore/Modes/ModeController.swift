import CoreGraphics
import Foundation

/// Errors of the manual mode-switch path (docs/phases/02-modes.md, task 2.2).
public enum ModeError: Error, Equatable {
    case modeNotFound(displayID: CGDirectDisplayID, modeID: Int32)
    case configurationFailed(CGError)
}

/// Applies one mode change through a single CG transaction.
///
/// Manual menu changes use `.forSession` and re-apply `.permanently` on «Keep»
/// (`PendingChange.commit`); profiles apply `.permanently` directly
/// (docs/phases/02-modes.md, task 2.2). No default option on purpose — every
/// caller decides whether the system remembers the change.
@MainActor
public final class ModeController {
    private let system: any DisplaySystem

    public init(system: any DisplaySystem) {
        self.system = system
    }

    public func apply(_ mode: DisplayMode, to displayID: CGDirectDisplayID,
                      option: CGConfigureOption) throws {
        do {
            let transaction = try system.begin()
            do {
                try transaction.setMode(mode, for: displayID)
                try transaction.commit(option)
            } catch {
                // No-op when commit() already consumed the transaction.
                transaction.cancel()
                throw error
            }
            Log.modes.info(
                "Applied \(mode.width, privacy: .public)x\(mode.height, privacy: .public) @\(mode.refreshRate, privacy: .public) Hz on 0x\(String(format: "%x", displayID), privacy: .public), permanent=\(option == .permanently, privacy: .public)"
            )
        } catch let error as DisplaySystemError {
            Log.modes.error("Mode apply failed on 0x\(String(format: "%x", displayID), privacy: .public): \(String(describing: error), privacy: .public)")
            switch error {
            case .modeNotFound(let displayID, let modeID):
                throw ModeError.modeNotFound(displayID: displayID, modeID: modeID)
            case .cgError(let code):
                throw ModeError.configurationFailed(code)
            case .skylightUnavailable, .transactionFinished:
                // Unreachable for a mode-only transaction; report as generic failure.
                throw ModeError.configurationFailed(CGError.failure)
            }
        }
    }
}
