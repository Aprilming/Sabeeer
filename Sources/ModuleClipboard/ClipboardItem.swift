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
    public var kind: ClipboardItemKind
    public var customTitle: String?
    public var text: String?
    public var rtfDataBase64: String?
    public var htmlString: String?
    public var imageFileName: String?
    public var imageWidth: Int?
    public var imageHeight: Int?
    public var filePaths: [String]?
    public var sourceAppBundleID: String?
    public var sourceAppName: String?
    public var headerColorHex: String
    public var createdAt: Date
    public var pinboardIDs: [UUID]
    public var contentHash: String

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
        contentHash: String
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

    public var footerMetadata: String {
        switch kind {
        case .text, .link:
            let count = text?.count ?? 0
            return "\(count) 个字符"
        case .image:
            if let w = imageWidth, let h = imageHeight, w > 0, h > 0 {
                return "\(w) × \(h)"
            }
            return "图片"
        case .file:
            let count = filePaths?.count ?? 0
            if count == 1, let first = filePaths?.first {
                return URL(fileURLWithPath: first).pathExtension.isEmpty
                    ? "1 个项目"
                    : ".\(URL(fileURLWithPath: first).pathExtension.lowercased())"
            }
            return "\(count) 个文件"
        case .color:
            return text?.uppercased() ?? "颜色"
        }
    }

    public var compactPreviewText: String {
        switch kind {
        case .text, .link, .color:
            let raw = text ?? ""
            let collapsed = raw
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\t", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return collapsed.isEmpty ? "(空白文本)" : collapsed
        case .image:
            if let w = imageWidth, let h = imageHeight, w > 0, h > 0 {
                return "图片 (\(w) × \(h))"
            }
            return "图片"
        case .file:
            guard let paths = filePaths, !paths.isEmpty else { return "文件" }
            let firstName = URL(fileURLWithPath: paths[0]).lastPathComponent
            if paths.count == 1 {
                return firstName
            }
            return "\(firstName) 等 \(paths.count) 项"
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
            let formatter = DateFormatter()
            formatter.dateFormat = "MM-dd HH:mm"
            return formatter.string(from: createdAt)
        }
    }

    public func matchesSearch(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return true }
        if displayTitle.lowercased().contains(q) { return true }
        if kind.displayName.lowercased().contains(q) { return true }
        if let text, text.lowercased().contains(q) { return true }
        if let sourceAppName, sourceAppName.lowercased().contains(q) { return true }
        if let filePaths, filePaths.contains(where: { $0.lowercased().contains(q) }) { return true }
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
