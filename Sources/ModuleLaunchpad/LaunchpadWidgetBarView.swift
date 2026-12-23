import AppKit
import Foundation
import MacSaberCore
import MacSaberShared
import SwiftUI

// MARK: - Widget Helpers

public enum LaunchpadWidgetHelpers {
    @MainActor
    public static func appDisplayName(for path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let info = LaunchpadStore.shared.installedApps[trimmed] {
            return info.displayName
        }
        if FileManager.default.fileExists(atPath: trimmed) {
            let localized = FileManager.default.displayName(atPath: trimmed)
            if localized.lowercased().hasSuffix(".app") {
                return String(localized.dropLast(4))
            }
            if !localized.isEmpty {
                return localized
            }
        }
        return URL(fileURLWithPath: trimmed).deletingPathExtension().lastPathComponent
    }

    @MainActor
    public static func clickActionLabel(for kind: LaunchpadWidgetKind, config: LaunchpadConfig) -> String {
        let click = config.widgetClickConfig(for: kind)
        switch click.mode {
        case .defaultAction:
            return kind.defaultClickDescription
        case .openApp:
            let name = appDisplayName(for: click.appPath)
            return name.isEmpty ? kind.defaultClickDescription : "打开「\(name)」"
        case .none:
            return "无动作"
        }
    }

    public static func recommendedAppPaths(for kind: LaunchpadWidgetKind) -> [String] {
        let candidates: [String]
        switch kind {
        case .clock:
            candidates = [
                "/System/Applications/Calendar.app",
                "/System/Applications/Clock.app",
                "/System/Applications/Reminders.app",
                "/System/Applications/Notes.app",
            ]
        case .analogClock:
            candidates = [
                "/System/Applications/Clock.app",
                "/System/Applications/Calendar.app",
                "/System/Applications/Reminders.app",
                "/System/Applications/Notes.app",
            ]
        case .digitalClock:
            candidates = [
                "/System/Applications/Clock.app",
                "/System/Applications/Calendar.app",
                "/System/Applications/Reminders.app",
                "/System/Applications/Notes.app",
            ]
        case .weather:
            candidates = [
                "/System/Applications/Weather.app",
                "/System/Applications/Maps.app",
            ]
        case .disk:
            candidates = [
                "/System/Applications/Utilities/Disk Utility.app",
                "/System/Library/CoreServices/Finder.app",
                "/System/Applications/System Settings.app",
            ]
        case .ssdHealth:
            candidates = [
                "/System/Applications/Utilities/Disk Utility.app",
                "/System/Applications/Utilities/System Information.app",
                "/System/Applications/Utilities/Activity Monitor.app",
            ]
        case .battery:
            candidates = [
                "/System/Applications/System Settings.app",
                "/System/Applications/Utilities/Activity Monitor.app",
                "/Applications/AlDente.app",
                "/Applications/coconutBattery.app",
            ]
        case .system:
            candidates = [
                "/System/Applications/Utilities/Activity Monitor.app",
                "/System/Applications/Utilities/Terminal.app",
                "/System/Applications/Utilities/Console.app",
                "/System/Applications/Utilities/System Information.app",
            ]
        case .network:
            candidates = [
                "/System/Applications/System Settings.app",
                "/Applications/Safari.app",
                "/System/Cryptexes/App/System/Applications/Safari.app",
                "/System/Applications/Utilities/Terminal.app",
                "/System/Applications/Utilities/Activity Monitor.app",
            ]
        case .agyQuota:
            candidates = [
                "/Applications/Antigravity.app",
                "/System/Applications/Utilities/Terminal.app",
                "/Applications/iTerm.app",
                "/Applications/Warp.app",
            ]
        case .codexQuota:
            candidates = [
                "/Applications/Codex.app",
                "/Applications/ChatGPT.app",
                "/System/Applications/Utilities/Terminal.app",
                "/Applications/iTerm.app",
                "/Applications/Warp.app",
            ]
        case .claudeQuota:
            candidates = [
                "/Applications/Claude.app",
                "/System/Applications/Utilities/Terminal.app",
                "/Applications/iTerm.app",
                "/Applications/Warp.app",
            ]
        }

        var seen = Set<String>()
        var existing: [String] = []
        for path in candidates {
            guard FileManager.default.fileExists(atPath: path) else { continue }
            let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            if seen.insert(resolved).inserted {
                existing.append(path)
            }
        }
        return existing
    }
}

// MARK: - Isolated 120Hz Widget Drag State (Never Rebuilds App Grid)

@MainActor
public final class LaunchpadWidgetDragState: ObservableObject {
    @Published public var draggingKind: LaunchpadWidgetKind? = nil
    @Published public var pressedKind: LaunchpadWidgetKind? = nil
    @Published public var currentCenter: CGPoint = .zero
    @Published public var snapGuideX: CGFloat? = nil
    @Published public var snapGuideY: CGFloat? = nil

    public var activeGestureKind: LaunchpadWidgetKind? = nil
    public var dragStartCenter: CGPoint = .zero
    public var hasExceededThreshold: Bool = false

    private var didPushDragCursor = false

    public init() {}

    public func setDragCursor(_ active: Bool) {
        if active && !didPushDragCursor {
            NSCursor.closedHand.push()
            didPushDragCursor = true
        } else if !active && didPushDragCursor {
            NSCursor.pop()
            didPushDragCursor = false
        }
    }

    public func clear() {
        setDragCursor(false)
        draggingKind = nil
        pressedKind = nil
        snapGuideX = nil
        snapGuideY = nil
        activeGestureKind = nil
        hasExceededThreshold = false
    }
}

// MARK: - Deterministic Widget Layout & Magnetic Snap Engine

public enum LaunchpadWidgetLayoutEngine {
    public static let cardHeight: CGFloat = 68
    public static let squareSize: CGFloat = 148
    public static let edgePadding: CGFloat = 14
    public static let rowSpacing: CGFloat = 12
    public static let snapThreshold: CGFloat = 7

    public static func estimatedSize(for kind: LaunchpadWidgetKind, style: LaunchpadWidgetStyle = .compact) -> CGSize {
        if style == .square {
            return CGSize(width: squareSize, height: squareSize)
        }
        let width: CGFloat
        switch kind {
        case .clock: width = 178
        case .analogClock: width = 86
        case .digitalClock: width = 128
        case .weather: width = 198
        case .disk: width = 180
        case .ssdHealth: width = 194
        case .battery: width = 168
        case .system: width = 178
        case .network: width = 148
        case .agyQuota: width = 308
        case .codexQuota: width = 308
        case .claudeQuota: width = 308
        }
        return CGSize(width: width, height: cardHeight)
    }

    public static func clampedCenter(
        _ raw: CGPoint,
        size: CGSize,
        canvasSize: CGSize,
        safeInsets: EdgeInsets
    ) -> CGPoint {
        let halfW = size.width / 2
        let halfH = size.height / 2
        let minX = safeInsets.leading + edgePadding + halfW
        let maxX = max(minX, canvasSize.width - safeInsets.trailing - edgePadding - halfW)
        let minY = safeInsets.top + edgePadding + halfH
        let maxY = max(minY, canvasSize.height - safeInsets.bottom - edgePadding - halfH)
        return CGPoint(
            x: min(max(raw.x, minX), maxX),
            y: min(max(raw.y, minY), maxY)
        )
    }

    public static func defaultBarY(
        canvasSize: CGSize,
        safeInsets: EdgeInsets,
        metrics: LaunchpadGridMetrics
    ) -> CGFloat {
        switch metrics.widgetPosition {
        case .top:
            return metrics.topBarTop + metrics.searchBarHeight + metrics.searchToGridSpacing + metrics.widgetBarHeight / 2
        case .bottom:
            return canvasSize.height - metrics.bottomPadding - metrics.dotsHeight - metrics.gridToDotsSpacing - metrics.widgetBarHeight / 2
        case .floating:
            return max(safeInsets.top + edgePadding + cardHeight / 2, metrics.topBarTop + 16)
        }
    }

    public static func defaultCenters(
        for kinds: [LaunchpadWidgetKind],
        config: LaunchpadConfig,
        sizes: [LaunchpadWidgetKind: CGSize],
        canvasSize: CGSize,
        safeInsets: EdgeInsets,
        metrics: LaunchpadGridMetrics
    ) -> [LaunchpadWidgetKind: CGPoint] {
        guard !kinds.isEmpty, canvasSize.width > 10, canvasSize.height > 10 else { return [:] }

        if metrics.widgetPosition == .floating {
            return floatingDefaultCenters(
                for: kinds,
                config: config,
                sizes: sizes,
                canvasSize: canvasSize,
                safeInsets: safeInsets,
                metrics: metrics
            )
        }

        let barY = defaultBarY(canvasSize: canvasSize, safeInsets: safeInsets, metrics: metrics)
        let maxRowWidth = max(280, canvasSize.width - safeInsets.leading - safeInsets.trailing - edgePadding * 2)

        func resolvedSize(_ kind: LaunchpadWidgetKind) -> CGSize {
            sizes[kind] ?? estimatedSize(for: kind, style: config.widgetStyle(for: kind))
        }

        // Greedily pack widgets into centered rows (almost always 1 row on standard displays)
        var rows: [[LaunchpadWidgetKind]] = []
        var currentRow: [LaunchpadWidgetKind] = []
        var currentWidth: CGFloat = 0

        for kind in kinds {
            let w = resolvedSize(kind).width
            let nextWidth = currentRow.isEmpty ? w : (currentWidth + rowSpacing + w)
            if !currentRow.isEmpty && nextWidth > maxRowWidth {
                rows.append(currentRow)
                currentRow = [kind]
                currentWidth = w
            } else {
                currentRow.append(kind)
                currentWidth = nextWidth
            }
        }
        if !currentRow.isEmpty {
            rows.append(currentRow)
        }

        var result: [LaunchpadWidgetKind: CGPoint] = [:]
        var cursorY = barY
        let direction: CGFloat = (metrics.widgetPosition == .bottom) ? -1 : 1

        for (rowIdx, row) in rows.enumerated() {
            let rowSizes = row.map { resolvedSize($0) }
            let rowHeight = rowSizes.map(\.height).max() ?? cardHeight
            if rowIdx > 0 {
                let prevHeight = rows[rowIdx - 1].map { resolvedSize($0).height }.max() ?? cardHeight
                cursorY += direction * (prevHeight / 2 + rowHeight / 2 + 10)
            }
            let totalW = rowSizes.map(\.width).reduce(0, +) + rowSpacing * CGFloat(max(0, row.count - 1))
            var cursorX = (canvasSize.width - totalW) / 2

            for (idx, kind) in row.enumerated() {
                let sz = rowSizes[idx]
                let raw = CGPoint(x: cursorX + sz.width / 2, y: cursorY)
                result[kind] = clampedCenter(raw, size: sz, canvasSize: canvasSize, safeInsets: safeInsets)
                cursorX += sz.width + rowSpacing
            }
        }
        return result
    }

    private static func floatingDefaultCenters(
        for kinds: [LaunchpadWidgetKind],
        config: LaunchpadConfig,
        sizes: [LaunchpadWidgetKind: CGSize],
        canvasSize: CGSize,
        safeInsets: EdgeInsets,
        metrics: LaunchpadGridMetrics
    ) -> [LaunchpadWidgetKind: CGPoint] {
        func resolvedSize(_ kind: LaunchpadWidgetKind) -> CGSize {
            sizes[kind] ?? estimatedSize(for: kind, style: config.widgetStyle(for: kind))
        }

        // Place widgets cleanly around the edges flanking the top search bar and bottom page dots
        let leftEdge = safeInsets.leading + 20
        let rightEdge = canvasSize.width - safeInsets.trailing - 20
        let midX = canvasSize.width / 2

        let topY = max(safeInsets.top + edgePadding + cardHeight / 2, metrics.topBarTop + 16)
        let bottomY = canvasSize.height - safeInsets.bottom - edgePadding - cardHeight / 2

        let topLeftLimit = midX - 154
        let topRightStart = midX + 154
        let bottomLeftLimit = midX - 90
        let bottomRightStart = midX + 90

        // Target balanced slots: up to 2 top-left, 2 top-right, remaining bottom-left / bottom-right
        var topLeft: [LaunchpadWidgetKind] = []
        var topRight: [LaunchpadWidgetKind] = []
        var bottomLeft: [LaunchpadWidgetKind] = []
        var bottomRight: [LaunchpadWidgetKind] = []
        var overflow: [LaunchpadWidgetKind] = []

        var topLeftW: CGFloat = 0
        var topRightW: CGFloat = 0
        var bottomLeftW: CGFloat = 0
        var bottomRightW: CGFloat = 0

        let maxTopLeftW = max(0, topLeftLimit - leftEdge)
        let maxTopRightW = max(0, rightEdge - topRightStart)
        let maxBottomLeftW = max(0, bottomLeftLimit - leftEdge)
        let maxBottomRightW = max(0, rightEdge - bottomRightStart)

        let topSideTarget = kinds.count <= 2 ? 1 : 2

        for kind in kinds {
            let w = resolvedSize(kind).width
            let nextTL = topLeft.isEmpty ? w : (topLeftW + rowSpacing + w)
            let nextTR = topRight.isEmpty ? w : (topRightW + rowSpacing + w)
            let nextBL = bottomLeft.isEmpty ? w : (bottomLeftW + rowSpacing + w)
            let nextBR = bottomRight.isEmpty ? w : (bottomRightW + rowSpacing + w)

            if topLeft.count < topSideTarget && nextTL <= maxTopLeftW {
                topLeft.append(kind)
                topLeftW = nextTL
            } else if topRight.count < topSideTarget && nextTR <= maxTopRightW {
                topRight.append(kind)
                topRightW = nextTR
            } else if nextBL <= maxBottomLeftW && bottomLeft.count <= bottomRight.count {
                bottomLeft.append(kind)
                bottomLeftW = nextBL
            } else if nextBR <= maxBottomRightW {
                bottomRight.append(kind)
                bottomRightW = nextBR
            } else if nextBL <= maxBottomLeftW {
                bottomLeft.append(kind)
                bottomLeftW = nextBL
            } else {
                overflow.append(kind)
            }
        }

        var result: [LaunchpadWidgetKind: CGPoint] = [:]

        // Lay out top-left left-to-right
        var x = leftEdge
        for kind in topLeft {
            let sz = resolvedSize(kind)
            result[kind] = clampedCenter(CGPoint(x: x + sz.width / 2, y: topY), size: sz, canvasSize: canvasSize, safeInsets: safeInsets)
            x += sz.width + rowSpacing
        }

        // Lay out top-right ending neatly at rightEdge (preserving visual left-to-right order)
        x = rightEdge - topRightW
        for kind in topRight {
            let sz = resolvedSize(kind)
            result[kind] = clampedCenter(CGPoint(x: x + sz.width / 2, y: topY), size: sz, canvasSize: canvasSize, safeInsets: safeInsets)
            x += sz.width + rowSpacing
        }

        // Lay out bottom-left left-to-right
        x = leftEdge
        for kind in bottomLeft {
            let sz = resolvedSize(kind)
            result[kind] = clampedCenter(CGPoint(x: x + sz.width / 2, y: bottomY), size: sz, canvasSize: canvasSize, safeInsets: safeInsets)
            x += sz.width + rowSpacing
        }

        // Lay out bottom-right ending neatly at rightEdge
        x = rightEdge - bottomRightW
        for kind in bottomRight {
            let sz = resolvedSize(kind)
            result[kind] = clampedCenter(CGPoint(x: x + sz.width / 2, y: bottomY), size: sz, canvasSize: canvasSize, safeInsets: safeInsets)
            x += sz.width + rowSpacing
        }

        // Fallback for overflow on very narrow displays
        if !overflow.isEmpty {
            let totalW = overflow.reduce(CGFloat(0)) { $0 + resolvedSize($1).width }
                + rowSpacing * CGFloat(max(0, overflow.count - 1))
            var ox = (canvasSize.width - totalW) / 2
            let oy = topY + cardHeight + 12
            for kind in overflow {
                let sz = resolvedSize(kind)
                result[kind] = clampedCenter(CGPoint(x: ox + sz.width / 2, y: oy), size: sz, canvasSize: canvasSize, safeInsets: safeInsets)
                ox += sz.width + rowSpacing
            }
        }

        return result
    }

    public static func resolvedCenter(
        for kind: LaunchpadWidgetKind,
        config: LaunchpadConfig,
        defaultCenters: [LaunchpadWidgetKind: CGPoint],
        sizes: [LaunchpadWidgetKind: CGSize],
        canvasSize: CGSize,
        safeInsets: EdgeInsets
    ) -> CGPoint {
        let size = sizes[kind] ?? estimatedSize(for: kind, style: config.widgetStyle(for: kind))
        if let custom = config.customWidgetPosition(for: kind), canvasSize.width > 10, canvasSize.height > 10 {
            let raw = CGPoint(x: CGFloat(custom.x) * canvasSize.width, y: CGFloat(custom.y) * canvasSize.height)
            return clampedCenter(raw, size: size, canvasSize: canvasSize, safeInsets: safeInsets)
        }
        let fallback = defaultCenters[kind] ?? CGPoint(x: canvasSize.width / 2, y: safeInsets.top + 88)
        return clampedCenter(fallback, size: size, canvasSize: canvasSize, safeInsets: safeInsets)
    }

    public static func snapCenter(
        _ raw: CGPoint,
        mySize: CGSize,
        otherWidgets: [(center: CGPoint, size: CGSize)],
        canvasSize: CGSize,
        safeInsets: EdgeInsets,
        metrics: LaunchpadGridMetrics,
        disableSnapping: Bool
    ) -> (center: CGPoint, guideX: CGFloat?, guideY: CGFloat?) {
        let clamped = clampedCenter(raw, size: mySize, canvasSize: canvasSize, safeInsets: safeInsets)
        guard !disableSnapping else {
            return (clamped, nil, nil)
        }

        var bestX = clamped.x
        var bestDX = snapThreshold + 0.1
        var guideX: CGFloat? = nil

        var bestY = clamped.y
        var bestDY = snapThreshold + 0.1
        var guideY: CGFloat? = nil

        func considerX(candidateCenterX: CGFloat, guideLineX: CGFloat) {
            let d = abs(clamped.x - candidateCenterX)
            if d < bestDX {
                bestDX = d
                bestX = candidateCenterX
                guideX = guideLineX
            }
        }

        func considerY(candidateCenterY: CGFloat, guideLineY: CGFloat) {
            let d = abs(clamped.y - candidateCenterY)
            if d < bestDY {
                bestDY = d
                bestY = candidateCenterY
                guideY = guideLineY
            }
        }

        // Screen center guides
        considerX(candidateCenterX: canvasSize.width / 2, guideLineX: canvasSize.width / 2)
        considerY(candidateCenterY: canvasSize.height / 2, guideLineY: canvasSize.height / 2)

        // Default bar row guide
        let barY = defaultBarY(canvasSize: canvasSize, safeInsets: safeInsets, metrics: metrics)
        considerY(candidateCenterY: barY, guideLineY: barY)

        // Other visible widgets' centers & edges
        let myHalfW = mySize.width / 2
        let myHalfH = mySize.height / 2
        for other in otherWidgets {
            let otherHalfW = other.size.width / 2
            let otherHalfH = other.size.height / 2
            considerX(candidateCenterX: other.center.x, guideLineX: other.center.x)
            let otherLeft = other.center.x - otherHalfW
            considerX(candidateCenterX: otherLeft + myHalfW, guideLineX: otherLeft)
            let otherRight = other.center.x + otherHalfW
            considerX(candidateCenterX: otherRight - myHalfW, guideLineX: otherRight)

            considerY(candidateCenterY: other.center.y, guideLineY: other.center.y)
            let otherTop = other.center.y - otherHalfH
            considerY(candidateCenterY: otherTop + myHalfH, guideLineY: otherTop)
            let otherBottom = other.center.y + otherHalfH
            considerY(candidateCenterY: otherBottom - myHalfH, guideLineY: otherBottom)
        }

        let snapped = clampedCenter(
            CGPoint(x: bestX, y: bestY),
            size: mySize,
            canvasSize: canvasSize,
            safeInsets: safeInsets
        )
        let finalGuideX = abs(snapped.x - bestX) < 1.0 ? guideX : nil
        let finalGuideY = abs(snapped.y - bestY) < 1.0 ? guideY : nil
        return (snapped, finalGuideX, finalGuideY)
    }
}

// MARK: - Dynamic Card Size Measurement Preference

private struct WidgetSizePreferenceKey: PreferenceKey {
    static var defaultValue: [LaunchpadWidgetKind: CGSize] = [:]

    static func reduce(value: inout [LaunchpadWidgetKind: CGSize], nextValue: () -> [LaunchpadWidgetKind: CGSize]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

// MARK: - Isolated Drag Snap Guides & Positioned Slot (Prevents Full Widget Layer Rebuilds at 120Hz)

private struct LaunchpadWidgetSnapGuidesOverlay: View {
    @ObservedObject var dragState: LaunchpadWidgetDragState
    let canvasSize: CGSize
    let guideLineColor: Color

    var body: some View {
        ZStack {
            if dragState.draggingKind != nil {
                if let gx = dragState.snapGuideX {
                    Rectangle()
                        .fill(guideLineColor)
                        .frame(width: 1, height: canvasSize.height)
                        .position(x: gx, y: canvasSize.height / 2)
                }
                if let gy = dragState.snapGuideY {
                    Rectangle()
                        .fill(guideLineColor)
                        .frame(width: canvasSize.width, height: 1)
                        .position(x: canvasSize.width / 2, y: gy)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

private struct LaunchpadWidgetCardObserver<Content: View>: View {
    @ObservedObject private var widgetStore = LaunchpadWidgetStore.shared
    let kind: LaunchpadWidgetKind
    let isDragging: Bool
    let isPressed: Bool
    let builder: (LaunchpadWidgetStore) -> Content

    var body: some View {
        builder(widgetStore)
    }
}

private struct LaunchpadWidgetPositionedSlot<Content: View>: View {
    @ObservedObject var dragState: LaunchpadWidgetDragState
    let kind: LaunchpadWidgetKind
    let restCenter: CGPoint
    let zRankValue: Int
    let widgetPositions: [String: LaunchpadWidgetPoint]
    let widgetPosition: LaunchpadWidgetPosition
    let onDragChanged: (DragGesture.Value) -> Void
    let onDragEnded: (DragGesture.Value) -> Void
    let content: (_ isDragging: Bool, _ isPressed: Bool) -> Content

    var body: some View {
        let isDraggingThis = (dragState.draggingKind == kind)
        let isPressedThis = (dragState.pressedKind == kind && !isDraggingThis)
        let displayCenter = isDraggingThis ? dragState.currentCenter : restCenter

        content(isDraggingThis, isPressedThis)
            .background(
                GeometryReader { g in
                    Color.clear.preference(key: WidgetSizePreferenceKey.self, value: [kind: g.size])
                }
            )
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("launchpadCanvas"))
                    .onChanged(onDragChanged)
                    .onEnded(onDragEnded)
            )
            .position(displayCenter)
            .animation(
                dragState.draggingKind == nil
                    ? .interactiveSpring(response: 0.28, dampingFraction: 0.86)
                    : nil,
                value: widgetPositions
            )
            .animation(
                dragState.draggingKind == nil
                    ? .interactiveSpring(response: 0.28, dampingFraction: 0.86)
                    : nil,
                value: widgetPosition
            )
            .zIndex(isDraggingThis ? 100 : Double(zRankValue))
    }
}

// MARK: - Full-Canvas Free-Draggable Widget Layer

public struct LaunchpadWidgetLayerView: View {
    @StateObject private var configSlice = ConfigSlice(\.launchpad)
    let dragState: LaunchpadWidgetDragState

    let usesDarkText: Bool
    let canvasSize: CGSize
    let safeInsets: EdgeInsets
    let metrics: LaunchpadGridMetrics
    let onLaunchSystemTarget: (LaunchpadWidgetAction) -> Void
    let onFramesUpdated: ([LaunchpadWidgetKind: CGRect], [LaunchpadWidgetKind]) -> Void

    @State private var measuredSizes: [LaunchpadWidgetKind: CGSize] = [:]
    @State private var zOrder: [LaunchpadWidgetKind] = []
    @State private var copiedIPNotice = false

    private var cfg: LaunchpadConfig { configSlice.value }

    private var primaryText: Color {
        usesDarkText ? Color.black.opacity(0.88) : Color.white.opacity(0.95)
    }

    private var secondaryText: Color {
        usesDarkText ? Color.black.opacity(0.56) : Color.white.opacity(0.66)
    }

    private var cardBaseFill: Color {
        usesDarkText ? Color.white.opacity(0.45) : Color.black.opacity(0.24)
    }

    private var cardTintFill: Color {
        usesDarkText ? Color.black.opacity(0.03) : Color.white.opacity(0.11)
    }

    private var guideLineColor: Color {
        usesDarkText ? Color.accentColor.opacity(0.75) : Color.white.opacity(0.55)
    }

    public init(
        dragState: LaunchpadWidgetDragState,
        usesDarkText: Bool,
        canvasSize: CGSize,
        safeInsets: EdgeInsets,
        metrics: LaunchpadGridMetrics,
        onLaunchSystemTarget: @escaping (LaunchpadWidgetAction) -> Void,
        onFramesUpdated: @escaping ([LaunchpadWidgetKind: CGRect], [LaunchpadWidgetKind]) -> Void
    ) {
        self.dragState = dragState
        self.usesDarkText = usesDarkText
        self.canvasSize = canvasSize
        self.safeInsets = safeInsets
        self.metrics = metrics
        self.onLaunchSystemTarget = onLaunchSystemTarget
        self.onFramesUpdated = onFramesUpdated
    }

    public var body: some View {
        let kinds = cfg.enabledWidgets
        let defaults = LaunchpadWidgetLayoutEngine.defaultCenters(
            for: kinds,
            config: cfg,
            sizes: measuredSizes,
            canvasSize: canvasSize,
            safeInsets: safeInsets,
            metrics: metrics
        )
        let restCenters: [LaunchpadWidgetKind: CGPoint] = Dictionary(
            uniqueKeysWithValues: kinds.map { kind in
                (
                    kind,
                    LaunchpadWidgetLayoutEngine.resolvedCenter(
                        for: kind,
                        config: cfg,
                        defaultCenters: defaults,
                        sizes: measuredSizes,
                        canvasSize: canvasSize,
                        safeInsets: safeInsets
                    )
                )
            }
        )

        ZStack(alignment: .topLeading) {
            // Subtle magnetic snap guide hairlines (isolated so 120Hz drag never rebuilds layout engine)
            LaunchpadWidgetSnapGuidesOverlay(
                dragState: dragState,
                canvasSize: canvasSize,
                guideLineColor: guideLineColor
            )

            ForEach(kinds, id: \.self) { kind in
                let restCenter = restCenters[kind] ?? CGPoint(x: canvasSize.width / 2, y: 120)

                LaunchpadWidgetPositionedSlot(
                    dragState: dragState,
                    kind: kind,
                    restCenter: restCenter,
                    zRankValue: zRank(for: kind, in: kinds),
                    widgetPositions: cfg.widgetPositions,
                    widgetPosition: cfg.widgetPosition,
                    onDragChanged: { value in
                        handleDragChanged(
                            kind: kind,
                            restCenter: restCenter,
                            allKinds: kinds,
                            allRestCenters: restCenters,
                            value: value
                        )
                    },
                    onDragEnded: { value in
                        handleDragEnded(
                            kind: kind,
                            restCenter: restCenter,
                            allKinds: kinds,
                            allRestCenters: restCenters,
                            value: value
                        )
                    },
                    content: { isDraggingThis, isPressedThis in
                        LaunchpadWidgetCardObserver(
                            kind: kind,
                            isDragging: isDraggingThis,
                            isPressed: isPressedThis,
                            builder: { widgetStore in
                                widgetCard(for: kind, widgetStore: widgetStore, isDragging: isDraggingThis, isPressed: isPressedThis)
                            }
                        )
                    }
                )
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
        .onPreferenceChange(WidgetSizePreferenceKey.self) { newSizes in
            var changed = false
            var updated = measuredSizes
            for (kind, sz) in newSizes {
                guard sz.width > 10 && sz.height > 10 else { continue }
                if let old = updated[kind] {
                    if abs(old.width - sz.width) > 0.5 || abs(old.height - sz.height) > 0.5 {
                        updated[kind] = sz
                        changed = true
                    }
                } else {
                    updated[kind] = sz
                    changed = true
                }
            }
            if changed {
                measuredSizes = updated
            }
            reportFrames(kinds: kinds, sizes: changed ? updated : measuredSizes)
        }
        .onAppear {
            syncZOrder(with: kinds)
            reportFrames(kinds: kinds, sizes: measuredSizes)
        }
        .onChange(of: cfg.enabledWidgets) { newKinds in
            syncZOrder(with: newKinds)
            reportFrames(kinds: newKinds, sizes: measuredSizes)
        }
        .onChange(of: cfg.widgetPositions) { _ in
            reportFrames(kinds: kinds, sizes: measuredSizes)
        }
        .onChange(of: cfg.widgetPosition) { _ in
            reportFrames(kinds: kinds, sizes: measuredSizes)
        }
        .onChange(of: cfg.widgetStyles) { _ in
            reportFrames(kinds: kinds, sizes: measuredSizes)
        }
        .onChange(of: canvasSize) { _ in
            reportFrames(kinds: kinds, sizes: measuredSizes)
        }
        .onChange(of: metrics) { _ in
            reportFrames(kinds: kinds, sizes: measuredSizes)
        }
        .onChange(of: safeInsets) { _ in
            reportFrames(kinds: kinds, sizes: measuredSizes)
        }
        .onChange(of: zOrder) { _ in
            reportFrames(kinds: kinds, sizes: measuredSizes)
        }
        .onDisappear {
            dragState.clear()
            onFramesUpdated([:], [])
        }
    }

    // MARK: - Drag & Click Handling

    private func handleDragChanged(
        kind: LaunchpadWidgetKind,
        restCenter: CGPoint,
        allKinds: [LaunchpadWidgetKind],
        allRestCenters: [LaunchpadWidgetKind: CGPoint],
        value: DragGesture.Value
    ) {
        if dragState.activeGestureKind != kind {
            dragState.activeGestureKind = kind
            dragState.dragStartCenter = restCenter
            dragState.hasExceededThreshold = false
            dragState.pressedKind = kind
        }

        let distance = hypot(value.translation.width, value.translation.height)
        if !dragState.hasExceededThreshold && distance >= 4.0 {
            dragState.hasExceededThreshold = true
            dragState.pressedKind = nil
            dragState.draggingKind = kind
            dragState.setDragCursor(true)
        }

        guard dragState.hasExceededThreshold else { return }

        let rawCenter = CGPoint(
            x: dragState.dragStartCenter.x + value.translation.width,
            y: dragState.dragStartCenter.y + value.translation.height
        )
        let mySize = measuredSizes[kind] ?? LaunchpadWidgetLayoutEngine.estimatedSize(for: kind, style: cfg.widgetStyle(for: kind))
        let others: [(center: CGPoint, size: CGSize)] = allKinds.compactMap { otherKind in
            guard otherKind != kind, let c = allRestCenters[otherKind] else { return nil }
            let sz = measuredSizes[otherKind] ?? LaunchpadWidgetLayoutEngine.estimatedSize(for: otherKind, style: cfg.widgetStyle(for: otherKind))
            return (c, sz)
        }
        let optionHeld = NSEvent.modifierFlags.contains(.option)
        let snapped = LaunchpadWidgetLayoutEngine.snapCenter(
            rawCenter,
            mySize: mySize,
            otherWidgets: others,
            canvasSize: canvasSize,
            safeInsets: safeInsets,
            metrics: metrics,
            disableSnapping: optionHeld
        )

        dragState.currentCenter = snapped.center
        dragState.snapGuideX = snapped.guideX
        dragState.snapGuideY = snapped.guideY
    }

    private func handleDragEnded(
        kind: LaunchpadWidgetKind,
        restCenter: CGPoint,
        allKinds: [LaunchpadWidgetKind],
        allRestCenters: [LaunchpadWidgetKind: CGPoint],
        value: DragGesture.Value
    ) {
        let wasDrag = dragState.hasExceededThreshold
        let startCenter = dragState.activeGestureKind == kind ? dragState.dragStartCenter : restCenter

        if wasDrag {
            let rawCenter = CGPoint(
                x: startCenter.x + value.translation.width,
                y: startCenter.y + value.translation.height
            )
            let mySize = measuredSizes[kind] ?? LaunchpadWidgetLayoutEngine.estimatedSize(for: kind)
            let others: [(center: CGPoint, size: CGSize)] = allKinds.compactMap { otherKind in
                guard otherKind != kind, let c = allRestCenters[otherKind] else { return nil }
                let sz = measuredSizes[otherKind] ?? LaunchpadWidgetLayoutEngine.estimatedSize(for: otherKind)
                return (c, sz)
            }
            let optionHeld = NSEvent.modifierFlags.contains(.option)
            let snapped = LaunchpadWidgetLayoutEngine.snapCenter(
                rawCenter,
                mySize: mySize,
                otherWidgets: others,
                canvasSize: canvasSize,
                safeInsets: safeInsets,
                metrics: metrics,
                disableSnapping: optionHeld
            )

            if canvasSize.width > 10 && canvasSize.height > 10 {
                let normalized = LaunchpadWidgetPoint(
                    x: Double(snapped.center.x / canvasSize.width),
                    y: Double(snapped.center.y / canvasSize.height)
                )
                ConfigStore.shared.config.launchpad.setCustomWidgetPosition(normalized, for: kind)
            }

            bringToFront(kind, enabledKinds: allKinds)
            dragState.clear()
        } else {
            dragState.clear()
            handleWidgetClick(for: kind)
        }
    }

    private func handleWidgetClick(for kind: LaunchpadWidgetKind) {
        let clickCfg = cfg.widgetClickConfig(for: kind)
        switch clickCfg.mode {
        case .none:
            return
        case .openApp:
            let path = clickCfg.appPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !path.isEmpty {
                onLaunchSystemTarget(.openApp(path))
                return
            }
            performDefaultClickAction(for: kind)
        case .defaultAction:
            performDefaultClickAction(for: kind)
        }
    }

    private func performDefaultClickAction(for kind: LaunchpadWidgetKind) {
        switch kind {
        case .clock:
            onLaunchSystemTarget(.openApp("/System/Applications/Calendar.app"))
        case .analogClock:
            onLaunchSystemTarget(.openApp("/System/Applications/Clock.app"))
        case .digitalClock:
            onLaunchSystemTarget(.openApp("/System/Applications/Clock.app"))
        case .weather:
            LaunchpadWidgetStore.shared.refreshWeather(force: true)
        case .disk:
            onLaunchSystemTarget(.openURL("x-apple.systempreferences:com.apple.settings.Storage"))
        case .ssdHealth:
            onLaunchSystemTarget(.openApp("/System/Applications/Utilities/Disk Utility.app"))
        case .battery:
            onLaunchSystemTarget(.openBatterySettings)
        case .system:
            onLaunchSystemTarget(.openApp("/System/Applications/Utilities/Activity Monitor.app"))
        case .network:
            let ip = LaunchpadWidgetStore.shared.network.localIP
            guard ip != "--" else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(ip, forType: .string)
            copiedIPNotice = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                copiedIPNotice = false
            }
        case .agyQuota:
            LaunchpadWidgetStore.shared.refreshAgyQuota(force: true)
        case .codexQuota:
            LaunchpadWidgetStore.shared.refreshCodexQuota(force: true)
        case .claudeQuota:
            LaunchpadWidgetStore.shared.refreshClaudeQuota(force: true)
        }
    }

    // MARK: - Z-Order & Frame Reporting (For Right-Click Hit Testing)

    private func syncZOrder(with kinds: [LaunchpadWidgetKind]) {
        var next = zOrder.filter { kinds.contains($0) }
        for k in kinds where !next.contains(k) {
            next.append(k)
        }
        if next != zOrder {
            zOrder = next
        }
    }

    private func bringToFront(_ kind: LaunchpadWidgetKind, enabledKinds: [LaunchpadWidgetKind]) {
        var next = zOrder.filter { enabledKinds.contains($0) && $0 != kind }
        for k in enabledKinds where !next.contains(k) && k != kind {
            next.append(k)
        }
        next.append(kind)
        zOrder = next
    }

    private func zRank(for kind: LaunchpadWidgetKind, in enabledKinds: [LaunchpadWidgetKind]) -> Int {
        if let idx = zOrder.firstIndex(of: kind) {
            return idx + 1
        }
        return (enabledKinds.firstIndex(of: kind) ?? 0) + 1
    }

    private func reportFrames(kinds: [LaunchpadWidgetKind], sizes: [LaunchpadWidgetKind: CGSize]) {
        let defaults = LaunchpadWidgetLayoutEngine.defaultCenters(
            for: kinds,
            config: cfg,
            sizes: sizes,
            canvasSize: canvasSize,
            safeInsets: safeInsets,
            metrics: metrics
        )
        var frames: [LaunchpadWidgetKind: CGRect] = [:]
        for kind in kinds {
            let sz = sizes[kind] ?? LaunchpadWidgetLayoutEngine.estimatedSize(for: kind, style: cfg.widgetStyle(for: kind))
            let center = LaunchpadWidgetLayoutEngine.resolvedCenter(
                for: kind,
                config: cfg,
                defaultCenters: defaults,
                sizes: sizes,
                canvasSize: canvasSize,
                safeInsets: safeInsets
            )
            frames[kind] = CGRect(
                x: center.x - sz.width / 2,
                y: center.y - sz.height / 2,
                width: sz.width,
                height: sz.height
            )
        }
        let ordered = kinds.sorted { zRank(for: $0, in: kinds) < zRank(for: $1, in: kinds) }
        onFramesUpdated(frames, ordered)
    }

    // MARK: - Dynamic Tooltips

    private func clickHintSuffix(for kind: LaunchpadWidgetKind) -> String {
        let actionText = LaunchpadWidgetHelpers.clickActionLabel(for: kind, config: cfg)
        let clickCfg = cfg.widgetClickConfig(for: kind)
        if clickCfg.mode == .none {
            return "按住可随意拖动 · 右键设置点击打开的 App"
        }
        return "点击\(actionText) · 按住可随意拖动 · 右键自定义"
    }

    // MARK: - Widget Card Router

    @ViewBuilder
    private func widgetCard(
        for kind: LaunchpadWidgetKind,
        widgetStore: LaunchpadWidgetStore,
        isDragging: Bool,
        isPressed: Bool
    ) -> some View {
        switch kind {
        case .clock:
            clockCard(widgetStore: widgetStore, style: cfg.widgetStyle(for: .clock), isDragging: isDragging, isPressed: isPressed)
        case .analogClock:
            analogClockCard(style: cfg.widgetStyle(for: .analogClock), isDragging: isDragging, isPressed: isPressed)
        case .digitalClock:
            digitalClockCard(style: cfg.widgetStyle(for: .digitalClock), isDragging: isDragging, isPressed: isPressed)
        case .weather:
            weatherCard(widgetStore: widgetStore, style: cfg.widgetStyle(for: .weather), isDragging: isDragging, isPressed: isPressed)
        case .disk:
            diskCard(widgetStore: widgetStore, style: cfg.widgetStyle(for: .disk), isDragging: isDragging, isPressed: isPressed)
        case .ssdHealth:
            ssdHealthCard(widgetStore: widgetStore, style: cfg.widgetStyle(for: .ssdHealth), isDragging: isDragging, isPressed: isPressed)
        case .battery:
            batteryCard(widgetStore: widgetStore, style: cfg.widgetStyle(for: .battery), isDragging: isDragging, isPressed: isPressed)
        case .system:
            systemCard(widgetStore: widgetStore, style: cfg.widgetStyle(for: .system), isDragging: isDragging, isPressed: isPressed)
        case .network:
            networkCard(widgetStore: widgetStore, style: cfg.widgetStyle(for: .network), isDragging: isDragging, isPressed: isPressed)
        case .agyQuota:
            aiQuotaCard(
                kind: .agyQuota,
                title: "Agy 额度",
                symbolName: "sparkles",
                badgeBackground: Color.indigo.opacity(0.22),
                badgeForeground: Color.cyan,
                quota: widgetStore.agyQuota,
                isLoading: widgetStore.isLoadingAgyQuota,
                errorMsg: widgetStore.agyQuotaErrorMessage,
                refreshInterval: cfg.agyQuotaRefreshInterval,
                style: cfg.widgetStyle(for: .agyQuota),
                isDragging: isDragging,
                isPressed: isPressed
            )
        case .codexQuota:
            aiQuotaCard(
                kind: .codexQuota,
                title: "Codex / ChatGPT",
                symbolName: "bolt.circle.fill",
                badgeBackground: Color.green.opacity(0.20),
                badgeForeground: Color.mint,
                quota: widgetStore.codexQuota,
                isLoading: widgetStore.isLoadingCodexQuota,
                errorMsg: widgetStore.codexQuotaErrorMessage,
                refreshInterval: cfg.codexQuotaRefreshInterval,
                style: cfg.widgetStyle(for: .codexQuota),
                isDragging: isDragging,
                isPressed: isPressed
            )
        case .claudeQuota:
            aiQuotaCard(
                kind: .claudeQuota,
                title: "Claude Code",
                symbolName: "sun.max.fill",
                badgeBackground: Color.orange.opacity(0.22),
                badgeForeground: Color.orange,
                quota: widgetStore.claudeQuota,
                isLoading: widgetStore.isLoadingClaudeQuota,
                errorMsg: widgetStore.claudeQuotaErrorMessage,
                refreshInterval: cfg.claudeQuotaRefreshInterval,
                style: cfg.widgetStyle(for: .claudeQuota),
                isDragging: isDragging,
                isPressed: isPressed
            )
        }
    }

    // MARK: - 1. Clock & Date Widget

    private func clockCard(widgetStore: LaunchpadWidgetStore, style: LaunchpadWidgetStyle, isDragging: Bool, isPressed: Bool) -> some View {
        WidgetPillContainer(
            style: style,
            baseFill: cardBaseFill,
            tintFill: cardTintFill,
            usesDarkText: usesDarkText,
            isDragging: isDragging,
            isPressed: isPressed
        ) {
            if style == .square {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        Image(systemName: "calendar")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                        Text(widgetStore.clock.dateText)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(secondaryText)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Text(widgetStore.clock.timeText)
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(primaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Spacer(minLength: 0)
                    if cfg.showLunarDate && !widgetStore.clock.lunarText.isEmpty {
                        Text("农历 \(widgetStore.clock.lunarText)")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(secondaryText)
                            .lineLimit(1)
                    } else {
                        Text("点击打开日历")
                            .font(.system(size: 10.5))
                            .foregroundStyle(secondaryText.opacity(0.8))
                            .lineLimit(1)
                    }
                }
                .padding(14)
            } else {
                HStack(spacing: 10) {
                    Text(widgetStore.clock.timeText)
                        .font(.system(size: 24, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(primaryText)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(widgetStore.clock.dateText)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(primaryText)
                            .lineLimit(1)
                        if cfg.showLunarDate && !widgetStore.clock.lunarText.isEmpty {
                            Text("农历 \(widgetStore.clock.lunarText)")
                                .font(.system(size: 10.5))
                                .foregroundStyle(secondaryText)
                                .lineLimit(1)
                        }
                    }
                }
                .padding(.horizontal, 14)
            }
        }
        .help(clickHintSuffix(for: .clock))
    }

    // MARK: - 1b. Analog Clock Widget

    private func analogClockCard(style: LaunchpadWidgetStyle, isDragging: Bool, isPressed: Bool) -> some View {
        WidgetPillContainer(
            style: style,
            baseFill: cardBaseFill,
            tintFill: cardTintFill,
            usesDarkText: usesDarkText,
            isDragging: isDragging,
            isPressed: isPressed
        ) {
            TimelineView(.periodic(from: Date(), by: 1.0)) { context in
                LaunchpadAnalogClockDial(
                    date: context.date,
                    primaryColor: primaryText,
                    secondaryColor: secondaryText,
                    diameter: style == .square ? 116 : 54
                )
            }
            .padding(style == .square ? 14 : 0)
            .padding(.horizontal, style == .square ? 0 : 16)
        }
        .help(clickHintSuffix(for: .analogClock))
    }

    // MARK: - 1c. Digital Clock Widget

    private func digitalClockCard(style: LaunchpadWidgetStyle, isDragging: Bool, isPressed: Bool) -> some View {
        WidgetPillContainer(
            style: style,
            baseFill: cardBaseFill,
            tintFill: cardTintFill,
            usesDarkText: usesDarkText,
            isDragging: isDragging,
            isPressed: isPressed
        ) {
            TimelineView(.periodic(from: Date(), by: 1.0)) { context in
                if style == .square {
                    let comps = Calendar.current.dateComponents([.hour, .minute, .second], from: context.date)
                    let hm = String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)
                    let sec = String(format: "%02d", comps.second ?? 0)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 5) {
                            Image(systemName: "timer")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                            Text("数字时钟")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(secondaryText)
                        }
                        Spacer(minLength: 0)
                        HStack(alignment: .lastTextBaseline, spacing: 2) {
                            Text(hm)
                                .font(.system(size: 30, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .foregroundStyle(primaryText)
                            Text(":\(sec)")
                                .font(.system(size: 15, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .foregroundStyle(Color.accentColor)
                        }
                        Spacer(minLength: 0)
                        Text(LaunchpadWidgetStore.sampleClock(date: context.date).dateText)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(secondaryText)
                            .lineLimit(1)
                    }
                    .padding(14)
                } else {
                    Text(LaunchpadDigitalClockText.string(from: context.date))
                        .font(.system(size: 24, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(primaryText)
                        .padding(.horizontal, 14)
                }
            }
        }
        .help(clickHintSuffix(for: .digitalClock))
    }

    // MARK: - 2. Weather Widget

    private func weatherCard(widgetStore: LaunchpadWidgetStore, style: LaunchpadWidgetStyle, isDragging: Bool, isPressed: Bool) -> some View {
        WidgetPillContainer(
            style: style,
            baseFill: cardBaseFill,
            tintFill: cardTintFill,
            usesDarkText: usesDarkText,
            isDragging: isDragging,
            isPressed: isPressed
        ) {
            if style == .square {
                if let w = widgetStore.weather {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(w.cityName)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(primaryText)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if widgetStore.isLoadingWeather {
                                ProgressView()
                                    .controlSize(.mini)
                                    .scaleEffect(0.65)
                            } else {
                                Image(systemName: w.symbolName)
                                    .symbolRenderingMode(.multicolor)
                                    .font(.system(size: 20))
                            }
                        }

                        Text(w.temperatureText)
                            .font(.system(size: 36, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .foregroundStyle(primaryText)

                        Spacer(minLength: 0)

                        Text(w.conditionText)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(primaryText)
                            .lineLimit(1)

                        if !w.highLowText.isEmpty {
                            Text(w.highLowText)
                                .font(.system(size: 11))
                                .foregroundStyle(secondaryText)
                                .lineLimit(1)
                        }
                    }
                    .padding(14)
                } else if widgetStore.isLoadingWeather {
                    VStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("获取天气中...")
                            .font(.system(size: 12))
                            .foregroundStyle(secondaryText)
                    }
                    .padding(14)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Image(systemName: "cloud.sun.fill")
                            .symbolRenderingMode(.multicolor)
                            .font(.system(size: 26))
                        Spacer(minLength: 0)
                        Text("天气未加载")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(primaryText)
                        Text("点击重试或设置城市")
                            .font(.system(size: 11))
                            .foregroundStyle(secondaryText)
                    }
                    .padding(14)
                }
            } else {
                HStack(spacing: 10) {
                    if let w = widgetStore.weather {
                        Image(systemName: w.symbolName)
                            .symbolRenderingMode(.multicolor)
                            .font(.system(size: 22))
                            .frame(width: 28)

                        Text(w.temperatureText)
                            .font(.system(size: 22, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(primaryText)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                Text("\(w.cityName) · \(w.conditionText)")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(primaryText)
                                    .lineLimit(1)
                                if widgetStore.isLoadingWeather {
                                    ProgressView()
                                        .controlSize(.mini)
                                        .scaleEffect(0.65)
                                }
                            }
                            if !w.highLowText.isEmpty {
                                Text(w.highLowText)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(secondaryText)
                                    .lineLimit(1)
                            }
                        }
                    } else if widgetStore.isLoadingWeather {
                        ProgressView()
                            .controlSize(.small)
                        Text("获取天气中...")
                            .font(.system(size: 12))
                            .foregroundStyle(secondaryText)
                    } else {
                        Image(systemName: "cloud.sun.fill")
                            .symbolRenderingMode(.multicolor)
                            .font(.system(size: 20))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("天气未加载")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(primaryText)
                            Text("点击重试或设置城市")
                                .font(.system(size: 10.5))
                                .foregroundStyle(secondaryText)
                        }
                    }
                }
                .padding(.horizontal, 14)
            }
        }
        .help(
            widgetStore.weatherErrorMessage.map { "\($0)（\(clickHintSuffix(for: .weather))）" }
                ?? clickHintSuffix(for: .weather)
        )
    }

    // MARK: - 3. Disk Usage Widget

    private func diskCard(widgetStore: LaunchpadWidgetStore, style: LaunchpadWidgetStyle, isDragging: Bool, isPressed: Bool) -> some View {
        let d = widgetStore.disk
        let ringColor: Color = d.usedFraction >= 0.90 ? .red : (d.usedFraction >= 0.75 ? .orange : .cyan)

        return WidgetPillContainer(
            style: style,
            baseFill: cardBaseFill,
            tintFill: cardTintFill,
            usesDarkText: usesDarkText,
            isDragging: isDragging,
            isPressed: isPressed
        ) {
            if style == .square {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        Image(systemName: "internaldrive.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(ringColor)
                        Text("磁盘空间")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(primaryText)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)

                    HStack {
                        Spacer(minLength: 0)
                        ZStack {
                            WidgetRingGauge(
                                progress: d.usedFraction,
                                color: ringColor,
                                trackColor: primaryText.opacity(0.16),
                                symbolName: "",
                                symbolColor: ringColor,
                                size: 64,
                                lineWidth: 6
                            )
                            Text("\(d.usedPercent)%")
                                .font(.system(size: 15, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(primaryText)
                        }
                        Spacer(minLength: 0)
                    }

                    Spacer(minLength: 0)

                    Text("可用 \(d.availableText) / \(d.totalText)")
                        .font(.system(size: 10.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(secondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .padding(14)
            } else {
                HStack(spacing: 10) {
                    WidgetRingGauge(
                        progress: d.usedFraction,
                        color: ringColor,
                        trackColor: primaryText.opacity(0.16),
                        symbolName: "internaldrive.fill",
                        symbolColor: ringColor
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        Text("磁盘 \(d.usedPercent)%")
                            .font(.system(size: 12.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(primaryText)
                            .lineLimit(1)
                        Text("可用 \(d.availableText) / \(d.totalText)")
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(secondaryText)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 14)
            }
        }
        .help("\(d.volumeName)：已用 \(d.usedText)，可用 \(d.availableText)，总容量 \(d.totalText)（\(clickHintSuffix(for: .disk))）")
    }

    // MARK: - 3b. SSD Health & Wear Widget

    private func ssdHealthCard(widgetStore: LaunchpadWidgetStore, style: LaunchpadWidgetStyle, isDragging: Bool, isPressed: Bool) -> some View {
        let ssd = widgetStore.ssdHealth
        let ringColor: Color = {
            guard ssd.isAvailable else { return .secondary }
            if ssd.percentageUsed >= 80 { return .red }
            if ssd.percentageUsed >= 50 { return .orange }
            if ssd.percentageUsed >= 20 { return .yellow }
            return .mint
        }()

        return WidgetPillContainer(
            style: style,
            baseFill: cardBaseFill,
            tintFill: cardTintFill,
            usesDarkText: usesDarkText,
            isDragging: isDragging,
            isPressed: isPressed
        ) {
            if style == .square {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        Image(systemName: "externaldrive.badge.checkmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(ringColor)
                        Text("SSD 损耗")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(primaryText)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        if let t = ssd.temperatureCelsius {
                            Text("\(t)°C")
                                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(secondaryText)
                        }
                    }

                    Spacer(minLength: 0)

                    HStack {
                        Spacer(minLength: 0)
                        ZStack {
                            WidgetRingGauge(
                                progress: ssd.isAvailable ? ssd.healthFraction : 0,
                                color: ringColor,
                                trackColor: primaryText.opacity(0.16),
                                symbolName: "",
                                symbolColor: ringColor,
                                size: 64,
                                lineWidth: 6
                            )
                            VStack(spacing: 0) {
                                Text(ssd.isAvailable ? "\(ssd.percentageUsed)%" : "--")
                                    .font(.system(size: 15, weight: .bold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(primaryText)
                                Text("已损耗")
                                    .font(.system(size: 8.5, weight: .medium))
                                    .foregroundStyle(secondaryText)
                            }
                        }
                        Spacer(minLength: 0)
                    }

                    Spacer(minLength: 0)

                    Text(ssd.isAvailable ? "健康 \(ssd.healthPercent)% · \(ssd.writtenText)" : "未读取到 SMART")
                        .font(.system(size: 10.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(secondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .padding(14)
            } else {
                HStack(spacing: 10) {
                    WidgetRingGauge(
                        progress: ssd.isAvailable ? ssd.healthFraction : 0,
                        color: ringColor,
                        trackColor: primaryText.opacity(0.16),
                        symbolName: "externaldrive.badge.checkmark",
                        symbolColor: ringColor
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(ssd.isAvailable ? "SSD 损耗 \(ssd.percentageUsed)%" : "SSD 损耗 --")
                            .font(.system(size: 12.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(primaryText)
                            .lineLimit(1)
                        Text(ssd.subtitleText)
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(secondaryText)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 14)
            }
        }
        .help("\(ssd.tooltipText)\n（\(clickHintSuffix(for: .ssdHealth))）")
    }

    // MARK: - 4. Battery Widget

    private func batteryCard(widgetStore: LaunchpadWidgetStore, style: LaunchpadWidgetStyle, isDragging: Bool, isPressed: Bool) -> some View {
        let b = widgetStore.battery
        let fraction = Double(b.percentage) / 100.0
        let ringColor: Color = {
            if !b.hasBattery { return .green }
            if b.isCharging { return .green }
            if b.percentage <= 15 { return .red }
            if b.percentage <= 30 { return .yellow }
            return .green
        }()
        let symbol: String = {
            if !b.hasBattery { return "powerplug.fill" }
            if b.isCharging { return "bolt.fill" }
            if b.isExternalConnected { return "powerplug.fill" }
            return "battery.75"
        }()

        return WidgetPillContainer(
            style: style,
            baseFill: cardBaseFill,
            tintFill: cardTintFill,
            usesDarkText: usesDarkText,
            isDragging: isDragging,
            isPressed: isPressed
        ) {
            if style == .square {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        Image(systemName: symbol)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(ringColor)
                        Text(b.hasBattery ? "电池" : "电源")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(primaryText)
                    }

                    Spacer(minLength: 0)

                    HStack {
                        Spacer(minLength: 0)
                        ZStack {
                            WidgetRingGauge(
                                progress: fraction,
                                color: ringColor,
                                trackColor: primaryText.opacity(0.16),
                                symbolName: "",
                                symbolColor: ringColor,
                                size: 64,
                                lineWidth: 6
                            )
                            Text(b.hasBattery ? "\(b.percentage)%" : "AC")
                                .font(.system(size: 15, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(primaryText)
                        }
                        Spacer(minLength: 0)
                    }

                    Spacer(minLength: 0)

                    Text(b.statusSubtitle)
                        .font(.system(size: 10.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(secondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .padding(14)
            } else {
                HStack(spacing: 10) {
                    WidgetRingGauge(
                        progress: fraction,
                        color: ringColor,
                        trackColor: primaryText.opacity(0.16),
                        symbolName: symbol,
                        symbolColor: ringColor
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(b.hasBattery ? "电池 \(b.percentage)%" : "电源已连接")
                            .font(.system(size: 12.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(primaryText)
                            .lineLimit(1)
                        Text(b.statusSubtitle)
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(secondaryText)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 14)
            }
        }
        .help(
            (b.hasBattery
                ? "电量 \(b.percentage)%\(b.healthPercent.map { " · 健康度 \($0)%" } ?? "")"
                : "外接电源供电") + "（\(clickHintSuffix(for: .battery))）"
        )
    }

    // MARK: - 5. System Performance (CPU & Memory) Widget

    private func systemCard(widgetStore: LaunchpadWidgetStore, style: LaunchpadWidgetStyle, isDragging: Bool, isPressed: Bool) -> some View {
        let s = widgetStore.system
        let cpuColor: Color = s.cpuUsageFraction >= 0.85 ? .red : (s.cpuUsageFraction >= 0.60 ? .orange : .blue)
        let memColor: Color = s.memoryFraction >= 0.88 ? .red : (s.memoryFraction >= 0.72 ? .orange : .purple)

        return WidgetPillContainer(
            style: style,
            baseFill: cardBaseFill,
            tintFill: cardTintFill,
            usesDarkText: usesDarkText,
            isDragging: isDragging,
            isPressed: isPressed
        ) {
            if style == .square {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 5) {
                        Image(systemName: "cpu.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(cpuColor)
                        Text("系统性能")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(primaryText)
                    }

                    Spacer(minLength: 0)

                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text("CPU")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(secondaryText)
                            Spacer()
                            Text("\(s.cpuPercent)%")
                                .font(.system(size: 13, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(primaryText)
                        }
                        WidgetMiniBar(progress: s.cpuUsageFraction, color: cpuColor, trackColor: primaryText.opacity(0.16))
                            .frame(height: 6)
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text("内存")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(secondaryText)
                            Spacer()
                            Text("\(s.memoryUsedGBText) / \(s.memoryTotalGBText)")
                                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(primaryText)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        WidgetMiniBar(progress: s.memoryFraction, color: memColor, trackColor: primaryText.opacity(0.16))
                            .frame(height: 6)
                    }
                }
                .padding(14)
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Text("CPU")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(secondaryText)
                            .frame(width: 28, alignment: .leading)
                        WidgetMiniBar(progress: s.cpuUsageFraction, color: cpuColor, trackColor: primaryText.opacity(0.16))
                            .frame(width: 58, height: 5)
                        Text("\(s.cpuPercent)%")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .foregroundStyle(primaryText)
                            .frame(width: 44, alignment: .trailing)
                    }

                    HStack(spacing: 6) {
                        Text("内存")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(secondaryText)
                            .frame(width: 28, alignment: .leading)
                        WidgetMiniBar(progress: s.memoryFraction, color: memColor, trackColor: primaryText.opacity(0.16))
                            .frame(width: 58, height: 5)
                        Text("\(s.memoryUsedGBText)G")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .foregroundStyle(primaryText)
                            .frame(width: 44, alignment: .trailing)
                    }
                }
                .padding(.horizontal, 14)
            }
        }
        .help("CPU \(s.cpuPercent)% · 内存已用 \(s.memoryUsedGBText) GB / \(s.memoryTotalGBText)（\(clickHintSuffix(for: .system))）")
    }

    // MARK: - 6. Network Speed Widget

    private func networkCard(widgetStore: LaunchpadWidgetStore, style: LaunchpadWidgetStyle, isDragging: Bool, isPressed: Bool) -> some View {
        let n = widgetStore.network

        return WidgetPillContainer(
            style: style,
            baseFill: cardBaseFill,
            tintFill: cardTintFill,
            usesDarkText: usesDarkText,
            isDragging: isDragging,
            isPressed: isPressed
        ) {
            if style == .square {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: copiedIPNotice ? "checkmark.circle.fill" : "arrow.up.arrow.down.circle.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.mint)
                        Text(copiedIPNotice ? "已复制 IP" : "实时网速")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(primaryText)
                    }

                    Spacer(minLength: 0)

                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.mint)
                            Text(n.downloadText)
                                .font(.system(size: 16, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(primaryText)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.cyan)
                            Text(n.uploadText)
                                .font(.system(size: 14, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(secondaryText)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                    }

                    Spacer(minLength: 0)

                    Text(n.localIP)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(secondaryText)
                        .lineLimit(1)
                }
                .padding(14)
            } else {
                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(Color.mint.opacity(0.18))
                            .frame(width: 34, height: 34)
                        Image(systemName: copiedIPNotice ? "checkmark" : "arrow.up.arrow.down")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.mint)
                    }

                    if copiedIPNotice {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("已复制本机 IP")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(primaryText)
                            Text(n.localIP)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(secondaryText)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.down")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(.mint)
                                Text(n.downloadText)
                                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(primaryText)
                                    .frame(minWidth: 64, alignment: .leading)
                            }
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.up")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(.cyan)
                                Text(n.uploadText)
                                    .font(.system(size: 11, weight: .medium, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(secondaryText)
                                    .frame(minWidth: 64, alignment: .leading)
                            }
                        }
                    }
                }
                .padding(.horizontal, 14)
            }
        }
        .help("本机 IP：\(n.localIP)（\(clickHintSuffix(for: .network))）")
    }

    // MARK: - 7. AI Quota Widgets (Agy / Codex / Claude Code)

    private func agyQuotaColor(for fraction: Double) -> Color {
        if fraction <= 0.15 { return .red }
        if fraction <= 0.35 { return .orange }
        return .mint
    }

    private func agyResetBadge(_ text: String) -> some View {
        HStack(spacing: 2.5) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 8.5, weight: .semibold))
            Text(text)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(secondaryText)
        .frame(minWidth: 56, alignment: .trailing)
    }

    private func aiQuotaCard(
        kind: LaunchpadWidgetKind,
        title: String,
        symbolName: String,
        badgeBackground: Color,
        badgeForeground: Color,
        quota: LaunchpadAgyQuotaSnapshot?,
        isLoading: Bool,
        errorMsg: String?,
        refreshInterval: LaunchpadAgyQuotaRefreshInterval,
        style: LaunchpadWidgetStyle,
        isDragging: Bool,
        isPressed: Bool
    ) -> some View {
        let refreshLabel = refreshInterval.displayName

        let helpText: String = {
            var lines: [String] = []
            if let q = quota {
                lines.append(q.detailedTooltipText)
                if let err = errorMsg {
                    lines.append("⚠️ 最近刷新失败（当前显示缓存）：\(err)")
                }
            } else if let err = errorMsg {
                lines.append(err)
            } else {
                lines.append("\(title)尚未查询")
            }
            lines.append("刷新方式：\(refreshLabel)（\(clickHintSuffix(for: kind))）")
            return lines.joined(separator: "\n")
        }()

        return WidgetPillContainer(
            style: style,
            baseFill: cardBaseFill,
            tintFill: cardTintFill,
            usesDarkText: usesDarkText,
            isDragging: isDragging,
            isPressed: isPressed
        ) {
            if style == .square {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        ZStack {
                            Circle()
                                .fill(badgeBackground)
                                .frame(width: 22, height: 22)
                            if isLoading {
                                ProgressView()
                                    .controlSize(.mini)
                                    .scaleEffect(0.65)
                            } else {
                                Image(systemName: symbolName)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(badgeForeground)
                            }
                        }
                        Text(title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(primaryText)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        Spacer(minLength: 0)
                        if errorMsg != nil && quota != nil {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(Color.orange)
                        }
                    }

                    if let q = quota, !q.groups.isEmpty {
                        let displayGroups = Array(q.groups.prefix(2))
                        Spacer(minLength: 0)
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(displayGroups) { group in
                                let barFraction = group.fiveHourRemaining ?? group.weeklyRemaining ?? 0
                                let mainPercent = group.fiveHourPercent ?? group.weeklyPercent
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 4) {
                                        Text(group.shortName)
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(primaryText)
                                            .lineLimit(1)
                                        Spacer(minLength: 2)
                                        if let p = mainPercent {
                                            Text("\(p)%")
                                                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                                                .monospacedDigit()
                                                .foregroundStyle(primaryText)
                                        }
                                    }
                                    WidgetMiniBar(
                                        progress: barFraction,
                                        color: agyQuotaColor(for: barFraction),
                                        trackColor: primaryText.opacity(0.16)
                                    )
                                    .frame(height: 5)
                                    HStack(spacing: 4) {
                                        if let pw = group.weeklyPercent {
                                            Text("周 \(pw)%")
                                                .font(.system(size: 9.5, weight: .medium, design: .rounded))
                                                .monospacedDigit()
                                                .foregroundStyle(secondaryText)
                                        }
                                        Spacer(minLength: 2)
                                        if let reset = group.nextResetShortText {
                                            HStack(spacing: 2) {
                                                Image(systemName: "clock.arrow.circlepath")
                                                    .font(.system(size: 8))
                                                Text(reset)
                                                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                                                    .monospacedDigit()
                                                    .lineLimit(1)
                                            }
                                            .foregroundStyle(secondaryText)
                                        }
                                    }
                                }
                            }
                        }
                        Spacer(minLength: 0)
                    } else if isLoading {
                        Spacer(minLength: 0)
                        HStack {
                            Spacer()
                            VStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("查询中...")
                                    .font(.system(size: 11))
                                    .foregroundStyle(secondaryText)
                            }
                            Spacer()
                        }
                        Spacer(minLength: 0)
                    } else {
                        Spacer(minLength: 0)
                        Text(errorMsg ?? "点击手动查询当前额度")
                            .font(.system(size: 11))
                            .foregroundStyle(errorMsg != nil ? Color.orange : secondaryText)
                            .lineLimit(3)
                        Spacer(minLength: 0)
                    }
                }
                .padding(13)
            } else {
                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(badgeBackground)
                            .frame(width: 32, height: 32)
                        if isLoading {
                            ProgressView()
                                .controlSize(.small)
                                .scaleEffect(0.75)
                        } else {
                            Image(systemName: symbolName)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(badgeForeground)
                        }
                    }

                    if let q = quota, !q.groups.isEmpty {
                        let displayGroups = Array(q.groups.prefix(2))
                        if displayGroups.count == 1, let only = displayGroups.first {
                            VStack(alignment: .leading, spacing: 6) {
                                if let f5 = only.fiveHourRemaining, let p5 = only.fiveHourPercent {
                                    HStack(spacing: 6) {
                                        Text("5h")
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundStyle(secondaryText)
                                            .frame(width: 24, alignment: .leading)
                                        WidgetMiniBar(progress: f5, color: agyQuotaColor(for: f5), trackColor: primaryText.opacity(0.16))
                                            .frame(width: 48, height: 5)
                                        Text("\(p5)%")
                                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                                            .monospacedDigit()
                                            .foregroundStyle(primaryText)
                                            .frame(width: 34, alignment: .trailing)
                                        if let reset5 = only.fiveHourResetShortText {
                                            agyResetBadge(reset5)
                                        }
                                    }
                                }
                                if let fw = only.weeklyRemaining, let pw = only.weeklyPercent {
                                    HStack(spacing: 6) {
                                        Text("周")
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundStyle(secondaryText)
                                            .frame(width: 24, alignment: .leading)
                                        WidgetMiniBar(progress: fw, color: agyQuotaColor(for: fw), trackColor: primaryText.opacity(0.16))
                                            .frame(width: 48, height: 5)
                                        Text("\(pw)%")
                                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                                            .monospacedDigit()
                                            .foregroundStyle(primaryText)
                                            .frame(width: 34, alignment: .trailing)
                                        if let resetW = only.weeklyResetShortText {
                                            agyResetBadge(resetW)
                                        }
                                    }
                                }
                            }
                        } else {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(displayGroups) { group in
                                    let barFraction = group.fiveHourRemaining ?? group.weeklyRemaining ?? 0
                                    let hasFiveH = group.fiveHourPercent != nil
                                    let primaryTextVal = group.fiveHourPercent.map { "\($0)%" }
                                        ?? group.weeklyPercent.map { "周\($0)%" }
                                        ?? "--"
                                    let secondaryWeeklyText = hasFiveH ? (group.weeklyPercent.map { "周\($0)%" } ?? "") : ""

                                    HStack(spacing: 6) {
                                        Text(group.shortName)
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundStyle(secondaryText)
                                            .lineLimit(1)
                                            .frame(width: 42, alignment: .leading)
                                        WidgetMiniBar(
                                            progress: barFraction,
                                            color: agyQuotaColor(for: barFraction),
                                            trackColor: primaryText.opacity(0.16)
                                        )
                                        .frame(width: 38, height: 5)
                                        Text(primaryTextVal)
                                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                                            .monospacedDigit()
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.8)
                                            .foregroundStyle(primaryText)
                                            .frame(width: 34, alignment: .trailing)
                                        if !secondaryWeeklyText.isEmpty {
                                            Text(secondaryWeeklyText)
                                                .font(.system(size: 10, weight: .medium, design: .rounded))
                                                .monospacedDigit()
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.8)
                                                .foregroundStyle(secondaryText)
                                                .frame(width: 38, alignment: .trailing)
                                        }
                                        if let resetText = group.nextResetShortText {
                                            agyResetBadge(resetText)
                                        }
                                    }
                                }
                            }
                        }
                    } else if isLoading {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(primaryText)
                            Text("正在查询中...")
                                .font(.system(size: 10.5))
                                .foregroundStyle(secondaryText)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(primaryText)
                            Text(errorMsg != nil ? "查询失败 · 点击重试" : "点击手动查询")
                                .font(.system(size: 10.5))
                                .foregroundStyle(errorMsg != nil ? Color.orange : secondaryText)
                                .lineLimit(1)
                        }
                    }
                }
                .padding(.horizontal, 14)
            }
        }
        .help(helpText)
    }
}

public enum LaunchpadWidgetAction {
    case openApp(String)
    case openURL(String)
    case openBatterySettings
}

// MARK: - Reusable Glass Widget Primitives

private struct WidgetPillContainer<Content: View>: View {
    let style: LaunchpadWidgetStyle
    let baseFill: Color
    let tintFill: Color
    let usesDarkText: Bool
    let isDragging: Bool
    let isPressed: Bool
    @ViewBuilder let content: () -> Content

    @State private var isHovering = false

    private var cornerRadius: CGFloat {
        style == .square ? 24 : 16
    }

    private var scale: CGFloat {
        if isDragging { return 1.04 }
        if isPressed { return 0.985 }
        if isHovering { return 1.02 }
        return 1.0
    }

    var body: some View {
        content()
            .frame(
                width: style == .square ? LaunchpadWidgetLayoutEngine.squareSize : nil,
                height: style == .square ? LaunchpadWidgetLayoutEngine.squareSize : LaunchpadWidgetLayoutEngine.cardHeight
            )
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(baseFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(tintFill.opacity(isDragging ? 1.8 : (isHovering ? 1.45 : 1.0)))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        isDragging
                            ? (usesDarkText ? Color.accentColor.opacity(0.75) : Color.white.opacity(0.65))
                            : (isHovering ? (usesDarkText ? Color.black.opacity(0.14) : Color.white.opacity(0.24)) : Color.clear),
                        lineWidth: isDragging ? 1.4 : 0.8
                    )
            )
            .shadow(
                color: .black.opacity(isDragging ? 0.34 : 0.0),
                radius: isDragging ? 14 : 0,
                y: isDragging ? 6 : 0
            )
            .scaleEffect(scale)
            .animation(.easeOut(duration: 0.12), value: isHovering)
            .animation(.easeOut(duration: 0.10), value: isDragging)
            .animation(.easeOut(duration: 0.08), value: isPressed)
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .onHover { hovering in
                isHovering = hovering
            }
    }
}

// MARK: - Analog Clock Dial

private struct LaunchpadAnalogClockDial: View {
    let date: Date
    let primaryColor: Color
    let secondaryColor: Color
    var diameter: CGFloat = 54

    var body: some View {
        let comps = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
        let second = Double(comps.second ?? 0)
        let minute = Double(comps.minute ?? 0) + second / 60.0
        let hour = Double((comps.hour ?? 0) % 12) + minute / 60.0
        let s = diameter / 54.0

        ZStack {
            Circle()
                .fill(primaryColor.opacity(0.06))
            Circle()
                .strokeBorder(primaryColor.opacity(0.28), lineWidth: max(1, 1.0 * s * 0.7))
            ForEach(0..<12, id: \.self) { tick in
                Capsule()
                    .fill(secondaryColor.opacity(tick % 3 == 0 ? 0.85 : 0.4))
                    .frame(width: (tick % 3 == 0 ? 1.6 : 1.0) * min(s, 1.5), height: (tick % 3 == 0 ? 4.0 : 2.5) * min(s, 1.6))
                    .offset(y: -24 * s)
                    .rotationEffect(.degrees(Double(tick) * 30))
            }
            Capsule()
                .fill(primaryColor)
                .frame(width: 3.2 * min(s, 1.35), height: 14 * s)
                .offset(y: -7 * s)
                .rotationEffect(.degrees(hour * 30))
            Capsule()
                .fill(primaryColor)
                .frame(width: 2.2 * min(s, 1.35), height: 19 * s)
                .offset(y: -9.5 * s)
                .rotationEffect(.degrees(minute * 6))
            Capsule()
                .fill(Color.accentColor)
                .frame(width: 1.3 * min(s, 1.3), height: 23 * s)
                .offset(y: -11.5 * s)
                .rotationEffect(.degrees(second * 6))
            Circle()
                .fill(Color.accentColor)
                .frame(width: 4.5 * min(s, 1.4), height: 4.5 * min(s, 1.4))
        }
        .frame(width: diameter, height: diameter)
    }
}

// MARK: - Digital Clock Text

private enum LaunchpadDigitalClockText {
    static func string(from date: Date) -> String {
        let comps = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
        return String(format: "%02d:%02d:%02d", comps.hour ?? 0, comps.minute ?? 0, comps.second ?? 0)
    }
}

private struct WidgetRingGauge: View {
    let progress: Double
    let color: Color
    let trackColor: Color
    let symbolName: String
    let symbolColor: Color
    var size: CGFloat = 34
    var lineWidth: CGFloat = 3.5

    var body: some View {
        ZStack {
            Circle()
                .stroke(trackColor, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: CGFloat(min(max(progress, 0.02), 1.0)))
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if !symbolName.isEmpty {
                Image(systemName: symbolName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(symbolColor)
            }
        }
        .frame(width: size, height: size)
    }
}

private struct WidgetMiniBar: View {
    let progress: Double
    let color: Color
    let trackColor: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(trackColor)
                Capsule()
                    .fill(color)
                    .frame(width: max(4, geo.size.width * CGFloat(min(max(progress, 0), 1))))
            }
        }
    }
}
