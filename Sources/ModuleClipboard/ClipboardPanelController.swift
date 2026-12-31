import AppKit
import Foundation
import ImageIO
import MacSaberCore
import MacSaberShared
import SwiftUI
import UniformTypeIdentifiers

private final class ClipboardFloatingPanel: NSPanel {
    var onKeyDown: ((NSEvent) -> Bool)?
    var onScrollWheel: ((NSEvent) -> Bool)?
    var onRightClick: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKeyDown?(event) == true {
            return
        }
        if event.type == .scrollWheel, onScrollWheel?(event) == true {
            return
        }
        if event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) {
            if onRightClick?(event) == true {
                return
            }
        }
        super.sendEvent(event)
    }
}

@MainActor
public final class ClipboardPanelController: NSObject, NSMenuDelegate {
    private var panel: ClipboardFloatingPanel?
    private let visualEffectView = NSVisualEffectView()
    private var hostingView: NSView?
    private let viewModel = ClipboardPanelViewModel()

    private var previousApp: NSRunningApplication?
    private var lastMouseLocation: NSPoint = .zero
    private var globalMouseMonitor: Any?
    private var resignKeyObserver: Any?
    private var spaceObserver: Any?
    private var isContextMenuOpen = false
    private var isModalOpen = false
    private var currentRenderedStyle: ClipboardDisplayStyle?
    private var visibilityAnimationID: UInt64 = 0
    private var isHidingPanel = false

    private static let floatingRoundedMaskImage = makeRoundedMaskImage(cornerRadius: 14)

    public var onOpenSettings: (() -> Void)?

    public var isVisible: Bool {
        guard let panel else { return false }
        return panel.isVisible && !isHidingPanel
    }

    public override init() {
        super.init()
        wireViewModel()
        setupPanel()
    }

    private func wireViewModel() {
        viewModel.onPaste = { [weak self] item, plainTextOnly in
            self?.performPaste(item, plainTextOnly: plainTextOnly)
        }
        viewModel.onCopyOnly = { [weak self] item, plainTextOnly in
            self?.performCopyOnly(item, plainTextOnly: plainTextOnly)
        }
        viewModel.onContextMenu = { [weak self] item, view, point in
            self?.showContextMenu(for: item, in: view, at: point)
        }
        viewModel.onRequestRename = { [weak self] item in
            self?.promptRename(for: item)
        }
        viewModel.onRequestEdit = { [weak self] item in
            self?.promptEditText(for: item)
        }
        viewModel.onRequestNewPinboard = { [weak self] in
            self?.promptNewPinboard(assignTo: nil)
        }
        viewModel.onSwitchStyle = { [weak self] newStyle in
            ConfigStore.shared.config.clipboard.displayStyle = newStyle
            self?.relayoutForCurrentConfig(animated: true)
        }
        viewModel.onSwitchEdgePosition = { [weak self] newEdge in
            ConfigStore.shared.config.clipboard.edgePosition = newEdge
            self?.relayoutForCurrentConfig(animated: true)
        }
        viewModel.onOpenSettings = { [weak self] in
            self?.hide()
            self?.onOpenSettings?()
        }
        viewModel.onClose = { [weak self] in
            self?.hide()
        }
        viewModel.onFocusSearchField = { [weak self] in
            self?.focusSearchField()
        }
    }

    private func setupPanel() {
        let p = ClipboardFloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 320),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .popUpMenu
        p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = false
        p.autorecalculatesKeyViewLoop = false

        p.onKeyDown = { [weak self] event in
            self?.handleKeyDown(event) ?? false
        }
        p.onScrollWheel = { [weak self] event in
            self?.handleScrollWheel(event) ?? false
        }
        p.onRightClick = { [weak self] event in
            self?.handlePanelRightClick(event) ?? false
        }

        visualEffectView.material = .hudWindow
        visualEffectView.blendingMode = .behindWindow
        visualEffectView.state = .active
        visualEffectView.wantsLayer = true
        visualEffectView.layer?.masksToBounds = true
        visualEffectView.layer?.borderWidth = 0.5
        visualEffectView.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor

        p.contentView = visualEffectView
        panel = p
        rebuildHostingViewIfNeeded()
    }

    // MARK: - Show / Hide / Toggle

    public func toggle() {
        if isVisible {
            hide()
        } else {
            show()
        }
    }

    public func show() {
        guard let panel else { return }

        visibilityAnimationID &+= 1
        isHidingPanel = false

        if !panel.isVisible || panel.alphaValue < 0.99 {
            let front = NSWorkspace.shared.frontmostApplication
            if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                previousApp = front
            }
            lastMouseLocation = NSEvent.mouseLocation
        }

        viewModel.resetForShow(initialMouseLocation: lastMouseLocation)
        rebuildHostingViewIfNeeded()

        let cfg = ConfigStore.shared.config.clipboard
        let targetFrame = computeTargetFrame(style: cfg.displayStyle, edge: cfg.edgePosition)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        applyPanelChrome(style: cfg.displayStyle, edge: cfg.edgePosition)

        // Pre-size & flush SwiftUI layout once at exact target dimensions so the slide animation is pure WindowServer translation
        if panel.frame.size != targetFrame.size {
            panel.setFrame(targetFrame, display: false)
        }
        visualEffectView.layoutSubtreeIfNeeded()

        let startOrigin: NSPoint
        if reduceMotion {
            startOrigin = targetFrame.origin
        } else if cfg.displayStyle == .edgeDock {
            startOrigin = offscreenOrigin(for: targetFrame, edge: cfg.edgePosition, distance: 36)
        } else {
            startOrigin = NSPoint(x: targetFrame.origin.x, y: targetFrame.origin.y + 8)
        }

        panel.setFrameOrigin(startOrigin)
        panel.alphaValue = 0.0
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(nil)
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.viewModel.isSearchActive else { return }
            self.panel?.makeFirstResponder(nil)
        }

        let duration: TimeInterval = (cfg.displayStyle == .edgeDock) ? 0.16 : 0.13
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = reduceMotion ? 0.10 : duration
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1.0)
            if startOrigin != targetFrame.origin {
                // display: false translates the pre-laid-out backing store without redrawing views every frame
                panel.animator().setFrame(targetFrame, display: false)
            }
            panel.animator().alphaValue = 1.0
        }

        installDismissMonitors()
    }

    public func hide(animated: Bool = true) {
        guard let panel, panel.isVisible else { return }
        removeDismissMonitors()

        visibilityAnimationID &+= 1
        let animID = visibilityAnimationID

        if !animated {
            isHidingPanel = false
            panel.orderOut(nil)
            panel.alphaValue = 1.0
            return
        }

        isHidingPanel = true
        let cfg = ConfigStore.shared.config.clipboard
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        if cfg.displayStyle == .edgeDock && !reduceMotion {
            let endOrigin = offscreenOrigin(for: panel.frame, edge: cfg.edgePosition, distance: 28)
            let endFrame = NSRect(origin: endOrigin, size: panel.frame.size)
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.13
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0.0, 1.0, 1.0)
                panel.animator().setFrame(endFrame, display: false)
                panel.animator().alphaValue = 0.0
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.visibilityAnimationID == animID else { return }
                    self.isHidingPanel = false
                    panel.orderOut(nil)
                    panel.alphaValue = 1.0
                }
            })
        } else {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.11
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                panel.animator().alphaValue = 0.0
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.visibilityAnimationID == animID else { return }
                    self.isHidingPanel = false
                    panel.orderOut(nil)
                    panel.alphaValue = 1.0
                }
            })
        }
    }

    private func relayoutForCurrentConfig(animated: Bool) {
        guard let panel, panel.isVisible, !isHidingPanel else { return }
        visibilityAnimationID &+= 1
        rebuildHostingViewIfNeeded()
        let cfg = ConfigStore.shared.config.clipboard
        applyPanelChrome(style: cfg.displayStyle, edge: cfg.edgePosition)
        let targetFrame = computeTargetFrame(style: cfg.displayStyle, edge: cfg.edgePosition)
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.20
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1.0)
                panel.animator().setFrame(targetFrame, display: true)
            }
        } else {
            panel.setFrame(targetFrame, display: true)
        }
    }

    private func rebuildHostingViewIfNeeded() {
        let style = ConfigStore.shared.config.clipboard.displayStyle
        if currentRenderedStyle == style, hostingView != nil {
            return
        }
        hostingView?.removeFromSuperview()

        let rootView: AnyView
        switch style {
        case .edgeDock:
            rootView = AnyView(ClipboardEdgeContentView(viewModel: viewModel).sabeeerDisableFocusRing())
        case .floatingStrip:
            rootView = AnyView(ClipboardFloatingStripView(viewModel: viewModel).sabeeerDisableFocusRing())
        }

        let hv = NSHostingView(rootView: rootView)
        hv.translatesAutoresizingMaskIntoConstraints = false
        visualEffectView.addSubview(hv)
        NSLayoutConstraint.activate([
            hv.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            hv.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            hv.topAnchor.constraint(equalTo: visualEffectView.topAnchor),
            hv.bottomAnchor.constraint(equalTo: visualEffectView.bottomAnchor),
        ])
        hostingView = hv
        currentRenderedStyle = style
    }

    private func applyPanelChrome(style: ClipboardDisplayStyle, edge: ClipboardEdgePosition) {
        guard let panel else { return }
        switch style {
        case .edgeDock:
            panel.isMovableByWindowBackground = false
            visualEffectView.layer?.cornerRadius = 0
            visualEffectView.maskImage = nil
        case .floatingStrip:
            panel.isMovableByWindowBackground = true
            visualEffectView.layer?.cornerRadius = 14
            visualEffectView.maskImage = Self.floatingRoundedMaskImage
        }
    }

    // MARK: - Frame Calculation

    private func activeScreen() -> NSScreen {
        let mouse = lastMouseLocation == .zero ? NSEvent.mouseLocation : lastMouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens[0]
    }

    private func computeTargetFrame(style: ClipboardDisplayStyle, edge: ClipboardEdgePosition) -> NSRect {
        let screen = activeScreen()
        let full = screen.frame
        let visible = screen.visibleFrame

        switch style {
        case .edgeDock:
            switch edge {
            case .bottom:
                let height: CGFloat = 316
                return NSRect(x: full.minX, y: full.minY, width: full.width, height: height)
            case .top:
                let height: CGFloat = 316
                return NSRect(x: full.minX, y: visible.maxY - height, width: full.width, height: height)
            case .left:
                let width: CGFloat = 308
                return NSRect(x: full.minX, y: visible.minY, width: width, height: visible.height)
            case .right:
                let width: CGFloat = 308
                return NSRect(x: full.maxX - width, y: visible.minY, width: width, height: visible.height)
            }

        case .floatingStrip:
            let width: CGFloat = 368
            let height: CGFloat = 468
            let mouse = lastMouseLocation == .zero ? NSEvent.mouseLocation : lastMouseLocation
            var x = mouse.x + 12
            var y = mouse.y - height + 24

            let margin: CGFloat = 10
            if x + width > visible.maxX - margin {
                x = mouse.x - width - 12
            }
            x = min(max(visible.minX + margin, x), visible.maxX - width - margin)
            y = min(max(visible.minY + margin, y), visible.maxY - height - margin)
            return NSRect(x: round(x), y: round(y), width: width, height: height)
        }
    }

    private func offscreenOrigin(for target: NSRect, edge: ClipboardEdgePosition, distance: CGFloat) -> NSPoint {
        var origin = target.origin
        switch edge {
        case .bottom: origin.y -= distance
        case .top: origin.y += distance
        case .left: origin.x -= distance
        case .right: origin.x += distance
        }
        return origin
    }

    // MARK: - Mouse Wheel (vertical wheel -> horizontal card track)

    private var wheelAccumulator: CGFloat = 0

    private func handleScrollWheel(_ event: NSEvent) -> Bool {
        let cfg = ConfigStore.shared.config.clipboard
        guard cfg.displayStyle == .edgeDock, cfg.edgePosition.isHorizontal else { return false }
        guard viewModel.previewItem == nil else { return false }
        // Native horizontal gestures (trackpad swipe / Shift+wheel / tilt wheel) already work
        guard abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) else { return false }
        guard let contentView = panel?.contentView else { return false }

        let pointInContent = contentView.convert(event.locationInWindow, from: nil)
        if let scrollView = horizontalScrollView(at: pointInContent, in: contentView),
           let converted = Self.verticalToHorizontalScrollEvent(event) {
            scrollView.scrollWheel(with: converted)
            return true
        }

        // Fallback: step selection per wheel notch if no backing NSScrollView is found
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 40 : event.scrollingDeltaY
        wheelAccumulator += delta
        while abs(wheelAccumulator) >= 1 {
            let step = wheelAccumulator > 0 ? -1 : 1
            viewModel.moveSelection(by: step)
            wheelAccumulator += wheelAccumulator > 0 ? -1 : 1
        }
        return true
    }

    private func horizontalScrollView(at point: NSPoint, in root: NSView) -> NSScrollView? {
        func isHorizontallyScrollable(_ sv: NSScrollView) -> Bool {
            guard let doc = sv.documentView else { return false }
            return doc.frame.width > sv.contentView.bounds.width + 1
        }

        // 1. Walk up from the hit-tested view
        var view = root.hitTest(point)
        while let v = view {
            if let sv = v as? NSScrollView, isHorizontallyScrollable(sv) { return sv }
            view = v.superview
        }

        // 2. Deepest scroll view whose frame contains the point
        var best: NSScrollView?
        func search(_ v: NSView) {
            for sub in v.subviews where !sub.isHidden {
                let local = sub.convert(point, from: root)
                guard sub.bounds.contains(local) else { continue }
                if let sv = sub as? NSScrollView, isHorizontallyScrollable(sv) { best = sv }
                search(sub)
            }
        }
        search(root)
        return best
    }

    private static func verticalToHorizontalScrollEvent(_ event: NSEvent) -> NSEvent? {
        guard let cg = event.cgEvent?.copy() else { return nil }
        let intPairs: [(CGEventField, CGEventField)] = [
            (.scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2),
            (.scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2),
        ]
        for (vertical, horizontal) in intPairs {
            cg.setIntegerValueField(horizontal, value: cg.getIntegerValueField(vertical))
            cg.setIntegerValueField(vertical, value: 0)
        }
        cg.setDoubleValueField(
            .scrollWheelEventFixedPtDeltaAxis2,
            value: cg.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        )
        cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 0)
        return NSEvent(cgEvent: cg)
    }

    // MARK: - Single-Point Panel Right-Click (Replaces Per-Card NSViewRepresentable Overlays)

    private func handlePanelRightClick(_ event: NSEvent) -> Bool {
        guard viewModel.previewItem == nil,
              let contentView = panel?.contentView,
              let hostingView
        else { return false }
        // Only intercept right-clicks that actually land on a clipboard card/row.
        // Resolve the exact item from SwiftUI-reported frames rather than hover/selection,
        // so search field, top bar, pinboard tabs, scrollbar and empty space keep native behavior.
        let hostingPoint = hostingView.convert(event.locationInWindow, from: nil)
        let panelPoint = hostingView.isFlipped
            ? hostingPoint
            : NSPoint(x: hostingPoint.x, y: hostingView.bounds.height - hostingPoint.y)
        guard let targetItem = viewModel.item(atPanelPoint: panelPoint, in: viewModel.filteredItems) else {
            return false
        }
        if let idx = viewModel.filteredItems.firstIndex(where: { $0.id == targetItem.id }) {
            viewModel.selectIndex(idx)
        }
        let localPoint = contentView.convert(event.locationInWindow, from: nil)
        showContextMenu(for: targetItem, in: contentView, at: localPoint)
        return true
    }

    // MARK: - Keyboard Navigation

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let keyCode = event.keyCode
        let activeTextView = panel?.firstResponder as? NSTextView
        let isEditingTextField = (activeTextView != nil)

        // Let active IME composition handle keys (Escape, Return, arrows, etc.) natively
        if let activeTextView, activeTextView.hasMarkedText() {
            return false
        }

        // Escape
        if keyCode == 53 {
            if viewModel.previewItem != nil {
                viewModel.previewItem = nil
                return true
            }
            if viewModel.isSearchActive || !viewModel.searchQuery.isEmpty {
                viewModel.searchQuery = ""
                viewModel.isSearchActive = false
                panel?.makeFirstResponder(nil)
                return true
            }
            hide()
            return true
        }

        // Return / Keypad Enter -> Paste (Shift+Return -> Plain text)
        if keyCode == 36 || keyCode == 76 {
            if let item = viewModel.selectedItem {
                let plainOnly = flags.contains(.shift) || ConfigStore.shared.config.clipboard.plainTextByDefault
                performPaste(item, plainTextOnly: plainOnly)
                return true
            }
            return false
        }

        // Arrow keys:
        // - When editing the search field, Left/Right move the text cursor natively.
        // - Up/Down still navigate items so the user can pick results while searching.
        if keyCode == 123 { // Left
            if !isEditingTextField {
                viewModel.moveSelection(by: -1)
                return true
            }
        } else if keyCode == 124 { // Right
            if !isEditingTextField {
                viewModel.moveSelection(by: 1)
                return true
            }
        } else if keyCode == 126 { // Up
            viewModel.moveSelection(by: -1)
            return true
        } else if keyCode == 125 { // Down
            viewModel.moveSelection(by: 1)
            return true
        }

        // Space -> Quick Preview (only when not typing in search field)
        if keyCode == 49 && !isEditingTextField {
            viewModel.togglePreviewForSelected()
            return true
        }

        // Command shortcuts
        if flags.contains(.command) {
            switch keyCode {
            case 3: // Cmd+F -> Search
                viewModel.activateSearch()
                return true
            case 8: // Cmd+C -> Copy only
                if let item = viewModel.selectedItem {
                    performCopyOnly(item, plainTextOnly: flags.contains(.shift))
                    return true
                }
            case 31: // Cmd+O -> Open
                if let item = viewModel.selectedItem {
                    ClipboardStore.shared.openItem(item)
                    hide()
                    return true
                }
            case 15: // Cmd+R -> Rename
                if let item = viewModel.selectedItem {
                    promptRename(for: item)
                    return true
                }
            case 14: // Cmd+E -> Edit
                if let item = viewModel.selectedItem, item.kind != .image && item.kind != .file {
                    promptEditText(for: item)
                    return true
                }
            case 51: // Cmd+Delete -> Delete item
                if let item = viewModel.selectedItem {
                    ClipboardStore.shared.delete(itemID: item.id)
                    return true
                }
            default:
                // Cmd+1 .. Cmd+9 quick paste
                if let digit = Self.digitFromKeyCode(keyCode) {
                    let idx = digit - 1
                    let items = viewModel.filteredItems
                    if idx >= 0 && idx < items.count {
                        let plainOnly = flags.contains(.shift) || ConfigStore.shared.config.clipboard.plainTextByDefault
                        performPaste(items[idx], plainTextOnly: plainOnly)
                        return true
                    }
                }
            }
        }

        return false
    }

    private func focusSearchField() {
        let attemptFocus: () -> Bool = { [weak self] in
            guard let self, let panel = self.panel, let root = self.hostingView else { return false }
            root.layoutSubtreeIfNeeded()
            guard let textField = Self.firstEditableTextField(in: root) else { return false }
            if !panel.isKeyWindow {
                panel.makeKeyAndOrderFront(nil)
            }
            panel.makeFirstResponder(textField)
            if let editor = textField.currentEditor() {
                editor.selectedRange = NSRange(location: 0, length: (textField.stringValue as NSString).length)
            }
            return true
        }

        DispatchQueue.main.async {
            if !attemptFocus() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    _ = attemptFocus()
                }
            }
        }
    }

    private static func firstEditableTextField(in view: NSView) -> NSTextField? {
        if let tf = view as? NSTextField, tf.isEditable, !tf.isHiddenOrHasHiddenAncestor {
            return tf
        }
        for sub in view.subviews {
            if let found = firstEditableTextField(in: sub) {
                return found
            }
        }
        return nil
    }

    private static func digitFromKeyCode(_ keyCode: UInt16) -> Int? {
        switch keyCode {
        case 18: return 1
        case 19: return 2
        case 20: return 3
        case 21: return 4
        case 23: return 5
        case 22: return 6
        case 26: return 7
        case 28: return 8
        case 25: return 9
        default: return nil
        }
    }

    // MARK: - Paste & Copy Actions

    private func performPaste(_ item: ClipboardItem, plainTextOnly: Bool) {
        let target = previousApp
        // Order out synchronously so the previous app immediately regains key focus before Cmd+V fires
        hide(animated: false)
        ClipboardStore.shared.paste(item, plainTextOnly: plainTextOnly, targetApp: target)
    }

    private func performCopyOnly(_ item: ClipboardItem, plainTextOnly: Bool) {
        ClipboardStore.shared.copyToPasteboard(item, plainTextOnly: plainTextOnly)
        viewModel.showToast(plainTextOnly ? "已复制为纯文本" : "已复制到剪贴板")
    }

    // MARK: - Right-Click Context Menu

    private func showContextMenu(for item: ClipboardItem, in view: NSView, at point: NSPoint) {
        let menu = NSMenu()
        menu.delegate = self

        let pasteItem = NSMenuItem(title: "粘贴", action: #selector(menuPaste(_:)), keyEquivalent: "\r")
        pasteItem.target = self
        pasteItem.representedObject = item
        menu.addItem(pasteItem)

        let pastePlainItem = NSMenuItem(title: "粘贴为纯文本", action: #selector(menuPastePlain(_:)), keyEquivalent: "\r")
        pastePlainItem.keyEquivalentModifierMask = [.shift]
        pastePlainItem.target = self
        pastePlainItem.representedObject = item
        menu.addItem(pastePlainItem)

        let previewItem = NSMenuItem(title: "预览", action: #selector(menuPreview(_:)), keyEquivalent: " ")
        previewItem.target = self
        previewItem.representedObject = item
        menu.addItem(previewItem)

        let openItem = NSMenuItem(title: "打开", action: #selector(menuOpen(_:)), keyEquivalent: "o")
        openItem.keyEquivalentModifierMask = [.command]
        openItem.target = self
        openItem.representedObject = item
        menu.addItem(openItem)

        let renameItem = NSMenuItem(title: "重命名", action: #selector(menuRename(_:)), keyEquivalent: "r")
        renameItem.keyEquivalentModifierMask = [.command]
        renameItem.target = self
        renameItem.representedObject = item
        menu.addItem(renameItem)

        if item.kind != .image && item.kind != .file {
            let editItem = NSMenuItem(title: "编辑", action: #selector(menuEdit(_:)), keyEquivalent: "e")
            editItem.keyEquivalentModifierMask = [.command]
            editItem.target = self
            editItem.representedObject = item
            menu.addItem(editItem)
        }

        if item.kind == .image {
            let rotateItem = NSMenuItem(title: "旋转图片", action: #selector(menuRotateImage(_:)), keyEquivalent: "")
            rotateItem.target = self
            rotateItem.representedObject = item
            menu.addItem(rotateItem)

            let ocrItem = NSMenuItem(title: "提取文字", action: #selector(menuExtractText(_:)), keyEquivalent: "")
            ocrItem.target = self
            ocrItem.representedObject = item
            menu.addItem(ocrItem)

            let saveItem = NSMenuItem(title: "保存图片…", action: #selector(menuSaveImage(_:)), keyEquivalent: "")
            saveItem.target = self
            saveItem.representedObject = item
            menu.addItem(saveItem)
        }

        let copyOnlyItem = NSMenuItem(title: "仅复制", action: #selector(menuCopyOnly(_:)), keyEquivalent: "c")
        copyOnlyItem.keyEquivalentModifierMask = [.command]
        copyOnlyItem.target = self
        copyOnlyItem.representedObject = item
        menu.addItem(copyOnlyItem)

        // Pinboard submenu ("收藏到 >")
        let pinMenuItem = NSMenuItem(title: "收藏到", action: nil, keyEquivalent: "")
        let pinSubmenu = NSMenu()
        for board in ConfigStore.shared.config.clipboard.pinboards {
            let boardItem = NSMenuItem(title: board.name, action: #selector(menuTogglePinboard(_:)), keyEquivalent: "")
            boardItem.target = self
            boardItem.state = item.pinboardIDs.contains(board.id) ? .on : .off
            boardItem.representedObject = (item.id, board.id)
            pinSubmenu.addItem(boardItem)
        }
        pinSubmenu.addItem(.separator())
        let newBoardItem = NSMenuItem(title: "新建收藏夹...", action: #selector(menuNewPinboardForItem(_:)), keyEquivalent: "")
        newBoardItem.target = self
        newBoardItem.representedObject = item.id
        pinSubmenu.addItem(newBoardItem)
        pinMenuItem.submenu = pinSubmenu
        menu.addItem(pinMenuItem)

        menu.addItem(.separator())

        let deleteItem = NSMenuItem(title: "删除", action: #selector(menuDelete(_:)), keyEquivalent: "\u{08}")
        deleteItem.keyEquivalentModifierMask = [.command]
        deleteItem.target = self
        deleteItem.representedObject = item
        menu.addItem(deleteItem)

        isContextMenuOpen = true
        menu.popUp(positioning: nil, at: point, in: view)
    }

    public func menuDidClose(_ menu: NSMenu) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.isContextMenuOpen = false
        }
    }

    @objc private func menuPaste(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? ClipboardItem else { return }
        performPaste(item, plainTextOnly: false)
    }

    @objc private func menuPastePlain(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? ClipboardItem else { return }
        performPaste(item, plainTextOnly: true)
    }

    @objc private func menuPreview(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? ClipboardItem else { return }
        viewModel.previewItem = item
    }

    @objc private func menuOpen(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? ClipboardItem else { return }
        ClipboardStore.shared.openItem(item)
        hide()
    }

    @objc private func menuRename(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? ClipboardItem else { return }
        promptRename(for: item)
    }

    @objc private func menuEdit(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? ClipboardItem else { return }
        promptEditText(for: item)
    }

    @objc private func menuRotateImage(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? ClipboardItem else { return }
        ClipboardStore.shared.rotateImage(itemID: item.id)
        viewModel.showToast("已顺时针旋转 90°")
    }

    @objc private func menuExtractText(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? ClipboardItem else { return }
        viewModel.showToast("正在识别图片文字...")
        Task { [weak self] in
            let text = await ClipboardStore.shared.extractTextFromImage(item)
            if let text, !text.isEmpty {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
                self?.viewModel.showToast("已提取文字并复制到剪贴板")
            } else {
                self?.viewModel.showToast("未在图片中识别到文字")
            }
        }
    }

    @objc private func menuSaveImage(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? ClipboardItem else { return }
        promptSaveImage(for: item)
    }

    @objc private func menuCopyOnly(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? ClipboardItem else { return }
        performCopyOnly(item, plainTextOnly: false)
    }

    @objc private func menuTogglePinboard(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? (UUID, UUID) else { return }
        ClipboardStore.shared.togglePinboard(pair.1, for: pair.0)
    }

    @objc private func menuNewPinboardForItem(_ sender: NSMenuItem) {
        let itemID = sender.representedObject as? UUID
        promptNewPinboard(assignTo: itemID)
    }

    @objc private func menuDelete(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? ClipboardItem else { return }
        ClipboardStore.shared.delete(itemID: item.id)
    }

    // MARK: - Modal Prompts (Rename / Edit / New Pinboard)

    private func promptRename(for item: ClipboardItem) {
        isModalOpen = true
        defer { isModalOpen = false }

        let alert = NSAlert()
        alert.messageText = "重命名剪贴板项目"
        alert.informativeText = "留空将恢复默认类型名称（\(item.kind.displayName)）。"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = item.customTitle ?? ""
        field.placeholderString = item.kind.displayName
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            ClipboardStore.shared.rename(itemID: item.id, title: field.stringValue)
        }
        panel?.makeKey()
    }

    private func promptEditText(for item: ClipboardItem) {
        isModalOpen = true
        defer { isModalOpen = false }

        let alert = NSAlert()
        alert.messageText = "编辑文本内容"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")

        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 380, height: 180))
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder

        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 380, height: 180))
        textView.isRichText = false
        textView.font = NSFont.systemFont(ofSize: 13)
        textView.string = item.text ?? ""
        scrollView.documentView = textView
        alert.accessoryView = scrollView
        alert.window.initialFirstResponder = textView

        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            ClipboardStore.shared.updateText(itemID: item.id, newText: textView.string)
        }
        panel?.makeKey()
    }

    private func promptNewPinboard(assignTo itemID: UUID?) {
        isModalOpen = true
        defer { isModalOpen = false }

        let alert = NSAlert()
        alert.messageText = "新建收藏夹"
        alert.informativeText = "输入新收藏夹的名称，便于分类管理常用片段。"
        alert.addButton(withTitle: "创建")
        alert.addButton(withTitle: "取消")

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "例如：常用命令、工作、邮箱"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty {
                let palette = ["#0A84FF", "#30D158", "#FF9F0A", "#BF5AF2", "#FF375F", "#64D2FF"]
                let color = palette[ConfigStore.shared.config.clipboard.pinboards.count % palette.count]
                let board = ClipboardPinboard(name: name, colorHex: color)
                ConfigStore.shared.config.clipboard.pinboards.append(board)
                if let itemID {
                    ClipboardStore.shared.togglePinboard(board.id, for: itemID)
                }
            }
        }
        panel?.makeKey()
    }

    /// Saves the backing image payload of an image clipboard item via a native NSSavePanel.
    /// The payload is read *before* the floating panel is dismissed so the file can never be
    /// lost if the panel resigns key while the save dialog is on screen.
    private func promptSaveImage(for item: ClipboardItem) {
        guard item.kind == .image else { return }
        guard let sourceURL = item.imageURL,
              FileManager.default.fileExists(atPath: sourceURL.path),
              let data = try? Data(contentsOf: sourceURL),
              !data.isEmpty
        else {
            viewModel.showToast("原图片文件已丢失，无法保存")
            return
        }

        // Fully decode frame 0 (not just the header) and verify container integrity so
        // truncated/corrupt files are rejected before the user picks a destination.
        guard let source = CGImageSourceCreateWithData(
                data as CFData,
                [kCGImageSourceShouldCache: false] as CFDictionary
              ),
              CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              Self.isImageContainerComplete(data, typeIdentifier: CGImageSourceGetType(source) as String?),
              let decodedImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            viewModel.showToast("原图片数据已损坏，无法保存")
            return
        }

        let payload = Self.exportPayload(from: data, source: source, decodedImage: decodedImage)

        isModalOpen = true
        defer { isModalOpen = false }

        // Close the high-level floating panel first, otherwise its .popUpMenu level window
        // would cover the save dialog and keep the app in a non-activating state.
        hide(animated: false)

        let savePanel = NSSavePanel()
        savePanel.title = "保存图片"
        savePanel.message = "选择图片的保存位置与文件名"
        savePanel.prompt = "保存"
        savePanel.nameFieldStringValue = Self.suggestedImageFileName(
            for: item,
            fileExtension: payload.contentType.preferredFilenameExtension ?? "png"
        )
        savePanel.allowedContentTypes = [payload.contentType]
        savePanel.allowsOtherFileTypes = false
        savePanel.isExtensionHidden = false
        savePanel.canCreateDirectories = true
        // Keep the dialog above other app windows even though this app is a background accessory.
        savePanel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 20)

        NSApp.activate(ignoringOtherApps: true)
        guard savePanel.runModal() == .OK, let destinationURL = savePanel.url else { return }

        do {
            try payload.data.write(to: destinationURL, options: .atomic)
        } catch {
            let alert = NSAlert()
            alert.messageText = "保存图片失败"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "好")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    /// Keeps the original bytes/format when ImageIO recognizes a concrete image container type;
    /// otherwise re-encodes the fully decoded pixels as lossless PNG (preserving alpha).
    private static func exportPayload(
        from originalData: Data,
        source: CGImageSource,
        decodedImage: CGImage
    ) -> (data: Data, contentType: UTType) {
        if let typeIdentifier = CGImageSourceGetType(source) as String?,
           let detectedType = UTType(typeIdentifier),
           detectedType.conforms(to: .image),
           let ext = detectedType.preferredFilenameExtension,
           !ext.isEmpty {
            return (originalData, detectedType)
        }

        let mutableData = NSMutableData()
        if let destination = CGImageDestinationCreateWithData(
            mutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) {
            CGImageDestinationAddImage(destination, decodedImage, nil)
            if CGImageDestinationFinalize(destination) {
                return (mutableData as Data, .png)
            }
        }
        return (originalData, .png)
    }

    /// ImageIO still returns a partial/blank CGImage for truncated data, so validate the
    /// container structure for common formats before accepting the decoded result.
    private static func isImageContainerComplete(_ data: Data, typeIdentifier: String?) -> Bool {
        guard let typeIdentifier, let detectedType = UTType(typeIdentifier) else { return true }
        if detectedType.conforms(to: .png) {
            return isValidPNGData(data)
        }
        if detectedType.conforms(to: .jpeg) {
            return isValidJPEGData(data)
        }
        return true
    }

    /// PNG: 8-byte signature followed by well-formed chunks (`length + type + data + CRC`),
    /// walking until a complete 12-byte IEND chunk without running past the end of data.
    private static func isValidPNGData(_ data: Data) -> Bool {
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        return data.withUnsafeBytes { raw -> Bool in
            let count = raw.count
            guard count >= signature.count + 12 else { return false }
            let bytes = raw.bindMemory(to: UInt8.self)
            for i in 0..<signature.count where bytes[i] != signature[i] {
                return false
            }
            var offset = signature.count
            while offset + 12 <= count {
                let length = (Int(bytes[offset]) << 24)
                    | (Int(bytes[offset + 1]) << 16)
                    | (Int(bytes[offset + 2]) << 8)
                    | Int(bytes[offset + 3])
                let chunkTypeStart = offset + 4
                let chunkEnd = chunkTypeStart + 8 + length // 4-byte type + data + 4-byte CRC
                guard chunkEnd <= count else { return false }
                if bytes[chunkTypeStart] == 0x49, // "IEND"
                   bytes[chunkTypeStart + 1] == 0x45,
                   bytes[chunkTypeStart + 2] == 0x4E,
                   bytes[chunkTypeStart + 3] == 0x44 {
                    return length == 0
                }
                offset = chunkEnd
            }
            return false
        }
    }

    /// JPEG: must start with SOI (`FF D8`) and end with EOI (`FF D9`).
    private static func isValidJPEGData(_ data: Data) -> Bool {
        return data.withUnsafeBytes { raw -> Bool in
            let count = raw.count
            guard count >= 4 else { return false }
            let bytes = raw.bindMemory(to: UInt8.self)
            guard bytes[0] == 0xFF, bytes[1] == 0xD8 else { return false }
            return bytes[count - 2] == 0xFF && bytes[count - 1] == 0xD9
        }
    }

    private static func suggestedImageFileName(for item: ClipboardItem, fileExtension: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let timestamp = formatter.string(from: item.createdAt)

        let normalizedExtension = fileExtension.isEmpty ? "png" : fileExtension.lowercased()

        if let customTitle = item.customTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !customTitle.isEmpty {
            let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
            let sanitized = customTitle
                .components(separatedBy: forbidden)
                .joined(separator: "-")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let bounded = truncatedUTF8(sanitized, maxBytes: 120)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !bounded.isEmpty {
                return "\(bounded)-\(timestamp).\(normalizedExtension)"
            }
        }
        return "剪贴板图片-\(timestamp).\(normalizedExtension)"
    }

    /// Truncates on whole `Character` boundaries so multi-byte (e.g. CJK/emoji) titles
    /// stay well under the macOS 255-byte filename component limit.
    private static func truncatedUTF8(_ text: String, maxBytes: Int) -> String {
        var result = ""
        var usedBytes = 0
        for character in text {
            let characterBytes = String(character).utf8.count
            if usedBytes + characterBytes > maxBytes { break }
            result.append(character)
            usedBytes += characterBytes
        }
        return result
    }

    // MARK: - Dismiss Monitors

    private func installDismissMonitors() {
        removeDismissMonitors()

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self, let panel = self.panel, panel.isVisible else { return }
                guard !self.isContextMenuOpen, !self.isModalOpen else { return }
                let mouseLoc = NSEvent.mouseLocation
                if !panel.frame.contains(mouseLoc) {
                    self.hide()
                }
            }
        }

        if let panel {
            resignKeyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: panel,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    guard !self.isContextMenuOpen, !self.isModalOpen else { return }
                    self.hide()
                }
            }
        }

        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.hide()
            }
        }
    }

    private func removeDismissMonitors() {
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
        if let resignKeyObserver {
            NotificationCenter.default.removeObserver(resignKeyObserver)
            self.resignKeyObserver = nil
        }
        if let spaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver)
            self.spaceObserver = nil
        }
    }

    private static func makeRoundedMaskImage(cornerRadius: CGFloat) -> NSImage {
        let edge = cornerRadius * 2 + 2
        let size = NSSize(width: edge, height: edge)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: cornerRadius, left: cornerRadius, bottom: cornerRadius, right: cornerRadius)
        image.resizingMode = .stretch
        return image
    }
}
