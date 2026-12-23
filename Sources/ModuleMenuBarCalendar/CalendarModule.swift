import AppKit
import Combine
import MacSaberCore
import MacSaberShared
import SwiftUI

@MainActor
public final class CalendarModule: ToolModule {
    public let id = "menu_bar_calendar"
    public let displayName = "菜单栏日历"
    public let subtitle = "菜单栏日期显示与月历弹窗，接入系统日历与提醒事项"
    public let symbolName = "calendar"

    public let controller: CalendarController
    private let statusBarController: CalendarStatusBarController
    private let onOpenSettings: (() -> Void)?
    private let onMenuChanged: (() -> Void)?

    private var hotkeyCancellable: AnyCancellable?
    private var configCancellable: AnyCancellable?
    private var defaultObserverTokens: [NSObjectProtocol] = []
    private var workspaceObserverTokens: [NSObjectProtocol] = []
    private var minuteTimer: Timer?
    private var previousTick: Date?
    private var lastLoadedRange: (start: Date, end: Date)?
    private var lastIncludeCompleted = false
    private let hotkeyRegistrationName = "menu_bar_calendar_toggle"
    private var isStarted = false

    public var isEnabled: Bool {
        get { ConfigStore.shared.config.menuBarCalendar.enabled }
        set { ConfigStore.shared.config.menuBarCalendar.enabled = newValue }
    }

    public init(onOpenSettings: (() -> Void)? = nil, onMenuChanged: (() -> Void)? = nil) {
        let service = CalendarEventService()
        let controller = CalendarController(service: service)
        self.controller = controller
        self.statusBarController = CalendarStatusBarController(controller: controller)
        self.onOpenSettings = onOpenSettings
        self.onMenuChanged = onMenuChanged

        statusBarController.onOpenSettings = onOpenSettings
        statusBarController.onMenuStateChanged = onMenuChanged
        controller.onVisibleRangeChanged = { [weak self] in
            self?.refreshEventsIfNeeded(force: false)
        }
    }

    public func start() {
        guard isEnabled, !isStarted else { return }
        isStarted = true

        controller.service.start()
        registerHotkey()
        observeConfig()
        observeSystemNotifications()
        statusBarController.start()

        controller.refreshNow(Date())
        controller.prepareForPresentation()
        startMinuteTimer()
    }

    public func stop() {
        guard isStarted else { return }
        isStarted = false

        minuteTimer?.invalidate()
        minuteTimer = nil
        previousTick = nil

        hotkeyCancellable?.cancel()
        hotkeyCancellable = nil
        configCancellable?.cancel()
        configCancellable = nil
        HotkeyManager.shared.unregister(name: hotkeyRegistrationName)

        for token in defaultObserverTokens {
            NotificationCenter.default.removeObserver(token)
        }
        defaultObserverTokens.removeAll()
        for token in workspaceObserverTokens {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        workspaceObserverTokens.removeAll()

        statusBarController.stop()
        controller.service.stop()
        controller.resetOnStop()
        lastLoadedRange = nil
        lastIncludeCompleted = false
    }

    public func makeSettingsView() -> AnyView {
        AnyView(CalendarSettingsView(module: self))
    }

    public func makeMenuBarItems() -> [NSMenuItem] {
        guard isEnabled else { return [] }
        let hotkeyText = ConfigStore.shared.config.menuBarCalendar.hotkey.map { " (\($0.displayString))" } ?? ""
        let item = NSMenuItem(
            title: "打开菜单栏日历\(hotkeyText)",
            action: #selector(handleOpenCalendarFromMenu),
            keyEquivalent: ""
        )
        item.target = self
        return [item]
    }

    @objc private func handleOpenCalendarFromMenu() {
        statusBarController.togglePopover()
    }

    public func togglePopover() {
        statusBarController.togglePopover()
    }

    // MARK: - Hotkey

    private func registerHotkey() {
        HotkeyManager.shared.unregister(name: hotkeyRegistrationName)
        guard isStarted, isEnabled, let hotkey = ConfigStore.shared.config.menuBarCalendar.hotkey else { return }
        HotkeyManager.shared.register(name: hotkeyRegistrationName, hotkey: hotkey) { [weak self] in
            self?.statusBarController.togglePopover()
        }
    }

    private func observeConfig() {
        hotkeyCancellable = ConfigStore.shared.$config
            .map(\.menuBarCalendar.hotkey)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                self?.registerHotkey()
                self?.onMenuChanged?()
            }

        configCancellable = ConfigStore.shared.$config
            .map(\.menuBarCalendar)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                self?.refreshEventsIfNeeded(force: false)
            }
    }

    // MARK: - Event Loading

    private func refreshEventsIfNeeded(force: Bool) {
        guard isStarted else { return }
        let config = ConfigStore.shared.config.menuBarCalendar
        let range = CalendarDateMath.fetchRange(
            monthStart: controller.displayedMonthStart,
            selectedDate: controller.selectedDate,
            eventListDays: config.eventListDays,
            weekStart: config.weekStart,
            calendar: controller.workingCalendar
        )
        let includeCompleted = config.showCompletedReminders
        if !force,
           let last = lastLoadedRange,
           last.start <= range.start,
           last.end >= range.end,
           includeCompleted == lastIncludeCompleted {
            return
        }
        lastLoadedRange = range
        lastIncludeCompleted = includeCompleted
        controller.service.reload(
            rangeStart: range.start,
            rangeEnd: range.end,
            includeCompletedReminders: includeCompleted
        )
    }

    // MARK: - Timers & System Notifications

    private func startMinuteTimer() {
        previousTick = Date()
        scheduleNextTick()
    }

    private func scheduleNextTick() {
        minuteTimer?.invalidate()
        let fireDate = CalendarDateMath.nextMinuteBoundary(after: Date())
        let timer = Timer(fire: fireDate, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleMinuteTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        minuteTimer = timer
    }

    private func handleMinuteTick() {
        guard isStarted else { return }
        let current = Date()
        let chimeEnabled = ConfigStore.shared.config.menuBarCalendar.hourlyChimeEnabled
        if CalendarDateMath.shouldChime(previousTick: previousTick, now: current, enabled: chimeEnabled) {
            NSSound(named: NSSound.Name("Glass"))?.play()
        }
        previousTick = current
        controller.refreshNow(current)
        scheduleNextTick()
    }

    private func observeSystemNotifications() {
        let defaultCenter = NotificationCenter.default
        let names: [Notification.Name] = [
            .NSCalendarDayChanged,
            .NSSystemTimeZoneDidChange,
            .NSSystemClockDidChange,
        ]
        for name in names {
            let token = defaultCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleEnvironmentChanged()
                }
            }
            defaultObserverTokens.append(token)
        }

        let wakeToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleEnvironmentChanged()
            }
        }
        workspaceObserverTokens.append(wakeToken)
    }

    private func handleEnvironmentChanged() {
        guard isStarted else { return }
        let current = Date()
        // Suppress chime catch-up after wake / clock changes by marking this moment as the
        // last tick; the next scheduled tick will only chime on a genuine hour boundary.
        previousTick = current
        controller.refreshNow(current)
        refreshEventsIfNeeded(force: true)
        scheduleNextTick()
    }
}
