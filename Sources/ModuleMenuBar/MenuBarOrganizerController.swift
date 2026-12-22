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
    @Published public private(set) var isReorganizing: Bool = false
    @Published public var lastStatusMessage: String?

    public var onOpenSettings: (() -> Void)?

    private var controlStatusItem: NSStatusItem?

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
            self?.updateControlButtonAppearance()
        }
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        setupStatusItems()
        observeConfig()
        observeWorkspace()

        // Initial scan, then immediately apply native macOS 27 visibility assertion
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            self?.refreshItems()
            self?.applyVisibilityForCurrentState()
        }

        backgroundScanTimer = Timer.scheduledTimer(withTimeInterval: 8.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isReorganizing, !self.isExpanded else { return }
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

        // Restore all menu bar icons cleanly on stop/quit
        MenuBarVisibilityAssertion.shared.restoreAll()

        // Remove status item cleanly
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

    public func expand() {
        guard isStarted, !isReorganizing else { return }
        autoCollapseTimer?.invalidate()
        autoCollapseTimer = nil

        let cfg = ConfigStore.shared.config.menuBar
        if cfg.expandMode == .belowPanel {
            expandBelowPanel()
        } else {
            expandInline()
        }
    }

    public func collapse() {
        autoCollapseTimer?.invalidate()
        autoCollapseTimer = nil
        removeGlobalClickMonitor()

        floatingPanel.hide(notify: false)
        isExpanded = false
        updateControlButtonAppearance()
        applyVisibilityForCurrentState()
    }

    private func expandInline() {
        floatingPanel.hide(notify: false)
        isExpanded = true
        updateControlButtonAppearance()
        applyVisibilityForCurrentState()

        installAutoCollapseMonitor(seconds: max(2, ConfigStore.shared.config.menuBar.waitClickSeconds))
    }

    /// Applies macOS 27 native visibility assertion based on current expanded/collapsed state
    /// and each item's assigned section (.alwaysShow / .hidden / .alwaysHidden).
    private func applyVisibilityForCurrentState(temporarilyAllowing extraBundleID: String? = nil) {
        guard MenuBarVisibilityAssertion.shared.isSupported else { return }

        let inlineExpanded = isExpanded && ConfigStore.shared.config.menuBar.expandMode == .inline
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
            expandInline()
            return
        }
        let anchorRect = buttonWindow.frame

        let hiddenItems = managedItems.filter { $0.section == .hidden }
        let iconSize = ConfigStore.shared.config.menuBar.panelIconSize

        isExpanded = true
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

        // Temporarily reveal this item (or all hidden items) on the menu bar so we can click it
        isExpanded = true
        updateControlButtonAppearance()
        applyVisibilityForCurrentState(temporarilyAllowing: item.bundleIdentifier)

        let waitSeconds = max(1, ConfigStore.shared.config.menuBar.waitClickSeconds)

        Task { @MainActor [weak self] in
            guard let self else { return }

            if MenuBarWindowService.isAccessibilityTrusted,
               let freshFrame = await self.revealFrameLeftOfSeparator(for: item) {
                let center = CGPoint(x: freshFrame.midX, y: freshFrame.midY)
                _ = await MenuBarWindowService.synthesizeClick(at: center, rightClick: rightClick)
            }

            // Wait for user interaction / menu close before re-collapsing
            self.installAutoCollapseMonitor(seconds: waitSeconds)
        }
    }

    /// macOS 27's visibility assertion can reveal a hidden item at its old position
    /// on the right of the organizer separator. Move it left of the separator before
    /// clicking, so the temporarily revealed icon stays in the hidden-icon area.
    private func revealFrameLeftOfSeparator(for item: MenuBarStatusItemInfo) async -> CGRect? {
        // Wait for macOS MenuBarAgent to show the temporarily allowed item.
        try? await Task.sleep(nanoseconds: 200_000_000)

        var revealedFrame: CGRect?
        for _ in 0..<6 {
            if let frame = MenuBarWindowService.currentFrame(for: item),
               frame.width >= 4, frame.height >= 10, frame.maxX > 0 {
                revealedFrame = frame
                break
            }
            try? await Task.sleep(nanoseconds: 60_000_000)
        }
        guard let itemFrame = revealedFrame else { return nil }
        guard let controlFrame = organizerControlFrameInQuartz() else { return itemFrame }

        // The item must sit completely to the left of the organizer separator.
        guard itemFrame.maxX > controlFrame.minX + 1 else { return itemFrame }

        let targetX = max(20, controlFrame.minX - 18)
        _ = await MenuBarWindowService.performCommandDrag(
            from: CGPoint(x: itemFrame.midX, y: itemFrame.midY),
            to: CGPoint(x: targetX, y: itemFrame.midY)
        )
        try? await Task.sleep(nanoseconds: 180_000_000)
        return MenuBarWindowService.currentFrame(for: item) ?? itemFrame
    }

    // MARK: - Scanning & Categorization

    private var ownOrganizerWindowIDs: Set<CGWindowID> {
        var ids = Set<CGWindowID>()
        if let num = controlStatusItem?.button?.window?.windowNumber,
           let wid = CGWindowID(exactly: num), wid > 0 {
            ids.insert(wid)
        }
        return ids
    }

    private func organizerControlFrameInQuartz() -> CGRect? {
        controlStatusItem?.button?.window.map { MenuBarWindowService.quartzFrame(for: $0) }
    }

    private var ownOrganizerFramesInQuartz: [CGRect] {
        [organizerControlFrameInQuartz()].compactMap { $0 }
    }

    public func refreshItems(captureSnapshots: Bool = true) {
        let scanned = MenuBarWindowService.scanMenuBarItems(
            excludingWindowNumbers: ownOrganizerWindowIDs,
            excludingFrames: ownOrganizerFramesInQuartz,
            captureSnapshots: captureSnapshots
        )

        let controlFrame = organizerControlFrameInQuartz()
        let controlIconLeftX = controlFrame?.minX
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

            // Determine section:
            // 1. Saved assignment takes precedence so user's grouping in settings stays consistent.
            // 2. Otherwise infer from live X position relative to the ○ icon.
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

            updatedManaged.append(item)
        }

        if !migratedAssignments.isEmpty {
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

        self.previewItems = updatedPreview
        self.managedItems = applySavedOrder(updatedManaged)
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

        if MenuBarVisibilityAssertion.shared.isSupported {
            refreshItems(captureSnapshots: false)
            applyVisibilityForCurrentState()
        } else if targetSection != .alwaysShow, MenuBarWindowService.isAccessibilityTrusted {
            Task { @MainActor [weak self] in
                for item in newManageable {
                    await self?.physicallyMoveItem(item, to: targetSection)
                }
                self?.refreshItems(captureSnapshots: false)
            }
        } else {
            refreshItems(captureSnapshots: false)
        }
    }

    // MARK: - Moving & Reordering Items

    public func moveItem(
        _ item: MenuBarStatusItemInfo,
        to targetSection: MenuBarItemSection,
        at targetIndex: Int? = nil
    ) {
        let sectionChanged = item.section != targetSection

        // Persist section assignment immediately
        ConfigStore.shared.config.menuBar.itemAssignments[item.id] = targetSection

        // Rebuild managedItems with exact section & intra-section position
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
        self.managedItems = reordered

        // Persist global item order while keeping any offline/saved IDs at the end
        let activeIDs = reordered.map(\.id)
        let activeSet = Set(activeIDs)
        let preservedOfflineIDs = ConfigStore.shared.config.menuBar.itemOrder.filter { !activeSet.contains($0) }
        ConfigStore.shared.config.menuBar.itemOrder = activeIDs + preservedOfflineIDs

        // On macOS 27, apply native visibility assertion immediately — zero mouse hijacking!
        if MenuBarVisibilityAssertion.shared.isSupported {
            lastStatusMessage = nil
            if sectionChanged {
                applyVisibilityForCurrentState()
            }
            scheduleMenuBarOrderSync(for: targetSection)
            return
        }

        guard sectionChanged else {
            scheduleMenuBarOrderSync(for: targetSection)
            return
        }

        guard MenuBarWindowService.isAccessibilityTrusted else {
            lastStatusMessage = "已更新分组；授予「辅助功能」权限后将自动同步拖动菜单栏图标位置。"
            return
        }

        Task { @MainActor [weak self] in
            // Let SwiftUI's drag-and-drop session & mouse release settle before synthesizing CGEvents
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard let self else { return }
            let moved = await self.physicallyMoveItem(item, to: targetSection)
            if moved {
                self.lastStatusMessage = nil
            }
            self.refreshItems()
            self.scheduleMenuBarOrderSync(for: targetSection)
        }
    }

    /// 设置页里拖动排序后，把「常显」分组的顺序用 ⌘ 拖动同步到真实菜单栏。
    private func scheduleMenuBarOrderSync(for section: MenuBarItemSection) {
        guard section == .alwaysShow else { return }
        guard MenuBarWindowService.isAccessibilityTrusted else { return }
        let desired = managedItems.filter { $0.section == section }
        guard desired.count > 1 else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            await self?.syncMenuBarOrder(desired)
        }
    }

    private func syncMenuBarOrder(_ desired: [MenuBarStatusItemInfo]) async {
        guard !isReorganizing else { return }
        isReorganizing = true
        defer { isReorganizing = false }

        let desiredIDs = desired.map(\.id)

        for _ in 0..<desired.count {
            var current: [(id: String, frame: CGRect)] = []
            for item in desired {
                if let frame = MenuBarWindowService.currentFrame(for: item), frame.maxX > 0 {
                    current.append((item.id, frame))
                }
            }
            current.sort { $0.frame.minX < $1.frame.minX }

            let visibleDesiredIDs = desiredIDs.filter { id in current.contains(where: { $0.id == id }) }
            guard current.map(\.id) != visibleDesiredIDs else { return }

            var mismatch = 0
            while mismatch < min(current.count, visibleDesiredIDs.count),
                  current[mismatch].id == visibleDesiredIDs[mismatch] {
                mismatch += 1
            }
            guard mismatch < visibleDesiredIDs.count else { return }

            let movingID = visibleDesiredIDs[mismatch]
            guard let movingIndex = current.firstIndex(where: { $0.id == movingID }),
                  movingIndex > mismatch
            else { return }

            let dragged = current[movingIndex]
            let anchor = current[mismatch]
            // 拖到锚点图标的左半边，松手后落在它前面
            let start = CGPoint(x: dragged.frame.midX, y: dragged.frame.midY)
            let end = CGPoint(x: anchor.frame.midX - 3, y: anchor.frame.midY)
            _ = await MenuBarWindowService.performCommandDrag(from: start, to: end)
            try? await Task.sleep(nanoseconds: 220_000_000)
        }
    }

    @discardableResult
    private func physicallyMoveItem(_ item: MenuBarStatusItemInfo, to targetSection: MenuBarItemSection) async -> Bool {
        guard !isReorganizing else { return false }
        isReorganizing = true
        defer { isReorganizing = false }

        let wasExpanded = isExpanded
        floatingPanel.hide(notify: false)

        try? await Task.sleep(nanoseconds: 160_000_000)

        guard let itemFrame = MenuBarWindowService.currentFrame(for: item),
              itemFrame.maxX > 0,
              let controlFrame = organizerControlFrameInQuartz()
        else {
            restoreSeparatorLengths(wasExpanded: wasExpanded)
            return false
        }

        let startPoint = CGPoint(x: itemFrame.midX, y: itemFrame.midY)
        let targetX: CGFloat
        switch targetSection {
        case .alwaysShow:
            // Place to the right of controlStatusItem
            targetX = controlFrame.maxX + 14
        case .hidden, .alwaysHidden:
            // Place to the left of controlStatusItem
            targetX = max(20, controlFrame.minX - 18)
        }

        let endPoint = CGPoint(x: targetX, y: itemFrame.midY)
        let success = await MenuBarWindowService.performCommandDrag(from: startPoint, to: endPoint)

        try? await Task.sleep(nanoseconds: 100_000_000)
        restoreSeparatorLengths(wasExpanded: wasExpanded)
        return success
    }

    private func restoreSeparatorLengths(wasExpanded: Bool) {
        _ = wasExpanded
    }
}
