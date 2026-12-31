import AppKit
import Combine
import MacSaberCore
import MacSaberShared
import SwiftUI

@MainActor
public final class CalendarStatusBarController: NSObject, NSPopoverDelegate {
    private let controller: CalendarController
    public var onOpenSettings: (() -> Void)?
    public var onMenuStateChanged: (() -> Void)?

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var keyMonitor: Any?
    private let outsideClickMonitor = PopoverOutsideClickMonitor()
    private var cancellables: Set<AnyCancellable> = []
    private var isStarted = false

    private static let autosaveName = "com.ming.sabeeer.calendar.statusitem"
    private static let defaultPreferredPosition: Double = 155.0

    public init(controller: CalendarController) {
        self.controller = controller
        super.init()
    }

    public var isPopoverShown: Bool {
        popover?.isShown == true
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        createStatusItem()

        ConfigStore.shared.$config
            .map(\.menuBarCalendar)
            .removeDuplicates()
            .sink { [weak self] newConfig in
                self?.refreshStatusItem()
                self?.applyTheme(newConfig.theme)
            }
            .store(in: &cancellables)

        controller.$now
            .sink { [weak self] _ in
                self?.refreshStatusItem()
            }
            .store(in: &cancellables)

        Publishers.CombineLatest(controller.$isPinned, controller.$isPresentingEventEditor)
            .map { $0 || $1 }
            .removeDuplicates()
            .sink { [weak self] keepOpen in
                self?.popover?.behavior = keepOpen ? .applicationDefined : .transient
            }
            .store(in: &cancellables)

        refreshStatusItem()
    }

    public func stop() {
        guard isStarted else { return }
        isStarted = false
        cancellables.removeAll()
        // Fully dismiss the popover (including pinned `.applicationDefined` popovers)
        // before dropping the status item so no window or sheet can linger.
        closePopover()
        removeStatusItem()
    }

    // MARK: - Status Item

    private func createStatusItem() {
        let prefKey = "NSStatusItem Preferred Position \(Self.autosaveName)"
        if UserDefaults.standard.object(forKey: prefKey) == nil {
            UserDefaults.standard.set(Self.defaultPreferredPosition, forKey: prefKey)
        }
        let savedPos = UserDefaults.standard.object(forKey: prefKey)

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = Self.autosaveName
        item.isVisible = true
        if let savedPos {
            UserDefaults.standard.set(savedPos, forKey: prefKey)
        }
        if let button = item.button {
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
            button.setAccessibilityLabel("菜单栏日历")
            button.setAccessibilityIdentifier("SabeeerMenuBarCalendar")
        }
        statusItem = item
    }

    private func removeStatusItem() {
        if let item = statusItem {
            let prefKey = "NSStatusItem Preferred Position \(Self.autosaveName)"
            let savedPos = UserDefaults.standard.object(forKey: prefKey)
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
            if let savedPos {
                UserDefaults.standard.set(savedPos, forKey: prefKey)
            }
        }
    }

    private func refreshStatusItem() {
        guard isStarted, let button = statusItem?.button else { return }
        let config = ConfigStore.shared.config.menuBarCalendar
        let appearance = CalendarMenuBarRenderer.appearance(for: controller.now, config: config)
        button.image = appearance.image
        button.attributedTitle = appearance.title
        button.toolTip = nil
        button.setAccessibilityLabel(appearance.accessibilityLabel)
    }

    @objc private func handleStatusItemClick(_ sender: NSButton) {
        if let event = NSApp.currentEvent, event.type == .rightMouseUp {
            showContextMenu(from: sender)
            return
        }
        togglePopover()
    }

    // MARK: - Popover

    public func togglePopover() {
        if let pop = popover, pop.isShown {
            closePopover()
        } else {
            showPopover()
        }
    }

    public func showPopover() {
        guard let anchor = statusItem?.button else { return }
        if let existing = popover, existing.isShown {
            return
        }

        controller.prepareForPresentation()
        let service = controller.service
        if service.needsAuthorizationRequest {
            Task { [weak service] in
                await service?.requestAccess()
            }
        }

        let contentView = CalendarPopoverView(
            controller: controller,
            service: service,
            onOpenSettings: { [weak self] in
                self?.closePopover()
                self?.onOpenSettings?()
            },
            onOpenCalendar: { [weak self] in
                self?.controller.service.openCalendarApp()
            }
        )

        let pop = NSPopover()
        pop.behavior = (controller.isPinned || controller.isPresentingEventEditor) ? .applicationDefined : .transient
        pop.animates = true
        pop.delegate = self
        pop.contentViewController = NSHostingController(rootView: contentView.sabeeerDisableFocusRing())
        popover = pop
        applyTheme(ConfigStore.shared.config.menuBarCalendar.theme, to: pop)

        pop.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        pop.contentViewController?.view.window?.makeKey()
        pop.sabeeerClearInitialFocus()
        installKeyMonitor()
        outsideClickMonitor.start(popover: pop, anchorView: anchor) { [weak self] in
            self?.closePopover()
        }
    }

    public func popoverDidShow(_ notification: Notification) {
        popover?.sabeeerClearInitialFocus()
    }

    private func applyTheme(_ theme: CalendarThemeMode, to targetPopover: NSPopover? = nil) {
        guard let pop = targetPopover ?? popover else { return }
        let appearance: NSAppearance?
        switch theme {
        case .system:
            appearance = nil
        case .light:
            appearance = NSAppearance(named: .aqua)
        case .dark:
            appearance = NSAppearance(named: .darkAqua)
        }
        pop.contentViewController?.view.appearance = appearance
    }

    public func closePopover() {
        if let pop = popover {
            pop.delegate = nil
            if pop.isShown {
                pop.performClose(nil)
            }
        }
        cleanupPopover()
    }

    private func cleanupPopover() {
        removeKeyMonitor()
        outsideClickMonitor.stop()
        popover = nil
        controller.handlePopoverClosed()
    }

    public func popoverDidClose(_ notification: Notification) {
        cleanupPopover()
    }

    // MARK: - Keyboard

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyEvent(event)
        }
    }

    private func removeKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    private func handleKeyEvent(_ event: NSEvent) -> NSEvent? {
        guard let pop = popover, pop.isShown else { return event }
        guard event.window === pop.contentViewController?.view.window else { return event }
        guard !controller.isPresentingEventEditor else { return event }
        guard let command = CalendarKeyCommandResolver.resolve(
            keyCode: event.keyCode,
            modifiers: event.modifierFlags
        ) else {
            return event
        }

        switch command {
        case .previousDay:
            controller.moveSelection(byDays: -1)
        case .nextDay:
            controller.moveSelection(byDays: 1)
        case .previousWeek:
            controller.moveSelection(byDays: -7)
        case .nextWeek:
            controller.moveSelection(byDays: 7)
        case .previousMonth:
            controller.goToMonth(offsetBy: -1)
        case .nextMonth:
            controller.goToMonth(offsetBy: 1)
        case .today:
            controller.goToToday()
        case .openCalendar:
            controller.service.openCalendarApp()
        case .close:
            closePopover()
        }
        return nil
    }

    // MARK: - Context Menu

    private func showContextMenu(from button: NSButton) {
        let menu = NSMenu()

        let openItem = NSMenuItem(
            title: "打开系统日历",
            action: #selector(menuOpenCalendar),
            keyEquivalent: ""
        )
        openItem.target = self
        menu.addItem(openItem)

        let todayItem = NSMenuItem(
            title: "回到今天",
            action: #selector(menuGoToToday),
            keyEquivalent: ""
        )
        todayItem.target = self
        menu.addItem(todayItem)

        let pinItem = NSMenuItem(
            title: controller.isPinned ? "取消固定弹窗" : "固定弹窗",
            action: #selector(menuTogglePin),
            keyEquivalent: ""
        )
        pinItem.target = self
        pinItem.state = controller.isPinned ? .on : .off
        menu.addItem(pinItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(
            title: "菜单栏日历设置...",
            action: #selector(menuOpenSettings),
            keyEquivalent: ""
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    @objc private func menuOpenCalendar() {
        controller.service.openCalendarApp()
    }

    @objc private func menuGoToToday() {
        controller.goToToday()
    }

    @objc private func menuTogglePin() {
        controller.isPinned.toggle()
    }

    @objc private func menuOpenSettings() {
        onOpenSettings?()
    }
}
