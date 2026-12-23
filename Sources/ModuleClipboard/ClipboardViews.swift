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

enum ClipboardPanelCoordinateSpace {
    static let name = "clipboardPanelCoordinateSpace"
}

private struct ClipboardCardFramePreferenceKey: PreferenceKey {
    static var defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private extension View {
    func clipboardCardFrame(itemID: UUID) -> some View {
        background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: ClipboardCardFramePreferenceKey.self,
                    value: [itemID: proxy.frame(in: .named(ClipboardPanelCoordinateSpace.name))]
                )
            }
        )
    }
}

// MARK: - Async Cached Image / Icon Views (Zero Main-Thread Disk I/O in SwiftUI body)

private struct ClipboardAsyncThumbnailView: View {
    let item: ClipboardItem
    let maxPixelSize: Int
    let contentMode: ContentMode

    @State private var loadedImage: NSImage?
    @State private var loadedToken: String?

    private var cacheToken: String {
        "\(item.id.uuidString)#\(item.imageFileName ?? "")#\(item.revision)#\(item.imageWidth ?? 0)x\(item.imageHeight ?? 0)#\(maxPixelSize)"
    }

    var body: some View {
        let token = cacheToken
        let displayImage = (loadedToken == token ? loadedImage : nil)
            ?? ClipboardStore.shared.cachedThumbnailImage(for: item, maxPixelSize: maxPixelSize)
        Group {
            if let img = displayImage {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.medium)
                    .aspectRatio(contentMode: contentMode)
            } else {
                Image(systemName: "photo")
                    .font(.system(size: maxPixelSize <= 100 ? 14 : 28))
                    .foregroundStyle(.secondary.opacity(0.6))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: token) {
            loadedToken = token
            if let cached = ClipboardStore.shared.cachedThumbnailImage(for: item, maxPixelSize: maxPixelSize) {
                loadedImage = cached
            } else {
                loadedImage = nil
                let loaded = await ClipboardStore.shared.loadThumbnailImageAsync(for: item, maxPixelSize: maxPixelSize)
                guard !Task.isCancelled, loadedToken == token else { return }
                loadedImage = loaded
            }
        }
    }
}

private struct ClipboardAsyncAppIconView: View {
    let bundleID: String?
    let fallbackSymbol: String
    let size: CGFloat
    let cornerRadius: CGFloat
    let fallbackForeground: Color
    let fallbackBackground: Color

    @State private var loadedIcon: NSImage?
    @State private var loadedBundleID: String?

    var body: some View {
        let displayIcon = (loadedBundleID == bundleID ? loadedIcon : nil)
            ?? ClipboardStore.shared.cachedAppIcon(for: bundleID)
        Group {
            if let icon = displayIcon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            } else {
                Image(systemName: fallbackSymbol)
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(fallbackForeground)
                    .frame(width: size, height: size)
                    .background(RoundedRectangle(cornerRadius: cornerRadius).fill(fallbackBackground))
            }
        }
        .task(id: bundleID ?? "") {
            loadedBundleID = bundleID
            loadedIcon = ClipboardStore.shared.cachedAppIcon(for: bundleID)
            if let bundleID, !bundleID.isEmpty, loadedIcon == nil {
                let icon = await ClipboardStore.shared.loadAppIconAsync(for: bundleID)
                guard !Task.isCancelled, loadedBundleID == bundleID else { return }
                loadedIcon = icon
            }
        }
    }
}

private struct ClipboardAsyncFileIconView: View {
    let path: String
    let size: CGFloat

    @State private var loadedIcon: NSImage?

    var body: some View {
        let displayIcon = loadedIcon ?? ClipboardStore.shared.cachedFileIcon(forPath: path)
        Group {
            if let icon = displayIcon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: size, height: size)
            } else {
                Image(systemName: "doc")
                    .font(.system(size: size * 0.55))
                    .foregroundStyle(.secondary)
                    .frame(width: size, height: size)
            }
        }
        .task(id: path) {
            if ClipboardStore.shared.cachedFileIcon(forPath: path) == nil {
                loadedIcon = await ClipboardStore.shared.loadFileIconAsync(forPath: path)
            }
        }
    }
}

// MARK: - Isolated Selection Observers (Prevents TopBar Rebuilds on Hover/Arrow)

private struct ClipboardPositionIndicatorView: View {
    @ObservedObject var selectionState: ClipboardSelectionState
    let totalCount: Int
    let compact: Bool

    var body: some View {
        let text: String = {
            guard totalCount > 0 else { return "0/0" }
            let current = min(max(selectionState.selectedIndex + 1, 1), totalCount)
            return "\(current)/\(totalCount)"
        }()
        Text(text)
            .font(.system(size: compact ? 10.5 : 11.5, weight: .medium, design: .rounded).monospacedDigit())
            .foregroundStyle(.secondary)
            .padding(.horizontal, compact ? 6 : 8)
            .padding(.vertical, compact ? 2.5 : 4)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
            .fixedSize()
            .help("当前位置 / 总数量")
    }
}

private struct ClipboardHorizontalCardsTrack: View {
    @ObservedObject var selectionState: ClipboardSelectionState
    let viewModel: ClipboardPanelViewModel
    let items: [ClipboardItem]
    let edge: ClipboardEdgePosition
    let magEnabled: Bool
    let linkPreview: Bool
    let isHistoryUnfiltered: Bool
    let colorScheme: ColorScheme

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .center, spacing: 10) {
                    Color.clear
                        .frame(width: 12, height: 1)
                        .id("clipboardHorizontalLeadingAnchor")

                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        let distance = abs(index - selectionState.selectedIndex)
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
                                if hovering {
                                    viewModel.hoveredItem = item
                                    if ConfigStore.shared.config.clipboard.enableHoverSelection {
                                        viewModel.handleHoverSelection(index: index)
                                    }
                                } else if viewModel.hoveredItem?.id == item.id {
                                    viewModel.hoveredItem = nil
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
                            }
                        )
                        .equatable()
                        .id(item.id)
                    }
                }
                .padding(.trailing, 22)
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
                } else if req.itemID == items.first?.id {
                    proxy.scrollTo("clipboardHorizontalLeadingAnchor", anchor: .leading)
                } else {
                    proxy.scrollTo(req.itemID, anchor: .center)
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
}

private struct ClipboardVerticalCardsTrack: View {
    @ObservedObject var selectionState: ClipboardSelectionState
    let viewModel: ClipboardPanelViewModel
    let items: [ClipboardItem]
    let edge: ClipboardEdgePosition
    let magEnabled: Bool
    let linkPreview: Bool
    let isHistoryUnfiltered: Bool
    let colorScheme: ColorScheme

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .center, spacing: 10) {
                    Color.clear
                        .frame(width: 1, height: 2)
                        .id("clipboardVerticalTopAnchor")

                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        let distance = abs(index - selectionState.selectedIndex)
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
                                if hovering {
                                    viewModel.hoveredItem = item
                                    if ConfigStore.shared.config.clipboard.enableHoverSelection {
                                        viewModel.handleHoverSelection(index: index)
                                    }
                                } else if viewModel.hoveredItem?.id == item.id {
                                    viewModel.hoveredItem = nil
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
                            }
                        )
                        .equatable()
                        .id(item.id)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: viewModel.scrollRequest) { req in
                guard let req else { return }
                if req.animated {
                    let duration = req.isRapidRepeat ? 0.09 : 0.16
                    withAnimation(.easeOut(duration: duration)) {
                        proxy.scrollTo(req.itemID, anchor: nil)
                    }
                } else if req.itemID == items.first?.id {
                    proxy.scrollTo("clipboardVerticalTopAnchor", anchor: .top)
                } else {
                    proxy.scrollTo(req.itemID, anchor: .center)
                }
            }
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

private struct ClipboardStripRowsTrack: View {
    @ObservedObject var selectionState: ClipboardSelectionState
    let viewModel: ClipboardPanelViewModel
    let items: [ClipboardItem]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(spacing: 3) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        let isSelected = index == selectionState.selectedIndex
                        ClipboardStripRowView(
                            item: item,
                            index: index,
                            isSelected: isSelected,
                            onHoverChanged: { hovering in
                                if hovering {
                                    viewModel.hoveredItem = item
                                    if ConfigStore.shared.config.clipboard.enableHoverSelection {
                                        viewModel.handleHoverSelection(index: index)
                                    }
                                } else if viewModel.hoveredItem?.id == item.id {
                                    viewModel.hoveredItem = nil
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
}

// MARK: - Edge-Dock Paste-Style View

struct ClipboardEdgeContentView: View {
    @ObservedObject var viewModel: ClipboardPanelViewModel
    @StateObject private var configSlice = ConfigSlice(\.clipboard)
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isSearchFocused: Bool

    private var cfg: ClipboardConfig {
        configSlice.value
    }

    private var edge: ClipboardEdgePosition {
        cfg.edgePosition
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
        .coordinateSpace(name: ClipboardPanelCoordinateSpace.name)
        .onPreferenceChange(ClipboardCardFramePreferenceKey.self) { frames in
            viewModel.updateCardFrames(frames)
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            positionIndicator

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
                        .fixedSize()
                    ScrollView(.horizontal, showsIndicators: false) {
                        pinboardTabsRow
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    pinboardTabsRow
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
            }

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

                    Toggle(isOn: Binding(
                        get: { cfg.plainTextByDefault },
                        set: { ConfigStore.shared.config.clipboard.plainTextByDefault = $0 }
                    )) {
                        Text("默认粘贴为纯文本")
                    }

                    Toggle(isOn: Binding(
                        get: { cfg.enableMagnificationEffect },
                        set: { ConfigStore.shared.config.clipboard.enableMagnificationEffect = $0 }
                    )) {
                        Text("切换选词缩放动效")
                    }

                    Toggle(isOn: Binding(
                        get: { cfg.enableLinkPreview },
                        set: { ConfigStore.shared.config.clipboard.enableLinkPreview = $0 }
                    )) {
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

            ForEach(cfg.pinboards) { board in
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
        ClipboardPositionIndicatorView(
            selectionState: viewModel.selectionState,
            totalCount: viewModel.filteredItems.count,
            compact: false
        )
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
        let magEnabled = cfg.enableMagnificationEffect
        let linkPreview = cfg.enableLinkPreview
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
            ClipboardHorizontalCardsTrack(
                selectionState: viewModel.selectionState,
                viewModel: viewModel,
                items: items,
                edge: edge,
                magEnabled: magEnabled,
                linkPreview: linkPreview,
                isHistoryUnfiltered: isHistoryUnfiltered,
                colorScheme: colorScheme
            )
        } else {
            ClipboardVerticalCardsTrack(
                selectionState: viewModel.selectionState,
                viewModel: viewModel,
                items: items,
                edge: edge,
                magEnabled: magEnabled,
                linkPreview: linkPreview,
                isHistoryUnfiltered: isHistoryUnfiltered,
                colorScheme: colorScheme
            )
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
        .clipboardCardFrame(itemID: item.id)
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

                ClipboardAsyncAppIconView(
                    bundleID: item.sourceAppBundleID,
                    fallbackSymbol: item.kind.symbolName,
                    size: 34,
                    cornerRadius: 8,
                    fallbackForeground: .white.opacity(0.9),
                    fallbackBackground: .white.opacity(0.18)
                )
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
            ClipboardAsyncThumbnailView(item: item, maxPixelSize: 360, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)

        case .file:
            VStack(alignment: .leading, spacing: 6) {
                let paths = item.filePaths ?? []
                if let first = paths.first {
                    HStack(spacing: 8) {
                        ClipboardAsyncFileIconView(path: first, size: 34)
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
    @StateObject private var configSlice = ConfigSlice(\.clipboard)
    @FocusState private var isSearchFocused: Bool

    private var cfg: ClipboardConfig { configSlice.value }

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
                        Toggle(isOn: Binding(
                            get: { cfg.plainTextByDefault },
                            set: { ConfigStore.shared.config.clipboard.plainTextByDefault = $0 }
                        )) {
                            Text("默认粘贴为纯文本")
                        }
                        Toggle(isOn: Binding(
                            get: { cfg.enableLinkPreview },
                            set: { ConfigStore.shared.config.clipboard.enableLinkPreview = $0 }
                        )) {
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
                            ForEach(cfg.pinboards) { board in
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

                    ClipboardPositionIndicatorView(
                        selectionState: viewModel.selectionState,
                        totalCount: viewModel.filteredItems.count,
                        compact: true
                    )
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
                    ClipboardStripRowsTrack(
                        selectionState: viewModel.selectionState,
                        viewModel: viewModel,
                        items: items
                    )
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
        .coordinateSpace(name: ClipboardPanelCoordinateSpace.name)
        .onPreferenceChange(ClipboardCardFramePreferenceKey.self) { frames in
            viewModel.updateCardFrames(frames)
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
            if item.kind == .image {
                ClipboardAsyncThumbnailView(item: item, maxPixelSize: 80, contentMode: .fill)
                    .frame(width: 32, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else if item.kind == .color {
                RoundedRectangle(cornerRadius: 6)
                    .fill(ClipboardStore.shared.color(forHex: item.text ?? "", fallback: .systemBlue))
                    .frame(width: 28, height: 28)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15), lineWidth: 0.5))
            } else {
                ClipboardAsyncAppIconView(
                    bundleID: item.sourceAppBundleID,
                    fallbackSymbol: item.kind.symbolName,
                    size: 26,
                    cornerRadius: 6,
                    fallbackForeground: accentColor,
                    fallbackBackground: accentColor.opacity(0.14)
                )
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
        .clipboardCardFrame(itemID: item.id)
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
                        if let img = ClipboardStore.shared.loadImage(for: item, cache: false) {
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
