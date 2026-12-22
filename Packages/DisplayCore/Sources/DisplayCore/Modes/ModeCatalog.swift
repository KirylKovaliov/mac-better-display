import Foundation

/// One entry in the resolution list: a "looks like" size plus the HiDPI flag,
/// so HiDPI and plain variants of the same size are separate items
/// (docs/reference/core-api.md, «Режимы»).
public struct ResolutionKey: Hashable, Sendable {
    public var width: Int
    public var height: Int
    public var isHiDPI: Bool

    public init(width: Int, height: Int, isHiDPI: Bool) {
        self.width = width
        self.height = height
        self.isHiDPI = isHiDPI
    }
}

/// All modes that share a `ResolutionKey`, one entry per refresh rate.
public struct ResolutionGroup: Identifiable, Sendable {
    public var key: ResolutionKey
    /// Modes by refresh rate, descending.
    public var modes: [DisplayMode]
    public var isNative: Bool
    public var isDefault: Bool
    public var isCurrent: Bool

    public var id: ResolutionKey { key }

    public init(key: ResolutionKey, modes: [DisplayMode],
                isNative: Bool, isDefault: Bool, isCurrent: Bool) {
        self.key = key
        self.modes = modes
        self.isNative = isNative
        self.isDefault = isDefault
        self.isCurrent = isCurrent
    }
}

/// Menu-facing view of a display's mode list (docs/phases/02-modes.md, task 2.1):
/// drops unusable modes and duplicates, groups by resolution, sorts bigger first and
/// marks native/default/current. Pure value type; the app turns keys into strings.
public struct ModeCatalog: Sendable {
    /// Groups for the menu: by width descending, then height, HiDPI first.
    public var groups: [ResolutionGroup]
    /// Desktop-usable (plus current) deduplicated modes kept for profile matching.
    private var modes: [DisplayMode]
    /// True when the panel is Retina-class (has HiDPI modes): the menu then shows
    /// HiDPI, native and default groups and hides the rest behind «Show All Modes».
    public var showsHiDPIOnlyByDefault: Bool

    public init(modes: [DisplayMode], current: DisplayMode?) {
        // Unusable-for-desktop variants (the `kCGDisplayShowDuplicateLowResolutionModes`
        // extras) only bloat the list; the current mode is always kept.
        let usable = modes.filter { $0.isUsableForDesktop || $0 == current }
        let deduped = Self.deduplicate(usable)

        self.modes = deduped
        self.showsHiDPIOnlyByDefault = deduped.contains { $0.isHiDPI }

        let currentKey = current.map { ResolutionKey(width: $0.width, height: $0.height,
                                                     isHiDPI: $0.isHiDPI) }
        var grouped: [ResolutionKey: [DisplayMode]] = [:]
        for mode in deduped {
            grouped[ResolutionKey(width: mode.width, height: mode.height,
                                  isHiDPI: mode.isHiDPI), default: []].append(mode)
        }
        self.groups = grouped.map { key, groupModes in
            var groupModes = groupModes
            groupModes.sort { Self.rateOrdered($0, $1) }
            return ResolutionGroup(
                key: key,
                modes: groupModes,
                isNative: groupModes.contains { $0.isNative },
                isDefault: groupModes.contains { $0.isDefault },
                isCurrent: key == currentKey
            )
        }
        .sorted {
            if $0.key.width != $1.key.width { return $0.key.width > $1.key.width }
            if $0.key.height != $1.key.height { return $0.key.height > $1.key.height }
            return $0.key.isHiDPI && !$1.key.isHiDPI
        }
    }

    /// Groups for the menu. With HiDPI-only default the menu shows HiDPI variants
    /// plus native/default/current; `showAll` reveals the whole list.
    public func visibleGroups(showAll: Bool) -> [ResolutionGroup] {
        guard !showAll, showsHiDPIOnlyByDefault else { return groups }
        return groups.filter { $0.key.isHiDPI || $0.isNative || $0.isDefault || $0.isCurrent }
    }

    /// Refresh rates of one resolution group, descending; empty when unknown.
    public func refreshRates(for resolution: ResolutionKey) -> [Double] {
        guard let group = groups.first(where: { $0.key == resolution }) else { return [] }
        var seen: Set<Int> = []
        var rates: [Double] = []
        for mode in group.modes where seen.insert(Self.hundredHz(mode.refreshRate)).inserted {
            rates.append(mode.refreshRate)
        }
        return rates
    }

    /// Profile lookup (docs/reference/data-model.md): exact size, refresh within
    /// ±0.5 Hz, nearest rate wins; nil when the display cannot do the mode.
    public func bestMatch(for spec: ModeSpec) -> DisplayMode? {
        let candidates = modes.filter { spec.matches($0) }
        return candidates.min {
            let a = abs($0.refreshRate - spec.refreshRate)
            let b = abs($1.refreshRate - spec.refreshRate)
            if a != b { return a < b }
            return $0.isNative && !$1.isNative
        }
    }

    // MARK: - Helpers

    /// Same size and rate (±0.01 Hz rounding, docs/phases/02-modes.md) are duplicates;
    /// flags merge with OR.
    private static func deduplicate(_ modes: [DisplayMode]) -> [DisplayMode] {
        var byKey: [ModeDedupKey: DisplayMode] = [:]
        var order: [ModeDedupKey] = []
        for mode in modes {
            let key = ModeDedupKey(width: mode.width, height: mode.height,
                                   pixelWidth: mode.pixelWidth, pixelHeight: mode.pixelHeight,
                                   hundredHz: hundredHz(mode.refreshRate))
            if var kept = byKey[key] {
                kept.isNative = kept.isNative || mode.isNative
                kept.isDefault = kept.isDefault || mode.isDefault
                byKey[key] = kept
            } else {
                var kept = mode
                kept.isNative = mode.isNative
                kept.isDefault = mode.isDefault
                byKey[key] = kept
                order.append(key)
            }
        }
        return order.compactMap { byKey[$0] }
    }

    private static func hundredHz(_ rate: Double) -> Int {
        Int((rate * 100).rounded())
    }

    /// Refresh rates only: descending, zero rate last (built-in panels report 0 —
    /// docs/phases/02-modes.md, «Подводные камни»).
    private static func rateOrdered(_ lhs: DisplayMode, _ rhs: DisplayMode) -> Bool {
        if (lhs.refreshRate > 0) != (rhs.refreshRate > 0) { return lhs.refreshRate > 0 }
        return lhs.refreshRate > rhs.refreshRate
    }
}

private struct ModeDedupKey: Hashable {
    var width: Int
    var height: Int
    var pixelWidth: Int
    var pixelHeight: Int
    var hundredHz: Int
}
