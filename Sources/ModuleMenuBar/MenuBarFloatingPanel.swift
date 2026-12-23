import AppKit
import MacSaberShared
import SwiftUI

private final class MenuBarFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
public final class MenuBarFloatingPanelController {
    private var panel: MenuBarFloatingPanel?
    private var containerView: NSVisualEffectView?
    private var hostingView: NSHostingView<MenuBarFloatingPanelContentView>?
    private var dragGhostPanel: NSPanel?
    private var lastAnchorRect: NSRect = .zero
    private var lastIconSize: MenuBarPanelIconSize = .standard
    private var lastOnSelectItem: ((MenuBarStatusItemInfo, Bool) -> Void)?
    private var lastOnPromoteItem: ((MenuBarStatusItemInfo, NSPoint) -> Void)?
    private var lastOnOpenSettings: (() -> Void)?

    private var globalMouseMonitor: Any?
    private var localKeyMonitor: Any?
    private let shadowMargin: CGFloat = 24
    private var isDropHighlighted = false

    public var onDismiss: (() -> Void)?

    public var isVisible: Bool {
        panel?.isVisible ?? false
    }

    /// Visible pill container frame in AppKit screen coordinates (excluding transparent shadow margin).
    public var contentScreenFrame: NSRect? {
        guard let panel, panel.isVisible else { return nil }
        return panel.frame.insetBy(dx: shadowMargin, dy: shadowMargin)
    }

    public init() {}

    public func show(
        below anchorRect: NSRect,
        items: [MenuBarStatusItemInfo],
        iconSize: MenuBarPanelIconSize,
        onSelectItem: @escaping (MenuBarStatusItemInfo, Bool) -> Void,
        onPromoteItem: ((MenuBarStatusItemInfo, NSPoint) -> Void)? = nil,
        onOpenSettings: @escaping () -> Void
    ) {
        hideDragGhost()
        setDropHighlighted(false)
        removeMonitors()

        lastAnchorRect = anchorRect
        lastIconSize = iconSize
        lastOnSelectItem = onSelectItem
        lastOnPromoteItem = onPromoteItem
        lastOnOpenSettings = onOpenSettings

        let contentView = makeContentView(items: items, iconSize: iconSize)

        let panel: MenuBarFloatingPanel
        let container: NSVisualEffectView
        let hosting: NSHostingView<MenuBarFloatingPanelContentView>

        if let existingPanel = self.panel,
           let existingContainer = self.containerView,
           let existingHosting = self.hostingView {
            panel = existingPanel
            container = existingContainer
            hosting = existingHosting
            hosting.rootView = contentView
            hosting.layoutSubtreeIfNeeded()
        } else {
            let newHosting = NSHostingView(rootView: contentView)
            let newPanel = MenuBarFloatingPanel(
                contentRect: NSRect(x: 0, y: 0, width: 160, height: 48),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            newPanel.level = .statusBar
            newPanel.isOpaque = false
            newPanel.backgroundColor = .clear
            newPanel.hasShadow = false
            newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            newPanel.hidesOnDeactivate = false
            newPanel.isMovableByWindowBackground = false

            let shadowHost = NSView(frame: NSRect(x: 0, y: 0, width: 160, height: 48))
            shadowHost.wantsLayer = true
            shadowHost.layer?.backgroundColor = NSColor.clear.cgColor
            shadowHost.layer?.masksToBounds = false
            shadowHost.layer?.shadowColor = NSColor.black.cgColor
            shadowHost.layer?.shadowOpacity = 0.28
            shadowHost.layer?.shadowRadius = 16
            shadowHost.layer?.shadowOffset = CGSize(width: 0, height: -5)

            let newContainer = NSVisualEffectView(frame: .zero)
            newContainer.material = .popover
            newContainer.blendingMode = .behindWindow
            newContainer.state = .active
            newContainer.wantsLayer = true
            newContainer.layer?.masksToBounds = true
            newContainer.layer?.borderWidth = 0.75
            newContainer.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor
            shadowHost.addSubview(newContainer)

            newHosting.autoresizingMask = [.width, .height]
            newContainer.addSubview(newHosting)
            newPanel.contentView = shadowHost

            self.panel = newPanel
            self.containerView = newContainer
            self.hostingView = newHosting
            panel = newPanel
            container = newContainer
            hosting = newHosting
        }

        let (frame, containerFrame, cornerRadius) = computeFrames(for: hosting, below: anchorRect)
        panel.setFrame(frame, display: false)
        if let shadowHost = panel.contentView {
            shadowHost.frame = NSRect(origin: .zero, size: frame.size)
            shadowHost.layer?.shadowPath = CGPath(
                roundedRect: containerFrame,
                cornerWidth: cornerRadius,
                cornerHeight: cornerRadius,
                transform: nil
            )
        }
        container.frame = containerFrame
        container.layer?.cornerRadius = cornerRadius
        hosting.frame = container.bounds

        panel.alphaValue = 0
        panel.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }

        self.isDropHighlighted = false
        installDismissMonitors()
    }

    /// Updates items inside an already-visible floating panel in place (e.g. right after ⌘-dragging an icon in or out).
    public func updateItems(_ items: [MenuBarStatusItemInfo], anchorRect: NSRect? = nil, iconSize: MenuBarPanelIconSize? = nil) {
        guard let panel, panel.isVisible,
              let container = containerView,
              let hosting = hostingView
        else { return }

        if let anchorRect {
            lastAnchorRect = anchorRect
        }
        if let iconSize {
            lastIconSize = iconSize
        }

        hosting.rootView = makeContentView(items: items, iconSize: lastIconSize)
        hosting.layoutSubtreeIfNeeded()

        let (frame, containerFrame, cornerRadius) = computeFrames(for: hosting, below: lastAnchorRect)
        panel.setFrame(frame, display: true)
        if let shadowHost = panel.contentView {
            shadowHost.frame = NSRect(origin: .zero, size: frame.size)
            shadowHost.layer?.shadowPath = CGPath(
                roundedRect: containerFrame,
                cornerWidth: cornerRadius,
                cornerHeight: cornerRadius,
                transform: nil
            )
        }
        container.frame = containerFrame
        container.layer?.cornerRadius = cornerRadius
        hosting.frame = container.bounds
    }

    /// Highlights the floating panel border while a menu bar icon is being ⌘-dragged over it.
    public func setDropHighlighted(_ highlighted: Bool) {
        guard isDropHighlighted != highlighted else { return }
        isDropHighlighted = highlighted
        guard let container = containerView else { return }
        if highlighted {
            container.layer?.borderWidth = 2.0
            container.layer?.borderColor = NSColor.controlAccentColor.cgColor
        } else {
            container.layer?.borderWidth = 0.75
            container.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor
        }
    }

    public func hide(notify: Bool = true) {
        hideDragGhost()
        setDropHighlighted(false)
        removeMonitors()
        if let panel, panel.isVisible {
            panel.orderOut(nil)
            if notify {
                onDismiss?()
            }
        }
    }

    private func makeContentView(items: [MenuBarStatusItemInfo], iconSize: MenuBarPanelIconSize) -> MenuBarFloatingPanelContentView {
        MenuBarFloatingPanelContentView(
            items: items,
            iconSize: iconSize,
            onSelectItem: { [weak self] item, isRightClick in
                self?.lastOnSelectItem?(item, isRightClick)
            },
            onCommandDragMoved: { [weak self] item, screenPoint in
                self?.showOrMoveDragGhost(icon: item.appIcon, at: screenPoint)
            },
            onCommandDragEnded: { [weak self] item, screenPoint in
                guard let self else { return }
                self.hideDragGhost()
                // If dragged outside the floating panel (e.g. up toward the menu bar), promote to alwaysShow.
                let insidePanel = self.contentScreenFrame?.insetBy(dx: -6, dy: -6).contains(screenPoint) ?? false
                if !insidePanel {
                    self.lastOnPromoteItem?(item, screenPoint)
                }
            },
            onOpenSettings: { [weak self] in
                self?.lastOnOpenSettings?()
            }
        )
    }

    private func computeFrames(
        for hosting: NSHostingView<MenuBarFloatingPanelContentView>,
        below anchorRect: NSRect
    ) -> (panelFrame: NSRect, containerFrame: NSRect, cornerRadius: CGFloat) {
        let fittingSize = hosting.fittingSize
        let panelWidth = max(fittingSize.width, 100)
        let panelHeight = max(fittingSize.height, 34)

        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: anchorRect.midX, y: anchorRect.midY)) })
            ?? NSScreen.main

        var originX = anchorRect.midX - panelWidth / 2
        var originY = anchorRect.minY - panelHeight - 8

        if let screen = targetScreen {
            let visible = screen.visibleFrame
            let minX = visible.minX + 12
            let maxX = visible.maxX - panelWidth - 12
            originX = min(max(originX, minX), max(minX, maxX))
            if originY < visible.minY + 12 {
                originY = visible.maxY - panelHeight - 8
            }
        }

        let contentFrame = NSRect(x: originX, y: originY, width: panelWidth, height: panelHeight)
        let frame = contentFrame.insetBy(dx: -shadowMargin, dy: -shadowMargin)
        let cornerRadius = min(panelHeight / 2, 22)
        let containerFrame = NSRect(origin: .zero, size: frame.size)
            .insetBy(dx: shadowMargin, dy: shadowMargin)
        return (frame, containerFrame, cornerRadius)
    }

    private func showOrMoveDragGhost(icon: NSImage, at screenPoint: NSPoint) {
        let size: CGFloat = 34
        let origin = NSPoint(x: screenPoint.x - size / 2, y: screenPoint.y - size / 2)
        if let ghost = dragGhostPanel {
            ghost.setFrameOrigin(origin)
            return
        }
        let ghost = NSPanel(
            contentRect: NSRect(origin: origin, size: NSSize(width: size, height: size)),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        ghost.level = .popUpMenu
        ghost.isOpaque = false
        ghost.backgroundColor = .clear
        ghost.ignoresMouseEvents = true
        ghost.hasShadow = true
        ghost.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let imageView = NSImageView(frame: NSRect(x: 3, y: 3, width: size - 6, height: size - 6))
        imageView.image = icon
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.wantsLayer = true
        imageView.layer?.cornerRadius = 6
        imageView.layer?.masksToBounds = true
        ghost.contentView = imageView
        ghost.alphaValue = 0.92
        ghost.orderFrontRegardless()
        dragGhostPanel = ghost
    }

    private func hideDragGhost() {
        dragGhostPanel?.orderOut(nil)
        dragGhostPanel = nil
    }

    private func installDismissMonitors() {
        removeMonitors()

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            Task { @MainActor in
                guard let self, let panel = self.panel else { return }
                let mouseLoc = NSEvent.mouseLocation
                // Keep the panel open when the user holds ⌘ in the menu bar to drag an icon into the panel!
                if event.modifierFlags.contains(.command),
                   let screen = NSScreen.screens.first(where: { $0.frame.contains(mouseLoc) }) ?? NSScreen.main,
                   mouseLoc.y >= screen.frame.maxY - 44 {
                    return
                }
                if !panel.frame.contains(mouseLoc) {
                    self.hide()
                }
            }
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            if event.keyCode == 53 { // Esc
                self?.hide()
                return nil
            }
            return event
        }
    }

    private func removeMonitors() {
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
    }
}

private struct MenuBarFloatingPanelContentView: View {
    let items: [MenuBarStatusItemInfo]
    let iconSize: MenuBarPanelIconSize
    let onSelectItem: (MenuBarStatusItemInfo, Bool) -> Void
    let onCommandDragMoved: (MenuBarStatusItemInfo, NSPoint) -> Void
    let onCommandDragEnded: (MenuBarStatusItemInfo, NSPoint) -> Void
    let onOpenSettings: () -> Void

    @State private var hoveredID: String?

    var body: some View {
        Group {
            if items.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "menubar.rectangle")
                        .foregroundStyle(.secondary)
                    Text("暂无隐藏图标（可按住 ⌘ 从菜单栏拖入）")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Button("去设置") {
                        onOpenSettings()
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 12))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            } else {
                let cellPadding: CGFloat = iconSize.pointSize <= 20 ? 4 : 6
                let cellSpacing: CGFloat = iconSize.pointSize <= 20 ? 4 : 6
                let columns = Array(
                    repeating: GridItem(.fixed(iconSize.pointSize + cellPadding * 2 + 2), spacing: cellSpacing),
                    count: min(items.count, 10)
                )
                LazyVGrid(columns: columns, spacing: cellSpacing) {
                    ForEach(items) { item in
                        FloatingIconCell(
                            item: item,
                            iconSize: iconSize.pointSize,
                            cellPadding: cellPadding,
                            isHovered: hoveredID == item.id,
                            onClick: { isRightClick in
                                onSelectItem(item, isRightClick)
                            },
                            onCommandDragMoved: { pt in
                                onCommandDragMoved(item, pt)
                            },
                            onCommandDragEnded: { pt in
                                onCommandDragEnded(item, pt)
                            }
                        )
                        .onHover { hovering in
                            hoveredID = hovering ? item.id : (hoveredID == item.id ? nil : hoveredID)
                        }
                    }
                }
                .padding(.horizontal, iconSize.pointSize <= 20 ? 8 : 10)
                .padding(.vertical, iconSize.pointSize <= 20 ? 6 : 8)
            }
        }
        .sabeeerDisableFocusRing()
    }
}

private struct FloatingIconCell: View {
    let item: MenuBarStatusItemInfo
    let iconSize: CGFloat
    let cellPadding: CGFloat
    let isHovered: Bool
    let onClick: (Bool) -> Void
    let onCommandDragMoved: (NSPoint) -> Void
    let onCommandDragEnded: (NSPoint) -> Void

    var body: some View {
        Image(nsImage: item.appIcon)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: iconSize, height: iconSize)
            .padding(cellPadding)
            .background(
                RoundedRectangle(cornerRadius: iconSize <= 20 ? 6 : 8, style: .continuous)
                    .fill(isHovered ? Color.primary.opacity(0.12) : Color.clear)
            )
            .scaleEffect(isHovered ? 1.08 : 1.0)
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .help("\(item.displayName)（点击打开，按住 ⌘ 拖出至菜单栏常显）")
            .overlay(
                MouseClickCatcherView(
                    onLeftClick: { onClick(false) },
                    onRightClick: { onClick(true) },
                    onCommandDragMoved: onCommandDragMoved,
                    onCommandDragEnded: onCommandDragEnded
                )
            )
    }
}

private struct MouseClickCatcherView: NSViewRepresentable {
    let onLeftClick: () -> Void
    let onRightClick: () -> Void
    let onCommandDragMoved: (NSPoint) -> Void
    let onCommandDragEnded: (NSPoint) -> Void

    func makeNSView(context: Context) -> ClickCatcherNSView {
        let view = ClickCatcherNSView()
        view.onLeftClick = onLeftClick
        view.onRightClick = onRightClick
        view.onCommandDragMoved = onCommandDragMoved
        view.onCommandDragEnded = onCommandDragEnded
        return view
    }

    func updateNSView(_ nsView: ClickCatcherNSView, context: Context) {
        nsView.onLeftClick = onLeftClick
        nsView.onRightClick = onRightClick
        nsView.onCommandDragMoved = onCommandDragMoved
        nsView.onCommandDragEnded = onCommandDragEnded
    }
}

private final class ClickCatcherNSView: NSView {
    var onLeftClick: (() -> Void)?
    var onRightClick: (() -> Void)?
    var onCommandDragMoved: ((NSPoint) -> Void)?
    var onCommandDragEnded: ((NSPoint) -> Void)?

    private var dragStartPoint: NSPoint = .zero
    private var startedWithCommand = false
    private var isCommandDragging = false

    // 面板以非激活方式弹出，默认首击会被用来激活窗口而吞掉，这里让第一下点击直接落到图标上
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        dragStartPoint = NSEvent.mouseLocation
        startedWithCommand = event.modifierFlags.contains(.command)
        isCommandDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard startedWithCommand || event.modifierFlags.contains(.command) else { return }
        let current = NSEvent.mouseLocation
        if !isCommandDragging {
            if hypot(current.x - dragStartPoint.x, current.y - dragStartPoint.y) >= 10 {
                isCommandDragging = true
            }
        }
        if isCommandDragging {
            onCommandDragMoved?(current)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if isCommandDragging {
            isCommandDragging = false
            startedWithCommand = false
            onCommandDragEnded?(NSEvent.mouseLocation)
            return
        }
        startedWithCommand = false
        onLeftClick?()
    }

    override func rightMouseUp(with event: NSEvent) {
        onRightClick?()
    }
}
