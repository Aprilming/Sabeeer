import Foundation
import MacSaberShared

public struct CalendarEventItem: Identifiable, Equatable, Hashable {
    public let id: String
    public let title: String
    public let startDate: Date
    /// Exclusive end date for all-day events; same as start for timed reminders.
    public let endDate: Date
    public let isAllDay: Bool
    public let location: String?
    public let notes: String?
    public let url: URL?
    public let calendarEntryID: String
    public let calendarTitle: String
    public let sourceTitle: String
    public let colorHex: String
    public let isReminder: Bool
    public let isCompleted: Bool
    public let hasDueDate: Bool

    public init(
        id: String,
        title: String,
        startDate: Date,
        endDate: Date,
        isAllDay: Bool,
        location: String?,
        notes: String?,
        url: URL? = nil,
        calendarEntryID: String,
        calendarTitle: String,
        sourceTitle: String,
        colorHex: String,
        isReminder: Bool,
        isCompleted: Bool,
        hasDueDate: Bool
    ) {
        self.id = id
        self.title = title
        self.startDate = startDate
        self.endDate = endDate
        self.isAllDay = isAllDay
        self.location = location
        self.notes = notes
        self.url = url
        self.calendarEntryID = calendarEntryID
        self.calendarTitle = calendarTitle
        self.sourceTitle = sourceTitle
        self.colorHex = colorHex
        self.isReminder = isReminder
        self.isCompleted = isCompleted
        self.hasDueDate = hasDueDate
    }

    public func occurs(on day: Date, calendar: Calendar) -> Bool {
        let dayStart = calendar.startOfDay(for: day)
        if isReminder {
            guard hasDueDate else { return false }
            return calendar.isDate(startDate, inSameDayAs: dayStart)
        }
        if isAllDay {
            let eventStart = calendar.startOfDay(for: startDate)
            let rawEnd = calendar.startOfDay(for: endDate)
            let eventEnd: Date
            if rawEnd > eventStart {
                eventEnd = rawEnd
            } else {
                eventEnd = calendar.date(byAdding: .day, value: 1, to: eventStart) ?? eventStart
            }
            return dayStart >= eventStart && dayStart < eventEnd
        }
        guard let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) else { return false }
        let effectiveEnd = max(endDate, startDate)
        return startDate < dayEnd && effectiveEnd > dayStart
    }

    public func withCompleted(_ completed: Bool) -> CalendarEventItem {
        CalendarEventItem(
            id: id,
            title: title,
            startDate: startDate,
            endDate: endDate,
            isAllDay: isAllDay,
            location: location,
            notes: notes,
            url: url,
            calendarEntryID: calendarEntryID,
            calendarTitle: calendarTitle,
            sourceTitle: sourceTitle,
            colorHex: colorHex,
            isReminder: isReminder,
            isCompleted: completed,
            hasDueDate: hasDueDate
        )
    }
}

public struct CalendarDaySection: Identifiable, Equatable {
    /// "overdue" for the overdue reminders section, otherwise a yyyy-MM-dd identifier.
    public let id: String
    /// Start-of-day of the section's day; nil for the overdue section.
    public let date: Date?
    public let isOverdueSection: Bool
    public let items: [CalendarEventItem]

    public init(id: String, date: Date?, isOverdueSection: Bool, items: [CalendarEventItem]) {
        self.id = id
        self.date = date
        self.isOverdueSection = isOverdueSection
        self.items = items
    }
}

public struct CalendarAgendaOptions: Equatable {
    public var days: Int
    public var includeCompletedReminders: Bool
    public var showOverdueRemindersAtTop: Bool
    public var showDaysWithoutEvents: Bool
    public var disabledCalendarIDs: Set<String>

    public init(
        days: Int = 1,
        includeCompletedReminders: Bool = false,
        showOverdueRemindersAtTop: Bool = true,
        showDaysWithoutEvents: Bool = false,
        disabledCalendarIDs: Set<String> = []
    ) {
        self.days = days
        self.includeCompletedReminders = includeCompletedReminders
        self.showOverdueRemindersAtTop = showOverdueRemindersAtTop
        self.showDaysWithoutEvents = showDaysWithoutEvents
        self.disabledCalendarIDs = disabledCalendarIDs
    }

    public init(config: CalendarConfig) {
        self.init(
            days: config.eventListDays,
            includeCompletedReminders: config.showCompletedReminders,
            showOverdueRemindersAtTop: config.showOverdueRemindersAtTop,
            showDaysWithoutEvents: config.showDaysWithoutEvents,
            disabledCalendarIDs: Set(config.disabledCalendarIDs)
        )
    }
}

public struct CalendarEventPayload: Equatable {
    public var identifier: String
    public var title: String
    public var startDate: Date
    public var endDate: Date
    public var isAllDay: Bool
    public var location: String?
    public var notes: String?
    public var url: URL?
    public var calendarIdentifier: String
    public var calendarTitle: String
    public var sourceTitle: String
    public var colorHex: String
    public var isReminder: Bool
    public var isCompleted: Bool
    public var dueDate: Date?
    public var hasDueTime: Bool

    public init(
        identifier: String,
        title: String,
        startDate: Date,
        endDate: Date,
        isAllDay: Bool,
        location: String? = nil,
        notes: String? = nil,
        url: URL? = nil,
        calendarIdentifier: String,
        calendarTitle: String,
        sourceTitle: String,
        colorHex: String,
        isReminder: Bool = false,
        isCompleted: Bool = false,
        dueDate: Date? = nil,
        hasDueTime: Bool = true
    ) {
        self.identifier = identifier
        self.title = title
        self.startDate = startDate
        self.endDate = endDate
        self.isAllDay = isAllDay
        self.location = location
        self.notes = notes
        self.url = url
        self.calendarIdentifier = calendarIdentifier
        self.calendarTitle = calendarTitle
        self.sourceTitle = sourceTitle
        self.colorHex = colorHex
        self.isReminder = isReminder
        self.isCompleted = isCompleted
        self.dueDate = dueDate
        self.hasDueTime = hasDueTime
    }
}

public enum CalendarEventMapper {
    public static let untitledFallback = "（无标题）"
    public static let defaultColorHex = "#0A84FF"

    public static func makeItem(
        from payload: CalendarEventPayload,
        calendar: Calendar = .current
    ) -> CalendarEventItem? {
        let title = normalizedTitle(payload.title)
        let colorHex = normalizedHex(payload.colorHex)
        let location = trimmedNonEmpty(payload.location)
        let notes = trimmedNonEmpty(payload.notes)
        let calendarEntryID = (payload.isReminder ? "reminder:" : "event:") + payload.calendarIdentifier

        if payload.isReminder {
            guard let due = payload.dueDate else { return nil }
            let start: Date
            let end: Date
            let isAllDay: Bool
            if payload.hasDueTime {
                start = due
                end = due
                isAllDay = false
            } else {
                start = calendar.startOfDay(for: due)
                end = calendar.date(byAdding: .day, value: 1, to: start) ?? start
                isAllDay = true
            }
            return CalendarEventItem(
                id: "reminder:" + payload.identifier,
                title: title,
                startDate: start,
                endDate: end,
                isAllDay: isAllDay,
                location: location,
                notes: notes,
                url: payload.url,
                calendarEntryID: calendarEntryID,
                calendarTitle: payload.calendarTitle,
                sourceTitle: payload.sourceTitle,
                colorHex: colorHex,
                isReminder: true,
                isCompleted: payload.isCompleted,
                hasDueDate: true
            )
        }

        var start = payload.startDate
        var end = payload.endDate
        if payload.isAllDay {
            start = calendar.startOfDay(for: start)
            let startOfEnd = calendar.startOfDay(for: end)
            let minimumEnd = calendar.date(byAdding: .day, value: 1, to: start) ?? start
            end = max(startOfEnd, minimumEnd)
        } else if end < start {
            end = start
        }

        return CalendarEventItem(
            id: "event:" + payload.identifier,
            title: title,
            startDate: start,
            endDate: end,
            isAllDay: payload.isAllDay,
            location: location,
            notes: notes,
            url: payload.url,
            calendarEntryID: calendarEntryID,
            calendarTitle: payload.calendarTitle,
            sourceTitle: payload.sourceTitle,
            colorHex: colorHex,
            isReminder: false,
            isCompleted: false,
            hasDueDate: true
        )
    }

    public static func normalizedTitle(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? untitledFallback : trimmed
    }

    public static func trimmedNonEmpty(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public static func normalizedHex(_ raw: String) -> String {
        var hex = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if hex.hasPrefix("#") {
            hex.removeFirst()
        }
        guard hex.count == 6 || hex.count == 8, hex.allSatisfy({ $0.isHexDigit }) else {
            return defaultColorHex
        }
        if hex.count == 8 {
            hex.removeLast(2)
        }
        return "#" + hex
    }

    /// Converts the inclusive all-day start/end dates picked in the UI into EventKit's
    /// day-boundary range (start at 00:00, exclusive end at 00:00 of the following day).
    public static func normalizedAllDayCreationRange(
        startDate: Date,
        endDate: Date,
        calendar: Calendar = .current
    ) -> (start: Date, end: Date) {
        let start = calendar.startOfDay(for: startDate)
        let inclusiveEndDay = calendar.startOfDay(for: endDate)
        let exclusiveEnd = calendar.date(byAdding: .day, value: 1, to: inclusiveEndDay) ?? inclusiveEndDay
        let minimumEnd = calendar.date(byAdding: .day, value: 1, to: start) ?? start
        return (start, max(exclusiveEnd, minimumEnd))
    }

    /// Parses a user-entered URL string, prepending `https://` when no scheme is supplied.
    /// Returns `nil` when the input is empty/whitespace or cannot form a valid URL.
    public static func normalizedURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let url = URL(string: candidate),
              let scheme = url.scheme,
              !scheme.isEmpty else {
            return nil
        }
        return url
    }
}

public enum CalendarEventRecurrenceOption: String, CaseIterable, Identifiable, Equatable {
    case none
    case daily
    case weekly
    case biweekly
    case monthly
    case yearly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return "无"
        case .daily: return "每天"
        case .weekly: return "每周"
        case .biweekly: return "每两周"
        case .monthly: return "每月"
        case .yearly: return "每年"
        }
    }
}

public enum CalendarEventAlertOption: String, CaseIterable, Identifiable, Equatable {
    case none
    case atTimeOfEvent
    case fiveMinutesBefore
    case tenMinutesBefore
    case fifteenMinutesBefore
    case thirtyMinutesBefore
    case oneHourBefore
    case twoHoursBefore
    case oneDayBefore
    case twoDaysBefore
    case oneWeekBefore

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return "无"
        case .atTimeOfEvent: return "日程发生时"
        case .fiveMinutesBefore: return "5 分钟前"
        case .tenMinutesBefore: return "10 分钟前"
        case .fifteenMinutesBefore: return "15 分钟前"
        case .thirtyMinutesBefore: return "30 分钟前"
        case .oneHourBefore: return "1 小时前"
        case .twoHoursBefore: return "2 小时前"
        case .oneDayBefore: return "1 天前"
        case .twoDaysBefore: return "2 天前"
        case .oneWeekBefore: return "1 周前"
        }
    }

    public var relativeOffset: TimeInterval? {
        switch self {
        case .none: return nil
        case .atTimeOfEvent: return 0
        case .fiveMinutesBefore: return -5 * 60
        case .tenMinutesBefore: return -10 * 60
        case .fifteenMinutesBefore: return -15 * 60
        case .thirtyMinutesBefore: return -30 * 60
        case .oneHourBefore: return -60 * 60
        case .twoHoursBefore: return -2 * 60 * 60
        case .oneDayBefore: return -24 * 60 * 60
        case .twoDaysBefore: return -2 * 24 * 60 * 60
        case .oneWeekBefore: return -7 * 24 * 60 * 60
        }
    }
}

public enum CalendarAgendaBuilder {
    public static let overdueSectionID = "overdue"

    public static func build(
        items: [CalendarEventItem],
        anchorDate: Date,
        today: Date,
        options: CalendarAgendaOptions,
        calendar: Calendar
    ) -> [CalendarDaySection] {
        let dayCount = max(0, min(options.days, CalendarConfig.maxEventListDays))
        guard dayCount > 0 else { return [] }

        let visibleItems = filterVisible(items, options: options, calendar: calendar)
        let todayStart = calendar.startOfDay(for: today)
        let anchorStart = calendar.startOfDay(for: anchorDate)

        var overdueItems: [CalendarEventItem] = []
        var regularItems: [CalendarEventItem] = []
        for item in visibleItems {
            let isOverdueReminder = item.isReminder
                && !item.isCompleted
                && item.hasDueDate
                && calendar.startOfDay(for: item.startDate) < todayStart
            if isOverdueReminder && options.showOverdueRemindersAtTop {
                overdueItems.append(item)
            } else {
                regularItems.append(item)
            }
        }

        var sections: [CalendarDaySection] = []
        if !overdueItems.isEmpty {
            sections.append(
                CalendarDaySection(
                    id: overdueSectionID,
                    date: nil,
                    isOverdueSection: true,
                    items: sorted(overdueItems)
                )
            )
        }

        for offset in 0..<dayCount {
            guard let day = calendar.date(byAdding: .day, value: offset, to: anchorStart) else { continue }
            let dayItems = sorted(regularItems.filter { $0.occurs(on: day, calendar: calendar) })
            if dayItems.isEmpty && !options.showDaysWithoutEvents { continue }
            sections.append(
                CalendarDaySection(
                    id: CalendarDateFormatter.dayIdentifier(for: day, calendar: calendar),
                    date: day,
                    isOverdueSection: false,
                    items: dayItems
                )
            )
        }
        return sections
    }

    public static func filterVisible(
        _ items: [CalendarEventItem],
        options: CalendarAgendaOptions,
        calendar: Calendar
    ) -> [CalendarEventItem] {
        return items.filter { item in
            if options.disabledCalendarIDs.contains(item.calendarEntryID) {
                return false
            }
            if item.isReminder {
                if !item.hasDueDate { return false }
                if item.isCompleted && !options.includeCompletedReminders { return false }
            }
            return true
        }
    }

    /// Items that should render as dots under a day cell in the month grid.
    public static func dotItems(
        forDay day: Date,
        items: [CalendarEventItem],
        disabledCalendarIDs: Set<String>,
        includeCompletedReminders: Bool,
        calendar: Calendar
    ) -> [CalendarEventItem] {
        let options = CalendarAgendaOptions(
            days: 1,
            includeCompletedReminders: includeCompletedReminders,
            showOverdueRemindersAtTop: false,
            showDaysWithoutEvents: false,
            disabledCalendarIDs: disabledCalendarIDs
        )
        let visible = filterVisible(items, options: options, calendar: calendar)
        return sorted(visible.filter { $0.occurs(on: day, calendar: calendar) })
    }

    /// Buckets dot items across all days of a month grid in a single filter + sort pass
    /// to avoid repeating O(N log N) work for each of the 42 day cells.
    public static func dotItemsByDay(
        for days: [Date],
        items: [CalendarEventItem],
        disabledCalendarIDs: Set<String>,
        includeCompletedReminders: Bool,
        calendar: Calendar
    ) -> [Date: [CalendarEventItem]] {
        guard !days.isEmpty, !items.isEmpty else { return [:] }
        let options = CalendarAgendaOptions(
            days: 1,
            includeCompletedReminders: includeCompletedReminders,
            showOverdueRemindersAtTop: false,
            showDaysWithoutEvents: false,
            disabledCalendarIDs: disabledCalendarIDs
        )
        let sortedVisible = sorted(filterVisible(items, options: options, calendar: calendar))
        guard !sortedVisible.isEmpty else { return [:] }

        let normalizedDays = days.map { calendar.startOfDay(for: $0) }
        let daySet = Set(normalizedDays)
        var buckets: [Date: [CalendarEventItem]] = [:]
        buckets.reserveCapacity(normalizedDays.count)

        for item in sortedVisible {
            if item.isReminder {
                guard item.hasDueDate else { continue }
                let dayKey = calendar.startOfDay(for: item.startDate)
                if daySet.contains(dayKey) {
                    buckets[dayKey, default: []].append(item)
                }
                continue
            }

            let startDay = calendar.startOfDay(for: item.startDate)
            let lastDay: Date
            if item.isAllDay {
                let rawEnd = calendar.startOfDay(for: item.endDate)
                if rawEnd > startDay {
                    lastDay = calendar.date(byAdding: .day, value: -1, to: rawEnd) ?? startDay
                } else {
                    lastDay = startDay
                }
            } else {
                let effectiveEnd = max(item.endDate, item.startDate)
                if effectiveEnd > startDay {
                    let endStartOfDay = calendar.startOfDay(for: effectiveEnd)
                    if effectiveEnd == endStartOfDay && endStartOfDay > startDay {
                        lastDay = calendar.date(byAdding: .day, value: -1, to: endStartOfDay) ?? startDay
                    } else {
                        lastDay = endStartOfDay
                    }
                } else {
                    lastDay = startDay
                }
            }

            if startDay == lastDay {
                if daySet.contains(startDay) {
                    buckets[startDay, default: []].append(item)
                }
            } else {
                for dayKey in normalizedDays where dayKey >= startDay && dayKey <= lastDay {
                    buckets[dayKey, default: []].append(item)
                }
            }
        }
        return buckets
    }

    public static func sorted(_ items: [CalendarEventItem]) -> [CalendarEventItem] {
        items.sorted { lhs, rhs in
            if lhs.isAllDay != rhs.isAllDay {
                return lhs.isAllDay && !rhs.isAllDay
            }
            if lhs.startDate != rhs.startDate {
                return lhs.startDate < rhs.startDate
            }
            if lhs.isReminder != rhs.isReminder {
                return !lhs.isReminder && rhs.isReminder
            }
            return lhs.title.compare(rhs.title, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedAscending
        }
    }
}
