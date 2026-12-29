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
    /// `false` on macOS 15 and earlier where spacer `NSStatusItem`s hide icons to their left.
    public var usesNativeVisibilityControl: Bool {
        MenuBarVisibilityAssertion.shared.isSupported
    }

    public var onOpenSettings: (() -> Void)?

    private var controlStatusItem: NSStatusItem?
    private var hiddenSeparatorItem: NSStatusItem?
    private var alwaysHiddenSeparatorItem: NSStatusItem?

    private static let controlAutosaveName = "com.ming.sabeeer.menubar.control"
    private static let hiddenSepAutosaveName = "com.ming.sabeeer.menubar.separator.hidden"
    private static let alwaysHiddenSepAutosaveName = "com.ming.sabeeer.menubar.separator.alwaysHidden"

    private static let collapsedSpacerLength: CGFloat = 10_000
    private static let expandedSeparatorLength: CGFloat = 12
    private static let compactSeparatorLength: CGFloat = 0

    private enum SpacerDisplayMode {
        case collapsed
        case expandedWithDivider
        case temporarilyRevealed
    }

    private struct PendingMove {
        let itemID: String
        let windowID: CGWindowID
        let ownerPID: pid_t
        let bundleIdentifier: String?
        let ownerName: String
        let displayName: String
        let sourceSection: MenuBarItemSection
        let targetSection: MenuBarItemSection
        let targetIndex: Int?
    }

    private struct TempShownItem {
        let windowID: CGWindowID
        let ownerPID: pid_t
        let returnDestination: MenuBarMoveDestination
    }

    private let floatingPanel = MenuBarFloatingPanelController()
    private var hoverTimer: Timer?
    private var autoCollapseTimer: Timer?
    private var backgroundScanTimer: Timer?
    private var controlMoveDebounceTimer: Timer?
    private var configCancellable: AnyCancellable?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var controlWindowMoveObserver: NSObjectProtocol?
    private var globalClickMonitor: Any?
    private var clockInteractionGuard: MenuBarClockInteractionGuard?
    private var clockReplayTask: Task<Void, Never>?

    private var lastKnownControlPreferredPosition: Double?
    private var pendingMoves: [PendingMove] = []
    private var moveWorkerTask: Task<Void, Never>?
    private var tempShownItem: TempShownItem?

    private var menuBarCmdDragMonitor: Any?
    private var cmdDragTrackTimer: Timer?
    private var isCmdDraggingInMenuBar = false
    private var cmdDragSourceItem: MenuBarStatusItemInfo?
    private var cmdDragSourceSection: MenuBarItemSection?

    private var isStarted = false
    private var refreshTask: Task<Void, Never>?
    private var backgroundScanTask: Task<Void, Never>?
    /// Separate generations: foreground refreshes and background new-item scans must never cancel
    /// each other's results, and background scans must bail if a newer foreground refresh started.
    private var refreshGeneration: UInt64 = 0
    private var backgroundScanGeneration: UInt64 = 0
    /// Completions registered by superseded refreshItems calls; drained once the latest refresh applies.
    private var pendingRefreshCompletions: [() -> Void] = []
    struct HiddenProbeTracker {
        struct State: Equatable {
            var attempts: Int = 0
            var lastAttemptTime: Date = .distantPast
        }

        let maxAttempts: Int
        let minInterval: TimeInterval
        private(set) var statesByPID: [pid_t: State] = [:]

        init(maxAttempts: Int = 5, minInterval: TimeInterval = 4.0) {
            self.maxAttempts = maxAttempts
            self.minInterval = minInterval
        }

        func shouldProbe(pid: pid_t, now: Date, userInitiated: Bool) -> Bool {
            guard !userInitiated, let state = statesByPID[pid] else { return true }
            guard state.attempts < maxAttempts else { return false }
            return now.timeIntervalSince(state.lastAttemptTime) >= minInterval
        }

        mutating func recordCompleted(
            foundPIDs: Set<pid_t>,
            unfoundPIDs: Set<pid_t>,
            now: Date,
            userInitiated: Bool
        ) {
            for pid in foundPIDs {
                statesByPID.removeValue(forKey: pid)
            }
            guard !userInitiated else { return }
            for pid in unfoundPIDs {
                var state = statesByPID[pid] ?? State()
                state.attempts += 1
                state.lastAttemptTime = now
                statesByPID[pid] = state
            }
        }

        mutating func reset(pid: pid_t) {
            statesByPID.removeValue(forKey: pid)
        }

        mutating func resetAll() {
            statesByPID.removeAll()
        }
    }

    struct NoAXReapplyCoalescer {
        let debounceInterval: TimeInterval
        let maxWaitInterval: TimeInterval
        let cooldownInterval: TimeInterval

        private(set) var pendingPIDs: Set<pid_t> = []
        private(set) var handledPIDs: Set<pid_t> = []
        private var firstPendingTime: Date?
        private var lastReapplyTime: Date = .distantPast

        init(
            debounceInterval: TimeInterval = 2.5,
            maxWaitInterval: TimeInterval = 5.0,
            cooldownInterval: TimeInterval = 3.0
        ) {
            self.debounceInterval = debounceInterval
            self.maxWaitInterval = maxWaitInterval
            self.cooldownInterval = cooldownInterval
        }

        /// Records a newly launched hidden app when Accessibility is unavailable.
        /// Returns the coalesced delay (seconds) until a single merged reapply should fire,
        /// or `nil` if this PID was already handled.
        mutating func recordHiddenLaunch(pid: pid_t, now: Date) -> TimeInterval? {
            guard !handledPIDs.contains(pid) else { return nil }
            if firstPendingTime == nil {
                firstPendingTime = now
            }
            pendingPIDs.insert(pid)
            return nextDelay(now: now)
        }

        func nextDelay(now: Date) -> TimeInterval? {
            guard !pendingPIDs.isEmpty, let first = firstPendingTime else { return nil }
            let maxDeadline = first.addingTimeInterval(maxWaitInterval)
            let debounceDeadline = now.addingTimeInterval(debounceInterval)
            let cooldownDeadline = lastReapplyTime.addingTimeInterval(cooldownInterval)
            let target = max(min(debounceDeadline, maxDeadline), cooldownDeadline)
            return max(0, target.timeIntervalSince(now))
        }

        /// Consumes all pending hidden launches if a coalesced reapply is allowed at `now`.
        mutating func consumeIfDue(now: Date) -> Bool {
            guard !pendingPIDs.isEmpty else { return false }
            guard now.timeIntervalSince(lastReapplyTime) >= cooldownInterval else { return false }
            handledPIDs.formUnion(pendingPIDs)
            pendingPIDs.removeAll()
            firstPendingTime = nil
            lastReapplyTime = now
            return true
        }

        mutating func removePID(_ pid: pid_t) {
            pendingPIDs.remove(pid)
            handledPIDs.remove(pid)
            if pendingPIDs.isEmpty {
                firstPendingTime = nil
            }
        }

        mutating func reset() {
            pendingPIDs.removeAll()
            handledPIDs.removeAll()
            firstPendingTime = nil
            lastReapplyTime = .distantPast
        }
    }

    private var hasAppliedInitialVisibility = false
    private var startupDiscoveryTask: Task<Void, Never>?
    private var noAXForceReapplyTask: Task<Void, Never>?
    private var hiddenProbeTracker = HiddenProbeTracker()
    private var noAXReapplyCoalescer = NoAXReapplyCoalescer()
    private var isProbingHiddenApps = false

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
        hasAppliedInitialVisibility = false
        hiddenProbeTracker.resetAll()
        noAXReapplyCoalescer.reset()
        noAXForceReapplyTask?.cancel()
        noAXForceReapplyTask = nil

        setupStatusItems()
        observeConfig()
        observeWorkspace()
        installMenuBarCmdDragMonitor()
        installClockInteractionGuardIfNeeded()

        // Initial placement verification, scan, then apply visibility + multi-pass startup discovery
        // so slow login apps (Electron/WeChat/monitors) and previously-overflowed items are all captured.
        startupDiscoveryTask?.cancel()
        startupDiscoveryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard let self, self.isStarted, !Task.isCancelled else { return }
            if !self.usesNativeVisibilityControl {
                await self.ensureStatusItemsVisibleAndOrdered()
            }
            self.refreshItems(captureSnapshots: true, force: true) { [weak self] in
                guard let self, self.isStarted else { return }
                self.applyVisibilityForCurrentState()
                self.hasAppliedInitialVisibility = true
                self.scheduleStartupFollowUpScans()
            }
        }

        backgroundScanTimer = Timer.scheduledTimer(withTimeInterval: 8.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isExpanded, !self.isReorganizing else { return }
                self.scanForNewItemsIfNeeded()
            }
        }
    }

    private func scheduleStartupFollowUpScans() {
        guard usesNativeVisibilityControl else { return }
        startupDiscoveryTask?.cancel()
        startupDiscoveryTask = Task { @MainActor [weak self] in
            for delayNs: UInt64 in [1_100_000_000, 3_000_000_000, 5_000_000_000] {
                try? await Task.sleep(nanoseconds: delayNs)
                guard let self, self.isStarted, !Task.isCancelled else { return }
                if !self.isExpanded && !self.isReorganizing {
                    self.scanForNewItemsIfNeeded()
                }
            }
        }
    }

    public func stop() {
        guard isStarted else { return }
        isStarted = false

        moveWorkerTask?.cancel()
        moveWorkerTask = nil
        clockReplayTask?.cancel()
        clockReplayTask = nil
        startupDiscoveryTask?.cancel()
        startupDiscoveryTask = nil
        noAXForceReapplyTask?.cancel()
        noAXForceReapplyTask = nil
        refreshTask?.cancel()
        refreshTask = nil
        backgroundScanTask?.cancel()
        backgroundScanTask = nil
        pendingRefreshCompletions.removeAll()
        hiddenProbeTracker.resetAll()
        noAXReapplyCoalescer.reset()
        isProbingHiddenApps = false
        refreshGeneration &+= 1
        backgroundScanGeneration &+= 1
        pendingMoves.removeAll()
        tempShownItem = nil
        isReorganizing = false

        hoverTimer?.invalidate()
        hoverTimer = nil
        autoCollapseTimer?.invalidate()
        autoCollapseTimer = nil
        backgroundScanTimer?.invalidate()
        backgroundScanTimer = nil
        controlMoveDebounceTimer?.invalidate()
        controlMoveDebounceTimer = nil
        configCancellable?.cancel()
        configCancellable = nil
        removeGlobalClickMonitor()
        removeControlWindowMoveObserver()
        removeMenuBarCmdDragMonitor()
        clockInteractionGuard?.stop()
        clockInteractionGuard = nil

        for obs in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        workspaceObservers.removeAll()

        floatingPanel.hide(notify: false)
        isExpanded = false
        isInlineExpanded = false

        // Restore all menu bar icons cleanly on stop/quit
        MenuBarVisibilityAssertion.shared.restoreAll()

        // Preserve saved preferred positions before removeStatusItem (AppKit deletes the key on remove).
        let defaults = UserDefaults.standard
        let savedKeys = [
            Self.preferredPositionKey(for: Self.controlAutosaveName),
            Self.preferredPositionKey(for: Self.hiddenSepAutosaveName),
            Self.preferredPositionKey(for: Self.alwaysHiddenSepAutosaveName),
        ]
        var preservedPositions: [String: Any] = [:]
        for key in savedKeys {
            if let val = defaults.object(forKey: key) {
                preservedPositions[key] = val
            }
        }

        // Remove status items cleanly
        if let ahSep = alwaysHiddenSeparatorItem {
            NSStatusBar.system.removeStatusItem(ahSep)
            alwaysHiddenSeparatorItem = nil
        }
        if let separator = hiddenSeparatorItem {
            NSStatusBar.system.removeStatusItem(separator)
            hiddenSeparatorItem = nil
        }
        if let item = controlStatusItem {
            NSStatusBar.system.removeStatusItem(item)
            controlStatusItem = nil
        }

        for (key, val) in preservedPositions {
            defaults.set(val, forKey: key)
        }
    }

    // MARK: - Preferred Position Helpers

    private static func preferredPositionKey(for autosaveName: String) -> String {
        "NSStatusItem Preferred Position \(autosaveName)"
    }

    private func computeDefaultControlPreferredPosition() -> Double {
        let screenWidth = NSScreen.screens.first?.frame.width ?? NSScreen.main?.frame.width ?? 1440
        let fixedMinX = MenuBarWindowService.fixedRightSystemBoundaryX(excludingWindowNumbers: ownOrganizerWindowIDs)
        let fixedWidth = max(120, screenWidth - fixedMinX)
        let pos = min(max(fixedWidth + 18, 160), screenWidth * 0.35)
        return Double(pos)
    }

    // MARK: - Status Items Setup & Self-Healing

    private func setupStatusItems() {
        let defaults = UserDefaults.standard
        let ctrlKey = Self.preferredPositionKey(for: Self.controlAutosaveName)
        let ctrlPos = (defaults.object(forKey: ctrlKey) as? Double) ?? computeDefaultControlPreferredPosition()
        createControlStatusItem(preferredPosition: ctrlPos)

        if !usesNativeVisibilityControl {
            let sepKey = Self.preferredPositionKey(for: Self.hiddenSepAutosaveName)
            let sepPos = (defaults.object(forKey: sepKey) as? Double) ?? (ctrlPos + 32.0)
            createHiddenSeparatorItem(preferredPosition: sepPos, initialMode: .expandedWithDivider)

            let ahKey = Self.preferredPositionKey(for: Self.alwaysHiddenSepAutosaveName)
            let hasSavedAlwaysHidden = defaults.object(forKey: ahKey) != nil ||
                ConfigStore.shared.config.menuBar.itemAssignments.values.contains(.alwaysHidden)
            if hasSavedAlwaysHidden {
                let ahPos = defaults.object(forKey: ahKey) as? Double
                installAlwaysHiddenSeparatorIfNeeded(preferredPosition: ahPos, initialMode: .collapsed)
            }
        }
    }

    private func createControlStatusItem(preferredPosition: Double? = nil) {
        removeControlWindowMoveObserver()
        if let existing = controlStatusItem {
            NSStatusBar.system.removeStatusItem(existing)
            controlStatusItem = nil
        }

        // Write preferred position AFTER removeStatusItem (AppKit wipes the key on removeStatusItem).
        let ctrlKey = Self.preferredPositionKey(for: Self.controlAutosaveName)
        if let preferredPosition {
            UserDefaults.standard.set(preferredPosition, forKey: ctrlKey)
        }

        let control = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        control.autosaveName = Self.controlAutosaveName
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

        lastKnownControlPreferredPosition = UserDefaults.standard.object(forKey: ctrlKey) as? Double

        if !usesNativeVisibilityControl, let window = control.button?.window {
            controlWindowMoveObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didMoveNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.scheduleControlMoveCheck()
                }
            }
        }
    }

    private func createHiddenSeparatorItem(preferredPosition: Double? = nil, initialMode: SpacerDisplayMode) {
        if let existing = hiddenSeparatorItem {
            NSStatusBar.system.removeStatusItem(existing)
            hiddenSeparatorItem = nil
        }
        // Write preferred position AFTER removeStatusItem (AppKit wipes the key on removeStatusItem).
        let sepKey = Self.preferredPositionKey(for: Self.hiddenSepAutosaveName)
        if let preferredPosition {
            UserDefaults.standard.set(preferredPosition, forKey: sepKey)
        }
        let separator = NSStatusBar.system.statusItem(withLength: Self.expandedSeparatorLength)
        separator.autosaveName = Self.hiddenSepAutosaveName
        if let button = separator.button {
            button.isEnabled = false
            button.setAccessibilityLabel("SabeeerSpacer")
            button.setAccessibilityIdentifier("SabeeerSpacer")
        }
        hiddenSeparatorItem = separator
        applySpacerMode(initialMode, to: separator, isAlwaysHidden: false)
    }

    private func installAlwaysHiddenSeparatorIfNeeded(
        preferredPosition: Double?,
        initialMode: SpacerDisplayMode
    ) {
        if let existing = alwaysHiddenSeparatorItem {
            applySpacerMode(initialMode, to: existing, isAlwaysHidden: true)
            return
        }
        let ahKey = Self.preferredPositionKey(for: Self.alwaysHiddenSepAutosaveName)
        if let preferredPosition {
            UserDefaults.standard.set(preferredPosition, forKey: ahKey)
        }
        let sep = NSStatusBar.system.statusItem(withLength: Self.expandedSeparatorLength)
        sep.autosaveName = Self.alwaysHiddenSepAutosaveName
        if let button = sep.button {
            button.isEnabled = false
            button.setAccessibilityLabel("SabeeerAlwaysHiddenSpacer")
            button.setAccessibilityIdentifier("SabeeerAlwaysHiddenSpacer")
        }
        alwaysHiddenSeparatorItem = sep
        applySpacerMode(initialMode, to: sep, isAlwaysHidden: true)
    }

    private func removeAlwaysHiddenSeparator() {
        if let sep = alwaysHiddenSeparatorItem {
            NSStatusBar.system.removeStatusItem(sep)
            alwaysHiddenSeparatorItem = nil
        }
        UserDefaults.standard.removeObject(forKey: Self.preferredPositionKey(for: Self.alwaysHiddenSepAutosaveName))
    }

    private func removeControlWindowMoveObserver() {
        if let controlWindowMoveObserver {
            NotificationCenter.default.removeObserver(controlWindowMoveObserver)
            self.controlWindowMoveObserver = nil
        }
    }

    private func recreateHiddenSeparator(atPreferredPosition pos: Double, initialMode: SpacerDisplayMode) {
        createHiddenSeparatorItem(preferredPosition: pos, initialMode: initialMode)
    }

    /// Ensures `controlStatusItem` is visible on-screen on the right side of the menu bar
    /// and `hiddenSeparatorItem` sits immediately to its left (auto-rescues upgrades from older layouts).
    private func ensureStatusItemsVisibleAndOrdered() async {
        guard !usesNativeVisibilityControl else { return }

        let screenWidth = NSScreen.screens.first?.frame.width ?? NSScreen.main?.frame.width ?? 1440
        let leftSafe = MenuBarWindowService.menuBarLeftBoundaryX()

        let ctrlFrame = organizerControlFrameInQuartz()
        let ctrlWid = controlStatusItem?.button?.window.flatMap { CGWindowID(exactly: $0.windowNumber) }
        let ctrlOnScreen = ctrlWid.map { MenuBarWindowService.isWindowOnScreen($0) } ?? false

        if ctrlFrame == nil || !ctrlOnScreen || (ctrlFrame?.minX ?? -1) < leftSafe - 4 {
            let defaultPos = computeDefaultControlPreferredPosition()
            createControlStatusItem(preferredPosition: defaultPos)
            createHiddenSeparatorItem(preferredPosition: defaultPos + 32.0, initialMode: .expandedWithDivider)
            try? await Task.sleep(nanoseconds: 220_000_000)
        }

        if let cf = organizerControlFrameInQuartz(), let sf = hiddenSeparatorFrameInQuartz() {
            // Only fix ordering if hiddenSeparatorItem ended up to the RIGHT of controlStatusItem
            // (which would hide the control dot itself); allow the control dot to sit anywhere in alwaysShow.
            if sf.maxX > cf.minX + 6 {
                let targetSepPos = Double(max(0, screenWidth - cf.midX))
                recreateHiddenSeparator(atPreferredPosition: targetSepPos, initialMode: .expandedWithDivider)
                try? await Task.sleep(nanoseconds: 160_000_000)
            }
        }

        if let ahFrame = alwaysHiddenSeparatorFrameInQuartz(),
           let sepFrame = hiddenSeparatorFrameInQuartz(),
           ahFrame.midX >= sepFrame.midX {
            removeAlwaysHiddenSeparator()
        }
    }

    /// Resets the organizer control icon and divider back to a guaranteed visible right-hand menu bar slot.
    public func resetOrganizerPositions() {
        guard isStarted, !usesNativeVisibilityControl else { return }
        let defaultPos = computeDefaultControlPreferredPosition()
        createControlStatusItem(preferredPosition: defaultPos)
        createHiddenSeparatorItem(preferredPosition: defaultPos + 32.0, initialMode: .expandedWithDivider)

        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard let self, self.isStarted else { return }
            self.refreshItems(captureSnapshots: false, force: true)
            self.applyVisibilityForCurrentState()
            self.lastStatusMessage = "已将菜单栏收纳图标重置到右侧可见区域。"
        }
    }

    private func scheduleControlMoveCheck() {
        guard !isReorganizing, isStarted, !usesNativeVisibilityControl else { return }
        controlMoveDebounceTimer?.invalidate()
        controlMoveDebounceTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.reconcileSeparatorAfterControlMove()
            }
        }
    }

    private func reconcileSeparatorAfterControlMove() {
        guard !isReorganizing, isStarted, !usesNativeVisibilityControl else { return }
        guard let cf = organizerControlFrameInQuartz(), let sf = hiddenSeparatorFrameInQuartz() else { return }

        // Allow the user to freely ⌘-drag the control dot (●) anywhere rightward among visible icons
        // without pulling the hidden separator along and swallowing icons.
        // Only intervene if ● was dragged LEFT of the hidden separator (which would hide ● itself).
        let wrongSide = sf.maxX > cf.minX + 6
        guard wrongSide else {
            syncLastKnownControlPosition()
            return
        }

        syncLastKnownControlPosition()
        let screenWidth = NSScreen.screens.first?.frame.width ?? NSScreen.main?.frame.width ?? 1440
        let targetSepPos = Double(max(0, screenWidth - cf.midX))
        let mode: SpacerDisplayMode = isInlineExpanded ? .expandedWithDivider : .collapsed
        recreateHiddenSeparator(atPreferredPosition: targetSepPos, initialMode: mode)

        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 160_000_000)
            self?.refreshItems(captureSnapshots: false)
        }
    }

    private func applySpacerMode(_ mode: SpacerDisplayMode) {
        if let separator = hiddenSeparatorItem {
            applySpacerMode(mode, to: separator, isAlwaysHidden: false)
        }
    }

    private func applyAlwaysHiddenSpacerMode(_ mode: SpacerDisplayMode) {
        if let separator = alwaysHiddenSeparatorItem {
            applySpacerMode(mode, to: separator, isAlwaysHidden: true)
        }
    }

    private func applySpacerMode(_ mode: SpacerDisplayMode, to separator: NSStatusItem, isAlwaysHidden: Bool) {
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
                button.image = Self.makeSeparatorDividerImage(doubleLine: isAlwaysHidden)
                button.title = ""
                button.toolTip = isAlwaysHidden
                    ? "永久隐藏分隔线：左侧图标始终隐藏"
                    : "分隔线：按住 ⌘ 将图标拖到左侧隐藏，拖到右侧常显"
                button.isEnabled = false
            }
        case .temporarilyRevealed:
            separator.length = Self.compactSeparatorLength
            if let button = separator.button {
                button.image = nil
                button.title = ""
                button.toolTip = nil
                button.isEnabled = false
            }
        }
    }

    private static func makeSeparatorDividerImage(doubleLine: Bool = false) -> NSImage {
        let size = NSSize(width: 10, height: 18)
        let img = NSImage(size: size)
        img.lockFocus()
        NSColor.labelColor.withAlphaComponent(0.42).setFill()
        if doubleLine {
            NSBezierPath(roundedRect: NSRect(x: 3.0, y: 3, width: 1.0, height: 12), xRadius: 0.5, yRadius: 0.5).fill()
            NSBezierPath(roundedRect: NSRect(x: 6.0, y: 3, width: 1.0, height: 12), xRadius: 0.5, yRadius: 0.5).fill()
        } else {
            NSBezierPath(roundedRect: NSRect(x: 4.5, y: 3, width: 1.0, height: 12), xRadius: 0.5, yRadius: 0.5).fill()
        }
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
        let launchObs = nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let launchedPID = app?.processIdentifier
            let launchedBundleID = app?.bundleIdentifier
            Task { @MainActor [weak self] in
                guard let self, self.isStarted else { return }
                if let launchedPID {
                    self.hiddenProbeTracker.reset(pid: launchedPID)
                }
                // Immediately refresh the native visibility allowlist so newly launched non-hidden
                // apps are never suppressed while creating their NSStatusItem.
                if self.usesNativeVisibilityControl, self.hasAppliedInitialVisibility, !self.isReorganizing {
                    self.applyVisibilityForCurrentState()
                }
                // Without Accessibility permission, AX cannot observe late-launching hidden apps;
                // coalesce concurrent launches into a single debounced/cooldown-guarded reapply.
                if self.usesNativeVisibilityControl,
                   !MenuBarWindowService.isAccessibilityTrusted,
                   let launchedPID,
                   let launchedBundleID, !launchedBundleID.isEmpty {
                    let plan = Self.computeNativeVisibilityPlan(
                        runningBundleIDs: self.currentRunningBundleIDs(),
                        managedItems: self.managedItems,
                        savedAssignments: ConfigStore.shared.config.menuBar.itemAssignments,
                        inlineExpanded: self.isInlineExpanded
                    )
                    if plan.hiddenBundleIDs.contains(launchedBundleID) {
                        self.scheduleCoalescedNoAXForceReapply(for: launchedPID)
                    }
                    return
                }
                for delayNs: UInt64 in [1_000_000_000, 2_500_000_000] {
                    try? await Task.sleep(nanoseconds: delayNs)
                    guard self.isStarted else { return }
                    self.scanForNewItemsIfNeeded()
                }
            }
        }
        let termObs = nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let terminatedPID = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            Task { @MainActor [weak self] in
                if let terminatedPID {
                    self?.hiddenProbeTracker.reset(pid: terminatedPID)
                    self?.noAXReapplyCoalescer.removePID(terminatedPID)
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
                self?.refreshItems(captureSnapshots: false)
            }
        }
        workspaceObservers = [launchObs, termObs]
    }

    private func scheduleCoalescedNoAXForceReapply(for pid: pid_t) {
        guard let delay = noAXReapplyCoalescer.recordHiddenLaunch(pid: pid, now: Date()) else {
            return
        }
        noAXForceReapplyTask?.cancel()
        noAXForceReapplyTask = Task { @MainActor [weak self] in
            let delayNs = UInt64(max(0, delay) * 1_000_000_000)
            if delayNs > 0 {
                try? await Task.sleep(nanoseconds: delayNs)
            }
            guard let self, self.isStarted, !Task.isCancelled else { return }
            self.noAXForceReapplyTask = nil
            guard self.usesNativeVisibilityControl,
                  self.hasAppliedInitialVisibility,
                  !self.isReorganizing,
                  !MenuBarWindowService.isAccessibilityTrusted
            else { return }
            let now = Date()
            guard self.noAXReapplyCoalescer.consumeIfDue(now: now) else {
                if let remaining = self.noAXReapplyCoalescer.nextDelay(now: now), remaining > 0 {
                    self.rescheduleCoalescedNoAXForceReapply(after: remaining)
                }
                return
            }
            let plan = Self.computeNativeVisibilityPlan(
                runningBundleIDs: self.currentRunningBundleIDs(),
                managedItems: self.managedItems,
                savedAssignments: ConfigStore.shared.config.menuBar.itemAssignments,
                inlineExpanded: self.isInlineExpanded
            )
            if !plan.hiddenBundleIDs.isEmpty {
                self.applyVisibilityForCurrentState(forceReapply: true)
            }
        }
    }

    private func rescheduleCoalescedNoAXForceReapply(after delay: TimeInterval) {
        noAXForceReapplyTask?.cancel()
        noAXForceReapplyTask = Task { @MainActor [weak self] in
            let delayNs = UInt64(max(0, delay) * 1_000_000_000)
            if delayNs > 0 {
                try? await Task.sleep(nanoseconds: delayNs)
            }
            guard let self, self.isStarted, !Task.isCancelled else { return }
            self.noAXForceReapplyTask = nil
            guard self.usesNativeVisibilityControl,
                  self.hasAppliedInitialVisibility,
                  !self.isReorganizing,
                  !MenuBarWindowService.isAccessibilityTrusted
            else { return }
            guard self.noAXReapplyCoalescer.consumeIfDue(now: Date()) else { return }
            let plan = Self.computeNativeVisibilityPlan(
                runningBundleIDs: self.currentRunningBundleIDs(),
                managedItems: self.managedItems,
                savedAssignments: ConfigStore.shared.config.menuBar.itemAssignments,
                inlineExpanded: self.isInlineExpanded
            )
            if !plan.hiddenBundleIDs.isEmpty {
                self.applyVisibilityForCurrentState(forceReapply: true)
            }
        }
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
        refreshItems(captureSnapshots: true, force: true, userInitiated: true)
    }

    @objc private func menuOpenSettings() {
        onOpenSettings?()
    }

    private func handleControlHoverChanged(_ hovering: Bool) {
        hoverTimer?.invalidate()
        hoverTimer = nil

        guard ConfigStore.shared.config.menuBar.expandOnHover else { return }
        if hovering && !isExpanded && !isReorganizing {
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
    /// used on macOS 15 so users can also comfortably ⌘+drag icons across the divider.
    public func toggleInlineExpand() {
        guard isStarted, !isReorganizing else { return }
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

        if let temp = tempShownItem {
            tempShownItem = nil
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isReorganizing = true
                _ = await MenuBarItemMover.shared.move(
                    windowID: temp.windowID,
                    ownerPID: temp.ownerPID,
                    to: temp.returnDestination
                )
                self.syncLastKnownControlPosition()
                self.isReorganizing = false
                self.applyVisibilityForCurrentState()
                self.refreshItems(captureSnapshots: false, force: true)
            }
            return
        }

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

    /// Computes which bundle identifiers should currently be hidden vs allowed on macOS 26/27.
    ///
    /// Using an inverted-blocklist (allowing all running apps EXCEPT bundles explicitly assigned to
    /// `.hidden` when collapsed or `.alwaysHidden`) ensures:
    /// 1. Saved `.alwaysShow` apps (e.g. WeChat, Input Method, Weather) stay allowed even before their
    ///    `NSStatusItem` finishes initializing at login.
    /// 2. Brand-new or previously-overflowed apps are never pre-emptively suppressed (`kAXErrorNoValue`)
    ///    before Sabeeer can discover their `AXExtrasMenuBar`.
    nonisolated static func computeNativeVisibilityPlan(
        runningBundleIDs: Set<String>,
        managedItems: [MenuBarStatusItemInfo],
        savedAssignments: [String: MenuBarItemSection],
        inlineExpanded: Bool,
        extraAllowedBundleIDs: Set<String> = []
    ) -> (hiddenBundleIDs: Set<String>, allowedBundleIDs: [String]?) {
        func isSectionVisible(_ section: MenuBarItemSection) -> Bool {
            switch section {
            case .alwaysShow:
                return true
            case .hidden:
                return inlineExpanded
            case .alwaysHidden:
                return false
            }
        }

        var hiddenBundles = Set<String>()
        var managedByBundle: [String: [MenuBarStatusItemInfo]] = [:]
        for item in managedItems {
            guard let bid = item.bundleIdentifier, !bid.isEmpty else { continue }
            managedByBundle[bid, default: []].append(item)
        }

        for (bid, items) in managedByBundle {
            let anyVisible = items.contains { isSectionVisible($0.section) }
            if !anyVisible {
                hiddenBundles.insert(bid)
            }
        }

        // Group saved assignments by bundle prefix, prioritizing indexed keys (`::item0`) over
        // legacy title-based keys (`:: 2`, `::夜间局部多云`) so stale legacy entries never hide an
        // app whose current indexed assignment is `.alwaysShow`.
        var indexedSectionsByBundle: [String: [MenuBarItemSection]] = [:]
        var legacySectionsByBundle: [String: Set<MenuBarItemSection>] = [:]
        for (key, section) in savedAssignments {
            let prefix = extractItemPrefix(key)
            guard !prefix.isEmpty, managedByBundle[prefix] == nil else { continue }
            if isIndexedID(key) {
                indexedSectionsByBundle[prefix, default: []].append(section)
            } else {
                legacySectionsByBundle[prefix, default: []].insert(section)
            }
        }

        for bid in runningBundleIDs where !bid.isEmpty && managedByBundle[bid] == nil {
            if let indexed = indexedSectionsByBundle[bid], !indexed.isEmpty {
                let anyVisible = indexed.contains { isSectionVisible($0) }
                if !anyVisible {
                    hiddenBundles.insert(bid)
                }
            } else if let legacy = legacySectionsByBundle[bid], legacy.count == 1, let only = legacy.first {
                if !isSectionVisible(only) {
                    hiddenBundles.insert(bid)
                }
            }
        }

        let cleanExtra = Set(extraAllowedBundleIDs.filter { !$0.isEmpty })
        hiddenBundles.subtract(cleanExtra)
        hiddenBundles.remove(MacSaberConstants.appBundleID)

        if inlineExpanded && hiddenBundles.isEmpty && cleanExtra.isEmpty {
            return (hiddenBundles, nil)
        }

        var allowed = runningBundleIDs.filter { !$0.isEmpty }
        // Also keep any managed `.alwaysShow` bundle IDs in the allowlist even if NSWorkspace hasn't reported them yet.
        for (bid, items) in managedByBundle where items.contains(where: { isSectionVisible($0.section) }) {
            allowed.insert(bid)
        }
        for (bid, sections) in indexedSectionsByBundle where sections.contains(where: { isSectionVisible($0) }) {
            allowed.insert(bid)
        }
        allowed.subtract(hiddenBundles)
        allowed.formUnion(cleanExtra)
        allowed.insert(MacSaberConstants.appBundleID)
        return (hiddenBundles, Array(allowed).sorted())
    }

    /// Returns `true` when an un-probed AX scan directly observes a newly appeared status item
    /// whose bundle should currently be hidden — meaning the already-active `MBAssessmentModeAssertion`
    /// did not retroactively suppress the late-launching app and must be re-activated even if the
    /// computed `allowedBundleIDs` set is unchanged.
    nonisolated static func shouldForceReapplyNativeVisibility(
        previousManaged: [MenuBarStatusItemInfo],
        directScanned: [MenuBarStatusItemInfo],
        updatedManaged: [MenuBarStatusItemInfo],
        hiddenBundleIDs: Set<String>
    ) -> Bool {
        guard !hiddenBundleIDs.isEmpty, !directScanned.isEmpty else { return false }

        struct ItemInstance: Hashable {
            let id: String
            let ownerPID: pid_t
        }

        let previousInstances = Set(previousManaged.map { ItemInstance(id: $0.id, ownerPID: $0.ownerPID) })
        let updatedByInstance = Dictionary(
            updatedManaged.map { (ItemInstance(id: $0.id, ownerPID: $0.ownerPID), $0) },
            uniquingKeysWith: { first, _ in first }
        )

        for item in directScanned where !item.isSystemFixed {
            let instance = ItemInstance(id: item.id, ownerPID: item.ownerPID)
            guard !previousInstances.contains(instance) else { continue }
            guard let resolved = updatedByInstance[instance],
                  let bid = resolved.bundleIdentifier,
                  !bid.isEmpty,
                  hiddenBundleIDs.contains(bid)
            else { continue }
            return true
        }
        return false
    }

    private func currentRunningBundleIDs() -> Set<String> {
        Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier).filter { !$0.isEmpty })
    }

    /// Applies icon visibility based on current expanded/collapsed state:
    /// - macOS 26/27: native `MenuBarVisibilityAssertion`
    /// - macOS 15 and earlier: spacer `NSStatusItem` lengths
    private func applyVisibilityForCurrentState(
        temporarilyAllowing extraBundleID: String? = nil,
        extraAllowedBundleIDs: Set<String> = [],
        forceReapply: Bool = false
    ) {
        var extra = extraAllowedBundleIDs
        if let extraBundleID, !extraBundleID.isEmpty {
            extra.insert(extraBundleID)
        }
        guard usesNativeVisibilityControl else {
            if !extra.isEmpty {
                applySpacerMode(.temporarilyRevealed)
            } else if isInlineExpanded {
                applySpacerMode(.expandedWithDivider)
            } else {
                applySpacerMode(.collapsed)
            }
            // Always keep alwaysHidden items collapsed during normal expand/collapse.
            applyAlwaysHiddenSpacerMode(.collapsed)
            return
        }

        if clockInteractionGuard?.isSuspended == true {
            return
        }

        let plan = Self.computeNativeVisibilityPlan(
            runningBundleIDs: currentRunningBundleIDs(),
            managedItems: managedItems,
            savedAssignments: ConfigStore.shared.config.menuBar.itemAssignments,
            inlineExpanded: isInlineExpanded,
            extraAllowedBundleIDs: extra
        )
        if let allowed = plan.allowedBundleIDs {
            MenuBarVisibilityAssertion.shared.apply(
                allowedBundleIdentifiers: allowed,
                forceReapply: forceReapply
            )
        } else {
            MenuBarVisibilityAssertion.shared.restoreAll()
        }
    }

    @discardableResult
    private func applyVisibilityForCurrentStateAsync(
        extraAllowedBundleIDs: Set<String> = [],
        forceReapply: Bool = false
    ) async -> Bool {
        guard usesNativeVisibilityControl else {
            applyVisibilityForCurrentState(extraAllowedBundleIDs: extraAllowedBundleIDs)
            return true
        }
        if clockInteractionGuard?.isSuspended == true {
            return true
        }
        let plan = Self.computeNativeVisibilityPlan(
            runningBundleIDs: currentRunningBundleIDs(),
            managedItems: managedItems,
            savedAssignments: ConfigStore.shared.config.menuBar.itemAssignments,
            inlineExpanded: isInlineExpanded,
            extraAllowedBundleIDs: extraAllowedBundleIDs
        )
        if let allowed = plan.allowedBundleIDs {
            return await MenuBarVisibilityAssertion.shared.applyAsync(
                allowedBundleIdentifiers: allowed,
                forceReapply: forceReapply
            )
        } else {
            MenuBarVisibilityAssertion.shared.restoreAll()
            return true
        }
    }

    nonisolated static func needsNativeAssertionRecovery(
        allowedBundleIDs: [String]?,
        isAssertionActive: Bool
    ) -> Bool {
        allowedBundleIDs != nil && !isAssertionActive
    }

    /// Ensures any newly-started non-hidden running apps are included in the active visibility assertion
    /// before scanning AX, so MenuBarAgent exposes their `AXExtrasMenuBar` immediately.
    /// Also retries activation if an earlier boot-time activation failed (`!isActive`).
    private func syncAllowedNonHiddenRunningAppsIfNeeded() async {
        guard usesNativeVisibilityControl,
              hasAppliedInitialVisibility,
              clockInteractionGuard?.isSuspended != true
        else { return }

        let plan = Self.computeNativeVisibilityPlan(
            runningBundleIDs: currentRunningBundleIDs(),
            managedItems: managedItems,
            savedAssignments: ConfigStore.shared.config.menuBar.itemAssignments,
            inlineExpanded: isInlineExpanded
        )
        guard let targetAllowed = plan.allowedBundleIDs else { return }

        if Self.needsNativeAssertionRecovery(
            allowedBundleIDs: targetAllowed,
            isAssertionActive: MenuBarVisibilityAssertion.shared.isActive
        ) {
            _ = await MenuBarVisibilityAssertion.shared.applyAsync(allowedBundleIdentifiers: targetAllowed)
            return
        }

        if let currentAllowed = MenuBarVisibilityAssertion.shared.currentAllowedBundleIDs,
           !Set(targetAllowed).isSubset(of: currentAllowed) {
            _ = await MenuBarVisibilityAssertion.shared.applyAsync(allowedBundleIdentifiers: targetAllowed)
        }
    }

    /// Performs a zero-flicker (`0ms`) micro-probe for running apps that are assigned to `.hidden` or
    /// `.alwaysHidden` in `itemAssignments` but started while excluded by `MBAssessmentModeAssertion`
    /// (which causes macOS 26/27 `MenuBarAgent` to withhold `kAXExtrasMenuBarAttribute` until allowed once).
    /// Once allowed for a single IPC turn, `AXExtrasMenuBar` stays populated even after immediate re-hiding.
    private func probeSuppressedHiddenAppsIfNeeded(
        alreadyScanned: [MenuBarStatusItemInfo],
        excludedFrames: [CGRect],
        userInitiated: Bool
    ) async -> [MenuBarStatusItemInfo] {
        guard usesNativeVisibilityControl,
              isStarted,
              !isReorganizing,
              !isProbingHiddenApps,
              MenuBarVisibilityAssertion.shared.isActive,
              MenuBarWindowService.isAccessibilityTrusted
        else { return [] }

        let plan = Self.computeNativeVisibilityPlan(
            runningBundleIDs: currentRunningBundleIDs(),
            managedItems: managedItems,
            savedAssignments: ConfigStore.shared.config.menuBar.itemAssignments,
            inlineExpanded: isInlineExpanded
        )
        guard !plan.hiddenBundleIDs.isEmpty else { return [] }

        let runningApps = NSWorkspace.shared.runningApplications
        let runningPIDs = Set(runningApps.map(\.processIdentifier))
        let liveManaged = managedItems.filter { runningPIDs.contains($0.ownerPID) }
        let knownPIDs = Set(alreadyScanned.map(\.ownerPID)).union(liveManaged.map(\.ownerPID))
        let knownBundles = Set(alreadyScanned.compactMap(\.bundleIdentifier)).union(liveManaged.compactMap(\.bundleIdentifier))

        let now = Date()
        var candidatePIDs = Set<pid_t>()
        var candidateBundles = Set<String>()
        for app in runningApps {
            let pid = app.processIdentifier
            guard let bid = app.bundleIdentifier,
                  !bid.isEmpty,
                  bid != MacSaberConstants.appBundleID,
                  plan.hiddenBundleIDs.contains(bid),
                  !knownPIDs.contains(pid),
                  !knownBundles.contains(bid)
            else { continue }

            guard hiddenProbeTracker.shouldProbe(pid: pid, now: now, userInitiated: userInitiated) else {
                continue
            }
            candidatePIDs.insert(pid)
            candidateBundles.insert(bid)
        }

        guard !candidatePIDs.isEmpty, !candidateBundles.isEmpty else { return [] }

        isProbingHiddenApps = true
        defer {
            isProbingHiddenApps = false
            if isStarted {
                applyVisibilityForCurrentState()
            }
        }

        let activated = await applyVisibilityForCurrentStateAsync(extraAllowedBundleIDs: candidateBundles)
        guard activated, !Task.isCancelled else { return [] }

        var discovered = await MenuBarWindowService.scanMenuBarItemsForPIDsAsync(
            candidatePIDs,
            excludingFrames: excludedFrames
        )
        let foundPIDs = Set(discovered.map(\.ownerPID))
        var remainingPIDs = candidatePIDs.subtracting(foundPIDs)
        if !remainingPIDs.isEmpty && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 25_000_000)
            if !Task.isCancelled {
                let secondPass = await MenuBarWindowService.scanMenuBarItemsForPIDsAsync(
                    remainingPIDs,
                    excludingFrames: excludedFrames
                )
                discovered.append(contentsOf: secondPass)
                remainingPIDs.subtract(secondPass.map(\.ownerPID))
            }
        }

        if !Task.isCancelled {
            hiddenProbeTracker.recordCompleted(
                foundPIDs: Set(discovered.map(\.ownerPID)),
                unfoundPIDs: remainingPIDs,
                now: Date(),
                userInitiated: userInitiated
            )
        }
        return discovered
    }

    private static func mergeScannedItems(
        base: [MenuBarStatusItemInfo],
        additional: [MenuBarStatusItemInfo]
    ) -> [MenuBarStatusItemInfo] {
        guard !additional.isEmpty else { return base }
        var byID: [String: MenuBarStatusItemInfo] = [:]
        var ordered: [MenuBarStatusItemInfo] = []
        for item in base {
            byID[item.id] = item
            ordered.append(item)
        }
        for item in additional where byID[item.id] == nil {
            byID[item.id] = item
            ordered.append(item)
        }
        ordered.sort { lhs, rhs in
            if abs(lhs.frame.minX - rhs.frame.minX) > 0.5 {
                return lhs.frame.minX < rhs.frame.minX
            }
            if lhs.ownerPID != rhs.ownerPID { return lhs.ownerPID < rhs.ownerPID }
            return lhs.id < rhs.id
        }
        return ordered
    }

    private func expandBelowPanel() {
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
            onPromoteItem: { [weak self] item, dropScreenPoint in
                self?.promoteItemFromFloatingPanel(item, droppedAt: dropScreenPoint)
            },
            onOpenSettings: { [weak self] in
                self?.collapse()
                self?.onOpenSettings?()
            }
        )

        // Refresh asynchronously in the background so opening the panel is instantaneous
        refreshItems(captureSnapshots: false, userInitiated: true) { [weak self] in
            self?.refreshFloatingPanelIfVisible()
        }
    }

    private func refreshFloatingPanelIfVisible() {
        guard floatingPanel.isVisible else { return }
        let hiddenItems = managedItems.filter { $0.section == .hidden }
        let anchorRect = controlStatusItem?.button?.window?.frame
        let iconSize = ConfigStore.shared.config.menuBar.panelIconSize
        floatingPanel.updateItems(hiddenItems, anchorRect: anchorRect, iconSize: iconSize)
    }

    private func promoteItemFromFloatingPanel(_ item: MenuBarStatusItemInfo, droppedAt dropAppKitPoint: NSPoint) {
        if usesNativeVisibilityControl {
            moveItem(item, to: .alwaysShow)
            refreshFloatingPanelIfVisible()
            return
        }

        guard item.windowID > 0,
              MenuBarWindowService.isAccessibilityTrusted,
              let sepWID = hiddenSeparatorWindowID
        else { return }

        // If user dropped near a specific slot in the visible alwaysShow section, place it right there.
        let dropQuartz = appKitToQuartzPoint(dropAppKitPoint)
        let liveAll = scanLiveItems()
        let rightSiblings = liveAll
            .filter { !$0.isSystemFixed && $0.windowID > 0 && $0.windowID != item.windowID && currentSectionOf(frame: $0.frame) == .alwaysShow }
            .sorted { $0.frame.minX < $1.frame.minX }

        let boundaryDest: MenuBarMoveDestination = .rightOfWindow(sepWID)
        let targetDest: MenuBarMoveDestination
        if dropQuartz.y <= 80, !rightSiblings.isEmpty {
            if let anchor = rightSiblings.first(where: { dropQuartz.x < $0.frame.midX }) {
                targetDest = (anchor.windowID == rightSiblings[0].windowID)
                    ? boundaryDest
                    : .leftOfWindow(anchor.windowID)
            } else {
                targetDest = .rightOfWindow(rightSiblings.last!.windowID)
            }
        } else {
            targetDest = boundaryDest
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isReorganizing = true
            var ok = await MenuBarItemMover.shared.move(
                windowID: item.windowID,
                ownerPID: item.ownerPID,
                to: targetDest
            )
            if !ok, targetDest.targetWindowID != sepWID {
                ok = await MenuBarItemMover.shared.move(
                    windowID: item.windowID,
                    ownerPID: item.ownerPID,
                    to: boundaryDest
                )
            }
            self.syncLastKnownControlPosition()
            self.isReorganizing = false
            self.refreshItems(captureSnapshots: false, force: true) { [weak self] in
                self?.refreshFloatingPanelIfVisible()
            }
        }
    }

    // MARK: - Native Menu Bar ⌘ + Drag Into Organizer Icon / Floating Panel

    private func installMenuBarCmdDragMonitor() {
        removeMenuBarCmdDragMonitor()
        menuBarCmdDragMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            // Fast-path reject normal clicks without allocating a Task when Command is not held
            MainActor.assumeIsolated {
                guard let self, self.isStarted, !self.isReorganizing else { return }
                if event.type == .leftMouseDown {
                    guard event.modifierFlags.contains(.command) else { return }
                    self.handleGlobalLeftMouseDown(event)
                } else if event.type == .leftMouseUp, self.isCmdDraggingInMenuBar {
                    self.finishMenuBarCmdDrag(at: NSEvent.mouseLocation)
                }
            }
        }
    }

    private func removeMenuBarCmdDragMonitor() {
        if let menuBarCmdDragMonitor {
            NSEvent.removeMonitor(menuBarCmdDragMonitor)
            self.menuBarCmdDragMonitor = nil
        }
        cmdDragTrackTimer?.invalidate()
        cmdDragTrackTimer = nil
        isCmdDraggingInMenuBar = false
        cmdDragSourceItem = nil
        cmdDragSourceSection = nil
        floatingPanel.setDropHighlighted(false)
    }

    private func appKitToQuartzPoint(_ pt: NSPoint) -> CGPoint {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 0
        return CGPoint(x: pt.x, y: primaryHeight - pt.y)
    }

    private func handleGlobalLeftMouseDown(_ event: NSEvent) {
        guard event.modifierFlags.contains(.command) else { return }
        let mouseAppKit = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouseAppKit) }) ?? NSScreen.main
        guard let screen, mouseAppKit.y >= screen.frame.maxY - 40 else { return }

        let quartzPt = appKitToQuartzPoint(mouseAppKit)
        let live = scanLiveItems()
        let hitItem = live.first { !$0.isSystemFixed && $0.isOnScreen && $0.frame.insetBy(dx: -4, dy: -4).contains(quartzPt) }

        isCmdDraggingInMenuBar = true
        cmdDragSourceItem = hitItem
        cmdDragSourceSection = hitItem.map { currentSectionOf(frame: $0.frame) }

        // Pause auto-collapse while user is actively ⌘-dragging in the menu bar.
        autoCollapseTimer?.invalidate()
        autoCollapseTimer = nil

        cmdDragTrackTimer?.invalidate()
        cmdDragTrackTimer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pollActiveMenuBarCmdDrag()
            }
        }
    }

    private func isOverOrganizerDropZone(_ appKitPoint: NSPoint) -> Bool {
        if let panelRect = floatingPanel.contentScreenFrame,
           panelRect.insetBy(dx: -16, dy: -16).contains(appKitPoint) {
            return true
        }
        if let ctrlRect = controlStatusItem?.button?.window?.frame,
           ctrlRect.insetBy(dx: -10, dy: -10).contains(appKitPoint) {
            return true
        }
        return false
    }

    private func pollActiveMenuBarCmdDrag() {
        guard isCmdDraggingInMenuBar else {
            cmdDragTrackTimer?.invalidate()
            cmdDragTrackTimer = nil
            return
        }
        let mouseLoc = NSEvent.mouseLocation
        if floatingPanel.isVisible, cmdDragSourceItem != nil {
            floatingPanel.setDropHighlighted(isOverOrganizerDropZone(mouseLoc))
        }
        // Fallback release detection in case macOS's modal status-bar drag loop swallows leftMouseUp.
        if (NSEvent.pressedMouseButtons & 1) == 0 {
            finishMenuBarCmdDrag(at: mouseLoc)
        }
    }

    private func finishMenuBarCmdDrag(at dropAppKitPoint: NSPoint) {
        guard isCmdDraggingInMenuBar else { return }
        isCmdDraggingInMenuBar = false
        cmdDragTrackTimer?.invalidate()
        cmdDragTrackTimer = nil
        floatingPanel.setDropHighlighted(false)

        let sourceItem = cmdDragSourceItem
        let sourceSection = cmdDragSourceSection
        cmdDragSourceItem = nil
        cmdDragSourceSection = nil

        let droppedOnOrganizerOrPanel = isOverOrganizerDropZone(dropAppKitPoint)

        Task { @MainActor [weak self] in
            // Wait briefly for macOS WindowServer to settle the native ⌘-drag drop (and any snap-back).
            let settleNs: UInt64 = droppedOnOrganizerOrPanel ? 180_000_000 : 100_000_000
            try? await Task.sleep(nanoseconds: settleNs)
            guard let self, self.isStarted, !self.isReorganizing else { return }

            if self.usesNativeVisibilityControl {
                if let sourceItem, droppedOnOrganizerOrPanel, sourceItem.section != .hidden {
                    self.moveItem(sourceItem, to: .hidden)
                    self.refreshFloatingPanelIfVisible()
                }
                return
            }

            // macOS 15 spacer mode:
            // If user ⌘-dragged a visible app icon directly onto the open Floating Panel or onto the organizer icon (●),
            // tuck it cleanly into .hidden (left of hiddenSeparatorItem).
            // Note: dragging ● itself has sourceItem == nil, so moving ● rightward never hides any icons.
            if let sourceItem,
               sourceItem.windowID > 0,
               droppedOnOrganizerOrPanel,
               sourceSection == .alwaysShow,
               let sepWID = self.hiddenSeparatorWindowID {
                self.isReorganizing = true
                _ = await MenuBarItemMover.shared.move(
                    windowID: sourceItem.windowID,
                    ownerPID: sourceItem.ownerPID,
                    to: .leftOfWindow(sepWID)
                )
                self.syncLastKnownControlPosition()
                self.isReorganizing = false
                self.refreshItems(captureSnapshots: false, force: true) { [weak self] in
                    self?.refreshFloatingPanelIfVisible()
                }
                return
            }

            self.refreshItems(captureSnapshots: false, force: true) { [weak self] in
                self?.refreshFloatingPanelIfVisible()
            }
        }
    }

    private func installAutoCollapseMonitor(seconds: Int) {
        autoCollapseTimer?.invalidate()
        autoCollapseTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(seconds), repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isExpanded else { return }
                // Keep expanded while user is holding ⌘, actively dragging, or hovering inside the menu bar area
                let mouseLoc = NSEvent.mouseLocation
                let holdingCmd = NSEvent.modifierFlags.contains(.command)
                let inMenuBar = (NSScreen.screens.first(where: { $0.frame.contains(mouseLoc) }) ?? NSScreen.main)
                    .map { mouseLoc.y >= $0.frame.maxY - 44 } ?? false
                if self.isCmdDraggingInMenuBar || holdingCmd || inMenuBar {
                    self.installAutoCollapseMonitor(seconds: max(2, seconds))
                } else {
                    self.collapse()
                }
            }
        }

        removeGlobalClickMonitor()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            Task { @MainActor in
                guard let self, self.isExpanded else { return }
                if self.isCmdDraggingInMenuBar || event.modifierFlags.contains(.command) {
                    return
                }
                let mouseLoc = NSEvent.mouseLocation
                // If user clicked outside menu bar, collapse shortly after
                if let mainScreen = NSScreen.main, mouseLoc.y < mainScreen.frame.maxY - 44 {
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

    private func installClockInteractionGuardIfNeeded() {
        guard usesNativeVisibilityControl else { return }
        clockInteractionGuard?.stop()
        let guardObj = MenuBarClockInteractionGuard(
            isAssertionCurrentlyActive: {
                MenuBarVisibilityAssertion.shared.isActive
            },
            onSuspend: {
                MenuBarVisibilityAssertion.shared.restoreAll()
            },
            onResume: { [weak self] in
                guard let self, self.isStarted else { return }
                self.applyVisibilityForCurrentState()
            },
            onReplayClockClick: { [weak self] in
                self?.replayClockClickAfterSuspend()
            }
        )
        guardObj.start()
        clockInteractionGuard = guardObj
    }

    private func replayClockClickAfterSuspend() {
        clockReplayTask?.cancel()
        clockReplayTask = Task { @MainActor [weak self] in
            // Give MenuBarAgent / ControlCenter a brief moment to process assertion invalidation.
            try? await Task.sleep(nanoseconds: 45_000_000)
            guard let self, self.isStarted, !Task.isCancelled else { return }
            _ = MenuBarWindowService.pressMenuBarClockViaAccessibility()
        }
    }

    // MARK: - Triggering Hidden Item From Floating Panel

    public func triggerHiddenItem(_ item: MenuBarStatusItemInfo, rightClick: Bool) {
        floatingPanel.hide(notify: false)

        let waitSeconds = max(1, ConfigStore.shared.config.menuBar.waitClickSeconds)

        if usesNativeVisibilityControl {
            isExpanded = true
            isInlineExpanded = true
            updateControlButtonAppearance()
            applyVisibilityForCurrentState(temporarilyAllowing: item.bundleIdentifier)
            Task { @MainActor [weak self] in
                await self?.activateRevealedItem(item, rightClick: rightClick, waitSeconds: waitSeconds)
            }
            return
        }

        // macOS 15: teleport ONLY this single icon next to the control icon (no full menu bar flash!).
        isExpanded = true
        isInlineExpanded = false
        updateControlButtonAppearance()

        Task { @MainActor [weak self] in
            guard let self else { return }

            // Return any previously popped single icon first.
            if let prev = self.tempShownItem {
                self.tempShownItem = nil
                self.isReorganizing = true
                _ = await MenuBarItemMover.shared.move(
                    windowID: prev.windowID,
                    ownerPID: prev.ownerPID,
                    to: prev.returnDestination
                )
                self.isReorganizing = false
            }

            var teleportedSingle = false
            if item.windowID > 0,
               MenuBarWindowService.isAccessibilityTrusted,
               let sepWID = self.hiddenSeparatorWindowID {
                let liveAll = self.scanLiveItems()
                let hiddenSiblings = liveAll
                    .filter { !$0.isSystemFixed && self.currentSectionOf(frame: $0.frame) == .hidden }
                    .sorted { $0.frame.minX < $1.frame.minX }
                let returnDest: MenuBarMoveDestination
                if let idx = hiddenSiblings.firstIndex(where: { $0.windowID == item.windowID }),
                   idx + 1 < hiddenSiblings.count {
                    returnDest = .leftOfWindow(hiddenSiblings[idx + 1].windowID)
                } else {
                    returnDest = .leftOfWindow(sepWID)
                }

                self.isReorganizing = true
                let ok = await MenuBarItemMover.shared.move(
                    windowID: item.windowID,
                    ownerPID: item.ownerPID,
                    to: .rightOfWindow(sepWID)
                )
                self.syncLastKnownControlPosition()
                self.isReorganizing = false

                if ok {
                    self.tempShownItem = TempShownItem(
                        windowID: item.windowID,
                        ownerPID: item.ownerPID,
                        returnDestination: returnDest
                    )
                    teleportedSingle = true
                    try? await Task.sleep(nanoseconds: 45_000_000)
                }
            }

            if !teleportedSingle {
                // Fallback for non-movable items: briefly reveal the hidden section.
                self.isInlineExpanded = true
                self.applySpacerMode(.temporarilyRevealed)
                self.applyAlwaysHiddenSpacerMode(.collapsed)
            }

            await self.activateRevealedItem(item, rightClick: rightClick, waitSeconds: waitSeconds)
        }
    }

    private func activateRevealedItem(_ item: MenuBarStatusItemInfo, rightClick: Bool, waitSeconds: Int) async {
        // Wait for the revealed item to appear on-screen (frame.minX >= 0 && frame.maxX > 0).
        var revealFrame: CGRect?
        for _ in 0..<30 {
            if let frame = MenuBarWindowService.currentFrame(for: item),
               frame.minX >= 0, frame.maxX > 0 {
                revealFrame = frame
                break
            }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }

        var pressed = false
        if revealFrame != nil {
            for _ in 0..<3 where !pressed {
                pressed = MenuBarWindowService.performAXPress(for: item, rightClick: rightClick)
                if !pressed {
                    try? await Task.sleep(nanoseconds: 45_000_000)
                }
            }
            if !pressed,
               let freshFrame = MenuBarWindowService.currentFrame(for: item),
               freshFrame.minX >= 0, freshFrame.maxX > 0 {
                let isHittable = (item.windowID > 0 && MenuBarWindowService.isWindowOnScreen(item.windowID)) ||
                    freshFrame.minX >= MenuBarWindowService.menuBarLeftBoundaryX()
                if isHittable {
                    pressed = await MenuBarWindowService.synthesizeClick(
                        at: CGPoint(x: freshFrame.midX, y: freshFrame.midY),
                        rightClick: rightClick
                    )
                }
            }
        }

        if !pressed {
            if let frame = MenuBarWindowService.currentFrame(for: item), frame.minX >= 0, frame.maxX > 0 {
                lastStatusMessage = "「\(item.displayName)」已回到菜单栏，可直接点击。"
            } else {
                lastStatusMessage = "「\(item.displayName)」暂时无法呼出，请重试。"
            }
        }

        installAutoCollapseMonitor(seconds: waitSeconds)
    }

    // MARK: - Scanning & Categorization

    private var controlWindowID: CGWindowID? {
        guard let num = controlStatusItem?.button?.window?.windowNumber,
              let wid = CGWindowID(exactly: num), wid > 0 else { return nil }
        return wid
    }

    private var hiddenSeparatorWindowID: CGWindowID? {
        guard let num = hiddenSeparatorItem?.button?.window?.windowNumber,
              let wid = CGWindowID(exactly: num), wid > 0 else { return nil }
        return wid
    }

    private var alwaysHiddenSeparatorWindowID: CGWindowID? {
        guard let num = alwaysHiddenSeparatorItem?.button?.window?.windowNumber,
              let wid = CGWindowID(exactly: num), wid > 0 else { return nil }
        return wid
    }

    private var ownOrganizerWindowIDs: Set<CGWindowID> {
        var ids = Set<CGWindowID>()
        for wid in [controlWindowID, hiddenSeparatorWindowID, alwaysHiddenSeparatorWindowID].compactMap({ $0 }) {
            ids.insert(wid)
        }
        return ids
    }

    private func syncLastKnownControlPosition() {
        let ctrlKey = Self.preferredPositionKey(for: Self.controlAutosaveName)
        lastKnownControlPreferredPosition = UserDefaults.standard.object(forKey: ctrlKey) as? Double
    }

    private func organizerControlFrameInQuartz() -> CGRect? {
        controlStatusItem?.button?.window.map { MenuBarWindowService.quartzFrame(for: $0) }
    }

    private func hiddenSeparatorFrameInQuartz() -> CGRect? {
        hiddenSeparatorItem?.button?.window.map { MenuBarWindowService.quartzFrame(for: $0) }
    }

    private func alwaysHiddenSeparatorFrameInQuartz() -> CGRect? {
        alwaysHiddenSeparatorItem?.button?.window.map { MenuBarWindowService.quartzFrame(for: $0) }
    }

    private var ownOrganizerFramesInQuartz: [CGRect] {
        [
            organizerControlFrameInQuartz(),
            hiddenSeparatorFrameInQuartz(),
            alwaysHiddenSeparatorFrameInQuartz(),
        ].compactMap { $0 }
    }

    public func refreshItems(
        captureSnapshots: Bool = true,
        force: Bool = false,
        userInitiated: Bool = false,
        onComplete: (() -> Void)? = nil
    ) {
        if isReorganizing && !force {
            return
        }

        if let onComplete {
            pendingRefreshCompletions.append(onComplete)
        }
        let excludedWindowIDs = ownOrganizerWindowIDs
        let excludedFrames = ownOrganizerFramesInQuartz
        let screenWidth = NSScreen.screens.first?.frame.width ?? NSScreen.main?.frame.width ?? 1440
        refreshGeneration &+= 1
        let gen = refreshGeneration

        refreshTask?.cancel()
        backgroundScanTask?.cancel()
        backgroundScanTask = nil
        refreshTask = Task { @MainActor [weak self] in
            await self?.syncAllowedNonHiddenRunningAppsIfNeeded()
            guard let self, !Task.isCancelled, self.refreshGeneration == gen else { return }

            let directScanned = await MenuBarWindowService.scanMenuBarItemsAsync(
                excludingWindowNumbers: excludedWindowIDs,
                excludingFrames: excludedFrames,
                captureSnapshots: captureSnapshots,
                screenWidth: screenWidth
            )
            guard !Task.isCancelled, self.refreshGeneration == gen else { return }

            var scanned = directScanned
            if self.usesNativeVisibilityControl && self.hasAppliedInitialVisibility {
                let probed = await self.probeSuppressedHiddenAppsIfNeeded(
                    alreadyScanned: directScanned,
                    excludedFrames: excludedFrames,
                    userInitiated: userInitiated
                )
                guard !Task.isCancelled, self.refreshGeneration == gen else { return }
                scanned = Self.mergeScannedItems(base: directScanned, additional: probed)
            }

            self.refreshTask = nil
            if self.isReorganizing && !force { return }
            let previousManaged = self.managedItems
            self.applyScannedItems(scanned)
            if self.usesNativeVisibilityControl && self.hasAppliedInitialVisibility {
                let plan = Self.computeNativeVisibilityPlan(
                    runningBundleIDs: self.currentRunningBundleIDs(),
                    managedItems: self.managedItems,
                    savedAssignments: ConfigStore.shared.config.menuBar.itemAssignments,
                    inlineExpanded: self.isInlineExpanded
                )
                let forceReapply = Self.shouldForceReapplyNativeVisibility(
                    previousManaged: previousManaged,
                    directScanned: directScanned,
                    updatedManaged: self.managedItems,
                    hiddenBundleIDs: plan.hiddenBundleIDs
                )
                self.applyVisibilityForCurrentState(forceReapply: forceReapply)
            }
            self.clockInteractionGuard?.refreshHotZones()
            self.drainPendingRefreshCompletions()
        }
    }

    private func drainPendingRefreshCompletions() {
        let completions = pendingRefreshCompletions
        pendingRefreshCompletions.removeAll()
        for completion in completions {
            completion()
        }
    }

    private func applyScannedItems(_ scanned: [MenuBarStatusItemInfo]) {
        let controlFrame = organizerControlFrameInQuartz()
        let controlIconLeftX = controlFrame?.minX
        let hiddenSepFrame = hiddenSeparatorFrameInQuartz()
        let alwaysHiddenSepFrame = alwaysHiddenSeparatorFrameInQuartz()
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
                } else if !savedAssignments.isEmpty || hasAppliedInitialVisibility {
                    let defaultSec = ConfigStore.shared.config.menuBar.defaultSectionForNewIcons
                    item.section = defaultSec
                    migratedAssignments[item.id] = defaultSec
                } else if let controlIconLeftX, item.isOnScreen {
                    item.section = (item.frame.midX < controlIconLeftX) ? .hidden : .alwaysShow
                } else if !item.isOnScreen {
                    item.section = .hidden
                } else {
                    item.section = .alwaysShow
                }
            } else {
                // macOS 15 spacer mode: exact left-to-right X order relative to the spacer(s) is source of truth
                // across collapsed, expanded, and temporarily revealed states.
                let ahBoundaryX = alwaysHiddenSepFrame.map { $0.width > 100 ? $0.maxX : $0.midX }
                let sepBoundaryX = hiddenSepFrame.map { $0.width > 100 ? $0.maxX : $0.midX }
                if let ahBoundaryX, item.frame.midX < ahBoundaryX {
                    item.section = .alwaysHidden
                } else if let sepBoundaryX, item.frame.midX < sepBoundaryX {
                    item.section = .hidden
                } else if sepBoundaryX == nil, let controlIconLeftX, item.frame.midX < controlIconLeftX {
                    item.section = .hidden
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

        let finalManaged = usesNativeVisibilityControl ? applySavedOrder(updatedManaged) : updatedManaged
        if !Self.itemsMatch(self.previewItems, updatedPreview) {
            self.previewItems = updatedPreview
        }
        if !Self.itemsMatch(self.managedItems, finalManaged) {
            self.managedItems = finalManaged
        }
    }

    private static func itemsMatch(_ lhs: [MenuBarStatusItemInfo], _ rhs: [MenuBarStatusItemInfo]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for i in lhs.indices {
            if !lhs[i].isStructurallyEqual(to: rhs[i]) {
                return false
            }
        }
        return true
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

    nonisolated static func extractItemPrefix(_ id: String) -> String {
        id.components(separatedBy: "::").first ?? id
    }

    nonisolated static func isIndexedID(_ id: String) -> Bool {
        id.range(of: "::item\\d+$", options: .regularExpression) != nil
    }

    private func itemPrefix(_ id: String) -> String {
        Self.extractItemPrefix(id)
    }

    private func isIndexedItemID(_ id: String) -> Bool {
        Self.isIndexedID(id)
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
        guard !isReorganizing else { return }

        if !usesNativeVisibilityControl {
            refreshItems(captureSnapshots: false)
            return
        }
        // Never race/steal the initial scan or a foreground refresh; background scans also have
        // their own generation and bail if a foreground refresh starts while they are in flight.
        guard hasAppliedInitialVisibility, refreshTask == nil else { return }

        let excludedWindowIDs = ownOrganizerWindowIDs
        let excludedFrames = ownOrganizerFramesInQuartz
        let screenWidth = NSScreen.screens.first?.frame.width ?? NSScreen.main?.frame.width ?? 1440

        let refreshGenAtStart = refreshGeneration
        backgroundScanGeneration &+= 1
        let gen = backgroundScanGeneration
        backgroundScanTask?.cancel()
        backgroundScanTask = Task { @MainActor [weak self] in
            await self?.syncAllowedNonHiddenRunningAppsIfNeeded()
            guard let self, !Task.isCancelled, !self.isReorganizing,
                  self.backgroundScanGeneration == gen,
                  self.refreshGeneration == refreshGenAtStart,
                  self.refreshTask == nil
            else { return }

            let directScanned = await MenuBarWindowService.scanMenuBarItemsAsync(
                excludingWindowNumbers: excludedWindowIDs,
                excludingFrames: excludedFrames,
                captureSnapshots: false,
                screenWidth: screenWidth
            )
            guard !Task.isCancelled, !self.isReorganizing,
                  self.backgroundScanGeneration == gen,
                  self.refreshGeneration == refreshGenAtStart,
                  self.refreshTask == nil
            else { return }

            let probed = await self.probeSuppressedHiddenAppsIfNeeded(
                alreadyScanned: directScanned,
                excludedFrames: excludedFrames,
                userInitiated: false
            )
            guard !Task.isCancelled, !self.isReorganizing,
                  self.backgroundScanGeneration == gen,
                  self.refreshGeneration == refreshGenAtStart,
                  self.refreshTask == nil
            else { return }
            self.backgroundScanTask = nil

            let scanned = Self.mergeScannedItems(base: directScanned, additional: probed)

            let previousManaged = self.managedItems
            self.applyScannedItems(scanned)
            let plan = Self.computeNativeVisibilityPlan(
                runningBundleIDs: self.currentRunningBundleIDs(),
                managedItems: self.managedItems,
                savedAssignments: ConfigStore.shared.config.menuBar.itemAssignments,
                inlineExpanded: self.isInlineExpanded
            )
            let forceReapply = Self.shouldForceReapplyNativeVisibility(
                previousManaged: previousManaged,
                directScanned: directScanned,
                updatedManaged: self.managedItems,
                hiddenBundleIDs: plan.hiddenBundleIDs
            )
            let needsAssertionActivation = Self.needsNativeAssertionRecovery(
                allowedBundleIDs: plan.allowedBundleIDs,
                isAssertionActive: MenuBarVisibilityAssertion.shared.isActive
            )
            if !Self.itemsMatch(previousManaged, self.managedItems) || !probed.isEmpty || forceReapply || needsAssertionActivation {
                self.applyVisibilityForCurrentState(forceReapply: forceReapply)
                self.refreshFloatingPanelIfVisible()
            }
        }
    }

    // MARK: - Moving & Reordering Items

    public func moveItem(
        _ item: MenuBarStatusItemInfo,
        to targetSection: MenuBarItemSection,
        at targetIndex: Int? = nil
    ) {
        let sourceSection = managedItems.first(where: { $0.id == item.id })?.section ?? item.section
        let sectionChanged = sourceSection != targetSection

        if !usesNativeVisibilityControl && !MenuBarWindowService.isAccessibilityTrusted {
            lastStatusMessage = "需要「辅助功能」权限才能从设置拖动菜单栏图标；请点击上方「授权权限」，或展开分隔线后在菜单栏按住 ⌘ 手动拖动。"
            return
        }

        // Persist section assignment immediately
        ConfigStore.shared.config.menuBar.itemAssignments[item.id] = targetSection

        // Optimistically rebuild managedItems with exact section & intra-section position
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

        lastStatusMessage = nil

        if usesNativeVisibilityControl {
            if sectionChanged {
                applyVisibilityForCurrentState()
            }
            return
        }

        // macOS 15 spacer mode: queue physical Command+Drag move so rapid drags serialize cleanly.
        let move = PendingMove(
            itemID: movingItem.id,
            windowID: movingItem.windowID,
            ownerPID: movingItem.ownerPID,
            bundleIdentifier: movingItem.bundleIdentifier,
            ownerName: movingItem.ownerName,
            displayName: movingItem.displayName,
            sourceSection: sourceSection,
            targetSection: targetSection,
            targetIndex: targetIndex
        )
        pendingMoves.append(move)

        if moveWorkerTask == nil {
            moveWorkerTask = Task { @MainActor [weak self] in
                await self?.drainMoveQueue()
            }
        }
    }

    private func drainMoveQueue() async {
        isReorganizing = true
        floatingPanel.hide(notify: false)

        // Let SwiftUI finish releasing the Settings drag session before delivering window-targeted events.
        try? await Task.sleep(nanoseconds: 70_000_000)

        while !pendingMoves.isEmpty && !Task.isCancelled && isStarted {
            let move = pendingMoves.removeFirst()
            await executeSpacerMove(move)
            if !pendingMoves.isEmpty {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }

        guard isStarted else {
            isReorganizing = false
            moveWorkerTask = nil
            return
        }

        // Clean up empty alwaysHidden separator if no items remain to its left.
        if let ahFrame = alwaysHiddenSeparatorFrameInQuartz() {
            let ahBoundary = ahFrame.width > 100 ? ahFrame.maxX : ahFrame.midX
            let live = scanLiveItems()
            let hasItemsLeftOfAH = live.contains { !$0.isSystemFixed && $0.frame.midX < ahBoundary }
            if !hasItemsLeftOfAH {
                removeAlwaysHiddenSeparator()
            } else {
                applyAlwaysHiddenSpacerMode(.collapsed)
            }
        }

        syncLastKnownControlPosition()
        try? await Task.sleep(nanoseconds: 60_000_000)
        isReorganizing = false
        moveWorkerTask = nil
        refreshItems(captureSnapshots: false, force: true)
    }

    private func scanLiveItems() -> [MenuBarStatusItemInfo] {
        MenuBarWindowService.scanMenuBarItems(
            excludingWindowNumbers: ownOrganizerWindowIDs,
            excludingFrames: ownOrganizerFramesInQuartz,
            captureSnapshots: false
        )
    }

    private func findLiveItem(for move: PendingMove, in items: [MenuBarStatusItemInfo]) -> MenuBarStatusItemInfo? {
        if move.windowID > 0, let exact = items.first(where: { $0.windowID == move.windowID }) {
            return exact
        }
        return items.first(where: { $0.id == move.itemID })
    }

    private func currentSectionOf(frame: CGRect) -> MenuBarItemSection {
        if let ahFrame = alwaysHiddenSeparatorFrameInQuartz() {
            let ahBoundary = ahFrame.width > 100 ? ahFrame.maxX : ahFrame.midX
            if frame.midX < ahBoundary {
                return .alwaysHidden
            }
        }
        if let sepFrame = hiddenSeparatorFrameInQuartz() {
            let sepBoundary = sepFrame.width > 100 ? sepFrame.maxX : sepFrame.midX
            if frame.midX < sepBoundary {
                return .hidden
            }
        }
        if let ctrlFrame = organizerControlFrameInQuartz(), frame.midX < ctrlFrame.midX {
            return .hidden
        }
        return .alwaysShow
    }

    /// Moves an item directly to its target section/slot via `MenuBarItemMover`
    /// without expanding hidden spacers or flashing the menu bar.
    private func executeSpacerMove(_ move: PendingMove) async {
        // 1. Lazily install alwaysHiddenSeparatorItem already collapsed off-left (zero flash!).
        if move.targetSection == .alwaysHidden && alwaysHiddenSeparatorItem == nil {
            let screenWidth = NSScreen.screens.first?.frame.width ?? NSScreen.main?.frame.width ?? 1440
            let sepFrame = hiddenSeparatorFrameInQuartz()
            let liveBefore = scanLiveItems()
            let sepBoundary = sepFrame.map { $0.width > 100 ? $0.maxX : $0.midX } ?? 0
            let leftmostHiddenMinX = liveBefore
                .filter { !$0.isSystemFixed && $0.frame.midX < sepBoundary }
                .map(\.frame.minX)
                .min()
            let sepRightDist = sepFrame.map { max(0, screenWidth - $0.maxX) } ?? 200
            let hiddenSpan: CGFloat = {
                guard let leftmostHiddenMinX, let sepFrame else { return 0 }
                return max(0, sepFrame.minX - leftmostHiddenMinX)
            }()
            let ahPreferredPos = Double(sepRightDist + hiddenSpan + 40)
            installAlwaysHiddenSeparatorIfNeeded(preferredPosition: ahPreferredPos, initialMode: .collapsed)
            try? await Task.sleep(nanoseconds: 120_000_000)
        }

        let liveAll = scanLiveItems()
        guard let liveItem = findLiveItem(for: move, in: liveAll), liveItem.windowID > 0 else {
            lastStatusMessage = "未找到「\(move.displayName)」对应的菜单栏图标。"
            return
        }

        guard let (primaryDest, boundaryFallbackDest) = resolveMoveDestinations(
            for: liveItem,
            move: move,
            allItems: liveAll
        ) else {
            lastStatusMessage = "未能定位目标分组边界，请点击「重置位置」后重试。"
            return
        }

        var moved = await MenuBarItemMover.shared.move(
            windowID: liveItem.windowID,
            ownerPID: liveItem.ownerPID,
            to: primaryDest
        )

        var landedInSection = false
        if let afterFrame = MenuBarItemMover.windowFrame(for: liveItem.windowID) {
            landedInSection = currentSectionOf(frame: afterFrame) == move.targetSection
        }

        // If sibling anchor didn't move across the section boundary, fall back directly to the section divider window.
        if (!moved || !landedInSection), let boundaryFallbackDest,
           boundaryFallbackDest.targetWindowID != primaryDest.targetWindowID {
            moved = await MenuBarItemMover.shared.move(
                windowID: liveItem.windowID,
                ownerPID: liveItem.ownerPID,
                to: boundaryFallbackDest
            )
            if let afterFrame = MenuBarItemMover.windowFrame(for: liveItem.windowID) {
                landedInSection = currentSectionOf(frame: afterFrame) == move.targetSection
            }
        }

        if moved && landedInSection {
            lastStatusMessage = nil
        } else {
            lastStatusMessage = "「\(move.displayName)」未能移动到「\(move.targetSection.displayName)」（该图标可能被系统锁定或不支持移动）。"
        }
    }

    private func resolveMoveDestinations(
        for liveItem: MenuBarStatusItemInfo,
        move: PendingMove,
        allItems: [MenuBarStatusItemInfo]
    ) -> (primary: MenuBarMoveDestination, fallback: MenuBarMoveDestination?)? {
        switch move.targetSection {
        case .alwaysShow:
            guard let sepWID = hiddenSeparatorWindowID else { return nil }
            let boundaryDest: MenuBarMoveDestination = .rightOfWindow(sepWID)
            let siblings = allItems
                .filter { !$0.isSystemFixed && $0.windowID > 0 && $0.windowID != liveItem.windowID && currentSectionOf(frame: $0.frame) == .alwaysShow }
                .sorted { $0.frame.minX < $1.frame.minX }

            if siblings.isEmpty {
                return (boundaryDest, nil)
            }
            if let idx = move.targetIndex {
                if idx <= 0 {
                    return (boundaryDest, .leftOfWindow(siblings[0].windowID))
                } else if idx < siblings.count {
                    return (.leftOfWindow(siblings[idx].windowID), boundaryDest)
                } else {
                    return (.rightOfWindow(siblings.last!.windowID), boundaryDest)
                }
            }
            return (.rightOfWindow(siblings.last!.windowID), boundaryDest)

        case .hidden:
            guard let sepWID = hiddenSeparatorWindowID else { return nil }
            let boundaryDest: MenuBarMoveDestination = .leftOfWindow(sepWID)
            let siblings = allItems
                .filter { !$0.isSystemFixed && $0.windowID > 0 && $0.windowID != liveItem.windowID && currentSectionOf(frame: $0.frame) == .hidden }
                .sorted { $0.frame.minX < $1.frame.minX }

            if siblings.isEmpty {
                return (boundaryDest, nil)
            }
            if let idx = move.targetIndex {
                if idx < siblings.count {
                    return (.leftOfWindow(siblings[max(0, idx)].windowID), boundaryDest)
                }
            }
            return (boundaryDest, nil)

        case .alwaysHidden:
            guard let ahWID = alwaysHiddenSeparatorWindowID else { return nil }
            let boundaryDest: MenuBarMoveDestination = .leftOfWindow(ahWID)
            let siblings = allItems
                .filter { !$0.isSystemFixed && $0.windowID > 0 && $0.windowID != liveItem.windowID && currentSectionOf(frame: $0.frame) == .alwaysHidden }
                .sorted { $0.frame.minX < $1.frame.minX }

            if siblings.isEmpty {
                return (boundaryDest, nil)
            }
            if let idx = move.targetIndex, idx < siblings.count {
                return (.leftOfWindow(siblings[max(0, idx)].windowID), boundaryDest)
            }
            return (boundaryDest, nil)
        }
    }
}
