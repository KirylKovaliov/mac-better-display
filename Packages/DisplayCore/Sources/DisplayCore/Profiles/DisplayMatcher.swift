import CoreGraphics
import Foundation

/// Which displays of the current system a profile's displays map to
/// (docs/reference/data-model.md, «Matching», docs/phases/05 §5.3).
///
/// * `.exact` — every profile display found and no extra connected external display;
///   the only result eligible for auto-apply.
/// * `.partial` — some profile displays are not connected; applied to the found ones.
/// * `.extraDisplays` — everything found, but external displays are connected that
///   the profile does not know; applied to the found ones.
/// * `.ambiguous` — several best assignments tie; never applied automatically.
public enum MatchResult: Equatable, Sendable {
    case exact([DisplayIdentity: CGDirectDisplayID])
    case partial([DisplayIdentity: CGDirectDisplayID], missing: [DisplayIdentity])
    case extraDisplays([DisplayIdentity: CGDirectDisplayID], extra: [CGDirectDisplayID])
    case ambiguous
}

/// Scores stored identities against connected displays and solves the assignment so
/// that two identical monitors do not get swapped (docs/reference/data-model.md,
/// «Matching»): brute force over assignments, ties mean «ambiguous».
public enum DisplayMatcher {
    /// Score of one stored identity against one current identity
    /// (docs/reference/data-model.md table). ≥ 1 means a candidate.
    public static func score(_ stored: DisplayIdentity, _ current: DisplayIdentity) -> Int {
        if stored.isBuiltin || current.isBuiltin {
            // Built-in: immediate match when both are, nothing else matches a built-in.
            return stored.isBuiltin && current.isBuiltin ? 1000 : 0
        }
        // Vendor+product is the mandatory condition for everything below.
        guard stored.vendorID == current.vendorID, stored.productID == current.productID else { return 0 }
        // Serials present on both but different: definitely another monitor.
        if let a = stored.serialNumber, let b = current.serialNumber, a != b { return 0 }
        if let a = stored.alphanumericSerial, let b = current.alphanumericSerial, a != b { return 0 }
        var score = 1
        if stored.serialNumber != nil, stored.serialNumber == current.serialNumber { score += 50 }
        if stored.alphanumericSerial != nil, stored.alphanumericSerial == current.alphanumericSerial {
            score += 50
        }
        if let a = stored.uuid, let b = current.uuid, a == b { score += 100 }
        if stored.manufactureYear != nil, stored.manufactureYear == current.manufactureYear,
           stored.manufactureWeek != nil, stored.manufactureWeek == current.manufactureWeek {
            score += 5
        }
        if let a = stored.portHint, let b = current.portHint, a == b { score += 3 }
        return score
    }

    /// The connected displays matching participates in (physical presence: ghosts with
    /// `cablePresent == false` are out; disabled and mirrored displays are in).
    public static func connectedDisplays(_ snapshot: SystemSnapshot) -> [DisplayState] {
        snapshot.displays.filter { $0.cablePresent != false }
    }

    public static func match(profile: Profile, snapshot: SystemSnapshot) -> MatchResult {
        let targets = connectedDisplays(snapshot)
        // Duplicate identities in a profile collapse to one row.
        var profileDisplays: [DisplayIdentity] = []
        for config in profile.displays where !profileDisplays.contains(config.identity) {
            profileDisplays.append(config.identity)
        }
        if profileDisplays.isEmpty {
            // Nothing to match: exact only when no externals are connected.
            return targets.contains { !$0.identity.isBuiltin }
                ? .extraDisplays([:], extra: targets.filter { !$0.identity.isBuiltin }.map(\.id))
                : .exact([:])
        }

        // Rows: profile displays, columns: connected displays.
        let scores: [[Int]] = profileDisplays.map { stored in
            targets.map { score(stored, $0.identity) }
        }

        // Solve greedily-max over all partial assignments: each profile display gets a
        // still-free candidate with score ≥ 1 or stays missing. Ties of the best total
        // make the profile ambiguous.
        var bestSum = -1
        var bestAssignments: [[Int?]] = []  // display index per profile row, nil = missing
        var chosen: [Int?] = Array(repeating: nil, count: profileDisplays.count)
        var used = Set<Int>()

        func search(_ row: Int, _ total: Int) {
            if row == profileDisplays.count {
                if total > bestSum {
                    bestSum = total
                    bestAssignments = [chosen]
                } else if total == bestSum, !bestAssignments.contains(chosen) {
                    bestAssignments.append(chosen)
                }
                return
            }
            // This row stays missing.
            search(row + 1, total)
            for column in targets.indices where scores[row][column] >= 1 && !used.contains(column) {
                chosen[row] = column
                used.insert(column)
                search(row + 1, total + scores[row][column])
                used.remove(column)
                chosen[row] = nil
            }
        }
        search(0, 0)

        // Nothing matched at all: everything is missing, that is not «ambiguous».
        guard bestSum > 0 else { return .partial([:], missing: profileDisplays) }
        guard bestAssignments.count == 1 else { return .ambiguous }

        let assignment = bestAssignments[0]
        var map: [DisplayIdentity: CGDirectDisplayID] = [:]
        var missing: [DisplayIdentity] = []
        for (row, column) in assignment.enumerated() {
            if let column {
                map[profileDisplays[row]] = targets[column].id
            } else {
                missing.append(profileDisplays[row])
            }
        }
        if !missing.isEmpty {
            return .partial(map, missing: missing)
        }
        let assignedIDs = Set(map.values)
        let extra = targets.filter { !$0.identity.isBuiltin && !assignedIDs.contains($0.id) }.map(\.id)
        if extra.isEmpty {
            return .exact(map)
        }
        return .extraDisplays(map, extra: extra)
    }
}
