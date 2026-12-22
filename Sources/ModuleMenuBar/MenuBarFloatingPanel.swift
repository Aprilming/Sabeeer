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
    private var globalMouseMonitor: Any?
    private var localKeyMonitor: Any?
    public var onDismiss: (() -> Void)?

    public var isVisible: Bool {
        panel?.isVisible ?? false
    }

    public init() {}

    public func show(
        below anchorRect: NSRect,
        items: [MenuBarStatusItemInfo],
        iconSize: MenuBarPanelIconSize,
        onSelectItem: @escaping (MenuBarStatusItemInfo, Bool) -> Void,
        onOpenSettings: @escaping () -> Void
    ) {
        hide(notify: false)

        let contentView = MenuBarFloatingPanelContentView(
            items: items,
            iconSize: iconSize,
            onSelectItem: { item, isRightClick in
                onSelectItem(item, isRightClick)
            },
            onOpenSettings: onOpenSettings
        )

        let hosting = NSHostingView(rootView: contentView)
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
        // 留出透明边距承载圆角阴影，避免无边框窗口按矩形窗口边界投影
        let shadowMargin: CGFloat = 24
        let frame = contentFrame.insetBy(dx: -shadowMargin, dy: -shadowMargin)
        let panel = MenuBarFloatingPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false

        let cornerRadius = min(panelHeight / 2, 22)
        let containerFrame = NSRect(origin: .zero, size: frame.size)
            .insetBy(dx: shadowMargin, dy: shadowMargin)

        let shadowHost = NSView(frame: NSRect(origin: .zero, size: frame.size))
        shadowHost.wantsLayer = true
        shadowHost.layer?.backgroundColor = NSColor.clear.cgColor
        shadowHost.layer?.masksToBounds = false
        shadowHost.layer?.shadowColor = NSColor.black.cgColor
        shadowHost.layer?.shadowOpacity = 0.28
        shadowHost.layer?.shadowRadius = 16
        shadowHost.layer?.shadowOffset = CGSize(width: 0, height: -5)
        shadowHost.layer?.shadowPath = CGPath(
            roundedRect: containerFrame,
            cornerWidth: cornerRadius,
            cornerHeight: cornerRadius,
            transform: nil
        )

        let container = NSVisualEffectView(frame: containerFrame)
        container.material = .popover
        container.blendingMode = .behindWindow
        container.state = .active
        container.wantsLayer = true
        container.layer?.cornerRadius = cornerRadius
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 0.75
        container.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor
        shadowHost.addSubview(container)

        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)

        panel.contentView = shadowHost
        panel.alphaValue = 0
        panel.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }

        self.panel = panel
        installDismissMonitors()
    }

    public func hide(notify: Bool = true) {
        removeMonitors()
        if let panel {
            panel.orderOut(nil)
            self.panel = nil
            if notify {
                onDismiss?()
            }
        }
    }

    private func installDismissMonitors() {
        removeMonitors()

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self, let panel = self.panel else { return }
                let mouseLoc = NSEvent.mouseLocation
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
    let onOpenSettings: () -> Void

    @State private var hoveredID: String?

    var body: some View {
        Group {
            if items.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "menubar.rectangle")
                        .foregroundStyle(.secondary)
                    Text("暂无隐藏图标")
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
    }
}

private struct FloatingIconCell: View {
    let item: MenuBarStatusItemInfo
    let iconSize: CGFloat
    let cellPadding: CGFloat
    let isHovered: Bool
    let onClick: (Bool) -> Void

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
            .help(item.displayName)
            .overlay(
                MouseClickCatcherView(
                    onLeftClick: { onClick(false) },
                    onRightClick: { onClick(true) }
                )
            )
    }
}

private struct MouseClickCatcherView: NSViewRepresentable {
    let onLeftClick: () -> Void
    let onRightClick: () -> Void

    func makeNSView(context: Context) -> ClickCatcherNSView {
        let view = ClickCatcherNSView()
        view.onLeftClick = onLeftClick
        view.onRightClick = onRightClick
        return view
    }

    func updateNSView(_ nsView: ClickCatcherNSView, context: Context) {
        nsView.onLeftClick = onLeftClick
        nsView.onRightClick = onRightClick
    }
}

private final class ClickCatcherNSView: NSView {
    var onLeftClick: (() -> Void)?
    var onRightClick: (() -> Void)?

    // 面板以非激活方式弹出，默认首击会被用来激活窗口而吞掉，这里让第一下点击直接落到图标上
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseUp(with event: NSEvent) {
        onLeftClick?()
    }

    override func rightMouseUp(with event: NSEvent) {
        onRightClick?()
    }
}
