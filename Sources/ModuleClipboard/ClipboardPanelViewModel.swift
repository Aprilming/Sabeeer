import AppKit
import Combine
import Foundation
import MacSaberCore
import MacSaberShared

public enum ClipboardTab: Equatable, Hashable {
    case history
    case pinboard(UUID)
}

public struct ClipboardScrollRequest: Equatable {
    public let itemID: UUID
    public let animated: Bool
    public let isRapidRepeat: Bool
    public let token: UInt64
}

/// Isolated selection state so hover / keyboard arrow navigation does NOT rebuild
/// the top bar, pinboard tabs, or outer container of the clipboard panel.
@MainActor
public final class ClipboardSelectionState: ObservableObject {
    @Published public var selectedIndex: Int = 0
}

@MainActor
public final class ClipboardPanelViewModel: ObservableObject {
    public let selectionState = ClipboardSelectionState()

    @Published public var selectedTab: ClipboardTab = .history {
        didSet {
            if oldValue != selectedTab {
                rebuildFilteredItems(resetSelectionToTop: true)
            }
        }
    }
    @Published public var searchQuery: String = "" {
        didSet {
            if oldValue != searchQuery {
                rebuildFilteredItems(resetSelectionToTop: true)
            }
        }
    }
    @Published public var isSearchActive: Bool = false
    @Published public private(set) var searchFocusToken: UInt64 = 0
    @Published public var previewItem: ClipboardItem? = nil
    @Published public var toastMessage: String? = nil

    @Published public private(set) var filteredItems: [ClipboardItem] = []
    @Published public private(set) var scrollRequest: ClipboardScrollRequest? = nil

    /// Non-published hovered item tracked for panel-level right-click hit resolution (zero re-render cost).
    public var hoveredItem: ClipboardItem? = nil

    /// Card/row frames reported by SwiftUI in the panel's named coordinate space (non-published).
    public var cardFrames: [UUID: CGRect] = [:]

    public var selectedIndex: Int {
        get { selectionState.selectedIndex }
        set {
            if selectionState.selectedIndex != newValue {
                selectionState.selectedIndex = newValue
            }
        }
    }

    public var onPaste: ((ClipboardItem, Bool) -> Void)?
    public var onCopyOnly: ((ClipboardItem, Bool) -> Void)?
    public var onContextMenu: ((ClipboardItem, NSView, NSPoint) -> Void)?
    public var onRequestRename: ((ClipboardItem) -> Void)?
    public var onRequestEdit: ((ClipboardItem) -> Void)?
    public var onRequestNewPinboard: (() -> Void)?
    public var onSwitchStyle: ((ClipboardDisplayStyle) -> Void)?
    public var onSwitchEdgePosition: ((ClipboardEdgePosition) -> Void)?
    public var onOpenSettings: (() -> Void)?
    public var onClose: (() -> Void)?
    public var onFocusSearchField: (() -> Void)?

    private var itemsCancellable: AnyCancellable?
    private var toastTask: Task<Void, Never>?
    private var isResettingForShow = false
    private var scrollToken: UInt64 = 0
    private var lastKeyboardMoveUptime: TimeInterval = 0
    private var initialShowMouseLocation: NSPoint = .zero
    private var hasMouseMovedSinceShow = false

    public init() {
        itemsCancellable = ClipboardStore.shared.$items
            .sink { [weak self] newItems in
                self?.rebuildFilteredItems(sourceItems: newItems, resetSelectionToTop: false)
            }
    }

    public var selectedItem: ClipboardItem? {
        guard selectedIndex >= 0, selectedIndex < filteredItems.count else { return nil }
        return filteredItems[selectedIndex]
    }

    public var positionText: String {
        let total = filteredItems.count
        guard total > 0 else { return "0/0" }
        let current = min(max(selectedIndex + 1, 1), total)
        return "\(current)/\(total)"
    }

    public func resetForShow(initialMouseLocation: NSPoint = NSEvent.mouseLocation) {
        isResettingForShow = true
        initialShowMouseLocation = initialMouseLocation
        hasMouseMovedSinceShow = false
        hoveredItem = nil

        if isSearchActive { isSearchActive = false }
        if previewItem != nil { previewItem = nil }
        if !searchQuery.isEmpty {
            searchQuery = ""
        }
        isResettingForShow = false

        rebuildFilteredItems(resetSelectionToTop: true)
        if let first = filteredItems.first {
            emitScrollRequest(to: first.id, animated: false, isRapidRepeat: false)
        }
    }

    private func rebuildFilteredItems(
        sourceItems: [ClipboardItem]? = nil,
        resetSelectionToTop: Bool
    ) {
        guard !isResettingForShow else { return }

        let all = sourceItems ?? ClipboardStore.shared.items
        let tabFiltered: [ClipboardItem]
        switch selectedTab {
        case .history:
            tabFiltered = all
        case .pinboard(let id):
            tabFiltered = all.filter { $0.pinboardIDs.contains(id) }
        }

        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let result: [ClipboardItem]
        if trimmedQuery.isEmpty {
            result = tabFiltered
        } else {
            result = tabFiltered.filter { $0.matchesSearch(trimmedQuery) }
        }

        filteredItems = result

        if resetSelectionToTop {
            if selectedIndex != 0 {
                selectedIndex = 0
            }
            if let first = result.first {
                emitScrollRequest(to: first.id, animated: false, isRapidRepeat: false)
            }
        } else {
            clampSelection()
        }
    }

    public func clampSelection() {
        let count = filteredItems.count
        if count == 0 {
            if selectedIndex != 0 { selectedIndex = 0 }
        } else if selectedIndex >= count {
            selectedIndex = count - 1
        } else if selectedIndex < 0 {
            selectedIndex = 0
        }
    }

    /// Keyboard arrow navigation: updates selection and scrolls viewport smoothly (adapting to rapid key-repeat).
    public func moveSelection(by delta: Int) {
        let count = filteredItems.count
        guard count > 0 else { return }
        let next = min(max(0, selectedIndex + delta), count - 1)
        guard next != selectedIndex else { return }

        let now = ProcessInfo.processInfo.systemUptime
        let isRapid = (now - lastKeyboardMoveUptime) < 0.085
        lastKeyboardMoveUptime = now

        selectedIndex = next
        emitScrollRequest(to: filteredItems[next].id, animated: true, isRapidRepeat: isRapid)
    }

    /// Direct selection (click / right-click): updates selection without forcing scroll centering.
    public func selectIndex(_ index: Int) {
        guard index >= 0, index < filteredItems.count else { return }
        if selectedIndex != index {
            selectedIndex = index
        }
    }

    public func updateCardFrames(_ frames: [UUID: CGRect]) {
        cardFrames = frames
    }

    /// Resolves the exact card/row under a point in panel coordinates (top-left origin),
    /// independent of hover state or the currently filtered item list.
    public func item(atPanelPoint point: CGPoint, in items: [ClipboardItem]) -> ClipboardItem? {
        var best: (item: ClipboardItem, area: CGFloat)?
        for item in items {
            guard let frame = cardFrames[item.id], frame.contains(point) else { continue }
            let area = frame.width * frame.height
            if best == nil || area < best!.area {
                best = (item, area)
            }
        }
        return best?.item
    }

    /// Mouse hover selection: ignores accidental hover fires while panel slides in under a stationary cursor,
    /// and never scrolls the track under the cursor (preventing hover-scroll oscillation).
    public func handleHoverSelection(index: Int) {
        if !hasMouseMovedSinceShow {
            let current = NSEvent.mouseLocation
            let dist = hypot(current.x - initialShowMouseLocation.x, current.y - initialShowMouseLocation.y)
            guard dist > 3.0 else { return }
            hasMouseMovedSinceShow = true
        }
        selectIndex(index)
    }

    private func emitScrollRequest(to id: UUID, animated: Bool, isRapidRepeat: Bool) {
        scrollToken &+= 1
        scrollRequest = ClipboardScrollRequest(
            itemID: id,
            animated: animated,
            isRapidRepeat: isRapidRepeat,
            token: scrollToken
        )
    }

    public func activateSearch() {
        isSearchActive = true
        searchFocusToken &+= 1
        onFocusSearchField?()
    }

    public func togglePreviewForSelected() {
        if previewItem != nil {
            previewItem = nil
        } else if let item = selectedItem {
            previewItem = item
        }
    }

    public func showToast(_ message: String) {
        toastTask?.cancel()
        toastMessage = message
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }
}
