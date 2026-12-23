import Testing
import MacSaberShared
import Foundation
@testable import ModuleMenuBarCalendar

struct CalendarMonthGridTests {
    @Test func testDecember2026SundayStartGridLayout() {
        let grid = CalendarGridBuilder.makeGrid(
            year: 2026,
            month: 12,
            weekStart: .sunday,
            calendar: CalendarTestSupport.calendar(weekStart: .sunday)
        )

        #expect(grid.year == 2026)
        #expect(grid.month == 12)
        #expect(grid.weeks.count == 6)
        #expect(grid.weeks.allSatisfy { $0.count == 7 })
        #expect(grid.weekdaySymbols == ["日", "一", "二", "三", "四", "五", "六"])
        #expect(grid.monthDays.count == 31)
        #expect(grid.days.count == 42)

        let firstRowNumbers = grid.weeks[0].map(\.dayNumber)
        #expect(firstRowNumbers == [29, 30, 1, 2, 3, 4, 5])
        #expect(grid.weeks[0].map(\.isInCurrentMonth) == [false, false, true, true, true, true, true])

        let lastRowNumbers = grid.weeks[5].map(\.dayNumber)
        #expect(lastRowNumbers == [3, 4, 5, 6, 7, 8, 9])
        #expect(grid.weeks[5].allSatisfy { !$0.isInCurrentMonth })
        #expect(grid.weeks[5].first?.month == 1)
        #expect(grid.weeks[5].first?.year == 2027)

        let dec23 = CalendarTestSupport.date(2026, 12, 23)
        let day = grid.day(for: dec23, calendar: CalendarTestSupport.calendar())
        #expect(day?.dayNumber == 23)
        #expect(day?.weekday == .wednesday)
        #expect(day?.column == 3)
        #expect(day?.weekRow == 3)
        #expect(day?.isInCurrentMonth == true)

        #expect(grid.firstDate == CalendarTestSupport.date(2026, 11, 29))
        #expect(grid.lastDate == CalendarTestSupport.date(2027, 1, 9))
        #expect(grid.column(for: .sunday) == 0)
        #expect(grid.column(for: .wednesday) == 3)
        #expect(grid.column(for: .saturday) == 6)
    }

    @Test func testDecember2026MondayStartShiftsColumns() {
        let calendar = CalendarTestSupport.calendar(weekStart: .monday)
        let grid = CalendarGridBuilder.makeGrid(year: 2026, month: 12, weekStart: .monday, calendar: calendar)

        #expect(grid.weekdaySymbols == ["一", "二", "三", "四", "五", "六", "日"])
        #expect(grid.firstDate == CalendarTestSupport.date(2026, 11, 30))
        #expect(grid.weeks[0].map(\.dayNumber) == [30, 1, 2, 3, 4, 5, 6])

        let dec1 = grid.weeks[0][1]
        #expect(dec1.dayNumber == 1)
        #expect(dec1.weekday == .tuesday)
        #expect(grid.column(for: .monday) == 0)
        #expect(grid.column(for: .tuesday) == 1)
        #expect(grid.column(for: .sunday) == 6)
        #expect(grid.monthDays.count == 31)
    }

    @Test func testDecember2026SaturdayStartShiftsColumns() {
        let calendar = CalendarTestSupport.calendar(weekStart: .saturday)
        let grid = CalendarGridBuilder.makeGrid(year: 2026, month: 12, weekStart: .saturday, calendar: calendar)

        #expect(grid.weekdaySymbols == ["六", "日", "一", "二", "三", "四", "五"])
        #expect(grid.firstDate == CalendarTestSupport.date(2026, 11, 28))
        #expect(grid.weeks[0].map(\.dayNumber) == [28, 29, 30, 1, 2, 3, 4])
        #expect(grid.column(for: .tuesday) == 3)
        #expect(grid.monthDays.count == 31)
    }

    @Test func testFebruary2026Has28MonthDaysInFixedSixRows() {
        let calendar = CalendarTestSupport.calendar(weekStart: .sunday)
        let grid = CalendarGridBuilder.makeGrid(year: 2026, month: 2, weekStart: .sunday, calendar: calendar)

        #expect(grid.monthDays.count == 28)
        #expect(grid.weeks.count == 6)
        #expect(grid.firstDate == CalendarTestSupport.date(2026, 2, 1))
        #expect(grid.weeks[0][0].dayNumber == 1)
        #expect(grid.weeks[0][0].weekday == .sunday)
        #expect(grid.weeks[0].allSatisfy { $0.isInCurrentMonth })

        // Month starting on the week start with 28 days is a clean 7 × 4 rectangle.
        #expect(grid.outlinePolygon == [
                CalendarGridPoint(x: 0, y: 0),
                CalendarGridPoint(x: 7, y: 0),
                CalendarGridPoint(x: 7, y: 4),
                CalendarGridPoint(x: 0, y: 4),
            ])
    }

    @Test func testWeekNumbersRespectWeekStart() {
        let calendar = CalendarTestSupport.calendar(weekStart: .sunday)

        // Jan 1 2026 is a Thursday; Sunday-start week 1 begins Dec 28 2025.
        #expect(CalendarGridBuilder.weekNumber(for: CalendarTestSupport.date(2026, 1, 1), weekStart: .sunday, calendar: calendar) == 1)
        #expect(CalendarGridBuilder.weekNumber(for: CalendarTestSupport.date(2026, 1, 3), weekStart: .sunday, calendar: calendar) == 1)
        #expect(CalendarGridBuilder.weekNumber(for: CalendarTestSupport.date(2026, 1, 4), weekStart: .sunday, calendar: calendar) == 2)
        #expect(CalendarGridBuilder.weekNumber(for: CalendarTestSupport.date(2026, 12, 23), weekStart: .sunday, calendar: calendar) == 52)

        let mondayCalendar = CalendarTestSupport.calendar(weekStart: .monday)
        // Jan 1 2026 Thursday belongs to the Monday-start week beginning Dec 29 2025.
        #expect(CalendarGridBuilder.weekNumber(for: CalendarTestSupport.date(2026, 1, 1), weekStart: .monday, calendar: mondayCalendar) == 1)
        #expect(CalendarGridBuilder.weekNumber(for: CalendarTestSupport.date(2026, 1, 5), weekStart: .monday, calendar: mondayCalendar) == 2)
    }

    @Test func testMakeGridContainingDateUsesThatMonth() {
        let calendar = CalendarTestSupport.calendar()
        let grid = CalendarGridBuilder.makeGrid(
            containing: CalendarTestSupport.date(2026, 12, 23, hour: 15),
            weekStart: .sunday,
            calendar: calendar
        )
        #expect(grid.year == 2026)
        #expect(grid.month == 12)
        #expect(grid.outlinePolygon == CalendarMonthOutline.outlinePolygon(for: grid))
    }
}
