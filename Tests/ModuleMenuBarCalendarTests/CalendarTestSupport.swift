import Foundation
import MacSaberShared

enum CalendarTestSupport {
    static let timeZone = TimeZone(identifier: "Asia/Shanghai")!

    static func calendar(weekStart: CalendarWeekStart = .sunday) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = Locale(identifier: "zh_CN")
        calendar.firstWeekday = weekStart.weekday.rawValue + 1
        return calendar
    }

    static func date(
        _ year: Int,
        _ month: Int,
        _ day: Int,
        hour: Int = 0,
        minute: Int = 0,
        calendar: Calendar = CalendarTestSupport.calendar()
    ) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }
}
