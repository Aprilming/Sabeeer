import AppKit
import Foundation
import MacSaberCore
import MacSaberShared
import SwiftUI

private final class ClipboardFloatingPanel: NSPanel {
    var onKeyDown: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKeyDown?(event) == true {
            return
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

    public var onOpenSettings: (() -> Void)?

    public var isVisible: Bool {
        panel?.isVisible ?? false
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

        p.onKeyDown = { [weak self] event in
            self?.handleKeyDown(event) ?? false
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

        if !isVisible {
            let front = NSWorkspace.shared.frontmostApplication
            if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                previousApp = front
            }
            lastMouseLocation = NSEvent.mouseLocation
        }

        viewModel.resetForShow()
        rebuildHostingViewIfNeeded()

        let cfg = ConfigStore.shared.config.clipboard
        let targetFrame = computeTargetFrame(style: cfg.displayStyle, edge: cfg.edgePosition)

        applyPanelChrome(style: cfg.displayStyle, edge: cfg.edgePosition)

        // Start off-screen for slide-in (edgeDock) or slightly scaled/transparent (floatingStrip)
        if cfg.displayStyle == .edgeDock {
            let startFrame = offscreenFrame(for: targetFrame, edge: cfg.edgePosition)
            panel.setFrame(startFrame, display: true)
            panel.alphaValue = 0.0
            panel.makeKeyAndOrderFront(nil)

            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(targetFrame, display: true)
                panel.animator().alphaValue = 1.0
            }
        } else {
            var startFrame = targetFrame
            startFrame.origin.y += 8
            panel.setFrame(startFrame, display: true)
            panel.alphaValue = 0.0
            panel.makeKeyAndOrderFront(nil)

            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(targetFrame, display: true)
                panel.animator().alphaValue = 1.0
            }
        }

        installDismissMonitors()
    }

    public func hide(animated: Bool = true) {
        guard let panel, panel.isVisible else { return }
        removeDismissMonitors()

        if !animated {
            panel.orderOut(nil)
            panel.alphaValue = 1.0
            return
        }

        let cfg = ConfigStore.shared.config.clipboard
        if cfg.displayStyle == .edgeDock {
            let endFrame = offscreenFrame(for: panel.frame, edge: cfg.edgePosition)
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                panel.animator().setFrame(endFrame, display: true)
                panel.animator().alphaValue = 0.0
            }, completionHandler: {
                Task { @MainActor in
                    panel.orderOut(nil)
                    panel.alphaValue = 1.0
                }
            })
        } else {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.12
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                panel.animator().alphaValue = 0.0
            }, completionHandler: {
                Task { @MainActor in
                    panel.orderOut(nil)
                    panel.alphaValue = 1.0
                }
            })
        }
    }

    private func relayoutForCurrentConfig(animated: Bool) {
        guard let panel, panel.isVisible else { return }
        rebuildHostingViewIfNeeded()
        let cfg = ConfigStore.shared.config.clipboard
        applyPanelChrome(style: cfg.displayStyle, edge: cfg.edgePosition)
        let targetFrame = computeTargetFrame(style: cfg.displayStyle, edge: cfg.edgePosition)
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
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
            rootView = AnyView(ClipboardEdgeContentView(viewModel: viewModel))
        case .floatingStrip:
            rootView = AnyView(ClipboardFloatingStripView(viewModel: viewModel))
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
            visualEffectView.maskImage = Self.makeRoundedMaskImage(cornerRadius: 14)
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

    private func offscreenFrame(for target: NSRect, edge: ClipboardEdgePosition) -> NSRect {
        var f = target
        switch edge {
        case .bottom: f.origin.y -= target.height * 0.45
        case .top: f.origin.y += target.height * 0.45
        case .left: f.origin.x -= target.width * 0.45
        case .right: f.origin.x += target.width * 0.45
        }
        return f
    }

    // MARK: - Keyboard Navigation

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let keyCode = event.keyCode
        let isEditingTextField = (panel?.firstResponder is NSTextView)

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

        // Arrow keys (work even when search field is focused so user can filter & pick seamlessly!)
        let cfg = ConfigStore.shared.config.clipboard
        let isHorizontalEdge = (cfg.displayStyle == .edgeDock && cfg.edgePosition.isHorizontal)

        if keyCode == 123 { // Left
            if !isEditingTextField || isHorizontalEdge {
                viewModel.moveSelection(by: -1)
                return true
            }
        } else if keyCode == 124 { // Right
            if !isEditingTextField || isHorizontalEdge {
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
                viewModel.isSearchActive = true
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
