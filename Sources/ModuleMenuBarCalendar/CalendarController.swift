import AppKit
import Combine
import Foundation
import MacSaberCore
import MacSaberShared
import SwiftUI

@MainActor
public final class CalendarController: ObservableObject {
    public let service: CalendarEventService

    @Published public var now: Date
    @Published public var displayedMonthStart: Date
    @Published public var selectedDate: Date
    @Published public var isPinned: Bool = false
    @Published public var isEventListCollapsed: Bool = false
    @Published public var selectedEvent: CalendarEventItem?
    @Published public var isPresentingEventEditor: Bool = false

    public var onVisibleRangeChanged: (() -> Void)?

    private struct GridCacheKey: Equatable {
        let monthStart: Date
        let weekStart: CalendarWeekStart
        let timeZoneID: String
    }

    private var cachedGridKey: GridCacheKey?
    private var cachedGrid: CalendarMonthGrid?

    public init(service: CalendarEventService, now: Date = Date()) {
        self.service = service
        self.now = now
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        self.selectedDate = today
        self.displayedMonthStart = CalendarDateMath.startOfMonth(today, calendar: calendar)
    }

    public var config: CalendarConfig {
        ConfigStore.shared.config.menuBarCalendar
    }

    public var workingCalendar: Calendar {
        var calendar = Calendar.current
        calendar.firstWeekday = config.weekStart.weekday.rawValue + 1
        return calendar
    }

    // MARK: - Derived data

    public func makeGrid() -> CalendarMonthGrid {
        let calendar = workingCalendar
        let key = GridCacheKey(
            monthStart: displayedMonthStart,
            weekStart: config.weekStart,
            timeZoneID: calendar.timeZone.identifier
        )
        if let cachedGrid, cachedGridKey == key {
            return cachedGrid
        }
        let grid = CalendarGridBuilder.makeGrid(
            containing: displayedMonthStart,
            weekStart: config.weekStart,
            calendar: calendar
        )
        cachedGridKey = key
        cachedGrid = grid
        return grid
    }

    public func dotItemsByDay(for grid: CalendarMonthGrid) -> [Date: [CalendarEventItem]] {
        CalendarAgendaBuilder.dotItemsByDay(
            for: grid.days.map(\.date),
            items: service.items,
            disabledCalendarIDs: Set(config.disabledCalendarIDs),
            includeCompletedReminders: config.showCompletedReminders,
            calendar: workingCalendar
        )
    }

    public func agendaSections() -> [CalendarDaySection] {
        CalendarAgendaBuilder.build(
            items: service.items,
            anchorDate: selectedDate,
            today: now,
            options: CalendarAgendaOptions(config: config),
            calendar: workingCalendar
        )
    }

    public func dotItems(forDay day: Date) -> [CalendarEventItem] {
        CalendarAgendaBuilder.dotItems(
            forDay: day,
            items: service.items,
            disabledCalendarIDs: Set(config.disabledCalendarIDs),
            includeCompletedReminders: config.showCompletedReminders,
            calendar: workingCalendar
        )
    }

    // MARK: - Lifecycle helpers

    public func refreshNow(_ date: Date = Date()) {
        now = date
    }

    public func prepareForPresentation() {
        let current = Date()
        now = current
        let calendar = workingCalendar
        let today = calendar.startOfDay(for: current)
        selectedDate = today
        displayedMonthStart = CalendarDateMath.startOfMonth(today, calendar: calendar)
        selectedEvent = nil
        isPresentingEventEditor = false
        onVisibleRangeChanged?()
    }

    public func resetOnStop() {
        selectedEvent = nil
        isPresentingEventEditor = false
        isPinned = false
        isEventListCollapsed = false
    }

    public func handlePopoverClosed() {
        selectedEvent = nil
        isPresentingEventEditor = false
    }

    // MARK: - Navigation

    public func goToToday() {
        let calendar = workingCalendar
        let current = Date()
        now = current
        let today = calendar.startOfDay(for: current)
        selectedDate = today
        displayedMonthStart = CalendarDateMath.startOfMonth(today, calendar: calendar)
        onVisibleRangeChanged?()
    }

    public func goToMonth(offsetBy months: Int) {
        let calendar = workingCalendar
        let newMonth = CalendarDateMath.monthStart(
            offsetBy: months,
            from: displayedMonthStart,
            calendar: calendar
        )
        displayedMonthStart = newMonth
        let today = calendar.startOfDay(for: now)
        if calendar.isDate(newMonth, equalTo: today, toGranularity: .month) {
            selectedDate = today
        } else {
            selectedDate = newMonth
        }
        onVisibleRangeChanged?()
    }

    public func select(_ day: CalendarDay) {
        let calendar = workingCalendar
        selectedDate = calendar.startOfDay(for: day.date)
        if !day.isInCurrentMonth {
            displayedMonthStart = CalendarDateMath.startOfMonth(day.date, calendar: calendar)
        }
        onVisibleRangeChanged?()
    }

    public func select(date: Date) {
        let calendar = workingCalendar
        let dayStart = calendar.startOfDay(for: date)
        selectedDate = dayStart
        let monthStart = CalendarDateMath.startOfMonth(dayStart, calendar: calendar)
        if !calendar.isDate(monthStart, inSameDayAs: displayedMonthStart) {
            displayedMonthStart = monthStart
        }
        onVisibleRangeChanged?()
    }

    public func moveSelection(byDays days: Int) {
        let calendar = workingCalendar
        guard let moved = calendar.date(byAdding: .day, value: days, to: selectedDate) else { return }
        let dayStart = calendar.startOfDay(for: moved)
        selectedDate = dayStart
        let monthStart = CalendarDateMath.startOfMonth(dayStart, calendar: calendar)
        if !calendar.isDate(monthStart, inSameDayAs: displayedMonthStart) {
            displayedMonthStart = monthStart
        }
        onVisibleRangeChanged?()
    }

    public func showEventDetail(_ item: CalendarEventItem) {
        selectedEvent = item
    }

    public func closeEventDetail() {
        selectedEvent = nil
    }

    public func updateSelectedEventCompletion(itemID: String, completed: Bool) {
        guard let selected = selectedEvent, selected.id == itemID else { return }
        selectedEvent = selected.withCompleted(completed)
    }

    public func presentNewEventEditor() {
        selectedEvent = nil
        isPresentingEventEditor = true
    }

    public func presentNewEventEditor(for day: CalendarDay) {
        select(day)
        selectedEvent = nil
        isPresentingEventEditor = true
    }
}

extension CalendarThemeMode {
    public var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

extension CalendarFontSize {
    public var menuBarFontSize: CGFloat {
        switch self {
        case .small: return 11
        case .medium: return 12
        case .large: return 13.5
        }
    }

    public var dayNumberFontSize: CGFloat {
        switch self {
        case .small: return 11.5
        case .medium: return 12.5
        case .large: return 14
        }
    }

    public var headerFontSize: CGFloat {
        switch self {
        case .small: return 14
        case .medium: return 15.5
        case .large: return 17
        }
    }

    public var cellHeight: CGFloat {
        switch self {
        case .small: return 28
        case .medium: return 31
        case .large: return 35
        }
    }

    public var agendaFontSize: CGFloat {
        switch self {
        case .small: return 10.5
        case .medium: return 11.5
        case .large: return 12.5
        }
    }
}
