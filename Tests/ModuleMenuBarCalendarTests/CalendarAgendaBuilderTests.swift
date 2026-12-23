import Testing
import MacSaberShared
import Foundation
@testable import ModuleMenuBarCalendar

struct CalendarAgendaBuilderTests {
    private let calendar = CalendarTestSupport.calendar()

    private func event(
        id: String,
        title: String,
        start: Date,
        end: Date,
        allDay: Bool = false,
        calendarEntryID: String = "event:work",
        location: String? = nil
    ) -> CalendarEventItem {
        CalendarEventItem(
            id: "event:\(id)",
            title: title,
            startDate: start,
            endDate: end,
            isAllDay: allDay,
            location: location,
            notes: nil,
            calendarEntryID: calendarEntryID,
            calendarTitle: "工作",
            sourceTitle: "iCloud",
            colorHex: "#FF9500",
            isReminder: false,
            isCompleted: false,
            hasDueDate: true
        )
    }

    private func reminder(
        id: String,
        title: String,
        due: Date?,
        allDay: Bool = true,
        completed: Bool = false,
        calendarEntryID: String = "reminder:list"
    ) -> CalendarEventItem {
        CalendarEventItem(
            id: "reminder:\(id)",
            title: title,
            startDate: due ?? CalendarTestSupport.date(2001, 1, 1),
            endDate: due ?? CalendarTestSupport.date(2001, 1, 1),
            isAllDay: allDay,
            location: nil,
            notes: nil,
            calendarEntryID: calendarEntryID,
            calendarTitle: "提醒事项",
            sourceTitle: "iCloud",
            colorHex: "#FF3B30",
            isReminder: true,
            isCompleted: completed,
            hasDueDate: due != nil
        )
    }

    @Test func testAgendaSortsAllDayFirstThenByStartTime() {
        let today = CalendarTestSupport.date(2026, 12, 23)
        let items = [
            event(
                id: "timed-late",
                title: "傍晚",
                start: CalendarTestSupport.date(2026, 12, 23, hour: 18),
                end: CalendarTestSupport.date(2026, 12, 23, hour: 19)
            ),
            event(
                id: "allday",
                title: "全天",
                start: CalendarTestSupport.date(2026, 12, 23),
                end: CalendarTestSupport.date(2026, 12, 24),
                allDay: true
            ),
            reminder(
                id: "rem-allday",
                title: "提醒",
                due: CalendarTestSupport.date(2026, 12, 23),
                allDay: true
            ),
            event(
                id: "timed-early",
                title: "上午",
                start: CalendarTestSupport.date(2026, 12, 23, hour: 9),
                end: CalendarTestSupport.date(2026, 12, 23, hour: 10)
            ),
            reminder(
                id: "rem-timed",
                title: "定时提醒",
                due: CalendarTestSupport.date(2026, 12, 23, hour: 8, minute: 0),
                allDay: false
            ),
        ]

        let sections = CalendarAgendaBuilder.build(
            items: items,
            anchorDate: today,
            today: today,
            options: CalendarAgendaOptions(days: 1),
            calendar: calendar
        )
        #expect(sections.count == 1)
        #expect(sections[0].id == "2026-12-23")
        #expect(!sections[0].isOverdueSection)
        #expect(sections[0].items.map(\.title) == ["全天", "提醒", "定时提醒", "上午", "傍晚"])
    }

    @Test func testMultiDayAndOvernightEventsAppearOnEachDay() {
        let today = CalendarTestSupport.date(2026, 12, 23)
        let items = [
            event(
                id: "multi",
                title: "跨天全天",
                start: CalendarTestSupport.date(2026, 12, 23),
                end: CalendarTestSupport.date(2026, 12, 25),
                allDay: true
            ),
            event(
                id: "overnight",
                title: "跨夜",
                start: CalendarTestSupport.date(2026, 12, 23, hour: 23),
                end: CalendarTestSupport.date(2026, 12, 24, hour: 1)
            ),
        ]

        let sections = CalendarAgendaBuilder.build(
            items: items,
            anchorDate: today,
            today: today,
            options: CalendarAgendaOptions(days: 3),
            calendar: calendar
        )
        #expect(sections.map(\.id) == ["2026-12-23", "2026-12-24"])
        #expect(sections[0].items.map(\.title) == ["跨天全天", "跨夜"])
        #expect(sections[1].items.map(\.title) == ["跨天全天", "跨夜"])
    }

    @Test func testAgendaStartsFromSelectedDate() {
        let today = CalendarTestSupport.date(2026, 12, 23)
        let selected = CalendarTestSupport.date(2026, 12, 25)
        let items = [
            event(
                id: "e1",
                title: "今天的事件",
                start: CalendarTestSupport.date(2026, 12, 23, hour: 10),
                end: CalendarTestSupport.date(2026, 12, 23, hour: 11)
            ),
            event(
                id: "e2",
                title: "周五的事件",
                start: CalendarTestSupport.date(2026, 12, 25, hour: 10),
                end: CalendarTestSupport.date(2026, 12, 25, hour: 11)
            ),
        ]

        let sections = CalendarAgendaBuilder.build(
            items: items,
            anchorDate: selected,
            today: today,
            options: CalendarAgendaOptions(days: 2),
            calendar: calendar
        )
        #expect(sections.map(\.id) == ["2026-12-25"])
        #expect(sections[0].items.map(\.title) == ["周五的事件"])
    }

    @Test func testZeroDaysReturnsEmptyAgenda() {
        let today = CalendarTestSupport.date(2026, 12, 23)
        let items = [
            event(
                id: "e1",
                title: "事件",
                start: CalendarTestSupport.date(2026, 12, 23, hour: 10),
                end: CalendarTestSupport.date(2026, 12, 23, hour: 11)
            ),
        ]
        let sections = CalendarAgendaBuilder.build(
            items: items,
            anchorDate: today,
            today: today,
            options: CalendarAgendaOptions(days: 0),
            calendar: calendar
        )
        #expect(sections.isEmpty)
    }

    @Test func testShowDaysWithoutEventsOption() {
        let today = CalendarTestSupport.date(2026, 12, 23)
        let items = [
            event(
                id: "e1",
                title: "事件",
                start: CalendarTestSupport.date(2026, 12, 23, hour: 10),
                end: CalendarTestSupport.date(2026, 12, 23, hour: 11)
            ),
        ]
        let hiddenEmpty = CalendarAgendaBuilder.build(
            items: items,
            anchorDate: today,
            today: today,
            options: CalendarAgendaOptions(days: 3, showDaysWithoutEvents: false),
            calendar: calendar
        )
        #expect(hiddenEmpty.map(\.id) == ["2026-12-23"])

        let shownEmpty = CalendarAgendaBuilder.build(
            items: items,
            anchorDate: today,
            today: today,
            options: CalendarAgendaOptions(days: 3, showDaysWithoutEvents: true),
            calendar: calendar
        )
        #expect(shownEmpty.map(\.id) == ["2026-12-23", "2026-12-24", "2026-12-25"])
        #expect(shownEmpty[1].items.count == 0)
    }

    @Test func testDisabledCalendarFilteringAppliesToAgendaAndDots() {
        let today = CalendarTestSupport.date(2026, 12, 23)
        let items = [
            event(
                id: "work",
                title: "工作事件",
                start: CalendarTestSupport.date(2026, 12, 23, hour: 10),
                end: CalendarTestSupport.date(2026, 12, 23, hour: 11),
                calendarEntryID: "event:work"
            ),
            event(
                id: "personal",
                title: "个人事件",
                start: CalendarTestSupport.date(2026, 12, 23, hour: 12),
                end: CalendarTestSupport.date(2026, 12, 23, hour: 13),
                calendarEntryID: "event:personal"
            ),
        ]
        let options = CalendarAgendaOptions(days: 1, disabledCalendarIDs: ["event:work"])
        let sections = CalendarAgendaBuilder.build(
            items: items,
            anchorDate: today,
            today: today,
            options: options,
            calendar: calendar
        )
        #expect(sections.first?.items.map(\.title) == ["个人事件"])

        let dots = CalendarAgendaBuilder.dotItems(
            forDay: today,
            items: items,
            disabledCalendarIDs: ["event:work"],
            includeCompletedReminders: false,
            calendar: calendar
        )
        #expect(dots.map(\.title) == ["个人事件"])
    }

    @Test func testCompletedRemindersExcludedUnlessEnabled() {
        let today = CalendarTestSupport.date(2026, 12, 23)
        let items = [
            reminder(
                id: "done",
                title: "Done",
                due: CalendarTestSupport.date(2026, 12, 23),
                allDay: true,
                completed: true
            ),
            reminder(
                id: "open",
                title: "Open",
                due: CalendarTestSupport.date(2026, 12, 23),
                allDay: true,
                completed: false
            ),
        ]

        let hidden = CalendarAgendaBuilder.build(
            items: items,
            anchorDate: today,
            today: today,
            options: CalendarAgendaOptions(days: 1, includeCompletedReminders: false),
            calendar: calendar
        )
        #expect(hidden.first?.items.map(\.title) == ["Open"])

        let shown = CalendarAgendaBuilder.build(
            items: items,
            anchorDate: today,
            today: today,
            options: CalendarAgendaOptions(days: 1, includeCompletedReminders: true),
            calendar: calendar
        )
        #expect(shown.first?.items.map(\.title) == ["Done", "Open"])

        let dots = CalendarAgendaBuilder.dotItems(
            forDay: today,
            items: items,
            disabledCalendarIDs: [],
            includeCompletedReminders: false,
            calendar: calendar
        )
        #expect(dots.map(\.title) == ["Open"])
    }

    @Test func testOverdueRemindersSectionAtTop() {
        let today = CalendarTestSupport.date(2026, 12, 23)
        let overdueDate = CalendarTestSupport.date(2026, 12, 20, hour: 9)
        let items = [
            reminder(id: "old", title: "过期提醒", due: overdueDate, allDay: false),
            reminder(id: "today-rem", title: "今日提醒", due: today, allDay: true),
        ]

        let withOverdue = CalendarAgendaBuilder.build(
            items: items,
            anchorDate: today,
            today: today,
            options: CalendarAgendaOptions(days: 1, showOverdueRemindersAtTop: true),
            calendar: calendar
        )
        #expect(withOverdue.map(\.id) == ["overdue", "2026-12-23"])
        #expect(withOverdue[0].isOverdueSection)
        #expect(withOverdue[0].date == nil)
        #expect(withOverdue[0].items.map(\.title) == ["过期提醒"])
        #expect(withOverdue[1].items.map(\.title) == ["今日提醒"])

        let withoutOverdue = CalendarAgendaBuilder.build(
            items: items,
            anchorDate: today,
            today: today,
            options: CalendarAgendaOptions(days: 1, showOverdueRemindersAtTop: false),
            calendar: calendar
        )
        #expect(withoutOverdue.map(\.id) == ["2026-12-23"])

        let pastAnchor = CalendarAgendaBuilder.build(
            items: items,
            anchorDate: overdueDate,
            today: today,
            options: CalendarAgendaOptions(days: 1, showOverdueRemindersAtTop: false),
            calendar: calendar
        )
        #expect(pastAnchor.map(\.id) == ["2026-12-20"])
        #expect(pastAnchor[0].items.map(\.title) == ["过期提醒"])
    }

    @Test func testCompletedOverdueReminderIsNotPlacedInOverdueSection() {
        let today = CalendarTestSupport.date(2026, 12, 23)
        let items = [
            reminder(
                id: "done-overdue",
                title: "已完成的过期提醒",
                due: CalendarTestSupport.date(2026, 12, 20),
                allDay: true,
                completed: true
            ),
        ]
        let sections = CalendarAgendaBuilder.build(
            items: items,
            anchorDate: today,
            today: today,
            options: CalendarAgendaOptions(days: 1, includeCompletedReminders: true, showOverdueRemindersAtTop: true),
            calendar: calendar
        )
        #expect(sections.isEmpty)
    }

    @Test func testReminderWithoutDueDateIsIgnored() {
        let today = CalendarTestSupport.date(2026, 12, 23)
        let items = [reminder(id: "nodue", title: "无日期", due: nil)]
        let sections = CalendarAgendaBuilder.build(
            items: items,
            anchorDate: today,
            today: today,
            options: CalendarAgendaOptions(days: 3, showDaysWithoutEvents: false),
            calendar: calendar
        )
        #expect(sections.isEmpty)
        #expect(CalendarAgendaBuilder.dotItems(
                forDay: today,
                items: items,
                disabledCalendarIDs: [],
                includeCompletedReminders: true,
                calendar: calendar
            ).isEmpty)
    }

    @Test func testDotItemsIncludeAdjacentMonthDates() {
        let dec31 = CalendarTestSupport.date(2026, 12, 31)
        let items = [
            event(
                id: "e1",
                title: "跨月",
                start: CalendarTestSupport.date(2026, 12, 31, hour: 20),
                end: CalendarTestSupport.date(2027, 1, 1, hour: 2)
            ),
        ]
        #expect(CalendarAgendaBuilder.dotItems(
                forDay: dec31,
                items: items,
                disabledCalendarIDs: [],
                includeCompletedReminders: false,
                calendar: calendar
            ).count == 1)
        #expect(CalendarAgendaBuilder.dotItems(
                forDay: CalendarTestSupport.date(2027, 1, 1),
                items: items,
                disabledCalendarIDs: [],
                includeCompletedReminders: false,
                calendar: calendar
            ).count == 1)
        #expect(CalendarAgendaBuilder.dotItems(
                forDay: CalendarTestSupport.date(2027, 1, 2),
                items: items,
                disabledCalendarIDs: [],
                includeCompletedReminders: false,
                calendar: calendar
            ).count == 0)
    }

    @Test func testDotItemsByDayMatchesPerDayQuery() {
        let days = [
            CalendarTestSupport.date(2026, 12, 22),
            CalendarTestSupport.date(2026, 12, 23),
            CalendarTestSupport.date(2026, 12, 24),
            CalendarTestSupport.date(2026, 12, 25),
        ]
        let items = [
            event(
                id: "allday-multi",
                title: "两天全天",
                start: CalendarTestSupport.date(2026, 12, 23),
                end: CalendarTestSupport.date(2026, 12, 25),
                allDay: true
            ),
            event(
                id: "overnight",
                title: "跨夜会议",
                start: CalendarTestSupport.date(2026, 12, 22, hour: 23),
                end: CalendarTestSupport.date(2026, 12, 23, hour: 1)
            ),
            event(
                id: "midnight-end",
                title: "正好零点结束",
                start: CalendarTestSupport.date(2026, 12, 23, hour: 20),
                end: CalendarTestSupport.date(2026, 12, 24, hour: 0)
            ),
            event(
                id: "disabled",
                title: "已关闭日历",
                start: CalendarTestSupport.date(2026, 12, 23, hour: 10),
                end: CalendarTestSupport.date(2026, 12, 23, hour: 11),
                calendarEntryID: "event:hidden"
            ),
            reminder(
                id: "rem-open",
                title: "待办",
                due: CalendarTestSupport.date(2026, 12, 24, hour: 9),
                allDay: false,
                completed: false
            ),
            reminder(
                id: "rem-done",
                title: "已完成",
                due: CalendarTestSupport.date(2026, 12, 24, hour: 10),
                allDay: false,
                completed: true
            ),
        ]

        let bucketed = CalendarAgendaBuilder.dotItemsByDay(
            for: days,
            items: items,
            disabledCalendarIDs: ["event:hidden"],
            includeCompletedReminders: false,
            calendar: calendar
        )

        for day in days {
            let expected = CalendarAgendaBuilder.dotItems(
                forDay: day,
                items: items,
                disabledCalendarIDs: ["event:hidden"],
                includeCompletedReminders: false,
                calendar: calendar
            )
            #expect((bucketed[day] ?? []) == expected)
        }
    }
}
