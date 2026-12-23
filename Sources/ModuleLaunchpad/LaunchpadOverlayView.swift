import AppKit
import Foundation
import MacSaberCore
import MacSaberShared
import SwiftUI

// MARK: - Shared Deterministic Grid Metrics (Used by Layout, Drag Hit-Test, and Right-Click)

public struct LaunchpadGridMetrics: Equatable {
    public let canvasSize: CGSize
    public let topBarTop: CGFloat
    public let searchBarHeight: CGFloat
    public let searchToGridSpacing: CGFloat
    public let widgetBarHeight: CGFloat
    public let widgetBarSpacing: CGFloat
    public let widgetPosition: LaunchpadWidgetPosition
    public let gridOriginY: CGFloat
    public let gridHeight: CGFloat
    public let gridToDotsSpacing: CGFloat
    public let dotsHeight: CGFloat
    public let bottomPadding: CGFloat
    public let horizontalInset: CGFloat
    public let verticalInset: CGFloat
    public let cellWidth: CGFloat
    public let cellHeight: CGFloat
    public let iconSize: CGFloat
    public let rows: Int
    public let columns: Int

    public static func compute(
        canvasSize: CGSize,
        safeInsets: EdgeInsets,
        config cfg: LaunchpadConfig
    ) -> LaunchpadGridMetrics {
        let rows = max(3, min(cfg.rows, 8))
        let cols = max(4, min(cfg.columns, 10))
        let topBarTop = safeInsets.top + 18
        let searchBarHeight: CGFloat = 34
        let searchToGridSpacing: CGFloat = 14
        let hasWidgets = cfg.widgetsEnabled && !cfg.enabledWidgets.isEmpty
        let reservesBarSpace = hasWidgets && cfg.widgetPosition != .floating
        let hasSquareInBar = reservesBarSpace && cfg.enabledWidgets.contains { kind in
            cfg.widgetStyle(for: kind) == .square && cfg.customWidgetPosition(for: kind) == nil
        }
        let barBaseHeight = hasSquareInBar ? LaunchpadWidgetLayoutEngine.squareSize : LaunchpadWidgetLayoutEngine.cardHeight
        let widgetBarHeight: CGFloat = reservesBarSpace ? barBaseHeight + 6 : 0
        let widgetBarSpacing: CGFloat = reservesBarSpace ? 12 : 0
        let gridToDotsSpacing: CGFloat = 8
        let dotsHeight: CGFloat = 24
        let bottomPadding = safeInsets.bottom + 14

        let topWidgetOffset = (reservesBarSpace && cfg.widgetPosition == .top) ? (widgetBarHeight + widgetBarSpacing) : 0
        let bottomWidgetOffset = (reservesBarSpace && cfg.widgetPosition == .bottom) ? (widgetBarHeight + widgetBarSpacing) : 0

        let gridOriginY = topBarTop + searchBarHeight + searchToGridSpacing + topWidgetOffset
        let gridHeight = max(220, canvasSize.height - gridOriginY - bottomWidgetOffset - gridToDotsSpacing - dotsHeight - bottomPadding)

        let marginScale = CGFloat(cfg.gridMarginScale)
        let baseHorizontal = min(canvasSize.width * 0.085, 130)
        let horizontalInset = min(max(baseHorizontal * marginScale, 28), canvasSize.width * 0.24) + max(safeInsets.leading, safeInsets.trailing)
        let verticalInset = min(max(gridHeight * 0.022 * marginScale, 6), gridHeight * 0.14)

        let usableW = max(240, canvasSize.width - horizontalInset * 2)
        let usableH = max(180, gridHeight - verticalInset * 2)

        let cellW = usableW / CGFloat(cols)
        let cellH = usableH / CGFloat(rows)

        let naturalIcon = min(cellW * 0.58, cellH * 0.58, 96)
        let scaledIcon = naturalIcon * CGFloat(cfg.iconSizeScale)
        let maxSafeIcon = min(cellW * 0.80, cellH * 0.68)
        let iconSize = min(max(scaledIcon, 36), max(36, maxSafeIcon))

        return LaunchpadGridMetrics(
            canvasSize: canvasSize,
            topBarTop: topBarTop,
            searchBarHeight: searchBarHeight,
            searchToGridSpacing: searchToGridSpacing,
            widgetBarHeight: widgetBarHeight,
            widgetBarSpacing: widgetBarSpacing,
            widgetPosition: cfg.widgetPosition,
            gridOriginY: gridOriginY,
            gridHeight: gridHeight,
            gridToDotsSpacing: gridToDotsSpacing,
            dotsHeight: dotsHeight,
            bottomPadding: bottomPadding,
            horizontalInset: horizontalInset,
            verticalInset: verticalInset,
            cellWidth: cellW,
            cellHeight: cellH,
            iconSize: iconSize,
            rows: rows,
            columns: cols
        )
    }

    /// Center inside `pageGridContent` local coordinate space (origin at top-left of grid area).
    public func slotCenterInPage(slotIndex: Int) -> CGPoint {
        let row = slotIndex / columns
        let col = slotIndex % columns
        let x = horizontalInset + (CGFloat(col) + 0.5) * cellWidth
        let y = verticalInset + (CGFloat(row) + 0.5) * cellHeight
        return CGPoint(x: x, y: y)
    }

    /// Center inside `"launchpadCanvas"` fullscreen coordinate space (origin at top-left of screen).
    public func slotCenterInCanvas(slotIndex: Int) -> CGPoint {
        let local = slotCenterInPage(slotIndex: slotIndex)
        return CGPoint(x: local.x, y: gridOriginY + local.y)
    }

    /// Icon center inside `"launchpadCanvas"` coordinate space (icon sits ~10pt above label center).
    public func iconCenterInCanvas(slotIndex: Int) -> CGPoint {
        let c = slotCenterInCanvas(slotIndex: slotIndex)
        return CGPoint(x: c.x, y: c.y - 10)
    }

    /// Converts a point in `"launchpadCanvas"` space to a flat slot index `0..<(rows*columns)`.
    public func slotIndex(at canvasPoint: CGPoint, allowEdgeSlop: Bool = true) -> Int? {
        let localX = canvasPoint.x - horizontalInset
        let localY = canvasPoint.y - (gridOriginY + verticalInset)
        let gridW = cellWidth * CGFloat(columns)
        let gridH = cellHeight * CGFloat(rows)
        let slopX: CGFloat = allowEdgeSlop ? cellWidth * 0.35 : 0
        let slopY: CGFloat = allowEdgeSlop ? cellHeight * 0.35 : 0
        guard localX >= -slopX, localX <= gridW + slopX,
              localY >= -slopY, localY <= gridH + slopY
        else { return nil }

        let col = min(max(Int(floor(localX / max(cellWidth, 1))), 0), columns - 1)
        let row = min(max(Int(floor(localY / max(cellHeight, 1))), 0), rows - 1)
        return row * columns + col
    }
}

public struct LaunchpadFolderMetrics: Equatable {
    public let cardWidth: CGFloat
    public let cardHeight: CGFloat
    public let columns: Int
    public let rows: Int
    public let perPage: Int
    public let cellWidth: CGFloat
    public let cellHeight: CGFloat
    public let iconSize: CGFloat

    public static func compute(
        canvasSize: CGSize,
        gridMetrics: LaunchpadGridMetrics,
        config cfg: LaunchpadConfig,
        appCount: Int
    ) -> LaunchpadFolderMetrics {
        let desiredIcon = gridMetrics.iconSize
        let minCellW = desiredIcon + 24
        let minCellH = desiredIcon + 38
        let rowSpacing: CGFloat = 12

        let ratio = CGFloat(min(max(cfg.folderWidthRatio, 0.40), 0.90))
        let maxW = max(440, canvasSize.width - 72)
        let minCardW = 3 * minCellW + 64
        let preferredW = min(maxW, max(440, canvasSize.width * ratio))
        let cardWidth = min(maxW, max(preferredW, minCardW))

        let innerW = max(360, cardWidth - 64)

        // Keep folder icons the same rendered size as page icons: reserve enough room
        // for iconSize + label, then fit the grid around that target.
        let targetCellW = max(gridMetrics.cellWidth * 0.92, 132, minCellW)
        let fittedColumns = max(3, Int((innerW / minCellW).rounded(.down)))
        let columns = min(max(Int((innerW / targetCellW).rounded()), 3), 9, fittedColumns)

        // Only lay out as many rows as the folder content needs (1...4), so a folder
        // with one or two rows doesn't show an empty trailing row.
        let contentRows = appCount <= 0 ? 1 : Int(ceil(Double(appCount) / Double(columns)))
        let rows = min(max(contentRows, 1), 4)
        let perPage = columns * rows
        let totalPages = max(1, Int(ceil(Double(appCount) / Double(perPage))))

        // Card height follows the rows: top inset (26) + row grid + pager / bottom inset.
        let topInset: CGFloat = 26
        let pagerHeight: CGFloat = 8 + 7 + 16
        let bottomInset = totalPages > 1 ? pagerHeight : topInset
        let rowGridHeight = CGFloat(rows) * minCellH + CGFloat(max(rows - 1, 0)) * rowSpacing
        let maxH = max(380, canvasSize.height - 100)
        let cardHeight = min(maxH, max(rowGridHeight + topInset + bottomInset, 160))
        let gridHeight = max(1, cardHeight - topInset - bottomInset)

        let cellW = innerW / CGFloat(columns)
        let rowHeight = max(1, (gridHeight - CGFloat(max(rows - 1, 0)) * rowSpacing) / CGFloat(rows))
        let fIconSize = min(desiredIcon, min(cellW - 24, rowHeight - 38))
        let iconSize = max(36, fIconSize)
        // Row pitch (tile + spacing) so hit-testing/drag rows follow the visible rows.
        let cellH = iconSize + 38 + rowSpacing

        return LaunchpadFolderMetrics(
            cardWidth: cardWidth,
            cardHeight: cardHeight,
            columns: columns,
            rows: rows,
            perPage: perPage,
            cellWidth: cellW,
            cellHeight: cellH,
            iconSize: iconSize
        )
    }
}

// MARK: - Isolated High-Frequency Observable States (Prevents 120Hz Full-Tree Rebuilds)

public enum LaunchpadDragOrigin: Equatable {
    case rootPage(pageIndex: Int, itemIndex: Int)
    case folder(folderID: UUID, appIndex: Int)
}

public enum LaunchpadDropTarget: Equatable {
    case reorderSlot(pageIndex: Int, slotIndex: Int)
    case mergeWithApp(pageIndex: Int, itemIndex: Int, itemID: String)
    case addToFolder(folderID: UUID, itemID: String)
    case reorderInFolder(folderID: UUID, targetIndex: Int)
    case extractOutsideFolder
}

/// Updated at 120Hz during trackpad two-finger swipe; observed ONLY by the page strip container.
@MainActor
public final class LaunchpadSwipeState: ObservableObject {
    @Published public var horizontalSwipeOffset: CGFloat = 0
}

/// Updated at 120Hz during drag pointer movement; observed ONLY by the single floating dragged icon preview.
@MainActor
public final class LaunchpadDragPointerState: ObservableObject {
    @Published public var location: CGPoint = .zero
    @Published public var draggedItem: LaunchpadGridItem? = nil
    @Published public var iconSize: CGFloat = 72
    @Published public var cellWidth: CGFloat = 120
}

/// Updated ONLY on discrete drag state transitions (start / target slot change / option key / end).
@MainActor
public final class LaunchpadDragState: ObservableObject {
    @Published public var isDragging: Bool = false
    @Published public var origin: LaunchpadDragOrigin? = nil
    @Published public var dropTarget: LaunchpadDropTarget? = nil
    @Published public var isOptionKeyHeld: Bool = false

    public var draggedItem: LaunchpadGridItem? = nil
}

@MainActor
public final class LaunchpadViewModel: ObservableObject {
    @Published public var backgroundRender: LaunchpadBackgroundRender = LaunchpadBackgroundRender(
        image: nil,
        solidColor: nil,
        useVisualEffect: true,
        luminance: 0.2,
        scrimOpacity: 0.16
    )
    @Published public var safeInsets: EdgeInsets = EdgeInsets(top: 28, leading: 0, bottom: 72, trailing: 0)
    @Published public var isOverlaySettingsPresented: Bool = false
    @Published public var inlineSettingsInitialTab: LaunchpadSettingsTab = .general
    @Published public var folderPageIndex: Int = 0
    @Published public var isEditingFolderName: Bool = false
    @Published public var editingFolderNameText: String = ""
    @Published public var searchFocusToken: Int = 0

    public let swipeState = LaunchpadSwipeState()
    public let dragState = LaunchpadDragState()
    public let dragPointer = LaunchpadDragPointerState()
    public let widgetDragState = LaunchpadWidgetDragState()

    /// Tracked folder card, grid & widget geometry in `"launchpadCanvas"` coordinates (non-published for zero redraw cost).
    public var canvasSize: CGSize = .zero
    public var folderCardFrameInCanvas: CGRect = .zero
    public var folderGridFrameInCanvas: CGRect = .zero
    public var folderCellSize: CGSize = CGSize(width: 140, height: 120)
    public var widgetFramesInCanvas: [LaunchpadWidgetKind: CGRect] = [:]
    public var widgetRenderOrder: [LaunchpadWidgetKind] = []

    // Callbacks wired by LaunchpadWindowController
    public var onDismiss: (() -> Void)?
    public var onLaunchApp: ((String) -> Void)?
    public var onShowBackgroundMenu: ((CGPoint) -> Void)?
    public var onOpenInlineSettings: (() -> Void)?
    public var onOpenMainSettings: (() -> Void)?
    public var onWidgetAction: ((LaunchpadWidgetAction) -> Void)?
    public var makeInlineSettingsView: ((LaunchpadSettingsTab) -> AnyView)?

    public init() {}

    public func beginFolderRename(_ folder: LaunchpadFolder) {
        editingFolderNameText = folder.name
        isEditingFolderName = true
    }

    public func commitFolderRename(folderID: UUID) {
        let trimmed = editingFolderNameText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            LaunchpadStore.shared.renameFolder(folderID: folderID, newName: trimmed)
        }
        isEditingFolderName = false
    }

    public func clearDragState() {
        dragState.isDragging = false
        dragState.origin = nil
        dragState.dropTarget = nil
        dragState.draggedItem = nil
        dragPointer.draggedItem = nil
        widgetDragState.clear()
    }
}

// MARK: - NSVisualEffectView Wrapper

private struct LaunchpadFrostedBackdrop: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .fullScreenUI
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if nsView.material != material { nsView.material = material }
        if nsView.blendingMode != blendingMode { nsView.blendingMode = blendingMode }
        if nsView.state != .active { nsView.state = .active }
    }
}

// MARK: - Isolated Background Layer (Never Redraws on Drag/Swipe/Hover)

private struct LaunchpadBackgroundLayerView: View {
    let render: LaunchpadBackgroundRender
    let size: CGSize

    var body: some View {
        ZStack {
            if render.useVisualEffect {
                LaunchpadFrostedBackdrop(material: .fullScreenUI, blendingMode: .behindWindow)
            } else if let nsImage = render.image {
                Image(nsImage: nsImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .clipped()
            } else if let solid = render.solidColor {
                Color(nsColor: solid)
            } else {
                Color(nsColor: NSColor(calibratedWhite: 0.14, alpha: 0.94))
            }

            if render.scrimOpacity > 0.001 {
                Color.black.opacity(render.scrimOpacity)
            }
        }
        .frame(width: size.width, height: size.height)
    }
}

// MARK: - Isolated Floating Dragged Preview (ONLY View Redrawing at 120Hz During Drag)

private struct LaunchpadFloatingDragOverlay: View {
    @ObservedObject var pointerState: LaunchpadDragPointerState
    @ObservedObject var dragState: LaunchpadDragState
    let installedApps: [String: LaunchpadAppInfo]
    let textColor: Color
    let shadowColor: Color
    let topBannerY: CGFloat
    let optionKeyGrouping: Bool
    let showItemNames: Bool

    var body: some View {
        ZStack {
            if let item = pointerState.draggedItem {
                Group {
                    switch item {
                    case .app(let path):
                        if let app = installedApps[path] {
                            VStack(spacing: 7) {
                                Image(nsImage: LaunchpadIconCache.shared.icon(forPath: app.bundlePath))
                                    .resizable()
                                    .interpolation(.high)
                                    .aspectRatio(contentMode: .fit)
                                    .frame(width: pointerState.iconSize * 1.08, height: pointerState.iconSize * 1.08)
                                if showItemNames {
                                    Text(app.displayName)
                                        .font(.system(size: min(max(pointerState.iconSize * 0.165, 11.5), 14)))
                                        .foregroundStyle(textColor)
                                        .lineLimit(1)
                                        .frame(maxWidth: max(pointerState.cellWidth - 14, pointerState.iconSize + 24))
                                }
                            }
                        }
                    case .folder(let folder):
                        LaunchpadFolderIconArtwork(
                            previewPaths: Array(folder.apps.prefix(9)),
                            containerSize: pointerState.iconSize * 1.08,
                            isMergeHighlighted: false
                        )
                    case .empty:
                        EmptyView()
                    }
                }
                .shadow(color: .black.opacity(0.32), radius: 12, y: 6)
                .position(pointerState.location)
            }

            if dragState.isDragging {
                if dragState.dropTarget == .extractOutsideFolder {
                    dragHintPill(icon: "arrow.up.right.square", text: "松开即可将 App 移出文件夹")
                        .position(x: pointerState.location.x, y: max(50, pointerState.location.y - pointerState.iconSize * 0.85))
                } else if optionKeyGrouping && dragState.isOptionKeyHeld {
                    VStack {
                        Spacer().frame(height: topBannerY)
                        dragHintPill(icon: "folder.badge.plus", text: "分组模式：拖放到目标图标或文件夹上松开即可分组")
                        Spacer()
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func dragHintPill(icon: String, text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
            Text(text)
                .font(.system(size: 12, weight: .medium))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Capsule().fill(Color.accentColor.opacity(0.92)))
        .shadow(color: .black.opacity(0.28), radius: 8, y: 3)
    }
}

// MARK: - Isolated Paged Viewport (ONLY View Observing 120Hz Swipe Offset)

private struct LaunchpadPagedViewport<PageContent: View>: View {
    @ObservedObject var swipeState: LaunchpadSwipeState
    let pages: [LaunchpadPage]
    let currentPageIndex: Int
    let pinnedDragPageIndex: Int?
    let canvasSize: CGSize
    let gridHeight: CGFloat
    @ViewBuilder let pageBuilder: (LaunchpadPage, Int) -> PageContent

    var body: some View {
        let baseOffset = -CGFloat(currentPageIndex) * canvasSize.width + swipeState.horizontalSwipeOffset

        HStack(spacing: 0) {
            ForEach(Array(pages.enumerated()), id: \.element.id) { pageIdx, page in
                // Lazy 3-page window, plus keep drag source page alive across multi-page drags
                if abs(pageIdx - currentPageIndex) <= 1 || pageIdx == pinnedDragPageIndex {
                    pageBuilder(page, pageIdx)
                        .frame(width: canvasSize.width, height: gridHeight)
                } else {
                    Color.clear
                        .frame(width: canvasSize.width, height: gridHeight)
                }
            }
        }
        .frame(width: canvasSize.width, height: gridHeight, alignment: .leading)
        .offset(x: baseOffset)
        .animation(
            swipeState.horizontalSwipeOffset == 0
                ? .interactiveSpring(response: 0.30, dampingFraction: 0.88)
                : nil,
            value: currentPageIndex
        )
    }
}

// MARK: - Main Overlay View

public struct LaunchpadOverlayView: View {
    @ObservedObject var store: LaunchpadStore
    @ObservedObject var viewModel: LaunchpadViewModel
    @ObservedObject var dragState: LaunchpadDragState
    @StateObject private var configSlice = ConfigSlice(\.launchpad)

    @State private var edgePagingTask: DispatchWorkItem?
    @State private var activeEdgeDirection: Int = 0

    private var cfg: LaunchpadConfig { configSlice.value }

    private var usesDarkText: Bool {
        switch cfg.textColorMode {
        case .white:
            return false
        case .black:
            return true
        case .auto:
            let render = viewModel.backgroundRender
            return render.luminance > 0.68 && render.scrimOpacity < 0.12
        }
    }

    private var primaryTextColor: Color {
        usesDarkText ? Color.black.opacity(0.88) : Color.white.opacity(0.96)
    }

    private var secondaryTextColor: Color {
        usesDarkText ? Color.black.opacity(0.55) : Color.white.opacity(0.65)
    }

    private var textShadowColor: Color {
        usesDarkText ? Color.white.opacity(0.30) : Color.black.opacity(0.50)
    }

    public init(store: LaunchpadStore, viewModel: LaunchpadViewModel) {
        self.store = store
        self.viewModel = viewModel
        self.dragState = viewModel.dragState
    }

    public var body: some View {
        GeometryReader { geo in
            let metrics = LaunchpadGridMetrics.compute(
                canvasSize: geo.size,
                safeInsets: viewModel.safeInsets,
                config: cfg
            )
            let isFolderOpen = store.openFolderID != nil
            let isSearching = !store.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let showWidgets = cfg.widgetsEnabled && !cfg.enabledWidgets.isEmpty && !isFolderOpen && !isSearching

            ZStack {
                // 1. Background Layer (isolated from drag & swipe)
                LaunchpadBackgroundLayerView(render: viewModel.backgroundRender, size: geo.size)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        handleBackgroundTap()
                    }

                // 2-5. Foreground content (fades and scales in/out as one unit)
                ZStack {
                    // 2. Main Launchpad Chrome (Search Bar + Pages/Search Results + Dots)
                    mainChromeLayer(geo: geo, metrics: metrics)

                    // 2.5 Full-Canvas Free-Draggable Widgets Layer
                    if showWidgets {
                        LaunchpadWidgetLayerView(
                            dragState: viewModel.widgetDragState,
                            usesDarkText: usesDarkText,
                            canvasSize: geo.size,
                            safeInsets: viewModel.safeInsets,
                            metrics: metrics,
                            onLaunchSystemTarget: { action in
                                viewModel.onWidgetAction?(action)
                            },
                            onFramesUpdated: { frames, order in
                                viewModel.widgetFramesInCanvas = frames
                                viewModel.widgetRenderOrder = order
                            }
                        )
                        .allowsHitTesting(!dragState.isDragging && !viewModel.isOverlaySettingsPresented)
                        .transition(.opacity)
                        .zIndex(12)
                    }

                    // 3. Expanded Folder Overlay
                    if let folder = store.openFolder {
                        expandedFolderOverlay(folder: folder, canvasSize: geo.size, metrics: metrics)
                            .transition(.asymmetric(
                                insertion: .opacity.combined(with: .scale(scale: 0.92)),
                                removal: .opacity.combined(with: .scale(scale: 0.96))
                            ))
                            .zIndex(20)
                    }

                    // 4. Isolated 120Hz Floating Drag Preview & Hints
                    LaunchpadFloatingDragOverlay(
                        pointerState: viewModel.dragPointer,
                        dragState: dragState,
                        installedApps: store.installedApps,
                        textColor: primaryTextColor,
                        shadowColor: textShadowColor,
                        topBannerY: metrics.topBarTop + metrics.searchBarHeight + 10,
                        optionKeyGrouping: cfg.optionKeyGrouping,
                        showItemNames: cfg.showItemNames
                    )
                    .zIndex(40)

                    // 5. In-Overlay Settings Sheet (BuhoLaunchpad-style live preview modal)
                    if viewModel.isOverlaySettingsPresented, let makeSettings = viewModel.makeInlineSettingsView {
                        ZStack {
                            Color.black.opacity(0.28)
                                .ignoresSafeArea()
                                .onTapGesture {
                                    viewModel.isOverlaySettingsPresented = false
                                }

                            makeSettings(viewModel.inlineSettingsInitialTab)
                                .frame(
                                    width: min(760, max(620, geo.size.width * 0.56)),
                                    height: min(560, max(460, geo.size.height * 0.62))
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .shadow(color: .black.opacity(0.36), radius: 24, y: 10)
                        }
                        .transition(.opacity.combined(with: .scale(scale: 0.97)))
                        .zIndex(60)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .coordinateSpace(name: "launchpadCanvas")
            .onAppear {
                viewModel.canvasSize = geo.size
            }
            .onChange(of: geo.size) { newSize in
                viewModel.canvasSize = newSize
            }
            .animation(.easeOut(duration: 0.16), value: viewModel.isOverlaySettingsPresented)
            .animation(.spring(response: 0.32, dampingFraction: 0.86), value: store.openFolderID)
        }
        .ignoresSafeArea()
        .sabeeerDisableFocusRing()
    }

    // MARK: - Main Chrome Layer (Avoids Blur Pass When No Folder Is Open)

    @ViewBuilder
    private func mainChromeLayer(geo: GeometryProxy, metrics: LaunchpadGridMetrics) -> some View {
        let isFolderOpen = store.openFolderID != nil
        let isSearching = !store.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        let content = VStack(spacing: 0) {
            Spacer().frame(height: metrics.topBarTop)

            searchBarView
                .frame(height: metrics.searchBarHeight)
                .opacity(isFolderOpen ? 0.0 : 1.0)
                .allowsHitTesting(!isFolderOpen && !viewModel.isOverlaySettingsPresented)

            Spacer().frame(height: metrics.searchToGridSpacing)

            // Reserve vertical space for top-docked widgets (rendered interactively in LaunchpadWidgetLayerView)
            if metrics.widgetBarHeight > 0 && metrics.widgetPosition == .top {
                Spacer()
                    .frame(height: metrics.widgetBarHeight + metrics.widgetBarSpacing)
            }

            if isSearching {
                searchResultsView(metrics: metrics)
                    .frame(width: geo.size.width, height: metrics.gridHeight)
            } else {
                let pinnedPage: Int? = {
                    if case .rootPage(let p, _) = dragState.origin { return p }
                    return nil
                }()
                LaunchpadPagedViewport(
                    swipeState: viewModel.swipeState,
                    pages: store.currentPages,
                    currentPageIndex: store.currentPageIndex,
                    pinnedDragPageIndex: pinnedPage,
                    canvasSize: geo.size,
                    gridHeight: metrics.gridHeight
                ) { page, pageIdx in
                    pageGridContent(
                        page: page,
                        pageIndex: pageIdx,
                        canvasSize: geo.size,
                        metrics: metrics
                    )
                }
                .frame(width: geo.size.width, height: metrics.gridHeight)
            }

            // Reserve vertical space for bottom-docked widgets
            if metrics.widgetBarHeight > 0 && metrics.widgetPosition == .bottom {
                Spacer()
                    .frame(height: metrics.widgetBarSpacing + metrics.widgetBarHeight)
            }

            Spacer().frame(height: metrics.gridToDotsSpacing)

            pageIndicatorDots
                .frame(height: metrics.dotsHeight)
                .opacity(!isSearching && !isFolderOpen ? 1 : 0)

            Spacer().frame(height: metrics.bottomPadding)
        }

        content
            .scaleEffect(isFolderOpen ? 0.94 : 1.0)
            .opacity(isFolderOpen ? 0.32 : 1.0)
            .allowsHitTesting(!isFolderOpen)
            .animation(.easeOut(duration: 0.20), value: isFolderOpen)
    }

    // MARK: - Top Search Bar

    private var searchBarView: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(secondaryTextColor)

            LaunchpadSearchTextField(
                text: $store.searchQuery,
                placeholder: "搜索",
                usesDarkText: usesDarkText,
                focusToken: viewModel.searchFocusToken
            )

            if !store.searchQuery.isEmpty {
                Button {
                    store.searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(secondaryTextColor)
                }
                .buttonStyle(.plain)
            }

            if !cfg.hideSearchMenuButton {
                Button {
                    if let event = NSApp.currentEvent {
                        viewModel.onShowBackgroundMenu?(event.locationInWindow)
                    } else {
                        viewModel.onOpenInlineSettings?()
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(secondaryTextColor)
                }
                .buttonStyle(.plain)
                .help("菜单与设置")
            }
        }
        .padding(.horizontal, 12)
        .frame(width: 268, height: 32)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(usesDarkText ? Color.black.opacity(0.08) : Color.white.opacity(0.14))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(usesDarkText ? Color.black.opacity(0.18) : Color.white.opacity(0.28), lineWidth: 0.75)
        )
    }

    // MARK: - Single Page Grid

    private func pageGridContent(
        page: LaunchpadPage,
        pageIndex: Int,
        canvasSize: CGSize,
        metrics: LaunchpadGridMetrics
    ) -> some View {
        let totalSlots = cfg.rows * cfg.columns
        let slotCount = cfg.freeLayout ? totalSlots : min(page.items.count, totalSlots)

        return ZStack(alignment: .topLeading) {
            // Empty slot indicators when dragging in Free Layout mode
            if cfg.freeLayout && dragState.isDragging {
                ForEach(0..<totalSlots, id: \.self) { slotIdx in
                    let hasNonEmptyItem = slotIdx < page.items.count && !page.items[slotIdx].isEmpty
                    if !hasNonEmptyItem {
                        let center = metrics.slotCenterInPage(slotIndex: slotIdx)
                        let isTargeted = (dragState.dropTarget == .reorderSlot(pageIndex: pageIndex, slotIndex: slotIdx))
                        RoundedRectangle(cornerRadius: metrics.iconSize * 0.22, style: .continuous)
                            .strokeBorder(
                                isTargeted ? Color.accentColor : Color.white.opacity(0.24),
                                style: StrokeStyle(lineWidth: isTargeted ? 2.5 : 1.2, dash: [5, 4])
                            )
                            .background(
                                RoundedRectangle(cornerRadius: metrics.iconSize * 0.22, style: .continuous)
                                    .fill(isTargeted ? Color.accentColor.opacity(0.22) : Color.white.opacity(0.04))
                            )
                            .frame(width: metrics.iconSize, height: metrics.iconSize)
                            .position(x: center.x, y: center.y - 10)
                    }
                }
            }

            // App / Folder items
            ForEach(0..<slotCount, id: \.self) { slotIdx in
                if slotIdx < page.items.count {
                    let item = page.items[slotIdx]
                    if !item.isEmpty {
                        let center = metrics.slotCenterInPage(slotIndex: slotIdx)
                        let isBeingDragged = (dragState.origin == .rootPage(pageIndex: pageIndex, itemIndex: slotIdx))
                        let isMergeTarget = isItemMergeTargeted(item: item)
                        let isReorderTarget = (dragState.dropTarget == .reorderSlot(pageIndex: pageIndex, slotIndex: slotIdx))

                        gridTileView(
                            item: item,
                            pageIndex: pageIndex,
                            slotIndex: slotIdx,
                            metrics: metrics,
                            canvasSize: canvasSize,
                            isMergeTarget: isMergeTarget,
                            isReorderTarget: isReorderTarget
                        )
                        .opacity(isBeingDragged ? 0.14 : 1.0)
                        .scaleEffect(isBeingDragged ? 0.90 : (isMergeTarget ? 1.10 : 1.0))
                        .animation(.easeOut(duration: 0.12), value: isMergeTarget)
                        .position(center)
                    }
                }
            }
        }
        .frame(width: canvasSize.width, height: metrics.gridHeight, alignment: .topLeading)
    }

    @ViewBuilder
    private func gridTileView(
        item: LaunchpadGridItem,
        pageIndex: Int,
        slotIndex: Int,
        metrics: LaunchpadGridMetrics,
        canvasSize: CGSize,
        isMergeTarget: Bool,
        isReorderTarget: Bool
    ) -> some View {
        let dragGesture = DragGesture(minimumDistance: 6, coordinateSpace: .named("launchpadCanvas"))
            .onChanged { value in
                handleRootDragChanged(
                    item: item,
                    pageIndex: pageIndex,
                    itemIndex: slotIndex,
                    location: value.location,
                    canvasSize: canvasSize,
                    metrics: metrics
                )
            }
            .onEnded { value in
                handleRootDragEnded(
                    location: value.location,
                    canvasSize: canvasSize,
                    metrics: metrics
                )
            }

        Group {
            switch item {
            case .app(let path):
                if let app = store.installedApps[path] {
                    LaunchpadAppTileView(
                        app: app,
                        iconSize: metrics.iconSize,
                        cellWidth: metrics.cellWidth,
                        showNames: cfg.showItemNames,
                        textColor: primaryTextColor,
                        shadowColor: textShadowColor,
                        isMergeHighlighted: isMergeTarget,
                        isSlotHighlighted: isReorderTarget,
                        onTap: {
                            guard !dragState.isDragging else { return }
                            viewModel.onLaunchApp?(app.bundlePath)
                        }
                    )
                }
            case .folder(let folder):
                LaunchpadFolderTileView(
                    folder: folder,
                    iconSize: metrics.iconSize,
                    cellWidth: metrics.cellWidth,
                    showNames: cfg.showItemNames,
                    textColor: primaryTextColor,
                    shadowColor: textShadowColor,
                    isMergeHighlighted: isMergeTarget,
                    isSlotHighlighted: isReorderTarget,
                    onTap: {
                        guard !dragState.isDragging else { return }
                        viewModel.folderPageIndex = 0
                        viewModel.isEditingFolderName = false
                        withAnimation(.easeOut(duration: 0.20)) {
                            store.openFolderID = folder.id
                        }
                    }
                )
            case .empty:
                EmptyView()
            }
        }
        .simultaneousGesture(dragGesture)
    }

    // MARK: - Search Results Grid

    private func searchResultsView(metrics: LaunchpadGridMetrics) -> some View {
        let matches = store.filteredApps
        let cols = Array(repeating: GridItem(.fixed(metrics.cellWidth), spacing: 0), count: cfg.columns)

        return Group {
            if matches.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 38, weight: .light))
                        .foregroundStyle(secondaryTextColor)
                    Text("未找到与「\(store.searchQuery)」匹配的应用")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(secondaryTextColor)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVGrid(columns: cols, spacing: 14) {
                        ForEach(Array(matches.enumerated()), id: \.element.id) { idx, app in
                            LaunchpadAppTileView(
                                app: app,
                                iconSize: metrics.iconSize,
                                cellWidth: metrics.cellWidth,
                                showNames: cfg.showItemNames,
                                textColor: primaryTextColor,
                                shadowColor: textShadowColor,
                                isMergeHighlighted: false,
                                isSlotHighlighted: idx == store.selectedSearchIndex,
                                onTap: {
                                    viewModel.onLaunchApp?(app.bundlePath)
                                }
                            )
                        }
                    }
                    .padding(.horizontal, metrics.horizontalInset)
                    .padding(.vertical, 12)
                }
            }
        }
    }

    // MARK: - Expanded Folder Overlay

    private func expandedFolderOverlay(
        folder: LaunchpadFolder,
        canvasSize: CGSize,
        metrics: LaunchpadGridMetrics
    ) -> some View {
        let fm = LaunchpadFolderMetrics.compute(canvasSize: canvasSize, gridMetrics: metrics, config: cfg, appCount: folder.apps.count)
        let cardWidth = fm.cardWidth
        let cardHeight = fm.cardHeight
        let folderCols = fm.columns
        let perPage = fm.perPage
        let totalPages = max(1, Int(ceil(Double(folder.apps.count) / Double(perPage))))
        let clampedPage = min(max(viewModel.folderPageIndex, 0), totalPages - 1)
        let pageStart = clampedPage * perPage
        let pageEnd = min(pageStart + perPage, folder.apps.count)
        let visibleApps = pageStart < pageEnd ? Array(folder.apps[pageStart..<pageEnd]) : []

        let cellW = fm.cellWidth
        let cellH = fm.cellHeight
        let fIconSize = fm.iconSize

        return ZStack {
            // Dimmed backdrop click dismisses folder
            Color.black.opacity(0.36)
                .ignoresSafeArea()
                .onTapGesture {
                    closeExpandedFolder(folderID: folder.id)
                }

            VStack(spacing: 22) {
                if viewModel.isEditingFolderName {
                    TextField("文件夹名称", text: $viewModel.editingFolderNameText, onCommit: {
                        viewModel.commitFolderRename(folderID: folder.id)
                    })
                    .textFieldStyle(.plain)
                    .font(.system(size: 28, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 6)
                    .frame(maxWidth: 360)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.white.opacity(0.16))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(Color.white.opacity(0.35), lineWidth: 1)
                            )
                    )
                } else {
                    Text(folder.name)
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.42), radius: 4, y: 1)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            viewModel.beginFolderRename(folder)
                        }
                        .help("点击重命名文件夹")
                        .opacity(cfg.showItemNames ? 1 : 0)
                        .allowsHitTesting(cfg.showItemNames)
                }

                // Frosted Glass Folder Card
                ZStack {
                    RoundedRectangle(cornerRadius: 34, style: .continuous)
                        .fill(Color.white.opacity(0.12))
                        .background(
                            LaunchpadFrostedBackdrop(material: .hudWindow, blendingMode: .withinWindow)
                                .clipShape(RoundedRectangle(cornerRadius: 34, style: .continuous))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 34, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
                        )
                        .shadow(color: .black.opacity(0.30), radius: 24, y: 10)

                    VStack(spacing: 8) {
                        LazyVGrid(
                            columns: Array(repeating: GridItem(.fixed(cellW), spacing: 0), count: folderCols),
                            spacing: 12
                        ) {
                            ForEach(Array(visibleApps.enumerated()), id: \.element) { localIdx, appPath in
                                let globalIdx = pageStart + localIdx
                                if let app = store.installedApps[appPath] {
                                    let isDragged = (dragState.origin == .folder(folderID: folder.id, appIndex: globalIdx))
                                    let isTargeted = (dragState.dropTarget == .reorderInFolder(folderID: folder.id, targetIndex: globalIdx))

                                    LaunchpadAppTileView(
                                        app: app,
                                        iconSize: fIconSize,
                                        cellWidth: cellW,
                                        showNames: cfg.showItemNames,
                                        textColor: .white,
                                        shadowColor: Color.black.opacity(0.5),
                                        isMergeHighlighted: false,
                                        isSlotHighlighted: isTargeted,
                                        onTap: {
                                            guard !dragState.isDragging else { return }
                                            viewModel.onLaunchApp?(app.bundlePath)
                                        }
                                    )
                                    .opacity(isDragged ? 0.14 : 1.0)
                                    .simultaneousGesture(
                                        DragGesture(minimumDistance: 6, coordinateSpace: .named("launchpadCanvas"))
                                            .onChanged { value in
                                                handleFolderDragChanged(
                                                    appPath: appPath,
                                                    folder: folder,
                                                    appIndex: globalIdx,
                                                    pageStart: pageStart,
                                                    folderCols: folderCols,
                                                    cellW: cellW,
                                                    cellH: cellH,
                                                    fIconSize: fIconSize,
                                                    location: value.location
                                                )
                                            }
                                            .onEnded { value in
                                                handleFolderDragEnded(
                                                    folder: folder,
                                                    location: value.location,
                                                    metrics: metrics
                                                )
                                            }
                                    )
                                }
                            }
                        }
                        .padding(.horizontal, 28)
                        .padding(.top, 26)
                        .background(
                            GeometryReader { g in
                                Color.clear
                                    .onAppear {
                                        viewModel.folderGridFrameInCanvas = g.frame(in: .named("launchpadCanvas"))
                                        viewModel.folderCellSize = CGSize(width: cellW, height: cellH)
                                    }
                                    .onChange(of: g.frame(in: .named("launchpadCanvas"))) { newFrame in
                                        viewModel.folderGridFrameInCanvas = newFrame
                                        viewModel.folderCellSize = CGSize(width: cellW, height: cellH)
                                    }
                            }
                        )

                        Spacer(minLength: 0)

                        if totalPages > 1 {
                            HStack(spacing: 8) {
                                ForEach(0..<totalPages, id: \.self) { p in
                                    Circle()
                                        .fill(p == clampedPage ? Color.white : Color.white.opacity(0.35))
                                        .frame(width: 7, height: 7)
                                        .onTapGesture {
                                            withAnimation(.easeOut(duration: 0.18)) {
                                                viewModel.folderPageIndex = p
                                            }
                                        }
                                }
                            }
                            .padding(.bottom, 16)
                        }
                    }
                }
                .frame(width: cardWidth, height: cardHeight)
                .background(
                    GeometryReader { g in
                        Color.clear
                            .onAppear {
                                viewModel.folderCardFrameInCanvas = g.frame(in: .named("launchpadCanvas"))
                            }
                            .onChange(of: g.frame(in: .named("launchpadCanvas"))) { newFrame in
                                viewModel.folderCardFrameInCanvas = newFrame
                            }
                    }
                )
            }
        }
    }

    // MARK: - Bottom Page Indicator Dots

    private var pageIndicatorDots: some View {
        let count = max(1, store.currentPages.count)
        return HStack(spacing: 10) {
            ForEach(0..<count, id: \.self) { idx in
                let active = idx == store.currentPageIndex
                Circle()
                    .fill(
                        active
                            ? (usesDarkText ? Color.black.opacity(0.85) : Color.white.opacity(0.95))
                            : (usesDarkText ? Color.black.opacity(0.28) : Color.white.opacity(0.35))
                    )
                    .frame(width: active ? 8 : 7, height: active ? 8 : 7)
                    .contentShape(Circle().inset(by: -6))
                    .onTapGesture {
                        withAnimation(.interactiveSpring(response: 0.30, dampingFraction: 0.88)) {
                            store.goToPage(idx)
                        }
                    }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    // MARK: - Actions & Drag/Drop Math (Fixed Canvas Coordinates!)

    private func handleBackgroundTap() {
        if viewModel.isOverlaySettingsPresented {
            viewModel.isOverlaySettingsPresented = false
            return
        }
        if let folderID = store.openFolderID {
            closeExpandedFolder(folderID: folderID)
            return
        }
        viewModel.onDismiss?()
    }

    private func closeExpandedFolder(folderID: UUID) {
        if viewModel.isEditingFolderName {
            viewModel.commitFolderRename(folderID: folderID)
        }
        withAnimation(.easeOut(duration: 0.16)) {
            store.openFolderID = nil
        }
    }

    private func isItemMergeTargeted(item: LaunchpadGridItem) -> Bool {
        switch dragState.dropTarget {
        case .mergeWithApp(_, _, let id):
            return item.id == id
        case .addToFolder(_, let id):
            return item.id == id
        default:
            return false
        }
    }

    private func handleRootDragChanged(
        item: LaunchpadGridItem,
        pageIndex: Int,
        itemIndex: Int,
        location: CGPoint,
        canvasSize: CGSize,
        metrics: LaunchpadGridMetrics
    ) {
        let optionHeld = NSEvent.modifierFlags.contains(.option)
        if dragState.isOptionKeyHeld != optionHeld {
            dragState.isOptionKeyHeld = optionHeld
        }

        // Update 120Hz pointer state (ONLY redraws the floating preview!)
        viewModel.dragPointer.location = location

        if !dragState.isDragging {
            dragState.draggedItem = item
            dragState.origin = .rootPage(pageIndex: pageIndex, itemIndex: itemIndex)
            dragState.isDragging = true
            viewModel.dragPointer.iconSize = metrics.iconSize
            viewModel.dragPointer.cellWidth = metrics.cellWidth
            viewModel.dragPointer.draggedItem = item
        }

        // Edge hover page switching
        updateEdgePaging(location: location, canvasWidth: canvasSize.width)

        // Compute drop target on the currently visible page in EXACT canvas coordinates
        let targetPage = store.currentPageIndex
        let nextTarget = computeRootDropTarget(
            draggedItem: item,
            origin: dragState.origin ?? .rootPage(pageIndex: pageIndex, itemIndex: itemIndex),
            locationInCanvas: location,
            targetPage: targetPage,
            metrics: metrics,
            optionGroupingActive: cfg.optionKeyGrouping && optionHeld
        )
        // Only publish when target actually changes!
        if dragState.dropTarget != nextTarget {
            dragState.dropTarget = nextTarget
        }
    }

    private func handleRootDragEnded(
        location: CGPoint,
        canvasSize: CGSize,
        metrics: LaunchpadGridMetrics
    ) {
        cancelEdgePaging()
        let origin = dragState.origin
        let draggedItem = dragState.draggedItem
        let optionHeld = NSEvent.modifierFlags.contains(.option)

        defer {
            viewModel.clearDragState()
            store.removeTrailingEmptyPages()
        }

        guard let origin, let draggedItem, case .rootPage(let srcPage, let srcIdx) = origin else { return }

        let targetPage = store.currentPageIndex
        let resolvedTarget = computeRootDropTarget(
            draggedItem: draggedItem,
            origin: origin,
            locationInCanvas: location,
            targetPage: targetPage,
            metrics: metrics,
            optionGroupingActive: cfg.optionKeyGrouping && optionHeld
        )

        withAnimation(.easeOut(duration: 0.22)) {
            switch resolvedTarget {
            case .mergeWithApp(let dstPage, let dstIdx, _):
                if let createdFolderID = store.createFolder(
                    sourcePage: srcPage,
                    sourceIndex: srcIdx,
                    targetPage: dstPage,
                    targetIndex: dstIdx
                ) {
                    store.currentPageIndex = min(dstPage, max(0, store.currentPages.count - 1))
                    store.openFolderID = createdFolderID
                    if let folder = store.openFolder {
                        viewModel.beginFolderRename(folder)
                    }
                }
            case .addToFolder(let folderID, _):
                store.addAppToFolder(sourcePage: srcPage, sourceIndex: srcIdx, targetFolderID: folderID)
            case .reorderSlot(let dstPage, let dstSlot):
                store.moveItem(fromPage: srcPage, sourceIndex: srcIdx, toPage: dstPage, targetIndex: dstSlot)
            case .reorderInFolder, .extractOutsideFolder, .none:
                break
            }
        }
    }

    private func handleFolderDragChanged(
        appPath: String,
        folder: LaunchpadFolder,
        appIndex: Int,
        pageStart: Int,
        folderCols: Int,
        cellW: CGFloat,
        cellH: CGFloat,
        fIconSize: CGFloat,
        location: CGPoint
    ) {
        viewModel.dragPointer.location = location

        if !dragState.isDragging {
            dragState.draggedItem = .app(appPath)
            dragState.origin = .folder(folderID: folder.id, appIndex: appIndex)
            dragState.isDragging = true
            viewModel.dragPointer.iconSize = fIconSize
            viewModel.dragPointer.cellWidth = cellW
            viewModel.dragPointer.draggedItem = .app(appPath)
        }

        let expandedCard = viewModel.folderCardFrameInCanvas.insetBy(dx: -16, dy: -16)
        let nextTarget: LaunchpadDropTarget
        if !expandedCard.contains(location) {
            nextTarget = .extractOutsideFolder
        } else {
            let localX = location.x - viewModel.folderGridFrameInCanvas.minX
            let localY = location.y - viewModel.folderGridFrameInCanvas.minY
            let col = min(max(Int(floor(localX / max(cellW, 1))), 0), folderCols - 1)
            let row = max(Int(floor(localY / max(cellH, 1))), 0)
            let targetIdx = min(pageStart + row * folderCols + col, max(0, folder.apps.count - 1))
            nextTarget = .reorderInFolder(folderID: folder.id, targetIndex: targetIdx)
        }

        if dragState.dropTarget != nextTarget {
            dragState.dropTarget = nextTarget
        }
    }

    private func handleFolderDragEnded(
        folder: LaunchpadFolder,
        location: CGPoint,
        metrics: LaunchpadGridMetrics
    ) {
        let origin = dragState.origin
        let item = dragState.draggedItem
        let finalTarget = dragState.dropTarget

        defer {
            viewModel.clearDragState()
        }

        guard let origin,
              case .folder(let folderID, let srcIndex) = origin,
              case .app(let appPath) = item
        else { return }

        withAnimation(.easeOut(duration: 0.22)) {
            switch finalTarget {
            case .extractOutsideFolder:
                let slotIdx = metrics.slotIndex(at: location)
                store.extractAppFromFolder(
                    appPath: appPath,
                    folderID: folderID,
                    toPage: store.currentPageIndex,
                    targetIndex: slotIdx
                )
                store.openFolderID = nil
            case .reorderInFolder(_, let dstIndex):
                if dstIndex != srcIndex {
                    store.reorderAppInFolder(folderID: folderID, fromIndex: srcIndex, toIndex: dstIndex)
                }
            default:
                break
            }
        }
    }

    private func computeRootDropTarget(
        draggedItem: LaunchpadGridItem,
        origin: LaunchpadDragOrigin,
        locationInCanvas: CGPoint,
        targetPage: Int,
        metrics: LaunchpadGridMetrics,
        optionGroupingActive: Bool
    ) -> LaunchpadDropTarget? {
        guard store.currentPages.indices.contains(targetPage) else { return nil }
        let page = store.currentPages[targetPage]
        guard let slotIdx = metrics.slotIndex(at: locationInCanvas) else { return nil }

        if origin == .rootPage(pageIndex: targetPage, itemIndex: slotIdx) {
            return nil
        }

        let isDraggingApp: Bool
        if case .app = draggedItem { isDraggingApp = true } else { isDraggingApp = false }

        if isDraggingApp, slotIdx < page.items.count {
            let targetItem = page.items[slotIdx]
            // EXACT canvas-space icon center (includes metrics.gridOriginY!)
            let iconCenter = metrics.iconCenterInCanvas(slotIndex: slotIdx)
            let dist = hypot(locationInCanvas.x - iconCenter.x, locationInCanvas.y - iconCenter.y)

            switch targetItem {
            case .folder(let folder):
                // Generous magnetic catch radius when dragging an app over a folder!
                let folderRadius = optionGroupingActive
                    ? max(metrics.cellWidth, metrics.cellHeight) * 0.72
                    : max(metrics.iconSize * 0.72, min(metrics.cellWidth, metrics.cellHeight) * 0.44)
                if dist <= folderRadius {
                    return .addToFolder(folderID: folder.id, itemID: targetItem.id)
                }
            case .app:
                let appMergeRadius = optionGroupingActive
                    ? max(metrics.cellWidth, metrics.cellHeight) * 0.72
                    : metrics.iconSize * 0.50
                if dist <= appMergeRadius {
                    return .mergeWithApp(pageIndex: targetPage, itemIndex: slotIdx, itemID: targetItem.id)
                }
            case .empty:
                break
            }
        }

        // When Option-key grouping is active and dragging an app, suppress reorder shifting so icons stay still
        if optionGroupingActive && isDraggingApp {
            return nil
        }

        return .reorderSlot(pageIndex: targetPage, slotIndex: slotIdx)
    }

    private func updateEdgePaging(location: CGPoint, canvasWidth: CGFloat) {
        let edgeMargin: CGFloat = 64
        let desiredDir: Int
        if location.x < edgeMargin && store.currentPageIndex > 0 {
            desiredDir = -1
        } else if location.x > canvasWidth - edgeMargin {
            desiredDir = 1
        } else {
            desiredDir = 0
        }

        if desiredDir == activeEdgeDirection { return }
        cancelEdgePaging()
        activeEdgeDirection = desiredDir
        guard desiredDir != 0 else { return }

        let work = DispatchWorkItem {
            if desiredDir < 0 {
                withAnimation(.interactiveSpring(response: 0.30, dampingFraction: 0.88)) {
                    store.goToPreviousPage()
                }
            } else {
                if store.currentPageIndex < store.currentPages.count - 1 {
                    withAnimation(.interactiveSpring(response: 0.30, dampingFraction: 0.88)) {
                        store.goToNextPage()
                    }
                } else {
                    let newPage = store.ensureTrailingPageForDrag()
                    withAnimation(.interactiveSpring(response: 0.30, dampingFraction: 0.88)) {
                        store.goToPage(newPage)
                    }
                }
            }
            activeEdgeDirection = 0
        }
        edgePagingTask = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    private func cancelEdgePaging() {
        edgePagingTask?.cancel()
        edgePagingTask = nil
        activeEdgeDirection = 0
    }
}

// MARK: - App Tile View (Lightweight, No NSViewRepresentable, Pre-Downsampled Bitmap)

private struct LaunchpadAppTileView: View {
    let app: LaunchpadAppInfo
    let iconSize: CGFloat
    let cellWidth: CGFloat
    let showNames: Bool
    let textColor: Color
    let shadowColor: Color
    let isMergeHighlighted: Bool
    let isSlotHighlighted: Bool
    let onTap: () -> Void

    @State private var isHovering = false

    var body: some View {
        VStack(spacing: 7) {
            ZStack {
                if isMergeHighlighted {
                    RoundedRectangle(cornerRadius: iconSize * 0.24, style: .continuous)
                        .fill(Color.white.opacity(0.26))
                        .overlay(
                            RoundedRectangle(cornerRadius: iconSize * 0.24, style: .continuous)
                                .stroke(Color.white.opacity(0.92), lineWidth: 2.2)
                        )
                        .frame(width: iconSize + 14, height: iconSize + 14)
                        .allowsHitTesting(false)
                } else if isSlotHighlighted {
                    RoundedRectangle(cornerRadius: iconSize * 0.24, style: .continuous)
                        .fill(Color.accentColor.opacity(0.22))
                        .overlay(
                            RoundedRectangle(cornerRadius: iconSize * 0.24, style: .continuous)
                                .stroke(Color.accentColor.opacity(0.92), lineWidth: 2)
                        )
                        .frame(width: iconSize + 10, height: iconSize + 10)
                        .allowsHitTesting(false)
                }

                Image(nsImage: LaunchpadIconCache.shared.icon(forPath: app.bundlePath))
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: iconSize, height: iconSize)
                    .contentShape(RoundedRectangle(cornerRadius: iconSize * 0.22, style: .continuous))
                    .scaleEffect(isHovering ? 1.04 : 1.0)
                    .onHover { hovering in
                        isHovering = hovering
                    }
                    .onTapGesture {
                        onTap()
                    }
            }
            .frame(width: iconSize + 14, height: iconSize + 14)

            if showNames {
                Text(app.displayName)
                    .font(.system(size: min(max(iconSize * 0.165, 11.5), 14), weight: .regular))
                    .foregroundStyle(textColor)
                    .shadow(color: shadowColor, radius: 1.5, y: 1)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .onTapGesture {
                        onTap()
                    }
                    .frame(maxWidth: max(cellWidth - 14, iconSize + 24))
            }
        }
        .frame(width: cellWidth)
    }
}

// MARK: - Folder 3x3 Thumbnail Composite (Flattened via drawingGroup -> 1 GPU Texture per Folder)

private struct LaunchpadFolderIconArtwork: View, Equatable {
    let previewPaths: [String]
    let containerSize: CGFloat
    let isMergeHighlighted: Bool

    var body: some View {
        let padding = containerSize * 0.12
        let spacing = containerSize * 0.06
        let miniSize = max(10, (containerSize - padding * 2 - spacing * 2) / 3.0)
        let cornerRadius = containerSize * 0.23

        ZStack(alignment: .topTrailing) {
            // Flatten only the inner icon grid + highlight stroke; the "+" badge lives outside
            // the drawingGroup layer so its (5, -5) offset is never clipped by rasterization.
            ZStack {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.black.opacity(0.12))
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(Color.white.opacity(isMergeHighlighted ? 0.28 : 0.16))
                    )
                    .overlay(
                        Group {
                            if isMergeHighlighted {
                                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.88), lineWidth: 2.0)
                            }
                        }
                    )
                    .frame(width: containerSize, height: containerSize)

                VStack(spacing: spacing) {
                    ForEach(0..<3, id: \.self) { row in
                        HStack(spacing: spacing) {
                            ForEach(0..<3, id: \.self) { col in
                                let idx = row * 3 + col
                                if idx < previewPaths.count {
                                    Image(nsImage: LaunchpadIconCache.shared.miniIcon(forPath: previewPaths[idx]))
                                        .resizable()
                                        .interpolation(.medium)
                                        .aspectRatio(contentMode: .fit)
                                        .frame(width: miniSize, height: miniSize)
                                } else {
                                    Color.clear.frame(width: miniSize, height: miniSize)
                                }
                            }
                        }
                    }
                }
                .padding(padding)
                .frame(width: containerSize, height: containerSize)
            }
            .frame(width: containerSize, height: containerSize)
            .drawingGroup()

            if isMergeHighlighted {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: max(16, containerSize * 0.24)))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Color.accentColor)
                    .offset(x: 5, y: -5)
            }
        }
    }
}

private struct LaunchpadFolderTileView: View {
    let folder: LaunchpadFolder
    let iconSize: CGFloat
    let cellWidth: CGFloat
    let showNames: Bool
    let textColor: Color
    let shadowColor: Color
    let isMergeHighlighted: Bool
    let isSlotHighlighted: Bool
    let onTap: () -> Void

    @State private var isHovering = false

    var body: some View {
        let previewPaths = Array(folder.apps.prefix(9))
        let containerSize = iconSize
        let cornerRadius = containerSize * 0.23

        VStack(spacing: 7) {
            ZStack {
                if isSlotHighlighted {
                    RoundedRectangle(cornerRadius: cornerRadius + 4, style: .continuous)
                        .stroke(Color.accentColor.opacity(0.9), lineWidth: 2)
                        .frame(width: containerSize + 10, height: containerSize + 10)
                        .allowsHitTesting(false)
                }

                LaunchpadFolderIconArtwork(
                    previewPaths: previewPaths,
                    containerSize: containerSize,
                    isMergeHighlighted: isMergeHighlighted
                )
                .equatable()
                .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .scaleEffect(isHovering ? 1.04 : 1.0)
                .onHover { hovering in
                    isHovering = hovering
                }
                .onTapGesture {
                    onTap()
                }
            }
            .frame(width: iconSize + 14, height: iconSize + 14)

            if showNames {
                Text(folder.name)
                    .font(.system(size: min(max(iconSize * 0.165, 11.5), 14), weight: .regular))
                    .foregroundStyle(textColor)
                    .shadow(color: shadowColor, radius: 1.5, y: 1)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .onTapGesture {
                        onTap()
                    }
                    .frame(maxWidth: max(cellWidth - 14, iconSize + 24))
            }
        }
        .frame(width: cellWidth)
    }
}

// MARK: - Native AppKit Search TextField

private struct LaunchpadSearchTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let usesDarkText: Bool
    let focusToken: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let tf = NSTextField()
        tf.isBordered = false
        tf.drawsBackground = false
        tf.focusRingType = .none
        tf.font = .systemFont(ofSize: 13.5, weight: .regular)
        tf.delegate = context.coordinator
        tf.cell?.usesSingleLineMode = true
        tf.cell?.isScrollable = true
        applyAppearance(to: tf)
        return tf
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        if context.coordinator.lastUsesDarkText != usesDarkText {
            context.coordinator.lastUsesDarkText = usesDarkText
            applyAppearance(to: nsView)
        }
        if context.coordinator.lastFocusToken != focusToken {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async {
                nsView.window?.makeFirstResponder(nsView)
                nsView.currentEditor()?.moveToEndOfLine(nil)
            }
        }
    }

    private func applyAppearance(to tf: NSTextField) {
        let textColor: NSColor = usesDarkText ? NSColor.black.withAlphaComponent(0.9) : NSColor.white.withAlphaComponent(0.96)
        let placeholderColor: NSColor = usesDarkText ? NSColor.black.withAlphaComponent(0.45) : NSColor.white.withAlphaComponent(0.55)
        tf.textColor = textColor
        tf.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .foregroundColor: placeholderColor,
                .font: NSFont.systemFont(ofSize: 13.5, weight: .regular),
            ]
        )
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: LaunchpadSearchTextField
        var lastFocusToken: Int = 0
        var lastUsesDarkText: Bool

        init(_ parent: LaunchpadSearchTextField) {
            self.parent = parent
            self.lastFocusToken = parent.focusToken
            self.lastUsesDarkText = parent.usesDarkText
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let tf = obj.object as? NSTextField else { return }
            if parent.text != tf.stringValue {
                parent.text = tf.stringValue
            }
        }
    }
}
