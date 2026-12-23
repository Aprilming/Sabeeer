import AppKit
import Testing
import MacSaberShared
import Foundation
@testable import ModuleMenuBarCalendar

struct CalendarDateMathTests {
    private let calendar = CalendarTestSupport.calendar()

    @Test func testMonthArithmeticAndRollover() {
        let dec23 = CalendarTestSupport.date(2026, 12, 23, hour: 15)
        let monthStart = CalendarDateMath.startOfMonth(dec23, calendar: calendar)
        #expect(monthStart == CalendarTestSupport.date(2026, 12, 1))

        let jan = CalendarDateMath.monthStart(offsetBy: 1, from: monthStart, calendar: calendar)
        #expect(jan == CalendarTestSupport.date(2027, 1, 1))

        let nov = CalendarDateMath.monthStart(offsetBy: -1, from: jan, calendar: calendar)
        #expect(nov == CalendarTestSupport.date(2026, 12, 1))

        let previous = CalendarDateMath.monthStart(offsetBy: -1, from: monthStart, calendar: calendar)
        #expect(previous == CalendarTestSupport.date(2026, 11, 1))
    }

    @Test func testAddingDaysCrossesMonthAndYear() {
        let dec31 = CalendarTestSupport.date(2026, 12, 31)
        #expect(CalendarDateMath.addingDays(1, to: dec31, calendar: calendar) == CalendarTestSupport.date(2027, 1, 1))
        #expect(CalendarDateMath.addingDays(-31, to: dec31, calendar: calendar) == CalendarTestSupport.date(2026, 11, 30))
    }

    @Test func testNextMinuteBoundary() {
        let withSeconds = CalendarTestSupport.date(2026, 12, 23, hour: 10, minute: 5).addingTimeInterval(23)
        #expect(CalendarDateMath.nextMinuteBoundary(after: withSeconds, calendar: calendar) == CalendarTestSupport.date(2026, 12, 23, hour: 10, minute: 6))
        let exact = CalendarTestSupport.date(2026, 12, 23, hour: 10, minute: 5)
        #expect(CalendarDateMath.nextMinuteBoundary(after: exact, calendar: calendar) == CalendarTestSupport.date(2026, 12, 23, hour: 10, minute: 6))
        let endOfHour = CalendarTestSupport.date(2026, 12, 23, hour: 10, minute: 59).addingTimeInterval(59)
        #expect(CalendarDateMath.nextMinuteBoundary(after: endOfHour, calendar: calendar) == CalendarTestSupport.date(2026, 12, 23, hour: 11, minute: 0))
    }

    @Test func testNextHourBoundary() {
        let date = CalendarTestSupport.date(2026, 12, 23, hour: 10, minute: 5)
        #expect(CalendarDateMath.nextHourBoundary(after: date, calendar: calendar) == CalendarTestSupport.date(2026, 12, 23, hour: 11, minute: 0))
        let late = CalendarTestSupport.date(2026, 12, 23, hour: 23, minute: 59)
        #expect(CalendarDateMath.nextHourBoundary(after: late, calendar: calendar) == CalendarTestSupport.date(2026, 12, 24, hour: 0, minute: 0))
    }

    @Test func testShouldChime() {
        let nineFiftyNine = CalendarTestSupport.date(2026, 12, 23, hour: 9, minute: 59)
        let ten = CalendarTestSupport.date(2026, 12, 23, hour: 10, minute: 0)
        let tenOhOne = CalendarTestSupport.date(2026, 12, 23, hour: 10, minute: 1)

        #expect(!CalendarDateMath.shouldChime(previousTick: nil, now: ten, enabled: true, calendar: calendar))
        #expect(CalendarDateMath.shouldChime(previousTick: nineFiftyNine, now: ten, enabled: true, calendar: calendar))
        #expect(!CalendarDateMath.shouldChime(previousTick: nineFiftyNine, now: ten, enabled: false, calendar: calendar))
        #expect(!CalendarDateMath.shouldChime(previousTick: ten, now: tenOhOne, enabled: true, calendar: calendar))

        // Missed ticks or app wake/clock jumps must not replay a chime off the hour boundary.
        let tenFifteen = CalendarTestSupport.date(2026, 12, 23, hour: 10, minute: 15)
        #expect(!CalendarDateMath.shouldChime(previousTick: nineFiftyNine, now: tenOhOne, enabled: true, calendar: calendar))
        #expect(!CalendarDateMath.shouldChime(previousTick: nineFiftyNine, now: tenFifteen, enabled: true, calendar: calendar))

        let midnight = CalendarTestSupport.date(2026, 12, 24, hour: 0, minute: 0)
        let elevenFiftyNine = CalendarTestSupport.date(2026, 12, 23, hour: 23, minute: 59)
        #expect(CalendarDateMath.shouldChime(previousTick: elevenFiftyNine, now: midnight, enabled: true, calendar: calendar))

        // A sleep/long-delay gap can land exactly on an hour boundary but must not chime.
        let eleven = CalendarTestSupport.date(2026, 12, 23, hour: 11, minute: 0)
        #expect(!CalendarDateMath.shouldChime(previousTick: nineFiftyNine, now: eleven, enabled: true, calendar: calendar))
    }

    @Test func testFetchRangeCoversGridAndAgenda() {
        let monthStart = CalendarTestSupport.date(2026, 12, 1)
        let selected = CalendarTestSupport.date(2026, 12, 23)

        let shortRange = CalendarDateMath.fetchRange(
            monthStart: monthStart,
            selectedDate: selected,
            eventListDays: 7,
            weekStart: .sunday,
            calendar: calendar
        )
        // Grid: Nov 29 2026 ... Jan 10 2027 (42 days, exclusive end) padded by 1 day.
        #expect(shortRange.start == CalendarTestSupport.date(2026, 11, 28))
        #expect(shortRange.end == CalendarTestSupport.date(2027, 1, 11))

        let longRange = CalendarDateMath.fetchRange(
            monthStart: monthStart,
            selectedDate: selected,
            eventListDays: 31,
            weekStart: .sunday,
            calendar: calendar
        )
        // Agenda: Dec 23 + 31 days = Jan 23 2027, padded by 1 day.
        #expect(longRange.start == CalendarTestSupport.date(2026, 11, 28))
        #expect(longRange.end == CalendarTestSupport.date(2027, 1, 24))

        let zeroDaysRange = CalendarDateMath.fetchRange(
            monthStart: monthStart,
            selectedDate: selected,
            eventListDays: 0,
            weekStart: .sunday,
            calendar: calendar
        )
        #expect(zeroDaysRange.start == CalendarTestSupport.date(2026, 11, 28))
        #expect(zeroDaysRange.end == CalendarTestSupport.date(2027, 1, 11))
    }

    @Test func testKeyCommandResolution() {
        #expect(CalendarKeyCommandResolver.resolve(keyCode: 123, modifiers: []) == .previousDay)
        #expect(CalendarKeyCommandResolver.resolve(keyCode: 124, modifiers: []) == .nextDay)
        #expect(CalendarKeyCommandResolver.resolve(keyCode: 123, modifiers: [.option]) == .previousMonth)
        #expect(CalendarKeyCommandResolver.resolve(keyCode: 124, modifiers: [.option]) == .nextMonth)
        #expect(CalendarKeyCommandResolver.resolve(keyCode: 126, modifiers: []) == .previousWeek)
        #expect(CalendarKeyCommandResolver.resolve(keyCode: 125, modifiers: []) == .nextWeek)
        #expect(CalendarKeyCommandResolver.resolve(keyCode: 116, modifiers: []) == .previousMonth)
        #expect(CalendarKeyCommandResolver.resolve(keyCode: 121, modifiers: []) == .nextMonth)
        #expect(CalendarKeyCommandResolver.resolve(keyCode: 53, modifiers: []) == .close)
        #expect(CalendarKeyCommandResolver.resolve(keyCode: 31, modifiers: [.command]) == .openCalendar)
        #expect(CalendarKeyCommandResolver.resolve(keyCode: 17, modifiers: [.command]) == .today)
        #expect(CalendarKeyCommandResolver.resolve(keyCode: 123, modifiers: [.command]) == nil)
        #expect(CalendarKeyCommandResolver.resolve(keyCode: 0, modifiers: []) == nil)
    }
}
