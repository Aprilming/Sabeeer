import Testing
import MacSaberShared
import Foundation
@testable import ModuleMenuBarCalendar

struct CalendarMonthOutlineTests {
    @Test func testDecember2026SundayStartOutlineMatchesItsycalShape() {
        let calendar = CalendarTestSupport.calendar(weekStart: .sunday)
        let grid = CalendarGridBuilder.makeGrid(year: 2026, month: 12, weekStart: .sunday, calendar: calendar)
        #expect(grid.outlinePolygon == [
                CalendarGridPoint(x: 2, y: 0),
                CalendarGridPoint(x: 7, y: 0),
                CalendarGridPoint(x: 7, y: 4),
                CalendarGridPoint(x: 5, y: 4),
                CalendarGridPoint(x: 5, y: 5),
                CalendarGridPoint(x: 0, y: 5),
                CalendarGridPoint(x: 0, y: 1),
                CalendarGridPoint(x: 2, y: 1),
            ])
    }

    @Test func testDecember2026MondayStartOutline() {
        let calendar = CalendarTestSupport.calendar(weekStart: .monday)
        let grid = CalendarGridBuilder.makeGrid(year: 2026, month: 12, weekStart: .monday, calendar: calendar)
        #expect(grid.outlinePolygon == [
                CalendarGridPoint(x: 1, y: 0),
                CalendarGridPoint(x: 7, y: 0),
                CalendarGridPoint(x: 7, y: 4),
                CalendarGridPoint(x: 4, y: 4),
                CalendarGridPoint(x: 4, y: 5),
                CalendarGridPoint(x: 0, y: 5),
                CalendarGridPoint(x: 0, y: 1),
                CalendarGridPoint(x: 1, y: 1),
            ])
    }

    @Test func testRectangleMaskPolygon() {
        let mask: [[Bool]] = [
            [true, true],
            [true, true],
        ]
        #expect(CalendarMonthOutline.boundaryPolygon(mask: mask) == [
                CalendarGridPoint(x: 0, y: 0),
                CalendarGridPoint(x: 2, y: 0),
                CalendarGridPoint(x: 2, y: 2),
                CalendarGridPoint(x: 0, y: 2),
            ])
    }

    @Test func testSingleCellAndEmptyMasks() {
        #expect(CalendarMonthOutline.boundaryPolygon(mask: [[true]]) == [
                CalendarGridPoint(x: 0, y: 0),
                CalendarGridPoint(x: 1, y: 0),
                CalendarGridPoint(x: 1, y: 1),
                CalendarGridPoint(x: 0, y: 1),
            ])
        #expect(CalendarMonthOutline.boundaryPolygon(mask: []) == [])
        #expect(CalendarMonthOutline.boundaryPolygon(mask: [[false, false]]) == [])
        #expect(CalendarMonthOutline.boundaryPolygon(mask: []) == [])
    }

    @Test func testPolygonCollinearPointsAreRemoved() {
        // A 3 × 1 horizontal bar should simplify to a 4-corner rectangle.
        let mask: [[Bool]] = [[true, true, true]]
        #expect(CalendarMonthOutline.boundaryPolygon(mask: mask) == [
                CalendarGridPoint(x: 0, y: 0),
                CalendarGridPoint(x: 3, y: 0),
                CalendarGridPoint(x: 3, y: 1),
                CalendarGridPoint(x: 0, y: 1),
            ])
    }

    @Test func testRoundedPathBoundingBoxMatchesCellGrid() {
        let polygon = [
            CalendarGridPoint(x: 0, y: 0),
            CalendarGridPoint(x: 7, y: 0),
            CalendarGridPoint(x: 7, y: 6),
            CalendarGridPoint(x: 0, y: 6),
        ]
        let path = CalendarMonthOutline.roundedPath(
            polygon: polygon,
            cellWidth: 40,
            cellHeight: 38,
            cornerRadius: 8
        )
        #expect(!path.isEmpty)
        let box = path.boundingBoxOfPath
        #expect(abs(box.minX - 0) < 0.001)
        #expect(abs(box.minY - 0) < 0.001)
        #expect(abs(box.maxX - 280) < 0.001)
        #expect(abs(box.maxY - 228) < 0.001)
    }

    @Test func testRoundedPathForNotchedOutlineKeepsGridBounds() {
        let calendar = CalendarTestSupport.calendar(weekStart: .sunday)
        let grid = CalendarGridBuilder.makeGrid(year: 2026, month: 12, weekStart: .sunday, calendar: calendar)
        let path = CalendarMonthOutline.roundedPath(
            polygon: grid.outlinePolygon,
            cellWidth: 30,
            cellHeight: 38,
            cornerRadius: 8,
            origin: CGPoint(x: 20, y: 0)
        )
        let box = path.boundingBoxOfPath
        #expect(abs(box.minX - 20) < 0.001)
        #expect(abs(box.maxX - 230) < 0.001)
        #expect(abs(box.minY - 0) < 0.001)
        #expect(abs(box.maxY - 190) < 0.001)
    }

    @Test func testRoundedPathHandlesDegenerateInput() {
        #expect(CalendarMonthOutline.roundedPath(polygon: [], cellWidth: 10, cellHeight: 10, cornerRadius: 4).isEmpty)
        #expect(CalendarMonthOutline.roundedPath(
            polygon: [CalendarGridPoint(x: 0, y: 0), CalendarGridPoint(x: 1, y: 1)],
            cellWidth: 10,
            cellHeight: 10,
            cornerRadius: 4
        ).isEmpty)
    }
}
