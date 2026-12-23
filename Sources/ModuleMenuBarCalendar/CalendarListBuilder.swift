import Foundation

public struct CalendarListEntry: Identifiable, Equatable, Hashable {
    public let id: String
    public let title: String
    public let sourceTitle: String
    public let colorHex: String
    public let isReminder: Bool
    public let allowsModification: Bool

    public init(
        id: String,
        title: String,
        sourceTitle: String,
        colorHex: String,
        isReminder: Bool,
        allowsModification: Bool
    ) {
        self.id = id
        self.title = title
        self.sourceTitle = sourceTitle
        self.colorHex = colorHex
        self.isReminder = isReminder
        self.allowsModification = allowsModification
    }
}

public struct CalendarSourceGroup: Identifiable, Equatable {
    public let id: String
    public let title: String
    public let entries: [CalendarListEntry]

    public init(id: String, title: String, entries: [CalendarListEntry]) {
        self.id = id
        self.title = title
        self.entries = entries
    }
}

public enum CalendarListBuilder {
    public static let remindersGroupID = "group:reminders"
    public static let remindersGroupTitle = "提醒事项"

    /// Groups event calendars by their EventKit source (preserving first-seen source order)
    /// and appends a dedicated "提醒事项" group for reminder lists.
    public static func groups(
        eventCalendars: [CalendarListEntry],
        reminderCalendars: [CalendarListEntry]
    ) -> [CalendarSourceGroup] {
        var sourceOrder: [String] = []
        var buckets: [String: [CalendarListEntry]] = [:]

        for entry in eventCalendars {
            let source = entry.sourceTitle.isEmpty ? "其他" : entry.sourceTitle
            if buckets[source] == nil {
                sourceOrder.append(source)
                buckets[source] = []
            }
            buckets[source, default: []].append(entry)
        }

        var groups: [CalendarSourceGroup] = sourceOrder.map { source in
            let entries = (buckets[source] ?? []).sorted {
                $0.title.localizedCompare($1.title) == .orderedAscending
            }
            return CalendarSourceGroup(
                id: "group:event:\(source)",
                title: source,
                entries: entries
            )
        }

        if !reminderCalendars.isEmpty {
            let entries = reminderCalendars.sorted {
                $0.title.localizedCompare($1.title) == .orderedAscending
            }
            groups.append(
                CalendarSourceGroup(
                    id: remindersGroupID,
                    title: remindersGroupTitle,
                    entries: entries
                )
            )
        }
        return groups
    }
}
