import CoreGraphics

/// Pure geometry over display frames (docs/reference/core-api.md, «Геометрия»).
/// `layout` and `snap` arrive with phases 5 and 7.
public enum ArrangementMath {
    /// Origins relative to the main display's top-left, so the main sits at (0, 0).
    /// CG keeps the main at the origin already; this normalizes frames coming from
    /// elsewhere (a stored profile, a proposed layout).
    public static func normalize(_ frames: [CGDirectDisplayID: CGRect],
                                 main: CGDirectDisplayID) -> [CGDirectDisplayID: Point] {
        shifted(frames, anchor: frames[main]?.origin ?? .zero)
    }

    /// New origins after promoting `id` to main: the physical layout does not move,
    /// CG coordinates re-anchor to the new main's top-left, so every other display
    /// must be re-set to `oldOrigin − newMainOrigin` (used before phase 3 switches
    /// the main display around a disable).
    public static func makeMain(_ id: CGDirectDisplayID,
                                frames: [CGDirectDisplayID: CGRect]) -> [CGDirectDisplayID: Point] {
        shifted(frames, anchor: frames[id]?.origin ?? .zero)
    }

    private static func shifted(_ frames: [CGDirectDisplayID: CGRect],
                                anchor: CGPoint) -> [CGDirectDisplayID: Point] {
        frames.mapValues { Point(x: $0.origin.x - anchor.x, y: $0.origin.y - anchor.y) }
    }
}
