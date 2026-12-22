import Foundation

public struct LaunchpadAppInfo: Identifiable, Equatable, Hashable, Sendable {
    /// Canonical normalized bundle path (primary key).
    public let id: String
    public let bundlePath: String
    public let resolvedPath: String
    public let bundleID: String
    public let displayName: String
    public let englishName: String
    public let pinyinFull: String
    public let pinyinInitials: String
    public let isSystemUtility: Bool

    public init(
        bundlePath: String,
        resolvedPath: String,
        bundleID: String,
        displayName: String,
        englishName: String,
        pinyinFull: String,
        pinyinInitials: String,
        isSystemUtility: Bool
    ) {
        self.id = bundlePath
        self.bundlePath = bundlePath
        self.resolvedPath = resolvedPath
        self.bundleID = bundleID
        self.displayName = displayName
        self.englishName = englishName
        self.pinyinFull = pinyinFull
        self.pinyinInitials = pinyinInitials
        self.isSystemUtility = isSystemUtility
    }

    public func searchScore(for normalizedQuery: String) -> Int? {
        guard !normalizedQuery.isEmpty else { return 0 }
        let nameLower = displayName.lowercased()
        let engLower = englishName.lowercased()
        let bundleLower = bundleID.lowercased()

        if nameLower == normalizedQuery || engLower == normalizedQuery { return 1000 }
        if nameLower.hasPrefix(normalizedQuery) { return 900 }
        if engLower.hasPrefix(normalizedQuery) { return 850 }
        if pinyinInitials.hasPrefix(normalizedQuery) { return 800 }
        if pinyinFull.hasPrefix(normalizedQuery) { return 750 }
        if nameLower.contains(normalizedQuery) { return 650 }
        if engLower.contains(normalizedQuery) { return 600 }
        if pinyinInitials.contains(normalizedQuery) { return 550 }
        if pinyinFull.contains(normalizedQuery) { return 500 }
        if bundleLower.contains(normalizedQuery) { return 400 }
        return nil
    }
}

public struct LaunchpadFolder: Codable, Identifiable, Equatable, Hashable {
    public var id: UUID
    public var name: String
    /// Ordered app keys (normalized bundle paths).
    public var apps: [String]

    public init(id: UUID = UUID(), name: String, apps: [String]) {
        self.id = id
        self.name = name
        self.apps = apps
    }
}

public enum LaunchpadGridItem: Codable, Identifiable, Equatable, Hashable {
    case app(String)
    case folder(LaunchpadFolder)
    case empty(UUID)

    public var id: String {
        switch self {
        case .app(let path):
            return "app::\(path)"
        case .folder(let folder):
            return "folder::\(folder.id.uuidString)"
        case .empty(let uuid):
            return "empty::\(uuid.uuidString)"
        }
    }

    public var isEmpty: Bool {
        if case .empty = self { return true }
        return false
    }

    public var appKey: String? {
        if case .app(let path) = self { return path }
        return nil
    }

    public var folderValue: LaunchpadFolder? {
        if case .folder(let f) = self { return f }
        return nil
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case appKey
        case folder
        case emptyID
    }

    private enum Kind: String, Codable {
        case app
        case folder
        case empty
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(Kind.self, forKey: .kind)
        switch kind {
        case .app:
            let path = try c.decode(String.self, forKey: .appKey)
            self = .app(path)
        case .folder:
            let folder = try c.decode(LaunchpadFolder.self, forKey: .folder)
            self = .folder(folder)
        case .empty:
            let id = try c.decodeIfPresent(UUID.self, forKey: .emptyID) ?? UUID()
            self = .empty(id)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .app(let path):
            try c.encode(Kind.app, forKey: .kind)
            try c.encode(path, forKey: .appKey)
        case .folder(let folder):
            try c.encode(Kind.folder, forKey: .kind)
            try c.encode(folder, forKey: .folder)
        case .empty(let id):
            try c.encode(Kind.empty, forKey: .kind)
            try c.encode(id, forKey: .emptyID)
        }
    }
}

public struct LaunchpadPage: Codable, Identifiable, Equatable {
    public var id: UUID
    public var items: [LaunchpadGridItem]

    public init(id: UUID = UUID(), items: [LaunchpadGridItem] = []) {
        self.id = id
        self.items = items
    }

    public var nonEmptyCount: Int {
        items.reduce(0) { $0 + ($1.isEmpty ? 0 : 1) }
    }
}

public struct LaunchpadScene: Codable, Identifiable, Equatable {
    public var id: UUID
    public var name: String
    public var pages: [LaunchpadPage]
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        pages: [LaunchpadPage] = [],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.pages = pages
        self.createdAt = createdAt
    }
}

public struct LaunchpadLayoutDocument: Codable, Equatable {
    public var version: Int
    public var activeSceneID: UUID
    public var scenes: [LaunchpadScene]

    public init(version: Int = 1, activeSceneID: UUID, scenes: [LaunchpadScene]) {
        self.version = version
        self.activeSceneID = activeSceneID
        self.scenes = scenes
    }
}

public struct LegacyImportSummary: Equatable {
    public let pageCount: Int
    public let folderCount: Int
    public let matchedAppCount: Int
    public let extraAppCount: Int
    public let sourcePath: String

    public var descriptionText: String {
        "已导入旧版启动台布局：\(pageCount) 页、\(folderCount) 个分组、\(matchedAppCount) 个已匹配应用" +
            (extraAppCount > 0 ? "（另自动补充 \(extraAppCount) 个新增应用）" : "")
    }
}
