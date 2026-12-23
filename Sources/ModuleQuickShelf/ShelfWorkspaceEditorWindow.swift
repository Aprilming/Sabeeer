import AppKit
import MacSaberCore
import MacSaberShared
import SwiftUI
import UniformTypeIdentifiers

@MainActor
public final class ShelfWorkspaceEditorWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var onCloseCallback: (() -> Void)?

    public func present(
        editing workspaceID: UUID? = nil,
        onSaved: @escaping (UUID) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.onCloseCallback = onClose

        if let existing = window {
            existing.close()
            window = nil
        }

        let editorView = ShelfWorkspaceEditorView(
            initialWorkspaceID: workspaceID,
            onSave: { [weak self] savedID in
                onSaved(savedID)
                self?.window?.close()
            },
            onCancel: { [weak self] in
                self?.window?.close()
            }
        )

        let hosting = NSHostingController(rootView: editorView.sabeeerDisableFocusRing())
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 640),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "工作空间"
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        win.level = .floating
        win.contentViewController = hosting
        win.delegate = self
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        win.sabeeerClearInitialFocus()
        self.window = win
    }

    public func windowWillClose(_ notification: Notification) {
        let cb = onCloseCallback
        onCloseCallback = nil
        DispatchQueue.main.async { [weak self] in
            self?.window = nil
            cb?()
        }
    }
}

private enum ShelfSymbolCatalog {
    static let symbols: [String] = [
        // Folders & Files
        "folder.fill", "folder", "folder.badge.person.crop", "folder.badge.gearshape",
        "folder.badge.plus", "tray.fill", "tray.2.fill", "archivebox.fill",
        "doc.fill", "doc.text.fill", "doc.on.doc.fill", "book.fill",
        "books.vertical.fill", "newspaper.fill", "note.text", "list.bullet.rectangle.fill",
        "paperclip", "link", "bookmark.fill", "tag.fill",
        // Work & Dev
        "terminal.fill", "chevron.left.forwardslash.chevron.right", "hammer.fill", "wrench.and.screwdriver.fill",
        "cpu.fill", "memorychip.fill", "server.rack", "externaldrive.fill",
        "internaldrive.fill", "opticaldiscdrive.fill", "network", "globe",
        "antenna.radiowaves.left.and.right", "wifi", "lock.fill", "key.fill",
        "shield.fill", "checkmark.shield.fill", "ladybug.fill", "gearshape.fill",
        // Workspace & UI
        "square.grid.2x2.fill", "rectangle.stack.fill", "sidebar.left", "macwindow",
        "desktopcomputer", "laptopcomputer", "display", "iphone",
        "ipad", "applewatch", "airpods", "headphones",
        "keyboard.fill", "computermouse.fill", "printer.fill", "scanner.fill",
        // Productivity & People
        "person.fill", "person.2.fill", "person.3.fill", "briefcase.fill",
        "building.2.fill", "house.fill", "calendar", "clock.fill",
        "alarm.fill", "timer", "bell.fill", "envelope.fill",
        "paperplane.fill", "bubble.left.and.bubble.right.fill", "phone.fill", "video.fill",
        // Media & Creative
        "photo.fill", "photo.on.rectangle.angled", "camera.fill", "film.fill",
        "music.note", "music.note.list", "mic.fill", "paintbrush.fill",
        "pencil.tip", "highlighter", "eyedropper", "scissors",
        "wand.and.stars", "sparkles", "cube.fill", "shippingbox.fill",
        // Cloud & Transfer
        "icloud.fill", "icloud.and.arrow.down.fill", "icloud.and.arrow.up.fill", "arrow.down.circle.fill",
        "arrow.up.circle.fill", "arrow.triangle.2.circlepath", "square.and.arrow.up.fill", "square.and.arrow.down.fill",
        // Places & Travel & Misc
        "airplane", "car.fill", "bicycle", "tram.fill",
        "map.fill", "location.fill", "compass.drawing", "flag.fill",
        "star.fill", "heart.fill", "bolt.fill", "flame.fill",
        "leaf.fill", "sun.max.fill", "moon.fill", "cloud.fill",
        "drop.fill", "snowflake", "pawprint.fill", "cup.and.saucer.fill",
        "cart.fill", "creditcard.fill", "gift.fill", "gamecontroller.fill",
        "graduationcap.fill", "lightbulb.fill", "magnifyingglass", "qrcode",
        "chart.bar.fill", "chart.pie.fill", "waveform.path.ecg", "atom",
        "a.square.fill", "b.square.fill", "c.square.fill", "d.square.fill",
        "m.square.fill", "p.square.fill", "s.square.fill", "w.square.fill",
    ]
}

public struct ShelfWorkspaceEditorView: View {
    @ObservedObject private var store = ConfigStore.shared

    let initialWorkspaceID: UUID?
    let onSave: (UUID) -> Void
    let onCancel: () -> Void

    @State private var editingID: UUID?
    @State private var name: String = ""
    @State private var symbolName: String = "folder.fill"
    @State private var symbolSearch: String = ""
    @State private var mode: ShelfWorkspaceMode = .customFolders
    @State private var customFolders: [ShelfFolderItem] = []
    @State private var selectedFolderID: UUID?
    @State private var draggingFolderID: UUID?
    @State private var rootFolderPath: String = ""

    public init(
        initialWorkspaceID: UUID? = nil,
        onSave: @escaping (UUID) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.initialWorkspaceID = initialWorkspaceID
        self.onSave = onSave
        self.onCancel = onCancel
    }

    private var filteredSymbols: [String] {
        let q = symbolSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty {
            return ShelfSymbolCatalog.symbols
        }
        var matches = ShelfSymbolCatalog.symbols.filter { $0.lowercased().contains(q) }
        // Allow entering any exact macOS SF Symbol name directly
        if !matches.contains(q), NSImage(systemSymbolName: q, accessibilityDescription: nil) != nil {
            matches.insert(q, at: 0)
        }
        return matches
    }

    private var subfolderPreviewItems: [ShelfFileItem] {
        guard !rootFolderPath.isEmpty else { return [] }
        let url = URL(fileURLWithPath: rootFolderPath)
        return ShelfFileItem.loadContents(
            of: url,
            showHidden: store.config.quickShelf.showHiddenFiles,
            sortOrder: store.config.quickShelf.sortOrder
        )
    }

    private var canSave: Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        switch mode {
        case .customFolders:
            return !customFolders.isEmpty
        case .subfolders:
            return !rootFolderPath.isEmpty
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("工作空间")
                .font(.headline)
                .padding(.top, 4)

            // Name
            VStack(alignment: .leading, spacing: 6) {
                Text("名称")
                    .font(.subheadline.weight(.medium))
                TextField("工作空间名称", text: $name)
                    .textFieldStyle(.roundedBorder)
            }

            // Icon Picker
            VStack(alignment: .leading, spacing: 6) {
                Text("图标")
                    .font(.subheadline.weight(.medium))

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("搜索图标（如 folder, code, star, cloud）", text: $symbolSearch)
                        .textFieldStyle(.plain)
                    if !symbolSearch.isEmpty {
                        Button {
                            symbolSearch = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(Color(nsColor: .textBackgroundColor))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7)
                                .stroke(Color(nsColor: .separatorColor), lineWidth: 0.8)
                        )
                )

                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 12), spacing: 6) {
                        ForEach(filteredSymbols, id: \.self) { sym in
                            Button {
                                symbolName = sym
                            } label: {
                                Image(systemName: sym)
                                    .font(.system(size: 14))
                                    .frame(width: 32, height: 30)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6)
                                            .fill(symbolName == sym ? Color.accentColor.opacity(0.18) : Color.clear)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6)
                                            .stroke(symbolName == sym ? Color.accentColor : Color.clear, lineWidth: 1.2)
                                    )
                                    .foregroundStyle(symbolName == sym ? Color.accentColor : Color.primary)
                            }
                            .buttonStyle(.plain)
                            .help(sym)
                        }
                    }
                    .padding(8)
                }
                .frame(height: 112)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(nsColor: .controlBackgroundColor).opacity(0.6))
                )
            }

            Divider()

            // Folder Mode & Selection
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("文件夹")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Picker("", selection: $mode) {
                        Text("子文件夹").tag(ShelfWorkspaceMode.subfolders)
                        Text("文件夹").tag(ShelfWorkspaceMode.customFolders)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 170)
                    Spacer()
                }

                if mode == .customFolders {
                    customFoldersSection
                } else {
                    subfoldersSection
                }
            }

            // Existing workspaces strip
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("添加或编辑")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    if editingID != nil {
                        Button("新建工作空间") {
                            resetForNewWorkspace()
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(store.config.quickShelf.workspaces) { ws in
                            HStack(spacing: 5) {
                                Image(systemName: ws.symbolName)
                                    .font(.system(size: 11))
                                Text(ws.name)
                                    .font(.system(size: 12, weight: .medium))
                                if store.config.quickShelf.workspaces.count > 1 {
                                    Button {
                                        deleteWorkspace(ws.id)
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 9, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                Capsule()
                                    .fill(editingID == ws.id ? Color.accentColor.opacity(0.18) : Color(nsColor: .controlBackgroundColor))
                            )
                            .overlay(
                                Capsule()
                                    .stroke(editingID == ws.id ? Color.accentColor : Color.clear, lineWidth: 1)
                            )
                            .onTapGesture {
                                loadWorkspace(ws)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            Spacer(minLength: 4)

            // Bottom buttons
            HStack {
                Spacer()
                Button("取消") {
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)

                Button(editingID == nil ? "添加" : "更新") {
                    saveWorkspace()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canSave)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 640)
        .onAppear {
            if let id = initialWorkspaceID,
               let ws = store.config.quickShelf.workspaces.first(where: { $0.id == id }) {
                loadWorkspace(ws)
            } else {
                resetForNewWorkspace()
            }
        }
    }

    private var customFoldersSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                if customFolders.isEmpty {
                    Text("点击右下角「+」添加文件夹或文件")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 88, alignment: .center)
                        .padding(.horizontal, 16)
                } else {
                    HStack(spacing: 14) {
                        ForEach(customFolders) { folder in
                            VStack(spacing: 4) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: folder.path))
                                    .resizable()
                                    .frame(width: 44, height: 44)
                                Text(folder.displayName)
                                    .font(.caption)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .frame(width: 72)
                            }
                            .padding(6)
                            .background(
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(selectedFolderID == folder.id ? Color.accentColor.opacity(0.18) : Color.clear)
                            )
                            .opacity(draggingFolderID == folder.id ? 0.45 : 1.0)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                selectedFolderID = folder.id
                            }
                            .onDrag {
                                draggingFolderID = folder.id
                                selectedFolderID = folder.id
                                return NSItemProvider(object: folder.id.uuidString as NSString)
                            }
                            .onDrop(
                                of: [UTType.text],
                                delegate: ShelfFolderDropDelegate(
                                    targetID: folder.id,
                                    draggingID: $draggingFolderID,
                                    folders: $customFolders
                                )
                            )
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .onHover { _ in
                        if draggingFolderID != nil && NSEvent.pressedMouseButtons == 0 {
                            draggingFolderID = nil
                        }
                    }
                }
            }
            .frame(height: 92)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.6))
            )
            .onDrop(of: [UTType.text], isTargeted: nil) { _ in
                draggingFolderID = nil
                return true
            }

            HStack {
                Spacer()
                Text("选择文件夹或文件 →")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button {
                    if let sel = selectedFolderID {
                        customFolders.removeAll { $0.id == sel }
                        selectedFolderID = nil
                    }
                } label: {
                    Image(systemName: "minus")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .disabled(selectedFolderID == nil)

                Button {
                    pickCustomItems()
                } label: {
                    Image(systemName: "plus")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
            }

            Text("在此模式下，您选择的每个文件或文件夹都会显示，支持拖动排序。只引用不会复制或移动原文件。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var subfoldersSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(rootFolderPath.isEmpty ? "未选择父文件夹" : rootFolderPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
            }

            ScrollView(.horizontal, showsIndicators: false) {
                let items = subfolderPreviewItems
                if rootFolderPath.isEmpty {
                    Text("点击右下角「+」选择一个文件夹，自动展示其下所有内容")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 88, alignment: .center)
                        .padding(.horizontal, 16)
                } else if items.isEmpty {
                    Text("该文件夹为空")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 88, alignment: .center)
                        .padding(.horizontal, 16)
                } else {
                    HStack(spacing: 14) {
                        ForEach(items.prefix(20)) { item in
                            VStack(spacing: 4) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path))
                                    .resizable()
                                    .frame(width: 44, height: 44)
                                Text(item.name)
                                    .font(.caption)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .frame(width: 72)
                            }
                            .padding(6)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            }
            .frame(height: 92)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.6))
            )

            HStack {
                Spacer()
                Text("点击此处选择文件夹 →")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button {
                    pickRootFolder()
                } label: {
                    Image(systemName: "plus")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
            }

            Text("在此模式下，例如选择桌面或下载文件夹时，会直接显示其中包含的所有文件和文件夹，新增内容自动出现。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func loadWorkspace(_ ws: ShelfWorkspace) {
        editingID = ws.id
        name = ws.name
        symbolName = ws.symbolName
        mode = ws.mode
        customFolders = ws.folders
        rootFolderPath = ws.rootFolderPath
        selectedFolderID = nil
    }

    private func resetForNewWorkspace() {
        editingID = nil
        name = ""
        symbolName = "folder.fill"
        mode = .customFolders
        customFolders = []
        rootFolderPath = ""
        selectedFolderID = nil
    }

    private func pickCustomItems() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "选择"
        if panel.runModal() == .OK {
            for url in panel.urls {
                let path = url.path
                if !customFolders.contains(where: { $0.path == path }) {
                    customFolders.append(ShelfFolderItem(alias: url.lastPathComponent, path: path))
                }
            }
            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let first = panel.urls.first {
                name = first.lastPathComponent
            }
        }
    }

    private func pickRootFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择文件夹"
        if panel.runModal() == .OK, let url = panel.url {
            rootFolderPath = url.path
            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                name = url.lastPathComponent
            }
        }
    }

    private func deleteWorkspace(_ id: UUID) {
        guard store.config.quickShelf.workspaces.count > 1 else { return }
        store.config.quickShelf.workspaces.removeAll { $0.id == id }
        if store.config.quickShelf.activeWorkspaceID == id {
            store.config.quickShelf.activeWorkspaceID = store.config.quickShelf.workspaces.first?.id
        }
        if editingID == id {
            if let first = store.config.quickShelf.workspaces.first {
                loadWorkspace(first)
            } else {
                resetForNewWorkspace()
            }
        }
    }

    private func saveWorkspace() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let id = editingID,
           let idx = store.config.quickShelf.workspaces.firstIndex(where: { $0.id == id }) {
            store.config.quickShelf.workspaces[idx].name = trimmed
            store.config.quickShelf.workspaces[idx].symbolName = symbolName
            store.config.quickShelf.workspaces[idx].mode = mode
            store.config.quickShelf.workspaces[idx].folders = customFolders
            store.config.quickShelf.workspaces[idx].rootFolderPath = rootFolderPath
            store.config.quickShelf.activeWorkspaceID = id
            onSave(id)
        } else {
            let newWS = ShelfWorkspace(
                name: trimmed,
                symbolName: symbolName,
                mode: mode,
                folders: customFolders,
                rootFolderPath: rootFolderPath
            )
            store.config.quickShelf.workspaces.append(newWS)
            store.config.quickShelf.activeWorkspaceID = newWS.id
            onSave(newWS.id)
        }
    }
}

private struct ShelfFolderDropDelegate: DropDelegate {
    let targetID: UUID
    @Binding var draggingID: UUID?
    @Binding var folders: [ShelfFolderItem]

    func dropEntered(info: DropInfo) {
        guard let dragging = draggingID,
              dragging != targetID,
              let fromIndex = folders.firstIndex(where: { $0.id == dragging }),
              let toIndex = folders.firstIndex(where: { $0.id == targetID })
        else { return }
        withAnimation(.easeInOut(duration: 0.15)) {
            folders.move(
                fromOffsets: IndexSet(integer: fromIndex),
                toOffset: toIndex > fromIndex ? toIndex + 1 : toIndex
            )
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingID = nil
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
}
