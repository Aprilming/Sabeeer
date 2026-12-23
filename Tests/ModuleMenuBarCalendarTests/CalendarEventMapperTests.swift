import Testing
import MacSaberShared
import Foundation
@testable import ModuleMenuBarCalendar

struct CalendarEventMapperTests {
    private let calendar = CalendarTestSupport.calendar()

    @Test func testTimedEventMapping() {
        let start = CalendarTestSupport.date(2026, 12, 23, hour: 10, minute: 0)
        let end = CalendarTestSupport.date(2026, 12, 23, hour: 11, minute: 30)
        let payload = CalendarEventPayload(
            identifier: "event-1",
            title: "  团队周会  ",
            startDate: start,
            endDate: end,
            isAllDay: false,
            location: "  会议室 A ",
            notes: "   \n  ",
            calendarIdentifier: "cal-work",
            calendarTitle: "工作",
            sourceTitle: "iCloud",
            colorHex: "#aabbcc"
        )

        let item = CalendarEventMapper.makeItem(from: payload, calendar: calendar)
        #expect((item) != nil)
        #expect(item?.id == "event:event-1")
        #expect(item?.title == "团队周会")
        #expect(item?.startDate == start)
        #expect(item?.endDate == end)
        #expect(item?.isAllDay == false)
        #expect(item?.location == "会议室 A")
        #expect(item?.notes == nil)
        #expect(item?.calendarEntryID == "event:cal-work")
        #expect(item?.calendarTitle == "工作")
        #expect(item?.sourceTitle == "iCloud")
        #expect(item?.colorHex == "#AABBCC")
        #expect(item?.isReminder == false)
        #expect(item?.isCompleted == false)
        #expect(item?.hasDueDate == true)
    }

    @Test func testEventDefaultsAndNormalization() {
        let start = CalendarTestSupport.date(2026, 12, 23, hour: 10)
        let payload = CalendarEventPayload(
            identifier: "event-2",
            title: "   ",
            startDate: start,
            endDate: start,
            isAllDay: false,
            calendarIdentifier: "cal",
            calendarTitle: "日历",
            sourceTitle: "",
            colorHex: "not-a-color"
        )
        let item = CalendarEventMapper.makeItem(from: payload, calendar: calendar)
        #expect(item?.title == CalendarEventMapper.untitledFallback)
        #expect(item?.colorHex == CalendarEventMapper.defaultColorHex)
        #expect(item?.location == nil)
        #expect(item?.notes == nil)
    }

    @Test func testEventWithEndBeforeStartIsClamped() {
        let start = CalendarTestSupport.date(2026, 12, 23, hour: 10)
        let earlier = CalendarTestSupport.date(2026, 12, 23, hour: 9)
        let payload = CalendarEventPayload(
            identifier: "event-3",
            title: "反向时间",
            startDate: start,
            endDate: earlier,
            isAllDay: false,
            calendarIdentifier: "cal",
            calendarTitle: "日历",
            sourceTitle: "iCloud",
            colorHex: "#FF9500"
        )
        let item = CalendarEventMapper.makeItem(from: payload, calendar: calendar)
        #expect(item?.endDate == start)
    }

    @Test func testAllDayEventNormalizesToDayBoundaries() {
        let start = CalendarTestSupport.date(2026, 12, 23, hour: 15)
        let end = CalendarTestSupport.date(2026, 12, 23, hour: 16)
        let singleDay = CalendarEventMapper.makeItem(
            from: CalendarEventPayload(
                identifier: "allday-1",
                title: "全天",
                startDate: start,
                endDate: end,
                isAllDay: true,
                calendarIdentifier: "cal",
                calendarTitle: "日历",
                sourceTitle: "iCloud",
                colorHex: "#34C759"
            ),
            calendar: calendar
        )
        #expect(singleDay?.startDate == CalendarTestSupport.date(2026, 12, 23))
        #expect(singleDay?.endDate == CalendarTestSupport.date(2026, 12, 24))
        #expect(singleDay?.isAllDay == true)

        let multiDay = CalendarEventMapper.makeItem(
            from: CalendarEventPayload(
                identifier: "allday-2",
                title: "跨天",
                startDate: CalendarTestSupport.date(2026, 12, 23),
                endDate: CalendarTestSupport.date(2026, 12, 25),
                isAllDay: true,
                calendarIdentifier: "cal",
                calendarTitle: "日历",
                sourceTitle: "iCloud",
                colorHex: "#34C759"
            ),
            calendar: calendar
        )
        #expect(multiDay?.startDate == CalendarTestSupport.date(2026, 12, 23))
        #expect(multiDay?.endDate == CalendarTestSupport.date(2026, 12, 25))
        #expect(multiDay?.occurs(on: CalendarTestSupport.date(2026, 12, 23), calendar: calendar) == true)
        #expect(multiDay?.occurs(on: CalendarTestSupport.date(2026, 12, 24), calendar: calendar) == true)
        #expect(multiDay?.occurs(on: CalendarTestSupport.date(2026, 12, 25), calendar: calendar) == false)
    }

    @Test func testReminderWithoutDueDateIsDropped() {
        let payload = CalendarEventPayload(
            identifier: "rem-1",
            title: "没有日期",
            startDate: Date(),
            endDate: Date(),
            isAllDay: false,
            calendarIdentifier: "list-1",
            calendarTitle: "提醒事项",
            sourceTitle: "iCloud",
            colorHex: "#FF3B30",
            isReminder: true,
            isCompleted: false,
            dueDate: nil,
            hasDueTime: false
        )
        #expect(CalendarEventMapper.makeItem(from: payload, calendar: calendar) == nil)
    }

    @Test func testTimedReminderMapping() {
        let due = CalendarTestSupport.date(2026, 12, 23, hour: 9, minute: 30)
        let payload = CalendarEventPayload(
            identifier: "rem-2",
            title: "交周报",
            startDate: due,
            endDate: due,
            isAllDay: false,
            location: " 线上 ",
            notes: "记得附上链接",
            calendarIdentifier: "list-work",
            calendarTitle: "工作提醒",
            sourceTitle: "iCloud",
            colorHex: "#FF9500",
            isReminder: true,
            isCompleted: true,
            dueDate: due,
            hasDueTime: true
        )
        let item = CalendarEventMapper.makeItem(from: payload, calendar: calendar)
        #expect(item?.id == "reminder:rem-2")
        #expect(item?.calendarEntryID == "reminder:list-work")
        #expect(item?.isReminder == true)
        #expect(item?.isCompleted == true)
        #expect(item?.isAllDay == false)
        #expect(item?.startDate == due)
        #expect(item?.endDate == due)
        #expect(item?.location == "线上")
        #expect(item?.notes == "记得附上链接")
        #expect(item?.hasDueDate == true)
    }

    @Test func testDateOnlyReminderMappingBecomesAllDay() {
        let due = CalendarTestSupport.date(2026, 12, 23, hour: 12)
        let payload = CalendarEventPayload(
            identifier: "rem-3",
            title: "生日提醒",
            startDate: due,
            endDate: due,
            isAllDay: false,
            calendarIdentifier: "list-birthday",
            calendarTitle: "生日",
            sourceTitle: "Other",
            colorHex: "#AF52DE",
            isReminder: true,
            isCompleted: false,
            dueDate: due,
            hasDueTime: false
        )
        let item = CalendarEventMapper.makeItem(from: payload, calendar: calendar)
        #expect(item?.isAllDay == true)
        #expect(item?.startDate == CalendarTestSupport.date(2026, 12, 23))
        #expect(item?.endDate == CalendarTestSupport.date(2026, 12, 24))
        #expect(item?.occurs(on: CalendarTestSupport.date(2026, 12, 23), calendar: calendar) == true)
        #expect(item?.occurs(on: CalendarTestSupport.date(2026, 12, 24), calendar: calendar) == false)
    }

    @Test func testHexNormalization() {
        #expect(CalendarEventMapper.normalizedHex("#aabbcc") == "#AABBCC")
        #expect(CalendarEventMapper.normalizedHex("AABBCC") == "#AABBCC")
        #expect(CalendarEventMapper.normalizedHex("#AABBCCDD") == "#AABBCC")
        #expect(CalendarEventMapper.normalizedHex("#GGGGGG") == CalendarEventMapper.defaultColorHex)
        #expect(CalendarEventMapper.normalizedHex("") == CalendarEventMapper.defaultColorHex)
    }

    @Test func testAllDayCreationRangeConvertsInclusiveEndToExclusiveEnd() {
        let singleDay = CalendarEventMapper.normalizedAllDayCreationRange(
            startDate: CalendarTestSupport.date(2026, 12, 23, hour: 15),
            endDate: CalendarTestSupport.date(2026, 12, 23, hour: 16),
            calendar: calendar
        )
        #expect(singleDay.start == CalendarTestSupport.date(2026, 12, 23))
        #expect(singleDay.end == CalendarTestSupport.date(2026, 12, 24))

        let multiDay = CalendarEventMapper.normalizedAllDayCreationRange(
            startDate: CalendarTestSupport.date(2026, 12, 23, hour: 9),
            endDate: CalendarTestSupport.date(2026, 12, 24, hour: 10),
            calendar: calendar
        )
        #expect(multiDay.start == CalendarTestSupport.date(2026, 12, 23))
        #expect(multiDay.end == CalendarTestSupport.date(2026, 12, 25))

        let reversed = CalendarEventMapper.normalizedAllDayCreationRange(
            startDate: CalendarTestSupport.date(2026, 12, 23),
            endDate: CalendarTestSupport.date(2026, 12, 22),
            calendar: calendar
        )
        #expect(reversed.start == CalendarTestSupport.date(2026, 12, 23))
        #expect(reversed.end == CalendarTestSupport.date(2026, 12, 24))

        let yearRollover = CalendarTestSupport.date(2026, 12, 31, hour: 20)
        let yearRolloverRange = CalendarEventMapper.normalizedAllDayCreationRange(
            startDate: yearRollover,
            endDate: CalendarTestSupport.date(2027, 1, 1, hour: 8),
            calendar: calendar
        )
        #expect(yearRolloverRange.start == CalendarTestSupport.date(2026, 12, 31))
        #expect(yearRolloverRange.end == CalendarTestSupport.date(2027, 1, 2))
    }

    @Test func testNormalizedURL() {
        #expect(CalendarEventMapper.normalizedURL("") == nil)
        #expect(CalendarEventMapper.normalizedURL("   ") == nil)
        #expect(CalendarEventMapper.normalizedURL("https://example.com/meet")?.absoluteString == "https://example.com/meet")
        #expect(CalendarEventMapper.normalizedURL("example.com/room")?.absoluteString == "https://example.com/room")
        #expect(CalendarEventMapper.normalizedURL("  http://localhost:8080  ")?.absoluteString == "http://localhost:8080")
        #expect(CalendarEventMapper.normalizedURL("not a valid url with spaces") == nil)
    }

    @Test func testRecurrenceAndAlertOptions() {
        #expect(CalendarEventRecurrenceOption.none.displayName == "无")
        #expect(CalendarEventRecurrenceOption.allCases.count == 6)
        #expect(CalendarEventAlertOption.none.relativeOffset == nil)
        #expect(CalendarEventAlertOption.atTimeOfEvent.relativeOffset == 0)
        #expect(CalendarEventAlertOption.fifteenMinutesBefore.relativeOffset == -900)
        #expect(CalendarEventAlertOption.oneDayBefore.relativeOffset == -86400)
        #expect(CalendarEventAlertOption.oneWeekBefore.relativeOffset == -604800)
    }
}
