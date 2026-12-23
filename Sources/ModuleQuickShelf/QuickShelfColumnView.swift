import AppKit
import Foundation
import MacSaberCore
import MacSaberShared

@MainActor
protocol QuickShelfColumnDelegate: AnyObject {
    func column(_ column: QuickShelfColumnView, didSelectItem item: ShelfFileItem, atIndex columnIndex: Int, byHover: Bool)
    func column(_ column: QuickShelfColumnView, didDoubleClickItem item: ShelfFileItem, atIndex columnIndex: Int)
    func columnDidBeginDrag(_ column: QuickShelfColumnView)
    func columnDidEndDrag(_ column: QuickShelfColumnView, operation: NSDragOperation)
    func columnDidBecomeActive(_ column: QuickShelfColumnView, atIndex columnIndex: Int)
    func columnWillOpenContextMenu(_ column: QuickShelfColumnView)
    func columnDidCloseContextMenu(_ column: QuickShelfColumnView)
    func column(_ column: QuickShelfColumnView, didRequestRemoveItems items: [ShelfFileItem], atIndex columnIndex: Int)
    func column(_ column: QuickShelfColumnView, didTrashItems items: [ShelfFileItem], atIndex columnIndex: Int)
    func column(_ column: QuickShelfColumnView, didChangeGlobalSortOrder order: ShelfSortOrder)
    func columnCanRemoveItemsFromList(_ column: QuickShelfColumnView, atIndex columnIndex: Int) -> Bool
    func columnDidBeginResize(_ column: QuickShelfColumnView, atIndex columnIndex: Int)
    func column(_ column: QuickShelfColumnView, didResizeToWidth width: CGFloat, atIndex columnIndex: Int)
    func columnDidEndResize(_ column: QuickShelfColumnView, atIndex columnIndex: Int)
    func columnDidRequestResetWidth(_ column: QuickShelfColumnView, atIndex columnIndex: Int)
}

private final class ColumnDividerHandleView: NSView {
    var onDragBegin: (() -> Void)?
    var onDragDelta: ((CGFloat) -> Void)?
    var onDragEnd: (() -> Void)?
    var onDoubleClick: (() -> Void)?

    private let pillView = NSView()
    private var pillWidthConstraint: NSLayoutConstraint?
    private var pillHeightConstraint: NSLayoutConstraint?
    private var trackingAreaRef: NSTrackingArea?
    private var isHovered = false
    private var isDragging = false
    private var cursorPushed = false
    private var dragStartScreenX: CGFloat = 0

    override var mouseDownCanMoveWindow: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        translatesAutoresizingMaskIntoConstraints = false
        pillView.translatesAutoresizingMaskIntoConstraints = false
        pillView.wantsLayer = true
        addSubview(pillView)

        let widthConstraint = pillView.widthAnchor.constraint(equalToConstant: 4.5)
        let heightConstraint = pillView.heightAnchor.constraint(equalToConstant: 140)
        pillWidthConstraint = widthConstraint
        pillHeightConstraint = heightConstraint

        NSLayoutConstraint.activate([
            pillView.centerXAnchor.constraint(equalTo: centerXAnchor),
            pillView.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -4),
            widthConstraint,
            heightConstraint,
        ])
        updatePillAppearance(animated: false)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if !isHidden {
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            popCursorIfNeeded()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updatePillAppearance(animated: false)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updatePillAppearance(animated: true)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updatePillAppearance(animated: true)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        isDragging = true
        dragStartScreenX = NSEvent.mouseLocation.x
        pushCursorIfNeeded()
        updatePillAppearance(animated: true)
        onDragBegin?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        let deltaX = NSEvent.mouseLocation.x - dragStartScreenX
        onDragDelta?(deltaX)
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        popCursorIfNeeded()
        updatePillAppearance(animated: true)
        onDragEnd?()
    }

    private func pushCursorIfNeeded() {
        guard !cursorPushed else { return }
        NSCursor.resizeLeftRight.push()
        cursorPushed = true
    }

    private func popCursorIfNeeded() {
        guard cursorPushed else { return }
        NSCursor.pop()
        cursorPushed = false
    }

    private func updatePillAppearance(animated: Bool) {
        let targetWidth: CGFloat
        let targetHeight: CGFloat
        let targetColor: NSColor

        if isDragging {
            targetWidth = 5
            targetHeight = 180
            targetColor = NSColor.controlAccentColor.withAlphaComponent(0.85)
        } else if isHovered {
            targetWidth = 5
            targetHeight = 160
            targetColor = NSColor.labelColor.withAlphaComponent(0.36)
        } else {
            targetWidth = 4.5
            targetHeight = 140
            targetColor = NSColor.labelColor.withAlphaComponent(0.20)
        }

        let apply = {
            self.pillWidthConstraint?.constant = targetWidth
            self.pillHeightConstraint?.constant = targetHeight
            self.pillView.layer?.cornerRadius = targetWidth / 2
            self.pillView.layer?.backgroundColor = targetColor.cgColor
            self.layoutSubtreeIfNeeded()
        }

        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                ctx.allowsImplicitAnimation = true
                apply()
            }
        } else {
            apply()
        }
    }
}

private final class ShelfRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let insetRect = bounds.insetBy(dx: 6, dy: 1)
        let path = NSBezierPath(roundedRect: insetRect, xRadius: 8, yRadius: 8)
        if isEmphasized {
            NSColor.controlAccentColor.setFill()
        } else {
            NSColor.labelColor.withAlphaComponent(0.085).setFill()
        }
        path.fill()
    }

    override var isEmphasized: Bool {
        get { super.isEmphasized }
        set { super.isEmphasized = newValue }
    }
}

private final class ShelfCellView: NSTableCellView {
    let iconView = NSImageView()
    let titleLabel = NSTextField(labelWithString: "")
    let chevronView = NSImageView()
    private var displayedItemID: String?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.systemFont(ofSize: 13)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        chevronView.translatesAutoresizingMaskIntoConstraints = false
        chevronView.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
        chevronView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .medium)
        chevronView.contentTintColor = .tertiaryLabelColor
        chevronView.setContentHuggingPriority(.required, for: .horizontal)

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(chevronView)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: chevronView.leadingAnchor, constant: -8),

            chevronView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            chevronView.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevronView.widthAnchor.constraint(equalToConstant: 10),
        ])
    }

    func configure(item: ShelfFileItem, isSelected: Bool, isEmphasized: Bool) {
        if displayedItemID != item.id {
            displayedItemID = item.id
            iconView.image = item.icon
            titleLabel.stringValue = item.name
            chevronView.isHidden = !item.isDirectory
        }
        updateStyle(isSelected: isSelected, isEmphasized: isEmphasized)
    }

    func updateStyle(isSelected: Bool, isEmphasized: Bool) {
        if isSelected && isEmphasized {
            titleLabel.textColor = .white
            chevronView.contentTintColor = .white.withAlphaComponent(0.9)
        } else {
            titleLabel.textColor = .labelColor
            chevronView.contentTintColor = .tertiaryLabelColor
        }
    }
}

private final class ShelfTableView: NSTableView {
    var onHoverRow: ((Int) -> Void)?
    var onMouseExit: (() -> Void)?
    var onBuildContextMenu: ((Int) -> NSMenu?)?
    var onCommandClickRow: ((Int) -> Void)?
    private var trackingAreaRef: NSTrackingArea?
    private var lastHoveredRow: Int = -1

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        if row != lastHoveredRow {
            lastHoveredRow = row
            onHoverRow?(row)
        }
    }

    override func mouseExited(with event: NSEvent) {
        lastHoveredRow = -1
        onMouseExit?()
    }

    override func mouseDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == [.command] {
            let point = convert(event.locationInWindow, from: nil)
            let row = self.row(at: point)
            if row >= 0 {
                onCommandClickRow?(row)
                return
            }
        }
        super.mouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        guard row >= 0 else { return nil }
        if !selectedRowIndexes.contains(row) {
            selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        return onBuildContextMenu?(row)
    }
}

@MainActor
final class QuickShelfColumnView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, NSSharingServicePickerDelegate {
    let columnIndex: Int
    let isRootColumn: Bool
    var directoryURL: URL?
    var sortOrder: ShelfSortOrder = ShelfSortOrder()
    weak var delegate: QuickShelfColumnDelegate?

    var expandOnHover: Bool = true
    var hoverDelayMs: Int = 150

    private let scrollView = NSScrollView()
    private let tableView = ShelfTableView()
    private let dividerHandleView = ColumnDividerHandleView()
    private var widthConstraint: NSLayoutConstraint?
    private(set) var currentWidth: CGFloat
    private var resizeStartWidth: CGFloat = 0
    private var allItems: [ShelfFileItem] = []
    private var filteredItems: [ShelfFileItem] = []
    private var filterText: String = ""
    private var hoverWorkItem: DispatchWorkItem?
    private var isActiveColumn: Bool = false
    private var suppressSelectionNotification: Bool = false
    private var contextMenuItems: [ShelfFileItem] = []
    private var contextMenuAnchorRow: Int = -1

    init(columnIndex: Int, isRootColumn: Bool, width: CGFloat) {
        self.columnIndex = columnIndex
        self.isRootColumn = isRootColumn
        self.currentWidth = width
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 360))
        setupViews(width: width)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews(width: CGFloat) {
        translatesAutoresizingMaskIntoConstraints = false
        let wc = widthAnchor.constraint(equalToConstant: width)
        wc.isActive = true
        widthConstraint = wc

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ShelfCol"))
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)
        tableView.style = .plain
        tableView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        tableView.headerView = nil
        tableView.rowHeight = 30
        tableView.intercellSpacing = NSSize(width: 0, height: 2)
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .regular
        tableView.allowsMultipleSelection = !isRootColumn
        tableView.allowsEmptySelection = true
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(handleDoubleClick)
        tableView.setDraggingSourceOperationMask([.copy, .move, .link], forLocal: false)
        tableView.setDraggingSourceOperationMask([.copy, .move], forLocal: true)

        tableView.onHoverRow = { [weak self] row in
            self?.handleHover(row: row)
        }
        tableView.onMouseExit = { [weak self] in
            self?.hoverWorkItem?.cancel()
            self?.hoverWorkItem = nil
        }
        tableView.onCommandClickRow = { [weak self] row in
            guard let self, row >= 0, row < self.filteredItems.count else { return }
            NSWorkspace.shared.activateFileViewerSelecting([self.filteredItems[row].url])
        }
        tableView.onBuildContextMenu = { [weak self] row in
            self?.buildContextMenu(forRow: row)
        }

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = tableView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.contentInsets = NSEdgeInsets(top: 4, left: 0, bottom: 12, right: 0)

        dividerHandleView.onDragBegin = { [weak self] in
            guard let self else { return }
            self.hoverWorkItem?.cancel()
            self.hoverWorkItem = nil
            self.resizeStartWidth = self.currentWidth
            self.delegate?.columnDidBeginResize(self, atIndex: self.columnIndex)
        }
        dividerHandleView.onDragDelta = { [weak self] deltaX in
            guard let self else { return }
            self.delegate?.column(self, didResizeToWidth: self.resizeStartWidth + deltaX, atIndex: self.columnIndex)
        }
        dividerHandleView.onDragEnd = { [weak self] in
            guard let self else { return }
            self.delegate?.columnDidEndResize(self, atIndex: self.columnIndex)
        }
        dividerHandleView.onDoubleClick = { [weak self] in
            guard let self else { return }
            self.delegate?.columnDidRequestResetWidth(self, atIndex: self.columnIndex)
        }

        addSubview(scrollView)
        addSubview(dividerHandleView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),

            dividerHandleView.topAnchor.constraint(equalTo: topAnchor),
            dividerHandleView.bottomAnchor.constraint(equalTo: bottomAnchor),
            dividerHandleView.trailingAnchor.constraint(equalTo: trailingAnchor),
            dividerHandleView.widthAnchor.constraint(equalToConstant: 12),
        ])
    }

    override func layout() {
        super.layout()
        let contentWidth = max(1, scrollView.contentSize.width)
        if abs(tableView.frame.width - contentWidth) > 0.5 {
            var frame = tableView.frame
            frame.size.width = contentWidth
            tableView.frame = frame
        }
        tableView.sizeLastColumnToFit()
    }

    func setWidth(_ width: CGFloat) {
        currentWidth = width
        widthConstraint?.constant = width
        needsLayout = true
    }

    func setShowDivider(_ show: Bool) {
        dividerHandleView.isHidden = !show
        window?.invalidateCursorRects(for: dividerHandleView)
    }

    func setActive(_ active: Bool) {
        guard isActiveColumn != active else { return }
        isActiveColumn = active
        refreshVisibleCellStyles()
    }

    func setItems(_ items: [ShelfFileItem]) {
        allItems = items
        reloadFilteredItems()
    }

    func applySortOrder(_ order: ShelfSortOrder) {
        sortOrder = order
        allItems = ShelfFileItem.sort(allItems, by: order)
        reloadFilteredItems()
    }

    func applyFilter(_ query: String) {
        guard query != filterText else { return }
        filterText = query
        reloadFilteredItems()
        if !filteredItems.isEmpty && !query.isEmpty {
            selectRow(0, notify: false)
        }
    }

    private func reloadFilteredItems() {
        if filterText.isEmpty {
            filteredItems = allItems
        } else {
            let lower = filterText.lowercased()
            filteredItems = allItems.filter { $0.name.lowercased().contains(lower) }
        }
        tableView.reloadData()
    }

    func selectRow(_ row: Int, notify: Bool) {
        guard row >= 0 && row < filteredItems.count else { return }
        suppressSelectionNotification = true
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        suppressSelectionNotification = false
        tableView.scrollRowToVisible(row)
        refreshVisibleCellStyles()
        if notify {
            delegate?.column(self, didSelectItem: filteredItems[row], atIndex: columnIndex, byHover: false)
        }
    }

    func selectItem(withURL url: URL) {
        if let idx = filteredItems.firstIndex(where: { $0.url == url }) {
            selectRow(idx, notify: false)
        }
    }

    func moveSelection(delta: Int) {
        guard !filteredItems.isEmpty else { return }
        let current = tableView.selectedRow
        let next: Int
        if current == -1 {
            next = delta > 0 ? 0 : filteredItems.count - 1
        } else {
            next = max(0, min(filteredItems.count - 1, current + delta))
        }
        selectRow(next, notify: true)
    }

    var selectedItem: ShelfFileItem? {
        let row = tableView.selectedRow
        guard row >= 0 && row < filteredItems.count else { return nil }
        return filteredItems[row]
    }

    var selectedItems: [ShelfFileItem] {
        tableView.selectedRowIndexes.compactMap { idx in
            (idx >= 0 && idx < filteredItems.count) ? filteredItems[idx] : nil
        }
    }

    func copySelectedFilesToPasteboard() {
        let items = selectedItems
        guard !items.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(items.map { $0.url as NSURL })
    }

    func copySelectedPathsToPasteboard() {
        let items = selectedItems
        guard !items.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(items.map(\.url.path).joined(separator: "\n"), forType: .string)
    }

    // MARK: - Context Menu

    private func buildContextMenu(forRow row: Int) -> NSMenu? {
        guard row >= 0 && row < filteredItems.count else { return nil }
        let targets = selectedItems.isEmpty ? [filteredItems[row]] : selectedItems
        contextMenuItems = targets
        contextMenuAnchorRow = row

        let menu = NSMenu()
        menu.delegate = self

        let revealItem = NSMenuItem(title: "在访达中显示 (⌘ click)", action: #selector(menuRevealInFinder), keyEquivalent: "")
        revealItem.target = self
        menu.addItem(revealItem)

        let openItem = NSMenuItem(title: "打开", action: #selector(menuOpen), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let openWithItem = NSMenuItem(title: "打开方式", action: nil, keyEquivalent: "")
        openWithItem.submenu = buildOpenWithSubmenu(for: targets)
        menu.addItem(openWithItem)

        menu.addItem(.separator())

        let sortItem = NSMenuItem(title: "排序方式", action: nil, keyEquivalent: "")
        sortItem.submenu = buildSortSubmenu(current: sortOrder, isGlobal: false)
        menu.addItem(sortItem)

        let globalSortItem = NSMenuItem(title: "通用排序方式", action: nil, keyEquivalent: "")
        globalSortItem.submenu = buildSortSubmenu(current: ConfigStore.shared.config.quickShelf.sortOrder, isGlobal: true)
        menu.addItem(globalSortItem)

        menu.addItem(.separator())

        let copyItem = NSMenuItem(title: "复制", action: #selector(menuCopyFiles), keyEquivalent: "c")
        copyItem.keyEquivalentModifierMask = [.command]
        copyItem.target = self
        menu.addItem(copyItem)

        let copyPathItem = NSMenuItem(title: "复制地址", action: #selector(menuCopyPaths), keyEquivalent: "c")
        copyPathItem.keyEquivalentModifierMask = [.command, .option]
        copyPathItem.target = self
        menu.addItem(copyPathItem)

        menu.addItem(.separator())

        if delegate?.columnCanRemoveItemsFromList(self, atIndex: columnIndex) == true {
            let removeItem = NSMenuItem(title: "从当前列表移除", action: #selector(menuRemoveFromList), keyEquivalent: "")
            removeItem.target = self
            menu.addItem(removeItem)
        }

        let trashItem = NSMenuItem(title: "移入废纸篓", action: #selector(menuMoveToTrash), keyEquivalent: "")
        trashItem.target = self
        menu.addItem(trashItem)

        menu.addItem(.separator())

        let shareItem = NSMenuItem(title: "分享", action: #selector(menuShare), keyEquivalent: "")
        shareItem.target = self
        menu.addItem(shareItem)

        return menu
    }

    private func buildOpenWithSubmenu(for items: [ShelfFileItem]) -> NSMenu {
        let sub = NSMenu()
        guard let firstURL = items.first?.url else { return sub }
        let defaultApp = NSWorkspace.shared.urlForApplication(toOpen: firstURL)
        let appURLs = NSWorkspace.shared.urlsForApplications(toOpen: firstURL)

        // Put default app first and deduplicate
        var seen = Set<String>()
        var ordered: [URL] = []
        if let def = defaultApp {
            seen.insert(def.path)
            ordered.append(def)
        }
        for app in appURLs where !seen.contains(app.path) {
            seen.insert(app.path)
            ordered.append(app)
        }

        if ordered.isEmpty {
            let empty = NSMenuItem(title: "无可用应用", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            sub.addItem(empty)
            return sub
        }

        for (idx, appURL) in ordered.prefix(12).enumerated() {
            let appName = FileManager.default.displayName(atPath: appURL.path)
            let title = (idx == 0 && appURL == defaultApp) ? "\(appName)（默认）" : appName
            let mi = NSMenuItem(title: title, action: #selector(menuOpenWithApp(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = appURL
            let icon = NSWorkspace.shared.icon(forFile: appURL.path)
            icon.size = NSSize(width: 16, height: 16)
            mi.image = icon
            sub.addItem(mi)
            if idx == 0 && appURL == defaultApp && ordered.count > 1 {
                sub.addItem(.separator())
            }
        }
        return sub
    }

    private func buildSortSubmenu(current: ShelfSortOrder, isGlobal: Bool) -> NSMenu {
        let sub = NSMenu()
        for field in ShelfSortField.allCases {
            let mi = NSMenuItem(
                title: field.displayName,
                action: isGlobal ? #selector(menuGlobalSortField(_:)) : #selector(menuLocalSortField(_:)),
                keyEquivalent: ""
            )
            mi.target = self
            mi.representedObject = field.rawValue
            mi.state = (current.field == field) ? .on : .off
            sub.addItem(mi)
        }
        sub.addItem(.separator())

        let asc = NSMenuItem(
            title: "升序",
            action: isGlobal ? #selector(menuGlobalSortAsc) : #selector(menuLocalSortAsc),
            keyEquivalent: ""
        )
        asc.target = self
        asc.state = current.ascending ? .on : .off
        sub.addItem(asc)

        let desc = NSMenuItem(
            title: "降序",
            action: isGlobal ? #selector(menuGlobalSortDesc) : #selector(menuLocalSortDesc),
            keyEquivalent: ""
        )
        desc.target = self
        desc.state = !current.ascending ? .on : .off
        sub.addItem(desc)

        sub.addItem(.separator())

        let foldersFirst = NSMenuItem(
            title: "文件夹置顶",
            action: isGlobal ? #selector(menuGlobalToggleFoldersFirst) : #selector(menuLocalToggleFoldersFirst),
            keyEquivalent: ""
        )
        foldersFirst.target = self
        foldersFirst.state = current.foldersFirst ? .on : .off
        sub.addItem(foldersFirst)

        return sub
    }

    @objc private func menuRevealInFinder() {
        let urls = contextMenuItems.map(\.url)
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    @objc private func menuOpen() {
        for item in contextMenuItems {
            NSWorkspace.shared.open(item.url)
        }
    }

    @objc private func menuOpenWithApp(_ sender: NSMenuItem) {
        guard let appURL = sender.representedObject as? URL else { return }
        let urls = contextMenuItems.map(\.url)
        guard !urls.isEmpty else { return }
        let config = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open(urls, withApplicationAt: appURL, configuration: config)
    }

    @objc private func menuLocalSortField(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let field = ShelfSortField(rawValue: raw) else { return }
        var order = sortOrder
        order.field = field
        applySortOrder(order)
    }

    @objc private func menuLocalSortAsc() {
        var order = sortOrder
        order.ascending = true
        applySortOrder(order)
    }

    @objc private func menuLocalSortDesc() {
        var order = sortOrder
        order.ascending = false
        applySortOrder(order)
    }

    @objc private func menuLocalToggleFoldersFirst() {
        var order = sortOrder
        order.foldersFirst.toggle()
        applySortOrder(order)
    }

    @objc private func menuGlobalSortField(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let field = ShelfSortField(rawValue: raw) else { return }
        var order = ConfigStore.shared.config.quickShelf.sortOrder
        order.field = field
        delegate?.column(self, didChangeGlobalSortOrder: order)
    }

    @objc private func menuGlobalSortAsc() {
        var order = ConfigStore.shared.config.quickShelf.sortOrder
        order.ascending = true
        delegate?.column(self, didChangeGlobalSortOrder: order)
    }

    @objc private func menuGlobalSortDesc() {
        var order = ConfigStore.shared.config.quickShelf.sortOrder
        order.ascending = false
        delegate?.column(self, didChangeGlobalSortOrder: order)
    }

    @objc private func menuGlobalToggleFoldersFirst() {
        var order = ConfigStore.shared.config.quickShelf.sortOrder
        order.foldersFirst.toggle()
        delegate?.column(self, didChangeGlobalSortOrder: order)
    }

    @objc private func menuCopyFiles() {
        let urls = contextMenuItems.map { $0.url as NSURL }
        guard !urls.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(urls)
    }

    @objc private func menuCopyPaths() {
        let paths = contextMenuItems.map(\.url.path).joined(separator: "\n")
        guard !paths.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(paths, forType: .string)
    }

    @objc private func menuRemoveFromList() {
        guard !contextMenuItems.isEmpty else { return }
        delegate?.column(self, didRequestRemoveItems: contextMenuItems, atIndex: columnIndex)
    }

    @objc private func menuMoveToTrash() {
        let items = contextMenuItems
        let urls = items.map(\.url)
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.recycle(urls) { [weak self] _, _ in
            Task { @MainActor in
                guard let self else { return }
                self.delegate?.column(self, didTrashItems: items, atIndex: self.columnIndex)
            }
        }
    }

    @objc private func menuShare() {
        let urls = contextMenuItems.map(\.url)
        guard !urls.isEmpty else { return }
        let rect = contextMenuAnchorRow >= 0
            ? tableView.rect(ofRow: contextMenuAnchorRow)
            : NSRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1)
        let picker = NSSharingServicePicker(items: urls)
        picker.delegate = self
        delegate?.columnWillOpenContextMenu(self)
        picker.show(relativeTo: rect, of: tableView, preferredEdge: .maxX)
    }

    // MARK: - NSMenuDelegate & NSSharingServicePickerDelegate

    func menuWillOpen(_ menu: NSMenu) {
        hoverWorkItem?.cancel()
        delegate?.columnWillOpenContextMenu(self)
    }

    func menuDidClose(_ menu: NSMenu) {
        delegate?.columnDidCloseContextMenu(self)
    }

    nonisolated func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        Task { @MainActor in
            self.delegate?.columnDidCloseContextMenu(self)
        }
    }

    // MARK: - Hover & Double Click

    private func handleHover(row: Int) {
        hoverWorkItem?.cancel()
        hoverWorkItem = nil

        guard expandOnHover, row >= 0, row < filteredItems.count else { return }
        let item = filteredItems[row]
        guard item.isDirectory else { return }

        let delay = max(30, hoverDelayMs)
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let flags = NSEvent.modifierFlags
            if flags.contains(.command) || flags.contains(.shift) { return }
            self.suppressSelectionNotification = true
            self.tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            self.suppressSelectionNotification = false
            self.refreshVisibleCellStyles()
            self.delegate?.column(self, didSelectItem: item, atIndex: self.columnIndex, byHover: true)
        }
        hoverWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay), execute: work)
    }

    @objc private func handleDoubleClick() {
        let row = tableView.clickedRow
        guard row >= 0 && row < filteredItems.count else { return }
        delegate?.column(self, didDoubleClickItem: filteredItems[row], atIndex: columnIndex)
    }

    private func refreshVisibleCellStyles() {
        let selected = tableView.selectedRowIndexes
        let visibleRange = tableView.rows(in: tableView.visibleRect)
        guard visibleRange.length > 0 else { return }
        let upperBound = min(filteredItems.count, visibleRange.location + visibleRange.length)
        for row in visibleRange.location..<upperBound {
            if let rowView = tableView.rowView(atRow: row, makeIfNecessary: false) as? ShelfRowView {
                if rowView.isEmphasized != isActiveColumn {
                    rowView.isEmphasized = isActiveColumn
                    rowView.needsDisplay = true
                }
            }
            if let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? ShelfCellView {
                cell.updateStyle(
                    isSelected: selected.contains(row),
                    isEmphasized: isActiveColumn
                )
            }
        }
    }

    // MARK: - NSTableViewDataSource

    func numberOfRows(in tableView: NSTableView) -> Int {
        filteredItems.count
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard row >= 0 && row < filteredItems.count else { return nil }
        return filteredItems[row].url as NSURL
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
        hoverWorkItem?.cancel()
        delegate?.columnDidBeginDrag(self)
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        delegate?.columnDidEndDrag(self, operation: operation)
    }

    // MARK: - NSTableViewDelegate

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = ShelfRowView()
        rowView.isEmphasized = isActiveColumn
        return rowView
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("ShelfCell")
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? ShelfCellView) ?? {
            let v = ShelfCellView()
            v.identifier = id
            return v
        }()
        let item = filteredItems[row]
        let isSelected = tableView.selectedRowIndexes.contains(row)
        cell.configure(item: item, isSelected: isSelected, isEmphasized: isActiveColumn)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !suppressSelectionNotification else { return }
        delegate?.columnDidBecomeActive(self, atIndex: columnIndex)
        refreshVisibleCellStyles()

        if tableView.selectedRowIndexes.count == 1, let item = selectedItem {
            delegate?.column(self, didSelectItem: item, atIndex: columnIndex, byHover: false)
        }
    }
}
