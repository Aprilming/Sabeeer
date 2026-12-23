import Testing
import Foundation
@testable import ModuleMenuBarCalendar

struct CalendarListBuilderTests {
    private func entry(
        id: String,
        title: String,
        source: String,
        isReminder: Bool = false
    ) -> CalendarListEntry {
        CalendarListEntry(
            id: id,
            title: title,
            sourceTitle: source,
            colorHex: "#FF9500",
            isReminder: isReminder,
            allowsModification: !isReminder
        )
    }

    @Test func testGroupsPreserveSourceOrderAndSortTitles() {
        let events = [
            entry(id: "event:1", title: "Birthday", source: "Other"),
            entry(id: "event:2", title: "China Holidays", source: "Subscribed Calendars"),
            entry(id: "event:3", title: "Work", source: "iCloud"),
            entry(id: "event:4", title: "Home", source: "iCloud"),
            entry(id: "event:5", title: "Other Calendar", source: "Other"),
        ]
        let reminders = [
            entry(id: "reminder:1", title: "Reminders", source: "iCloud", isReminder: true),
            entry(id: "reminder:2", title: "Shopping", source: "iCloud", isReminder: true),
        ]

        let groups = CalendarListBuilder.groups(eventCalendars: events, reminderCalendars: reminders)
        #expect(groups.map(\.title) == ["Other", "Subscribed Calendars", "iCloud", "提醒事项"])
        #expect(groups[0].entries.map(\.title) == ["Birthday", "Other Calendar"])
        #expect(groups[1].entries.map(\.title) == ["China Holidays"])
        #expect(groups[2].entries.map(\.title) == ["Home", "Work"])
        #expect(groups[3].id == CalendarListBuilder.remindersGroupID)
        #expect(groups[3].entries.map(\.title) == ["Reminders", "Shopping"])
    }

    @Test func testEmptyRemindersProducesNoReminderGroup() {
        let events = [entry(id: "event:1", title: "工作", source: "iCloud")]
        let groups = CalendarListBuilder.groups(eventCalendars: events, reminderCalendars: [])
        #expect(groups.map(\.title) == ["iCloud"])
    }

    @Test func testEmptySourceFallsBackToOtherLabel() {
        let groups = CalendarListBuilder.groups(
            eventCalendars: [entry(id: "event:1", title: "工作", source: "")],
            reminderCalendars: []
        )
        #expect(groups.map(\.title) == ["其他"])
    }
}
