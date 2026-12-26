import CoreGraphics

/// One mismatch between a profile and the snapshot (docs/reference/core-api.md,
/// «Applying configuration»). Empty diff for a display set = the profile is the
/// current state (menu «current» marker, post-apply check).
public enum ProfileDeviation: Equatable, Sendable {
    /// `expected` on/off vs the actual power state.
    case power(id: CGDirectDisplayID, expected: Bool, actual: PowerState)
    /// The row wants `expected` main-ness, the system says otherwise.
    case main(id: CGDirectDisplayID, expected: Bool, actual: Bool)
    /// The current mode does not satisfy the stored `ModeSpec` (`actual` nil — no mode).
    case mode(id: CGDirectDisplayID, expected: ModeSpec, actual: DisplayMode?)
    /// Origin differs by more than a point; `expected` is the layout result, not the
    /// raw saved offset (the applier places through `ArrangementMath.layout`).
    case origin(id: CGDirectDisplayID, expected: Point, actual: Point)
    /// Mirroring differs; `actual` is whom the display mirrors now (nil — nobody).
    case mirror(id: CGDirectDisplayID, expected: MirrorSetting, actual: CGDirectDisplayID?)
}

/// Compares the snapshot against the profile's desired state
/// (docs/phases/05 §5.5: after applying, wait for events to settle, snapshot, diff;
/// if macOS overrode the arrangement — repeat once).
///
/// Only non-nil profile fields and assigned displays are checked (partial-profile
/// semantics). Brightness/volume are not part of `SystemSnapshot`, so DDC values
/// are not verified here.
public enum ProfileVerifier {
    public static func diff(profile: Profile, assignment: Assignment, snapshot: SystemSnapshot)
        -> [ProfileDeviation] {
        var deviations: [ProfileDeviation] = []

        struct Row {
            var id: CGDirectDisplayID
            var config: DisplayConfig
        }
        let rows: [Row] = profile.displays.compactMap { config in
            guard let id = assignment[config.identity], snapshot.display(id) != nil else {
                return nil
            }
            return Row(id: id, config: config)
        }
        let mainID = rows.first { $0.config.isMain == true }?.id ?? snapshot.mainDisplay?.id

        // Expected positions come from the same layout the applier uses, so snapped
        // or mode-shifted positions do not read as deviations.
        var expectedOrigins: [CGDirectDisplayID: Point] = [:]
        if let mainID, rows.contains(where: { $0.id == mainID }) {
            let viewRows = rows.compactMap { row -> ProfilePlanner.RowView? in
                guard let display = snapshot.display(row.id) else { return nil }
                let size = row.config.mode.map { Size(width: Double($0.width), height: Double($0.height)) }
                    ?? Size(width: Double(display.bounds.width), height: Double(display.bounds.height))
                return ProfilePlanner.RowView(id: row.id, enabled: row.config.enabled,
                                              origin: row.config.origin,
                                              mirrorOf: row.config.mirrorOf, expectedSize: size)
            }
            expectedOrigins = ProfilePlanner.desiredOrigins(rows: viewRows, main: mainID,
                                                            snapshot: snapshot) ?? [:]
        }

        for row in rows {
            guard let display = snapshot.display(row.id) else { continue }

            if let enabled = row.config.enabled {
                let on = display.powerState == .on
                if enabled != on {
                    deviations.append(.power(id: row.id, expected: enabled, actual: display.powerState))
                }
            }
            if let isMain = row.config.isMain, isMain != display.isMain {
                deviations.append(.main(id: row.id, expected: isMain, actual: display.isMain))
            }
            // A mirror slave shares the source's mode and frame — check the mirror,
            // not its own mode/origin. Switch over the unwrapped value: on
            // `MirrorSetting?` the pattern `.none` means nil, not the enum case.
            let isSlave: Bool
            if let setting = row.config.mirrorOf {
                switch setting {
                case .of(let target):
                    isSlave = true
                    if display.mirrorOf != assignment[target] {
                        deviations.append(.mirror(id: row.id, expected: setting,
                                                  actual: display.mirrorOf))
                    }
                case .none:
                    isSlave = false
                    if display.mirrorOf != nil {
                        deviations.append(.mirror(id: row.id, expected: setting,
                                                  actual: display.mirrorOf))
                    }
                }
            } else {
                isSlave = false
            }
            if !isSlave, row.config.enabled != false {
                if let spec = row.config.mode, let current = display.currentMode,
                   !spec.matches(current) {
                    deviations.append(.mode(id: row.id, expected: spec, actual: current))
                }
                if row.config.origin != nil, let mainID,
                   let expected = expectedOrigins[row.id] {
                    let actual = ProfilePlanner.relativeOrigin(of: row.id, main: mainID,
                                                               snapshot: snapshot)
                    if abs(expected.x - actual.x) >= 1 || abs(expected.y - actual.y) >= 1 {
                        deviations.append(.origin(id: row.id, expected: expected, actual: actual))
                    }
                }
            }
        }
        return deviations
    }
}
