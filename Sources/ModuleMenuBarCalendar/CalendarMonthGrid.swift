import Foundation
import MacSaberShared

public struct CalendarDay: Equatable, Hashable {
    public let date: Date
    public let year: Int
    public let month: Int
    public let dayNumber: Int
    public let weekday: CalendarWeekday
    public let column: Int
    public let weekRow: Int
    public let weekNumber: Int
    public let isInCurrentMonth: Bool

    public init(
        date: Date,
        year: Int,
        month: Int,
        dayNumber: Int,
        weekday: CalendarWeekday,
        column: Int,
        weekRow: Int,
        weekNumber: Int,
        isInCurrentMonth: Bool
    ) {
        self.date = date
        self.year = year
        self.month = month
        self.dayNumber = dayNumber
        self.weekday = weekday
        self.column = column
        self.weekRow = weekRow
        self.weekNumber = weekNumber
        self.isInCurrentMonth = isInCurrentMonth
    }
}

/// A fixed 6 × 7 month grid (42 days) matching Itsycal's layout so the current-month
/// outline shape stays stable across months.
public struct CalendarMonthGrid: Equatable {
    public let year: Int
    public let month: Int
    public let weekStart: CalendarWeekStart
    public let weeks: [[CalendarDay]]
    public let weekdaySymbols: [String]
    public let outlinePolygon: [CalendarGridPoint]

    public init(
        year: Int,
        month: Int,
        weekStart: CalendarWeekStart,
        weeks: [[CalendarDay]],
        weekdaySymbols: [String],
        outlinePolygon: [CalendarGridPoint]
    ) {
        self.year = year
        self.month = month
        self.weekStart = weekStart
        self.weeks = weeks
        self.weekdaySymbols = weekdaySymbols
        self.outlinePolygon = outlinePolygon
    }

    public var days: [CalendarDay] {
        weeks.flatMap { $0 }
    }

    public var monthDays: [CalendarDay] {
        days.filter(\.isInCurrentMonth)
    }

    public var firstDate: Date? {
        weeks.first?.first?.date
    }

    public var lastDate: Date? {
        weeks.last?.last?.date
    }

    public func column(for weekday: CalendarWeekday) -> Int {
        (weekday.rawValue - weekStart.weekday.rawValue + 7) % 7
    }

    public func day(atColumn column: Int, row: Int) -> CalendarDay? {
        guard weeks.indices.contains(row), weeks[row].indices.contains(column) else { return nil }
        return weeks[row][column]
    }

    public func day(for date: Date, calendar: Calendar = .current) -> CalendarDay? {
        let target = calendar.startOfDay(for: date)
        return days.first { calendar.isDate($0.date, inSameDayAs: target) }
    }
}

public enum CalendarGridBuilder {
    public static let weekRowCount = 6
    public static let dayColumnCount = 7

    public static func makeGrid(
        containing date: Date,
        weekStart: CalendarWeekStart,
        calendar: Calendar = .current
    ) -> CalendarMonthGrid {
        let components = calendar.dateComponents([.year, .month], from: date)
        return makeGrid(
            year: components.year ?? 2000,
            month: components.month ?? 1,
            weekStart: weekStart,
            calendar: calendar
        )
    }

    public static func makeGrid(
        year: Int,
        month: Int,
        weekStart: CalendarWeekStart,
        calendar base: Calendar = .current
    ) -> CalendarMonthGrid {
        var calendar = base
        calendar.firstWeekday = weekStart.weekday.rawValue + 1
        let clampedMonth = min(max(month, 1), 12)

        guard let firstOfMonth = calendar.date(from: DateComponents(year: year, month: clampedMonth, day: 1)) else {
            return emptyGrid(year: year, month: clampedMonth, weekStart: weekStart)
        }

        let firstWeekdayIndex = calendar.component(.weekday, from: firstOfMonth) - 1
        let leadingOffset = (firstWeekdayIndex - weekStart.weekday.rawValue + 7) % 7
        guard let gridStart = calendar.date(byAdding: .day, value: -leadingOffset, to: firstOfMonth) else {
            return emptyGrid(year: year, month: clampedMonth, weekStart: weekStart)
        }

        var weeks: [[CalendarDay]] = []
        for row in 0..<weekRowCount {
            var week: [CalendarDay] = []
            for column in 0..<dayColumnCount {
                let offset = row * dayColumnCount + column
                guard let date = calendar.date(byAdding: .day, value: offset, to: gridStart) else { continue }
                let dayStart = calendar.startOfDay(for: date)
                let comps = calendar.dateComponents([.year, .month, .day, .weekday], from: dayStart)
                let weekdayIndex = ((comps.weekday ?? 1) - 1 + 7) % 7
                let weekday = CalendarWeekday(rawValue: weekdayIndex) ?? .sunday
                let dayNumber = comps.day ?? 1
                let dayYear = comps.year ?? year
                let dayMonth = comps.month ?? clampedMonth
                week.append(
                    CalendarDay(
                        date: dayStart,
                        year: dayYear,
                        month: dayMonth,
                        dayNumber: dayNumber,
                        weekday: weekday,
                        column: column,
                        weekRow: row,
                        weekNumber: weekNumber(for: dayStart, weekStart: weekStart, calendar: calendar),
                        isInCurrentMonth: dayYear == year && dayMonth == clampedMonth
                    )
                )
            }
            weeks.append(week)
        }

        let symbols = weekStart.orderedWeekdays.map(\.shortName)
        let grid = CalendarMonthGrid(
            year: year,
            month: clampedMonth,
            weekStart: weekStart,
            weeks: weeks,
            weekdaySymbols: symbols,
            outlinePolygon: []
        )
        let outline = CalendarMonthOutline.outlinePolygon(for: grid)
        return CalendarMonthGrid(
            year: year,
            month: clampedMonth,
            weekStart: weekStart,
            weeks: weeks,
            weekdaySymbols: symbols,
            outlinePolygon: outline
        )
    }

    /// Week number relative to the week containing January 1 of the date's year.
    public static func weekNumber(
        for date: Date,
        weekStart: CalendarWeekStart,
        calendar base: Calendar
    ) -> Int {
        var calendar = base
        calendar.firstWeekday = weekStart.weekday.rawValue + 1
        let year = calendar.component(.year, from: date)
        guard let januaryFirst = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) else {
            return 1
        }
        let januaryFirstWeekday = calendar.component(.weekday, from: januaryFirst) - 1
        let januaryOffset = (januaryFirstWeekday - weekStart.weekday.rawValue + 7) % 7
        guard let firstWeekStart = calendar.date(byAdding: .day, value: -januaryOffset, to: januaryFirst) else {
            return 1
        }
        let dayStart = calendar.startOfDay(for: date)
        let weekdayIndex = calendar.component(.weekday, from: dayStart) - 1
        let dayOffset = (weekdayIndex - weekStart.weekday.rawValue + 7) % 7
        guard let weekStartDate = calendar.date(byAdding: .day, value: -dayOffset, to: dayStart) else {
            return 1
        }
        let days = calendar.dateComponents([.day], from: firstWeekStart, to: weekStartDate).day ?? 0
        return days / 7 + 1
    }

    private static func emptyGrid(year: Int, month: Int, weekStart: CalendarWeekStart) -> CalendarMonthGrid {
        CalendarMonthGrid(
            year: year,
            month: month,
            weekStart: weekStart,
            weeks: [],
            weekdaySymbols: weekStart.orderedWeekdays.map(\.shortName),
            outlinePolygon: []
        )
    }
}
