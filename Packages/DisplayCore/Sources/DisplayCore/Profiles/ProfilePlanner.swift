import CoreGraphics
import Foundation

/// Profile → display ids (docs/reference/core-api.md, «Applying configuration»).
public typealias Assignment = [DisplayIdentity: CGDirectDisplayID]

/// One step of a profile application (docs/phases/05 §5.4). The order of the array is
/// the execution order and matters: enable → configure → makeMain → disable → DDC.
public enum PlanStep: Equatable, Sendable {
    case enable(CGDirectDisplayID)
    case makeMain(CGDirectDisplayID)
    case configure(ConfigurationBatch)
    case disable(CGDirectDisplayID)
    case setBrightness(CGDirectDisplayID, Double)
    case setContrast(CGDirectDisplayID, Double)
    case setVolume(CGDirectDisplayID, Double)
}

/// Turns «profile + assignment + snapshot» into an ordered plan
/// (docs/phases/05 §5.4). Steps that change nothing are not emitted; `nil` profile
/// fields produce no steps. Before returning, the plan's final power state goes
/// through `PowerGuard` — on failure there is no plan at all.
public enum ProfilePlanner {
    /// What one profile row wants, resolved to a display id — the planner's and the
    /// verifier's shared working shape.
    struct RowView {
        var id: CGDirectDisplayID
        var enabled: Bool?
        var origin: Point?
        var mirrorOf: MirrorSetting?
        /// The size the display will have after the plan's mode change.
        var expectedSize: Size
    }

    public static func plan(from snapshot: SystemSnapshot, profile: Profile, assignment: Assignment)
        -> Result<[PlanStep], PowerError> {
        var steps: [PlanStep] = []

        struct Row {
            var config: DisplayConfig
            var display: DisplayState
            var view: RowView
        }
        let rows: [Row] = profile.displays.compactMap { config in
            guard let id = assignment[config.identity], let display = snapshot.display(id) else {
                return nil
            }
            let expectedSize: Size
            if config.enabled != false, let mode = config.mode {
                expectedSize = Size(width: Double(mode.width), height: Double(mode.height))
            } else {
                expectedSize = Size(width: Double(display.bounds.width),
                                    height: Double(display.bounds.height))
            }
            let view = RowView(id: id, enabled: config.enabled, origin: config.origin,
                               mirrorOf: config.mirrorOf, expectedSize: expectedSize)
            return Row(config: config, display: display, view: view)
        }

        // 1. Enable what the profile wants on but we switched off.
        for row in rows where row.config.enabled == true && row.display.powerState != .on {
            steps.append(.enable(row.display.id))
        }

        // The main display of the profile (valid profiles have at most one).
        let desiredMain = rows.first { $0.config.isMain == true }?.display.id
        let mainID = desiredMain ?? snapshot.mainDisplay?.id

        func mirroredSource(for row: Row) -> CGDirectDisplayID? {
            if case .of(let target) = row.config.mirrorOf { return assignment[target] }
            return nil
        }

        // 2. Configure: remove extra mirrors, assign the needed ones, modes,
        // coordinates.
        var batch = ConfigurationBatch()
        for row in rows {
            guard row.config.enabled != false else { continue }
            let wanted = mirroredSource(for: row)
            if let wanted {
                if row.display.mirrorOf != wanted {
                    if row.display.mirrorOf != nil { batch.unmirror.append(row.display.id) }
                    batch.mirror.append(MirrorPair(display: row.display.id, source: wanted))
                }
            } else if case .some(.none) = row.config.mirrorOf, row.display.mirrorOf != nil {
                // Explicit «do not mirror»: break the current mirror. A nil field
                // means «do not touch» and produces no step.
                batch.unmirror.append(row.display.id)
            }
        }
        for row in rows {
            guard row.config.enabled != false, mirroredSource(for: row) == nil else { continue }
            if let spec = row.config.mode, let current = row.display.currentMode,
               !spec.matches(current) {
                batch.modes[row.display.id] = spec
            }
        }
        // Coordinates: only when the profile's main display exists and is connected
        // (docs/reference/data-model.md, «Partial profile semantics»); the sizes are
        // the expected ones, so a mode change recomputes the neighbors.
        if let mainID, rows.contains(where: { $0.display.id == mainID }),
           let planned = desiredOrigins(rows: rows.map(\.view), main: mainID, snapshot: snapshot) {
            for row in rows {
                guard row.config.enabled != false, mirroredSource(for: row) == nil,
                      row.config.origin != nil, let target = planned[row.display.id]
                else { continue }
                let current = relativeOrigin(of: row.display.id, main: mainID, snapshot: snapshot)
                if abs(target.x - current.x) >= 1 || abs(target.y - current.y) >= 1 {
                    batch.origins[row.display.id] = target
                }
            }
        }
        if !batch.isEmpty {
            steps.append(.configure(batch))
        }

        // 3. Disable what the profile wants off — last, so we never sit without a
        // screen. If the current main goes away and the profile names no new main,
        // promote some enabled display first.
        for row in rows where row.config.enabled == false && row.display.powerState == .on {
            if row.display.isMain, desiredMain == nil,
               let next = rows.first(where: {
                   $0.display.id != row.display.id && $0.config.enabled != false
               }) {
                steps.append(.makeMain(next.display.id))
            }
            steps.append(.disable(row.display.id))
        }

        // A named new main that is not the current one: promote after configuration.
        if let desiredMain, snapshot.display(desiredMain)?.isMain == false {
            steps.append(.makeMain(desiredMain))
        }

        // 4. DDC — the applier runs these asynchronously after a successful
        // configuration, but they belong to the plan.
        for row in rows where row.config.enabled != false {
            if let value = row.config.brightness {
                steps.append(.setBrightness(row.display.id, value))
            }
            if let value = row.config.contrast {
                steps.append(.setContrast(row.display.id, value))
            }
            if let value = row.config.volume {
                steps.append(.setVolume(row.display.id, value))
            }
        }

        // Safety first: no plan may leave the desk without a lit display.
        var finalStates: [CGDirectDisplayID: PowerState] = [:]
        for display in snapshot.displays { finalStates[display.id] = display.powerState }
        for row in rows where row.config.enabled != nil {
            finalStates[row.display.id] = row.config.enabled == true ? .on : .offSkyLight
        }
        if case .failure(let error) = PowerGuard.validate(final: finalStates, snapshot: snapshot) {
            return .failure(error)
        }
        return .success(steps)
    }

    /// Where the displays should end up (main-relative), from the saved offsets and
    /// the expected sizes. Shared with `ProfileVerifier` (docs/phases/05 §5.4).
    static func desiredOrigins(rows: [RowView], main: CGDirectDisplayID,
                               snapshot: SystemSnapshot) -> [CGDirectDisplayID: Point]? {
        var relativeOrigins: [CGDirectDisplayID: Point] = [:]
        var sizes: [CGDirectDisplayID: Size] = [:]
        for row in rows {
            guard row.enabled != false else { continue }
            // Mirror slaves share the source's frame; they get no coordinates.
            if case .of = row.mirrorOf { continue }
            relativeOrigins[row.id] = row.origin
                ?? relativeOrigin(of: row.id, main: main, snapshot: snapshot)
            sizes[row.id] = row.expectedSize
        }
        guard relativeOrigins[main] != nil else { return nil }
        return ArrangementMath.layout(relativeOrigins: relativeOrigins, sizes: sizes, main: main)
    }

    /// Current main-relative origin of a display.
    static func relativeOrigin(of id: CGDirectDisplayID, main: CGDirectDisplayID,
                               snapshot: SystemSnapshot) -> Point {
        let origin = snapshot.display(id)?.bounds.origin ?? .zero
        let anchor = snapshot.display(main)?.bounds.origin ?? .zero
        return Point(x: origin.x - anchor.x, y: origin.y - anchor.y)
    }
}
