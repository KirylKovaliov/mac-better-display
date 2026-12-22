import CoreGraphics
import Testing

@testable import DisplayCore

struct ArrangementMathTests {
    private let mainID: CGDirectDisplayID = 0x1
    private let rightID: CGDirectDisplayID = 0x2
    private let aboveID: CGDirectDisplayID = 0x3

    @Test func normalizeShiftsMainToOrigin() {
        // Frames not anchored at the main (e.g. restored from a profile).
        let frames: [CGDirectDisplayID: CGRect] = [
            mainID: CGRect(x: 500, y: 400, width: 1512, height: 982),
            rightID: CGRect(x: 2012, y: 400, width: 1920, height: 1080),
        ]
        let origins = ArrangementMath.normalize(frames, main: mainID)
        #expect(origins[mainID] == Point(x: 0, y: 0))
        #expect(origins[rightID] == Point(x: 1512, y: 0))
    }

    @Test func normalizeCGShapedInputIsIdentity() {
        // CG always keeps the main at (0,0): normalizing live frames changes nothing.
        let frames: [CGDirectDisplayID: CGRect] = [
            mainID: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            rightID: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
        ]
        let origins = ArrangementMath.normalize(frames, main: mainID)
        #expect(origins == [mainID: Point(x: 0, y: 0), rightID: Point(x: 1920, y: 0)])
    }

    @Test func makeMainHorizontalKeepsPhysicalLayout() {
        let frames: [CGDirectDisplayID: CGRect] = [
            mainID: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            rightID: CGRect(x: 1920, y: 0, width: 3840, height: 2160),
            aboveID: CGRect(x: -1000, y: -1080, width: 1920, height: 1080),
        ]
        let origins = ArrangementMath.makeMain(rightID, frames: frames)
        // New main at the origin…
        #expect(origins[rightID] == Point(x: 0, y: 0))
        // …old main now sits left of it, the top display keeps its relative place.
        #expect(origins[mainID] == Point(x: -1920, y: 0))
        #expect(origins[aboveID] == Point(x: -2920, y: -1080))
    }

    @Test func makeMainVerticalKeepsPhysicalLayout() {
        let frames: [CGDirectDisplayID: CGRect] = [
            mainID: CGRect(x: 0, y: 0, width: 1512, height: 982),
            aboveID: CGRect(x: 0, y: -1080, width: 1920, height: 1080),
        ]
        let origins = ArrangementMath.makeMain(aboveID, frames: frames)
        #expect(origins[aboveID] == Point(x: 0, y: 0))
        // The old main hangs below the new one.
        #expect(origins[mainID] == Point(x: 0, y: 1080))
    }

    @Test func missingAnchorFallsBackToRawOrigins() {
        let frames: [CGDirectDisplayID: CGRect] = [mainID: CGRect(x: 10, y: 20, width: 100, height: 100)]
        #expect(ArrangementMath.normalize(frames, main: 0xFF) == [mainID: Point(x: 10, y: 20)])
        #expect(ArrangementMath.makeMain(0xFF, frames: frames) == [mainID: Point(x: 10, y: 20)])
    }
}
