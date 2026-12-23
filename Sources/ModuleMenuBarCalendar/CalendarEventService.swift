import AppKit
import Combine
@preconcurrency import EventKit
import Foundation
import MacSaberShared

public enum CalendarAccessState: String, Equatable {
    case notDetermined
    case denied
    case restricted
    case writeOnly
    case authorized

    public var isAuthorized: Bool {
        self == .authorized
    }

    public var displayName: String {
        switch self {
        case .notDetermined: return "尚未授权"
        case .denied: return "已拒绝"
        case .restricted: return "受系统限制"
        case .writeOnly: return "仅写入权限"
        case .authorized: return "已授权"
        }
    }
}

public enum CalendarEventCreationError: LocalizedError, Equatable {
    case notAuthorized
    case missingTitle
    case missingCalendar
    case invalidURL
    case saveFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notAuthorized: return "尚未获得日历访问权限"
        case .missingTitle: return "请填写事件标题"
        case .missingCalendar: return "请选择要添加到的日历"
        case .invalidURL: return "URL 格式无效，请检查后重试"
        case .saveFailed(let message): return "保存事件失败：\(message)"
        }
    }
}

/// Owns the EventKit store, authorization state and mapped events/reminders.
/// All observers and in-flight fetches are torn down in `stop()`.
@MainActor
public final class CalendarEventService: ObservableObject {
    @Published public private(set) var eventsAccess: CalendarAccessState = .notDetermined
    @Published public private(set) var remindersAccess: CalendarAccessState = .notDetermined
    @Published public private(set) var calendarGroups: [CalendarSourceGroup] = []
    @Published public private(set) var allCalendarEntries: [CalendarListEntry] = []
    @Published public private(set) var writableEventCalendars: [CalendarListEntry] = []
    @Published public private(set) var defaultEventCalendarID: String?
    @Published public private(set) var items: [CalendarEventItem] = []
    @Published public private(set) var isLoading = false
    @Published public private(set) var lastErrorMessage: String?

    private let eventStore = EKEventStore()
    private var observerTokens: [NSObjectProtocol] = []
    private var reloadTask: Task<Void, Never>?
    private var storeChangeDebounceTask: Task<Void, Never>?
    private var activeReminderFetchCancel: (() -> Void)?
    private var reloadGeneration = 0
    private var reminderCache: [String: EKReminder] = [:]
    private var calendarMetadata: [String: CalendarMetadata] = [:]
    private var lastRange: (start: Date, end: Date)?
    private var lastIncludeCompletedReminders = false
    private var isStarted = false

    private struct CalendarMetadata {
        let calendarIdentifier: String
        let title: String
        let sourceTitle: String
        let colorHex: String
    }

    public init() {}

    public var hasAnyAccess: Bool {
        eventsAccess.isAuthorized || remindersAccess.isAuthorized
    }

    public var needsAuthorizationRequest: Bool {
        eventsAccess == .notDetermined || remindersAccess == .notDetermined
    }

    // MARK: - Lifecycle

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        let token = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged,
            object: eventStore,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleStoreChanged()
            }
        }
        observerTokens.append(token)

        refreshAuthorizationStatus()
        refreshCalendars()
    }

    public func stop() {
        guard isStarted else { return }
        isStarted = false
        for token in observerTokens {
            NotificationCenter.default.removeObserver(token)
        }
        observerTokens.removeAll()
        reloadTask?.cancel()
        reloadTask = nil
        cancelActiveReminderFetch()
        storeChangeDebounceTask?.cancel()
        storeChangeDebounceTask = nil
        reloadGeneration += 1
        isLoading = false
        items = []
        calendarGroups = []
        allCalendarEntries = []
        writableEventCalendars = []
        defaultEventCalendarID = nil
        calendarMetadata = [:]
        reminderCache = [:]
        lastRange = nil
        lastIncludeCompletedReminders = false
        lastErrorMessage = nil
    }

    // MARK: - Authorization

    public func refreshAuthorizationStatus() {
        eventsAccess = Self.mapAuthorization(EKEventStore.authorizationStatus(for: .event))
        remindersAccess = Self.mapAuthorization(EKEventStore.authorizationStatus(for: .reminder))
    }

    public func requestAccess() async {
        _ = await requestEventsAccess()
        _ = await requestRemindersAccess()
        refreshAuthorizationStatus()
        guard isStarted else { return }
        refreshCalendars()
        if let lastRange {
            reload(
                rangeStart: lastRange.start,
                rangeEnd: lastRange.end,
                includeCompletedReminders: lastIncludeCompletedReminders
            )
        }
    }

    private func requestEventsAccess() async -> Bool {
        await withCheckedContinuation { continuation in
            if #available(macOS 14.0, *) {
                eventStore.requestFullAccessToEvents { granted, _ in
                    continuation.resume(returning: granted)
                }
            } else {
                eventStore.requestAccess(to: .event) { granted, _ in
                    continuation.resume(returning: granted)
                }
            }
        }
    }

    private func requestRemindersAccess() async -> Bool {
        await withCheckedContinuation { continuation in
            if #available(macOS 14.0, *) {
                eventStore.requestFullAccessToReminders { granted, _ in
                    continuation.resume(returning: granted)
                }
            } else {
                eventStore.requestAccess(to: .reminder) { granted, _ in
                    continuation.resume(returning: granted)
                }
            }
        }
    }

    private static func mapAuthorization(_ status: EKAuthorizationStatus) -> CalendarAccessState {
        switch status {
        case .notDetermined:
            return .notDetermined
        case .restricted:
            return .restricted
        case .denied:
            return .denied
        default:
            break
        }
        if #available(macOS 14.0, *) {
            switch status {
            case .fullAccess, .authorized:
                return .authorized
            case .writeOnly:
                return .writeOnly
            default:
                break
            }
        } else {
            switch status {
            case .authorized:
                return .authorized
            default:
                return .denied
            }
        }
        return .denied
    }

    public func openSystemSettings(reminders: Bool) {
        let pane = reminders ? "Privacy_Reminders" : "Privacy_Calendars"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Calendars

    public func refreshCalendars() {
        guard isStarted else { return }
        eventStore.refreshSourcesIfNecessary()

        let eventCalendars = eventsAccess.isAuthorized ? eventStore.calendars(for: .event) : []
        let reminderCalendars = remindersAccess.isAuthorized ? eventStore.calendars(for: .reminder) : []

        var metadata: [String: CalendarMetadata] = [:]
        let eventEntries = eventCalendars.map { calendar -> CalendarListEntry in
            let meta = Self.metadata(for: calendar)
            metadata[meta.calendarIdentifier] = meta
            return CalendarListEntry(
                id: "event:" + calendar.calendarIdentifier,
                title: meta.title,
                sourceTitle: meta.sourceTitle,
                colorHex: meta.colorHex,
                isReminder: false,
                allowsModification: calendar.allowsContentModifications
            )
        }
        let reminderEntries = reminderCalendars.map { calendar -> CalendarListEntry in
            let meta = Self.metadata(for: calendar)
            metadata[meta.calendarIdentifier] = meta
            return CalendarListEntry(
                id: "reminder:" + calendar.calendarIdentifier,
                title: meta.title,
                sourceTitle: meta.sourceTitle,
                colorHex: meta.colorHex,
                isReminder: true,
                allowsModification: calendar.allowsContentModifications
            )
        }

        calendarMetadata = metadata
        allCalendarEntries = eventEntries + reminderEntries
        writableEventCalendars = eventEntries.filter(\.allowsModification)
        calendarGroups = CalendarListBuilder.groups(
            eventCalendars: eventEntries,
            reminderCalendars: reminderEntries
        )
        if eventsAccess.isAuthorized, let defaultCalendar = eventStore.defaultCalendarForNewEvents {
            defaultEventCalendarID = "event:" + defaultCalendar.calendarIdentifier
        } else {
            defaultEventCalendarID = writableEventCalendars.first?.id
        }
    }

    /// Re-checks authorization, reloads calendar metadata and refetches the last requested
    /// event range. Used after returning from System Settings or tapping "刷新".
    public func refreshAll() {
        refreshAuthorizationStatus()
        guard isStarted else { return }
        refreshCalendars()
        if let lastRange {
            reload(
                rangeStart: lastRange.start,
                rangeEnd: lastRange.end,
                includeCompletedReminders: lastIncludeCompletedReminders
            )
        }
    }

    public func clearLastErrorMessage() {
        lastErrorMessage = nil
    }

    nonisolated private static func metadata(for calendar: EKCalendar) -> CalendarMetadata {
        CalendarMetadata(
            calendarIdentifier: calendar.calendarIdentifier,
            title: calendar.title.isEmpty ? "未命名日历" : calendar.title,
            sourceTitle: calendar.source?.title ?? "",
            colorHex: hexString(from: calendar.color)
        )
    }

    nonisolated private static func hexString(from color: NSColor?) -> String {
        guard let color, let rgb = color.usingColorSpace(.sRGB) else {
            return CalendarEventMapper.defaultColorHex
        }
        let r = Int(round(rgb.redComponent * 255))
        let g = Int(round(rgb.greenComponent * 255))
        let b = Int(round(rgb.blueComponent * 255))
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    // MARK: - Loading

    private func handleStoreChanged() {
        guard isStarted else { return }
        storeChangeDebounceTask?.cancel()
        storeChangeDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self, self.isStarted else { return }
            self.refreshAuthorizationStatus()
            self.refreshCalendars()
            if let lastRange = self.lastRange {
                self.reload(
                    rangeStart: lastRange.start,
                    rangeEnd: lastRange.end,
                    includeCompletedReminders: self.lastIncludeCompletedReminders
                )
            }
        }
    }

    private final class LockedGeneration: @unchecked Sendable {
        private let lock = NSLock()
        private var value: UInt64 = 0
        func next() -> UInt64 {
            lock.lock()
            value &+= 1
            let current = value
            lock.unlock()
            return current
        }
        func current() -> UInt64 {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    private let eventFetchQueue = DispatchQueue(label: "com.ming.sabeeer.calendar.eventfetch", qos: .userInitiated)
    private let latestFetchGeneration = LockedGeneration()

    public func refreshAuthorizationAndReloadIfChanged() {
        let prevEvents = eventsAccess
        let prevReminders = remindersAccess
        refreshAuthorizationStatus()
        if eventsAccess != prevEvents || remindersAccess != prevReminders {
            refreshCalendars()
            if let lastRange {
                reload(
                    rangeStart: lastRange.start,
                    rangeEnd: lastRange.end,
                    includeCompletedReminders: lastIncludeCompletedReminders
                )
            }
        }
    }

    public func reload(rangeStart: Date, rangeEnd: Date, includeCompletedReminders: Bool) {
        guard isStarted else { return }
        lastRange = (rangeStart, rangeEnd)
        lastIncludeCompletedReminders = includeCompletedReminders
        reloadGeneration += 1
        let generation = reloadGeneration
        let fetchGen = latestFetchGeneration.next()
        reloadTask?.cancel()
        reloadTask = nil
        cancelActiveReminderFetch()
        lastErrorMessage = nil
        let previousEventsAccess = eventsAccess
        let previousRemindersAccess = remindersAccess
        refreshAuthorizationStatus()
        if allCalendarEntries.isEmpty
            || eventsAccess != previousEventsAccess
            || remindersAccess != previousRemindersAccess {
            refreshCalendars()
        }

        let eventsAuthorized = eventsAccess.isAuthorized
        let remindersAuthorized = remindersAccess.isAuthorized
        let metadataSnapshot = calendarMetadata
        let storeRef = eventStore

        if !eventsAuthorized && !remindersAuthorized {
            reminderCache = [:]
            items = []
            isLoading = false
            return
        }

        isLoading = true
        reloadTask = Task { @MainActor [weak self] in
            guard let self else { return }

            // Fetch EventKit calendar events off the MainActor to keep UI responsive
            let eventItems: [CalendarEventItem]
            if eventsAuthorized {
                let genBox = self.latestFetchGeneration
                eventItems = await withCheckedContinuation { continuation in
                    self.eventFetchQueue.async {
                        // Skip stale queued EventKit queries immediately during rapid month navigation
                        guard genBox.current() == fetchGen else {
                            continuation.resume(returning: [])
                            return
                        }
                        let predicate = storeRef.predicateForEvents(
                            withStart: rangeStart,
                            end: rangeEnd,
                            calendars: nil
                        )
                        let events = storeRef.events(matching: predicate)
                        guard genBox.current() == fetchGen else {
                            continuation.resume(returning: [])
                            return
                        }
                        let mapped = events.compactMap { event -> CalendarEventItem? in
                            guard let payload = Self.makePayload(event: event, metadata: metadataSnapshot) else { return nil }
                            return CalendarEventMapper.makeItem(from: payload)
                        }
                        continuation.resume(returning: mapped)
                    }
                }
            } else {
                eventItems = []
            }
            guard !Task.isCancelled, self.reloadGeneration == generation else { return }

            guard remindersAuthorized else {
                self.reminderCache = [:]
                self.items = eventItems
                self.isLoading = false
                return
            }

            let incompletePredicate = self.eventStore.predicateForIncompleteReminders(
                withDueDateStarting: nil,
                ending: nil,
                calendars: nil
            )
            let incomplete = await self.fetchReminders(predicate: incompletePredicate)
            guard !Task.isCancelled, self.reloadGeneration == generation else { return }

            var completed: [EKReminder] = []
            if includeCompletedReminders {
                let completedPredicate = self.eventStore.predicateForCompletedReminders(
                    withCompletionDateStarting: rangeStart,
                    ending: rangeEnd,
                    calendars: nil
                )
                completed = await self.fetchReminders(predicate: completedPredicate)
            }
            guard !Task.isCancelled, self.reloadGeneration == generation else { return }

            let latestMetadata = self.calendarMetadata
            var seenReminderIDs = Set<String>()
            var reminderItems: [CalendarEventItem] = []
            var cache: [String: EKReminder] = [:]
            for reminder in incomplete + completed {
                guard let payload = Self.makePayload(reminder: reminder, metadata: latestMetadata),
                      let item = CalendarEventMapper.makeItem(from: payload) else { continue }
                guard seenReminderIDs.insert(item.id).inserted else { continue }
                reminderItems.append(item)
                cache[item.id] = reminder
            }

            self.reminderCache = cache
            self.items = Self.merge(eventItems: eventItems, reminderItems: reminderItems)
            self.isLoading = false
        }
    }

    private func cancelActiveReminderFetch() {
        let cancel = activeReminderFetchCancel
        activeReminderFetchCancel = nil
        cancel?()
    }

    private func fetchReminders(predicate: NSPredicate) async -> [EKReminder] {
        cancelActiveReminderFetch()
        return await withCheckedContinuation { continuation in
            let lock = NSLock()
            var resumed = false
            var fetchToken: Any?

            func resumeOnce(_ value: [EKReminder]) {
                lock.lock()
                let shouldResume = !resumed
                resumed = true
                lock.unlock()
                if shouldResume {
                    continuation.resume(returning: value)
                }
            }

            let token = eventStore.fetchReminders(matching: predicate) { [weak self] reminders in
                Task { @MainActor [weak self] in
                    self?.activeReminderFetchCancel = nil
                }
                resumeOnce(reminders ?? [])
            }
            fetchToken = token

            activeReminderFetchCancel = { [weak self] in
                if let fetchToken {
                    self?.eventStore.cancelFetchRequest(fetchToken)
                }
                resumeOnce([])
            }
        }
    }

    private static func merge(
        eventItems: [CalendarEventItem],
        reminderItems: [CalendarEventItem]
    ) -> [CalendarEventItem] {
        var seen = Set<String>()
        var merged: [CalendarEventItem] = []
        for item in eventItems + reminderItems where !seen.contains(item.id) {
            seen.insert(item.id)
            merged.append(item)
        }
        return merged
    }

    nonisolated private static func makePayload(
        event: EKEvent,
        metadata: [String: CalendarMetadata]
    ) -> CalendarEventPayload? {
        guard let calendar = event.calendar else { return nil }
        let meta = metadata[calendar.calendarIdentifier] ?? Self.metadata(for: calendar)
        let start = event.startDate ?? Date()
        let end = event.endDate ?? start
        return CalendarEventPayload(
            identifier: event.eventIdentifier ?? UUID().uuidString,
            title: event.title ?? "",
            startDate: start,
            endDate: end,
            isAllDay: event.isAllDay,
            location: event.location,
            notes: event.notes,
            url: event.url,
            calendarIdentifier: meta.calendarIdentifier,
            calendarTitle: meta.title,
            sourceTitle: meta.sourceTitle,
            colorHex: meta.colorHex,
            isReminder: false,
            isCompleted: false
        )
    }

    private static func makePayload(
        reminder: EKReminder,
        metadata: [String: CalendarMetadata]
    ) -> CalendarEventPayload? {
        guard let calendar = reminder.calendar else { return nil }
        let meta = metadata[calendar.calendarIdentifier] ?? Self.metadata(for: calendar)
        let due = dueDate(for: reminder)
        let dueDate = due.date ?? Date()
        return CalendarEventPayload(
            identifier: reminder.calendarItemIdentifier,
            title: reminder.title ?? "",
            startDate: dueDate,
            endDate: dueDate,
            isAllDay: !due.hasTime,
            location: reminder.location,
            notes: reminder.notes,
            calendarIdentifier: meta.calendarIdentifier,
            calendarTitle: meta.title,
            sourceTitle: meta.sourceTitle,
            colorHex: meta.colorHex,
            isReminder: true,
            isCompleted: reminder.isCompleted,
            dueDate: due.date,
            hasDueTime: due.hasTime
        )
    }

    private static func dueDate(for reminder: EKReminder) -> (date: Date?, hasTime: Bool) {
        guard let components = reminder.dueDateComponents else { return (nil, false) }
        let hasTime = components.hour != nil || components.minute != nil || components.second != nil
        var calendar = components.calendar ?? Calendar.current
        if let timeZone = components.timeZone {
            calendar.timeZone = timeZone
        }
        let date = calendar.date(from: components)
        return (date, hasTime)
    }

    // MARK: - Mutations

    @discardableResult
    public func createEvent(
        title: String,
        isAllDay: Bool,
        startDate: Date,
        endDate: Date,
        location: String,
        notes: String,
        calendarEntryID: String,
        recurrence: CalendarEventRecurrenceOption = .none,
        alert: CalendarEventAlertOption = .none,
        urlString: String = ""
    ) -> Result<Void, CalendarEventCreationError> {
        guard eventsAccess.isAuthorized else {
            return .failure(.notAuthorized)
        }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            return .failure(.missingTitle)
        }
        let rawCalendarID = calendarEntryID.hasPrefix("event:")
            ? String(calendarEntryID.dropFirst("event:".count))
            : calendarEntryID
        guard let calendar = eventStore.calendars(for: .event).first(where: {
            $0.calendarIdentifier == rawCalendarID
        }) else {
            return .failure(.missingCalendar)
        }

        let trimmedURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        var parsedURL: URL?
        if !trimmedURL.isEmpty {
            guard let url = CalendarEventMapper.normalizedURL(trimmedURL) else {
                return .failure(.invalidURL)
            }
            parsedURL = url
        }

        let event = EKEvent(eventStore: eventStore)
        event.title = trimmedTitle
        event.isAllDay = isAllDay
        let calendarSystem = Calendar.current
        if isAllDay {
            // The UI treats the chosen end date as the inclusive last day while EventKit
            // expects an exclusive end date, so add one day for single/multi-day events.
            let range = CalendarEventMapper.normalizedAllDayCreationRange(
                startDate: startDate,
                endDate: endDate,
                calendar: calendarSystem
            )
            event.startDate = range.start
            event.endDate = range.end
        } else {
            event.startDate = startDate
            event.endDate = max(endDate, startDate)
        }
        let trimmedLocation = location.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        event.location = trimmedLocation.isEmpty ? nil : trimmedLocation
        event.notes = trimmedNotes.isEmpty ? nil : trimmedNotes
        event.url = parsedURL
        event.calendar = calendar

        if let rule = Self.makeRecurrenceRule(for: recurrence) {
            event.addRecurrenceRule(rule)
        }
        if let offset = alert.relativeOffset {
            event.addAlarm(EKAlarm(relativeOffset: offset))
        }

        do {
            try eventStore.save(event, span: .thisEvent, commit: true)
            if let lastRange {
                reload(
                    rangeStart: lastRange.start,
                    rangeEnd: lastRange.end,
                    includeCompletedReminders: lastIncludeCompletedReminders
                )
            }
            return .success(())
        } catch {
            return .failure(.saveFailed(error.localizedDescription))
        }
    }

    private static func makeRecurrenceRule(for option: CalendarEventRecurrenceOption) -> EKRecurrenceRule? {
        switch option {
        case .none:
            return nil
        case .daily:
            return EKRecurrenceRule(recurrenceWith: .daily, interval: 1, end: nil)
        case .weekly:
            return EKRecurrenceRule(recurrenceWith: .weekly, interval: 1, end: nil)
        case .biweekly:
            return EKRecurrenceRule(recurrenceWith: .weekly, interval: 2, end: nil)
        case .monthly:
            return EKRecurrenceRule(recurrenceWith: .monthly, interval: 1, end: nil)
        case .yearly:
            return EKRecurrenceRule(recurrenceWith: .yearly, interval: 1, end: nil)
        }
    }

    @discardableResult
    public func setReminderCompleted(itemID: String, completed: Bool) async -> Bool {
        guard remindersAccess.isAuthorized else {
            lastErrorMessage = "尚未获得提醒事项访问权限，无法更新完成状态"
            return false
        }
        guard let reminder = reminderCache[itemID] else {
            lastErrorMessage = "未找到对应的提醒事项，请点击刷新后重试"
            return false
        }
        lastErrorMessage = nil
        reminder.isCompleted = completed
        reminder.completionDate = completed ? Date() : nil
        do {
            try eventStore.save(reminder, commit: true)
            if let lastRange {
                reload(
                    rangeStart: lastRange.start,
                    rangeEnd: lastRange.end,
                    includeCompletedReminders: lastIncludeCompletedReminders
                )
            }
            return true
        } catch {
            lastErrorMessage = "更新提醒事项失败：\(error.localizedDescription)"
            return false
        }
    }

    public func openCalendarApp() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
            return
        }
        let fallback = URL(fileURLWithPath: "/System/Applications/Calendar.app")
        if FileManager.default.fileExists(atPath: fallback.path) {
            NSWorkspace.shared.openApplication(at: fallback, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
        }
    }
}
