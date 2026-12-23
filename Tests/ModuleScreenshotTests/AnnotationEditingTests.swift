import CoreGraphics
import Testing
@testable import ModuleScreenshot

struct AnnotationEditingTests {
    @Test func testRectangleHitTestBorderVsHollowCenter() {
        let rect = AnnotationItem(
            tool: .rectangle,
            lineWidth: 3.5,
            start: CGPoint(x: 100, y: 100),
            end: CGPoint(x: 240, y: 200)
        )

        // Clicking on top/left/bottom/right borders hits
        #expect(rect.hitTest(at: CGPoint(x: 170, y: 100)))
        #expect(rect.hitTest(at: CGPoint(x: 100, y: 150)))
        #expect(rect.hitTest(at: CGPoint(x: 240, y: 150)))
        #expect(rect.hitTest(at: CGPoint(x: 170, y: 200)))

        // Clicking in the hollow center does NOT hit
        #expect(!rect.hitTest(at: CGPoint(x: 170, y: 150)))

        // Clicking far outside does NOT hit
        #expect(!rect.hitTest(at: CGPoint(x: 50, y: 50)))
    }

    @Test func testEllipseHitTestPerimeterVsCenter() {
        let ellipse = AnnotationItem(
            tool: .ellipse,
            lineWidth: 3.5,
            start: CGPoint(x: 100, y: 100),
            end: CGPoint(x: 220, y: 180)
        )

        // Points on the ellipse perimeter hit
        #expect(ellipse.hitTest(at: CGPoint(x: 160, y: 100)))
        #expect(ellipse.hitTest(at: CGPoint(x: 220, y: 140)))
        #expect(ellipse.hitTest(at: CGPoint(x: 100, y: 140)))

        // Center does not hit
        #expect(!ellipse.hitTest(at: CGPoint(x: 160, y: 140)))

        // Corner of bounding box (outside ellipse curve) does not hit
        #expect(!ellipse.hitTest(at: CGPoint(x: 100, y: 100)))
    }

    @Test func testLineAndArrowHitTestAndEndpointHandles() {
        let line = AnnotationItem(
            tool: .line,
            lineWidth: 3.5,
            start: CGPoint(x: 20, y: 20),
            end: CGPoint(x: 120, y: 120)
        )

        #expect(line.hitTest(at: CGPoint(x: 70, y: 70)))
        #expect(line.hitTest(at: CGPoint(x: 72, y: 68)))
        #expect(!line.hitTest(at: CGPoint(x: 70, y: 20)))

        #expect(line.hitTestHandle(at: CGPoint(x: 21, y: 19)) == .lineStart)
        #expect(line.hitTestHandle(at: CGPoint(x: 119, y: 121)) == .lineEnd)
        #expect(line.hitTestHandle(at: CGPoint(x: 70, y: 70)) == nil)

        let movedEnd = line.resized(handle: .lineEnd, to: CGPoint(x: 200, y: 50))
        #expect(movedEnd.start == CGPoint(x: 20, y: 20))
        #expect(movedEnd.end == CGPoint(x: 200, y: 50))
    }

    @Test func testRectangleResizeHandlesAndMinimumSize() {
        let rect = AnnotationItem(
            tool: .rectangle,
            start: CGPoint(x: 50, y: 60),
            end: CGPoint(x: 150, y: 160)
        )

        #expect(rect.hitTestHandle(at: CGPoint(x: 50, y: 60)) == .topLeft)
        #expect(rect.hitTestHandle(at: CGPoint(x: 150, y: 60)) == .topRight)
        #expect(rect.hitTestHandle(at: CGPoint(x: 100, y: 160)) == .bottom)
        #expect(rect.hitTestHandle(at: CGPoint(x: 150, y: 160)) == .bottomRight)

        let enlarged = rect.resized(handle: .bottomRight, to: CGPoint(x: 210, y: 240))
        #expect(enlarged.boundingRect == CGRect(x: 50, y: 60, width: 160, height: 180))

        // Clamped to minSize when dragged past opposite edge
        let clamped = rect.resized(handle: .topLeft, to: CGPoint(x: 300, y: 300), minSize: 10)
        #expect(clamped.boundingRect.width == 10)
        #expect(clamped.boundingRect.height == 10)
    }

    @Test func testTranslateMovesStartEndAndFreehandPoints() {
        let freehand = AnnotationItem(
            tool: .freehand,
            start: CGPoint(x: 10, y: 10),
            end: CGPoint(x: 40, y: 50),
            points: [CGPoint(x: 10, y: 10), CGPoint(x: 25, y: 30), CGPoint(x: 40, y: 50)]
        )

        let moved = freehand.translated(dx: 15, dy: -5)
        #expect(moved.start == CGPoint(x: 25, y: 5))
        #expect(moved.end == CGPoint(x: 55, y: 45))
        #expect(moved.points == [CGPoint(x: 25, y: 5), CGPoint(x: 40, y: 25), CGPoint(x: 55, y: 45)])
        #expect(moved.hitTest(at: CGPoint(x: 40, y: 25)))
        #expect(!moved.hitTest(at: CGPoint(x: 100, y: 100)))
    }

    @Test func testMosaicAndNumberHitTesting() {
        let rectMosaic = AnnotationItem(
            tool: .mosaic,
            start: CGPoint(x: 10, y: 10),
            end: CGPoint(x: 90, y: 60),
            mosaicStyle: .rect
        )
        // Filled mosaic hits in the interior too
        #expect(rectMosaic.hitTest(at: CGPoint(x: 50, y: 35)))
        #expect(rectMosaic.hasResizeHandles)

        let numberBadge = AnnotationItem(
            tool: .number,
            lineWidth: 3.5,
            start: CGPoint(x: 80, y: 80),
            stepNumber: 1
        )
        #expect(numberBadge.hitTest(at: CGPoint(x: 85, y: 82)))
        #expect(!numberBadge.hitTest(at: CGPoint(x: 130, y: 130)))
        #expect(!numberBadge.hasResizeHandles)
    }
}
