import AppKit
import Foundation
import MacSaberCore
import MacSaberShared

private final class FloatingShelfPanel: NSPanel {
    var onKeyDown: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        if onKeyDown?(event) == true {
            return
        }
        super.keyDown(with: event)
    }
}

private final class WorkspacePillView: NSView {
    let workspaceID: UUID
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private var isActivePill: Bool = false
    private var isHovered: Bool = false
    private var trackingAreaRef: NSTrackingArea?

    var onSelect: (() -> Void)?
    var onEdit: (() -> Void)?

    init(workspace: ShelfWorkspace, isActive: Bool) {
        self.workspaceID = workspace.id
        self.isActivePill = isActive
        super.init(frame: .zero)
        setup(workspace: workspace)
        updateAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup(workspace: ShelfWorkspace) {
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 10

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.image = NSImage(systemSymbolName: workspace.symbolName, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil)
        iconView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.stringValue = workspace.name
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail

        addSubview(iconView)
        addSubview(titleLabel)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),

            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 15),
            iconView.heightAnchor.constraint(equalToConstant: 15),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -11),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 120),
        ])

        toolTip = "\(workspace.name)（右键编辑工作空间）"
    }

    private func updateAppearance() {
        if isActivePill {
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.085).cgColor
            iconView.contentTintColor = .labelColor
            titleLabel.textColor = .labelColor
        } else if isHovered {
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.045).cgColor
            iconView.contentTintColor = .labelColor
            titleLabel.textColor = .labelColor
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
            iconView.contentTintColor = .secondaryLabelColor
            titleLabel.textColor = .secondaryLabelColor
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

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onEdit?()
        } else {
            onSelect?()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onEdit?()
    }
}

@MainActor
public final class QuickShelfPanelController: NSObject, QuickShelfColumnDelegate {
    private var panel: FloatingShelfPanel?
    private let visualEffectView = NSVisualEffectView()
    private let headerBar = NSView()
    private let workspaceScrollView = NSScrollView()
    private let workspaceStackView = NSStackView()
    private let filterPill = NSView()
    private let filterIcon = NSImageView()
    private let filterLabel = NSTextField(labelWithString: "")
    private let addWorkspaceButton = NSButton()
    private let horizontalScrollView = NSScrollView()
    private let columnsStackView = NSStackView()
    private let footerBar = NSView()
    private let hiddenFilesButton = NSButton()
    private let pinButton = NSButton()

    private let workspaceEditorController = ShelfWorkspaceEditorWindowController()

    private var columns: [QuickShelfColumnView] = []
    private var columnWidths: [CGFloat] = []
    private var activeColumnIndex: Int = 0
    private var filterText: String = ""
    private var isDragging = false
    private var isResizingColumn = false
    private var isPinned = false
    private var isModalOpen = false
    private var isContextMenuOpen = false

    private var globalMouseMonitor: Any?
    private var spaceObserver: Any?
    private var appActivateObserver: Any?
    private var resignKeyObserver: Any?

    private let defaultRootColumnWidth: CGFloat = 172
    private let defaultChildColumnWidth: CGFloat = 236
    private let minRootColumnWidth: CGFloat = 110
    private let minChildColumnWidth: CGFloat = 130
    private let maxColumnWidth: CGFloat = 520
    private let panelHeight: CGFloat = 432
    private let headerBarHeight: CGFloat = 54
    private let footerBarHeight: CGFloat = 34

    public var isVisible: Bool {
        panel?.isVisible ?? false
    }

    public override init() {
        super.init()
        loadStoredColumnWidths()
        setupPanel()
    }

    private func setupPanel() {
        let p = FloatingShelfPanel(
            contentRect: NSRect(x: 0, y: 0, width: defaultRootColumnWidth + 2 * defaultChildColumnWidth, height: panelHeight),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .popUpMenu
        p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        p.hidesOnDeactivate = false

        p.onKeyDown = { [weak self] event in
            self?.handleKeyDown(event) ?? false
        }

        visualEffectView.material = .hudWindow
        visualEffectView.blendingMode = .behindWindow
        visualEffectView.state = .active
        visualEffectView.maskImage = Self.makeRoundedMaskImage(cornerRadius: 16)
        visualEffectView.wantsLayer = true
        visualEffectView.layer?.cornerRadius = 16
        visualEffectView.layer?.masksToBounds = true
        visualEffectView.layer?.borderWidth = 0.5
        visualEffectView.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.38).cgColor

        p.contentView = visualEffectView

        // Header bar (top) - workspace pills + optional filter pill + add workspace button
        headerBar.translatesAutoresizingMaskIntoConstraints = false

        workspaceStackView.translatesAutoresizingMaskIntoConstraints = false
        workspaceStackView.orientation = .horizontal
        workspaceStackView.alignment = .centerY
        workspaceStackView.spacing = 6

        workspaceScrollView.translatesAutoresizingMaskIntoConstraints = false
        workspaceScrollView.documentView = workspaceStackView
        workspaceScrollView.drawsBackground = false
        workspaceScrollView.hasHorizontalScroller = false
        workspaceScrollView.hasVerticalScroller = false
        workspaceScrollView.borderType = .noBorder

        filterPill.translatesAutoresizingMaskIntoConstraints = false
        filterPill.wantsLayer = true
        filterPill.layer?.cornerRadius = 9
        filterPill.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.14).cgColor
        filterPill.isHidden = true

        filterIcon.translatesAutoresizingMaskIntoConstraints = false
        filterIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        filterIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        filterIcon.contentTintColor = .controlAccentColor

        filterLabel.translatesAutoresizingMaskIntoConstraints = false
        filterLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        filterLabel.textColor = .controlAccentColor
        filterLabel.lineBreakMode = .byTruncatingTail

        filterPill.addSubview(filterIcon)
        filterPill.addSubview(filterLabel)

        addWorkspaceButton.translatesAutoresizingMaskIntoConstraints = false
        addWorkspaceButton.isBordered = false
        addWorkspaceButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "新建工作空间")
        addWorkspaceButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        addWorkspaceButton.contentTintColor = .secondaryLabelColor
        addWorkspaceButton.toolTip = "新建或编辑工作空间"
        addWorkspaceButton.target = self
        addWorkspaceButton.action = #selector(handleAddWorkspace)
        addWorkspaceButton.sabeeerDisableFocusRing()

        headerBar.addSubview(workspaceScrollView)
        headerBar.addSubview(filterPill)
        headerBar.addSubview(addWorkspaceButton)

        // Columns container inside horizontal scroll view
        columnsStackView.translatesAutoresizingMaskIntoConstraints = false
        columnsStackView.orientation = .horizontal
        columnsStackView.alignment = .top
        columnsStackView.spacing = 0

        horizontalScrollView.translatesAutoresizingMaskIntoConstraints = false
        horizontalScrollView.documentView = columnsStackView
        horizontalScrollView.drawsBackground = false
        horizontalScrollView.hasHorizontalScroller = true
        horizontalScrollView.hasVerticalScroller = false
        horizontalScrollView.autohidesScrollers = true
        horizontalScrollView.borderType = .noBorder

        // Footer bar (bottom-right subtle controls)
        footerBar.translatesAutoresizingMaskIntoConstraints = false

        hiddenFilesButton.translatesAutoresizingMaskIntoConstraints = false
        hiddenFilesButton.isBordered = false
        hiddenFilesButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        hiddenFilesButton.target = self
        hiddenFilesButton.action = #selector(handleToggleHiddenFiles)
        hiddenFilesButton.sabeeerDisableFocusRing()

        pinButton.translatesAutoresizingMaskIntoConstraints = false
        pinButton.isBordered = false
        pinButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        pinButton.target = self
        pinButton.action = #selector(handleTogglePin)
        pinButton.sabeeerDisableFocusRing()

        footerBar.addSubview(hiddenFilesButton)
        footerBar.addSubview(pinButton)

        visualEffectView.addSubview(headerBar)
        visualEffectView.addSubview(horizontalScrollView)
        visualEffectView.addSubview(footerBar)

        NSLayoutConstraint.activate([
            headerBar.topAnchor.constraint(equalTo: visualEffectView.topAnchor),
            headerBar.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            headerBar.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            headerBar.heightAnchor.constraint(equalToConstant: headerBarHeight),

            workspaceScrollView.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: 14),
            workspaceScrollView.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor, constant: 2),
            workspaceScrollView.heightAnchor.constraint(equalToConstant: 32),
            workspaceScrollView.trailingAnchor.constraint(lessThanOrEqualTo: filterPill.leadingAnchor, constant: -8),

            workspaceStackView.topAnchor.constraint(equalTo: workspaceScrollView.contentView.topAnchor),
            workspaceStackView.bottomAnchor.constraint(equalTo: workspaceScrollView.contentView.bottomAnchor),
            workspaceStackView.leadingAnchor.constraint(equalTo: workspaceScrollView.contentView.leadingAnchor),
            workspaceStackView.heightAnchor.constraint(equalTo: workspaceScrollView.heightAnchor),

            filterPill.trailingAnchor.constraint(equalTo: addWorkspaceButton.leadingAnchor, constant: -8),
            filterPill.centerYAnchor.constraint(equalTo: workspaceScrollView.centerYAnchor),
            filterPill.heightAnchor.constraint(equalToConstant: 26),

            filterIcon.leadingAnchor.constraint(equalTo: filterPill.leadingAnchor, constant: 8),
            filterIcon.centerYAnchor.constraint(equalTo: filterPill.centerYAnchor),
            filterIcon.widthAnchor.constraint(equalToConstant: 12),
            filterIcon.heightAnchor.constraint(equalToConstant: 12),

            filterLabel.leadingAnchor.constraint(equalTo: filterIcon.trailingAnchor, constant: 5),
            filterLabel.trailingAnchor.constraint(equalTo: filterPill.trailingAnchor, constant: -9),
            filterLabel.centerYAnchor.constraint(equalTo: filterPill.centerYAnchor),
            filterLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 120),

            addWorkspaceButton.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor, constant: -14),
            addWorkspaceButton.centerYAnchor.constraint(equalTo: workspaceScrollView.centerYAnchor),
            addWorkspaceButton.widthAnchor.constraint(equalToConstant: 26),
            addWorkspaceButton.heightAnchor.constraint(equalToConstant: 26),

            horizontalScrollView.topAnchor.constraint(equalTo: headerBar.bottomAnchor),
            horizontalScrollView.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            horizontalScrollView.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            horizontalScrollView.bottomAnchor.constraint(equalTo: footerBar.topAnchor),

            columnsStackView.topAnchor.constraint(equalTo: horizontalScrollView.contentView.topAnchor),
            columnsStackView.bottomAnchor.constraint(equalTo: horizontalScrollView.contentView.bottomAnchor),
            columnsStackView.leadingAnchor.constraint(equalTo: horizontalScrollView.contentView.leadingAnchor),
            columnsStackView.heightAnchor.constraint(equalTo: horizontalScrollView.heightAnchor),

            footerBar.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            footerBar.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            footerBar.bottomAnchor.constraint(equalTo: visualEffectView.bottomAnchor),
            footerBar.heightAnchor.constraint(equalToConstant: footerBarHeight),

            pinButton.trailingAnchor.constraint(equalTo: footerBar.trailingAnchor, constant: -14),
            pinButton.centerYAnchor.constraint(equalTo: footerBar.centerYAnchor),
            pinButton.widthAnchor.constraint(equalToConstant: 24),
            pinButton.heightAnchor.constraint(equalToConstant: 24),

            hiddenFilesButton.trailingAnchor.constraint(equalTo: pinButton.leadingAnchor, constant: -8),
            hiddenFilesButton.centerYAnchor.constraint(equalTo: footerBar.centerYAnchor),
            hiddenFilesButton.widthAnchor.constraint(equalToConstant: 24),
            hiddenFilesButton.heightAnchor.constraint(equalToConstant: 24),
        ])

        updateFooterButtonsUI()
        self.panel = p
    }

    public func toggleAtMouseLocation() {
        if isVisible {
            hide()
        } else {
            showAtMouseLocation()
        }
    }

    public func showAtMouseLocation() {
        guard let panel else { return }
        loadStoredColumnWidths()
        rebuildWorkspaceBar()
        rebuildRootColumn()
        clearFilter()
        updateFooterButtonsUI()

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let targetWidth = min(computedPanelWidth(), visibleFrame.width - 16)
        var originX = mouse.x - 24
        var originY = mouse.y - panelHeight + 16

        if originX + targetWidth > visibleFrame.maxX - 8 {
            originX = visibleFrame.maxX - targetWidth - 8
        }
        if originX < visibleFrame.minX + 8 {
            originX = visibleFrame.minX + 8
        }
        if originY < visibleFrame.minY + 8 {
            originY = visibleFrame.minY + 8
        }
        if originY + panelHeight > visibleFrame.maxY - 8 {
            originY = visibleFrame.maxY - panelHeight - 8
        }

        panel.setFrame(NSRect(x: originX, y: originY, width: targetWidth, height: panelHeight), display: true)
        panel.invalidateShadow()
        panel.makeKeyAndOrderFront(nil)
        startMonitors()
    }

    private static func makeRoundedMaskImage(cornerRadius: CGFloat) -> NSImage {
        let edge = cornerRadius * 2 + 2
        let size = NSSize(width: edge, height: edge)
        let img = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            return true
        }
        img.capInsets = NSEdgeInsets(top: cornerRadius, left: cornerRadius, bottom: cornerRadius, right: cornerRadius)
        img.resizingMode = .stretch
        return img
    }

    public func hide() {
        stopMonitors()
        panel?.orderOut(nil)
    }

    private func hideIfAllowed() {
        guard !isDragging, !isResizingColumn, !isPinned, !isModalOpen, !isContextMenuOpen else { return }
        hide()
    }

    public func openWorkspaceEditor(editing workspaceID: UUID? = nil) {
        isModalOpen = true
        workspaceEditorController.present(
            editing: workspaceID,
            onSaved: { [weak self] savedID in
                guard let self else { return }
                ConfigStore.shared.config.quickShelf.activeWorkspaceID = savedID
                self.rebuildWorkspaceBar()
                self.rebuildRootColumn()
            },
            onClose: { [weak self] in
                guard let self else { return }
                self.isModalOpen = false
                if self.isVisible {
                    self.rebuildWorkspaceBar()
                    self.rebuildRootColumn()
                    self.panel?.makeKeyAndOrderFront(nil)
                }
            }
        )
    }

    private func rebuildWorkspaceBar() {
        for view in workspaceStackView.arrangedSubviews {
            workspaceStackView.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        let cfg = ConfigStore.shared.config.quickShelf
        let activeID = cfg.currentWorkspace.id

        for ws in cfg.workspaces {
            let pill = WorkspacePillView(workspace: ws, isActive: ws.id == activeID)
            pill.onSelect = { [weak self] in
                guard let self else { return }
                if ConfigStore.shared.config.quickShelf.activeWorkspaceID != ws.id {
                    ConfigStore.shared.config.quickShelf.activeWorkspaceID = ws.id
                    self.clearFilter()
                    self.rebuildWorkspaceBar()
                    self.rebuildRootColumn()
                }
            }
            pill.onEdit = { [weak self] in
                self?.openWorkspaceEditor(editing: ws.id)
            }
            workspaceStackView.addArrangedSubview(pill)
        }
    }

    private func rebuildRootColumn() {
        for col in columns {
            columnsStackView.removeArrangedSubview(col)
            col.removeFromSuperview()
        }
        columns.removeAll()

        let cfg = ConfigStore.shared.config.quickShelf
        let ws = cfg.currentWorkspace
        let rootItems: [ShelfFileItem]
        let rootDirURL: URL?

        switch ws.mode {
        case .customFolders:
            rootDirURL = nil
            rootItems = ws.folders.map { folder in
                ShelfFileItem.from(url: URL(fileURLWithPath: folder.path), alias: folder.alias)
            }
        case .subfolders:
            if !ws.rootFolderPath.isEmpty {
                let url = URL(fileURLWithPath: ws.rootFolderPath)
                rootDirURL = url
                rootItems = ShelfFileItem.loadContents(
                    of: url,
                    showHidden: cfg.showHiddenFiles,
                    sortOrder: cfg.sortOrder
                )
            } else {
                rootDirURL = nil
                rootItems = []
            }
        }

        let rootCol = makeColumn(index: 0, isRoot: true, directoryURL: rootDirURL, items: rootItems)
        columns.append(rootCol)
        columnsStackView.addArrangedSubview(rootCol)
        setActiveColumn(0)

        // Auto-expand first root folder for immediate ergonomics
        if let first = rootItems.first, first.isDirectory {
            rootCol.selectRow(0, notify: false)
            expandDirectory(first.url, fromColumnIndex: 0)
            setActiveColumn(columns.count > 1 ? 1 : 0)
        }

        updateColumnDividers()
        updatePanelWidth(animated: false)
    }

    private func makeColumn(index: Int, isRoot: Bool, directoryURL: URL?, items: [ShelfFileItem]) -> QuickShelfColumnView {
        let cfg = ConfigStore.shared.config.quickShelf
        let col = QuickShelfColumnView(
            columnIndex: index,
            isRootColumn: isRoot,
            width: width(forColumn: index)
        )
        col.directoryURL = directoryURL
        col.sortOrder = cfg.sortOrder
        col.delegate = self
        col.expandOnHover = cfg.expandOnHover
        col.hoverDelayMs = cfg.hoverDelayMs
        col.setItems(items)
        col.heightAnchor.constraint(equalToConstant: panelHeight - headerBarHeight - footerBarHeight).isActive = true
        return col
    }

    private func expandDirectory(_ url: URL, fromColumnIndex index: Int) {
        if columns.count > index + 1, columns[index + 1].directoryURL == url {
            collapseColumnsAfter(index + 1)
            return
        }

        while columns.count > index + 1 {
            let removed = columns.removeLast()
            columnsStackView.removeArrangedSubview(removed)
            removed.removeFromSuperview()
        }

        let cfg = ConfigStore.shared.config.quickShelf
        let contents = ShelfFileItem.loadContents(
            of: url,
            showHidden: cfg.showHiddenFiles,
            sortOrder: cfg.sortOrder
        )
        let nextCol = makeColumn(index: index + 1, isRoot: false, directoryURL: url, items: contents)
        columns.append(nextCol)
        columnsStackView.addArrangedSubview(nextCol)

        updateColumnDividers()
        updatePanelWidth(animated: true)

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let docWidth = self.columnsStackView.fittingSize.width
            let clipWidth = self.horizontalScrollView.contentView.bounds.width
            if docWidth > clipWidth {
                self.horizontalScrollView.contentView.scroll(to: NSPoint(x: docWidth - clipWidth, y: 0))
                self.horizontalScrollView.reflectScrolledClipView(self.horizontalScrollView.contentView)
            }
        }
    }

    private func collapseColumnsAfter(_ index: Int) {
        guard columns.count > index + 1 else { return }
        while columns.count > index + 1 {
            let removed = columns.removeLast()
            columnsStackView.removeArrangedSubview(removed)
            removed.removeFromSuperview()
        }
        updateColumnDividers()
        updatePanelWidth(animated: true)
    }

    private func reloadColumn(at index: Int) {
        guard let col = columns[safe: index] else { return }
        if index == 0 {
            rebuildRootColumn()
            return
        }
        if let dirURL = col.directoryURL {
            let cfg = ConfigStore.shared.config.quickShelf
            let contents = ShelfFileItem.loadContents(
                of: dirURL,
                showHidden: cfg.showHiddenFiles,
                sortOrder: col.sortOrder
            )
            col.setItems(contents)
            collapseColumnsAfter(index)
        }
    }

    private func updateColumnDividers() {
        let minCols = 3
        for (idx, col) in columns.enumerated() {
            col.setShowDivider(idx < max(columns.count, minCols) - 1)
        }
    }

    private func setActiveColumn(_ index: Int) {
        let clamped = max(0, min(columns.count - 1, index))
        activeColumnIndex = clamped
        for (idx, col) in columns.enumerated() {
            col.setActive(idx == clamped)
        }
        updateFilterBarUI()
    }

    private func defaultWidth(forColumn index: Int) -> CGFloat {
        index == 0 ? defaultRootColumnWidth : defaultChildColumnWidth
    }

    private func minWidth(forColumn index: Int) -> CGFloat {
        index == 0 ? minRootColumnWidth : minChildColumnWidth
    }

    private func clampedWidth(_ width: CGFloat, forColumn index: Int) -> CGFloat {
        max(minWidth(forColumn: index), min(maxColumnWidth, width.rounded()))
    }

    private func width(forColumn index: Int) -> CGFloat {
        if index < columnWidths.count {
            return clampedWidth(columnWidths[index], forColumn: index)
        }
        return defaultWidth(forColumn: index)
    }

    private func setStoredWidth(_ width: CGFloat, forColumn index: Int) {
        while columnWidths.count <= index {
            columnWidths.append(defaultWidth(forColumn: columnWidths.count))
        }
        columnWidths[index] = clampedWidth(width, forColumn: index)
    }

    private func loadStoredColumnWidths() {
        let saved = ConfigStore.shared.config.quickShelf.columnWidths
        columnWidths = saved.enumerated().map { idx, val in
            clampedWidth(CGFloat(val), forColumn: idx)
        }
    }

    private func persistColumnWidths() {
        ConfigStore.shared.config.quickShelf.columnWidths = columnWidths.map { Double($0) }
    }

    private func computedPanelWidth() -> CGFloat {
        let maxCols = max(3, ConfigStore.shared.config.quickShelf.maxVisibleColumns)
        let visibleCols = min(max(columns.count, 3), maxCols)
        var total: CGFloat = 0
        for i in 0..<visibleCols {
            total += width(forColumn: i)
        }
        return total
    }

    private func updatePanelWidth(animated: Bool, allowOriginShift: Bool = true) {
        guard let panel else { return }
        var targetWidth = computedPanelWidth()
        var frame = panel.frame

        if let screen = panel.screen ?? NSScreen.main {
            let maxScreenWidth = screen.visibleFrame.width - 16
            targetWidth = min(targetWidth, maxScreenWidth)
            let maxX = screen.visibleFrame.maxX - 8
            if allowOriginShift {
                if frame.origin.x + targetWidth > maxX {
                    frame.origin.x = max(screen.visibleFrame.minX + 8, maxX - targetWidth)
                }
            } else {
                let availableRight = max(minRootColumnWidth + minChildColumnWidth, maxX - frame.origin.x)
                targetWidth = min(targetWidth, availableRight)
            }
        }
        guard abs(frame.width - targetWidth) > 0.5 || abs(frame.origin.x - panel.frame.origin.x) > 0.5 else { return }
        frame.size.width = targetWidth
        panel.setFrame(frame, display: true, animate: animated)
        panel.invalidateShadow()
    }

    private func clearFilter() {
        guard !filterText.isEmpty else { return }
        filterText = ""
        for col in columns {
            col.applyFilter("")
        }
        updateFilterBarUI()
    }

    private func updateFilterBarUI() {
        if filterText.isEmpty {
            filterPill.isHidden = true
            filterLabel.stringValue = ""
        } else {
            filterPill.isHidden = false
            filterLabel.stringValue = filterText
        }
    }

    private func updateFooterButtonsUI() {
        let showHidden = ConfigStore.shared.config.quickShelf.showHiddenFiles
        hiddenFilesButton.image = NSImage(
            systemSymbolName: showHidden ? "eye" : "eye.slash",
            accessibilityDescription: "切换隐藏文件"
        )
        hiddenFilesButton.contentTintColor = showHidden ? .controlAccentColor : .secondaryLabelColor
        hiddenFilesButton.toolTip = showHidden ? "已显示隐藏文件（点击隐藏）" : "隐藏文件中（点击显示）"

        pinButton.image = NSImage(
            systemSymbolName: isPinned ? "pin.fill" : "pin.slash",
            accessibilityDescription: "固定窗口"
        )
        pinButton.contentTintColor = isPinned ? .controlAccentColor : .secondaryLabelColor
        pinButton.toolTip = isPinned ? "已固定小窗（点击取消固定）" : "固定小窗（切桌面/失焦不自动隐藏）"
    }

    @objc private func handleAddWorkspace() {
        openWorkspaceEditor(editing: nil)
    }

    @objc private func handleToggleHiddenFiles() {
        ConfigStore.shared.config.quickShelf.showHiddenFiles.toggle()
        updateFooterButtonsUI()
        rebuildRootColumn()
    }

    @objc private func handleTogglePin() {
        isPinned.toggle()
        panel?.collectionBehavior = isPinned
            ? [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            : [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        updateFooterButtonsUI()
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // Cmd+C: copy files; Option+Cmd+C: copy paths
        if event.keyCode == 8, mods.contains(.command) {
            if mods.contains(.option) {
                columns[safe: activeColumnIndex]?.copySelectedPathsToPasteboard()
            } else {
                columns[safe: activeColumnIndex]?.copySelectedFilesToPasteboard()
            }
            return true
        }

        switch event.keyCode {
        case 53: // Escape
            if !filterText.isEmpty {
                clearFilter()
            } else {
                hide()
            }
            return true
        case 126: // Up
            columns[safe: activeColumnIndex]?.moveSelection(delta: -1)
            return true
        case 125: // Down
            columns[safe: activeColumnIndex]?.moveSelection(delta: 1)
            return true
        case 124: // Right
            if let col = columns[safe: activeColumnIndex], let item = col.selectedItem, item.isDirectory {
                expandDirectory(item.url, fromColumnIndex: activeColumnIndex)
                if activeColumnIndex + 1 < columns.count {
                    filterText = ""
                    setActiveColumn(activeColumnIndex + 1)
                    columns[safe: activeColumnIndex]?.selectRow(0, notify: false)
                }
            }
            return true
        case 123: // Left
            if activeColumnIndex > 0 {
                clearFilter()
                setActiveColumn(activeColumnIndex - 1)
            }
            return true
        case 36: // Return
            if let item = columns[safe: activeColumnIndex]?.selectedItem {
                if item.isDirectory {
                    expandDirectory(item.url, fromColumnIndex: activeColumnIndex)
                    setActiveColumn(min(activeColumnIndex + 1, columns.count - 1))
                } else {
                    NSWorkspace.shared.open(item.url)
                    hide()
                }
            }
            return true
        case 51: // Backspace
            if !filterText.isEmpty {
                filterText.removeLast()
                columns[safe: activeColumnIndex]?.applyFilter(filterText)
                updateFilterBarUI()
            }
            return true
        default:
            if mods.contains(.command) || mods.contains(.control) {
                return false
            }
            if let chars = event.characters, !chars.isEmpty {
                let scalar = chars.unicodeScalars.first!
                if !CharacterSet.controlCharacters.contains(scalar) {
                    filterText.append(chars)
                    columns[safe: activeColumnIndex]?.applyFilter(filterText)
                    updateFilterBarUI()
                    return true
                }
            }
            return false
        }
    }

    private func startMonitors() {
        stopMonitors()

        // 1. Click outside panel
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self, let panel = self.panel else { return }
                let loc = NSEvent.mouseLocation
                if !panel.frame.contains(loc) {
                    self.hideIfAllowed()
                }
            }
        }

        // 2. Active Space / Desktop switch
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.hideIfAllowed()
            }
        }

        // 3. Another application activated
        appActivateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let activated = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor in
                if activated != NSRunningApplication.current {
                    self?.hideIfAllowed()
                }
            }
        }

        // 4. Panel resigns key (loses focus)
        if let panel {
            resignKeyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: panel,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.hideIfAllowed()
                }
            }
        }
    }

    private func stopMonitors() {
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
        if let spaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver)
            self.spaceObserver = nil
        }
        if let appActivateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appActivateObserver)
            self.appActivateObserver = nil
        }
        if let resignKeyObserver {
            NotificationCenter.default.removeObserver(resignKeyObserver)
            self.resignKeyObserver = nil
        }
    }

    // MARK: - QuickShelfColumnDelegate

    func column(_ column: QuickShelfColumnView, didSelectItem item: ShelfFileItem, atIndex columnIndex: Int, byHover: Bool) {
        if !byHover {
            if activeColumnIndex != columnIndex {
                clearFilter()
            }
            setActiveColumn(columnIndex)
        }
        if item.isDirectory {
            expandDirectory(item.url, fromColumnIndex: columnIndex)
        } else if !byHover {
            collapseColumnsAfter(columnIndex)
        }
    }

    func column(_ column: QuickShelfColumnView, didDoubleClickItem item: ShelfFileItem, atIndex columnIndex: Int) {
        NSWorkspace.shared.open(item.url)
        hide()
    }

    func columnDidBeginDrag(_ column: QuickShelfColumnView) {
        isDragging = true
    }

    func columnDidEndDrag(_ column: QuickShelfColumnView, operation: NSDragOperation) {
        isDragging = false
        if ConfigStore.shared.config.quickShelf.hideAfterDrag && operation != [] {
            hide()
        }
    }

    func columnDidBecomeActive(_ column: QuickShelfColumnView, atIndex columnIndex: Int) {
        if activeColumnIndex != columnIndex {
            clearFilter()
            setActiveColumn(columnIndex)
        }
    }

    func columnWillOpenContextMenu(_ column: QuickShelfColumnView) {
        isContextMenuOpen = true
    }

    func columnDidCloseContextMenu(_ column: QuickShelfColumnView) {
        isContextMenuOpen = false
    }

    func columnCanRemoveItemsFromList(_ column: QuickShelfColumnView, atIndex columnIndex: Int) -> Bool {
        columnIndex == 0 && ConfigStore.shared.config.quickShelf.currentWorkspace.mode == .customFolders
    }

    func column(_ column: QuickShelfColumnView, didRequestRemoveItems items: [ShelfFileItem], atIndex columnIndex: Int) {
        guard columnIndex == 0 else { return }
        let wsID = ConfigStore.shared.config.quickShelf.currentWorkspace.id
        guard let idx = ConfigStore.shared.config.quickShelf.workspaces.firstIndex(where: { $0.id == wsID }) else { return }
        let pathsToRemove = Set(items.map(\.url.path))
        ConfigStore.shared.config.quickShelf.workspaces[idx].folders.removeAll { pathsToRemove.contains($0.path) }
        rebuildRootColumn()
    }

    func column(_ column: QuickShelfColumnView, didTrashItems items: [ShelfFileItem], atIndex columnIndex: Int) {
        // Also remove from custom workspace list if trashed from root custom column
        if columnIndex == 0 && ConfigStore.shared.config.quickShelf.currentWorkspace.mode == .customFolders {
            let wsID = ConfigStore.shared.config.quickShelf.currentWorkspace.id
            if let idx = ConfigStore.shared.config.quickShelf.workspaces.firstIndex(where: { $0.id == wsID }) {
                let paths = Set(items.map(\.url.path))
                ConfigStore.shared.config.quickShelf.workspaces[idx].folders.removeAll { paths.contains($0.path) }
            }
        }
        reloadColumn(at: columnIndex)
    }

    func column(_ column: QuickShelfColumnView, didChangeGlobalSortOrder order: ShelfSortOrder) {
        ConfigStore.shared.config.quickShelf.sortOrder = order
        for (idx, col) in columns.enumerated() {
            if idx == 0 && ConfigStore.shared.config.quickShelf.currentWorkspace.mode == .customFolders {
                continue
            }
            col.applySortOrder(order)
        }
    }

    func columnDidBeginResize(_ column: QuickShelfColumnView, atIndex columnIndex: Int) {
        isResizingColumn = true
    }

    func column(_ column: QuickShelfColumnView, didResizeToWidth width: CGFloat, atIndex columnIndex: Int) {
        let clamped = clampedWidth(width, forColumn: columnIndex)
        guard abs(column.currentWidth - clamped) > 0.5 else { return }
        setStoredWidth(clamped, forColumn: columnIndex)
        column.setWidth(clamped)
        columnsStackView.layoutSubtreeIfNeeded()
        updatePanelWidth(animated: false, allowOriginShift: false)
    }

    func columnDidEndResize(_ column: QuickShelfColumnView, atIndex columnIndex: Int) {
        isResizingColumn = false
        persistColumnWidths()
    }

    func columnDidRequestResetWidth(_ column: QuickShelfColumnView, atIndex columnIndex: Int) {
        let resetWidth = defaultWidth(forColumn: columnIndex)
        setStoredWidth(resetWidth, forColumn: columnIndex)
        column.setWidth(resetWidth)
        columnsStackView.layoutSubtreeIfNeeded()
        updatePanelWidth(animated: true, allowOriginShift: true)
        persistColumnWidths()
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
