import AppKit
import Combine
import Darwin
import Foundation
import IOKit
import IOKit.ps
import IOKit.storage
import MacSaberCore
import MacSaberShared
import ModuleAIQuota

// MARK: - Telemetry Snapshots

public struct LaunchpadClockSnapshot: Equatable, Sendable {
    public var timeText: String
    public var dateText: String
    public var lunarText: String

    public static let placeholder = LaunchpadClockSnapshot(timeText: "--:--", dateText: "", lunarText: "")
}

public struct LaunchpadDiskSnapshot: Equatable, Sendable {
    public var volumeName: String
    public var totalBytes: Int64
    public var availableBytes: Int64
    public var usedBytes: Int64

    public var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(max(Double(usedBytes) / Double(totalBytes), 0), 1)
    }

    public var usedPercent: Int {
        Int((usedFraction * 100).rounded())
    }

    public var usedText: String { Self.formatGB(usedBytes) }
    public var availableText: String { Self.formatGB(availableBytes) }
    public var totalText: String { Self.formatGB(totalBytes) }

    public static let empty = LaunchpadDiskSnapshot(volumeName: "Macintosh HD", totalBytes: 0, availableBytes: 0, usedBytes: 0)

    private static func formatGB(_ bytes: Int64) -> String {
        let gb = Double(bytes) / 1_000_000_000.0
        if gb >= 1000 {
            return String(format: "%.2f TB", gb / 1000.0)
        }
        if gb >= 100 {
            return String(format: "%.0f GB", gb)
        }
        return String(format: "%.1f GB", gb)
    }
}

public struct LaunchpadSSDHealthSnapshot: Equatable, Sendable {
    public var isAvailable: Bool
    public var percentageUsed: Int
    public var availableSparePercent: Int
    public var temperatureCelsius: Int?
    public var dataWrittenTB: Double
    public var dataReadTB: Double
    public var powerOnHours: UInt64
    public var powerCycles: UInt64

    public var healthPercent: Int {
        min(max(100 - percentageUsed, 0), 100)
    }

    public var healthFraction: Double {
        Double(healthPercent) / 100.0
    }

    public var writtenText: String {
        if dataWrittenTB >= 100 {
            return String(format: "%.0f TB", dataWrittenTB)
        }
        if dataWrittenTB >= 1 {
            return String(format: "%.1f TB", dataWrittenTB)
        }
        return String(format: "%.0f GB", dataWrittenTB * 1000.0)
    }

    public var readText: String {
        if dataReadTB >= 100 {
            return String(format: "%.0f TB", dataReadTB)
        }
        if dataReadTB >= 1 {
            return String(format: "%.1f TB", dataReadTB)
        }
        return String(format: "%.0f GB", dataReadTB * 1000.0)
    }

    public var subtitleText: String {
        guard isAvailable else { return "未检测到 NVMe SMART" }
        var parts = ["写入 \(writtenText)"]
        if let t = temperatureCelsius {
            parts.append("\(t)°C")
        }
        return parts.joined(separator: " · ")
    }

    public var tooltipText: String {
        guard isAvailable else { return "当前设备不支持或未读取到 NVMe SMART 信息" }
        var lines: [String] = [
            "SSD 损耗 \(percentageUsed)%（健康度 \(healthPercent)%）· 备用块 \(availableSparePercent)%",
            String(format: "累计写入 %.2f TB · 累计读取 %.2f TB", dataWrittenTB, dataReadTB),
        ]
        var extra: [String] = []
        if let t = temperatureCelsius {
            extra.append("温度 \(t)°C")
        }
        if powerOnHours > 0 {
            extra.append("通电 \(powerOnHours) 小时")
        }
        if powerCycles > 0 {
            extra.append("通电 \(powerCycles) 次")
        }
        if !extra.isEmpty {
            lines.append(extra.joined(separator: " · "))
        }
        return lines.joined(separator: "\n")
    }

    public static let empty = LaunchpadSSDHealthSnapshot(
        isAvailable: false,
        percentageUsed: 0,
        availableSparePercent: 100,
        temperatureCelsius: nil,
        dataWrittenTB: 0,
        dataReadTB: 0,
        powerOnHours: 0,
        powerCycles: 0
    )
}

public struct LaunchpadBatterySnapshot: Equatable, Sendable {
    public var hasBattery: Bool
    public var percentage: Int
    public var isCharging: Bool
    public var isExternalConnected: Bool
    public var isFullyCharged: Bool
    public var temperatureCelsius: Double?
    public var powerWatts: Double?
    public var timeRemainingMinutes: Int?
    public var healthPercent: Int?

    public var statusSubtitle: String {
        if !hasBattery {
            return "外接电源 · 台式 Mac"
        }
        var parts: [String] = []
        if isCharging {
            if let w = powerWatts, abs(w) >= 0.5 {
                parts.append(String(format: "充电 %.0fW", abs(w)))
            } else {
                parts.append("充电中")
            }
        } else if isFullyCharged {
            parts.append("已充满")
        } else if isExternalConnected {
            parts.append("电源供电")
        } else if let mins = timeRemainingMinutes, mins > 0, mins < 24 * 60 {
            let h = mins / 60
            let m = mins % 60
            parts.append(h > 0 ? "约 \(h)h\(m)m" : "约 \(m)m")
        } else {
            parts.append("使用电池")
        }
        if let t = temperatureCelsius {
            parts.append(String(format: "%.0f°C", t))
        }
        return parts.joined(separator: " · ")
    }

    public static let empty = LaunchpadBatterySnapshot(
        hasBattery: false,
        percentage: 100,
        isCharging: false,
        isExternalConnected: true,
        isFullyCharged: true,
        temperatureCelsius: nil,
        powerWatts: nil,
        timeRemainingMinutes: nil,
        healthPercent: nil
    )
}

public struct LaunchpadSystemSnapshot: Equatable, Sendable {
    public var cpuUsageFraction: Double
    public var memoryUsedBytes: UInt64
    public var memoryTotalBytes: UInt64

    public var cpuPercent: Int {
        Int((min(max(cpuUsageFraction, 0), 1) * 100).rounded())
    }

    public var memoryFraction: Double {
        guard memoryTotalBytes > 0 else { return 0 }
        return min(max(Double(memoryUsedBytes) / Double(memoryTotalBytes), 0), 1)
    }

    public var memoryUsedGBText: String {
        let gb = Double(memoryUsedBytes) / 1_073_741_824.0
        return String(format: "%.1f", gb)
    }

    public var memoryTotalGBText: String {
        let gb = Double(memoryTotalBytes) / 1_073_741_824.0
        return String(format: "%.0f GB", gb)
    }

    public static let empty = LaunchpadSystemSnapshot(
        cpuUsageFraction: 0,
        memoryUsedBytes: 0,
        memoryTotalBytes: ProcessInfo.processInfo.physicalMemory
    )
}

public struct LaunchpadNetworkSnapshot: Equatable, Sendable {
    public var downloadBytesPerSec: Double
    public var uploadBytesPerSec: Double
    public var localIP: String

    public var downloadText: String { Self.formatRate(downloadBytesPerSec) }
    public var uploadText: String { Self.formatRate(uploadBytesPerSec) }

    public static let empty = LaunchpadNetworkSnapshot(downloadBytesPerSec: 0, uploadBytesPerSec: 0, localIP: "--")

    private static func formatRate(_ bps: Double) -> String {
        if bps < 1024 {
            return "0 KB/s"
        } else if bps < 1024 * 1024 {
            return String(format: "%.0f KB/s", bps / 1024.0)
        } else {
            return String(format: "%.1f MB/s", bps / (1024.0 * 1024.0))
        }
    }
}

public struct LaunchpadWeatherSnapshot: Codable, Equatable, Sendable {
    public var cityName: String
    public var queryCity: String
    public var temperatureCelsius: Double
    public var highCelsius: Double?
    public var lowCelsius: Double?
    public var humidityPercent: Int?
    public var conditionText: String
    public var symbolName: String
    public var updatedAt: Date

    public var temperatureText: String {
        "\(Int(temperatureCelsius.rounded()))°"
    }

    public var highLowText: String {
        if let hi = highCelsius, let lo = lowCelsius {
            return "\(Int(lo.rounded()))°~\(Int(hi.rounded()))°"
        }
        if let hum = humidityPercent {
            return "湿度 \(hum)%"
        }
        return ""
    }
}

public typealias LaunchpadAgyQuotaGroup = AIQuotaGroup
public typealias LaunchpadAgyQuotaSnapshot = AIQuotaSnapshot

// MARK: - Widget Telemetry Store (Zero-Idle, Background-Sampled)

@MainActor
public final class LaunchpadWidgetStore: ObservableObject {
    public static let shared = LaunchpadWidgetStore()

    @Published public private(set) var clock: LaunchpadClockSnapshot = .placeholder
    @Published public private(set) var disk: LaunchpadDiskSnapshot = .empty
    @Published public private(set) var ssdHealth: LaunchpadSSDHealthSnapshot = .empty
    @Published public private(set) var battery: LaunchpadBatterySnapshot = .empty
    @Published public private(set) var system: LaunchpadSystemSnapshot = .empty
    @Published public private(set) var network: LaunchpadNetworkSnapshot = .empty
    @Published public private(set) var weather: LaunchpadWeatherSnapshot? = nil
    @Published public private(set) var isLoadingWeather: Bool = false
    @Published public private(set) var weatherErrorMessage: String? = nil

    // Shared AI quota views delegated to AIQuotaStore.shared (no duplicate processes or caches)
    public var agyQuota: AIQuotaSnapshot? { AIQuotaStore.shared.snapshots["agy"] }
    public var isLoadingAgyQuota: Bool { AIQuotaStore.shared.loadingIDs.contains("agy") }
    public var agyQuotaErrorMessage: String? { AIQuotaStore.shared.errors["agy"] }
    public var agyCLIInstalled: Bool { AIQuotaStore.shared.agyInstalled }
    public var agyNonCLIDetected: Bool { AIQuotaStore.shared.agyNonCLIDetected }
    public var isCheckingAgyCLI: Bool { AIQuotaStore.shared.isCheckingCLIs }

    public var codexQuota: AIQuotaSnapshot? { AIQuotaStore.shared.snapshots["codex"] }
    public var isLoadingCodexQuota: Bool { AIQuotaStore.shared.loadingIDs.contains("codex") }
    public var codexQuotaErrorMessage: String? { AIQuotaStore.shared.errors["codex"] }
    public var codexCLIInstalled: Bool { AIQuotaStore.shared.codexInstalled }
    public var isCheckingCodexCLI: Bool { AIQuotaStore.shared.isCheckingCLIs }

    public var claudeQuota: AIQuotaSnapshot? { AIQuotaStore.shared.snapshots["claude"] }
    public var isLoadingClaudeQuota: Bool { AIQuotaStore.shared.loadingIDs.contains("claude") }
    public var claudeQuotaErrorMessage: String? { AIQuotaStore.shared.errors["claude"] }
    public var claudeCLIInstalled: Bool { AIQuotaStore.shared.claudeInstalled }
    public var isCheckingClaudeCLI: Bool { AIQuotaStore.shared.isCheckingCLIs }

    private var timer: Timer?
    private var isLiveActive = false
    private var isLocalSamplingInFlight = false
    private let sampleQueue = DispatchQueue(label: "com.ming.sabeeer.launchpad.widgets", qos: .utility)
    private var prevCPUTicks: (user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)?
    private var prevNetSample: (inBytes: UInt64, outBytes: UInt64, timestamp: TimeInterval)?
    private var lastDiskSampleAt: Date?
    private var lastBatterySampleAt: Date?
    private var lastSSDHealthSampleAt: Date?
    private var weatherTask: Task<Void, Never>?
    private var configCancellable: AnyCancellable?
    private var aiQuotaStoreCancellable: AnyCancellable?
    private var agyConfigCancellable: AnyCancellable?
    private var codexConfigCancellable: AnyCancellable?
    private var claudeConfigCancellable: AnyCancellable?

    private init() {
        loadWeatherCache()
        observeWeatherCityChange()
        observeAIQuotaConfigChanges()
        // Forward shared AIQuotaStore updates so Launchpad widget cards & settings stay in sync
        aiQuotaStoreCancellable = AIQuotaStore.shared.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
    }

    private func observeWeatherCityChange() {
        configCancellable = ConfigStore.shared.$config
            .map(\.launchpad.weatherCity)
            .removeDuplicates()
            .dropFirst()
            .debounce(for: .milliseconds(600), scheduler: RunLoop.main)
            .sink { [weak self] newCity in
                guard let self else { return }
                let cfg = ConfigStore.shared.config.launchpad
                if cfg.widgetsEnabled && cfg.enabledWidgets.contains(.weather) {
                    self.refreshWeather(cityOverride: newCity, force: true)
                }
            }
    }

    private func observeAIQuotaConfigChanges() {
        agyConfigCancellable = ConfigStore.shared.$config
            .map(\.launchpad.agyQuotaRefreshInterval)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                self?.refreshAgyQuotaIfStale()
            }

        codexConfigCancellable = ConfigStore.shared.$config
            .map(\.launchpad.codexQuotaRefreshInterval)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                self?.refreshCodexQuotaIfStale()
            }

        claudeConfigCancellable = ConfigStore.shared.$config
            .map(\.launchpad.claudeQuotaRefreshInterval)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                self?.refreshClaudeQuotaIfStale()
            }
    }

    // MARK: - Live Lifecycle (Only Polls While Launchpad Is Visible!)

    public func startLiveUpdates() {
        let cfg = ConfigStore.shared.config.launchpad
        guard cfg.widgetsEnabled && !cfg.enabledWidgets.isEmpty else {
            stopLiveUpdates()
            return
        }
        isLiveActive = true
        refreshLocalMetricsNow(force: true)
        refreshWeatherIfStale()
        refreshAgyQuotaIfStale()
        refreshCodexQuotaIfStale()
        refreshClaudeQuotaIfStale()

        if timer == nil {
            let t = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshLocalMetricsNow(force: false)
                    self?.refreshAgyQuotaIfStale()
                    self?.refreshCodexQuotaIfStale()
                    self?.refreshClaudeQuotaIfStale()
                }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    public func stopLiveUpdates() {
        isLiveActive = false
        timer?.invalidate()
        timer = nil
        prevNetSample = nil
    }

    public func refreshLocalMetricsNow(force: Bool = false) {
        let cfg = ConfigStore.shared.config.launchpad
        let active = Set(cfg.enabledWidgets)

        if active.contains(.clock) || active.contains(.analogClock) || active.contains(.digitalClock) {
            let newClock = Self.sampleClock()
            if clock != newClock { clock = newClock }
        }

        // Prevent queuing overlapping background sampling passes if a previous pass is still running.
        guard !isLocalSamplingInFlight else { return }

        let now = Date()
        let needDisk = active.contains(.disk) && (
            force || (lastDiskSampleAt.map { now.timeIntervalSince($0) >= 15 } ?? true)
        )
        let needSSDHealth = active.contains(.ssdHealth) && (
            lastSSDHealthSampleAt.map { now.timeIntervalSince($0) >= 60 } ?? true
        )
        let needBattery = active.contains(.battery) && (
            force || (lastBatterySampleAt.map { now.timeIntervalSince($0) >= 10 } ?? true)
        )
        let needSystem = active.contains(.system)
        let needNetwork = active.contains(.network)

        guard needDisk || needSSDHealth || needBattery || needSystem || needNetwork else { return }

        if needDisk { lastDiskSampleAt = now }
        if needSSDHealth { lastSSDHealthSampleAt = now }
        if needBattery { lastBatterySampleAt = now }

        let prevCPU = prevCPUTicks
        let prevNet = prevNetSample
        isLocalSamplingInFlight = true

        sampleQueue.async { [weak self] in
            let diskVal = needDisk ? Self.sampleDisk() : nil
            let ssdVal = needSSDHealth ? Self.sampleSSDHealth() : nil
            let batteryVal = needBattery ? Self.sampleBattery() : nil
            let sysRes = needSystem ? Self.sampleSystem(prevCPU: prevCPU) : nil
            let netRes = needNetwork ? Self.sampleNetwork(prevSample: prevNet) : nil

            DispatchQueue.main.async {
                guard let self else { return }
                self.isLocalSamplingInFlight = false
                if let diskVal, self.disk != diskVal { self.disk = diskVal }
                if let ssdVal, (ssdVal.isAvailable || !self.ssdHealth.isAvailable), self.ssdHealth != ssdVal {
                    self.ssdHealth = ssdVal
                }
                if let batteryVal, self.battery != batteryVal { self.battery = batteryVal }
                if let (sysVal, newCPU) = sysRes {
                    self.prevCPUTicks = newCPU
                    if self.system != sysVal { self.system = sysVal }
                }
                if let (netVal, newNet) = netRes {
                    self.prevNetSample = newNet
                    if self.network != netVal { self.network = netVal }
                }
            }
        }
    }

    // MARK: - Weather Fetching & Caching

    public func refreshWeatherIfStale() {
        let cfg = ConfigStore.shared.config.launchpad
        guard cfg.widgetsEnabled && cfg.enabledWidgets.contains(.weather) else { return }
        let query = cfg.weatherCity.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cached = weather,
           cached.queryCity.caseInsensitiveCompare(query) == .orderedSame,
           Date().timeIntervalSince(cached.updatedAt) < 20 * 60 {
            return
        }
        refreshWeather(cityOverride: query, force: false)
    }

    public func refreshWeather(cityOverride: String? = nil, force: Bool = true) {
        let query = (cityOverride ?? ConfigStore.shared.config.launchpad.weatherCity)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !force && isLoadingWeather { return }

        weatherTask?.cancel()
        isLoadingWeather = true
        weatherErrorMessage = nil

        weatherTask = Task { [weak self] in
            let result = await LaunchpadWeatherFetcher.fetch(cityQuery: query)
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.isLoadingWeather = false
                switch result {
                case .success(let snapshot):
                    self.weather = snapshot
                    self.weatherErrorMessage = nil
                    self.saveWeatherCache(snapshot)
                case .failure(let err):
                    self.weatherErrorMessage = err.localizedDescription
                }
            }
        }
    }

    private func loadWeatherCache() {
        let url = MacSaberConstants.launchpadWeatherCacheFileURL
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(LaunchpadWeatherSnapshot.self, from: data)
        else { return }
        self.weather = decoded
    }

    private func saveWeatherCache(_ snapshot: LaunchpadWeatherSnapshot) {
        try? FileManager.default.createDirectory(
            at: MacSaberConstants.launchpadDirectory,
            withIntermediateDirectories: true
        )
        if let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: MacSaberConstants.launchpadWeatherCacheFileURL, options: .atomic)
        }
    }

    // MARK: - AI Quota Delegation (Shared with AIQuotaStore.shared)

    public func refreshAllAICLIAvailability(allowLoginShell: Bool = false) {
        AIQuotaStore.shared.refreshCLIAvailability(
            allowLoginShell: allowLoginShell,
            allowInteractiveShell: allowLoginShell,
            forceRefresh: allowLoginShell
        )
    }

    public func isAICLIInstalled(for kind: LaunchpadWidgetKind) -> Bool {
        switch kind {
        case .agyQuota: return AIQuotaStore.shared.agyInstalled
        case .codexQuota: return AIQuotaStore.shared.codexInstalled
        case .claudeQuota: return AIQuotaStore.shared.claudeInstalled
        default: return true
        }
    }

    public func refreshAgyQuotaIfStale() {
        let cfg = ConfigStore.shared.config.launchpad
        guard cfg.widgetsEnabled && cfg.enabledWidgets.contains(.agyQuota) else { return }
        AIQuotaStore.shared.refreshIfStale(providerID: "agy", interval: cfg.agyQuotaRefreshInterval)
    }

    public func refreshAgyQuota(force: Bool = true) {
        AIQuotaStore.shared.refresh(providerID: "agy", force: force)
    }

    public func refreshCodexQuotaIfStale() {
        let cfg = ConfigStore.shared.config.launchpad
        guard cfg.widgetsEnabled && cfg.enabledWidgets.contains(.codexQuota) else { return }
        AIQuotaStore.shared.refreshIfStale(providerID: "codex", interval: cfg.codexQuotaRefreshInterval)
    }

    public func refreshCodexQuota(force: Bool = true) {
        AIQuotaStore.shared.refresh(providerID: "codex", force: force)
    }

    public func refreshClaudeQuotaIfStale() {
        let cfg = ConfigStore.shared.config.launchpad
        guard cfg.widgetsEnabled && cfg.enabledWidgets.contains(.claudeQuota) else { return }
        AIQuotaStore.shared.refreshIfStale(providerID: "claude", interval: cfg.claudeQuotaRefreshInterval)
    }

    public func refreshClaudeQuota(force: Bool = true) {
        AIQuotaStore.shared.refresh(providerID: "claude", force: force)
    }

    // MARK: - Native Collectors

    nonisolated private static let clockFormatterLock = NSLock()
    nonisolated private static let clockTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
    nonisolated private static let clockDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 EEE"
        return f
    }()

    nonisolated public static func sampleClock(date: Date = Date()) -> LaunchpadClockSnapshot {
        clockFormatterLock.lock()
        let timeStr = clockTimeFormatter.string(from: date)
        let dateStr = clockDateFormatter.string(from: date)
        clockFormatterLock.unlock()

        let lunarStr = formatChineseLunarDate(date)
        return LaunchpadClockSnapshot(timeText: timeStr, dateText: dateStr, lunarText: lunarStr)
    }

    nonisolated private static func formatChineseLunarDate(_ date: Date) -> String {
        let cal = Calendar(identifier: .chinese)
        let comps = cal.dateComponents([.month, .day], from: date)
        let months = ["正月", "二月", "三月", "四月", "五月", "六月", "七月", "八月", "九月", "十月", "冬月", "腊月"]
        let days = [
            "初一", "初二", "初三", "初四", "初五", "初六", "初七", "初八", "初九", "初十",
            "十一", "十二", "十三", "十四", "十五", "十六", "十七", "十八", "十九", "二十",
            "廿一", "廿二", "廿三", "廿四", "廿五", "廿六", "廿七", "廿八", "廿九", "三十",
        ]
        guard let m = comps.month, m >= 1, m <= 12, let d = comps.day, d >= 1, d <= 30 else {
            return ""
        }
        let leapPrefix = (comps.isLeapMonth == true) ? "闰" : ""
        return "\(leapPrefix)\(months[m - 1])\(days[d - 1])"
    }

    nonisolated public static func sampleDisk() -> LaunchpadDiskSnapshot {
        let rootURL = URL(fileURLWithPath: "/")
        guard let values = try? rootURL.resourceValues(forKeys: [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ]) else {
            return .empty
        }
        let total = Int64(values.volumeTotalCapacity ?? 0)
        let avail = values.volumeAvailableCapacityForImportantUsage ?? Int64(values.volumeAvailableCapacity ?? 0)
        let used = max(0, total - avail)
        let name = values.volumeName ?? "Macintosh HD"
        return LaunchpadDiskSnapshot(volumeName: name, totalBytes: total, availableBytes: avail, usedBytes: used)
    }

    nonisolated public static func sampleSSDHealth() -> LaunchpadSSDHealthSnapshot {
        // Official Apple IOKit NVMe SMART UUIDs (NVMeSMARTLibExternal.h)
        let userClientTypeUUID = CFUUIDGetConstantUUIDWithBytes(
            nil,
            0xAA, 0x0F, 0xA6, 0xF9, 0xC2, 0xD6, 0x45, 0x7F,
            0xB1, 0x0B, 0x59, 0xA1, 0x32, 0x53, 0x29, 0x2F
        )
        let plugInInterfaceUUID = CFUUIDGetConstantUUIDWithBytes(
            nil,
            0xC2, 0x44, 0xE8, 0x58, 0x10, 0x9C, 0x11, 0xD4,
            0x91, 0xD4, 0x00, 0x50, 0xE4, 0xC6, 0x42, 0x6F
        )
        let smartInterfaceUUID = CFUUIDGetConstantUUIDWithBytes(
            nil,
            0xCC, 0xD1, 0xDB, 0x19, 0xFD, 0x9A, 0x4D, 0xAF,
            0xBF, 0x95, 0x12, 0x45, 0x4B, 0x23, 0x0A, 0xB6
        )

        typealias SMARTReadDataFunc = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> IOReturn
        typealias ReleaseFunc = @convention(c) (UnsafeMutableRawPointer?) -> UInt32

        struct NVMeSMARTVTable {
            var _reserved: UnsafeMutableRawPointer?
            var QueryInterface: UnsafeMutableRawPointer?
            var AddRef: UnsafeMutableRawPointer?
            var Release: ReleaseFunc?
            var version: UInt16
            var revision: UInt16
            var SMARTReadData: SMARTReadDataFunc?
        }

        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault,
            IOServiceMatching("IONVMeBlockStorageDevice"),
            &iter
        ) == KERN_SUCCESS else {
            return .empty
        }
        defer { IOObjectRelease(iter) }

        var service = IOIteratorNext(iter)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iter)
            }

            var plugInPtr: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
            var score: Int32 = 0
            let kr = IOCreatePlugInInterfaceForService(
                service,
                userClientTypeUUID,
                plugInInterfaceUUID,
                &plugInPtr,
                &score
            )
            guard kr == KERN_SUCCESS, let plugIn = plugInPtr, let vtable = plugIn.pointee?.pointee else {
                continue
            }
            defer { _ = IODestroyPlugInInterface(plugIn) }

            var smartRaw: LPVOID?
            let hr = vtable.QueryInterface(plugIn, CFUUIDGetUUIDBytes(smartInterfaceUUID), &smartRaw)
            guard hr == S_OK, let smartPtr = smartRaw else { continue }

            let smartVTable = smartPtr
                .assumingMemoryBound(to: UnsafeMutablePointer<NVMeSMARTVTable>.self)
                .pointee
                .pointee
            defer { _ = smartVTable.Release?(smartPtr) }

            var buf = [UInt8](repeating: 0, count: 512)
            let rr = smartVTable.SMARTReadData?(smartPtr, &buf) ?? kIOReturnError
            guard rr == KERN_SUCCESS else { continue }

            let tempK = UInt16(buf[1]) | (UInt16(buf[2]) << 8)
            let tempC: Int? = (tempK > 200 && tempK < 450) ? (Int(tempK) - 273) : nil
            let availSpare = Int(buf[3])
            let pctUsed = Int(buf[5])

            func readU64LE(_ offset: Int) -> UInt64 {
                var v: UInt64 = 0
                for i in 0..<8 {
                    v |= UInt64(buf[offset + i]) << (i * 8)
                }
                return v
            }

            let unitsRead = readU64LE(32)
            let unitsWritten = readU64LE(48)
            let powerCycles = readU64LE(112)
            let powerOnHours = readU64LE(128)
            let tbRead = Double(unitsRead) * 512_000.0 / 1_000_000_000_000.0
            let tbWritten = Double(unitsWritten) * 512_000.0 / 1_000_000_000_000.0

            return LaunchpadSSDHealthSnapshot(
                isAvailable: true,
                percentageUsed: pctUsed,
                availableSparePercent: availSpare,
                temperatureCelsius: tempC,
                dataWrittenTB: tbWritten,
                dataReadTB: tbRead,
                powerOnHours: powerOnHours,
                powerCycles: powerCycles
            )
        }
        return .empty
    }

    nonisolated public static func sampleBattery() -> LaunchpadBatterySnapshot {
        var hasBattery = false
        var percentage = 100
        var isCharging = false
        var isExternal = true
        var isFull = false
        var timeRemaining: Int? = nil

        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for ps in list {
                guard let desc = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                      (desc[kIOPSTypeKey as String] as? String) == (kIOPSInternalBatteryType as String)
                else { continue }
                hasBattery = true
                let cur = desc[kIOPSCurrentCapacityKey as String] as? Int ?? 0
                let maxCap = desc[kIOPSMaxCapacityKey as String] as? Int ?? 100
                if maxCap > 0 {
                    percentage = min(max(Int((Double(cur) / Double(maxCap) * 100.0).rounded()), 0), 100)
                }
                isCharging = (desc[kIOPSIsChargingKey as String] as? Bool) ?? false
                isFull = (desc[kIOPSIsChargedKey as String] as? Bool) ?? false
                let state = desc[kIOPSPowerSourceStateKey as String] as? String
                isExternal = (state == kIOPSACPowerValue as String)
                if !isCharging, let tte = desc[kIOPSTimeToEmptyKey as String] as? Int, tte > 0 {
                    timeRemaining = tte
                } else if isCharging, let ttf = desc[kIOPSTimeToFullChargeKey as String] as? Int, ttf > 0 {
                    timeRemaining = ttf
                }
            }
        }

        var tempCelsius: Double? = nil
        var powerWatts: Double? = nil
        var healthPercent: Int? = nil

        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if service != 0 {
            defer { IOObjectRelease(service) }
            var propsRef: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let props = propsRef?.takeRetainedValue() as? [String: Any] {
                let battData = (props["BatteryData"] as? [String: Any]) ?? [:]
                tempCelsius = readAppleSiliconBatteryTemp(service: service, topProps: props, battData: battData)

                if let voltageMV = intFromAny(props["Voltage"]) ?? intFromAny(battData["Voltage"]),
                   let ampRaw = signedIntFromAny(props["InstantAmperage"]) ?? signedIntFromAny(props["Amperage"]) {
                    powerWatts = (Double(voltageMV) / 1000.0) * (Double(ampRaw) / 1000.0)
                }
                let nominalCap = intFromAny(props["NominalChargeCapacity"])
                    ?? intFromAny(props["AppleRawMaxCapacity"])
                    ?? intFromAny(battData["NominalChargeCapacity"])
                if let maxCap = nominalCap,
                   let designCap = intFromAny(props["DesignCapacity"]) ?? intFromAny(battData["DesignCapacity"]),
                   maxCap > 200,
                   designCap > 200 {
                    healthPercent = min(100, max(0, Int((Double(maxCap) / Double(designCap) * 100.0).rounded())))
                }
                if let ext = props["ExternalConnected"] as? Bool {
                    isExternal = ext
                }
            }
        }

        return LaunchpadBatterySnapshot(
            hasBattery: hasBattery,
            percentage: percentage,
            isCharging: isCharging,
            isExternalConnected: isExternal,
            isFullyCharged: isFull,
            temperatureCelsius: tempCelsius,
            powerWatts: powerWatts,
            timeRemainingMinutes: timeRemaining,
            healthPercent: healthPercent
        )
    }

    nonisolated private static func intFromAny(_ value: Any?) -> Int? {
        if let n = value as? NSNumber { return n.intValue }
        if let i = value as? Int { return i }
        return nil
    }

    nonisolated private static func signedIntFromAny(_ value: Any?) -> Int? {
        if let n = value as? NSNumber { return Int(truncatingIfNeeded: n.int64Value) }
        if let i = value as? Int { return i }
        return nil
    }

    nonisolated private static func parseBatteryTemp(_ raw: Int) -> Double? {
        guard raw > 0 else { return nil }
        if raw > 20000 {
            let c = (Double(raw) / 100.0) - 273.15
            return (c > -20 && c < 100) ? c : nil
        }
        if raw > 200 {
            let c = Double(raw) / 100.0
            return (c > -20 && c < 100) ? c : nil
        }
        let c = Double(raw)
        return (c > -20 && c < 100) ? c : nil
    }

    nonisolated private static func readAppleSiliconBatteryTemp(
        service: io_service_t,
        topProps: [String: Any],
        battData: [String: Any]
    ) -> Double? {
        if let raw = intFromAny(topProps["Temperature"]), let c = parseBatteryTemp(raw) {
            return c
        }
        if let raw = intFromAny(battData["Temperature"]) ?? intFromAny(battData["VirtualTemperature"]),
           let c = parseBatteryTemp(raw) {
            return c
        }
        var iterator: io_iterator_t = 0
        if IORegistryEntryGetChildIterator(service, kIOServicePlane, &iterator) == kIOReturnSuccess {
            defer { IOObjectRelease(iterator) }
            var child = IOIteratorNext(iterator)
            while child != 0 {
                defer {
                    IOObjectRelease(child)
                    child = IOIteratorNext(iterator)
                }
                var childPropsRef: Unmanaged<CFMutableDictionary>?
                if IORegistryEntryCreateCFProperties(child, &childPropsRef, kCFAllocatorDefault, 0) == kIOReturnSuccess,
                   let childProps = childPropsRef?.takeRetainedValue() as? [String: Any],
                   let childBattData = childProps["BatteryData"] as? [String: Any],
                   let raw = intFromAny(childBattData["Temperature"]) ?? intFromAny(childBattData["VirtualTemperature"]),
                   let c = parseBatteryTemp(raw) {
                    return c
                }
            }
        }
        return nil
    }

    nonisolated public static func sampleSystem(
        prevCPU: (user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)?
    ) -> (LaunchpadSystemSnapshot, (user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)) {
        // CPU load info via host_statistics
        var cpuLoad = host_cpu_load_info_data_t()
        var cpuCount = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let cpuResult = withUnsafeMutablePointer(to: &cpuLoad) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(cpuCount)) { intPtr in
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, intPtr, &cpuCount)
            }
        }

        var currentTicks = prevCPU ?? (0, 0, 0, 0)
        var cpuUsage: Double = 0
        if cpuResult == KERN_SUCCESS {
            let user = UInt64(cpuLoad.cpu_ticks.0)
            let sys = UInt64(cpuLoad.cpu_ticks.1)
            let idle = UInt64(cpuLoad.cpu_ticks.2)
            let nice = UInt64(cpuLoad.cpu_ticks.3)
            currentTicks = (user, sys, idle, nice)

            if let prev = prevCPU {
                let dUser = user >= prev.user ? user - prev.user : 0
                let dSys = sys >= prev.system ? sys - prev.system : 0
                let dIdle = idle >= prev.idle ? idle - prev.idle : 0
                let dNice = nice >= prev.nice ? nice - prev.nice : 0
                let total = dUser + dSys + dIdle + dNice
                if total > 0 {
                    cpuUsage = Double(dUser + dSys + dNice) / Double(total)
                }
            }
        }

        // Memory usage via host_statistics64
        var vmStats = vm_statistics64_data_t()
        var vmCount = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let vmResult = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) { intPtr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPtr, &vmCount)
            }
        }

        let totalMem = ProcessInfo.processInfo.physicalMemory
        var usedMem: UInt64 = 0
        if vmResult == KERN_SUCCESS {
            let pageSize = UInt64(sysconf(_SC_PAGESIZE))
            let active = UInt64(vmStats.active_count) * pageSize
            let wired = UInt64(vmStats.wire_count) * pageSize
            let compressed = UInt64(vmStats.compressor_page_count) * pageSize
            usedMem = min(totalMem, active + wired + compressed)
        }

        let snap = LaunchpadSystemSnapshot(
            cpuUsageFraction: cpuUsage,
            memoryUsedBytes: usedMem,
            memoryTotalBytes: totalMem
        )
        return (snap, currentTicks)
    }

    nonisolated public static func sampleNetwork(
        prevSample: (inBytes: UInt64, outBytes: UInt64, timestamp: TimeInterval)?
    ) -> (LaunchpadNetworkSnapshot, (inBytes: UInt64, outBytes: UInt64, timestamp: TimeInterval)) {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        var totalIn: UInt64 = 0
        var totalOut: UInt64 = 0
        var localIP = "--"

        if getifaddrs(&ifaddr) == 0, let first = ifaddr {
            defer { freeifaddrs(ifaddr) }
            var ptr: UnsafeMutablePointer<ifaddrs>? = first
            while let current = ptr {
                let flags = Int32(current.pointee.ifa_flags)
                let isUp = (flags & IFF_UP) != 0
                let isLoopback = (flags & IFF_LOOPBACK) != 0
                let name = String(cString: current.pointee.ifa_name)

                if isUp && !isLoopback && name.hasPrefix("en"), let addr = current.pointee.ifa_addr {
                    let family = Int32(addr.pointee.sa_family)
                    if family == AF_LINK, let dataPtr = current.pointee.ifa_data {
                        let ifData = dataPtr.assumingMemoryBound(to: if_data.self).pointee
                        totalIn += UInt64(ifData.ifi_ibytes)
                        totalOut += UInt64(ifData.ifi_obytes)
                    } else if family == AF_INET && localIP == "--" {
                        var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                        if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST) == 0 {
                            let ip = String(cString: hostname)
                            if !ip.hasPrefix("169.254.") {
                                localIP = ip
                            }
                        }
                    }
                }
                ptr = current.pointee.ifa_next
            }
        }

        let now = CFAbsoluteTimeGetCurrent()
        var downRate: Double = 0
        var upRate: Double = 0
        if let prev = prevSample {
            let dt = now - prev.timestamp
            if dt > 0.1 {
                if totalIn >= prev.inBytes {
                    downRate = Double(totalIn - prev.inBytes) / dt
                }
                if totalOut >= prev.outBytes {
                    upRate = Double(totalOut - prev.outBytes) / dt
                }
            }
        }

        let snap = LaunchpadNetworkSnapshot(
            downloadBytesPerSec: downRate,
            uploadBytesPerSec: upRate,
            localIP: localIP
        )
        return (snap, (totalIn, totalOut, now))
    }
}

// MARK: - Multi-Provider Async Weather Fetcher (Open-Meteo + Instant City Table + wttr.in Fallback)

private enum LaunchpadWeatherFetcher {
    struct CityCoord {
        let name: String
        let lat: Double
        let lon: Double
    }

    /// Instant zero-latency built-in lookup for major Chinese & international cities.
    private static let builtInCities: [String: CityCoord] = [
        "北京": CityCoord(name: "北京", lat: 39.9042, lon: 116.4074),
        "beijing": CityCoord(name: "北京", lat: 39.9042, lon: 116.4074),
        "上海": CityCoord(name: "上海", lat: 31.2304, lon: 121.4737),
        "shanghai": CityCoord(name: "上海", lat: 31.2304, lon: 121.4737),
        "广州": CityCoord(name: "广州", lat: 23.1291, lon: 113.2644),
        "guangzhou": CityCoord(name: "广州", lat: 23.1291, lon: 113.2644),
        "深圳": CityCoord(name: "深圳", lat: 22.5431, lon: 114.0579),
        "shenzhen": CityCoord(name: "深圳", lat: 22.5431, lon: 114.0579),
        "杭州": CityCoord(name: "杭州", lat: 30.2741, lon: 120.1551),
        "hangzhou": CityCoord(name: "杭州", lat: 30.2741, lon: 120.1551),
        "成都": CityCoord(name: "成都", lat: 30.5728, lon: 104.0668),
        "chengdu": CityCoord(name: "成都", lat: 30.5728, lon: 104.0668),
        "武汉": CityCoord(name: "武汉", lat: 30.5928, lon: 114.3055),
        "wuhan": CityCoord(name: "武汉", lat: 30.5928, lon: 114.3055),
        "南京": CityCoord(name: "南京", lat: 32.0603, lon: 118.7969),
        "nanjing": CityCoord(name: "南京", lat: 32.0603, lon: 118.7969),
        "西安": CityCoord(name: "西安", lat: 34.3416, lon: 108.9398),
        "xian": CityCoord(name: "西安", lat: 34.3416, lon: 108.9398),
        "重庆": CityCoord(name: "重庆", lat: 29.4316, lon: 106.9123),
        "chongqing": CityCoord(name: "重庆", lat: 29.4316, lon: 106.9123),
        "天津": CityCoord(name: "天津", lat: 39.3434, lon: 117.3616),
        "苏州": CityCoord(name: "苏州", lat: 31.2989, lon: 120.5853),
        "长沙": CityCoord(name: "长沙", lat: 28.2282, lon: 112.9388),
        "郑州": CityCoord(name: "郑州", lat: 34.7466, lon: 113.6253),
        "青岛": CityCoord(name: "青岛", lat: 36.0671, lon: 120.3826),
        "厦门": CityCoord(name: "厦门", lat: 24.4798, lon: 118.0894),
        "沈阳": CityCoord(name: "沈阳", lat: 41.8057, lon: 123.4315),
        "大连": CityCoord(name: "大连", lat: 38.9140, lon: 121.6147),
        "哈尔滨": CityCoord(name: "哈尔滨", lat: 45.8038, lon: 126.5350),
        "济南": CityCoord(name: "济南", lat: 36.6512, lon: 117.1201),
        "合肥": CityCoord(name: "合肥", lat: 31.8206, lon: 117.2272),
        "福州": CityCoord(name: "福州", lat: 26.0745, lon: 119.2965),
        "昆明": CityCoord(name: "昆明", lat: 24.8801, lon: 102.8329),
        "宁波": CityCoord(name: "宁波", lat: 29.8683, lon: 121.5440),
        "无锡": CityCoord(name: "无锡", lat: 31.4912, lon: 120.3119),
        "佛山": CityCoord(name: "佛山", lat: 23.0215, lon: 113.1214),
        "东莞": CityCoord(name: "东莞", lat: 23.0207, lon: 113.7518),
        "香港": CityCoord(name: "香港", lat: 22.3193, lon: 114.1694),
        "hong kong": CityCoord(name: "香港", lat: 22.3193, lon: 114.1694),
        "澳门": CityCoord(name: "澳门", lat: 22.1987, lon: 113.5439),
        "台北": CityCoord(name: "台北", lat: 25.0330, lon: 121.5654),
        "tokyo": CityCoord(name: "东京", lat: 35.6762, lon: 139.6503),
        "东京": CityCoord(name: "东京", lat: 35.6762, lon: 139.6503),
        "singapore": CityCoord(name: "新加坡", lat: 1.3521, lon: 103.8198),
        "新加坡": CityCoord(name: "新加坡", lat: 1.3521, lon: 103.8198),
        "seoul": CityCoord(name: "首尔", lat: 37.5665, lon: 126.9780),
        "首尔": CityCoord(name: "首尔", lat: 37.5665, lon: 126.9780),
        "new york": CityCoord(name: "纽约", lat: 40.7128, lon: -74.0060),
        "san francisco": CityCoord(name: "旧金山", lat: 37.7749, lon: -122.4194),
        "london": CityCoord(name: "伦敦", lat: 51.5074, lon: -0.1278),
        "sydney": CityCoord(name: "悉尼", lat: -33.8688, lon: 151.2093),
    ]

    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 12
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg)
    }()

    static func fetch(cityQuery: String) async -> Result<LaunchpadWeatherSnapshot, Error> {
        let cleaned = cityQuery.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Resolve coordinates (instant built-in table -> geocoding -> IP geolocation)
        let coord: CityCoord?
        if !cleaned.isEmpty {
            if let hit = builtInCities[cleaned.lowercased()] ?? builtInCities[cleaned.replacingOccurrences(of: "市", with: "")] {
                coord = hit
            } else {
                coord = await geocodeCity(cleaned)
            }
        } else {
            coord = await detectCityByIP()
        }

        // 2. Primary: Open-Meteo (fast, reliable, no API key)
        if let coord, let snap = await fetchOpenMeteo(coord: coord, queryCity: cleaned) {
            return .success(snap)
        }

        // 3. Fallback: wttr.in JSON
        if let snap = await fetchWttrIn(cityQuery: cleaned) {
            return .success(snap)
        }

        return .failure(NSError(
            domain: "LaunchpadWeather",
            code: -1,
            userInfo: [NSLocalizedDescriptionKey: "暂无法获取天气（请检查网络或手动设置城市）"]
        ))
    }

    private static func geocodeCity(_ city: String) async -> CityCoord? {
        guard let encoded = city.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://geocoding-api.open-meteo.com/v1/search?name=\(encoded)&count=1&language=zh&format=json")
        else { return nil }
        guard let (data, _) = try? await session.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]],
              let first = results.first,
              let lat = first["latitude"] as? Double,
              let lon = first["longitude"] as? Double
        else { return nil }
        let name = (first["name"] as? String) ?? city
        return CityCoord(name: name, lat: lat, lon: lon)
    }

    private static func detectCityByIP() async -> CityCoord? {
        // Try ip-api.com (Chinese city names supported), then ipwho.is
        let endpoints: [(String, (([String: Any]) -> CityCoord?))] = [
            ("http://ip-api.com/json/?lang=zh-CN", { dict in
                guard let lat = dict["lat"] as? Double, let lon = dict["lon"] as? Double else { return nil }
                let city = (dict["city"] as? String) ?? (dict["regionName"] as? String) ?? "当前位置"
                return CityCoord(name: city, lat: lat, lon: lon)
            }),
            ("https://ipwho.is/", { dict in
                guard let lat = dict["latitude"] as? Double, let lon = dict["longitude"] as? Double else { return nil }
                let city = (dict["city"] as? String) ?? "当前位置"
                return CityCoord(name: city, lat: lat, lon: lon)
            }),
        ]

        for (urlStr, parser) in endpoints {
            guard let url = URL(string: urlStr),
                  let (data, _) = try? await session.data(from: url),
                  let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let coord = parser(dict)
            else { continue }
            return coord
        }
        return nil
    }

    private static func fetchOpenMeteo(coord: CityCoord, queryCity: String) async -> LaunchpadWeatherSnapshot? {
        let urlStr = String(
            format: "https://api.open-meteo.com/v1/forecast?latitude=%.4f&longitude=%.4f&current=temperature_2m,relative_humidity_2m,weather_code,is_day&daily=temperature_2m_max,temperature_2m_min&timezone=auto&forecast_days=1",
            coord.lat, coord.lon
        )
        guard let url = URL(string: urlStr),
              let (data, _) = try? await session.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let current = json["current"] as? [String: Any],
              let temp = current["temperature_2m"] as? Double
        else { return nil }

        let code = current["weather_code"] as? Int ?? 0
        let isDay = (current["is_day"] as? Int ?? 1) != 0
        let humidity = current["relative_humidity_2m"] as? Int

        var high: Double? = nil
        var low: Double? = nil
        if let daily = json["daily"] as? [String: Any] {
            high = (daily["temperature_2m_max"] as? [Double])?.first
            low = (daily["temperature_2m_min"] as? [Double])?.first
        }

        let (condText, symbol) = mapWMOCode(code, isDay: isDay)
        return LaunchpadWeatherSnapshot(
            cityName: coord.name,
            queryCity: queryCity,
            temperatureCelsius: temp,
            highCelsius: high,
            lowCelsius: low,
            humidityPercent: humidity,
            conditionText: condText,
            symbolName: symbol,
            updatedAt: Date()
        )
    }

    private static func fetchWttrIn(cityQuery: String) async -> LaunchpadWeatherSnapshot? {
        let pathPart = cityQuery.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""
        guard let url = URL(string: "https://wttr.in/\(pathPart)?format=j1&lang=zh-cn"),
              let (data, _) = try? await session.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let currentArr = json["current_condition"] as? [[String: Any]],
              let cur = currentArr.first,
              let tempStr = cur["temp_C"] as? String,
              let temp = Double(tempStr)
        else { return nil }

        let humidity = (cur["humidity"] as? String).flatMap(Int.init)
        let condText: String = {
            if let zh = cur["lang_zh-cn"] as? [[String: Any]], let v = zh.first?["value"] as? String, !v.isEmpty {
                return v
            }
            if let en = cur["weatherDesc"] as? [[String: Any]], let v = en.first?["value"] as? String, !v.isEmpty {
                return v
            }
            return "多云"
        }()

        let cityName: String = {
            if !cityQuery.isEmpty { return cityQuery }
            if let areas = json["nearest_area"] as? [[String: Any]],
               let names = areas.first?["areaName"] as? [[String: Any]],
               let v = names.first?["value"] as? String, !v.isEmpty {
                return v
            }
            return "当前位置"
        }()

        var high: Double? = nil
        var low: Double? = nil
        if let days = json["weather"] as? [[String: Any]], let today = days.first {
            high = (today["maxtempC"] as? String).flatMap(Double.init)
            low = (today["mintempC"] as? String).flatMap(Double.init)
        }

        let symbol = inferSymbolFromConditionText(condText)
        return LaunchpadWeatherSnapshot(
            cityName: cityName,
            queryCity: cityQuery,
            temperatureCelsius: temp,
            highCelsius: high,
            lowCelsius: low,
            humidityPercent: humidity,
            conditionText: condText,
            symbolName: symbol,
            updatedAt: Date()
        )
    }

    private static func mapWMOCode(_ code: Int, isDay: Bool) -> (String, String) {
        switch code {
        case 0:
            return ("晴", isDay ? "sun.max.fill" : "moon.stars.fill")
        case 1, 2:
            return ("多云", isDay ? "cloud.sun.fill" : "cloud.moon.fill")
        case 3:
            return ("阴", "cloud.fill")
        case 45, 48:
            return ("雾", "cloud.fog.fill")
        case 51, 53, 55, 56, 57:
            return ("毛毛雨", "cloud.drizzle.fill")
        case 61, 63, 80, 81:
            return ("雨", "cloud.rain.fill")
        case 65, 66, 67, 82:
            return ("大雨", "cloud.heavyrain.fill")
        case 71, 73, 75, 77, 85, 86:
            return ("雪", "cloud.snow.fill")
        case 95, 96, 99:
            return ("雷阵雨", "cloud.bolt.rain.fill")
        default:
            return ("多云", isDay ? "cloud.sun.fill" : "cloud.moon.fill")
        }
    }

    private static func inferSymbolFromConditionText(_ text: String) -> String {
        let lower = text.lowercased()
        if text.contains("雷") || lower.contains("thunder") { return "cloud.bolt.rain.fill" }
        if text.contains("雪") || lower.contains("snow") { return "cloud.snow.fill" }
        if text.contains("雨") || lower.contains("rain") { return "cloud.rain.fill" }
        if text.contains("雾") || text.contains("霾") || lower.contains("fog") || lower.contains("mist") { return "cloud.fog.fill" }
        if text.contains("阴") || lower.contains("overcast") { return "cloud.fill" }
        if text.contains("晴") || lower.contains("sun") || lower.contains("clear") { return "sun.max.fill" }
        return "cloud.sun.fill"
    }
}

