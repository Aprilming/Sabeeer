import AppKit
import Combine
import CoreGraphics
import Foundation
import ImageIO
import MacSaberCore
import MacSaberShared

public enum ScreenshotHistoryKind: String, Codable, Equatable, Sendable {
    case region
    case scrolling
    case pinned

    public var displayName: String {
        switch self {
        case .region: return "截图"
        case .scrolling: return "长截图"
        case .pinned: return "贴图"
        }
    }
}

public struct ScreenshotHistoryItem: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let fileName: String
    public let pointWidth: Int
    public let pointHeight: Int
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let kind: ScreenshotHistoryKind
    public let fileSize: Int64
    public let createdAt: Date

    public var fileURL: URL {
        MacSaberConstants.screenshotsDirectory.appendingPathComponent(fileName)
    }

    public var dimensionText: String {
        "\(pointWidth) × \(pointHeight)"
    }

    public var sizeText: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }

    public init(
        id: UUID = UUID(),
        fileName: String,
        pointWidth: Int,
        pointHeight: Int,
        pixelWidth: Int,
        pixelHeight: Int,
        kind: ScreenshotHistoryKind,
        fileSize: Int64,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.fileName = fileName
        self.pointWidth = pointWidth
        self.pointHeight = pointHeight
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.kind = kind
        self.fileSize = fileSize
        self.createdAt = createdAt
    }
}

@MainActor
public final class ScreenshotHistoryStore: ObservableObject {
    public static let shared = ScreenshotHistoryStore()

    @Published public private(set) var items: [ScreenshotHistoryItem] = []

    private let thumbnailCache = NSCache<NSString, NSImage>()
    private var configCancellable: AnyCancellable?
    private var periodicPruneTimer: Timer?
    private nonisolated static let ioQueue = DispatchQueue(
        label: "com.ming.sabeeer.screenshot.history.io",
        qos: .utility
    )

    private init() {
        thumbnailCache.countLimit = 120
        thumbnailCache.totalCostLimit = 32 * 1024 * 1024
        ensureDirectory()
        loadFromDisk()
        pruneIfNeeded()

        // Automatically re-prune whenever user changes maxHistoryCount or maxRetentionDays
        configCancellable = ConfigStore.shared.$config
            .map { ($0.screenshot.maxHistoryCount, $0.screenshot.maxRetentionDays) }
            .removeDuplicates { $0.0 == $1.0 && $0.1 == $1.1 }
            .dropFirst()
            .sink { [weak self] _ in
                self?.pruneIfNeeded()
            }

        // Also prune periodically (every hour) in case the app stays open across days
        periodicPruneTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pruneIfNeeded()
            }
        }
    }

    public var totalDiskSizeText: String {
        let total = items.reduce(Int64(0)) { $0 + $1.fileSize }
        return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }

    public func record(cgImage: CGImage, pointSize: NSSize, kind: ScreenshotHistoryKind) {
        let cfg = ConfigStore.shared.config.screenshot
        guard cfg.enableHistory else { return }

        let id = UUID()
        let prefix: String
        switch kind {
        case .region: prefix = "Shot"
        case .scrolling: prefix = "Long"
        case .pinned: prefix = "Pin"
        }
        let fileName = "\(ScreenCaptureEngine.timestampFilename(prefix: prefix, ext: "png"))"
            .replacingOccurrences(of: ".png", with: "_\(id.uuidString.prefix(6)).png")
        let dir = MacSaberConstants.screenshotsDirectory
        let url = dir.appendingPathComponent(fileName)
        let pointW = max(1, Int(round(pointSize.width)))
        let pointH = max(1, Int(round(pointSize.height)))
        let pixelW = cgImage.width
        let pixelH = cgImage.height
        let createdAt = Date()

        Self.ioQueue.async { [weak self] in
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            guard let pngData = ScreenCaptureEngine.pngData(from: cgImage) else { return }
            do {
                try pngData.write(to: url, options: .atomic)
            } catch {
                return
            }

            let item = ScreenshotHistoryItem(
                id: id,
                fileName: fileName,
                pointWidth: pointW,
                pointHeight: pointH,
                pixelWidth: pixelW,
                pixelHeight: pixelH,
                kind: kind,
                fileSize: Int64(pngData.count),
                createdAt: createdAt
            )

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.items.insert(item, at: 0)
                self.pruneIfNeeded(forceSave: true)
            }
        }
    }

    /// Removes items older than `maxRetentionDays` and items beyond `maxHistoryCount`,
    /// deleting their corresponding PNG files on disk.
    @discardableResult
    public func pruneIfNeeded(forceSave: Bool = false) -> Int {
        let cfg = ConfigStore.shared.config.screenshot
        let maxCount = cfg.maxHistoryCount
        let maxDays = cfg.maxRetentionDays

        let fm = FileManager.default
        let now = Date()
        var kept: [ScreenshotHistoryItem] = []
        var removed: [ScreenshotHistoryItem] = []

        // Ensure newest-first ordering
        let sorted = items.sorted { $0.createdAt > $1.createdAt }

        for item in sorted {
            // Drop records whose file no longer exists on disk
            guard fm.fileExists(atPath: item.fileURL.path) else {
                removed.append(item)
                continue
            }

            // 1. Check retention date limit
            if maxDays > 0 {
                let cutoff = now.addingTimeInterval(-TimeInterval(maxDays) * 86_400)
                if item.createdAt < cutoff {
                    removed.append(item)
                    continue
                }
            }

            // 2. Check max count limit
            if maxCount > 0 && kept.count >= maxCount {
                removed.append(item)
                continue
            }

            kept.append(item)
        }

        var urlsToRemove: [URL] = []
        for item in removed {
            urlsToRemove.append(item.fileURL)
            thumbnailCache.removeObject(forKey: item.fileName as NSString)
        }
        if !urlsToRemove.isEmpty {
            Self.ioQueue.async {
                let bgFM = FileManager.default
                for url in urlsToRemove {
                    try? bgFM.removeItem(at: url)
                }
            }
        }

        let changed = (kept.count != items.count) || (kept != items)
        if changed {
            items = kept
        }
        if changed || forceSave {
            saveToDisk()
        }
        return removed.count
    }

    public func delete(_ item: ScreenshotHistoryItem) {
        let url = item.fileURL
        thumbnailCache.removeObject(forKey: item.fileName as NSString)
        items.removeAll { $0.id == item.id }
        Self.ioQueue.async {
            try? FileManager.default.removeItem(at: url)
        }
        saveToDisk()
    }

    public func clearAll() {
        let urls = items.map(\.fileURL)
        thumbnailCache.removeAllObjects()
        items.removeAll()
        Self.ioQueue.async {
            let fm = FileManager.default
            for url in urls {
                try? fm.removeItem(at: url)
            }
        }
        saveToDisk()
    }

    public func loadCGImage(for item: ScreenshotHistoryItem) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(item.fileURL as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    public func thumbnail(for item: ScreenshotHistoryItem, maxPixelSize: Int = 420) -> NSImage? {
        if let cached = thumbnailCache.object(forKey: item.fileName as NSString) {
            return cached
        }
        guard let src = CGImageSourceCreateWithURL(item.fileURL as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cgThumb = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else {
            return nil
        }
        let img = NSImage(cgImage: cgThumb, size: NSSize(width: cgThumb.width, height: cgThumb.height))
        let cost = max(1, cgThumb.width * cgThumb.height * 4)
        thumbnailCache.setObject(img, forKey: item.fileName as NSString, cost: cost)
        return img
    }

    // MARK: - Persistence

    private func ensureDirectory() {
        try? FileManager.default.createDirectory(
            at: MacSaberConstants.screenshotsDirectory,
            withIntermediateDirectories: true
        )
    }

    private func loadFromDisk() {
        let url = MacSaberConstants.screenshotsHistoryFileURL
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([ScreenshotHistoryItem].self, from: data)
        else {
            items = []
            return
        }
        items = decoded.sorted { $0.createdAt > $1.createdAt }
    }

    private func saveToDisk() {
        let snapshot = items
        let dir = MacSaberConstants.screenshotsDirectory
        let historyURL = MacSaberConstants.screenshotsHistoryFileURL
        Self.ioQueue.async {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted]
            if let data = try? encoder.encode(snapshot) {
                try? data.write(to: historyURL, options: .atomic)
            }
        }
    }
}
