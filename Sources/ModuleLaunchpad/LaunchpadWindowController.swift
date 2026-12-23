import AppKit
import Carbon
import Combine
import Foundation
import MacSaberCore
import MacSaberShared
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

private final class LaunchpadFullscreenPanel: NSPanel {
    var onKeyDown: ((NSEvent) -> Bool)?
    var onScrollWheel: ((NSEvent) -> Bool)?
    var onRightClick: ((NSEvent) -> Bool)?
    var onFlagsChanged: ((NSEvent) -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown:
            if onKeyDown?(event) == true { return }
        case .scrollWheel:
            if onScrollWheel?(event) == true { return }
        case .rightMouseDown:
            if onRightClick?(event) == true { return }
        case .leftMouseDown:
            if event.modifierFlags.contains(.control), onRightClick?(event) == true { return }
        case .flagsChanged:
            onFlagsChanged?(event)
        default:
            break
        }
        super.sendEvent(event)
    }
}

@MainActor
public final class LaunchpadWindowController: NSObject, NSMenuDelegate {
    private var panel: LaunchpadFullscreenPanel?
    private var hostingController: NSHostingController<LaunchpadOverlayView>?
    private let viewModel = LaunchpadViewModel()
    private let store = LaunchpadStore.shared

    private var configCancellables = Set<AnyCancellable>()
    private var spaceObserver: Any?
    private var appDeactivateObserver: Any?
    private var isAnimatingVisibility = false
    private var isContextMenuOpen = false
    private var isModalPanelOpen = false
    private var backgroundRequestID: UInt64 = 0

    // Horizontal/vertical swipe & mouse wheel paging state
    private var swipeAccumulatedX: CGFloat = 0
    private var swipeAccumulatedY: CGFloat = 0
    private var swipeDidFlipInGesture = false
    private var wheelAccumulatedDelta: CGFloat = 0
    private var lastWheelEventTime: TimeInterval = 0
    private var lastWheelFlipTime: TimeInterval = 0

    public var onOpenMainSettings: (() -> Void)?
    public var onOpenBatterySettings: (() -> Void)?
    public var makeInlineSettingsView: ((LaunchpadSettingsTab) -> AnyView)? {
        didSet {
            viewModel.makeInlineSettingsView = makeInlineSettingsView
        }
    }

    public var isVisible: Bool {
        panel?.isVisible ?? false
    }

    public override init() {
        super.init()
        wireViewModel()
        observeLiveAppearanceChanges()
        observeSystemEvents()
    }

    private func wireViewModel() {
        viewModel.onDismiss = { [weak self] in
            self?.hide()
        }
        viewModel.onLaunchApp = { [weak self] path in
            guard let self else { return }
            self.hide(animated: true)
            self.store.launchApp(path: path)
        }
        viewModel.onShowBackgroundMenu = { [weak self] windowPoint in
            self?.showBackgroundContextMenu(at: windowPoint)
        }
        viewModel.onOpenInlineSettings = { [weak self] in
            guard let self else { return }
            self.store.openFolderID = nil
            self.viewModel.inlineSettingsInitialTab = .general
            self.viewModel.isOverlaySettingsPresented = true
        }
        viewModel.onOpenMainSettings = { [weak self] in
            self?.hide(animated: false)
            self?.onOpenMainSettings?()
        }
        viewModel.onWidgetAction = { [weak self] action in
            guard let self else { return }
            switch action {
            case .openApp(let path):
                self.hide(animated: true)
                self.store.launchApp(path: path)
            case .openURL(let urlString):
                if let url = URL(string: urlString) {
                    self.hide(animated: true)
                    NSWorkspace.shared.open(url)
                }
            case .openBatterySettings:
                self.hide(animated: false)
                if let openBattery = self.onOpenBatterySettings {
                    openBattery()
                } else if let url = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }

    /// Prewarms the blurred desktop wallpaper off the main thread and prepares the panel
    /// off-screen after launch so the very first open is instant.
    public func prewarmBackgroundAsync() {
        let screen = resolveTargetScreen()
        let cfg = ConfigStore.shared.config.launchpad
        LaunchpadWallpaperProvider.shared.renderBackgroundAsync(for: screen, config: cfg) { [weak self] render in
            self?.viewModel.backgroundRender = render
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, self.panel == nil else { return }
            let targetScreen = self.resolveTargetScreen()
            _ = self.ensurePanel(for: targetScreen)
        }
    }

    private func observeLiveAppearanceChanges() {
        ConfigStore.shared.$config
            .map(\.launchpad)
            .removeDuplicates { lhs, rhs in
                lhs.hideDock == rhs.hideDock
                    && lhs.backgroundStyle == rhs.backgroundStyle
                    && lhs.solidBackgroundHex == rhs.solidBackgroundHex
                    && lhs.customBackgroundImagePath == rhs.customBackgroundImagePath
                    && abs(lhs.blurLevel - rhs.blurLevel) < 0.001
            }
            .dropFirst()
            .sink { [weak self] newLaunchpadConfig in
                guard let self else { return }
                let screen = self.panel?.screen ?? self.resolveTargetScreen()
                if self.isVisible {
                    self.applyWindowLevelAndInsets(for: screen, hideDock: newLaunchpadConfig.hideDock)
                }
                self.refreshBackgroundAsync(for: screen, config: newLaunchpadConfig)
            }
            .store(in: &configCancellables)
    }

    private func observeSystemEvents() {
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isVisible, !self.viewModel.isOverlaySettingsPresented, !self.isModalPanelOpen else { return }
                self.hide(animated: false)
            }
        }

        appDeactivateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isVisible, !self.isContextMenuOpen, !self.viewModel.isOverlaySettingsPresented, !self.isModalPanelOpen else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    if self.isVisible && !self.isContextMenuOpen && !self.viewModel.isOverlaySettingsPresented && !self.isModalPanelOpen && NSApp.modalWindow == nil {
                        self.hide(animated: true)
                    }
                }
            }
        }
    }

    // MARK: - Show / Hide / Toggle

    public func toggle() {
        if isVisible {
            hide(animated: true)
        } else {
            show(animated: true)
        }
    }

    public func show(animated: Bool = true) {
        guard !isAnimatingVisibility else { return }
        store.ensureStarted()

        let cfg = ConfigStore.shared.config.launchpad
        if cfg.openBehavior == .returnToFirstPage {
            store.currentPageIndex = 0
            store.openFolderID = nil
        }
        store.searchQuery = ""
        viewModel.swipeState.horizontalSwipeOffset = 0
        viewModel.isEditingFolderName = false
        viewModel.isOverlaySettingsPresented = false
        viewModel.clearDragState()

        let screen = resolveTargetScreen()
        let panel = ensurePanel(for: screen)
        if panel.frame != screen.frame {
            panel.setFrame(screen.frame, display: false)
        }
        applyWindowLevelAndInsets(for: screen, hideDock: cfg.hideDock)
        refreshBackgroundAsync(for: screen, config: cfg)
        LaunchpadWidgetStore.shared.startLiveUpdates()

        if animated {
            isAnimatingVisibility = true
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let duration: CFTimeInterval = reduceMotion ? 0.10 : 0.18
            let timing = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1.0)
            applyContentLayerScale(reduceMotion ? 1.0 : 0.92)
            panel.alphaValue = 0.0
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)

            animateContentLayerScale(
                from: reduceMotion ? 1.0 : 0.92,
                to: 1.0,
                duration: duration,
                timing: timing
            )
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = duration
                ctx.timingFunction = timing
                panel.animator().alphaValue = 1.0
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.resetContentLayerScale()
                    self?.isAnimatingVisibility = false
                }
            })
        } else {
            resetContentLayerScale()
            panel.alphaValue = 1.0
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        }
    }

    public func hide(animated: Bool = true) {
        guard let panel, panel.isVisible, !isAnimatingVisibility else { return }
        LaunchpadWidgetStore.shared.stopLiveUpdates()
        viewModel.isOverlaySettingsPresented = false
        viewModel.clearDragState()
        viewModel.isEditingFolderName = false

        if animated {
            isAnimatingVisibility = true
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let duration: CFTimeInterval = reduceMotion ? 0.08 : 0.14
            let timing = CAMediaTimingFunction(name: .easeIn)
            animateContentLayerScale(
                from: 1.0,
                to: reduceMotion ? 1.0 : 0.94,
                duration: duration,
                timing: timing
            )
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = duration
                ctx.timingFunction = timing
                panel.animator().alphaValue = 0.0
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, let panel = self.panel else { return }
                    panel.orderOut(nil)
                    panel.alphaValue = 1.0
                    self.resetContentLayerScale()
                    self.isAnimatingVisibility = false
                }
            })
        } else {
            panel.orderOut(nil)
            panel.alphaValue = 1.0
            resetContentLayerScale()
        }
    }

    // MARK: - Layer-Backed Presentation Scale/Opacity Animation

    private static let contentScaleAnimationKey = "com.ming.sabeeer.launchpad.contentScale"

    /// Builds a scale transform about the layer's visual center, compensating for the backing
    /// layer's actual anchorPoint (NSView backing layers often use (0, 0)).
    private func contentScaleTransform(scale: CGFloat, layer: CALayer) -> CATransform3D {
        let bounds = layer.bounds
        let anchor = CGPoint(
            x: bounds.minX + layer.anchorPoint.x * bounds.width,
            y: bounds.minY + layer.anchorPoint.y * bounds.height
        )
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        var transform = CATransform3DIdentity
        transform.m11 = scale
        transform.m22 = scale
        transform.m41 = (1 - scale) * (center.x - anchor.x)
        transform.m42 = (1 - scale) * (center.y - anchor.y)
        return transform
    }

    private func applyContentLayerScale(_ scale: CGFloat) {
        guard let layer = panel?.contentView?.layer else { return }
        layer.removeAnimation(forKey: Self.contentScaleAnimationKey)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = contentScaleTransform(scale: scale, layer: layer)
        CATransaction.commit()
    }

    private func animateContentLayerScale(
        from: CGFloat,
        to: CGFloat,
        duration: CFTimeInterval,
        timing: CAMediaTimingFunction
    ) {
        guard let layer = panel?.contentView?.layer else { return }
        layer.removeAnimation(forKey: Self.contentScaleAnimationKey)
        let fromTransform = contentScaleTransform(scale: from, layer: layer)
        let toTransform = contentScaleTransform(scale: to, layer: layer)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = toTransform
        CATransaction.commit()
        guard from != to else { return }
        let animation = CABasicAnimation(keyPath: "transform")
        animation.fromValue = NSValue(caTransform3D: fromTransform)
        animation.toValue = NSValue(caTransform3D: toTransform)
        animation.duration = duration
        animation.timingFunction = timing
        layer.add(animation, forKey: Self.contentScaleAnimationKey)
    }

    private func resetContentLayerScale() {
        guard let layer = panel?.contentView?.layer else { return }
        layer.removeAnimation(forKey: Self.contentScaleAnimationKey)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = CATransform3DIdentity
        CATransaction.commit()
    }

    public func dismissInlineSettings() {
        viewModel.isOverlaySettingsPresented = false
    }

    // MARK: - Panel Setup & Screen Resolution

    private func ensurePanel(for screen: NSScreen) -> LaunchpadFullscreenPanel {
        if let existing = panel {
            return existing
        }

        let p = LaunchpadFullscreenPanel(
            contentRect: screen.frame,
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = false
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

        p.onKeyDown = { [weak self] event in
            self?.handleKeyDown(event) ?? false
        }
        p.onScrollWheel = { [weak self] event in
            self?.handleScrollWheel(event) ?? false
        }
        p.onRightClick = { [weak self] event in
            self?.handleRightClick(event) ?? false
        }
        p.onFlagsChanged = { [weak self] event in
            guard let self else { return }
            let optionHeld = event.modifierFlags.contains(.option)
            if self.viewModel.dragState.isOptionKeyHeld != optionHeld {
                self.viewModel.dragState.isOptionKeyHeld = optionHeld
            }
        }

        let rootView = LaunchpadOverlayView(store: store, viewModel: viewModel)
        let hosting = NSHostingController(rootView: rootView)
        hosting.view.wantsLayer = true
        hosting.view.layer?.backgroundColor = NSColor.clear.cgColor
        p.contentView = hosting.view

        self.hostingController = hosting
        self.panel = p
        return p
    }

    private func resolveTargetScreen() -> NSScreen {
        let screens = NSScreen.screens
        let fallback = NSScreen.main ?? screens.first!

        switch ConfigStore.shared.config.launchpad.displayLocation {
        case .mainScreen:
            return screens.first ?? fallback
        case .mouseScreen:
            let mouse = NSEvent.mouseLocation
            return screens.first(where: { $0.frame.contains(mouse) }) ?? fallback
        case .dockScreen:
            if let dockScreen = screens.first(where: { screen in
                let f = screen.frame
                let vf = screen.visibleFrame
                let bottomInset = vf.minY - f.minY
                let leftInset = vf.minX - f.minX
                let rightInset = f.maxX - vf.maxX
                return bottomInset > 24 || leftInset > 24 || rightInset > 24
            }) {
                return dockScreen
            }
            return screens.first ?? fallback
        }
    }

    private func applyWindowLevelAndInsets(for screen: NSScreen, hideDock: Bool) {
        guard let panel else { return }
        let dockLevel = Int(CGWindowLevelForKey(.dockWindow))

        if hideDock {
            panel.level = NSWindow.Level(rawValue: dockLevel + 6)
            viewModel.safeInsets = EdgeInsets(top: 16, leading: 0, bottom: 16, trailing: 0)
        } else {
            panel.level = NSWindow.Level(rawValue: dockLevel - 1)
            let f = screen.frame
            let vf = screen.visibleFrame
            let topInset = max(0, f.maxY - vf.maxY)
            let bottomInset = max(0, vf.minY - f.minY)
            let leftInset = max(0, vf.minX - f.minX)
            let rightInset = max(0, f.maxX - vf.maxX)
            viewModel.safeInsets = EdgeInsets(
                top: topInset,
                leading: leftInset,
                bottom: bottomInset,
                trailing: rightInset
            )
        }
    }

    private func refreshBackgroundAsync(for screen: NSScreen, config: LaunchpadConfig) {
        // Instant hit path (0.05ms)
        if let cached = LaunchpadWallpaperProvider.shared.cachedBackgroundIfAvailable(for: screen, config: config) {
            if viewModel.backgroundRender != cached {
                viewModel.backgroundRender = cached
            }
            return
        }

        // Async off-main-thread blur path
        backgroundRequestID &+= 1
        let reqID = backgroundRequestID
        LaunchpadWallpaperProvider.shared.renderBackgroundAsync(for: screen, config: config) { [weak self] render in
            guard let self, self.backgroundRequestID == reqID else { return }
            self.viewModel.backgroundRender = render
        }
    }

    // MARK: - Single-Point Fast Right-Click Hit-Testing (Replaces 100+ NSViewRepresentable Overlays!)

    private func handleRightClick(_ event: NSEvent) -> Bool {
        // Let inline settings modal handle its own right-clicks (e.g. Scene context menus)
        if viewModel.isOverlaySettingsPresented {
            return false
        }
        guard let contentView = panel?.contentView else { return false }
        let windowPoint = event.locationInWindow
        let canvasSize = contentView.bounds.size
        // Convert AppKit bottom-left origin to SwiftUI top-left origin
        let canvasPoint = CGPoint(x: windowPoint.x, y: canvasSize.height - windowPoint.y)

        let cfg = ConfigStore.shared.config.launchpad
        let metrics = LaunchpadGridMetrics.compute(
            canvasSize: canvasSize,
            safeInsets: viewModel.safeInsets,
            config: cfg
        )

        // 1. Open Folder right-click hit test
        if let folder = store.openFolder {
            if viewModel.folderGridFrameInCanvas.contains(canvasPoint) {
                let fm = LaunchpadFolderMetrics.compute(canvasSize: canvasSize, gridMetrics: metrics, config: cfg, appCount: folder.apps.count)
                let folderCols = fm.columns
                let perPage = fm.perPage
                let totalPages = max(1, Int(ceil(Double(folder.apps.count) / Double(perPage))))
                let clampedPage = min(max(viewModel.folderPageIndex, 0), totalPages - 1)
                let pageStart = clampedPage * perPage

                let cellW = max(1, viewModel.folderCellSize.width)
                let cellH = max(1, viewModel.folderCellSize.height)
                let localX = canvasPoint.x - viewModel.folderGridFrameInCanvas.minX
                let localY = canvasPoint.y - viewModel.folderGridFrameInCanvas.minY
                let col = Int(floor(localX / cellW))
                let row = Int(floor(localY / cellH))
                if col >= 0 && col < folderCols && row >= 0 {
                    let globalIdx = pageStart + row * folderCols + col
                    if folder.apps.indices.contains(globalIdx) {
                        showAppContextMenu(
                            appPath: folder.apps[globalIdx],
                            pageIndex: nil,
                            slotIndex: nil,
                            folderID: folder.id,
                            at: windowPoint
                        )
                        return true
                    }
                }
            }
            return true
        }

        // 2. Search Results right-click hit test
        if !store.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let results = store.filteredApps
            if let slotIdx = metrics.slotIndex(at: canvasPoint, allowEdgeSlop: false), results.indices.contains(slotIdx) {
                showAppContextMenu(
                    appPath: results[slotIdx].bundlePath,
                    pageIndex: nil,
                    slotIndex: nil,
                    folderID: nil,
                    at: windowPoint
                )
                return true
            }
            showBackgroundContextMenu(at: windowPoint)
            return true
        }

        // 2.5 Visible Widgets right-click hit test (front-to-back in z-order)
        if cfg.widgetsEnabled && !cfg.enabledWidgets.isEmpty {
            let orderedWidgets = viewModel.widgetRenderOrder.isEmpty ? cfg.enabledWidgets : viewModel.widgetRenderOrder
            for kind in orderedWidgets.reversed() {
                if let frame = viewModel.widgetFramesInCanvas[kind], frame.contains(canvasPoint) {
                    showWidgetContextMenu(for: kind, at: windowPoint)
                    return true
                }
            }
        }

        // 3. Normal Root Page right-click hit test
        let pageIdx = store.currentPageIndex
        if store.currentPages.indices.contains(pageIdx),
           let slotIdx = metrics.slotIndex(at: canvasPoint, allowEdgeSlop: false) {
            let page = store.currentPages[pageIdx]
            if slotIdx < page.items.count {
                let item = page.items[slotIdx]
                let iconCenter = metrics.iconCenterInCanvas(slotIndex: slotIdx)
                let hitRadius = max(metrics.iconSize * 0.72, 42)
                if hypot(canvasPoint.x - iconCenter.x, canvasPoint.y - iconCenter.y) <= hitRadius {
                    switch item {
                    case .app(let path):
                        showAppContextMenu(
                            appPath: path,
                            pageIndex: pageIdx,
                            slotIndex: slotIdx,
                            folderID: nil,
                            at: windowPoint
                        )
                        return true
                    case .folder(let folder):
                        showFolderContextMenu(
                            folder: folder,
                            pageIndex: pageIdx,
                            slotIndex: slotIdx,
                            at: windowPoint
                        )
                        return true
                    case .empty:
                        break
                    }
                }
            }
        }

        showBackgroundContextMenu(at: windowPoint)
        return true
    }

    // MARK: - Keyboard Handling

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        if viewModel.isOverlaySettingsPresented {
            if event.keyCode == 53 {
                viewModel.isOverlaySettingsPresented = false
                return true
            }
            return false
        }

        if viewModel.isEditingFolderName {
            if event.keyCode == 53 {
                viewModel.isEditingFolderName = false
                return true
            }
            return false
        }

        let cfg = ConfigStore.shared.config.launchpad

        if event.keyCode == 53 {
            if store.openFolderID != nil {
                withAnimation(.easeOut(duration: 0.16)) {
                    store.openFolderID = nil
                }
                return true
            }
            if !store.searchQuery.isEmpty {
                store.searchQuery = ""
                return true
            }
            hide(animated: true)
            return true
        }

        if let prevHK = cfg.previousPageHotkey, matchesHotkey(event, prevHK) {
            flipPrevious()
            return true
        }
        if let nextHK = cfg.nextPageHotkey, matchesHotkey(event, nextHK) {
            flipNext()
            return true
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command && event.keyCode == 43 { // ⌘,
            viewModel.inlineSettingsInitialTab = .general
            viewModel.isOverlaySettingsPresented = true
            return true
        }

        let isSearching = !store.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        if isSearching {
            let results = store.filteredApps
            switch event.keyCode {
            case 36, 76:
                if results.indices.contains(store.selectedSearchIndex) {
                    let app = results[store.selectedSearchIndex]
                    hide(animated: true)
                    store.launchApp(path: app.bundlePath)
                    return true
                }
            case 123:
                if !results.isEmpty {
                    store.selectedSearchIndex = max(0, store.selectedSearchIndex - 1)
                    return true
                }
            case 124:
                if !results.isEmpty {
                    store.selectedSearchIndex = min(results.count - 1, store.selectedSearchIndex + 1)
                    return true
                }
            case 126:
                if !results.isEmpty {
                    store.selectedSearchIndex = max(0, store.selectedSearchIndex - cfg.columns)
                    return true
                }
            case 125:
                if !results.isEmpty {
                    store.selectedSearchIndex = min(results.count - 1, store.selectedSearchIndex + cfg.columns)
                    return true
                }
            default:
                break
            }
        } else {
            switch event.keyCode {
            case 123, 116:
                flipPrevious()
                return true
            case 124, 121:
                flipNext()
                return true
            default:
                break
            }
        }

        if store.openFolderID == nil,
           !(panel?.firstResponder is NSTextView),
           !flags.contains(.command),
           !flags.contains(.control),
           !flags.contains(.option),
           let chars = event.characters,
           !chars.isEmpty {
            let scalar = chars.unicodeScalars.first!
            if !CharacterSet.controlCharacters.contains(scalar) && event.keyCode != 49 {
                store.searchQuery.append(chars)
                viewModel.searchFocusToken += 1
                return true
            }
        }

        return false
    }

    private func matchesHotkey(_ event: NSEvent, _ hotkey: HotkeyConfig) -> Bool {
        guard UInt32(event.keyCode) == hotkey.keyCode else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var carbonMods: UInt32 = 0
        if flags.contains(.command) { carbonMods |= UInt32(cmdKey) }
        if flags.contains(.option) { carbonMods |= UInt32(optionKey) }
        if flags.contains(.shift) { carbonMods |= UInt32(shiftKey) }
        if flags.contains(.control) { carbonMods |= UInt32(controlKey) }
        return carbonMods == hotkey.modifiers
    }

    // MARK: - Trackpad Swipe & Mouse Scroll Wheel Paging (Isolated 120Hz SwipeState)

    private func handleScrollWheel(_ event: NSEvent) -> Bool {
        if viewModel.isOverlaySettingsPresented { return false }
        if !store.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }

        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY

        // 1. Mouse scroll wheel (both vertical & horizontal, discrete clicky mice & smooth-scroll mice)
        if event.phase == [] && event.momentumPhase == [] {
            let rawX = abs(dx) > 0.001 ? dx : event.deltaX
            let rawY = abs(dy) > 0.001 ? dy : event.deltaY
            let primaryDelta = abs(rawX) >= abs(rawY) ? rawX : rawY
            guard abs(primaryDelta) > 0.05 else { return false }

            let now = CFAbsoluteTimeGetCurrent()
            if !event.hasPreciseScrollingDeltas {
                // Standard notched mouse wheel: flip 1 page per tick with brief debounce
                guard now - lastWheelFlipTime > 0.22 else { return true }
                lastWheelFlipTime = now
                if primaryDelta < 0 {
                    flipNext()
                } else {
                    flipPrevious()
                }
                return true
            } else {
                // Smooth-scrolling third-party mouse driver (e.g. Logitech / Mos / LinearMouse)
                if now - lastWheelEventTime > 0.35 || (wheelAccumulatedDelta != 0 && (wheelAccumulatedDelta > 0) != (primaryDelta > 0)) {
                    wheelAccumulatedDelta = 0
                }
                lastWheelEventTime = now
                wheelAccumulatedDelta += primaryDelta
                guard now - lastWheelFlipTime > 0.26 else {
                    wheelAccumulatedDelta = 0
                    return true
                }
                if abs(wheelAccumulatedDelta) >= 28 {
                    let dir = wheelAccumulatedDelta
                    wheelAccumulatedDelta = 0
                    lastWheelFlipTime = now
                    if dir < 0 {
                        flipNext()
                    } else {
                        flipPrevious()
                    }
                }
                return true
            }
        }

        // Ignore post-gesture inertia momentum once gesture finished
        if event.momentumPhase != [] {
            return true
        }

        if event.phase == .began || event.phase == .mayBegin {
            swipeAccumulatedX = 0
            swipeAccumulatedY = 0
            swipeDidFlipInGesture = false
            return false
        }

        if event.phase == .changed {
            // Horizontal two-finger trackpad / Magic Mouse swipe (live rubber-band follow)
            if abs(dx) >= abs(dy) * 0.7 || abs(swipeAccumulatedX) > 6 {
                if store.openFolderID != nil {
                    swipeAccumulatedX += dx
                    if !swipeDidFlipInGesture && abs(swipeAccumulatedX) > 70 {
                        swipeDidFlipInGesture = true
                        if swipeAccumulatedX < 0 {
                            flipNext()
                        } else {
                            flipPrevious()
                        }
                    }
                    return true
                }

                let atLeftBound = store.currentPageIndex == 0 && (swipeAccumulatedX + dx) > 0
                let atRightBound = store.currentPageIndex >= store.currentPages.count - 1 && (swipeAccumulatedX + dx) < 0
                let damping: CGFloat = (atLeftBound || atRightBound) ? 0.25 : 1.05
                swipeAccumulatedX += dx * damping
                viewModel.swipeState.horizontalSwipeOffset = swipeAccumulatedX
                return true
            }

            // Vertical trackpad / Magic Mouse scroll also flips pages cleanly (1 page per gesture)
            swipeAccumulatedY += dy
            if !swipeDidFlipInGesture && abs(swipeAccumulatedY) > 65 {
                swipeDidFlipInGesture = true
                if swipeAccumulatedY < 0 {
                    flipNext()
                } else {
                    flipPrevious()
                }
            }
            return true
        }

        if event.phase == .ended || event.phase == .cancelled {
            let finalOffsetX = swipeAccumulatedX
            swipeAccumulatedX = 0
            swipeAccumulatedY = 0
            if store.openFolderID == nil && abs(finalOffsetX) > 1 {
                let threshold: CGFloat = 75
                if finalOffsetX < -threshold && store.currentPageIndex < store.currentPages.count - 1 {
                    store.currentPageIndex += 1
                } else if finalOffsetX > threshold && store.currentPageIndex > 0 {
                    store.currentPageIndex -= 1
                }
                withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 0.88)) {
                    viewModel.swipeState.horizontalSwipeOffset = 0
                }
            }
            return abs(finalOffsetX) > 4 || swipeDidFlipInGesture
        }

        return false
    }

    private func flipNext() {
        if let folder = store.openFolder {
            let canvasSize = panel?.contentView?.bounds.size ?? NSScreen.main?.frame.size ?? CGSize(width: 1440, height: 900)
            let cfg = ConfigStore.shared.config.launchpad
            let gm = LaunchpadGridMetrics.compute(canvasSize: canvasSize, safeInsets: viewModel.safeInsets, config: cfg)
            let fm = LaunchpadFolderMetrics.compute(canvasSize: canvasSize, gridMetrics: gm, config: cfg, appCount: folder.apps.count)
            let maxP = max(0, Int(ceil(Double(folder.apps.count) / Double(fm.perPage))) - 1)
            withAnimation(.easeOut(duration: 0.18)) {
                viewModel.folderPageIndex = min(maxP, viewModel.folderPageIndex + 1)
            }
        } else {
            store.goToNextPage()
        }
    }

    private func flipPrevious() {
        if store.openFolderID != nil {
            withAnimation(.easeOut(duration: 0.18)) {
                viewModel.folderPageIndex = max(0, viewModel.folderPageIndex - 1)
            }
        } else {
            store.goToPreviousPage()
        }
    }

    // MARK: - Native Context Menus

    private func presentMenu(_ menu: NSMenu, at windowPoint: CGPoint) {
        guard let contentView = panel?.contentView else { return }
        menu.delegate = self
        isContextMenuOpen = true
        let viewPoint = contentView.convert(windowPoint, from: nil)
        menu.popUp(positioning: nil, at: viewPoint, in: contentView)
    }

    public func menuDidClose(_ menu: NSMenu) {
        isContextMenuOpen = false
    }

    private func showBackgroundContextMenu(at windowPoint: CGPoint) {
        let menu = NSMenu()

        let sceneSubmenu = NSMenu()
        for scene in store.scenes {
            let item = NSMenuItem(title: scene.name, action: #selector(handleMenuSwitchScene(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = scene.id
            item.state = (scene.id == store.activeSceneID) ? .on : .off
            sceneSubmenu.addItem(item)
        }
        let sceneRoot = NSMenuItem(title: "切换场景", action: nil, keyEquivalent: "")
        sceneRoot.submenu = sceneSubmenu
        menu.addItem(sceneRoot)

        menu.addItem(.separator())

        let refreshItem = NSMenuItem(title: "刷新应用列表", action: #selector(handleMenuRefreshApps), keyEquivalent: "")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let compactItem = NSMenuItem(title: "紧凑页面（整理）", action: #selector(handleMenuCompactPages), keyEquivalent: "")
        compactItem.target = self
        menu.addItem(compactItem)

        let freeLayoutItem = NSMenuItem(title: "自由布局", action: #selector(handleMenuToggleFreeLayout), keyEquivalent: "")
        freeLayoutItem.target = self
        freeLayoutItem.state = ConfigStore.shared.config.launchpad.freeLayout ? .on : .off
        menu.addItem(freeLayoutItem)

        let widgetsItem = NSMenuItem(title: "显示小组件栏", action: #selector(handleMenuToggleWidgets), keyEquivalent: "")
        widgetsItem.target = self
        widgetsItem.state = ConfigStore.shared.config.launchpad.widgetsEnabled ? .on : .off
        menu.addItem(widgetsItem)

        if ConfigStore.shared.config.launchpad.widgetsEnabled && !ConfigStore.shared.config.launchpad.widgetPositions.isEmpty {
            let resetWidgetsItem = NSMenuItem(title: "重置所有小组件位置", action: #selector(handleMenuResetAllWidgetPositions), keyEquivalent: "")
            resetWidgetsItem.target = self
            menu.addItem(resetWidgetsItem)
        }

        menu.addItem(.separator())

        let inlineSettings = NSMenuItem(title: "启动台设置...", action: #selector(handleMenuInlineSettings), keyEquivalent: ",")
        inlineSettings.target = self
        menu.addItem(inlineSettings)

        let mainSettings = NSMenuItem(title: "打开 Sabeeer 偏好设置...", action: #selector(handleMenuMainSettings), keyEquivalent: "")
        mainSettings.target = self
        menu.addItem(mainSettings)

        let closeItem = NSMenuItem(title: "关闭启动台", action: #selector(handleMenuClose), keyEquivalent: "")
        closeItem.target = self
        menu.addItem(closeItem)

        presentMenu(menu, at: windowPoint)
    }

    private func showAppContextMenu(
        appPath: String,
        pageIndex: Int?,
        slotIndex: Int?,
        folderID: UUID?,
        at windowPoint: CGPoint
    ) {
        let appName = store.installedApps[appPath]?.displayName ?? URL(fileURLWithPath: appPath).deletingPathExtension().lastPathComponent
        let menu = NSMenu()

        let openItem = NSMenuItem(title: "打开「\(appName)」", action: #selector(handleMenuOpenApp(_:)), keyEquivalent: "")
        openItem.target = self
        openItem.representedObject = appPath
        menu.addItem(openItem)

        let revealItem = NSMenuItem(title: "在访达中显示", action: #selector(handleMenuRevealApp(_:)), keyEquivalent: "")
        revealItem.target = self
        revealItem.representedObject = appPath
        menu.addItem(revealItem)

        menu.addItem(.separator())

        if let folderID {
            let extractItem = NSMenuItem(title: "移出文件夹", action: #selector(handleMenuExtractFromFolder(_:)), keyEquivalent: "")
            extractItem.target = self
            extractItem.representedObject = (appPath, folderID)
            menu.addItem(extractItem)
        } else if let pageIndex, let slotIndex {
            let pageSub = NSMenu()
            let total = store.currentPages.count
            for p in 0..<total {
                let pItem = NSMenuItem(title: "第 \(p + 1) 页", action: #selector(handleMenuMoveToPage(_:)), keyEquivalent: "")
                pItem.target = self
                pItem.representedObject = (pageIndex, slotIndex, p)
                pItem.isEnabled = (p != pageIndex)
                pageSub.addItem(pItem)
            }
            pageSub.addItem(.separator())
            let newPageItem = NSMenuItem(title: "新建页面（第 \(total + 1) 页）", action: #selector(handleMenuMoveToPage(_:)), keyEquivalent: "")
            newPageItem.target = self
            newPageItem.representedObject = (pageIndex, slotIndex, total)
            pageSub.addItem(newPageItem)

            let movePageRoot = NSMenuItem(title: "移动到页面", action: nil, keyEquivalent: "")
            movePageRoot.submenu = pageSub
            menu.addItem(movePageRoot)

            let folders = store.allFoldersInActiveScene
            if !folders.isEmpty {
                let folderSub = NSMenu()
                for folder in folders {
                    let fItem = NSMenuItem(title: folder.name, action: #selector(handleMenuAddToFolder(_:)), keyEquivalent: "")
                    fItem.target = self
                    fItem.representedObject = (pageIndex, slotIndex, folder.id)
                    folderSub.addItem(fItem)
                }
                let moveFolderRoot = NSMenuItem(title: "移至文件夹", action: nil, keyEquivalent: "")
                moveFolderRoot.submenu = folderSub
                menu.addItem(moveFolderRoot)
            }
        }

        menu.addItem(.separator())

        let hideItem = NSMenuItem(title: "隐藏此 App", action: #selector(handleMenuHideApp(_:)), keyEquivalent: "")
        hideItem.target = self
        hideItem.representedObject = appPath
        menu.addItem(hideItem)

        presentMenu(menu, at: windowPoint)
    }

    private func showFolderContextMenu(folder: LaunchpadFolder, pageIndex: Int, slotIndex: Int, at windowPoint: CGPoint) {
        let menu = NSMenu()

        let openItem = NSMenuItem(title: "打开文件夹", action: #selector(handleMenuOpenFolder(_:)), keyEquivalent: "")
        openItem.target = self
        openItem.representedObject = folder.id
        menu.addItem(openItem)

        let renameItem = NSMenuItem(title: "重命名文件夹...", action: #selector(handleMenuRenameFolder(_:)), keyEquivalent: "")
        renameItem.target = self
        renameItem.representedObject = folder
        menu.addItem(renameItem)

        let dissolveItem = NSMenuItem(title: "解散文件夹", action: #selector(handleMenuDissolveFolder(_:)), keyEquivalent: "")
        dissolveItem.target = self
        dissolveItem.representedObject = folder.id
        menu.addItem(dissolveItem)

        menu.addItem(.separator())

        let pageSub = NSMenu()
        let total = store.currentPages.count
        for p in 0..<total {
            let pItem = NSMenuItem(title: "第 \(p + 1) 页", action: #selector(handleMenuMoveToPage(_:)), keyEquivalent: "")
            pItem.target = self
            pItem.representedObject = (pageIndex, slotIndex, p)
            pItem.isEnabled = (p != pageIndex)
            pageSub.addItem(pItem)
        }
        let newPageItem = NSMenuItem(title: "新建页面（第 \(total + 1) 页）", action: #selector(handleMenuMoveToPage(_:)), keyEquivalent: "")
        newPageItem.target = self
        newPageItem.representedObject = (pageIndex, slotIndex, total)
        pageSub.addItem(newPageItem)

        let movePageRoot = NSMenuItem(title: "移动到页面", action: nil, keyEquivalent: "")
        movePageRoot.submenu = pageSub
        menu.addItem(movePageRoot)

        presentMenu(menu, at: windowPoint)
    }

    private func showWidgetContextMenu(for kind: LaunchpadWidgetKind, at windowPoint: CGPoint) {
        let cfg = ConfigStore.shared.config.launchpad
        let clickCfg = cfg.widgetClickConfig(for: kind)
        let menu = NSMenu()

        // 1. Primary action item
        if clickCfg.mode == .openApp && !clickCfg.appPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let appName = LaunchpadWidgetHelpers.appDisplayName(for: clickCfg.appPath)
            let openItem = NSMenuItem(title: "打开「\(appName)」", action: #selector(handleMenuOpenApp(_:)), keyEquivalent: "")
            openItem.target = self
            openItem.representedObject = clickCfg.appPath
            menu.addItem(openItem)
        } else if clickCfg.mode == .defaultAction {
            let runDefault = NSMenuItem(title: kind.defaultClickDescription, action: #selector(handleMenuTriggerWidgetDefault(_:)), keyEquivalent: "")
            runDefault.target = self
            runDefault.representedObject = kind
            menu.addItem(runDefault)
        }

        // Preserve convenient built-in actions for Weather, Network & Agy Quota even when click action is customized
        if kind == .weather && clickCfg.mode != .defaultAction {
            let refreshWeather = NSMenuItem(title: "立即刷新天气", action: #selector(handleMenuTriggerWidgetDefault(_:)), keyEquivalent: "")
            refreshWeather.target = self
            refreshWeather.representedObject = kind
            menu.addItem(refreshWeather)
        } else if kind == .network && clickCfg.mode != .defaultAction {
            let ip = LaunchpadWidgetStore.shared.network.localIP
            let copyIP = NSMenuItem(title: ip == "--" ? "复制本机 IP" : "复制本机 IP（\(ip)）", action: #selector(handleMenuTriggerWidgetDefault(_:)), keyEquivalent: "")
            copyIP.target = self
            copyIP.representedObject = kind
            copyIP.isEnabled = (ip != "--")
            menu.addItem(copyIP)
        } else if kind == .agyQuota && clickCfg.mode != .defaultAction {
            let refreshAgy = NSMenuItem(title: "立即刷新 Agy 额度", action: #selector(handleMenuTriggerWidgetDefault(_:)), keyEquivalent: "")
            refreshAgy.target = self
            refreshAgy.representedObject = kind
            menu.addItem(refreshAgy)
        } else if kind == .codexQuota && clickCfg.mode != .defaultAction {
            let refreshCodex = NSMenuItem(title: "立即刷新 Codex 额度", action: #selector(handleMenuTriggerWidgetDefault(_:)), keyEquivalent: "")
            refreshCodex.target = self
            refreshCodex.representedObject = kind
            menu.addItem(refreshCodex)
        } else if kind == .claudeQuota && clickCfg.mode != .defaultAction {
            let refreshClaude = NSMenuItem(title: "立即刷新 Claude 额度", action: #selector(handleMenuTriggerWidgetDefault(_:)), keyEquivalent: "")
            refreshClaude.target = self
            refreshClaude.representedObject = kind
            menu.addItem(refreshClaude)
        }

        if !menu.items.isEmpty {
            menu.addItem(.separator())
        }

        // 1b. Widget card style toggle (Compact Pill vs. iPhone-style Square)
        let currentStyle = cfg.widgetStyle(for: kind)
        let nextStyle: LaunchpadWidgetStyle = (currentStyle == .compact) ? .square : .compact
        let styleTitle = (nextStyle == .square) ? "切换为方块样式" : "切换为长条样式"
        let toggleStyleItem = NSMenuItem(title: styleTitle, action: #selector(handleMenuSetWidgetStyle(_:)), keyEquivalent: "")
        toggleStyleItem.target = self
        toggleStyleItem.representedObject = (kind, nextStyle)
        menu.addItem(toggleStyleItem)

        // 2. Click Action Configuration Submenu
        let actionSubmenu = NSMenu()

        let pickItem = NSMenuItem(title: "选择 App...", action: #selector(handleMenuPickAppForWidget(_:)), keyEquivalent: "")
        pickItem.target = self
        pickItem.representedObject = kind
        actionSubmenu.addItem(pickItem)

        actionSubmenu.addItem(.separator())

        let defaultModeItem = NSMenuItem(title: "默认行为（\(kind.defaultClickDescription)）", action: #selector(handleMenuSetWidgetClickMode(_:)), keyEquivalent: "")
        defaultModeItem.target = self
        defaultModeItem.representedObject = (kind, LaunchpadWidgetClickConfig(mode: .defaultAction, appPath: ""))
        defaultModeItem.state = (clickCfg.mode == .defaultAction) ? .on : .off
        actionSubmenu.addItem(defaultModeItem)

        let noneModeItem = NSMenuItem(title: "无动作", action: #selector(handleMenuSetWidgetClickMode(_:)), keyEquivalent: "")
        noneModeItem.target = self
        noneModeItem.representedObject = (kind, LaunchpadWidgetClickConfig(mode: .none, appPath: ""))
        noneModeItem.state = (clickCfg.mode == .none) ? .on : .off
        actionSubmenu.addItem(noneModeItem)

        var shownPaths = Set<String>()
        var quickApps: [String] = []
        if clickCfg.mode == .openApp, !clickCfg.appPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            quickApps.append(clickCfg.appPath)
            shownPaths.insert(clickCfg.appPath)
        }
        for recPath in LaunchpadWidgetHelpers.recommendedAppPaths(for: kind) where !shownPaths.contains(recPath) {
            quickApps.append(recPath)
            shownPaths.insert(recPath)
        }

        if !quickApps.isEmpty {
            actionSubmenu.addItem(.separator())
            for appPath in quickApps {
                let appName = LaunchpadWidgetHelpers.appDisplayName(for: appPath)
                let appItem = NSMenuItem(title: appName, action: #selector(handleMenuSetWidgetClickMode(_:)), keyEquivalent: "")
                appItem.target = self
                appItem.representedObject = (kind, LaunchpadWidgetClickConfig(mode: .openApp, appPath: appPath))
                appItem.state = (clickCfg.mode == .openApp && clickCfg.appPath == appPath) ? .on : .off
                let icon = LaunchpadIconCache.shared.miniIcon(forPath: appPath).copy() as? NSImage
                icon?.size = NSSize(width: 16, height: 16)
                appItem.image = icon
                actionSubmenu.addItem(appItem)
            }
        }

        let actionRoot = NSMenuItem(title: "设置点击打开的 App", action: nil, keyEquivalent: "")
        actionRoot.submenu = actionSubmenu
        menu.addItem(actionRoot)

        menu.addItem(.separator())

        // 3. Position Reset & Visibility
        let resetOne = NSMenuItem(title: "重置此小组件位置", action: #selector(handleMenuResetWidgetPosition(_:)), keyEquivalent: "")
        resetOne.target = self
        resetOne.representedObject = kind
        resetOne.isEnabled = (cfg.customWidgetPosition(for: kind) != nil)
        menu.addItem(resetOne)

        let resetAll = NSMenuItem(title: "重置所有小组件位置", action: #selector(handleMenuResetAllWidgetPositions), keyEquivalent: "")
        resetAll.target = self
        resetAll.isEnabled = !cfg.widgetPositions.isEmpty
        menu.addItem(resetAll)

        let hideWidget = NSMenuItem(title: "隐藏「\(kind.displayName)」小组件", action: #selector(handleMenuHideWidget(_:)), keyEquivalent: "")
        hideWidget.target = self
        hideWidget.representedObject = kind
        menu.addItem(hideWidget)

        menu.addItem(.separator())

        let widgetSettings = NSMenuItem(title: "小组件设置...", action: #selector(handleMenuOpenWidgetSettings), keyEquivalent: "")
        widgetSettings.target = self
        menu.addItem(widgetSettings)

        presentMenu(menu, at: windowPoint)
    }

    private func pickAppForWidget(_ kind: LaunchpadWidgetKind) {
        isModalPanelOpen = true
        let openPanel = NSOpenPanel()
        openPanel.title = "选择点击「\(kind.displayName)」时打开的 App"
        openPanel.prompt = "选择应用"
        openPanel.canChooseFiles = true
        openPanel.canChooseDirectories = false
        openPanel.allowsMultipleSelection = false
        openPanel.allowedContentTypes = [.application]
        openPanel.directoryURL = URL(fileURLWithPath: "/Applications")
        openPanel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 20)

        let response = openPanel.runModal()
        isModalPanelOpen = false

        if response == .OK, let url = openPanel.url {
            ConfigStore.shared.config.launchpad.setWidgetClickConfig(
                LaunchpadWidgetClickConfig(mode: .openApp, appPath: url.path),
                for: kind
            )
        }

        if isVisible {
            NSApp.activate(ignoringOtherApps: true)
            panel?.makeKeyAndOrderFront(nil)
        }
    }

    // MARK: - Context Menu Action Selectors

    @objc private func handleMenuSwitchScene(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        store.switchScene(to: id)
    }

    @objc private func handleMenuRefreshApps() {
        store.refreshInstalledApps()
    }

    @objc private func handleMenuCompactPages() {
        store.compactPages()
    }

    @objc private func handleMenuToggleFreeLayout() {
        ConfigStore.shared.config.launchpad.freeLayout.toggle()
    }

    @objc private func handleMenuToggleWidgets() {
        let next = !ConfigStore.shared.config.launchpad.widgetsEnabled
        ConfigStore.shared.config.launchpad.widgetsEnabled = next
        if next && isVisible {
            LaunchpadWidgetStore.shared.startLiveUpdates()
        } else {
            LaunchpadWidgetStore.shared.stopLiveUpdates()
        }
    }

    @objc private func handleMenuInlineSettings() {
        store.openFolderID = nil
        viewModel.inlineSettingsInitialTab = .general
        viewModel.isOverlaySettingsPresented = true
    }

    @objc private func handleMenuOpenWidgetSettings() {
        store.openFolderID = nil
        viewModel.inlineSettingsInitialTab = .widgets
        viewModel.isOverlaySettingsPresented = true
    }

    @objc private func handleMenuTriggerWidgetDefault(_ sender: NSMenuItem) {
        guard let kind = sender.representedObject as? LaunchpadWidgetKind else { return }
        switch kind {
        case .clock:
            viewModel.onWidgetAction?(.openApp("/System/Applications/Calendar.app"))
        case .analogClock:
            viewModel.onWidgetAction?(.openApp("/System/Applications/Clock.app"))
        case .digitalClock:
            viewModel.onWidgetAction?(.openApp("/System/Applications/Clock.app"))
        case .weather:
            LaunchpadWidgetStore.shared.refreshWeather(force: true)
        case .disk:
            viewModel.onWidgetAction?(.openURL("x-apple.systempreferences:com.apple.settings.Storage"))
        case .ssdHealth:
            viewModel.onWidgetAction?(.openApp("/System/Applications/Utilities/Disk Utility.app"))
        case .battery:
            viewModel.onWidgetAction?(.openBatterySettings)
        case .system:
            viewModel.onWidgetAction?(.openApp("/System/Applications/Utilities/Activity Monitor.app"))
        case .network:
            let ip = LaunchpadWidgetStore.shared.network.localIP
            guard ip != "--" else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(ip, forType: .string)
        case .agyQuota:
            LaunchpadWidgetStore.shared.refreshAgyQuota(force: true)
        case .codexQuota:
            LaunchpadWidgetStore.shared.refreshCodexQuota(force: true)
        case .claudeQuota:
            LaunchpadWidgetStore.shared.refreshClaudeQuota(force: true)
        }
    }

    @objc private func handleMenuPickAppForWidget(_ sender: NSMenuItem) {
        guard let kind = sender.representedObject as? LaunchpadWidgetKind else { return }
        isModalPanelOpen = true
        DispatchQueue.main.async { [weak self] in
            self?.pickAppForWidget(kind)
        }
    }

    @objc private func handleMenuSetWidgetStyle(_ sender: NSMenuItem) {
        guard let (kind, style) = sender.representedObject as? (LaunchpadWidgetKind, LaunchpadWidgetStyle) else { return }
        ConfigStore.shared.config.launchpad.setWidgetStyle(style, for: kind)
    }

    @objc private func handleMenuSetWidgetClickMode(_ sender: NSMenuItem) {
        guard let (kind, clickConfig) = sender.representedObject as? (LaunchpadWidgetKind, LaunchpadWidgetClickConfig) else { return }
        ConfigStore.shared.config.launchpad.setWidgetClickConfig(clickConfig, for: kind)
    }

    @objc private func handleMenuResetWidgetPosition(_ sender: NSMenuItem) {
        guard let kind = sender.representedObject as? LaunchpadWidgetKind else { return }
        ConfigStore.shared.config.launchpad.setCustomWidgetPosition(nil, for: kind)
    }

    @objc private func handleMenuResetAllWidgetPositions() {
        ConfigStore.shared.config.launchpad.resetAllWidgetPositions()
    }

    @objc private func handleMenuHideWidget(_ sender: NSMenuItem) {
        guard let kind = sender.representedObject as? LaunchpadWidgetKind else { return }
        ConfigStore.shared.config.launchpad.enabledWidgets.removeAll { $0 == kind }
        if ConfigStore.shared.config.launchpad.enabledWidgets.isEmpty {
            LaunchpadWidgetStore.shared.stopLiveUpdates()
        }
    }

    @objc private func handleMenuMainSettings() {
        hide(animated: false)
        onOpenMainSettings?()
    }

    @objc private func handleMenuClose() {
        hide(animated: true)
    }

    @objc private func handleMenuOpenApp(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        hide(animated: true)
        store.launchApp(path: path)
    }

    @objc private func handleMenuRevealApp(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        hide(animated: false)
        store.revealAppInFinder(path: path)
    }

    @objc private func handleMenuHideApp(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        store.hideApp(path: path)
    }

    @objc private func handleMenuExtractFromFolder(_ sender: NSMenuItem) {
        guard let (appPath, folderID) = sender.representedObject as? (String, UUID) else { return }
        store.extractAppFromFolder(appPath: appPath, folderID: folderID, toPage: store.currentPageIndex)
    }

    @objc private func handleMenuMoveToPage(_ sender: NSMenuItem) {
        guard let (srcPage, srcSlot, dstPage) = sender.representedObject as? (Int, Int, Int) else { return }
        store.moveItemToPage(sourcePage: srcPage, sourceIndex: srcSlot, destinationPage: dstPage)
        store.goToPage(dstPage)
    }

    @objc private func handleMenuAddToFolder(_ sender: NSMenuItem) {
        guard let (srcPage, srcSlot, folderID) = sender.representedObject as? (Int, Int, UUID) else { return }
        store.addAppToFolder(sourcePage: srcPage, sourceIndex: srcSlot, targetFolderID: folderID)
    }

    @objc private func handleMenuOpenFolder(_ sender: NSMenuItem) {
        guard let folderID = sender.representedObject as? UUID else { return }
        viewModel.folderPageIndex = 0
        viewModel.isEditingFolderName = false
        withAnimation(.easeOut(duration: 0.20)) {
            store.openFolderID = folderID
        }
    }

    @objc private func handleMenuRenameFolder(_ sender: NSMenuItem) {
        guard let folder = sender.representedObject as? LaunchpadFolder else { return }
        viewModel.folderPageIndex = 0
        withAnimation(.easeOut(duration: 0.20)) {
            store.openFolderID = folder.id
        }
        viewModel.beginFolderRename(folder)
    }

    @objc private func handleMenuDissolveFolder(_ sender: NSMenuItem) {
        guard let folderID = sender.representedObject as? UUID else { return }
        store.dissolveFolder(folderID: folderID)
    }
}
