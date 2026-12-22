import CoreGraphics
import Foundation

/// Which path switches/keeps a display off (settings `powerMethod`,
/// docs/reference/data-model.md; docs/phases/03-builtin-power.md task 3.1).
/// `auto` resolves at runtime; implementations report `skyLight` or `mirrorDim`.
public enum PowerMethod: String, Codable, Sendable, CaseIterable {
    case auto
    case skyLight
    case mirrorDim
}

extension PowerState {
    /// The method that produced this off-state; `.on` maps to `nil`.
    public var method: PowerMethod? {
        switch self {
        case .on: nil
        case .offSkyLight: .skyLight
        case .offMirrorDim: .mirrorDim
        }
    }
}

/// Turns displays on and off (docs/phases/03-builtin-power.md, task 3.1).
/// Implementations execute; safety is checked before them (`PowerGuard`) and
/// watched after them (`PowerWatchdog`).
@MainActor
public protocol PowerControlling: AnyObject {
    var isAvailable: Bool { get }
    /// Which path this implementation is; never `.auto`.
    var method: PowerMethod { get }
    /// `snapshot` is the current state; the controller needs it for the mirror/main
    /// bookkeeping. `saved` is the record created at disable time — an enable restores
    /// from it (brightness, previous mirror); ignore when disabling.
    func setEnabled(_ enabled: Bool, display: DisplayState, in snapshot: SystemSnapshot,
                    saved: DisabledDisplayRecord?) throws
    /// Fill restore data (e.g. current brightness) into the record *before* executing,
    /// while the display is still in its original state.
    func decorate(_ record: inout DisabledDisplayRecord, for display: DisplayState)
}

/// Errors of the power path beyond `DisplaySystemError`.
public enum PowerControllerError: Error, Equatable {
    /// The method cannot do the job on this machine (missing symbols).
    case methodUnavailable
    /// The fallback path needs at least one other lit display to mirror onto.
    case noMirrorTarget
}
