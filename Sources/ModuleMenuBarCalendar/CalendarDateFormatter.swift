import Foundation
import MacSaberShared

public enum CalendarDateFormatter {
    private static let formatterLock = NSLock()
    private static var cachedFormatters: [String: DateFormatter] = [:]

    public static func menuBarText(
        for date: Date,
        format: String,
        locale: Locale = Locale(identifier: "zh_CN"),
        timeZone: TimeZone = .current
    ) -> String {
        let trimmed = format.trimmingCharacters(in: .whitespacesAndNewlines)
        let effective = trimmed.isEmpty ? CalendarConfig.defaultDateFormat : trimmed
        let cacheKey = "\(effective)|\(locale.identifier)|\(timeZone.identifier)"
        formatterLock.lock()
        defer { formatterLock.unlock() }
        let formatter: DateFormatter
        if let existing = cachedFormatters[cacheKey] {
            formatter = existing
        } else {
            if cachedFormatters.count >= 12 {
                cachedFormatters.removeAll(keepingCapacity: true)
            }
            let f = DateFormatter()
            f.locale = locale
            f.timeZone = timeZone
            f.dateFormat = effective
            cachedFormatters[cacheKey] = f
            formatter = f
        }
        return formatter.string(from: date)
    }

    public static func monthTitle(year: Int, month: Int) -> String {
        "\(month)月 \(year)"
    }

    public static func weekdaySymbols(weekStart: CalendarWeekStart) -> [String] {
        weekStart.orderedWeekdays.map(\.shortName)
    }

    public static func weekdayLabel(for date: Date, calendar: Calendar) -> String {
        let weekdayIndex = calendar.component(.weekday, from: date) - 1
        let weekday = CalendarWeekday(rawValue: weekdayIndex) ?? .sunday
        return weekday.fullName
    }

    public static func timeString(for date: Date, calendar: Calendar) -> String {
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)
    }

    public static func eventTimeText(
        start: Date,
        end: Date,
        isAllDay: Bool,
        isReminder: Bool = false,
        calendar: Calendar
    ) -> String {
        if isAllDay { return "全天" }
        let startText = timeString(for: start, calendar: calendar)
        let endText = timeString(for: end, calendar: calendar)
        if isReminder || endText == startText {
            return startText
        }
        return "\(startText)-\(endText)"
    }

    public static func monthDayText(for date: Date, calendar: Calendar) -> String {
        let month = calendar.component(.month, from: date)
        let day = calendar.component(.day, from: date)
        return "\(month)月\(day)日"
    }

    public static func agendaDayTitle(for date: Date, today: Date, calendar: Calendar) -> String {
        let dayStart = calendar.startOfDay(for: date)
        let todayStart = calendar.startOfDay(for: today)
        let weekdayText = weekdayLabel(for: dayStart, calendar: calendar)
        let monthDay = monthDayText(for: dayStart, calendar: calendar)

        if calendar.isDate(dayStart, inSameDayAs: todayStart) {
            return "今天 · \(monthDay) \(weekdayText)"
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: todayStart),
           calendar.isDate(dayStart, inSameDayAs: tomorrow) {
            return "明天 · \(monthDay) \(weekdayText)"
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: todayStart),
           calendar.isDate(dayStart, inSameDayAs: yesterday) {
            return "昨天 · \(monthDay) \(weekdayText)"
        }
        return "\(monthDay) \(weekdayText)"
    }

    public static func dayIdentifier(for date: Date, calendar: Calendar) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d",
            comps.year ?? 0,
            comps.month ?? 0,
            comps.day ?? 0
        )
    }

    public static let formatTokenHints: [(token: String, description: String)] = [
        ("yyyy", "四位年份，如 2026"),
        ("yy", "两位年份，如 26"),
        ("M", "月份，如 12"),
        ("MM", "两位月份，如 12"),
        ("d", "日期，如 23"),
        ("dd", "两位日期，如 23"),
        ("E", "星期简称，如 周三"),
        ("EEEE", "星期全称，如 星期三"),
        ("EEE", "星期简称，如 周三"),
    ]
}
