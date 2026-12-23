import AppKit
import Foundation
import MacSaberShared

public enum ClipboardItemKind: String, Codable, Equatable, Hashable {
    case text
    case link
    case image
    case file
    case color

    public var displayName: String {
        switch self {
        case .text: return "文字"
        case .link: return "链接"
        case .image: return "图片"
        case .file: return "文件"
        case .color: return "颜色"
        }
    }

    public var symbolName: String {
        switch self {
        case .text: return "doc.text"
        case .link: return "link"
        case .image: return "photo"
        case .file: return "doc"
        case .color: return "paintpalette"
        }
    }

    public var fallbackColorHex: String {
        switch self {
        case .text: return "#22B55A"
        case .link: return "#2E86DE"
        case .image: return "#D49B1A"
        case .file: return "#5856D6"
        case .color: return "#E15F41"
        }
    }
}

public struct ClipboardItem: Codable, Identifiable, Equatable, Hashable {
    public var id: UUID
    public var kind: ClipboardItemKind {
        didSet { refreshDerivedDisplayCache() }
    }
    public var customTitle: String?
    public var text: String? {
        didSet { refreshDerivedDisplayCache() }
    }
    public var rtfDataBase64: String?
    public var htmlString: String?
    public var imageFileName: String?
    public var imageWidth: Int? {
        didSet { refreshDerivedDisplayCache() }
    }
    public var imageHeight: Int? {
        didSet { refreshDerivedDisplayCache() }
    }
    public var filePaths: [String]? {
        didSet { refreshDerivedDisplayCache() }
    }
    public var sourceAppBundleID: String?
    public var sourceAppName: String?
    public var headerColorHex: String
    public var createdAt: Date
    public var pinboardIDs: [UUID]
    public var contentHash: String
    /// In-memory revision bumped when the item's binary payload changes in place (e.g. image rotation),
    /// so views can invalidate cached thumbnails even when pixel dimensions stay identical.
    public var revision: Int = 0

    // Precomputed display strings so SwiftUI rendering & animations perform zero O(N) text scans
    public private(set) var cardPreviewText: String = ""
    public private(set) var compactPreviewText: String = ""
    public private(set) var footerMetadata: String = ""

    private static let fallbackDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    enum CodingKeys: String, CodingKey {
        case id
        case kind
        case customTitle
        case text
        case rtfDataBase64
        case htmlString
        case imageFileName
        case imageWidth
        case imageHeight
        case filePaths
        case sourceAppBundleID
        case sourceAppName
        case headerColorHex
        case createdAt
        case pinboardIDs
        case contentHash
    }

    public init(
        id: UUID = UUID(),
        kind: ClipboardItemKind,
        customTitle: String? = nil,
        text: String? = nil,
        rtfDataBase64: String? = nil,
        htmlString: String? = nil,
        imageFileName: String? = nil,
        imageWidth: Int? = nil,
        imageHeight: Int? = nil,
        filePaths: [String]? = nil,
        sourceAppBundleID: String? = nil,
        sourceAppName: String? = nil,
        headerColorHex: String,
        createdAt: Date = Date(),
        pinboardIDs: [UUID] = [],
        contentHash: String,
        revision: Int = 0
    ) {
        self.id = id
        self.kind = kind
        self.customTitle = customTitle
        self.text = text
        self.rtfDataBase64 = rtfDataBase64
        self.htmlString = htmlString
        self.imageFileName = imageFileName
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.filePaths = filePaths
        self.sourceAppBundleID = sourceAppBundleID
        self.sourceAppName = sourceAppName
        self.headerColorHex = headerColorHex
        self.createdAt = createdAt
        self.pinboardIDs = pinboardIDs
        self.contentHash = contentHash
        self.revision = revision
        refreshDerivedDisplayCache()
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.kind = try c.decode(ClipboardItemKind.self, forKey: .kind)
        self.customTitle = try c.decodeIfPresent(String.self, forKey: .customTitle)
        self.text = try c.decodeIfPresent(String.self, forKey: .text)
        self.rtfDataBase64 = try c.decodeIfPresent(String.self, forKey: .rtfDataBase64)
        self.htmlString = try c.decodeIfPresent(String.self, forKey: .htmlString)
        self.imageFileName = try c.decodeIfPresent(String.self, forKey: .imageFileName)
        self.imageWidth = try c.decodeIfPresent(Int.self, forKey: .imageWidth)
        self.imageHeight = try c.decodeIfPresent(Int.self, forKey: .imageHeight)
        self.filePaths = try c.decodeIfPresent([String].self, forKey: .filePaths)
        self.sourceAppBundleID = try c.decodeIfPresent(String.self, forKey: .sourceAppBundleID)
        self.sourceAppName = try c.decodeIfPresent(String.self, forKey: .sourceAppName)
        self.headerColorHex = try c.decode(String.self, forKey: .headerColorHex)
        self.createdAt = try c.decode(Date.self, forKey: .createdAt)
        self.pinboardIDs = try c.decodeIfPresent([UUID].self, forKey: .pinboardIDs) ?? []
        self.contentHash = try c.decode(String.self, forKey: .contentHash)
        refreshDerivedDisplayCache()
    }

    public static func == (lhs: ClipboardItem, rhs: ClipboardItem) -> Bool {
        lhs.id == rhs.id
            && lhs.contentHash == rhs.contentHash
            && lhs.kind == rhs.kind
            && lhs.customTitle == rhs.customTitle
            && lhs.headerColorHex == rhs.headerColorHex
            && lhs.createdAt == rhs.createdAt
            && lhs.pinboardIDs == rhs.pinboardIDs
            && lhs.imageWidth == rhs.imageWidth
            && lhs.imageHeight == rhs.imageHeight
            && lhs.sourceAppBundleID == rhs.sourceAppBundleID
            && lhs.revision == rhs.revision
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(contentHash)
    }

    public var displayTitle: String {
        if let customTitle, !customTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return customTitle
        }
        return kind.displayName
    }

    public var imageURL: URL? {
        guard let imageFileName else { return nil }
        return MacSaberConstants.clipboardImagesDirectory.appendingPathComponent(imageFileName)
    }

    public var plainTextValue: String? {
        switch kind {
        case .text, .link, .color:
            return text
        case .file:
            return filePaths?.joined(separator: "\n")
        case .image:
            return text
        }
    }

    public var hasRichFormatting: Bool {
        rtfDataBase64 != nil || htmlString != nil
    }

    private mutating func refreshDerivedDisplayCache() {
        // 1. Card preview text (capped so CoreText never lays out thousands of offscreen lines in a small card)
        if let raw = text, !raw.isEmpty {
            let trimmedLeading = raw.drop(while: { $0 == "\n" || $0 == "\r" })
            cardPreviewText = String(trimmedLeading.prefix(360))
        } else {
            cardPreviewText = ""
        }

        // 2. Single-line compact preview text (only scans first ~200 non-whitespace chars)
        switch kind {
        case .text, .link, .color:
            let raw = text ?? ""
            let sample = raw.drop(while: { $0.isWhitespace || $0.isNewline }).prefix(200)
            if sample.isEmpty {
                compactPreviewText = "(空白文本)"
            } else {
                var collapsed = String()
                collapsed.reserveCapacity(sample.count)
                var lastWasSpace = false
                for ch in sample {
                    if ch.isWhitespace || ch.isNewline {
                        if !lastWasSpace {
                            collapsed.append(" ")
                            lastWasSpace = true
                        }
                    } else {
                        collapsed.append(ch)
                        lastWasSpace = false
                    }
                }
                compactPreviewText = collapsed
            }
        case .image:
            if let w = imageWidth, let h = imageHeight, w > 0, h > 0 {
                compactPreviewText = "图片 (\(w) × \(h))"
            } else {
                compactPreviewText = "图片"
            }
        case .file:
            if let paths = filePaths, !paths.isEmpty {
                let firstName = URL(fileURLWithPath: paths[0]).lastPathComponent
                compactPreviewText = paths.count == 1 ? firstName : "\(firstName) 等 \(paths.count) 项"
            } else {
                compactPreviewText = "文件"
            }
        }

        // 3. Footer metadata
        switch kind {
        case .text, .link:
            if let text {
                if text.utf8.count <= 65_536 {
                    footerMetadata = "\(text.count) 个字符"
                } else {
                    footerMetadata = "约 \(max(1, text.utf8.count / 1024)) KB 文本"
                }
            } else {
                footerMetadata = "0 个字符"
            }
        case .image:
            if let w = imageWidth, let h = imageHeight, w > 0, h > 0 {
                footerMetadata = "\(w) × \(h)"
            } else {
                footerMetadata = "图片"
            }
        case .file:
            let count = filePaths?.count ?? 0
            if count == 1, let first = filePaths?.first {
                let ext = URL(fileURLWithPath: first).pathExtension
                footerMetadata = ext.isEmpty ? "1 个项目" : ".\(ext.lowercased())"
            } else {
                footerMetadata = "\(count) 个文件"
            }
        case .color:
            footerMetadata = text?.uppercased() ?? "颜色"
        }
    }

    public func relativeTimeString(now: Date = Date()) -> String {
        let interval = max(0, Int(now.timeIntervalSince(createdAt)))
        if interval < 45 {
            return "刚刚"
        } else if interval < 3600 {
            let mins = max(1, interval / 60)
            return "\(mins) 分钟前"
        } else if interval < 86400 {
            let hours = interval / 3600
            return "\(hours) 小时前"
        } else if interval < 86400 * 7 {
            let days = interval / 86400
            return "\(days) 天前"
        } else {
            return Self.fallbackDateFormatter.string(from: createdAt)
        }
    }

    public func matchesSearch(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return true }
        if displayTitle.lowercased().contains(q) { return true }
        if kind.displayName.lowercased().contains(q) { return true }
        if let text, text.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil { return true }
        if let sourceAppName, sourceAppName.range(of: q, options: .caseInsensitive) != nil { return true }
        if let filePaths, filePaths.contains(where: { $0.range(of: q, options: .caseInsensitive) != nil }) { return true }
        return false
    }
}

public extension NSColor {
    convenience init?(clipboardHex: String) {
        var hex = clipboardHex.trimmingCharacters(in: .whitespacesAndNewlines)
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6 || hex.count == 8, let value = UInt64(hex, radix: 16) else {
            return nil
        }
        if hex.count == 6 {
            let r = CGFloat((value & 0xFF0000) >> 16) / 255.0
            let g = CGFloat((value & 0x00FF00) >> 8) / 255.0
            let b = CGFloat(value & 0x0000FF) / 255.0
            self.init(srgbRed: r, green: g, blue: b, alpha: 1.0)
        } else {
            let r = CGFloat((value & 0xFF000000) >> 24) / 255.0
            let g = CGFloat((value & 0x00FF0000) >> 16) / 255.0
            let b = CGFloat((value & 0x0000FF00) >> 8) / 255.0
            let a = CGFloat(value & 0x000000FF) / 255.0
            self.init(srgbRed: r, green: g, blue: b, alpha: a)
        }
    }

    var clipboardHexString: String {
        guard let rgb = usingColorSpace(.sRGB) else { return "#3B82F6" }
        let r = Int(round(rgb.redComponent * 255))
        let g = Int(round(rgb.greenComponent * 255))
        let b = Int(round(rgb.blueComponent * 255))
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}
