import AppKit
import Foundation
import MacSaberShared

private final class ShelfIconCache {
    static let shared = ShelfIconCache()
    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 512
        return c
    }()

    func icon(forPath path: String) -> NSImage {
        let key = path as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        let raw = NSWorkspace.shared.icon(forFile: path)
        let sized = (raw.copy() as? NSImage) ?? raw
        sized.size = NSSize(width: 16, height: 16)
        cache.setObject(sized, forKey: key)
        return sized
    }
}

public struct ShelfFileItem: Identifiable, Hashable {
    public let id: String
    public let name: String
    public let url: URL
    public let isDirectory: Bool
    public let modificationDate: Date
    public let creationDate: Date
    public let fileSize: Int64
    public let kind: String

    public init(
        name: String,
        url: URL,
        isDirectory: Bool,
        modificationDate: Date = .distantPast,
        creationDate: Date = .distantPast,
        fileSize: Int64 = 0,
        kind: String = ""
    ) {
        self.id = url.path
        self.name = name
        self.url = url
        self.isDirectory = isDirectory
        self.modificationDate = modificationDate
        self.creationDate = creationDate
        self.fileSize = fileSize
        self.kind = kind
    }

    public var icon: NSImage {
        ShelfIconCache.shared.icon(forPath: url.path)
    }

    public static func from(url: URL, alias: String? = nil) -> ShelfFileItem {
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey, .isPackageKey,
            .contentModificationDateKey, .creationDateKey,
            .fileSizeKey, .localizedTypeDescriptionKey,
        ]
        let values = try? url.resourceValues(forKeys: keys)
        let isDir = (values?.isDirectory ?? false) && !(values?.isPackage ?? false)
        let displayName = (alias?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? alias!
            : url.lastPathComponent
        return ShelfFileItem(
            name: displayName,
            url: url,
            isDirectory: isDir,
            modificationDate: values?.contentModificationDate ?? .distantPast,
            creationDate: values?.creationDate ?? .distantPast,
            fileSize: Int64(values?.fileSize ?? 0),
            kind: values?.localizedTypeDescription ?? url.pathExtension
        )
    }

    public static func loadContents(
        of directoryURL: URL,
        showHidden: Bool,
        sortOrder: ShelfSortOrder = ShelfSortOrder()
    ) -> [ShelfFileItem] {
        let fm = FileManager.default
        let options: FileManager.DirectoryEnumerationOptions = showHidden ? [] : [.skipsHiddenFiles]
        let keys: [URLResourceKey] = [
            .isDirectoryKey, .isPackageKey,
            .contentModificationDateKey, .creationDateKey,
            .fileSizeKey, .localizedTypeDescriptionKey,
        ]
        guard let urls = try? fm.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: keys,
            options: options
        ) else {
            return []
        }

        let items: [ShelfFileItem] = urls.map { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            let isDir = (values?.isDirectory ?? false) && !(values?.isPackage ?? false)
            return ShelfFileItem(
                name: url.lastPathComponent,
                url: url,
                isDirectory: isDir,
                modificationDate: values?.contentModificationDate ?? .distantPast,
                creationDate: values?.creationDate ?? .distantPast,
                fileSize: Int64(values?.fileSize ?? 0),
                kind: values?.localizedTypeDescription ?? url.pathExtension
            )
        }

        return sort(items, by: sortOrder)
    }

    public static func sort(_ items: [ShelfFileItem], by order: ShelfSortOrder) -> [ShelfFileItem] {
        items.sorted { lhs, rhs in
            if order.foldersFirst && lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            let cmp: ComparisonResult
            switch order.field {
            case .name:
                cmp = lhs.name.localizedStandardCompare(rhs.name)
            case .dateModified:
                cmp = lhs.modificationDate.compare(rhs.modificationDate)
            case .dateCreated:
                cmp = lhs.creationDate.compare(rhs.creationDate)
            case .size:
                if lhs.fileSize == rhs.fileSize {
                    cmp = lhs.name.localizedStandardCompare(rhs.name)
                } else {
                    cmp = lhs.fileSize < rhs.fileSize ? .orderedAscending : .orderedDescending
                }
            case .kind:
                let k = lhs.kind.localizedStandardCompare(rhs.kind)
                cmp = (k == .orderedSame) ? lhs.name.localizedStandardCompare(rhs.name) : k
            }
            if cmp == .orderedSame {
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
            return order.ascending ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
        }
    }
}
