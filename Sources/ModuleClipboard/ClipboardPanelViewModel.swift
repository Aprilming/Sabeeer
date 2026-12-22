import AppKit
import Combine
import Foundation
import MacSaberCore
import MacSaberShared

public enum ClipboardTab: Equatable, Hashable {
    case history
    case pinboard(UUID)
}

@MainActor
public final class ClipboardPanelViewModel: ObservableObject {
    @Published public var selectedTab: ClipboardTab = .history {
        didSet { clampSelection() }
    }
    @Published public var searchQuery: String = "" {
        didSet { clampSelection() }
    }
    @Published public var isSearchActive: Bool = false
    @Published public var selectedIndex: Int = 0
    @Published public var previewItem: ClipboardItem? = nil
    @Published public var toastMessage: String? = nil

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

    private var storeCancellable: AnyCancellable?
    private var configCancellable: AnyCancellable?
    private var toastTask: Task<Void, Never>?

    public init() {
        storeCancellable = ClipboardStore.shared.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
            DispatchQueue.main.async {
                self?.clampSelection()
            }
        }
        configCancellable = ConfigStore.shared.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    public var filteredItems: [ClipboardItem] {
        let all = ClipboardStore.shared.items
        let tabFiltered: [ClipboardItem]
        switch selectedTab {
        case .history:
            tabFiltered = all
        case .pinboard(let id):
            tabFiltered = all.filter { $0.pinboardIDs.contains(id) }
        }
        if searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return tabFiltered
        }
        return tabFiltered.filter { $0.matchesSearch(searchQuery) }
    }

    public var selectedItem: ClipboardItem? {
        let list = filteredItems
        guard selectedIndex >= 0, selectedIndex < list.count else { return nil }
        return list[selectedIndex]
    }

    public func resetForShow() {
        searchQuery = ""
        isSearchActive = false
        previewItem = nil
        selectedIndex = 0
        clampSelection()
    }

    public func clampSelection() {
        let count = filteredItems.count
        if count == 0 {
            selectedIndex = 0
        } else if selectedIndex >= count {
            selectedIndex = count - 1
        } else if selectedIndex < 0 {
            selectedIndex = 0
        }
    }

    public func moveSelection(by delta: Int) {
        let count = filteredItems.count
        guard count > 0 else { return }
        let next = min(max(0, selectedIndex + delta), count - 1)
        if next != selectedIndex {
            selectedIndex = next
        }
    }

    public func selectIndex(_ index: Int) {
        let count = filteredItems.count
        guard index >= 0, index < count else { return }
        if selectedIndex != index {
            selectedIndex = index
        }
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
