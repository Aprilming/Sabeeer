import Foundation

public struct HotkeyConfig: Codable, Equatable, Hashable {
    public var keyCode: UInt32
    /// Carbon modifier flags: cmdKey=256, shiftKey=512, optionKey=2048, controlKey=4096
    public var modifiers: UInt32

    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// Default: Option + Command + Up Arrow (keyCode 126, optionKey 2048 | cmdKey 256)
    public static let defaultQuickShelf = HotkeyConfig(keyCode: 126, modifiers: 2048 | 256)
    /// Default: Shift + Command + V (keyCode 9, shiftKey 512 | cmdKey 256)
    public static let defaultClipboard = HotkeyConfig(keyCode: 9, modifiers: 512 | 256)
    /// Default: Option + Command + B (keyCode 11, optionKey 2048 | cmdKey 256)
    public static let defaultMenuBar = HotkeyConfig(keyCode: 11, modifiers: 2048 | 256)
    /// Default: Control + Command + A (keyCode 0, controlKey 4096 | cmdKey 256)
    public static let defaultScreenshot = HotkeyConfig(keyCode: 0, modifiers: 4096 | 256)
    /// Default: Command + Return (keyCode 36, cmdKey 256)
    public static let defaultLaunchpad = HotkeyConfig(keyCode: 36, modifiers: 256)
    /// Default: Command + Left Arrow (keyCode 123, cmdKey 256)
    public static let defaultLaunchpadPrevPage = HotkeyConfig(keyCode: 123, modifiers: 256)
    /// Default: Command + Right Arrow (keyCode 124, cmdKey 256)
    public static let defaultLaunchpadNextPage = HotkeyConfig(keyCode: 124, modifiers: 256)

    public var displayString: String {
        var parts: [String] = []
        if (modifiers & 4096) != 0 { parts.append("⌃") }
        if (modifiers & 2048) != 0 { parts.append("⌥") }
        if (modifiers & 512) != 0 { parts.append("⇧") }
        if (modifiers & 256) != 0 { parts.append("⌘") }
        parts.append(Self.keyCodeToString(keyCode))
        return parts.joined()
    }

    public static func keyCodeToString(_ keyCode: UInt32) -> String {
        switch keyCode {
        case 126: return "↑"
        case 125: return "↓"
        case 123: return "←"
        case 124: return "→"
        case 49: return "Space"
        case 36: return "↩"
        case 48: return "⇥"
        case 51: return "⌫"
        case 53: return "⎋"
        case 0: return "A"
        case 1: return "S"
        case 2: return "D"
        case 3: return "F"
        case 4: return "H"
        case 5: return "G"
        case 6: return "Z"
        case 7: return "X"
        case 8: return "C"
        case 9: return "V"
        case 11: return "B"
        case 12: return "Q"
        case 13: return "W"
        case 14: return "E"
        case 15: return "R"
        case 16: return "Y"
        case 17: return "T"
        case 18: return "1"
        case 19: return "2"
        case 20: return "3"
        case 21: return "4"
        case 22: return "6"
        case 23: return "5"
        case 24: return "="
        case 25: return "9"
        case 26: return "7"
        case 27: return "-"
        case 28: return "8"
        case 29: return "0"
        case 30: return "]"
        case 31: return "O"
        case 32: return "U"
        case 33: return "["
        case 34: return "I"
        case 35: return "P"
        case 37: return "L"
        case 38: return "J"
        case 39: return "'"
        case 40: return "K"
        case 41: return ";"
        case 42: return "\\"
        case 43: return ","
        case 44: return "/"
        case 45: return "N"
        case 46: return "M"
        case 47: return "."
        case 50: return "`"
        case 122: return "F1"
        case 120: return "F2"
        case 99: return "F3"
        case 118: return "F4"
        case 96: return "F5"
        case 97: return "F6"
        case 98: return "F7"
        case 100: return "F8"
        case 101: return "F9"
        case 109: return "F10"
        case 103: return "F11"
        case 111: return "F12"
        default: return "Key(\(keyCode))"
        }
    }
}

public struct NewFileTemplate: Codable, Identifiable, Equatable, Hashable {
    public var id: UUID
    public var name: String
    public var fileExtension: String
    public var defaultContent: String
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        fileExtension: String,
        defaultContent: String = "",
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.fileExtension = fileExtension
        self.defaultContent = defaultContent
        self.isEnabled = isEnabled
    }

    public static let defaults: [NewFileTemplate] = [
        NewFileTemplate(name: "纯文本 (.txt)", fileExtension: "txt"),
        NewFileTemplate(name: "Markdown (.md)", fileExtension: "md", defaultContent: "# Title\n\n"),
        NewFileTemplate(name: "Shell 脚本 (.sh)", fileExtension: "sh", defaultContent: "#!/bin/zsh\nset -euo pipefail\n\n"),
        NewFileTemplate(name: "Python 脚本 (.py)", fileExtension: "py", defaultContent: "#!/usr/bin/env python3\n\n"),
        NewFileTemplate(name: "JSON (.json)", fileExtension: "json", defaultContent: "{\n  \n}\n"),
        NewFileTemplate(name: "YAML (.yaml)", fileExtension: "yaml"),
        NewFileTemplate(name: "Word 文档 (.docx)", fileExtension: "docx"),
        NewFileTemplate(name: "Excel 表格 (.xlsx)", fileExtension: "xlsx"),
    ]
}

public struct AppEntry: Codable, Identifiable, Equatable, Hashable {
    public var id: UUID
    public var name: String
    public var bundlePath: String
    public var isEnabled: Bool

    public init(id: UUID = UUID(), name: String, bundlePath: String, isEnabled: Bool = true) {
        self.id = id
        self.name = name
        self.bundlePath = bundlePath
        self.isEnabled = isEnabled
    }
}

public enum SuperRightClickMenuItemKind: String, Codable, Identifiable, Equatable, Hashable, CaseIterable {
    case newFile
    case openInTerminal
    case copyPath
    case openWithApps
    case cutAndPaste
    case airDrop
    case toggleFileVisibility
    case toggleHidden
    case directDelete

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .newFile: return "新建指定类型文件"
        case .openInTerminal: return "在终端中打开"
        case .copyPath: return "复制路径"
        case .openWithApps: return "其他应用打开"
        case .cutAndPaste: return "剪切 / 粘贴移动文件"
        case .airDrop: return "隔空投送 (AirDrop)"
        case .toggleFileVisibility: return "隐藏 / 显示选中的文件"
        case .toggleHidden: return "切换访达全局显示隐藏文件"
        case .directDelete: return "直接彻底删除（跳过废纸篓）"
        }
    }

    public var symbolName: String {
        switch self {
        case .newFile: return "doc.badge.plus"
        case .openInTerminal: return "terminal"
        case .copyPath: return "doc.on.clipboard"
        case .openWithApps: return "arrow.up.forward.app"
        case .cutAndPaste: return "scissors"
        case .airDrop: return "airplayaudio"
        case .toggleFileVisibility: return "eye.slash"
        case .toggleHidden: return "eye"
        case .directDelete: return "trash.slash"
        }
    }

    public static let defaultOrder: [SuperRightClickMenuItemKind] = [
        .newFile,
        .openInTerminal,
        .copyPath,
        .openWithApps,
        .cutAndPaste,
        .airDrop,
        .toggleFileVisibility,
        .toggleHidden,
        .directDelete,
    ]
}

public struct SuperRightClickConfig: Codable, Equatable {
    public var enabled: Bool
    public var menuOrder: [SuperRightClickMenuItemKind]
    public var showCopyPath: Bool
    public var escapeSpacesInPath: Bool
    public var showNewFile: Bool
    public var newFileTemplates: [NewFileTemplate]
    public var showOpenInTerminal: Bool
    public var terminalApps: [AppEntry]
    public var showAirDrop: Bool
    public var showToggleHidden: Bool
    public var showToggleFileVisibility: Bool
    public var showDirectDelete: Bool
    public var confirmBeforeDirectDelete: Bool
    public var showCutAndPaste: Bool
    public var showOpenWithApps: Bool
    public var openWithApps: [AppEntry]

    public init(
        enabled: Bool = true,
        menuOrder: [SuperRightClickMenuItemKind] = SuperRightClickMenuItemKind.defaultOrder,
        showCopyPath: Bool = true,
        escapeSpacesInPath: Bool = false,
        showNewFile: Bool = true,
        newFileTemplates: [NewFileTemplate] = NewFileTemplate.defaults,
        showOpenInTerminal: Bool = true,
        terminalApps: [AppEntry] = SuperRightClickConfig.detectDefaultTerminals(),
        showAirDrop: Bool = true,
        showToggleHidden: Bool = true,
        showToggleFileVisibility: Bool = true,
        showDirectDelete: Bool = true,
        confirmBeforeDirectDelete: Bool = true,
        showCutAndPaste: Bool = true,
        showOpenWithApps: Bool = true,
        openWithApps: [AppEntry] = SuperRightClickConfig.detectDefaultEditors()
    ) {
        self.enabled = enabled
        self.menuOrder = Self.normalizedOrder(menuOrder)
        self.showCopyPath = showCopyPath
        self.escapeSpacesInPath = escapeSpacesInPath
        self.showNewFile = showNewFile
        self.newFileTemplates = newFileTemplates
        self.showOpenInTerminal = showOpenInTerminal
        self.terminalApps = terminalApps
        self.showAirDrop = showAirDrop
        self.showToggleHidden = showToggleHidden
        self.showToggleFileVisibility = showToggleFileVisibility
        self.showDirectDelete = showDirectDelete
        self.confirmBeforeDirectDelete = confirmBeforeDirectDelete
        self.showCutAndPaste = showCutAndPaste
        self.showOpenWithApps = showOpenWithApps
        self.openWithApps = openWithApps
    }

    enum CodingKeys: String, CodingKey {
        case enabled, menuOrder
        case showCopyPath, escapeSpacesInPath
        case showNewFile, newFileTemplates
        case showOpenInTerminal, terminalApps
        case showAirDrop, showToggleHidden, showToggleFileVisibility
        case showDirectDelete, confirmBeforeDirectDelete
        case showCutAndPaste, showOpenWithApps, openWithApps
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        let decodedOrder = try c.decodeIfPresent([SuperRightClickMenuItemKind].self, forKey: .menuOrder) ?? SuperRightClickMenuItemKind.defaultOrder
        self.menuOrder = Self.normalizedOrder(decodedOrder)
        self.showCopyPath = try c.decodeIfPresent(Bool.self, forKey: .showCopyPath) ?? true
        self.escapeSpacesInPath = try c.decodeIfPresent(Bool.self, forKey: .escapeSpacesInPath) ?? false
        self.showNewFile = try c.decodeIfPresent(Bool.self, forKey: .showNewFile) ?? true
        self.newFileTemplates = try c.decodeIfPresent([NewFileTemplate].self, forKey: .newFileTemplates) ?? NewFileTemplate.defaults
        self.showOpenInTerminal = try c.decodeIfPresent(Bool.self, forKey: .showOpenInTerminal) ?? true
        self.terminalApps = try c.decodeIfPresent([AppEntry].self, forKey: .terminalApps) ?? Self.detectDefaultTerminals()
        self.showAirDrop = try c.decodeIfPresent(Bool.self, forKey: .showAirDrop) ?? true
        self.showToggleHidden = try c.decodeIfPresent(Bool.self, forKey: .showToggleHidden) ?? true
        self.showToggleFileVisibility = try c.decodeIfPresent(Bool.self, forKey: .showToggleFileVisibility) ?? true
        self.showDirectDelete = try c.decodeIfPresent(Bool.self, forKey: .showDirectDelete) ?? true
        self.confirmBeforeDirectDelete = try c.decodeIfPresent(Bool.self, forKey: .confirmBeforeDirectDelete) ?? true
        self.showCutAndPaste = try c.decodeIfPresent(Bool.self, forKey: .showCutAndPaste) ?? true
        self.showOpenWithApps = try c.decodeIfPresent(Bool.self, forKey: .showOpenWithApps) ?? true
        self.openWithApps = try c.decodeIfPresent([AppEntry].self, forKey: .openWithApps) ?? Self.detectDefaultEditors()
    }

    public static func normalizedOrder(_ order: [SuperRightClickMenuItemKind]) -> [SuperRightClickMenuItemKind] {
        var result: [SuperRightClickMenuItemKind] = []
        for kind in order where !result.contains(kind) {
            result.append(kind)
        }
        for kind in SuperRightClickMenuItemKind.defaultOrder where !result.contains(kind) {
            result.append(kind)
        }
        return result
    }

    public static func detectDefaultTerminals() -> [AppEntry] {
        let candidates: [(String, String)] = [
            ("终端 (Terminal)", "/System/Applications/Utilities/Terminal.app"),
            ("iTerm2", "/Applications/iTerm.app"),
            ("Warp", "/Applications/Warp.app"),
            ("Ghostty", "/Applications/Ghostty.app"),
            ("Kitty", "/Applications/kitty.app"),
            ("Alacritty", "/Applications/Alacritty.app"),
            ("Tabby", "/Applications/Tabby.app"),
            ("WezTerm", "/Applications/WezTerm.app"),
        ]
        var result: [AppEntry] = []
        for (name, path) in candidates {
            if FileManager.default.fileExists(atPath: path) {
                result.append(AppEntry(name: name, bundlePath: path, isEnabled: true))
            }
        }
        if result.isEmpty {
            result.append(AppEntry(name: "终端 (Terminal)", bundlePath: "/System/Applications/Utilities/Terminal.app", isEnabled: true))
        }
        return result
    }

    public static func detectDefaultEditors() -> [AppEntry] {
        let candidates: [(String, String)] = [
            ("VS Code", "/Applications/Visual Studio Code.app"),
            ("Cursor", "/Applications/Cursor.app"),
            ("Sublime Text", "/Applications/Sublime Text.app"),
            ("Zed", "/Applications/Zed.app"),
            ("Antigravity", "/Applications/Antigravity.app"),
            ("Xcode", "/Applications/Xcode.app"),
            ("文本编辑", "/System/Applications/TextEdit.app"),
        ]
        var result: [AppEntry] = []
        for (name, path) in candidates {
            if FileManager.default.fileExists(atPath: path) {
                result.append(AppEntry(name: name, bundlePath: path, isEnabled: true))
            }
        }
        return result
    }
}

public struct ShelfFolderItem: Codable, Identifiable, Equatable, Hashable {
    public var id: UUID
    public var alias: String
    public var path: String

    public init(id: UUID = UUID(), alias: String = "", path: String) {
        self.id = id
        self.alias = alias
        self.path = path
    }

    public var displayName: String {
        if !alias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return alias
        }
        return URL(fileURLWithPath: path).lastPathComponent
    }
}

public enum ShelfWorkspaceMode: String, Codable, Equatable, Hashable, CaseIterable {
    case subfolders
    case customFolders

    public var displayName: String {
        switch self {
        case .subfolders: return "子文件夹"
        case .customFolders: return "文件夹"
        }
    }
}

public struct ShelfWorkspace: Codable, Identifiable, Equatable, Hashable {
    public var id: UUID
    public var name: String
    public var symbolName: String
    public var mode: ShelfWorkspaceMode
    public var folders: [ShelfFolderItem]
    public var rootFolderPath: String

    public init(
        id: UUID = UUID(),
        name: String,
        symbolName: String = "folder.fill",
        mode: ShelfWorkspaceMode = .customFolders,
        folders: [ShelfFolderItem] = [],
        rootFolderPath: String = ""
    ) {
        self.id = id
        self.name = name
        self.symbolName = symbolName
        self.mode = mode
        self.folders = folders
        self.rootFolderPath = rootFolderPath
    }
}

public enum ShelfSortField: String, Codable, Equatable, Hashable, CaseIterable {
    case name
    case dateModified
    case dateCreated
    case size
    case kind

    public var displayName: String {
        switch self {
        case .name: return "名称"
        case .dateModified: return "修改日期"
        case .dateCreated: return "创建日期"
        case .size: return "大小"
        case .kind: return "类型"
        }
    }
}

public struct ShelfSortOrder: Codable, Equatable, Hashable {
    public var field: ShelfSortField
    public var ascending: Bool
    public var foldersFirst: Bool

    public init(field: ShelfSortField = .name, ascending: Bool = true, foldersFirst: Bool = true) {
        self.field = field
        self.ascending = ascending
        self.foldersFirst = foldersFirst
    }
}

public struct QuickShelfConfig: Codable, Equatable {
    public var enabled: Bool
    public var hotkey: HotkeyConfig
    public var folders: [ShelfFolderItem]
    public var workspaces: [ShelfWorkspace]
    public var activeWorkspaceID: UUID?
    public var sortOrder: ShelfSortOrder
    public var expandOnHover: Bool
    public var hoverDelayMs: Int
    public var hideAfterDrag: Bool
    public var showHiddenFiles: Bool
    public var maxVisibleColumns: Int

    public init(
        enabled: Bool = true,
        hotkey: HotkeyConfig = .defaultQuickShelf,
        folders: [ShelfFolderItem] = QuickShelfConfig.defaultFolders(),
        workspaces: [ShelfWorkspace]? = nil,
        activeWorkspaceID: UUID? = nil,
        sortOrder: ShelfSortOrder = ShelfSortOrder(),
        expandOnHover: Bool = true,
        hoverDelayMs: Int = 150,
        hideAfterDrag: Bool = false,
        showHiddenFiles: Bool = false,
        maxVisibleColumns: Int = 3
    ) {
        self.enabled = enabled
        self.hotkey = hotkey
        self.folders = folders
        let resolvedWorkspaces = workspaces ?? [
            ShelfWorkspace(
                name: NSUserName(),
                symbolName: "folder.fill",
                mode: .customFolders,
                folders: folders
            )
        ]
        self.workspaces = resolvedWorkspaces
        self.activeWorkspaceID = activeWorkspaceID ?? resolvedWorkspaces.first?.id
        self.sortOrder = sortOrder
        self.expandOnHover = expandOnHover
        self.hoverDelayMs = hoverDelayMs
        self.hideAfterDrag = hideAfterDrag
        self.showHiddenFiles = showHiddenFiles
        self.maxVisibleColumns = maxVisibleColumns
    }

    enum CodingKeys: String, CodingKey {
        case enabled, hotkey, folders, workspaces, activeWorkspaceID, sortOrder
        case expandOnHover, hoverDelayMs, hideAfterDrag, showHiddenFiles, maxVisibleColumns
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.hotkey = try c.decodeIfPresent(HotkeyConfig.self, forKey: .hotkey) ?? .defaultQuickShelf
        let legacyFolders = try c.decodeIfPresent([ShelfFolderItem].self, forKey: .folders) ?? QuickShelfConfig.defaultFolders()
        self.folders = legacyFolders
        if let decodedWorkspaces = try c.decodeIfPresent([ShelfWorkspace].self, forKey: .workspaces), !decodedWorkspaces.isEmpty {
            self.workspaces = decodedWorkspaces
        } else {
            self.workspaces = [
                ShelfWorkspace(
                    name: NSUserName(),
                    symbolName: "folder.fill",
                    mode: .customFolders,
                    folders: legacyFolders
                )
            ]
        }
        let decodedActiveID = try c.decodeIfPresent(UUID.self, forKey: .activeWorkspaceID)
        if let id = decodedActiveID, self.workspaces.contains(where: { $0.id == id }) {
            self.activeWorkspaceID = id
        } else {
            self.activeWorkspaceID = self.workspaces.first?.id
        }
        self.sortOrder = try c.decodeIfPresent(ShelfSortOrder.self, forKey: .sortOrder) ?? ShelfSortOrder()
        self.expandOnHover = try c.decodeIfPresent(Bool.self, forKey: .expandOnHover) ?? true
        self.hoverDelayMs = try c.decodeIfPresent(Int.self, forKey: .hoverDelayMs) ?? 150
        self.hideAfterDrag = try c.decodeIfPresent(Bool.self, forKey: .hideAfterDrag) ?? false
        self.showHiddenFiles = try c.decodeIfPresent(Bool.self, forKey: .showHiddenFiles) ?? false
        self.maxVisibleColumns = try c.decodeIfPresent(Int.self, forKey: .maxVisibleColumns) ?? 3
    }

    public var currentWorkspace: ShelfWorkspace {
        if let id = activeWorkspaceID, let ws = workspaces.first(where: { $0.id == id }) {
            return ws
        }
        return workspaces.first ?? ShelfWorkspace(
            name: NSUserName(),
            symbolName: "folder.fill",
            mode: .customFolders,
            folders: folders
        )
    }

    public static func defaultFolders() -> [ShelfFolderItem] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var items: [ShelfFolderItem] = []
        let downloads = home.appendingPathComponent("Downloads").path
        if FileManager.default.fileExists(atPath: downloads) {
            items.append(ShelfFolderItem(alias: "下载", path: downloads))
        }
        let desktop = home.appendingPathComponent("Desktop").path
        if FileManager.default.fileExists(atPath: desktop) {
            items.append(ShelfFolderItem(alias: "桌面", path: desktop))
        }
        items.append(ShelfFolderItem(alias: "tmp", path: "/tmp"))
        return items
    }
}

public enum ClipboardDisplayStyle: String, Codable, Equatable, Hashable, CaseIterable {
    case edgeDock
    case floatingStrip

    public var displayName: String {
        switch self {
        case .edgeDock: return "贴边卡片条（Paste 风格）"
        case .floatingStrip: return "跟随鼠标浮动小长条"
        }
    }

    public var shortName: String {
        switch self {
        case .edgeDock: return "贴边样式"
        case .floatingStrip: return "浮动小长条"
        }
    }
}

public enum ClipboardEdgePosition: String, Codable, Equatable, Hashable, CaseIterable {
    case bottom
    case top
    case left
    case right

    public var displayName: String {
        switch self {
        case .bottom: return "屏幕底部"
        case .top: return "屏幕顶部"
        case .left: return "屏幕左侧"
        case .right: return "屏幕右侧"
        }
    }

    public var isHorizontal: Bool {
        self == .bottom || self == .top
    }
}

public struct ClipboardPinboard: Codable, Identifiable, Equatable, Hashable {
    public var id: UUID
    public var name: String
    public var colorHex: String

    public init(id: UUID = UUID(), name: String, colorHex: String = "#0A84FF") {
        self.id = id
        self.name = name
        self.colorHex = colorHex
    }

    public static let defaultFavorites = ClipboardPinboard(
        id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!,
        name: "收藏",
        colorHex: "#FF9F0A"
    )
}

public struct ClipboardConfig: Codable, Equatable {
    public var enabled: Bool
    public var hotkey: HotkeyConfig
    public var displayStyle: ClipboardDisplayStyle
    public var edgePosition: ClipboardEdgePosition
    public var maxHistoryCount: Int
    public var pasteDirectly: Bool
    public var plainTextByDefault: Bool
    public var enableHoverSelection: Bool
    public var enableMagnificationEffect: Bool
    public var enableLinkPreview: Bool
    public var pinboards: [ClipboardPinboard]

    public init(
        enabled: Bool = true,
        hotkey: HotkeyConfig = .defaultClipboard,
        displayStyle: ClipboardDisplayStyle = .edgeDock,
        edgePosition: ClipboardEdgePosition = .bottom,
        maxHistoryCount: Int = 200,
        pasteDirectly: Bool = true,
        plainTextByDefault: Bool = false,
        enableHoverSelection: Bool = true,
        enableMagnificationEffect: Bool = true,
        enableLinkPreview: Bool = true,
        pinboards: [ClipboardPinboard] = [ClipboardPinboard.defaultFavorites]
    ) {
        self.enabled = enabled
        self.hotkey = hotkey
        self.displayStyle = displayStyle
        self.edgePosition = edgePosition
        self.maxHistoryCount = maxHistoryCount
        self.pasteDirectly = pasteDirectly
        self.plainTextByDefault = plainTextByDefault
        self.enableHoverSelection = enableHoverSelection
        self.enableMagnificationEffect = enableMagnificationEffect
        self.enableLinkPreview = enableLinkPreview
        self.pinboards = pinboards
    }

    enum CodingKeys: String, CodingKey {
        case enabled, hotkey, displayStyle, edgePosition, maxHistoryCount
        case pasteDirectly, plainTextByDefault, enableHoverSelection
        case enableMagnificationEffect, enableLinkPreview, pinboards
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.hotkey = try c.decodeIfPresent(HotkeyConfig.self, forKey: .hotkey) ?? .defaultClipboard
        self.displayStyle = try c.decodeIfPresent(ClipboardDisplayStyle.self, forKey: .displayStyle) ?? .edgeDock
        self.edgePosition = try c.decodeIfPresent(ClipboardEdgePosition.self, forKey: .edgePosition) ?? .bottom
        self.maxHistoryCount = try c.decodeIfPresent(Int.self, forKey: .maxHistoryCount) ?? 200
        self.pasteDirectly = try c.decodeIfPresent(Bool.self, forKey: .pasteDirectly) ?? true
        self.plainTextByDefault = try c.decodeIfPresent(Bool.self, forKey: .plainTextByDefault) ?? false
        self.enableHoverSelection = try c.decodeIfPresent(Bool.self, forKey: .enableHoverSelection) ?? true
        self.enableMagnificationEffect = try c.decodeIfPresent(Bool.self, forKey: .enableMagnificationEffect) ?? true
        self.enableLinkPreview = try c.decodeIfPresent(Bool.self, forKey: .enableLinkPreview) ?? true
        self.pinboards = try c.decodeIfPresent([ClipboardPinboard].self, forKey: .pinboards) ?? [ClipboardPinboard.defaultFavorites]
    }
}

public enum MenuBarItemSection: String, Codable, Equatable, Hashable, CaseIterable {
    case alwaysShow
    case hidden
    case alwaysHidden

    public var displayName: String {
        switch self {
        case .alwaysShow: return "常显"
        case .hidden: return "隐藏"
        case .alwaysHidden: return "永久隐藏"
        }
    }

    public var subtitle: String {
        switch self {
        case .alwaysShow: return "始终留在菜单栏"
        case .hidden: return "点一下收纳图标就展开"
        case .alwaysHidden: return "不再出现在菜单栏上"
        }
    }
}

public enum MenuBarIconStyle: String, Codable, Equatable, Hashable, CaseIterable {
    case chevron
    case pipe
    case dot
    case ellipsis

    public var displayName: String {
        switch self {
        case .chevron: return "箭头"
        case .pipe: return "竖线"
        case .dot: return "圆点"
        case .ellipsis: return "省略号"
        }
    }
}

public enum MenuBarExpandMode: String, Codable, Equatable, Hashable, CaseIterable {
    case inline
    case belowPanel

    public var displayName: String {
        switch self {
        case .inline: return "本行展开"
        case .belowPanel: return "下方面板"
        }
    }
}

public enum MenuBarPanelIconSize: String, Codable, Equatable, Hashable, CaseIterable {
    case extraSmall
    case small
    case standard
    case large
    case extraLarge

    public var displayName: String {
        switch self {
        case .extraSmall: return "特小"
        case .small: return "小"
        case .standard: return "标准"
        case .large: return "大"
        case .extraLarge: return "特大"
        }
    }

    public var pointSize: CGFloat {
        switch self {
        case .extraSmall: return 16
        case .small: return 20
        case .standard: return 24
        case .large: return 32
        case .extraLarge: return 40
        }
    }
}

public struct MenuBarConfig: Codable, Equatable {
    public var enabled: Bool
    public var hotkey: HotkeyConfig?
    public var expandOnHover: Bool
    public var iconStyle: MenuBarIconStyle
    public var defaultSectionForNewIcons: MenuBarItemSection
    public var expandMode: MenuBarExpandMode
    public var panelIconSize: MenuBarPanelIconSize
    public var waitClickSeconds: Int
    /// Persistent mapping from stable item key (e.g. "bundleID::windowName") to section.
    public var itemAssignments: [String: MenuBarItemSection]
    /// Persistent display order of item IDs across sections (controls settings grid & floating panel order).
    public var itemOrder: [String]

    public init(
        enabled: Bool = true,
        hotkey: HotkeyConfig? = nil,
        expandOnHover: Bool = false,
        iconStyle: MenuBarIconStyle = .dot,
        defaultSectionForNewIcons: MenuBarItemSection = .hidden,
        expandMode: MenuBarExpandMode = .belowPanel,
        panelIconSize: MenuBarPanelIconSize = .standard,
        waitClickSeconds: Int = 2,
        itemAssignments: [String: MenuBarItemSection] = [:],
        itemOrder: [String] = []
    ) {
        self.enabled = enabled
        self.hotkey = hotkey
        self.expandOnHover = expandOnHover
        self.iconStyle = iconStyle
        self.defaultSectionForNewIcons = defaultSectionForNewIcons
        self.expandMode = expandMode
        self.panelIconSize = panelIconSize
        self.waitClickSeconds = waitClickSeconds
        self.itemAssignments = itemAssignments
        self.itemOrder = itemOrder
    }

    enum CodingKeys: String, CodingKey {
        case enabled, hotkey, expandOnHover, iconStyle
        case defaultSectionForNewIcons, expandMode, panelIconSize
        case waitClickSeconds, itemAssignments, itemOrder
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.hotkey = try c.decodeIfPresent(HotkeyConfig.self, forKey: .hotkey)
        self.expandOnHover = try c.decodeIfPresent(Bool.self, forKey: .expandOnHover) ?? false
        self.iconStyle = try c.decodeIfPresent(MenuBarIconStyle.self, forKey: .iconStyle) ?? .dot
        self.defaultSectionForNewIcons = try c.decodeIfPresent(MenuBarItemSection.self, forKey: .defaultSectionForNewIcons) ?? .hidden
        self.expandMode = try c.decodeIfPresent(MenuBarExpandMode.self, forKey: .expandMode) ?? .belowPanel
        self.panelIconSize = try c.decodeIfPresent(MenuBarPanelIconSize.self, forKey: .panelIconSize) ?? .standard
        self.waitClickSeconds = try c.decodeIfPresent(Int.self, forKey: .waitClickSeconds) ?? 2
        self.itemAssignments = try c.decodeIfPresent([String: MenuBarItemSection].self, forKey: .itemAssignments) ?? [:]
        self.itemOrder = try c.decodeIfPresent([String].self, forKey: .itemOrder) ?? []
    }
}

public enum ScreenshotRecordingFormat: String, Codable, Equatable, Hashable, CaseIterable {
    case mp4
    case mov
    case gif

    public var displayName: String {
        switch self {
        case .mp4: return "MP4 视频"
        case .mov: return "MOV 视频"
        case .gif: return "GIF 动图"
        }
    }

    public var fileExtension: String {
        rawValue
    }
}

public struct ScreenshotConfig: Codable, Equatable {
    public var enabled: Bool
    public var hotkey: HotkeyConfig
    public var saveDirectory: String
    public var recordingSaveDirectory: String
    public var copyToClipboardOnSave: Bool
    public var showMagnifier: Bool
    public var autoDetectWindows: Bool
    public var playCaptureSound: Bool
    public var recordingFormat: ScreenshotRecordingFormat
    public var recordingFPS: Int
    public var recordSystemAudio: Bool
    /// Whether to archive captured screenshots into history for later viewing.
    public var enableHistory: Bool
    /// Max number of screenshot history items to keep (0 = unlimited).
    public var maxHistoryCount: Int
    /// Max retention period in days for screenshot history (0 = keep forever).
    public var maxRetentionDays: Int

    public static var defaultSaveDirectory: String {
        FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first?.path
            ?? (NSHomeDirectory() + "/Desktop")
    }

    public static var defaultRecordingSaveDirectory: String {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.path
            ?? (NSHomeDirectory() + "/Downloads")
    }

    public init(
        enabled: Bool = true,
        hotkey: HotkeyConfig = .defaultScreenshot,
        saveDirectory: String = ScreenshotConfig.defaultSaveDirectory,
        recordingSaveDirectory: String = ScreenshotConfig.defaultRecordingSaveDirectory,
        copyToClipboardOnSave: Bool = true,
        showMagnifier: Bool = true,
        autoDetectWindows: Bool = true,
        playCaptureSound: Bool = true,
        recordingFormat: ScreenshotRecordingFormat = .mp4,
        recordingFPS: Int = 30,
        recordSystemAudio: Bool = false,
        enableHistory: Bool = true,
        maxHistoryCount: Int = 50,
        maxRetentionDays: Int = 30
    ) {
        self.enabled = enabled
        self.hotkey = hotkey
        self.saveDirectory = saveDirectory
        self.recordingSaveDirectory = recordingSaveDirectory
        self.copyToClipboardOnSave = copyToClipboardOnSave
        self.showMagnifier = showMagnifier
        self.autoDetectWindows = autoDetectWindows
        self.playCaptureSound = playCaptureSound
        self.recordingFormat = recordingFormat
        self.recordingFPS = recordingFPS
        self.recordSystemAudio = recordSystemAudio
        self.enableHistory = enableHistory
        self.maxHistoryCount = maxHistoryCount
        self.maxRetentionDays = maxRetentionDays
    }

    enum CodingKeys: String, CodingKey {
        case enabled, hotkey, saveDirectory, recordingSaveDirectory, copyToClipboardOnSave
        case showMagnifier, autoDetectWindows, playCaptureSound
        case recordingFormat, recordingFPS, recordSystemAudio
        case enableHistory, maxHistoryCount, maxRetentionDays
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.hotkey = try c.decodeIfPresent(HotkeyConfig.self, forKey: .hotkey) ?? .defaultScreenshot
        self.saveDirectory = try c.decodeIfPresent(String.self, forKey: .saveDirectory) ?? Self.defaultSaveDirectory
        self.recordingSaveDirectory = try c.decodeIfPresent(String.self, forKey: .recordingSaveDirectory) ?? Self.defaultRecordingSaveDirectory
        self.copyToClipboardOnSave = try c.decodeIfPresent(Bool.self, forKey: .copyToClipboardOnSave) ?? true
        self.showMagnifier = try c.decodeIfPresent(Bool.self, forKey: .showMagnifier) ?? true
        self.autoDetectWindows = try c.decodeIfPresent(Bool.self, forKey: .autoDetectWindows) ?? true
        self.playCaptureSound = try c.decodeIfPresent(Bool.self, forKey: .playCaptureSound) ?? true
        self.recordingFormat = try c.decodeIfPresent(ScreenshotRecordingFormat.self, forKey: .recordingFormat) ?? .mp4
        self.recordingFPS = try c.decodeIfPresent(Int.self, forKey: .recordingFPS) ?? 30
        self.recordSystemAudio = try c.decodeIfPresent(Bool.self, forKey: .recordSystemAudio) ?? false
        self.enableHistory = try c.decodeIfPresent(Bool.self, forKey: .enableHistory) ?? true
        self.maxHistoryCount = try c.decodeIfPresent(Int.self, forKey: .maxHistoryCount) ?? 50
        self.maxRetentionDays = try c.decodeIfPresent(Int.self, forKey: .maxRetentionDays) ?? 30
    }
}

public enum BatteryMenuBarStyle: String, Codable, Equatable, Hashable, CaseIterable {
    case battery
    case batteryAndPercentage
    case percentageOnly
    case batteryAndPower

    public var displayName: String {
        switch self {
        case .battery: return "电池"
        case .batteryAndPercentage: return "电池 + 百分比"
        case .percentageOnly: return "仅百分比"
        case .batteryAndPower: return "电池 + 功率"
        }
    }
}

public enum BatterySleepBehavior: String, Codable, Equatable, Hashable, CaseIterable {
    case keepCurrent
    case allowCharging
    case disableCharging

    public var displayName: String {
        switch self {
        case .keepCurrent: return "保持现状"
        case .allowCharging: return "允许充电"
        case .disableCharging: return "禁止充电"
        }
    }
}

public enum BatteryOverLimitBehavior: String, Codable, Equatable, Hashable, CaseIterable {
    case keepCurrent
    case dischargeToLimit

    public var displayName: String {
        switch self {
        case .keepCurrent: return "保持不变"
        case .dischargeToLimit: return "放电至上限"
        }
    }
}

public struct BatteryConfig: Codable, Equatable {
    public var enabled: Bool
    /// Whether charge limiting control itself is active.
    public var chargingControlEnabled: Bool
    /// Whether to show current battery status icon in the macOS menu bar.
    public var showInMenuBar: Bool
    /// Whether to render the menu bar battery icon with status colors.
    public var coloredMenuBarIcon: Bool
    /// Menu bar display style.
    public var menuBarStyle: BatteryMenuBarStyle
    /// Upper charge limit (40...100), default 80%.
    public var upperLimit: Int {
        didSet {
            let clamped = min(max(upperLimit, 40), 100)
            if upperLimit != clamped { upperLimit = clamped }
            let clampedLower = min(max(lowerLimit, 10), max(10, upperLimit - 5))
            if lowerLimit != clampedLower { lowerLimit = clampedLower }
        }
    }
    /// Lower recharge threshold / sailing mode floor (10...upperLimit-5), default 30%.
    public var lowerLimit: Int {
        didSet {
            let clamped = min(max(lowerLimit, 10), max(10, upperLimit - 5))
            if lowerLimit != clamped { lowerLimit = clamped }
        }
    }
    /// Pause charging when battery temperature exceeds maxTemperatureCelsius.
    public var thermalProtectionEnabled: Bool
    /// Thermal protection ceiling in Celsius (30...55), default 40°C.
    public var maxTemperatureCelsius: Int {
        didSet {
            let clamped = min(max(maxTemperatureCelsius, 30), 55)
            if maxTemperatureCelsius != clamped { maxTemperatureCelsius = clamped }
        }
    }
    /// Behavior when macOS enters system sleep.
    public var sleepBehavior: BatterySleepBehavior
    /// Behavior when current battery level exceeds upperLimit while on AC.
    public var overLimitBehavior: BatteryOverLimitBehavior
    /// Optionally synchronize MagSafe LED color (green when holding at limit, amber when charging).
    public var controlMagSafeLED: Bool

    public init(
        enabled: Bool = true,
        chargingControlEnabled: Bool = false,
        showInMenuBar: Bool = true,
        coloredMenuBarIcon: Bool = true,
        menuBarStyle: BatteryMenuBarStyle = .battery,
        upperLimit: Int = 80,
        lowerLimit: Int = 30,
        thermalProtectionEnabled: Bool = true,
        maxTemperatureCelsius: Int = 40,
        sleepBehavior: BatterySleepBehavior = .keepCurrent,
        overLimitBehavior: BatteryOverLimitBehavior = .keepCurrent,
        controlMagSafeLED: Bool = false
    ) {
        self.enabled = enabled
        self.chargingControlEnabled = chargingControlEnabled
        self.showInMenuBar = showInMenuBar
        self.coloredMenuBarIcon = coloredMenuBarIcon
        self.menuBarStyle = menuBarStyle
        self.upperLimit = min(max(upperLimit, 40), 100)
        self.lowerLimit = min(max(lowerLimit, 10), max(10, self.upperLimit - 5))
        self.thermalProtectionEnabled = thermalProtectionEnabled
        self.maxTemperatureCelsius = min(max(maxTemperatureCelsius, 30), 55)
        self.sleepBehavior = sleepBehavior
        self.overLimitBehavior = overLimitBehavior
        self.controlMagSafeLED = controlMagSafeLED
    }

    enum CodingKeys: String, CodingKey {
        case enabled, chargingControlEnabled, showInMenuBar, coloredMenuBarIcon, menuBarStyle
        case upperLimit, lowerLimit, thermalProtectionEnabled, maxTemperatureCelsius
        case sleepBehavior, overLimitBehavior, controlMagSafeLED
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.chargingControlEnabled = try c.decodeIfPresent(Bool.self, forKey: .chargingControlEnabled) ?? false
        self.showInMenuBar = try c.decodeIfPresent(Bool.self, forKey: .showInMenuBar) ?? true
        self.coloredMenuBarIcon = try c.decodeIfPresent(Bool.self, forKey: .coloredMenuBarIcon) ?? true
        self.menuBarStyle = try c.decodeIfPresent(BatteryMenuBarStyle.self, forKey: .menuBarStyle) ?? .battery
        let rawUpper = try c.decodeIfPresent(Int.self, forKey: .upperLimit) ?? 80
        self.upperLimit = min(max(rawUpper, 40), 100)
        let rawLower = try c.decodeIfPresent(Int.self, forKey: .lowerLimit) ?? 30
        self.lowerLimit = min(max(rawLower, 10), max(10, self.upperLimit - 5))
        self.thermalProtectionEnabled = try c.decodeIfPresent(Bool.self, forKey: .thermalProtectionEnabled) ?? true
        let rawTemp = try c.decodeIfPresent(Int.self, forKey: .maxTemperatureCelsius) ?? 40
        self.maxTemperatureCelsius = min(max(rawTemp, 30), 55)
        self.sleepBehavior = try c.decodeIfPresent(BatterySleepBehavior.self, forKey: .sleepBehavior) ?? .keepCurrent
        self.overLimitBehavior = try c.decodeIfPresent(BatteryOverLimitBehavior.self, forKey: .overLimitBehavior) ?? .keepCurrent
        self.controlMagSafeLED = try c.decodeIfPresent(Bool.self, forKey: .controlMagSafeLED) ?? false
    }
}

public enum LaunchpadDisplayLocation: String, Codable, Equatable, Hashable, CaseIterable {
    case dockScreen
    case mouseScreen
    case mainScreen

    public var displayName: String {
        switch self {
        case .dockScreen: return "Dock 所在屏幕"
        case .mouseScreen: return "鼠标所在屏幕"
        case .mainScreen: return "主屏幕"
        }
    }
}

public enum LaunchpadOpenBehavior: String, Codable, Equatable, Hashable, CaseIterable {
    case retainLastState
    case returnToFirstPage

    public var displayName: String {
        switch self {
        case .retainLastState: return "保留上次状态"
        case .returnToFirstPage: return "返回首页"
        }
    }
}

public enum LaunchpadHotCorner: String, Codable, Equatable, Hashable, CaseIterable {
    case none
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight

    public var displayName: String {
        switch self {
        case .none: return "关闭"
        case .topLeft: return "左上角"
        case .topRight: return "右上角"
        case .bottomLeft: return "左下角"
        case .bottomRight: return "右下角"
        }
    }
}

public enum LaunchpadTrackpadGesture: String, Codable, Equatable, Hashable, CaseIterable {
    case none
    case fourFingerPinch
    case fiveFingerPinch
    case fourOrFiveFingerPinch

    public var displayName: String {
        switch self {
        case .none: return "关闭"
        case .fourFingerPinch: return "四指捏合"
        case .fiveFingerPinch: return "五指捏合"
        case .fourOrFiveFingerPinch: return "四指或五指捏合"
        }
    }
}

public enum LaunchpadBackgroundStyle: String, Codable, Equatable, Hashable, CaseIterable {
    case systemWallpaper
    case frostedGlass
    case solidColor
    case customImage

    public var displayName: String {
        switch self {
        case .systemWallpaper: return "系统壁纸"
        case .frostedGlass: return "实时毛玻璃"
        case .solidColor: return "纯色背景"
        case .customImage: return "自定义图片"
        }
    }
}

public enum LaunchpadTextColorMode: String, Codable, Equatable, Hashable, CaseIterable {
    case auto
    case white
    case black

    public var displayName: String {
        switch self {
        case .auto: return "自动"
        case .white: return "白色"
        case .black: return "黑色"
        }
    }
}

public enum LaunchpadWidgetKind: String, Codable, Identifiable, Equatable, Hashable, CaseIterable {
    case clock
    case analogClock
    case digitalClock
    case weather
    case disk
    case battery
    case system
    case network

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .clock: return "时钟与日期"
        case .analogClock: return "指针时钟"
        case .digitalClock: return "数字时钟"
        case .weather: return "实时天气"
        case .disk: return "磁盘使用量"
        case .battery: return "电池信息"
        case .system: return "CPU 与内存"
        case .network: return "实时网速"
        }
    }

    public var subtitle: String {
        switch self {
        case .clock: return "显示当前时间、星期与农历日期"
        case .analogClock: return "圆形表盘显示时、分、秒针，每秒走动"
        case .digitalClock: return "大号数字显示当前时、分、秒，每秒刷新"
        case .weather: return "显示当前城市温度、天气状况与高低温"
        case .disk: return "显示系统磁盘已用/可用容量与占比"
        case .battery: return "显示电量百分比、充电功率与温度"
        case .system: return "显示实时 CPU 占用与内存使用量"
        case .network: return "显示当前下载/上传速率与本机 IP"
        }
    }

    public var symbolName: String {
        switch self {
        case .clock: return "clock.fill"
        case .analogClock: return "clock"
        case .digitalClock: return "timer"
        case .weather: return "cloud.sun.fill"
        case .disk: return "internaldrive.fill"
        case .battery: return "battery.75"
        case .system: return "cpu.fill"
        case .network: return "network"
        }
    }

    public var defaultClickDescription: String {
        switch self {
        case .clock: return "打开日历"
        case .analogClock: return "打开时钟"
        case .digitalClock: return "打开时钟"
        case .weather: return "刷新天气"
        case .disk: return "打开存储空间设置"
        case .battery: return "打开电池设置"
        case .system: return "打开活动监视器"
        case .network: return "复制本机 IP"
        }
    }

    public static let defaultEnabled: [LaunchpadWidgetKind] = [
        .clock, .analogClock, .digitalClock, .weather, .disk, .battery, .system,
    ]
}

public enum LaunchpadWidgetPosition: String, Codable, Equatable, Hashable, CaseIterable {
    case top
    case bottom
    case floating

    public var displayName: String {
        switch self {
        case .top: return "顶部（搜索栏下方）"
        case .bottom: return "底部（页码上方）"
        case .floating: return "自由悬浮（不占网格空间）"
        }
    }
}

public struct LaunchpadWidgetPoint: Codable, Equatable, Hashable {
    /// Normalized center X in canvas (0.0...1.0).
    public var x: Double
    /// Normalized center Y in canvas (0.0...1.0).
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = min(max(x, 0.0), 1.0)
        self.y = min(max(y, 0.0), 1.0)
    }
}

public enum LaunchpadWidgetClickMode: String, Codable, Equatable, Hashable, CaseIterable {
    case defaultAction
    case openApp
    case none

    public var displayName: String {
        switch self {
        case .defaultAction: return "默认行为"
        case .openApp: return "打开指定 App"
        case .none: return "无动作"
        }
    }
}

public struct LaunchpadWidgetClickConfig: Codable, Equatable, Hashable {
    public var mode: LaunchpadWidgetClickMode
    public var appPath: String

    public init(mode: LaunchpadWidgetClickMode = .defaultAction, appPath: String = "") {
        self.mode = mode
        self.appPath = appPath
    }
}

public struct LaunchpadHiddenApp: Codable, Identifiable, Equatable, Hashable {
    public var bundlePath: String
    public var bundleID: String
    public var displayName: String

    public var id: String { bundlePath }

    public init(bundlePath: String, bundleID: String = "", displayName: String) {
        self.bundlePath = bundlePath
        self.bundleID = bundleID
        self.displayName = displayName
    }
}

public struct LaunchpadConfig: Codable, Equatable {
    public var enabled: Bool
    public var showInMenuBar: Bool
    public var displayLocation: LaunchpadDisplayLocation
    public var openBehavior: LaunchpadOpenBehavior
    public var hotkey: HotkeyConfig?
    public var previousPageHotkey: HotkeyConfig?
    public var nextPageHotkey: HotkeyConfig?
    public var optionKeyGrouping: Bool
    public var hotCorner: LaunchpadHotCorner
    public var trackpadGesture: LaunchpadTrackpadGesture
    public var autoDisableSystemPinch: Bool
    public var hideDock: Bool
    public var backgroundStyle: LaunchpadBackgroundStyle
    public var solidBackgroundHex: String
    public var customBackgroundImagePath: String
    public var blurLevel: Double
    public var textColorMode: LaunchpadTextColorMode
    public var hideSearchMenuButton: Bool
    /// Whether to show App and folder names below icons in Launchpad.
    public var showItemNames: Bool
    public var rows: Int
    public var columns: Int
    public var iconSizeScale: Double
    public var gridMarginScale: Double
    public var folderWidthRatio: Double
    public var freeLayout: Bool
    public var customAppLocations: [String]
    public var hiddenApps: [LaunchpadHiddenApp]
    public var widgetsEnabled: Bool
    public var widgetPosition: LaunchpadWidgetPosition
    public var enabledWidgets: [LaunchpadWidgetKind]
    public var weatherCity: String
    public var showLunarDate: Bool
    /// Custom normalized widget center positions keyed by `LaunchpadWidgetKind.rawValue`.
    public var widgetPositions: [String: LaunchpadWidgetPoint]
    /// Custom widget click actions keyed by `LaunchpadWidgetKind.rawValue`.
    public var widgetClickConfigs: [String: LaunchpadWidgetClickConfig]
    /// Catalog version used to enable newly introduced widgets once.
    private var widgetCatalogVersion: Int = LaunchpadConfig.currentWidgetCatalogVersion

    private static let currentWidgetCatalogVersion = 3

    public init(
        enabled: Bool = true,
        showInMenuBar: Bool = false,
        displayLocation: LaunchpadDisplayLocation = .dockScreen,
        openBehavior: LaunchpadOpenBehavior = .retainLastState,
        hotkey: HotkeyConfig? = .defaultLaunchpad,
        previousPageHotkey: HotkeyConfig? = .defaultLaunchpadPrevPage,
        nextPageHotkey: HotkeyConfig? = .defaultLaunchpadNextPage,
        optionKeyGrouping: Bool = true,
        hotCorner: LaunchpadHotCorner = .none,
        trackpadGesture: LaunchpadTrackpadGesture = .fourFingerPinch,
        autoDisableSystemPinch: Bool = true,
        hideDock: Bool = false,
        backgroundStyle: LaunchpadBackgroundStyle = .systemWallpaper,
        solidBackgroundHex: String = "#23252A",
        customBackgroundImagePath: String = "",
        blurLevel: Double = 0.85,
        textColorMode: LaunchpadTextColorMode = .auto,
        hideSearchMenuButton: Bool = false,
        showItemNames: Bool = true,
        rows: Int = 5,
        columns: Int = 7,
        iconSizeScale: Double = 1.0,
        gridMarginScale: Double = 1.0,
        folderWidthRatio: Double = 0.60,
        freeLayout: Bool = false,
        customAppLocations: [String] = [],
        hiddenApps: [LaunchpadHiddenApp] = [],
        widgetsEnabled: Bool = true,
        widgetPosition: LaunchpadWidgetPosition = .top,
        enabledWidgets: [LaunchpadWidgetKind] = LaunchpadWidgetKind.defaultEnabled,
        weatherCity: String = "",
        showLunarDate: Bool = true,
        widgetPositions: [String: LaunchpadWidgetPoint] = [:],
        widgetClickConfigs: [String: LaunchpadWidgetClickConfig] = [:]
    ) {
        self.enabled = enabled
        self.showInMenuBar = showInMenuBar
        self.displayLocation = displayLocation
        self.openBehavior = openBehavior
        self.hotkey = hotkey
        self.previousPageHotkey = previousPageHotkey
        self.nextPageHotkey = nextPageHotkey
        self.optionKeyGrouping = optionKeyGrouping
        self.hotCorner = hotCorner
        self.trackpadGesture = trackpadGesture
        self.autoDisableSystemPinch = autoDisableSystemPinch
        self.hideDock = hideDock
        self.backgroundStyle = backgroundStyle
        self.solidBackgroundHex = solidBackgroundHex
        self.customBackgroundImagePath = customBackgroundImagePath
        self.blurLevel = min(max(blurLevel, 0.0), 1.0)
        self.textColorMode = textColorMode
        self.hideSearchMenuButton = hideSearchMenuButton
        self.showItemNames = showItemNames
        self.rows = min(max(rows, 3), 8)
        self.columns = min(max(columns, 4), 10)
        self.iconSizeScale = min(max(iconSizeScale, 0.7), 1.3)
        self.gridMarginScale = min(max(gridMarginScale, 0.6), 1.4)
        self.folderWidthRatio = min(max(folderWidthRatio, 0.40), 0.90)
        self.freeLayout = freeLayout
        self.customAppLocations = customAppLocations
        self.hiddenApps = hiddenApps
        self.widgetsEnabled = widgetsEnabled
        self.widgetPosition = widgetPosition
        self.enabledWidgets = enabledWidgets
        self.weatherCity = weatherCity
        self.showLunarDate = showLunarDate
        self.widgetPositions = widgetPositions
        self.widgetClickConfigs = widgetClickConfigs
    }

    enum CodingKeys: String, CodingKey {
        case enabled, showInMenuBar, displayLocation, openBehavior
        case hotkey, previousPageHotkey, nextPageHotkey
        case optionKeyGrouping, hotCorner, trackpadGesture
        case autoDisableSystemPinch
        case hideDock, backgroundStyle, solidBackgroundHex, customBackgroundImagePath
        case blurLevel, textColorMode, hideSearchMenuButton
        case showItemNames
        case rows, columns, iconSizeScale, gridMarginScale, folderWidthRatio, freeLayout
        case customAppLocations, hiddenApps
        case widgetsEnabled, widgetPosition, enabledWidgets, weatherCity, showLunarDate
        case widgetPositions, widgetClickConfigs, widgetCatalogVersion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.showInMenuBar = try c.decodeIfPresent(Bool.self, forKey: .showInMenuBar) ?? false
        self.displayLocation = try c.decodeIfPresent(LaunchpadDisplayLocation.self, forKey: .displayLocation) ?? .dockScreen
        self.openBehavior = try c.decodeIfPresent(LaunchpadOpenBehavior.self, forKey: .openBehavior) ?? .retainLastState
        if c.contains(.hotkey) {
            self.hotkey = try c.decodeIfPresent(HotkeyConfig.self, forKey: .hotkey)
        } else {
            self.hotkey = .defaultLaunchpad
        }
        if c.contains(.previousPageHotkey) {
            self.previousPageHotkey = try c.decodeIfPresent(HotkeyConfig.self, forKey: .previousPageHotkey)
        } else {
            self.previousPageHotkey = .defaultLaunchpadPrevPage
        }
        if c.contains(.nextPageHotkey) {
            self.nextPageHotkey = try c.decodeIfPresent(HotkeyConfig.self, forKey: .nextPageHotkey)
        } else {
            self.nextPageHotkey = .defaultLaunchpadNextPage
        }
        self.optionKeyGrouping = try c.decodeIfPresent(Bool.self, forKey: .optionKeyGrouping) ?? true
        self.hotCorner = try c.decodeIfPresent(LaunchpadHotCorner.self, forKey: .hotCorner) ?? .none
        self.trackpadGesture = try c.decodeIfPresent(LaunchpadTrackpadGesture.self, forKey: .trackpadGesture) ?? .fourFingerPinch
        self.autoDisableSystemPinch = try c.decodeIfPresent(Bool.self, forKey: .autoDisableSystemPinch) ?? true
        self.hideDock = try c.decodeIfPresent(Bool.self, forKey: .hideDock) ?? false
        self.backgroundStyle = try c.decodeIfPresent(LaunchpadBackgroundStyle.self, forKey: .backgroundStyle) ?? .systemWallpaper
        self.solidBackgroundHex = try c.decodeIfPresent(String.self, forKey: .solidBackgroundHex) ?? "#23252A"
        self.customBackgroundImagePath = try c.decodeIfPresent(String.self, forKey: .customBackgroundImagePath) ?? ""
        let rawBlur = try c.decodeIfPresent(Double.self, forKey: .blurLevel) ?? 0.85
        self.blurLevel = min(max(rawBlur, 0.0), 1.0)
        self.textColorMode = try c.decodeIfPresent(LaunchpadTextColorMode.self, forKey: .textColorMode) ?? .auto
        self.hideSearchMenuButton = try c.decodeIfPresent(Bool.self, forKey: .hideSearchMenuButton) ?? false
        self.showItemNames = try c.decodeIfPresent(Bool.self, forKey: .showItemNames) ?? true
        let rawRows = try c.decodeIfPresent(Int.self, forKey: .rows) ?? 5
        self.rows = min(max(rawRows, 3), 8)
        let rawCols = try c.decodeIfPresent(Int.self, forKey: .columns) ?? 7
        self.columns = min(max(rawCols, 4), 10)
        let rawIcon = try c.decodeIfPresent(Double.self, forKey: .iconSizeScale) ?? 1.0
        self.iconSizeScale = min(max(rawIcon, 0.7), 1.3)
        let rawMargin = try c.decodeIfPresent(Double.self, forKey: .gridMarginScale) ?? 1.0
        self.gridMarginScale = min(max(rawMargin, 0.6), 1.4)
        let rawFolderWidth = try c.decodeIfPresent(Double.self, forKey: .folderWidthRatio) ?? 0.60
        self.folderWidthRatio = min(max(rawFolderWidth, 0.40), 0.90)
        self.freeLayout = try c.decodeIfPresent(Bool.self, forKey: .freeLayout) ?? false
        self.customAppLocations = try c.decodeIfPresent([String].self, forKey: .customAppLocations) ?? []
        self.hiddenApps = try c.decodeIfPresent([LaunchpadHiddenApp].self, forKey: .hiddenApps) ?? []
        self.widgetsEnabled = try c.decodeIfPresent(Bool.self, forKey: .widgetsEnabled) ?? true
        self.widgetPosition = try c.decodeIfPresent(LaunchpadWidgetPosition.self, forKey: .widgetPosition) ?? .top
        var decodedWidgets = try c.decodeIfPresent([LaunchpadWidgetKind].self, forKey: .enabledWidgets) ?? LaunchpadWidgetKind.defaultEnabled
        let rawWidgetVersion = try c.decodeIfPresent(Int.self, forKey: .widgetCatalogVersion) ?? 1
        if rawWidgetVersion < 2 && !decodedWidgets.contains(.analogClock) {
            let insertIndex = decodedWidgets.firstIndex(of: .clock).map { $0 + 1 } ?? decodedWidgets.count
            decodedWidgets.insert(.analogClock, at: insertIndex)
        }
        if rawWidgetVersion < 3 && !decodedWidgets.contains(.digitalClock) {
            let insertIndex = decodedWidgets.firstIndex(of: .clock).map { $0 + 1 } ?? decodedWidgets.count
            decodedWidgets.insert(.digitalClock, at: insertIndex)
        }
        self.widgetCatalogVersion = Self.currentWidgetCatalogVersion
        self.enabledWidgets = decodedWidgets
        self.weatherCity = try c.decodeIfPresent(String.self, forKey: .weatherCity) ?? ""
        self.showLunarDate = try c.decodeIfPresent(Bool.self, forKey: .showLunarDate) ?? true
        self.widgetPositions = try c.decodeIfPresent([String: LaunchpadWidgetPoint].self, forKey: .widgetPositions) ?? [:]
        self.widgetClickConfigs = try c.decodeIfPresent([String: LaunchpadWidgetClickConfig].self, forKey: .widgetClickConfigs) ?? [:]
    }

    public func customWidgetPosition(for kind: LaunchpadWidgetKind) -> LaunchpadWidgetPoint? {
        widgetPositions[kind.rawValue]
    }

    public mutating func setCustomWidgetPosition(_ point: LaunchpadWidgetPoint?, for kind: LaunchpadWidgetKind) {
        if let point {
            widgetPositions[kind.rawValue] = point
        } else {
            widgetPositions.removeValue(forKey: kind.rawValue)
        }
    }

    public mutating func resetAllWidgetPositions() {
        widgetPositions.removeAll()
    }

    public func widgetClickConfig(for kind: LaunchpadWidgetKind) -> LaunchpadWidgetClickConfig {
        widgetClickConfigs[kind.rawValue] ?? LaunchpadWidgetClickConfig()
    }

    public mutating func setWidgetClickConfig(_ config: LaunchpadWidgetClickConfig, for kind: LaunchpadWidgetKind) {
        if config.mode == .defaultAction && config.appPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            widgetClickConfigs.removeValue(forKey: kind.rawValue)
        } else {
            widgetClickConfigs[kind.rawValue] = config
        }
    }
}

public enum FanControlMode: String, Codable, Equatable, Hashable, CaseIterable {
    case auto
    case constantRPM
    case sensorBased

    public var displayName: String {
        switch self {
        case .auto: return "自动"
        case .constantRPM: return "恒定转速"
        case .sensorBased: return "基于传感器"
        }
    }
}

public enum FanTemperatureUnit: String, Codable, Equatable, Hashable, CaseIterable {
    case celsius
    case fahrenheit

    public var displayName: String {
        switch self {
        case .celsius: return "摄氏度 (°C)"
        case .fahrenheit: return "华氏度 (°F)"
        }
    }

    public var symbol: String {
        switch self {
        case .celsius: return "°C"
        case .fahrenheit: return "°F"
        }
    }

    public func convert(_ celsius: Double) -> Double {
        switch self {
        case .celsius: return celsius
        case .fahrenheit: return celsius * 9.0 / 5.0 + 32.0
        }
    }

    public func format(_ celsius: Double, decimals: Int = 0) -> String {
        let v = convert(celsius)
        if decimals <= 0 {
            return "\(Int(v.rounded()))\(symbol)"
        }
        return String(format: "%.\(decimals)f%@", v, symbol)
    }
}

public enum FanMenuBarDisplayStyle: String, Codable, Equatable, Hashable, CaseIterable {
    case iconRPMAndTemp
    case rpmAndTemp
    case stackedRPMAndTemp
    case iconAndRPM
    case iconAndTemp
    case iconOnly

    public var displayName: String {
        switch self {
        case .iconRPMAndTemp: return "图标 + 转速 + 温度"
        case .rpmAndTemp: return "转速 / 温度（简洁）"
        case .stackedRPMAndTemp: return "图标 + 双行紧凑"
        case .iconAndRPM: return "图标 + 转速"
        case .iconAndTemp: return "图标 + 温度"
        case .iconOnly: return "仅图标"
        }
    }
}

public struct FanRuleConfig: Codable, Equatable, Hashable {
    public var fanIndex: Int
    public var mode: FanControlMode
    public var constantRPM: Int
    public var sensorID: String
    public var startTempCelsius: Double
    public var maxTempCelsius: Double

    public static let defaultSensorID = "virtual:cpu_avg"

    public init(
        fanIndex: Int,
        mode: FanControlMode = .auto,
        constantRPM: Int = 2000,
        sensorID: String = FanRuleConfig.defaultSensorID,
        startTempCelsius: Double = 50.0,
        maxTempCelsius: Double = 80.0
    ) {
        self.fanIndex = max(0, fanIndex)
        self.mode = mode
        self.constantRPM = max(0, constantRPM)
        self.sensorID = sensorID.isEmpty ? Self.defaultSensorID : sensorID
        let clampedStart = min(max(startTempCelsius, 20.0), 95.0)
        self.startTempCelsius = clampedStart
        self.maxTempCelsius = min(max(maxTempCelsius, clampedStart + 5.0), 105.0)
    }

    enum CodingKeys: String, CodingKey {
        case fanIndex, mode, constantRPM, sensorID, startTempCelsius, maxTempCelsius
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.fanIndex = max(0, try c.decodeIfPresent(Int.self, forKey: .fanIndex) ?? 0)
        self.mode = try c.decodeIfPresent(FanControlMode.self, forKey: .mode) ?? .auto
        self.constantRPM = max(0, try c.decodeIfPresent(Int.self, forKey: .constantRPM) ?? 2000)
        let rawSensor = try c.decodeIfPresent(String.self, forKey: .sensorID) ?? Self.defaultSensorID
        self.sensorID = rawSensor.isEmpty ? Self.defaultSensorID : rawSensor
        let rawStart = try c.decodeIfPresent(Double.self, forKey: .startTempCelsius) ?? 50.0
        let clampedStart = min(max(rawStart, 20.0), 95.0)
        self.startTempCelsius = clampedStart
        let rawMax = try c.decodeIfPresent(Double.self, forKey: .maxTempCelsius) ?? 80.0
        self.maxTempCelsius = min(max(rawMax, clampedStart + 5.0), 105.0)
    }
}

public struct FanPreset: Codable, Identifiable, Equatable, Hashable {
    public var id: UUID
    public var name: String
    public var rules: [FanRuleConfig]

    public init(id: UUID = UUID(), name: String, rules: [FanRuleConfig]) {
        self.id = id
        self.name = name
        self.rules = rules
    }

    public static let builtinAutoID = "builtin:auto"
    public static let builtinFullBlastID = "builtin:full_blast"
    public static let customActiveID = "custom"

    public static var defaultPresets: [FanPreset] {
        [
            FanPreset(
                id: UUID(uuidString: "A1000001-0000-4000-8000-000000000001")!,
                name: "均衡温控",
                rules: [
                    FanRuleConfig(
                        fanIndex: 0,
                        mode: .sensorBased,
                        constantRPM: 2000,
                        sensorID: FanRuleConfig.defaultSensorID,
                        startTempCelsius: 50,
                        maxTempCelsius: 80
                    ),
                    FanRuleConfig(
                        fanIndex: 1,
                        mode: .sensorBased,
                        constantRPM: 2000,
                        sensorID: FanRuleConfig.defaultSensorID,
                        startTempCelsius: 50,
                        maxTempCelsius: 80
                    ),
                ]
            ),
            FanPreset(
                id: UUID(uuidString: "A1000001-0000-4000-8000-000000000002")!,
                name: "静音优先",
                rules: [
                    FanRuleConfig(
                        fanIndex: 0,
                        mode: .sensorBased,
                        constantRPM: 1500,
                        sensorID: FanRuleConfig.defaultSensorID,
                        startTempCelsius: 60,
                        maxTempCelsius: 88
                    ),
                    FanRuleConfig(
                        fanIndex: 1,
                        mode: .sensorBased,
                        constantRPM: 1500,
                        sensorID: FanRuleConfig.defaultSensorID,
                        startTempCelsius: 60,
                        maxTempCelsius: 88
                    ),
                ]
            ),
            FanPreset(
                id: UUID(uuidString: "A1000001-0000-4000-8000-000000000003")!,
                name: "强效散热",
                rules: [
                    FanRuleConfig(
                        fanIndex: 0,
                        mode: .sensorBased,
                        constantRPM: 3000,
                        sensorID: FanRuleConfig.defaultSensorID,
                        startTempCelsius: 42,
                        maxTempCelsius: 70
                    ),
                    FanRuleConfig(
                        fanIndex: 1,
                        mode: .sensorBased,
                        constantRPM: 3000,
                        sensorID: FanRuleConfig.defaultSensorID,
                        startTempCelsius: 42,
                        maxTempCelsius: 70
                    ),
                ]
            ),
        ]
    }
}

public struct FanControlConfig: Codable, Equatable {
    public var enabled: Bool
    public var showInMenuBar: Bool
    public var menuBarStyle: FanMenuBarDisplayStyle
    public var coloredMenuBarIcon: Bool
    public var menuBarFanIndex: Int
    public var menuBarSensorID: String
    public var temperatureUnit: FanTemperatureUnit
    public var pollIntervalSeconds: Double
    public var restoreAutoOnQuit: Bool
    public var overheatFailsafeCelsius: Int
    public var activePresetID: String
    public var fanRules: [FanRuleConfig]
    public var presets: [FanPreset]

    public init(
        enabled: Bool = true,
        showInMenuBar: Bool = true,
        menuBarStyle: FanMenuBarDisplayStyle = .iconRPMAndTemp,
        coloredMenuBarIcon: Bool = true,
        menuBarFanIndex: Int = 0,
        menuBarSensorID: String = FanRuleConfig.defaultSensorID,
        temperatureUnit: FanTemperatureUnit = .celsius,
        pollIntervalSeconds: Double = 2.0,
        restoreAutoOnQuit: Bool = true,
        overheatFailsafeCelsius: Int = 95,
        activePresetID: String = FanPreset.builtinAutoID,
        fanRules: [FanRuleConfig] = [],
        presets: [FanPreset] = FanPreset.defaultPresets
    ) {
        self.enabled = enabled
        self.showInMenuBar = showInMenuBar
        self.menuBarStyle = menuBarStyle
        self.coloredMenuBarIcon = coloredMenuBarIcon
        self.menuBarFanIndex = max(0, menuBarFanIndex)
        self.menuBarSensorID = menuBarSensorID.isEmpty ? FanRuleConfig.defaultSensorID : menuBarSensorID
        self.temperatureUnit = temperatureUnit
        self.pollIntervalSeconds = min(max(pollIntervalSeconds, 1.0), 10.0)
        self.restoreAutoOnQuit = restoreAutoOnQuit
        self.overheatFailsafeCelsius = min(max(overheatFailsafeCelsius, 80), 105)
        self.activePresetID = activePresetID
        self.fanRules = fanRules
        self.presets = presets
    }

    enum CodingKeys: String, CodingKey {
        case enabled, showInMenuBar, menuBarStyle, coloredMenuBarIcon
        case menuBarFanIndex, menuBarSensorID, temperatureUnit
        case pollIntervalSeconds, restoreAutoOnQuit, overheatFailsafeCelsius
        case activePresetID, fanRules, presets
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.showInMenuBar = try c.decodeIfPresent(Bool.self, forKey: .showInMenuBar) ?? true
        self.menuBarStyle = try c.decodeIfPresent(FanMenuBarDisplayStyle.self, forKey: .menuBarStyle) ?? .iconRPMAndTemp
        self.coloredMenuBarIcon = try c.decodeIfPresent(Bool.self, forKey: .coloredMenuBarIcon) ?? true
        self.menuBarFanIndex = max(0, try c.decodeIfPresent(Int.self, forKey: .menuBarFanIndex) ?? 0)
        let rawSensor = try c.decodeIfPresent(String.self, forKey: .menuBarSensorID) ?? FanRuleConfig.defaultSensorID
        self.menuBarSensorID = rawSensor.isEmpty ? FanRuleConfig.defaultSensorID : rawSensor
        self.temperatureUnit = try c.decodeIfPresent(FanTemperatureUnit.self, forKey: .temperatureUnit) ?? .celsius
        let rawPoll = try c.decodeIfPresent(Double.self, forKey: .pollIntervalSeconds) ?? 2.0
        self.pollIntervalSeconds = min(max(rawPoll, 1.0), 10.0)
        self.restoreAutoOnQuit = try c.decodeIfPresent(Bool.self, forKey: .restoreAutoOnQuit) ?? true
        let rawFailsafe = try c.decodeIfPresent(Int.self, forKey: .overheatFailsafeCelsius) ?? 95
        self.overheatFailsafeCelsius = min(max(rawFailsafe, 80), 105)
        self.activePresetID = try c.decodeIfPresent(String.self, forKey: .activePresetID) ?? FanPreset.builtinAutoID
        self.fanRules = try c.decodeIfPresent([FanRuleConfig].self, forKey: .fanRules) ?? []
        self.presets = try c.decodeIfPresent([FanPreset].self, forKey: .presets) ?? FanPreset.defaultPresets
    }

    public func rule(for fanIndex: Int) -> FanRuleConfig {
        fanRules.first(where: { $0.fanIndex == fanIndex }) ?? FanRuleConfig(fanIndex: fanIndex, mode: .auto)
    }

    public mutating func setRule(_ rule: FanRuleConfig) {
        if let idx = fanRules.firstIndex(where: { $0.fanIndex == rule.fanIndex }) {
            fanRules[idx] = rule
        } else {
            fanRules.append(rule)
            fanRules.sort { $0.fanIndex < $1.fanIndex }
        }
    }

    public var hasManualControlActive: Bool {
        if activePresetID == FanPreset.builtinFullBlastID {
            return true
        }
        return fanRules.contains { $0.mode != .auto }
    }
}

public struct AppConfig: Codable, Equatable {
    public var launchAtLogin: Bool
    public var showMenuBarIcon: Bool
    public var confirmBeforeQuit: Bool
    public var superRightClick: SuperRightClickConfig
    public var quickShelf: QuickShelfConfig
    public var clipboard: ClipboardConfig
    public var menuBar: MenuBarConfig
    public var screenshot: ScreenshotConfig
    public var battery: BatteryConfig
    public var fanControl: FanControlConfig
    public var launchpad: LaunchpadConfig

    public init(
        launchAtLogin: Bool = false,
        showMenuBarIcon: Bool = true,
        confirmBeforeQuit: Bool = true,
        superRightClick: SuperRightClickConfig = SuperRightClickConfig(),
        quickShelf: QuickShelfConfig = QuickShelfConfig(),
        clipboard: ClipboardConfig = ClipboardConfig(),
        menuBar: MenuBarConfig = MenuBarConfig(),
        screenshot: ScreenshotConfig = ScreenshotConfig(),
        battery: BatteryConfig = BatteryConfig(),
        fanControl: FanControlConfig = FanControlConfig(),
        launchpad: LaunchpadConfig = LaunchpadConfig()
    ) {
        self.launchAtLogin = launchAtLogin
        self.showMenuBarIcon = showMenuBarIcon
        self.confirmBeforeQuit = confirmBeforeQuit
        self.superRightClick = superRightClick
        self.quickShelf = quickShelf
        self.clipboard = clipboard
        self.menuBar = menuBar
        self.screenshot = screenshot
        self.battery = battery
        self.fanControl = fanControl
        self.launchpad = launchpad
    }

    enum CodingKeys: String, CodingKey {
        case launchAtLogin, showMenuBarIcon, confirmBeforeQuit, superRightClick, quickShelf, clipboard, menuBar, screenshot, battery, fanControl, launchpad
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
        self.showMenuBarIcon = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarIcon) ?? true
        self.confirmBeforeQuit = try c.decodeIfPresent(Bool.self, forKey: .confirmBeforeQuit) ?? true
        self.superRightClick = try c.decodeIfPresent(SuperRightClickConfig.self, forKey: .superRightClick) ?? SuperRightClickConfig()
        self.quickShelf = try c.decodeIfPresent(QuickShelfConfig.self, forKey: .quickShelf) ?? QuickShelfConfig()
        self.clipboard = try c.decodeIfPresent(ClipboardConfig.self, forKey: .clipboard) ?? ClipboardConfig()
        self.menuBar = try c.decodeIfPresent(MenuBarConfig.self, forKey: .menuBar) ?? MenuBarConfig()
        self.screenshot = try c.decodeIfPresent(ScreenshotConfig.self, forKey: .screenshot) ?? ScreenshotConfig()
        self.battery = try c.decodeIfPresent(BatteryConfig.self, forKey: .battery) ?? BatteryConfig()
        self.fanControl = try c.decodeIfPresent(FanControlConfig.self, forKey: .fanControl) ?? FanControlConfig()
        self.launchpad = try c.decodeIfPresent(LaunchpadConfig.self, forKey: .launchpad) ?? LaunchpadConfig()
    }
}
