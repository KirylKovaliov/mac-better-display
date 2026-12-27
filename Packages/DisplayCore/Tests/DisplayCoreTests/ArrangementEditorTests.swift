import CoreGraphics
import Foundation
import Testing

@testable import DisplayCore

@Suite("ArrangementEditor")
struct ArrangementEditorTests {
    @Test("edges within the threshold snap, farther ones stay free")
    func snapping() {
        let others = [CGRect(x: 0, y: 0, width: 100, height: 100)]
        // Right edge at 205 wants the other's right edge at 200? No such — the near
        // target is the other's maxX 100 for the left edge: 105 → 100.
        let snapped = ArrangementEditor.snapped(origin: CGPoint(x: 105, y: 500),
                                                size: CGSize(width: 100, height: 100),
                                                near: others)
        #expect(abs(snapped.x - 100) < 0.001)
        // 120 is 20 away from 100 — outside the 12 pt threshold: free movement.
        let free = ArrangementEditor.snapped(origin: CGPoint(x: 120, y: 500),
                                             size: CGSize(width: 100, height: 100),
                                             near: others)
        #expect(abs(free.x - 120) < 0.001)
    }

    @Test("snapping is independent per axis and picks the nearest target")
    func snappingNearest() {
        let others = [CGRect(x: 0, y: 0, width: 100, height: 100),
                      CGRect(x: 0, y: 112, width: 100, height: 100)]
        // Bottom edge at 214 is 2 away from 212 (other maxY), top at 116 is 4 away
        // from 112 — the closer pair wins: y 116 → 112.
        let snapped = ArrangementEditor.snapped(origin: CGPoint(x: 500, y: 116),
                                                size: CGSize(width: 100, height: 100),
                                                near: others)
        #expect(abs(snapped.y - 112) < 0.001)
        #expect(abs(snapped.x - 500) < 0.001)  // no x targets nearby
    }

    @Test("overlaps are resolved by the smallest push")
    func pushOut() {
        let other = CGRect(x: -50, y: 0, width: 100, height: 100)
        let pushed = ArrangementEditor.pushedOut(dragged: CGRect(x: 0, y: 0, width: 100, height: 100),
                                                 from: [other])
        #expect(pushed.minX >= other.maxX - 0.001)  // pushed out to the right, the shorter way
        #expect(pushed.width == 100 && pushed.height == 100)
    }

    @Test("a chain of overlaps resolves to a gapless non-overlapping row")
    func pushOutChain() {
        let others = [CGRect(x: -100, y: 0, width: 100, height: 100),
                      CGRect(x: 100, y: 0, width: 100, height: 100)]
        let pushed = ArrangementEditor.pushedOut(dragged: CGRect(x: -20, y: 0, width: 100, height: 100),
                                                 from: others)
        for other in others {
            let hit = pushed.intersection(other)
            #expect(hit.isNull || hit.width <= 0.6 || hit.height <= 0.6,
                    "still overlapping \(other)")
        }
    }

    @Test("projection fits, centers and round-trips")
    func projection() {
        let frames = [CGRect(x: 0, y: 0, width: 100, height: 50),
                      CGRect(x: 100, y: 0, width: 100, height: 50)]
        let (scale, offset) = ArrangementEditor.projection(of: frames, into: CGSize(width: 400, height: 300))
        #expect(scale > 0.5 && scale <= 2)
        let canvas = ArrangementEditor.toCanvas(CGPoint(x: 50, y: 25), scale: scale, offset: offset)
        let back = ArrangementEditor.toCG(canvas, scale: scale, offset: offset)
        #expect(abs(back.x - 50) < 0.01 && abs(back.y - 25) < 0.01)
        // The content is centered: the union center maps to the canvas center.
        let center = ArrangementEditor.toCanvas(CGPoint(x: 100, y: 25), scale: scale, offset: offset)
        #expect(abs(center.x - 200) < 0.01)
        #expect(abs(center.y - 150) < 0.01)
    }
}
