import CoreGraphics

/// Pure geometry over display frames (docs/reference/core-api.md, «Геометрия»).
/// `layout` arrived with phase 5; a dedicated `snap` for interactive arrangement
/// arrives with phase 7.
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

    /// Places the layout a profile asks for: the main display at (0, 0), the others at
    /// their saved offsets, then edges snapped together so saved-but-slightly-off
    /// offsets leave neither gaps nor overlaps (docs/phases/05 §5.4: coordinates are
    /// recomputed after mode changes, because sizes change).
    ///
    /// Deterministic: displays are placed by distance from the main one, ties broken
    /// by id. Overlap is resolved by pushing out along the smallest overlap; a gap of
    /// at most `tolerance` points between displays whose projections overlap is closed.
    public static func layout(relativeOrigins: [CGDirectDisplayID: Point],
                              sizes: [CGDirectDisplayID: Size],
                              main: CGDirectDisplayID,
                              tolerance: Double = 24) -> [CGDirectDisplayID: Point] {
        var result: [CGDirectDisplayID: Point] = [main: Point(x: 0, y: 0)]
        let others = relativeOrigins.keys.filter { $0 != main }.sorted {
            let a = relativeOrigins[$0] ?? Point(x: 0, y: 0)
            let b = relativeOrigins[$1] ?? Point(x: 0, y: 0)
            let da = abs(a.x) + abs(a.y), db = abs(b.x) + abs(b.y)
            return da != db ? da < db : $0 < $1
        }
        for id in others {
            let size = sizes[id] ?? Size(width: 0, height: 0)
            var pos = relativeOrigins[id] ?? Point(x: 0, y: 0)
            // Deterministic: placed rectangles are processed in id order. `result`
            // does not change while placing one display.
            let placed = placedRectangles(result, sizes)
            // Push out of overlaps; re-check until stable.
            for _ in 0..<16 {
                guard let key = placed.keys.sorted().first(where: { overlaps(placed[$0]!, pos, size) }),
                      let other = placed[key]
                else { break }
                pos = pushOut(of: pos, size: size, away: other)
            }
            // Close small gaps with every placed rectangle.
            for key in placed.keys.sorted() {
                pos = snap(pos, size: size, to: placed[key]!, tolerance: tolerance)
            }
            result[id] = pos
        }
        return result
    }

    // MARK: - Geometry helpers

    private struct Rect: Equatable {
        var x: Double, y: Double, width: Double, height: Double
        var minX: Double { x }
        var minY: Double { y }
        var maxX: Double { x + width }
        var maxY: Double { y + height }
    }

    private static func rect(_ origin: Point, _ size: Size) -> Rect {
        Rect(x: origin.x, y: origin.y, width: size.width, height: size.height)
    }

    private static func placedRectangles(_ origins: [CGDirectDisplayID: Point],
                                         _ sizes: [CGDirectDisplayID: Size]) -> [CGDirectDisplayID: Rect] {
        origins.reduce(into: [:]) { partial, element in
            if let size = sizes[element.key] {
                partial[element.key] = rect(element.value, size)
            }
        }
    }

    private static func overlaps(_ a: Rect, _ origin: Point, _ size: Size) -> Bool {
        let b = rect(origin, size)
        return a.minX < b.maxX && b.minX < a.maxX && a.minY < b.maxY && b.minY < a.maxY
    }

    /// Push `pos` out of `other` along the dominant axis of the offset from the
    /// other rectangle's center: side-by-side displays separate sideways, stacked
    /// ones vertically, so a mode change (e.g. main growing to UHD) never moves a
    /// neighbor to a different side.
    private static func pushOut(of pos: Point, size: Size, away other: Rect) -> Point {
        let here = rect(pos, size)
        let dx = (here.minX + here.maxX) / 2 - (other.minX + other.maxX) / 2
        let dy = (here.minY + here.maxY) / 2 - (other.minY + other.maxY) / 2
        if abs(dx) >= abs(dy) {
            return dx >= 0 ? Point(x: other.maxX, y: pos.y) : Point(x: other.minX - size.width, y: pos.y)
        }
        return dy >= 0 ? Point(x: pos.x, y: other.maxY) : Point(x: pos.x, y: other.minY - size.height)
    }

    /// Close a positive gap of at most `tolerance` on either axis when the projections
    /// on the other axis overlap.
    private static func snap(_ pos: Point, size: Size, to other: Rect, tolerance: Double) -> Point {
        let here = rect(pos, size)
        var result = pos
        let xOverlap = here.minX < other.maxX && other.minX < here.maxX
        let yOverlap = here.minY < other.maxY && other.minY < here.maxY
        if xOverlap {
            let gapAbove = other.minY - here.maxY    // other above us
            let gapBelow = here.minY - other.maxY    // other below us
            if gapAbove > 0, gapAbove <= tolerance { result.y = other.minY - size.height }
            else if gapBelow > 0, gapBelow <= tolerance { result.y = other.maxY }
        }
        if yOverlap {
            let gapLeft = other.minX - here.maxX
            let gapRight = here.minX - other.maxX
            if gapLeft > 0, gapLeft <= tolerance { result.x = other.minX - size.width }
            else if gapRight > 0, gapRight <= tolerance { result.x = other.maxX }
        }
        return result
    }

    private static func shifted(_ frames: [CGDirectDisplayID: CGRect],
                                anchor: CGPoint) -> [CGDirectDisplayID: Point] {
        frames.mapValues { Point(x: $0.origin.x - anchor.x, y: $0.origin.y - anchor.y) }
    }
}
