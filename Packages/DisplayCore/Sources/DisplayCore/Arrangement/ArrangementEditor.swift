import CoreGraphics
import Foundation

/// Pure math behind the drag-and-drop canvas (docs/phases/07 §7.4): edge snapping,
/// overlap push-out and canvas↔CG conversion. The canvas view only draws rectangles
/// and forwards gestures — every rule lives here, tested.
///
/// Rectangles are in CG global points (y down, main top-left); the canvas shows the
/// same orientation scaled to fit.
public enum ArrangementEditor {
    /// Snap threshold in canvas points per the plan (12 px).
    public static let snapThreshold: Double = 12

    /// The candidate origin after snapping the dragged rect to the edges of the
    /// others: left↔left/right, right↔left/right, top and bottom likewise. Each
    /// axis takes its nearest snap within `threshold` (in destination units); free
    /// movement when nothing is near.
    public static func snapped(origin: CGPoint, size: CGSize, near others: [CGRect],
                               threshold: Double = snapThreshold) -> CGPoint {
        func bestDelta(edges: [CGFloat], targets: [CGFloat]) -> CGFloat? {
            var best: CGFloat?
            for target in targets {
                for edge in edges {
                    let delta = target - edge
                    if abs(delta) <= threshold, best == nil || abs(delta) < abs(best!) {
                        best = delta
                    }
                }
            }
            return best
        }
        let xEdges = [origin.x, origin.x + size.width]
        let yEdges = [origin.y, origin.y + size.height]
        var x = origin.x
        var y = origin.y
        let valid = others.filter { $0.width > 1 && $0.height > 1 }
        if let dx = bestDelta(edges: xEdges, targets: valid.flatMap { [$0.minX, $0.maxX] }) {
            x += dx
        }
        if let dy = bestDelta(edges: yEdges, targets: valid.flatMap { [$0.minY, $0.maxY] }) {
            y += dy
        }
        return CGPoint(x: x, y: y)
    }

    /// The dragged rect moved by the smallest total shift so it no longer overlaps
    /// any of `others`. Overlap is forbidden on the canvas (docs/phases/07 §7.4);
    /// repeated a few times because pushing out of one can enter another.
    public static func pushedOut(dragged: CGRect, from others: [CGRect]) -> CGRect {
        var rect = dragged
        for _ in 0 ..< others.count + 1 {
            var moved = false
            for other in others {
                let intersection = rect.intersection(other)
                guard !intersection.isNull, intersection.width > 0.5, intersection.height > 0.5
                else { continue }
                // Push along the axis of the smallest penetration.
                let shiftX = intersection.width + 0.5
                let shiftY = intersection.height + 0.5
                if shiftX <= shiftY {
                    rect.origin.x += rect.midX < other.midX ? -shiftX : shiftX
                } else {
                    rect.origin.y += rect.midY < other.midY ? -shiftY : shiftY
                }
                moved = true
            }
            if !moved { break }
        }
        return rect
    }

    /// Fits `frames` into `canvasSize` with padding: returns the uniform scale and
    /// the offset that centers the content. CG y-down is kept — no flip.
    public static func projection(of frames: [CGRect], into canvasSize: CGSize,
                                  padding: CGFloat = 24) -> (scale: CGFloat, offset: CGSize) {
        let union = frames.reduce(CGRect.null) { $0.union($1) }
        guard !union.isNull, union.width > 0, union.height > 0 else { return (1, .zero) }
        let available = CGSize(width: max(canvasSize.width - padding * 2, 10),
                               height: max(canvasSize.height - padding * 2, 10))
        let scale = min(available.width / union.width, available.height / union.height, CGFloat(2))
        let size = CGSize(width: union.width * scale, height: union.height * scale)
        let offset = CGSize(width: (canvasSize.width - size.width) / 2 - union.minX * scale,
                            height: (canvasSize.height - size.height) / 2 - union.minY * scale)
        return (scale, offset)
    }

    /// Canvas point → CG point for the given projection.
    public static func toCG(_ point: CGPoint, scale: CGFloat, offset: CGSize) -> CGPoint {
        CGPoint(x: (point.x - offset.width) / scale,
                y: (point.y - offset.height) / scale)
    }

    /// CG point → canvas point.
    public static func toCanvas(_ point: CGPoint, scale: CGFloat, offset: CGSize) -> CGPoint {
        CGPoint(x: point.x * scale + offset.width, y: point.y * scale + offset.height)
    }
}
