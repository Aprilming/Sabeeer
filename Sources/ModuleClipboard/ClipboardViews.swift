import AppKit
import MacSaberCore
import MacSaberShared
import SwiftUI

// MARK: - Native Right-Click & Hover Bridge

struct RightClickOverlay: NSViewRepresentable {
    let onRightClick: (NSView, NSPoint) -> Void

    func makeNSView(context: Context) -> RightClickCatcherView {
        let view = RightClickCatcherView()
        view.onRightClick = onRightClick
        return view
    }

    func updateNSView(_ nsView: RightClickCatcherView, context: Context) {
        nsView.onRightClick = onRightClick
    }
}

final class RightClickCatcherView: NSView {
    var onRightClick: ((NSView, NSPoint) -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Only intercept right-clicks; let left-clicks, drags, hovers, and scrolls pass through normally
        guard let event = NSApp.currentEvent else { return nil }
        if event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) {
            return super.hitTest(point)
        }
        return nil
    }

    override func rightMouseDown(with event: NSEvent) {
        let localPoint = convert(event.locationInWindow, from: nil)
        onRightClick?(self, localPoint)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            let localPoint = convert(event.locationInWindow, from: nil)
            onRightClick?(self, localPoint)
        } else {
            super.mouseDown(with: event)
        }
    }
}

// MARK: - Edge-Dock Paste-Style View

struct ClipboardEdgeContentView: View {
    @ObservedObject var viewModel: ClipboardPanelViewModel
    @ObservedObject private var store = ClipboardStore.shared
    @ObservedObject private var configStore = ConfigStore.shared
    @Environment(\.colorScheme) private var colorScheme

    private var edge: ClipboardEdgePosition {
        configStore.config.clipboard.edgePosition
    }

    private var isHorizontal: Bool {
        edge.isHorizontal
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                if edge == .top {
                    cardsArea
                    Divider().opacity(0.35)
                    topBar
                } else {
                    topBar
                    cardsArea
                }
            }

            if let previewItem = viewModel.previewItem {
                ClipboardQuickPreviewOverlay(item: previewItem, viewModel: viewModel)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }

            if let toast = viewModel.toastMessage {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(Color.black.opacity(0.75)))
                        .padding(.bottom, 16)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.16), value: viewModel.previewItem?.id)
        .animation(.easeInOut(duration: 0.18), value: viewModel.toastMessage)
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            if isHorizontal {
                Spacer(minLength: 16)
            }

            // Search button / inline field
            if viewModel.isSearchActive {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField("搜索剪贴板历史...", text: $viewModel.searchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .frame(width: isHorizontal ? 180 : 120)
                    Button {
                        viewModel.searchQuery = ""
                        viewModel.isSearchActive = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.primary.opacity(0.08))
                )
            } else {
                Button {
                    viewModel.isSearchActive = true
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 28, height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 7)
                                .fill(Color.accentColor.opacity(0.12))
                        )
                }
                .buttonStyle(.plain)
                .help("搜索剪贴板 (⌘F)")
            }

            // Pinboard tabs
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    tabPill(
                        title: "历史",
                        icon: "clock.arrow.circlepath",
                        dotColor: nil,
                        isSelected: viewModel.selectedTab == .history
                    ) {
                        viewModel.selectedTab = .history
                    }

                    ForEach(configStore.config.clipboard.pinboards) { board in
                        tabPill(
                            title: board.name,
                            icon: nil,
                            dotColor: Color(nsColor: NSColor(clipboardHex: board.colorHex) ?? .systemOrange),
                            isSelected: viewModel.selectedTab == .pinboard(board.id)
                        ) {
                            viewModel.selectedTab = .pinboard(board.id)
                        }
                    }

                    Button {
                        viewModel.onRequestNewPinboard?()
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(Color.primary.opacity(0.06)))
                    }
                    .buttonStyle(.plain)
                    .help("新建收藏夹")
                }
            }
            .frame(maxWidth: isHorizontal ? 460 : .infinity)

            if isHorizontal {
                Spacer(minLength: 16)
            }

            // Right utility controls
            HStack(spacing: 6) {
                Button {
                    viewModel.onSwitchStyle?(.floatingStrip)
                } label: {
                    Image(systemName: "list.bullet.rectangle.portrait")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
                }
                .buttonStyle(.plain)
                .help("切换为跟随鼠标浮动小长条")

                Menu {
                    Menu("停靠位置") {
                        ForEach(ClipboardEdgePosition.allCases, id: \.self) { pos in
                            Button {
                                viewModel.onSwitchEdgePosition?(pos)
                            } label: {
                                if pos == edge {
                                    Label(pos.displayName, systemImage: "checkmark")
                                } else {
                                    Text(pos.displayName)
                                }
                            }
                        }
                    }

                    Toggle(isOn: $configStore.config.clipboard.plainTextByDefault) {
                        Text("默认粘贴为纯文本")
                    }

                    Toggle(isOn: $configStore.config.clipboard.enableMagnificationEffect) {
                        Text("切换选词缩放动效")
                    }

                    Toggle(isOn: $configStore.config.clipboard.enableLinkPreview) {
                        Text("链接样式预览")
                    }

                    Divider()

                    Button("清空未收藏历史") {
                        store.clearHistory(keepPinned: true)
                    }

                    Button("打开剪贴板设置...") {
                        viewModel.onOpenSettings?()
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 26, height: 26)
                .help("更多选项")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }

    private func tabPill(
        title: String,
        icon: String?,
        dotColor: Color?,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: .semibold))
                } else if let dotColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 7, height: 7)
                }
                Text(title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
            }
            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(isSelected ? Color.primary.opacity(0.11) : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var cardsArea: some View {
        let items = viewModel.filteredItems
        if items.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "doc.on.clipboard")
                    .font(.system(size: 28))
                    .foregroundStyle(.secondary.opacity(0.6))
                Text(viewModel.searchQuery.isEmpty ? "暂无剪贴板记录，复制任意文字、图片或文件即可自动记录" : "没有匹配的剪贴板记录")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if isHorizontal {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: edge == .top ? .top : .bottom, spacing: 12) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            let scale = cardScale(for: index)
                            let isSelected = index == viewModel.selectedIndex
                            ClipboardCardView(
                                item: item,
                                index: index,
                                isLatestCurrent: index == 0 && viewModel.selectedTab == .history && viewModel.searchQuery.isEmpty,
                                isSelected: isSelected,
                                scale: scale,
                                baseWidth: 244,
                                baseHeight: 242,
                                enableLinkPreview: configStore.config.clipboard.enableLinkPreview,
                                colorScheme: colorScheme,
                                onHoverChanged: { hovering in
                                    if hovering && configStore.config.clipboard.enableHoverSelection {
                                        viewModel.selectIndex(index)
                                    }
                                },
                                onClick: {
                                    let plainOnly = configStore.config.clipboard.plainTextByDefault || NSEvent.modifierFlags.contains(.shift)
                                    if configStore.config.clipboard.enableHoverSelection || isSelected {
                                        viewModel.onPaste?(item, plainOnly)
                                    } else {
                                        viewModel.selectIndex(index)
                                    }
                                },
                                onRightClick: { view, point in
                                    viewModel.selectIndex(index)
                                    viewModel.onContextMenu?(item, view, point)
                                }
                            )
                            .id(item.id)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, edge == .top ? 10 : 8)
                    .padding(.bottom, edge == .top ? 8 : 14)
                    .frame(minHeight: 266, alignment: edge == .top ? .top : .bottom)
                }
                .animation(.spring(response: 0.25, dampingFraction: 0.82), value: viewModel.selectedIndex)
                .onChange(of: viewModel.selectedIndex) { newIndex in
                    guard newIndex >= 0, newIndex < items.count else { return }
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.86)) {
                        proxy.scrollTo(items[newIndex].id, anchor: .center)
                    }
                }
            }
        } else {
            // Vertical edge dock (left / right)
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: edge == .left ? .leading : .trailing, spacing: 10) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            let scale = verticalCardScale(for: index)
                            let isSelected = index == viewModel.selectedIndex
                            ClipboardCardView(
                                item: item,
                                index: index,
                                isLatestCurrent: index == 0 && viewModel.selectedTab == .history && viewModel.searchQuery.isEmpty,
                                isSelected: isSelected,
                                scale: scale,
                                baseWidth: 274,
                                baseHeight: 168,
                                enableLinkPreview: configStore.config.clipboard.enableLinkPreview,
                                colorScheme: colorScheme,
                                onHoverChanged: { hovering in
                                    if hovering && configStore.config.clipboard.enableHoverSelection {
                                        viewModel.selectIndex(index)
                                    }
                                },
                                onClick: {
                                    let plainOnly = configStore.config.clipboard.plainTextByDefault || NSEvent.modifierFlags.contains(.shift)
                                    if configStore.config.clipboard.enableHoverSelection || isSelected {
                                        viewModel.onPaste?(item, plainOnly)
                                    } else {
                                        viewModel.selectIndex(index)
                                    }
                                },
                                onRightClick: { view, point in
                                    viewModel.selectIndex(index)
                                    viewModel.onContextMenu?(item, view, point)
                                }
                            )
                            .id(item.id)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: edge == .left ? .leading : .trailing)
                }
                .animation(.spring(response: 0.25, dampingFraction: 0.82), value: viewModel.selectedIndex)
                .onChange(of: viewModel.selectedIndex) { newIndex in
                    guard newIndex >= 0, newIndex < items.count else { return }
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.86)) {
                        proxy.scrollTo(items[newIndex].id, anchor: .center)
                    }
                }
            }
        }
    }

    private func cardScale(for index: Int) -> CGFloat {
        guard configStore.config.clipboard.enableMagnificationEffect else {
            return 0.94
        }
        let distance = abs(index - viewModel.selectedIndex)
        switch distance {
        case 0: return 1.00
        case 1: return 0.88
        case 2: return 0.78
        default: return 0.72
        }
    }

    private func verticalCardScale(for index: Int) -> CGFloat {
        guard configStore.config.clipboard.enableMagnificationEffect else {
            return 0.96
        }
        let distance = abs(index - viewModel.selectedIndex)
        switch distance {
        case 0: return 1.00
        case 1: return 0.93
        default: return 0.88
        }
    }
}

// MARK: - Paste-Style Card View

struct ClipboardCardView: View {
    let item: ClipboardItem
    let index: Int
    let isLatestCurrent: Bool
    let isSelected: Bool
    let scale: CGFloat
    let baseWidth: CGFloat
    let baseHeight: CGFloat
    let enableLinkPreview: Bool
    let colorScheme: ColorScheme
    let onHoverChanged: (Bool) -> Void
    let onClick: () -> Void
    let onRightClick: (NSView, NSPoint) -> Void

    private var cardWidth: CGFloat { baseWidth * scale }
    private var cardHeight: CGFloat { baseHeight * scale }
    private var headerHeight: CGFloat { max(42, 54 * scale) }
    private var headerColor: Color {
        Color(nsColor: NSColor(clipboardHex: item.headerColorHex) ?? .systemBlue)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Colored Header
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(item.displayTitle)
                            .font(.system(size: max(12, 15 * scale), weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        if isLatestCurrent {
                            Text("当前")
                                .font(.system(size: max(9, 10.5 * scale), weight: .medium))
                                .foregroundStyle(.white.opacity(0.9))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(.white.opacity(0.22)))
                        }
                    }

                    Text(item.relativeTimeString())
                        .font(.system(size: max(10, 11.5 * scale), weight: .regular))
                        .foregroundStyle(.white.opacity(0.88))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                // Source app icon
                if let icon = ClipboardStore.shared.appIcon(for: item.sourceAppBundleID) {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: max(26, 36 * scale), height: max(26, 36 * scale))
                        .clipShape(RoundedRectangle(cornerRadius: max(6, 8 * scale)))
                        .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                } else {
                    Image(systemName: item.kind.symbolName)
                        .font(.system(size: max(14, 18 * scale), weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(width: max(26, 34 * scale), height: max(26, 34 * scale))
                        .background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.18)))
                }
            }
            .padding(.horizontal, max(10, 12 * scale))
            .frame(height: headerHeight)
            .background(headerColor)

            // Body Content
            cardBody
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, max(10, 12 * scale))
                .padding(.top, max(8, 10 * scale))
                .padding(.bottom, 4)

            // Footer
            HStack {
                Text(item.footerMetadata)
                    .font(.system(size: max(9.5, 11 * scale)))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer()

                if !item.pinboardIDs.isEmpty {
                    Image(systemName: "pin.fill")
                        .font(.system(size: max(8.5, 10 * scale)))
                        .foregroundStyle(.orange)
                }

                Text("\(index + 1)")
                    .font(.system(size: max(9.5, 11 * scale), weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary.opacity(0.85))
            }
            .padding(.horizontal, max(10, 12 * scale))
            .padding(.bottom, max(7, 9 * scale))
        }
        .frame(width: cardWidth, height: cardHeight)
        .background(colorScheme == .dark ? Color(nsColor: .windowBackgroundColor) : Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(
                    isSelected ? Color.accentColor : Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08),
                    lineWidth: isSelected ? 2.8 : 0.8
                )
        )
        .shadow(
            color: Color.black.opacity(isSelected ? 0.22 : 0.10),
            radius: isSelected ? 10 : 4,
            y: isSelected ? 5 : 2
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onHover { hovering in
            onHoverChanged(hovering)
        }
        .onTapGesture {
            onClick()
        }
        .overlay(
            RightClickOverlay(onRightClick: onRightClick)
        )
    }

    @ViewBuilder
    private var cardBody: some View {
        switch item.kind {
        case .text:
            Text(item.text ?? "")
                .font(.system(size: max(10.5, 12.5 * scale)))
                .foregroundStyle(.primary)
                .lineSpacing(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

        case .link:
            if enableLinkPreview {
                VStack(alignment: .leading, spacing: 6) {
                    Label("网页链接", systemImage: "safari")
                        .font(.system(size: max(10, 11 * scale), weight: .medium))
                        .foregroundStyle(Color.accentColor)
                    Text(item.text ?? "")
                        .font(.system(size: max(10.5, 12 * scale)))
                        .foregroundStyle(Color.accentColor)
                        .underline()
                        .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                Text(item.text ?? "")
                    .font(.system(size: max(10.5, 12.5 * scale)))
                    .foregroundStyle(.primary)
                    .lineSpacing(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }

        case .image:
            if let img = ClipboardStore.shared.loadImage(for: item) {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 28))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

        case .file:
            VStack(alignment: .leading, spacing: 6) {
                let paths = item.filePaths ?? []
                if let first = paths.first {
                    let fileIcon = NSWorkspace.shared.icon(forFile: first)
                    HStack(spacing: 8) {
                        Image(nsImage: fileIcon)
                            .resizable()
                            .frame(width: max(28, 36 * scale), height: max(28, 36 * scale))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(URL(fileURLWithPath: first).lastPathComponent)
                                .font(.system(size: max(11, 13 * scale), weight: .medium))
                                .lineLimit(2)
                            if paths.count > 1 {
                                Text("另有 \(paths.count - 1) 个项目")
                                    .font(.system(size: max(9.5, 11 * scale)))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Text(first)
                        .font(.system(size: max(9.5, 10.5 * scale)))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

        case .color:
            let swatchColor = Color(nsColor: NSColor(clipboardHex: item.text ?? "") ?? .systemBlue)
            VStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(swatchColor)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.primary.opacity(0.15), lineWidth: 0.8)
                    )
                Text((item.text ?? "").uppercased())
                    .font(.system(size: max(11, 13 * scale), weight: .semibold, design: .monospaced))
                    .foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Mouse-Following Floating Strip View

struct ClipboardFloatingStripView: View {
    @ObservedObject var viewModel: ClipboardPanelViewModel
    @ObservedObject private var store = ClipboardStore.shared
    @ObservedObject private var configStore = ConfigStore.shared

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                // Header: Search + Style Switch + More
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                        TextField("搜索剪贴板...", text: $viewModel.searchQuery)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                        if !viewModel.searchQuery.isEmpty {
                            Button {
                                viewModel.searchQuery = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.primary.opacity(0.07))
                    )

                    Button {
                        viewModel.onSwitchStyle?(.edgeDock)
                    } label: {
                        Image(systemName: "rectangle.bottomthird.inset.filled")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                    }
                    .buttonStyle(.plain)
                    .help("切换为贴边卡片样式")

                    Menu {
                        Toggle(isOn: $configStore.config.clipboard.plainTextByDefault) {
                            Text("默认粘贴为纯文本")
                        }
                        Toggle(isOn: $configStore.config.clipboard.enableLinkPreview) {
                            Text("链接样式预览")
                        }
                        Button("新建收藏夹...") {
                            viewModel.onRequestNewPinboard?()
                        }
                        Divider()
                        Button("清空未收藏历史") {
                            store.clearHistory(keepPinned: true)
                        }
                        Button("打开剪贴板设置...") {
                            viewModel.onOpenSettings?()
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 26)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .frame(width: 24, height: 26)
                }
                .padding(.horizontal, 10)
                .padding(.top, 10)
                .padding(.bottom, 6)

                // Compact Pinboard tabs
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        stripTab(title: "历史", dotColor: nil, isSelected: viewModel.selectedTab == .history) {
                            viewModel.selectedTab = .history
                        }
                        ForEach(configStore.config.clipboard.pinboards) { board in
                            stripTab(
                                title: board.name,
                                dotColor: Color(nsColor: NSColor(clipboardHex: board.colorHex) ?? .systemOrange),
                                isSelected: viewModel.selectedTab == .pinboard(board.id)
                            ) {
                                viewModel.selectedTab = .pinboard(board.id)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                }
                .padding(.bottom, 6)

                Divider().opacity(0.35)

                // Compact Strip List
                let items = viewModel.filteredItems
                if items.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "doc.on.clipboard")
                            .font(.system(size: 22))
                            .foregroundStyle(.secondary.opacity(0.6))
                        Text(viewModel.searchQuery.isEmpty ? "暂无剪贴板历史" : "无匹配结果")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: true) {
                            LazyVStack(spacing: 4) {
                                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                    let isSelected = index == viewModel.selectedIndex
                                    floatingStripRow(item: item, index: index, isSelected: isSelected)
                                        .id(item.id)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                        }
                        .animation(.spring(response: 0.22, dampingFraction: 0.85), value: viewModel.selectedIndex)
                        .onChange(of: viewModel.selectedIndex) { newIndex in
                            guard newIndex >= 0, newIndex < items.count else { return }
                            withAnimation(.easeOut(duration: 0.16)) {
                                proxy.scrollTo(items[newIndex].id, anchor: .center)
                            }
                        }
                    }
                }

                Divider().opacity(0.3)

                // Bottom hint bar
                HStack(spacing: 8) {
                    Text("↩ 粘贴")
                    Text("⇧↩ 纯文本")
                    Text("Space 预览")
                    Spacer()
                    Text("右键更多")
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }

            if let previewItem = viewModel.previewItem {
                ClipboardQuickPreviewOverlay(item: previewItem, viewModel: viewModel)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }

            if let toast = viewModel.toastMessage {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.black.opacity(0.78)))
                        .padding(.bottom, 30)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.16), value: viewModel.previewItem?.id)
        .animation(.easeInOut(duration: 0.18), value: viewModel.toastMessage)
    }

    private func stripTab(title: String, dotColor: Color?, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let dotColor {
                    Circle().fill(dotColor).frame(width: 6, height: 6)
                }
                Text(title)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
            }
            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                Capsule().fill(isSelected ? Color.primary.opacity(0.11) : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }

    private func floatingStripRow(item: ClipboardItem, index: Int, isSelected: Bool) -> some View {
        let accentColor = Color(nsColor: NSColor(clipboardHex: item.headerColorHex) ?? .systemBlue)

        return HStack(spacing: 9) {
            // Color bar
            RoundedRectangle(cornerRadius: 2)
                .fill(accentColor)
                .frame(width: 3.5, height: isSelected ? 36 : 28)

            // Thumbnail or App icon
            if item.kind == .image, let img = ClipboardStore.shared.loadImage(for: item) {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else if item.kind == .color {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(nsColor: NSColor(clipboardHex: item.text ?? "") ?? .systemBlue))
                    .frame(width: 28, height: 28)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15), lineWidth: 0.5))
            } else if let icon = ClipboardStore.shared.appIcon(for: item.sourceAppBundleID) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 26, height: 26)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                Image(systemName: item.kind.symbolName)
                    .font(.system(size: 14))
                    .foregroundStyle(accentColor)
                    .frame(width: 26, height: 26)
                    .background(RoundedRectangle(cornerRadius: 6).fill(accentColor.opacity(0.14)))
            }

            // Text snippet & meta
            VStack(alignment: .leading, spacing: 2) {
                Text(item.customTitle?.isEmpty == false ? "\(item.customTitle!) — \(item.compactPreviewText)" : item.compactPreviewText)
                    .font(.system(size: isSelected ? 13 : 12.5, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(isSelected ? 2 : 1)

                HStack(spacing: 5) {
                    Text(item.kind.displayName)
                    Text("·")
                    Text(item.relativeTimeString())
                    Text("·")
                    Text(item.footerMetadata)
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }

            Spacer(minLength: 4)

            if !item.pinboardIDs.isEmpty {
                Image(systemName: "pin.fill")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.orange)
            }

            if index < 9 {
                Text("⌘\(index + 1)")
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary.opacity(0.75))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.06)))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, isSelected ? 8 : 6)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(isSelected ? Color.accentColor.opacity(0.7) : Color.clear, lineWidth: 1.2)
        )
        .scaleEffect(isSelected ? 1.01 : 1.0)
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .onHover { hovering in
            if hovering && configStore.config.clipboard.enableHoverSelection {
                viewModel.selectIndex(index)
            }
        }
        .onTapGesture {
            let plainOnly = configStore.config.clipboard.plainTextByDefault || NSEvent.modifierFlags.contains(.shift)
            if configStore.config.clipboard.enableHoverSelection || isSelected {
                viewModel.onPaste?(item, plainOnly)
            } else {
                viewModel.selectIndex(index)
            }
        }
        .overlay(
            RightClickOverlay { view, point in
                viewModel.selectIndex(index)
                viewModel.onContextMenu?(item, view, point)
            }
        )
    }
}

// MARK: - Quick Preview Overlay (Spacebar)

struct ClipboardQuickPreviewOverlay: View {
    let item: ClipboardItem
    @ObservedObject var viewModel: ClipboardPanelViewModel

    var body: some View {
        ZStack {
            Color.black.opacity(0.42)
                .onTapGesture {
                    viewModel.previewItem = nil
                }

            VStack(spacing: 0) {
                HStack {
                    Text(item.displayTitle)
                        .font(.headline)
                    Text("· \(item.relativeTimeString())")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("粘贴") {
                        viewModel.previewItem = nil
                        viewModel.onPaste?(item, false)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button("纯文本粘贴") {
                        viewModel.previewItem = nil
                        viewModel.onPaste?(item, true)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        viewModel.previewItem = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                Divider()

                Group {
                    switch item.kind {
                    case .image:
                        if let img = ClipboardStore.shared.loadImage(for: item) {
                            Image(nsImage: img)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .padding(12)
                        }
                    case .file:
                        ScrollView {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(item.filePaths ?? [], id: \.self) { path in
                                    HStack(spacing: 8) {
                                        Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                                            .resizable()
                                            .frame(width: 22, height: 22)
                                        Text(path)
                                            .font(.system(size: 12, design: .monospaced))
                                            .textSelection(.enabled)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                        }
                    default:
                        ScrollView {
                            Text(item.text ?? "")
                                .font(.system(size: 13))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: 520, maxHeight: 260)
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .shadow(color: .black.opacity(0.32), radius: 18, y: 8)
            .padding(16)
        }
    }
}
