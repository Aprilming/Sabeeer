import AppKit
import Combine
import CoreGraphics
import Foundation
import MacSaberCore
import MacSaberShared

private final class HoverTrackingView: NSView {
    var onHoverChanged: ((Bool) -> Void)?
    private var trackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
    }
}

@MainActor
public final class MenuBarOrganizerController: NSObject, ObservableObject {
    @Published public private(set) var previewItems: [MenuBarStatusItemInfo] = []
    @Published public private(set) var managedItems: [MenuBarStatusItemInfo] = []
    @Published public private(set) var isExpanded: Bool = false
    @Published public private(set) var isInlineExpanded: Bool = false
    @Published public private(set) var isReorganizing: Bool = false
    @Published public var lastStatusMessage: String?

    /// `true` on macOS 26/27 where `MenuBarClientCore` natively controls icon visibility;
    /// `false` on macOS 15 and earlier where a spacer `NSStatusItem` hides icons to its left.
    public var usesNativeVisibilityControl: Bool {
        MenuBarVisibilityAssertion.shared.isSupported
    }

    public var onOpenSettings: (() -> Void)?

    private var controlStatusItem: NSStatusItem?
    private var hiddenSeparatorItem: NSStatusItem?

    private static let collapsedSpacerLength: CGFloat = 10_000
    private static let expandedSeparatorLength: CGFloat = 14

    private enum SpacerDisplayMode {
        case collapsed
        case expandedWithDivider
        case temporarilyRevealed
    }

    private let floatingPanel = MenuBarFloatingPanelController()
    private var hoverTimer: Timer?
    private var autoCollapseTimer: Timer?
    private var backgroundScanTimer: Timer?
    private var configCancellable: AnyCancellable?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var globalClickMonitor: Any?

    private var isStarted = false

    public override init() {
        super.init()
        floatingPanel.onDismiss = { [weak self] in
            self?.isExpanded = false
            self?.isInlineExpanded = false
            self?.updateControlButtonAppearance()
        }
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        setupStatusItems()
        observeConfig()
        observeWorkspace()

        // Initial scan, then apply visibility (native assertion on macOS 26/27, spacer on macOS 15)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            self?.refreshItems()
            self?.applyVisibilityForCurrentState()
        }

        backgroundScanTimer = Timer.scheduledTimer(withTimeInterval: 8.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isExpanded, !self.isReorganizing else { return }
                self.scanForNewItemsIfNeeded()
            }
        }
    }

    public func stop() {
        guard isStarted else { return }
        isStarted = false

        hoverTimer?.invalidate()
        hoverTimer = nil
        autoCollapseTimer?.invalidate()
        autoCollapseTimer = nil
        backgroundScanTimer?.invalidate()
        backgroundScanTimer = nil
        configCancellable?.cancel()
        configCancellable = nil
        removeGlobalClickMonitor()

        for obs in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        workspaceObservers.removeAll()

        floatingPanel.hide(notify: false)
        isExpanded = false
        isInlineExpanded = false

        // Restore all menu bar icons cleanly on stop/quit
        MenuBarVisibilityAssertion.shared.restoreAll()

        // Remove status items cleanly
        if let separator = hiddenSeparatorItem {
            NSStatusBar.system.removeStatusItem(separator)
            hiddenSeparatorItem = nil
        }
        if let item = controlStatusItem {
            NSStatusBar.system.removeStatusItem(item)
            controlStatusItem = nil
        }
    }

    // MARK: - Status Items Setup

    private func setupStatusItems() {
        let control = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        control.autosaveName = "com.ming.sabeeer.menubar.control"
        if let button = control.button {
            button.target = self
            button.action = #selector(handleControlButtonClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "Sabeeer 菜单栏收纳（左键展开/收起，右键菜单）"
            button.setAccessibilityLabel("菜单栏收纳")

            let hoverView = HoverTrackingView(frame: button.bounds)
            hoverView.autoresizingMask = [.width, .height]
            hoverView.onHoverChanged = { [weak self] hovering in
                self?.handleControlHoverChanged(hovering)
            }
            button.addSubview(hoverView)
        }
        controlStatusItem = control
        updateControlButtonAppearance()

        if !usesNativeVisibilityControl {
            // Created after controlStatusItem so AppKit places it immediately to the left by default.
            let separator = NSStatusBar.system.statusItem(withLength: Self.expandedSeparatorLength)
            separator.autosaveName = "com.ming.sabeeer.menubar.separator.hidden"
            if let button = separator.button {
                button.isEnabled = false
                button.setAccessibilityLabel("SabeeerSpacer")
                button.setAccessibilityIdentifier("SabeeerSpacer")
            }
            hiddenSeparatorItem = separator
            applySpacerMode(.expandedWithDivider)
        }
    }

    private func applySpacerMode(_ mode: SpacerDisplayMode) {
        guard let separator = hiddenSeparatorItem else { return }
        switch mode {
        case .collapsed:
            separator.length = Self.collapsedSpacerLength
            if let button = separator.button {
                button.image = nil
                button.title = ""
                button.toolTip = nil
                button.isEnabled = false
            }
        case .expandedWithDivider:
            separator.length = Self.expandedSeparatorLength
            if let button = separator.button {
                button.image = Self.makeSeparatorDividerImage()
                button.title = ""
                button.toolTip = "分隔线：按住 ⌘ 将图标拖到左侧隐藏，拖到右侧常显"
                button.isEnabled = false
            }
        case .temporarilyRevealed:
            separator.length = 0
            if let button = separator.button {
                button.image = nil
                button.title = ""
                button.toolTip = nil
                button.isEnabled = false
            }
        }
    }

    private static func makeSeparatorDividerImage() -> NSImage {
        let size = NSSize(width: 10, height: 18)
        let img = NSImage(size: size)
        img.lockFocus()
        let rect = NSRect(x: 4.5, y: 3, width: 1.0, height: 12)
        let path = NSBezierPath(roundedRect: rect, xRadius: 0.5, yRadius: 0.5)
        NSColor.labelColor.withAlphaComponent(0.38).setFill()
        path.fill()
        img.unlockFocus()
        img.isTemplate = true
        return img
    }

    private func observeConfig() {
        configCancellable = ConfigStore.shared.$config
            .map(\.menuBar)
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.updateControlButtonAppearance()
            }
    }

    private func observeWorkspace() {
        let nc = NSWorkspace.shared.notificationCenter
        let launchObs = nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                self?.scanForNewItemsIfNeeded()
            }
        }
        let termObs = nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 500_000_000)
                self?.refreshItems()
            }
        }
        workspaceObservers = [launchObs, termObs]
    }

    // MARK: - Control Button Rendering & Events

    public func updateControlButtonAppearance() {
        let style = ConfigStore.shared.config.menuBar.iconStyle
        let icon = Self.makeControlIcon(style: style, isExpanded: isExpanded)
        if let button = controlStatusItem?.button {
            button.image = icon
            button.title = ""
        }
    }

    public static func makeControlIcon(style: MenuBarIconStyle, isExpanded: Bool) -> NSImage {
        let symbolName: String
        switch style {
        case .chevron:
            symbolName = isExpanded ? "chevron.right" : "chevron.down"
        case .pipe:
            return makePipeImage()
        case .dot:
            symbolName = isExpanded ? "circle" : "circle.fill"
        case .ellipsis:
            symbolName = "ellipsis.circle.fill"
        }

        let pointSize: CGFloat = (style == .dot) ? 10 : 13
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
        let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "菜单栏收纳")?
            .withSymbolConfiguration(config) ?? NSImage()
        img.isTemplate = true
        return img
    }

    private static func makePipeImage() -> NSImage {
        let size = NSSize(width: 12, height: 18)
        let img = NSImage(size: size)
        img.lockFocus()
        let rect = NSRect(x: 5.25, y: 3, width: 1.5, height: 12)
        let path = NSBezierPath(roundedRect: rect, xRadius: 0.75, yRadius: 0.75)
        NSColor.labelColor.setFill()
        path.fill()
        img.unlockFocus()
        img.isTemplate = true
        return img
    }

    @objc private func handleControlButtonClick(_ sender: NSButton) {
        guard let event = NSApp.currentEvent else {
            toggleExpand()
            return
        }
        if event.type == .rightMouseUp {
            showControlContextMenu(from: sender)
        } else {
            toggleExpand()
        }
    }

    private func showControlContextMenu(from button: NSButton) {
        let menu = NSMenu()
        let toggleTitle = isExpanded ? "收起隐藏图标" : "展开隐藏图标"
        let toggleItem = NSMenuItem(title: toggleTitle, action: #selector(menuToggleExpand), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)

        if !usesNativeVisibilityControl {
            let inlineTitle = isInlineExpanded ? "收起分隔线" : "展开分隔线（按住 ⌘ 拖动分组）"
            let inlineItem = NSMenuItem(title: inlineTitle, action: #selector(menuToggleInlineExpand), keyEquivalent: "")
            inlineItem.target = self
            menu.addItem(inlineItem)
        }

        let refreshItem = NSMenuItem(title: "刷新图标列表", action: #selector(menuRefresh), keyEquivalent: "")
        refreshItem.target = self
        menu.addItem(refreshItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "菜单栏收纳设置...", action: #selector(menuOpenSettings), keyEquivalent: "")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    @objc private func menuToggleExpand() {
        toggleExpand()
    }

    @objc private func menuToggleInlineExpand() {
        toggleInlineExpand()
    }

    @objc private func menuRefresh() {
        refreshItems()
    }

    @objc private func menuOpenSettings() {
        onOpenSettings?()
    }

    private func handleControlHoverChanged(_ hovering: Bool) {
        hoverTimer?.invalidate()
        hoverTimer = nil

        guard ConfigStore.shared.config.menuBar.expandOnHover else { return }
        if hovering && !isExpanded {
            hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.28, repeats: false) { [weak self] _ in
                Task { @MainActor in
                    self?.expand()
                }
            }
        }
    }

    // MARK: - Expand & Collapse

    public func toggleExpand() {
        if isExpanded {
            collapse()
        } else {
            expand()
        }
    }

    /// Toggles inline expansion directly in the menu bar without auto-collapsing,
    /// used on macOS 15 so users can comfortably ⌘+drag icons across the divider.
    public func toggleInlineExpand() {
        guard isStarted else { return }
        if isInlineExpanded {
            collapse()
            refreshItems(captureSnapshots: false)
        } else {
            expandInline(autoCollapse: false)
        }
    }

    public func expand() {
        guard isStarted, !isReorganizing else { return }
        autoCollapseTimer?.invalidate()
        autoCollapseTimer = nil

        let cfg = ConfigStore.shared.config.menuBar
        if cfg.expandMode == .belowPanel {
            expandBelowPanel()
        } else {
            expandInline(autoCollapse: true)
        }
    }

    public func collapse() {
        autoCollapseTimer?.invalidate()
        autoCollapseTimer = nil
        removeGlobalClickMonitor()

        floatingPanel.hide(notify: false)
        isExpanded = false
        isInlineExpanded = false
        updateControlButtonAppearance()
        applyVisibilityForCurrentState()
    }

    private func expandInline(autoCollapse: Bool) {
        floatingPanel.hide(notify: false)
        isExpanded = true
        isInlineExpanded = true
        updateControlButtonAppearance()
        applyVisibilityForCurrentState()

        if autoCollapse {
            installAutoCollapseMonitor(seconds: max(2, ConfigStore.shared.config.menuBar.waitClickSeconds))
        } else {
            autoCollapseTimer?.invalidate()
            autoCollapseTimer = nil
            removeGlobalClickMonitor()
        }
    }

    /// Applies icon visibility based on current expanded/collapsed state:
    /// - macOS 26/27: native `MenuBarVisibilityAssertion`
    /// - macOS 15 and earlier: spacer `NSStatusItem` width
    private func applyVisibilityForCurrentState(temporarilyAllowing extraBundleID: String? = nil) {
        guard usesNativeVisibilityControl else {
            if extraBundleID != nil {
                applySpacerMode(.temporarilyRevealed)
            } else if isInlineExpanded {
                applySpacerMode(.expandedWithDivider)
            } else {
                applySpacerMode(.collapsed)
            }
            return
        }

        let inlineExpanded = isInlineExpanded
        let hasAlwaysHidden = managedItems.contains { $0.section == .alwaysHidden }

        if inlineExpanded && !hasAlwaysHidden && extraBundleID == nil {
            MenuBarVisibilityAssertion.shared.restoreAll()
            return
        }

        var allowed: [String] = []
        for item in managedItems {
            guard let bid = item.bundleIdentifier, !bid.isEmpty else { continue }
            switch item.section {
            case .alwaysShow:
                allowed.append(bid)
            case .hidden:
                if inlineExpanded {
                    allowed.append(bid)
                }
            case .alwaysHidden:
                break
            }
        }
        if let extraBundleID, !extraBundleID.isEmpty {
            allowed.append(extraBundleID)
        }
        MenuBarVisibilityAssertion.shared.apply(allowedBundleIdentifiers: allowed)
    }

    private func expandBelowPanel() {
        refreshItems(captureSnapshots: false)
        guard let buttonWindow = controlStatusItem?.button?.window else {
            expandInline(autoCollapse: true)
            return
        }
        let anchorRect = buttonWindow.frame

        let hiddenItems = managedItems.filter { $0.section == .hidden }
        let iconSize = ConfigStore.shared.config.menuBar.panelIconSize

        isExpanded = true
        isInlineExpanded = false
        updateControlButtonAppearance()

        floatingPanel.show(
            below: anchorRect,
            items: hiddenItems,
            iconSize: iconSize,
            onSelectItem: { [weak self] item, isRightClick in
                self?.triggerHiddenItem(item, rightClick: isRightClick)
            },
            onOpenSettings: { [weak self] in
                self?.collapse()
                self?.onOpenSettings?()
            }
        )
    }

    private func installAutoCollapseMonitor(seconds: Int) {
        autoCollapseTimer?.invalidate()
        autoCollapseTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(seconds), repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isExpanded else { return }
                // Keep expanded if cursor is still inside the menu bar area
                let mouseLoc = NSEvent.mouseLocation
                if let mainScreen = NSScreen.main, mouseLoc.y >= mainScreen.frame.maxY - 36 {
                    self.installAutoCollapseMonitor(seconds: max(2, seconds))
                } else {
                    self.collapse()
                }
            }
        }

        removeGlobalClickMonitor()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isExpanded else { return }
                let mouseLoc = NSEvent.mouseLocation
                // If user clicked outside menu bar, collapse shortly after
                if let mainScreen = NSScreen.main, mouseLoc.y < mainScreen.frame.maxY - 40 {
                    self.autoCollapseTimer?.invalidate()
                    self.autoCollapseTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: false) { [weak self] _ in
                        Task { @MainActor in
                            self?.collapse()
                        }
                    }
                }
            }
        }
    }

    private func removeGlobalClickMonitor() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
    }

    // MARK: - Triggering Hidden Item From Floating Panel

    public func triggerHiddenItem(_ item: MenuBarStatusItemInfo, rightClick: Bool) {
        floatingPanel.hide(notify: false)

        // Reveal the item so the app's own menu anchors at a real on-screen position.
        isExpanded = true
        isInlineExpanded = true
        updateControlButtonAppearance()
        if usesNativeVisibilityControl {
            applyVisibilityForCurrentState(temporarilyAllowing: item.bundleIdentifier)
        } else {
            applySpacerMode(.temporarilyRevealed)
        }

        let waitSeconds = max(1, ConfigStore.shared.config.menuBar.waitClickSeconds)

        Task { @MainActor [weak self] in
            guard let self else { return }

            // Wait for the revealed item to appear on-screen (frame.minX >= 0 && frame.maxX > 0).
            var revealFrame: CGRect?
            for _ in 0..<40 {
                if let frame = MenuBarWindowService.currentFrame(for: item),
                   frame.minX >= 0, frame.maxX > 0 {
                    revealFrame = frame
                    break
                }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }

            var pressed = false
            if revealFrame != nil {
                // Retry briefly in case the revealed item is still settling in Accessibility.
                for _ in 0..<3 where !pressed {
                    pressed = MenuBarWindowService.performAXPress(for: item, rightClick: rightClick)
                    if !pressed {
                        try? await Task.sleep(nanoseconds: 50_000_000)
                    }
                }
                if !pressed,
                   let freshFrame = MenuBarWindowService.currentFrame(for: item),
                   freshFrame.minX >= 0, freshFrame.maxX > 0 {
                    // AX action unavailable — fall back to a synthesized click at the revealed icon.
                    pressed = await MenuBarWindowService.synthesizeClick(
                        at: CGPoint(x: freshFrame.midX, y: freshFrame.midY),
                        rightClick: rightClick
                    )
                }
            }

            if !pressed {
                if let frame = MenuBarWindowService.currentFrame(for: item), frame.minX >= 0, frame.maxX > 0 {
                    lastStatusMessage = "「\(item.displayName)」已回到菜单栏，可直接点击。"
                } else {
                    lastStatusMessage = "「\(item.displayName)」暂时无法呼出，请重试。"
                }
            }

            // Wait for user interaction / menu close before re-collapsing
            self.installAutoCollapseMonitor(seconds: waitSeconds)
        }
    }

    // MARK: - Scanning & Categorization

    private var ownOrganizerWindowIDs: Set<CGWindowID> {
        var ids = Set<CGWindowID>()
        if let num = controlStatusItem?.button?.window?.windowNumber,
           let wid = CGWindowID(exactly: num), wid > 0 {
            ids.insert(wid)
        }
        if let num = hiddenSeparatorItem?.button?.window?.windowNumber,
           let wid = CGWindowID(exactly: num), wid > 0 {
            ids.insert(wid)
        }
        return ids
    }

    private func organizerControlFrameInQuartz() -> CGRect? {
        controlStatusItem?.button?.window.map { MenuBarWindowService.quartzFrame(for: $0) }
    }

    private func hiddenSeparatorFrameInQuartz() -> CGRect? {
        hiddenSeparatorItem?.button?.window.map { MenuBarWindowService.quartzFrame(for: $0) }
    }

    private var ownOrganizerFramesInQuartz: [CGRect] {
        [organizerControlFrameInQuartz(), hiddenSeparatorFrameInQuartz()].compactMap { $0 }
    }

    /// X coordinate separating hidden (left) and always-show (right) items in spacer mode.
    private func spacerBoundaryXInQuartz() -> CGFloat? {
        if let sepFrame = hiddenSeparatorFrameInQuartz() {
            // When collapsed (width ~10000), right edge sits at the boundary; when expanded, midX is the divider.
            return sepFrame.width > 100 ? sepFrame.maxX : sepFrame.midX
        }
        return organizerControlFrameInQuartz()?.minX
    }

    public func refreshItems(captureSnapshots: Bool = true) {
        let scanned = MenuBarWindowService.scanMenuBarItems(
            excludingWindowNumbers: ownOrganizerWindowIDs,
            excludingFrames: ownOrganizerFramesInQuartz,
            captureSnapshots: captureSnapshots
        )

        let controlFrame = organizerControlFrameInQuartz()
        let controlIconLeftX = controlFrame?.minX
        let spacerBoundaryX = spacerBoundaryXInQuartz()
        let savedAssignments = ConfigStore.shared.config.menuBar.itemAssignments
        let scannedPrefixCounts = Dictionary(
            grouping: scanned.filter { !$0.isSystemFixed },
            by: { itemPrefix($0.id) }
        ).mapValues(\.count)

        var updatedManaged: [MenuBarStatusItemInfo] = []
        var updatedPreview: [MenuBarStatusItemInfo] = []
        var migratedAssignments: [String: MenuBarItemSection] = [:]

        for var item in scanned {
            if item.isOnScreen {
                updatedPreview.append(item)
            }

            guard !item.isSystemFixed else { continue }

            if usesNativeVisibilityControl {
                // Native macOS 26/27: saved assignment is source of truth.
                if let assigned = savedAssignments[item.id] {
                    item.section = assigned
                } else if let legacy = legacySection(
                    for: item,
                    in: savedAssignments,
                    scannedPrefixCounts: scannedPrefixCounts
                ) {
                    item.section = legacy
                    migratedAssignments[item.id] = legacy
                } else if let controlIconLeftX, item.isOnScreen {
                    item.section = (item.frame.midX < controlIconLeftX) ? .hidden : .alwaysShow
                } else if !item.isOnScreen {
                    item.section = .hidden
                } else {
                    item.section = .alwaysShow
                }
            } else {
                // macOS 15 spacer mode: live position relative to the separator is source of truth.
                if !item.isOnScreen {
                    item.section = .hidden
                } else if let spacerBoundaryX {
                    item.section = (item.frame.midX < spacerBoundaryX) ? .hidden : .alwaysShow
                } else {
                    item.section = .alwaysShow
                }
            }

            updatedManaged.append(item)
        }

        if usesNativeVisibilityControl && !migratedAssignments.isEmpty {
            var assignments = ConfigStore.shared.config.menuBar.itemAssignments
            var didChange = false
            for (id, section) in migratedAssignments where assignments[id] == nil {
                assignments[id] = section
                didChange = true
            }
            if didChange {
                ConfigStore.shared.config.menuBar.itemAssignments = assignments
            }
        }

        // Merge any previously known hidden items whose apps are still running, because
        // macOS 26/27 removes overflowed menu bar items from AX while collapsed.
        if usesNativeVisibilityControl {
            let scannedIDs = Set(updatedManaged.map(\.id))
            let runningPIDs = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
            for prev in self.managedItems where !scannedIDs.contains(prev.id) && runningPIDs.contains(prev.ownerPID) {
                // 旧版按标题生成的 ID 会随标题变化产生幽灵项，不再重新并入
                guard isIndexedItemID(prev.id) else { continue }
                var kept = prev
                if let assigned = savedAssignments[prev.id] {
                    kept.section = assigned
                }
                updatedManaged.append(kept)
            }
        }

        self.previewItems = updatedPreview
        self.managedItems = usesNativeVisibilityControl ? applySavedOrder(updatedManaged) : updatedManaged
    }

    private func applySavedOrder(_ items: [MenuBarStatusItemInfo]) -> [MenuBarStatusItemInfo] {
        let savedOrder = ConfigStore.shared.config.menuBar.itemOrder
        guard !savedOrder.isEmpty else { return items }
        var rank: [String: Int] = [:]
        var legacyRank: [String: Int] = [:]
        for (idx, id) in savedOrder.enumerated() where rank[id] == nil {
            rank[id] = idx
            if !isIndexedItemID(id) {
                let prefix = itemPrefix(id)
                if legacyRank[prefix] == nil {
                    legacyRank[prefix] = idx
                }
            }
        }
        return items.enumerated().sorted { lhs, rhs in
            let lRank = rank[lhs.element.id] ?? legacyRank[itemPrefix(lhs.element.id)]
            let rRank = rank[rhs.element.id] ?? legacyRank[itemPrefix(rhs.element.id)]
            switch (lRank, rRank) {
            case let (l?, r?):
                return l < r
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return lhs.offset < rhs.offset
            }
        }.map(\.element)
    }

    private func itemPrefix(_ id: String) -> String {
        id.components(separatedBy: "::").first ?? id
    }

    private func isIndexedItemID(_ id: String) -> Bool {
        id.range(of: "::item\\d+$", options: .regularExpression) != nil
    }

    /// 从旧版按标题生成的配置里迁移分组设置（仅当该 App 只有一个状态项且旧分组一致时）。
    private func legacySection(
        for item: MenuBarStatusItemInfo,
        in saved: [String: MenuBarItemSection],
        scannedPrefixCounts: [String: Int]
    ) -> MenuBarItemSection? {
        let prefix = itemPrefix(item.id)
        guard scannedPrefixCounts[prefix] == 1 else { return nil }
        var sections = Set<MenuBarItemSection>()
        for (key, section) in saved where itemPrefix(key) == prefix && !isIndexedItemID(key) {
            sections.insert(section)
        }
        return sections.count == 1 ? sections.first : nil
    }

    private func scanForNewItemsIfNeeded() {
        guard usesNativeVisibilityControl else {
            refreshItems(captureSnapshots: false)
            return
        }

        let cfg = ConfigStore.shared.config.menuBar
        let scanned = MenuBarWindowService.scanMenuBarItems(
            excludingWindowNumbers: ownOrganizerWindowIDs,
            excludingFrames: ownOrganizerFramesInQuartz,
            captureSnapshots: false
        )
        let knownKeys = Set(cfg.itemAssignments.keys)
        let newManageable = scanned.filter { !$0.isSystemFixed && !knownKeys.contains($0.id) }
        guard !newManageable.isEmpty else { return }

        var assignments = ConfigStore.shared.config.menuBar.itemAssignments
        let targetSection = cfg.defaultSectionForNewIcons

        for item in newManageable {
            assignments[item.id] = targetSection
        }
        ConfigStore.shared.config.menuBar.itemAssignments = assignments

        refreshItems(captureSnapshots: false)
        applyVisibilityForCurrentState()
    }

    // MARK: - Moving & Reordering Items

    public func moveItem(
        _ item: MenuBarStatusItemInfo,
        to targetSection: MenuBarItemSection,
        at targetIndex: Int? = nil
    ) {
        if !usesNativeVisibilityControl {
            moveItemInSpacerMode(item, to: targetSection, at: targetIndex)
            return
        }

        let sectionChanged = item.section != targetSection

        // Persist section assignment immediately
        ConfigStore.shared.config.menuBar.itemAssignments[item.id] = targetSection

        // Rebuild managedItems with exact section & intra-section position
        let reordered = reorderedManagedItems(moving: item, to: targetSection, at: targetIndex)
        self.managedItems = reordered

        // Persist global item order while keeping any offline/saved IDs at the end
        let activeIDs = reordered.map(\.id)
        let activeSet = Set(activeIDs)
        let preservedOfflineIDs = ConfigStore.shared.config.menuBar.itemOrder.filter { !activeSet.contains($0) }
        ConfigStore.shared.config.menuBar.itemOrder = activeIDs + preservedOfflineIDs

        lastStatusMessage = nil
        if sectionChanged {
            applyVisibilityForCurrentState()
        }
    }

    private func reorderedManagedItems(
        moving item: MenuBarStatusItemInfo,
        to targetSection: MenuBarItemSection,
        at targetIndex: Int?
    ) -> [MenuBarStatusItemInfo] {
        var buckets: [MenuBarItemSection: [MenuBarStatusItemInfo]] = [:]
        for sec in MenuBarItemSection.allCases {
            buckets[sec] = []
        }

        var movingItem = item
        movingItem.section = targetSection

        for existing in managedItems {
            if existing.id == item.id {
                movingItem = existing
                movingItem.section = targetSection
                continue
            }
            buckets[existing.section, default: []].append(existing)
        }

        var targetBucket = buckets[targetSection] ?? []
        let clampedIndex: Int
        if let targetIndex {
            clampedIndex = max(0, min(targetIndex, targetBucket.count))
        } else {
            clampedIndex = targetBucket.count
        }
        targetBucket.insert(movingItem, at: clampedIndex)
        buckets[targetSection] = targetBucket

        var reordered: [MenuBarStatusItemInfo] = []
        for sec in MenuBarItemSection.allCases {
            reordered.append(contentsOf: buckets[sec] ?? [])
        }
        return reordered
    }

    /// Moves a status item across (or within) the hidden/always-show divider on macOS 15
    /// by temporarily expanding the spacer and synthesizing a native ⌘+drag in the menu bar.
    private func moveItemInSpacerMode(
        _ item: MenuBarStatusItemInfo,
        to targetSection: MenuBarItemSection,
        at targetIndex: Int?
    ) {
        guard targetSection != .alwaysHidden else { return }
        guard MenuBarWindowService.isAccessibilityTrusted else {
            lastStatusMessage = "需要「辅助功能」权限才能在设置中拖动分组；请先授权，或展开分隔线后在菜单栏按住 ⌘ 手动拖动。"
            return
        }
        guard !isReorganizing else { return }

        isReorganizing = true
        lastStatusMessage = nil

        // Optimistically update UI order while the menu bar drag runs
        self.managedItems = reorderedManagedItems(moving: item, to: targetSection, at: targetIndex)

        let wasInlineExpanded = self.isInlineExpanded

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isReorganizing = false }

            // Ensure all hidden icons are revealed on-screen before dragging
            if !wasInlineExpanded {
                self.applySpacerMode(.expandedWithDivider)
                for _ in 0..<25 {
                    if let sep = self.hiddenSeparatorFrameInQuartz(),
                       sep.width < 100,
                       let frame = MenuBarWindowService.currentFrame(for: item),
                       frame.minX >= 0, frame.maxX > 0 {
                        break
                    }
                    try? await Task.sleep(nanoseconds: 40_000_000)
                }
                try? await Task.sleep(nanoseconds: 60_000_000)
            }

            guard let sepFrame = self.hiddenSeparatorFrameInQuartz(),
                  sepFrame.width < 100,
                  let startFrame = MenuBarWindowService.currentFrame(for: item),
                  startFrame.minX >= 0, startFrame.maxX > 0
            else {
                self.lastStatusMessage = "未能定位「\(item.displayName)」在菜单栏中的位置，请展开分隔线后按住 ⌘ 手动拖动。"
                self.refreshItems(captureSnapshots: false)
                if !wasInlineExpanded {
                    self.applyVisibilityForCurrentState()
                }
                return
            }

            let leftBoundary = MenuBarWindowService.menuBarLeftBoundaryX()
            let screenMaxX = NSScreen.main?.frame.maxX ?? 1440

            // Scan live on-screen items to calculate accurate sibling drop coordinates
            let liveItems = MenuBarWindowService.scanMenuBarItems(
                excludingWindowNumbers: self.ownOrganizerWindowIDs,
                excludingFrames: self.ownOrganizerFramesInQuartz,
                captureSnapshots: false
            ).filter { !$0.isSystemFixed && $0.isOnScreen && $0.id != item.id }

            let liveSiblings = liveItems
                .filter { sibling in
                    let sec: MenuBarItemSection = (sibling.frame.midX < sepFrame.midX) ? .hidden : .alwaysShow
                    return sec == targetSection
                }
                .sorted { $0.frame.minX < $1.frame.minX }

            let maxRightX = min(
                screenMaxX - 8,
                max(
                    sepFrame.maxX + 24,
                    max(
                        liveItems.map(\.frame.maxX).max() ?? sepFrame.maxX,
                        self.organizerControlFrameInQuartz()?.maxX ?? sepFrame.maxX
                    ) + 8
                )
            )

            var desiredX: CGFloat
            if liveSiblings.isEmpty {
                desiredX = (targetSection == .hidden) ? (sepFrame.minX - 16) : (sepFrame.maxX + 16)
            } else if let targetIndex {
                if targetIndex <= 0 {
                    desiredX = liveSiblings[0].frame.minX - 6
                } else if targetIndex >= liveSiblings.count {
                    desiredX = liveSiblings.last!.frame.maxX + 6
                } else {
                    desiredX = (liveSiblings[targetIndex - 1].frame.maxX + liveSiblings[targetIndex].frame.minX) / 2
                }
            } else {
                desiredX = (targetSection == .hidden) ? (sepFrame.minX - 16) : (sepFrame.maxX + 16)
            }

            // Enforce strict separator-side invariant so cross-section moves always cross the divider
            if targetSection == .hidden {
                let rightLimit = (item.section != targetSection) ? (sepFrame.minX - 14) : (sepFrame.minX - 4)
                desiredX = max(leftBoundary + 4, min(desiredX, rightLimit))
            } else {
                let leftLimit = (item.section != targetSection) ? (sepFrame.maxX + 14) : (sepFrame.maxX + 4)
                desiredX = min(maxRightX, max(desiredX, leftLimit))
            }

            let startPoint = CGPoint(x: startFrame.midX, y: startFrame.midY)
            let endPoint = CGPoint(x: desiredX, y: sepFrame.midY)
            _ = await MenuBarWindowService.performCommandDrag(from: startPoint, to: endPoint)
            try? await Task.sleep(nanoseconds: 140_000_000)

            // Verify section placement; retry once with larger overshoot if it didn't cross the divider
            var landed = false
            if let newFrame = MenuBarWindowService.currentFrame(for: item),
               let newSep = self.hiddenSeparatorFrameInQuartz() {
                landed = (targetSection == .hidden)
                    ? (newFrame.maxX <= 0 || newFrame.midX < newSep.midX)
                    : (newFrame.minX >= 0 && newFrame.midX > newSep.midX)

                if !landed && newFrame.minX >= 0 && newFrame.maxX > 0 {
                    let retryX: CGFloat = (targetSection == .hidden)
                        ? max(leftBoundary + 4, newSep.minX - 28)
                        : min(maxRightX, newSep.maxX + 28)
                    _ = await MenuBarWindowService.performCommandDrag(
                        from: CGPoint(x: newFrame.midX, y: newFrame.midY),
                        to: CGPoint(x: retryX, y: newSep.midY)
                    )
                    try? await Task.sleep(nanoseconds: 160_000_000)

                    if let finalFrame = MenuBarWindowService.currentFrame(for: item),
                       let finalSep = self.hiddenSeparatorFrameInQuartz() {
                        landed = (targetSection == .hidden)
                            ? (finalFrame.maxX <= 0 || finalFrame.midX < finalSep.midX)
                            : (finalFrame.minX >= 0 && finalFrame.midX > finalSep.midX)
                    }
                }
            }

            if !landed {
                self.lastStatusMessage = "「\(item.displayName)」未能自动移动，请在菜单栏展开分隔线后按住 ⌘ 手动拖动。"
            }

            // Refresh while divider is still expanded so every item has an exact on-screen coordinate
            self.refreshItems(captureSnapshots: false)

            // Restore collapsed state if it wasn't expanded before
            if !wasInlineExpanded {
                self.applyVisibilityForCurrentState()
            }
        }
    }
}
