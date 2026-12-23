import Foundation
import MacSaberShared

// MARK: - Thread-Safe Cached Formatters

enum AIQuotaDateFormatters {
    private static let lock = NSLock()

    private static let isoWithFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let hhmmFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let mdHHmmFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "M/d HH:mm"
        return f
    }()

    private static let mmddHHmmFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    static func parseISO8601(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return isoWithFractional.date(from: raw) ?? isoPlain.date(from: raw)
    }

    static func formatISO8601(_ date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        return isoPlain.string(from: date)
    }

    static func formatHHmm(_ date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        return hhmmFormatter.string(from: date)
    }

    static func formatMMddHHmm(_ date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        return mmddHHmmFormatter.string(from: date)
    }

    static func formatShortResetTime(_ date: Date, now: Date = Date()) -> String {
        let cal = Calendar.current
        lock.lock()
        defer { lock.unlock() }
        if cal.isDate(date, inSameDayAs: now) {
            return hhmmFormatter.string(from: date)
        }
        if let tomorrow = cal.date(byAdding: .day, value: 1, to: now),
           cal.isDate(date, inSameDayAs: tomorrow) {
            return "明日 \(hhmmFormatter.string(from: date))"
        }
        return mdHHmmFormatter.string(from: date)
    }
}

public struct AIQuotaGroup: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var fiveHourRemaining: Double?
    public var fiveHourResetTime: String?
    public var weeklyRemaining: Double?
    public var weeklyResetTime: String?

    public init(
        id: String = UUID().uuidString,
        name: String,
        fiveHourRemaining: Double? = nil,
        fiveHourResetTime: String? = nil,
        weeklyRemaining: Double? = nil,
        weeklyResetTime: String? = nil
    ) {
        self.id = id
        self.name = name
        self.fiveHourRemaining = fiveHourRemaining
        self.fiveHourResetTime = fiveHourResetTime
        self.weeklyRemaining = weeklyRemaining
        self.weeklyResetTime = weeklyResetTime
    }

    enum CodingKeys: String, CodingKey {
        case id, name, fiveHourRemaining, fiveHourResetTime, weeklyRemaining, weeklyResetTime
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try c.decode(String.self, forKey: .name)
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        self.fiveHourRemaining = try c.decodeIfPresent(Double.self, forKey: .fiveHourRemaining)
        self.fiveHourResetTime = try c.decodeIfPresent(String.self, forKey: .fiveHourResetTime)
        self.weeklyRemaining = try c.decodeIfPresent(Double.self, forKey: .weeklyRemaining)
        self.weeklyResetTime = try c.decodeIfPresent(String.self, forKey: .weeklyResetTime)
    }

    public var shortName: String {
        let lower = name.lowercased()
        if lower.contains("gemini") { return "Gemini" }
        if lower.contains("codex") { return "Codex" }
        if lower.contains("chatgpt") { return "ChatGPT" }
        if lower.contains("sonnet") { return "Sonnet" }
        if lower.contains("opus") { return "Opus" }
        if lower.contains("claude") { return "Claude" }
        if lower.contains("gpt") { return "GPT" }
        let firstWord = name.split(separator: " ").first.map(String.init) ?? name
        return String(firstWord.prefix(10))
    }

    public var fiveHourPercent: Int? {
        fiveHourRemaining.map { Int((min(max($0, 0), 1) * 100).rounded()) }
    }

    public var weeklyPercent: Int? {
        weeklyRemaining.map { Int((min(max($0, 0), 1) * 100).rounded()) }
    }

    public var primaryPercent: Int? {
        fiveHourPercent ?? weeklyPercent
    }

    public var primaryFraction: Double? {
        fiveHourRemaining ?? weeklyRemaining
    }

    public var fiveHourResetDate: Date? {
        AIQuotaDateFormatters.parseISO8601(fiveHourResetTime)
    }

    public var weeklyResetDate: Date? {
        AIQuotaDateFormatters.parseISO8601(weeklyResetTime)
    }

    public var nextResetDate: Date? {
        let dates = [fiveHourResetDate, weeklyResetDate].compactMap { $0 }
        guard !dates.isEmpty else { return nil }
        let now = Date()
        let upcoming = dates.filter { $0 > now }
        return (upcoming.isEmpty ? dates : upcoming).min()
    }

    public var nextResetShortText: String? {
        nextResetDate.map { AIQuotaDateFormatters.formatShortResetTime($0) }
    }

    public var fiveHourResetShortText: String? {
        fiveHourResetDate.map { AIQuotaDateFormatters.formatShortResetTime($0) }
    }

    public var weeklyResetShortText: String? {
        weeklyResetDate.map { AIQuotaDateFormatters.formatShortResetTime($0) }
    }
}

public struct AIQuotaSnapshot: Codable, Equatable, Sendable {
    public var groups: [AIQuotaGroup]
    public var subtitle: String?
    public var updatedAt: Date

    public init(groups: [AIQuotaGroup], subtitle: String? = nil, updatedAt: Date = Date()) {
        self.groups = groups
        self.subtitle = subtitle
        self.updatedAt = updatedAt
    }

    public var primaryPercent: Int? {
        groups.first?.primaryPercent
    }

    public var updatedTimeText: String {
        AIQuotaDateFormatters.formatHHmm(updatedAt)
    }

    public var summaryText: String {
        var parts: [String] = groups.map { group in
            var segs: [String] = []
            if let p5 = group.fiveHourPercent { segs.append("5h \(p5)%") }
            if let pw = group.weeklyPercent { segs.append("周 \(pw)%") }
            let resetSuffix = group.nextResetShortText.map { "（重置 \($0)）" } ?? ""
            return "\(group.shortName) \(segs.joined(separator: " / "))\(resetSuffix)"
        }
        if let sub = subtitle, !sub.isEmpty {
            parts.append(sub)
        }
        return parts.joined(separator: " · ")
    }

    public var detailedTooltipText: String {
        func formatReset(_ raw: String?) -> String {
            guard let date = AIQuotaDateFormatters.parseISO8601(raw) else { return "" }
            return "（重置 \(AIQuotaDateFormatters.formatMMddHHmm(date))）"
        }

        var lines: [String] = []
        for g in groups {
            var pieces: [String] = []
            if let p5 = g.fiveHourPercent {
                pieces.append("5小时剩余 \(p5)%\(formatReset(g.fiveHourResetTime))")
            }
            if let pw = g.weeklyPercent {
                pieces.append("周剩余 \(pw)%\(formatReset(g.weeklyResetTime))")
            }
            if !pieces.isEmpty {
                lines.append("\(g.name)：\(pieces.joined(separator: "，"))")
            }
        }
        if let sub = subtitle, !sub.isEmpty {
            lines.append(sub)
        }
        lines.append("上次查询：\(updatedTimeText)")
        return lines.joined(separator: "\n")
    }
}

public struct AIQuotaProviderDescriptor: Identifiable, Equatable {
    public var id: String
    public var name: String
    public var shortName: String
    public var symbolName: String
    public var isBuiltIn: Bool
    public var isEnabled: Bool
    public var isCLIInstalled: Bool
    public var refreshInterval: LaunchpadAgyQuotaRefreshInterval
    public var customScript: AIQuotaCustomScript?
}
