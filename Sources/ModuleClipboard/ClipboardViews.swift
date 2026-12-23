import AppKit
import MacSaberCore
import MacSaberShared
import SwiftUI

// MARK: - Focus Ring Helper

private extension View {
    @ViewBuilder
    func disableSystemFocusRing() -> some View {
        if #available(macOS 14.0, *) {
            self.focusEffectDisabled()
        } else {
            self
        }
    }
}

// MARK: - Native Right-Click Bridge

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
    @ObservedObject private var configStore = ConfigStore.shared
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isSearchFocused: Bool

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
        .animation(.easeOut(duration: 0.14), value: viewModel.previewItem?.id)
        .animation(.easeOut(duration: 0.16), value: viewModel.toastMessage)
        .onChange(of: viewModel.searchFocusToken) { _ in
            DispatchQueue.main.async {
                isSearchFocused = true
            }
        }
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
                        .focused($isSearchFocused)
                        .onAppear {
                            DispatchQueue.main.async {
                                isSearchFocused = true
                            }
                        }
                    Button {
                        isSearchFocused = false
                        viewModel.searchQuery = ""
                        viewModel.isSearchActive = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .disableSystemFocusRing()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.primary.opacity(0.08))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(isSearchFocused ? Color.accentColor.opacity(0.65) : Color.clear, lineWidth: 1.2)
                )
            } else {
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        viewModel.activateSearch()
                    }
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
                .disableSystemFocusRing()
                .help("搜索剪贴板 (⌘F)")
            }

            // Pinboard tabs
            if isHorizontal {
                ViewThatFits(in: .horizontal) {
                    pinboardTabsRow
                    ScrollView(.horizontal, showsIndicators: false) {
                        pinboardTabsRow
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 460)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    pinboardTabsRow
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
            }

            positionIndicator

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
                .disableSystemFocusRing()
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
                        ClipboardStore.shared.clearHistory(keepPinned: true)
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
                .disableSystemFocusRing()
                .help("更多选项")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }

    private var pinboardTabsRow: some View {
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
                    dotColor: ClipboardStore.shared.color(forHex: board.colorHex, fallback: .systemOrange),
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
            .disableSystemFocusRing()
            .help("新建收藏夹")
        }
    }

    private var positionIndicator: some View {
        Text(viewModel.positionText)
            .font(.system(size: 11.5, weight: .medium, design: .rounded).monospacedDigit())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(Color.primary.opacity(0.06))
            )
            .fixedSize()
            .help("当前位置 / 总数量")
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
        .disableSystemFocusRing()
    }

    @ViewBuilder
    private var cardsArea: some View {
        let items = viewModel.filteredItems
        let magEnabled = configStore.config.clipboard.enableMagnificationEffect
        let linkPreview = configStore.config.clipboard.enableLinkPreview
        let isHistoryUnfiltered = viewModel.selectedTab == .history && viewModel.searchQuery.isEmpty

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
                    LazyHStack(alignment: .center, spacing: 10) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            let distance = abs(index - viewModel.selectedIndex)
                            let isSelected = distance == 0
                            let scale = horizontalCardScale(distance: distance, enabled: magEnabled)
                            let liftY: CGFloat = (isSelected && magEnabled) ? (edge == .top ? 5 : -6) : 0

                            ClipboardCardView(
                                item: item,
                                index: index,
                                isLatestCurrent: index == 0 && isHistoryUnfiltered,
                                isSelected: isSelected,
                                isNeighbor: distance == 1,
                                scale: scale,
                                liftOffset: CGSize(width: 0, height: liftY),
                                baseWidth: 228,
                                baseHeight: 228,
                                enableLinkPreview: linkPreview,
                                colorScheme: colorScheme,
                                onHoverChanged: { hovering in
                                    if hovering && ConfigStore.shared.config.clipboard.enableHoverSelection {
                                        viewModel.handleHoverSelection(index: index)
                                    }
                                },
                                onClick: {
                                    let cfg = ConfigStore.shared.config.clipboard
                                    let plainOnly = cfg.plainTextByDefault || NSEvent.modifierFlags.contains(.shift)
                                    if cfg.enableHoverSelection || isSelected {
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
                            .equatable()
                            .id(item.id)
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, edge == .top ? 10 : 14)
                    .padding(.bottom, edge == .top ? 14 : 12)
                    .frame(minHeight: 266)
                }
                .onChange(of: viewModel.scrollRequest) { req in
                    guard let req else { return }
                    if req.animated {
                        let duration = req.isRapidRepeat ? 0.09 : 0.16
                        withAnimation(.easeOut(duration: duration)) {
                            proxy.scrollTo(req.itemID, anchor: .center)
                        }
                    } else {
                        proxy.scrollTo(req.itemID, anchor: .leading)
                    }
                }
            }
        } else {
            // Vertical edge dock (left / right)
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .center, spacing: 10) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            let distance = abs(index - viewModel.selectedIndex)
                            let isSelected = distance == 0
                            let scale = verticalCardScale(distance: distance, enabled: magEnabled)
                            let liftX: CGFloat = (isSelected && magEnabled) ? (edge == .left ? 4 : -4) : 0

                            ClipboardCardView(
                                item: item,
                                index: index,
                                isLatestCurrent: index == 0 && isHistoryUnfiltered,
                                isSelected: isSelected,
                                isNeighbor: distance == 1,
                                scale: scale,
                                liftOffset: CGSize(width: liftX, height: 0),
                                baseWidth: 270,
                                baseHeight: 164,
                                enableLinkPreview: linkPreview,
                                colorScheme: colorScheme,
                                onHoverChanged: { hovering in
                                    if hovering && ConfigStore.shared.config.clipboard.enableHoverSelection {
                                        viewModel.handleHoverSelection(index: index)
                                    }
                                },
                                onClick: {
                                    let cfg = ConfigStore.shared.config.clipboard
                                    let plainOnly = cfg.plainTextByDefault || NSEvent.modifierFlags.contains(.shift)
                                    if cfg.enableHoverSelection || isSelected {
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
                            .equatable()
                            .id(item.id)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: viewModel.scrollRequest) { req in
                    guard let req else { return }
                    if req.animated {
                        let duration = req.isRapidRepeat ? 0.09 : 0.16
                        withAnimation(.easeOut(duration: duration)) {
                            proxy.scrollTo(req.itemID, anchor: nil)
                        }
                    } else {
                        proxy.scrollTo(req.itemID, anchor: .top)
                    }
                }
            }
        }
    }

    private func horizontalCardScale(distance: Int, enabled: Bool) -> CGFloat {
        guard enabled else { return 0.985 }
        switch distance {
        case 0: return 1.045
        case 1: return 0.995
        default: return 0.968
        }
    }

    private func verticalCardScale(distance: Int, enabled: Bool) -> CGFloat {
        guard enabled else { return 0.985 }
        switch distance {
        case 0: return 1.03
        case 1: return 0.995
        default: return 0.975
        }
    }
}

// MARK: - Paste-Style Card View (GPU-Accelerated Transform & Equatable Short-Circuiting)

struct ClipboardCardView: View, Equatable {
    let item: ClipboardItem
    let index: Int
    let isLatestCurrent: Bool
    let isSelected: Bool
    let isNeighbor: Bool
    let scale: CGFloat
    let liftOffset: CGSize
    let baseWidth: CGFloat
    let baseHeight: CGFloat
    let enableLinkPreview: Bool
    let colorScheme: ColorScheme
    let onHoverChanged: (Bool) -> Void
    let onClick: () -> Void
    let onRightClick: (NSView, NSPoint) -> Void

    static func == (lhs: ClipboardCardView, rhs: ClipboardCardView) -> Bool {
        lhs.item == rhs.item
            && lhs.index == rhs.index
            && lhs.isLatestCurrent == rhs.isLatestCurrent
            && lhs.isSelected == rhs.isSelected
            && lhs.isNeighbor == rhs.isNeighbor
            && lhs.scale == rhs.scale
            && lhs.liftOffset == rhs.liftOffset
            && lhs.baseWidth == rhs.baseWidth
            && lhs.baseHeight == rhs.baseHeight
            && lhs.enableLinkPreview == rhs.enableLinkPreview
            && lhs.colorScheme == rhs.colorScheme
    }

    private var headerColor: Color {
        ClipboardStore.shared.color(forHex: item.headerColorHex, fallback: .systemBlue)
    }

    private var cardBackgroundColor: Color {
        colorScheme == .dark ? Color(nsColor: .windowBackgroundColor) : Color.white
    }

    var body: some View {
        // Stationary slot container keeps hit-testing & hover tracking areas 100% stable (zero hover oscillation),
        // while the visual card inside scales & lifts purely on the GPU via CoreAnimation layer transforms.
        ZStack {
            visualCard
                .frame(width: baseWidth, height: baseHeight)
                .scaleEffect(scale)
                .offset(liftOffset)
                .animation(.interactiveSpring(response: 0.20, dampingFraction: 0.84), value: scale)
                .animation(.interactiveSpring(response: 0.20, dampingFraction: 0.84), value: isSelected)
        }
        .frame(width: baseWidth, height: baseHeight)
        .zIndex(isSelected ? 2 : (isNeighbor ? 1 : 0))
        .contentShape(Rectangle())
        .onHover(perform: onHoverChanged)
        .onTapGesture(perform: onClick)
        .overlay(RightClickOverlay(onRightClick: onRightClick))
    }

    private var visualCard: some View {
        VStack(spacing: 0) {
            // Colored Header (constant geometry & font sizes -> zero CoreText re-typesetting during magnification)
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(item.displayTitle)
                            .font(.system(size: 14.5, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        if isLatestCurrent {
                            Text("当前")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.white.opacity(0.92))
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(.white.opacity(0.22)))
                        }
                    }

                    Text(item.relativeTimeString())
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(.white.opacity(0.88))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if let icon = ClipboardStore.shared.appIcon(for: item.sourceAppBundleID) {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 34, height: 34)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    Image(systemName: item.kind.symbolName)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(width: 34, height: 34)
                        .background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.18)))
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 52)
            .background(headerColor)

            // Body Content
            cardBody
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, 12)
                .padding(.top, 9)
                .padding(.bottom, 4)

            // Footer
            HStack {
                Text(item.footerMetadata)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer()

                if !item.pinboardIDs.isEmpty {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.orange)
                }

                Text("\(index + 1)")
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary.opacity(0.85))
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .background(
            // Shadow on vector Shape path allows Metal/CoreAnimation analytical rounded-rect shadow rendering
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(cardBackgroundColor)
                .shadow(
                    color: Color.black.opacity(isSelected ? 0.22 : 0.09),
                    radius: isSelected ? 9 : 3.5,
                    y: isSelected ? 5 : 2
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(
                    isSelected ? Color.accentColor : Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08),
                    lineWidth: isSelected ? 2.5 : 0.8
                )
        )
    }

    @ViewBuilder
    private var cardBody: some View {
        switch item.kind {
        case .text:
            Text(item.cardPreviewText)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .lineSpacing(2)
                .lineLimit(8)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

        case .link:
            if enableLinkPreview {
                VStack(alignment: .leading, spacing: 6) {
                    Label("网页链接", systemImage: "safari")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                    Text(item.cardPreviewText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.accentColor)
                        .underline()
                        .lineLimit(6)
                        .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                Text(item.cardPreviewText)
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                    .lineSpacing(2)
                    .lineLimit(8)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }

        case .image:
            if let img = ClipboardStore.shared.thumbnailImage(for: item, maxPixelSize: 360) {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.medium)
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
                    let fileIcon = ClipboardStore.shared.fileIcon(forPath: first)
                    HStack(spacing: 8) {
                        Image(nsImage: fileIcon)
                            .resizable()
                            .frame(width: 34, height: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(URL(fileURLWithPath: first).lastPathComponent)
                                .font(.system(size: 12.5, weight: .medium))
                                .lineLimit(2)
                            if paths.count > 1 {
                                Text("另有 \(paths.count - 1) 个项目")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Text(first)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

        case .color:
            let swatchColor = ClipboardStore.shared.color(forHex: item.text ?? "", fallback: .systemBlue)
            VStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(swatchColor)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.primary.opacity(0.15), lineWidth: 0.8)
                    )
                Text((item.text ?? "").uppercased())
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Mouse-Following Floating Strip View

struct ClipboardFloatingStripView: View {
    @ObservedObject var viewModel: ClipboardPanelViewModel
    @ObservedObject private var configStore = ConfigStore.shared
    @FocusState private var isSearchFocused: Bool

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
                            .focused($isSearchFocused)
                        if !viewModel.searchQuery.isEmpty {
                            Button {
                                viewModel.searchQuery = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .disableSystemFocusRing()
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.primary.opacity(0.07))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(isSearchFocused ? Color.accentColor.opacity(0.65) : Color.clear, lineWidth: 1.2)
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
                    .disableSystemFocusRing()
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
                            ClipboardStore.shared.clearHistory(keepPinned: true)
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
                    .disableSystemFocusRing()
                }
                .padding(.horizontal, 10)
                .padding(.top, 10)
                .padding(.bottom, 6)

                // Compact Pinboard tabs + position indicator
                HStack(spacing: 8) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            stripTab(title: "历史", dotColor: nil, isSelected: viewModel.selectedTab == .history) {
                                viewModel.selectedTab = .history
                            }
                            ForEach(configStore.config.clipboard.pinboards) { board in
                                stripTab(
                                    title: board.name,
                                    dotColor: ClipboardStore.shared.color(forHex: board.colorHex, fallback: .systemOrange),
                                    isSelected: viewModel.selectedTab == .pinboard(board.id)
                                ) {
                                    viewModel.selectedTab = .pinboard(board.id)
                                }
                            }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)

                    Text(viewModel.positionText)
                        .font(.system(size: 10.5, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                        .fixedSize()
                        .help("当前位置 / 总数量")
                }
                .padding(.horizontal, 10)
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
                            LazyVStack(spacing: 3) {
                                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                    let isSelected = index == viewModel.selectedIndex
                                    ClipboardStripRowView(
                                        item: item,
                                        index: index,
                                        isSelected: isSelected,
                                        onHoverChanged: { hovering in
                                            if hovering && ConfigStore.shared.config.clipboard.enableHoverSelection {
                                                viewModel.handleHoverSelection(index: index)
                                            }
                                        },
                                        onClick: {
                                            let cfg = ConfigStore.shared.config.clipboard
                                            let plainOnly = cfg.plainTextByDefault || NSEvent.modifierFlags.contains(.shift)
                                            if cfg.enableHoverSelection || isSelected {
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
                                    .equatable()
                                    .id(item.id)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                        }
                        .onChange(of: viewModel.scrollRequest) { req in
                            guard let req else { return }
                            if req.animated {
                                let duration = req.isRapidRepeat ? 0.08 : 0.14
                                withAnimation(.easeOut(duration: duration)) {
                                    proxy.scrollTo(req.itemID, anchor: nil)
                                }
                            } else {
                                proxy.scrollTo(req.itemID, anchor: .top)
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
        .animation(.easeOut(duration: 0.14), value: viewModel.previewItem?.id)
        .animation(.easeOut(duration: 0.16), value: viewModel.toastMessage)
        .onChange(of: viewModel.searchFocusToken) { _ in
            DispatchQueue.main.async {
                isSearchFocused = true
            }
        }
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
        .disableSystemFocusRing()
    }
}

private struct ClipboardStripRowView: View, Equatable {
    let item: ClipboardItem
    let index: Int
    let isSelected: Bool
    let onHoverChanged: (Bool) -> Void
    let onClick: () -> Void
    let onRightClick: (NSView, NSPoint) -> Void

    static func == (lhs: ClipboardStripRowView, rhs: ClipboardStripRowView) -> Bool {
        lhs.item == rhs.item
            && lhs.index == rhs.index
            && lhs.isSelected == rhs.isSelected
    }

    var body: some View {
        let accentColor = ClipboardStore.shared.color(forHex: item.headerColorHex, fallback: .systemBlue)

        HStack(spacing: 9) {
            // Color bar inside fixed-height slot so row height never jumps during hover/selection
            RoundedRectangle(cornerRadius: 2)
                .fill(accentColor)
                .frame(width: 3.5, height: isSelected ? 32 : 22)
                .frame(height: 32)

            // Thumbnail or App icon
            if item.kind == .image, let img = ClipboardStore.shared.thumbnailImage(for: item, maxPixelSize: 80) {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 32, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else if item.kind == .color {
                RoundedRectangle(cornerRadius: 6)
                    .fill(ClipboardStore.shared.color(forHex: item.text ?? "", fallback: .systemBlue))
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

            // Text snippet & meta (fixed 1-line height eliminates vertical layout reflow across list)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.customTitle?.isEmpty == false ? "\(item.customTitle!) — \(item.compactPreviewText)" : item.compactPreviewText)
                    .font(.system(size: 12.5, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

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
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(isSelected ? Color.accentColor.opacity(0.68) : Color.clear, lineWidth: 1.1)
        )
        .animation(.easeOut(duration: 0.11), value: isSelected)
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .onHover(perform: onHoverChanged)
        .onTapGesture(perform: onClick)
        .overlay(RightClickOverlay(onRightClick: onRightClick))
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
                                        Image(nsImage: ClipboardStore.shared.fileIcon(forPath: path))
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
