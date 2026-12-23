import Testing
import MacSaberShared
import Foundation
@testable import ModuleMenuBarCalendar

struct CalendarDateFormatterTests {
    private let calendar = CalendarTestSupport.calendar()
    private let locale = Locale(identifier: "zh_CN")

    @Test func testMenuBarTextWithDefaultFormat() {
        let date = CalendarTestSupport.date(2026, 12, 23, hour: 10, minute: 0)
        let text = CalendarDateFormatter.menuBarText(
            for: date,
            format: "M/d E",
            locale: locale,
            timeZone: CalendarTestSupport.timeZone
        )
        #expect(text == "12/23 周三")
    }

    @Test func testMenuBarTextFallsBackToDefaultForEmptyOrWhitespaceFormat() {
        let date = CalendarTestSupport.date(2026, 12, 23)
        #expect(CalendarDateFormatter.menuBarText(for: date, format: "", locale: locale, timeZone: CalendarTestSupport.timeZone) == "12/23 周三")
        #expect(CalendarDateFormatter.menuBarText(for: date, format: "   ", locale: locale, timeZone: CalendarTestSupport.timeZone) == "12/23 周三")
    }

    @Test func testCustomFormats() {
        let date = CalendarTestSupport.date(2026, 12, 23, hour: 10, minute: 0)
        #expect(CalendarDateFormatter.menuBarText(for: date, format: "yyyy-MM-dd", locale: locale, timeZone: CalendarTestSupport.timeZone) == "2026-12-23")
        #expect(CalendarDateFormatter.menuBarText(for: date, format: "M月d日 EEEE", locale: locale, timeZone: CalendarTestSupport.timeZone) == "12月23日 星期三")
        #expect(CalendarDateFormatter.menuBarText(for: date, format: "MM/dd", locale: locale, timeZone: CalendarTestSupport.timeZone) == "12/23")
    }

    @Test func testMonthTitle() {
        #expect(CalendarDateFormatter.monthTitle(year: 2026, month: 12) == "12月 2026")
        #expect(CalendarDateFormatter.monthTitle(year: 2027, month: 1) == "1月 2027")
    }

    @Test func testWeekdaySymbolsForEachWeekStart() {
        #expect(CalendarDateFormatter.weekdaySymbols(weekStart: .sunday) == ["日", "一", "二", "三", "四", "五", "六"])
        #expect(CalendarDateFormatter.weekdaySymbols(weekStart: .monday) == ["一", "二", "三", "四", "五", "六", "日"])
        #expect(CalendarDateFormatter.weekdaySymbols(weekStart: .saturday) == ["六", "日", "一", "二", "三", "四", "五"])
    }

    @Test func testWeekdayLabelAndTimeString() {
        let date = CalendarTestSupport.date(2026, 12, 23, hour: 14, minute: 5)
        #expect(CalendarDateFormatter.weekdayLabel(for: date, calendar: calendar) == "周三")
        #expect(CalendarDateFormatter.timeString(for: date, calendar: calendar) == "14:05")
    }

    @Test func testEventTimeText() {
        let start = CalendarTestSupport.date(2026, 12, 23, hour: 9, minute: 30)
        let end = CalendarTestSupport.date(2026, 12, 23, hour: 10, minute: 45)
        #expect(CalendarDateFormatter.eventTimeText(start: start, end: end, isAllDay: false, calendar: calendar) == "09:30-10:45")
        #expect(CalendarDateFormatter.eventTimeText(start: start, end: end, isAllDay: true, calendar: calendar) == "全天")
        #expect(CalendarDateFormatter.eventTimeText(
                start: start,
                end: CalendarTestSupport.date(2026, 12, 23, hour: 12, minute: 0),
                isAllDay: false,
                isReminder: true,
                calendar: calendar
            ) == "09:30")
    }

    @Test func testAgendaDayTitle() {
        let today = CalendarTestSupport.date(2026, 12, 23)
        #expect(CalendarDateFormatter.agendaDayTitle(for: today, today: today, calendar: calendar) == "今天 · 12月23日 周三")
        #expect(CalendarDateFormatter.agendaDayTitle(for: CalendarTestSupport.date(2026, 12, 24), today: today, calendar: calendar) == "明天 · 12月24日 周四")
        #expect(CalendarDateFormatter.agendaDayTitle(for: CalendarTestSupport.date(2026, 12, 22), today: today, calendar: calendar) == "昨天 · 12月22日 周二")
        #expect(CalendarDateFormatter.agendaDayTitle(for: CalendarTestSupport.date(2026, 12, 27), today: today, calendar: calendar) == "12月27日 周日")
    }

    @Test func testDayIdentifier() {
        #expect(CalendarDateFormatter.dayIdentifier(for: CalendarTestSupport.date(2026, 12, 3), calendar: calendar) == "2026-12-03")
    }
}
