import AppKit
import Foundation
import MacSaberShared

public enum CalendarDateMath {
    public static func startOfDay(_ date: Date, calendar: Calendar) -> Date {
        calendar.startOfDay(for: date)
    }

    public static func startOfMonth(_ date: Date, calendar: Calendar) -> Date {
        let comps = calendar.dateComponents([.year, .month], from: date)
        return calendar.date(from: comps) ?? calendar.startOfDay(for: date)
    }

    public static func monthStart(offsetBy months: Int, from monthStart: Date, calendar: Calendar) -> Date {
        let base = startOfMonth(monthStart, calendar: calendar)
        guard let shifted = calendar.date(byAdding: .month, value: months, to: base) else { return base }
        return startOfMonth(shifted, calendar: calendar)
    }

    public static func addingDays(_ days: Int, to date: Date, calendar: Calendar) -> Date {
        calendar.date(byAdding: .day, value: days, to: date) ?? date
    }

    public static func nextMinuteBoundary(after date: Date, calendar: Calendar = .current) -> Date {
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let floored = calendar.date(from: comps) ?? date
        return calendar.date(byAdding: .minute, value: 1, to: floored) ?? date.addingTimeInterval(60)
    }

    public static func nextHourBoundary(after date: Date, calendar: Calendar = .current) -> Date {
        let comps = calendar.dateComponents([.year, .month, .day, .hour], from: date)
        let floored = calendar.date(from: comps) ?? date
        return calendar.date(byAdding: .hour, value: 1, to: floored) ?? date.addingTimeInterval(3600)
    }

    /// Returns true when an enabled hourly chime should fire between `previousTick` and `now`.
    /// Only fires at a real top-of-hour tick (`minute == 0`); callers must advance
    /// `previousTick` when handling wake / clock notifications so missed hours are not replayed.
    /// The elapsed-time guard also prevents a delayed tick after sleep from replaying an hour.
    public static func shouldChime(
        previousTick: Date?,
        now: Date,
        enabled: Bool,
        calendar: Calendar = .current
    ) -> Bool {
        guard enabled, let previousTick else { return false }
        guard calendar.component(.minute, from: now) == 0 else { return false }
        let elapsed = now.timeIntervalSince(previousTick)
        guard elapsed >= 0, elapsed <= 90 else { return false }
        return !calendar.isDate(previousTick, equalTo: now, toGranularity: .hour)
    }

    /// Range that must be loaded from EventKit so both the visible 6-week grid and
    /// the multi-day agenda are fully covered.
    public static func fetchRange(
        monthStart: Date,
        selectedDate: Date,
        eventListDays: Int,
        weekStart: CalendarWeekStart,
        calendar base: Calendar = .current
    ) -> (start: Date, end: Date) {
        var calendar = base
        calendar.firstWeekday = weekStart.weekday.rawValue + 1
        let monthStartDay = startOfMonth(monthStart, calendar: calendar)
        let grid = CalendarGridBuilder.makeGrid(
            containing: monthStartDay,
            weekStart: weekStart,
            calendar: calendar
        )
        let gridStart = grid.firstDate ?? monthStartDay
        let totalGridDays = CalendarGridBuilder.weekRowCount * CalendarGridBuilder.dayColumnCount
        let gridEnd = calendar.date(byAdding: .day, value: totalGridDays, to: gridStart) ?? gridStart
        let anchor = calendar.startOfDay(for: selectedDate)
        let agendaDays = max(1, eventListDays)
        let agendaEnd = calendar.date(byAdding: .day, value: agendaDays, to: anchor) ?? anchor
        let start = min(gridStart, anchor)
        let end = max(gridEnd, agendaEnd)
        return (
            calendar.date(byAdding: .day, value: -1, to: start) ?? start,
            calendar.date(byAdding: .day, value: 1, to: end) ?? end
        )
    }
}

public enum CalendarKeyCommand: Equatable {
    case previousDay
    case nextDay
    case previousWeek
    case nextWeek
    case previousMonth
    case nextMonth
    case today
    case openCalendar
    case close
}

public enum CalendarKeyCommandResolver {
    public static let keyCodeLeft: UInt16 = 123
    public static let keyCodeRight: UInt16 = 124
    public static let keyCodeDown: UInt16 = 125
    public static let keyCodeUp: UInt16 = 126
    public static let keyCodePageUp: UInt16 = 116
    public static let keyCodePageDown: UInt16 = 121
    public static let keyCodeEscape: UInt16 = 53
    public static let keyCodeT: UInt16 = 17
    public static let keyCodeO: UInt16 = 31

    public static func resolve(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> CalendarKeyCommand? {
        let flags = modifiers.intersection(.deviceIndependentFlagsMask)
        let hasCommand = flags.contains(.command)
        let hasOption = flags.contains(.option)
        let hasControl = flags.contains(.control)

        if keyCode == keyCodeEscape {
            return .close
        }
        if hasCommand && !hasOption && !hasControl {
            switch keyCode {
            case keyCodeO:
                return .openCalendar
            case keyCodeT:
                return .today
            default:
                return nil
            }
        }
        guard !hasCommand, !hasControl else { return nil }
        switch keyCode {
        case keyCodeLeft:
            return hasOption ? .previousMonth : .previousDay
        case keyCodeRight:
            return hasOption ? .nextMonth : .nextDay
        case keyCodeUp:
            return hasOption ? .previousMonth : .previousWeek
        case keyCodeDown:
            return hasOption ? .nextMonth : .nextWeek
        case keyCodePageUp:
            return .previousMonth
        case keyCodePageDown:
            return .nextMonth
        default:
            return nil
        }
    }
}
