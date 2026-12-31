import AppKit
import Darwin
import Foundation

public enum BatteryAppEnergyWindow: String, CaseIterable, Identifiable, Sendable {
    case realtime
    case cumulative

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .realtime: return "实时"
        case .cumulative: return "累计"
        }
    }
}

public struct AppEnergyUsage: Identifiable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let bundlePath: String?
    public let primaryPID: pid_t?
    public let processCount: Int
    public let watts: Double
    public let energyMilliwattHours: Double
    public let energyImpact: Double
    public let cpuPercent: Double
    public let sharePercent: Double
    public let isHardwareEnergy: Bool

    public var realtimeValueText: String {
        if isHardwareEnergy {
            return Self.formatPower(watts: watts)
        }
        return String(format: "%.1f", energyImpact)
    }

    public var cumulativeValueText: String {
        if isHardwareEnergy {
            return Self.formatEnergy(milliwattHours: energyMilliwattHours)
        }
        return String(format: "%.0f", energyImpact)
    }

    public var shareText: String {
        if sharePercent < 0.5 && sharePercent > 0 {
            return "<1%"
        }
        return "\(Int(sharePercent.rounded()))%"
    }

    public static func formatPower(watts: Double) -> String {
        if watts < 0.005 {
            return "0 mW"
        }
        if watts < 1.0 {
            return String(format: "%.0f mW", watts * 1000.0)
        }
        return String(format: "%.2f W", watts)
    }

    public static func formatEnergy(milliwattHours: Double) -> String {
        if milliwattHours < 1.0 {
            return "<1 mWh"
        }
        if milliwattHours >= 1000.0 {
            return String(format: "%.2f Wh", milliwattHours / 1000.0)
        }
        return String(format: "%.0f mWh", milliwattHours)
    }

    public static func formatMemory(bytes: UInt64) -> String {
        let mb = Double(bytes) / (1024.0 * 1024.0)
        if mb < 1.0 {
            let kb = Double(bytes) / 1024.0
            return String(format: "%.0f KB", max(0, kb))
        }
        if mb >= 1024.0 {
            return String(format: "%.2f GB", mb / 1024.0)
        }
        return String(format: "%.0f MB", mb)
    }

    public static func formatWakeups(_ wakeupsPerSec: Double) -> String {
        if wakeupsPerSec < 0.5 {
            return "0 次/秒"
        }
        if wakeupsPerSec >= 1000.0 {
            return String(format: "%.1fk 次/秒", wakeupsPerSec / 1000.0)
        }
        return String(format: "%.0f 次/秒", wakeupsPerSec)
    }
}

public struct ProcessEnergyDetail: Identifiable, Equatable, Sendable {
    public var id: pid_t { pid }
    public let pid: pid_t
    public let name: String
    public let executablePath: String
    public let watts: Double
    public let energyMilliwattHours: Double
    public let cpuPercent: Double
    public let wakeupsPerSec: Double
    public let memoryBytes: UInt64
    public let isHardwareEnergy: Bool

    public var realtimeValueText: String {
        if isHardwareEnergy {
            return AppEnergyUsage.formatPower(watts: watts)
        }
        return String(format: "%.1f%%", cpuPercent)
    }

    public var cumulativeValueText: String {
        if isHardwareEnergy {
            return AppEnergyUsage.formatEnergy(milliwattHours: energyMilliwattHours)
        }
        return String(format: "%.1f%%", cpuPercent)
    }
}

public struct AppEnergyDetail: Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let bundlePath: String?
    public let primaryPID: pid_t?
    public let isHardwareEnergy: Bool
    public let realtimeWatts: Double
    public let realtimeSharePercent: Double
    public let cumulativeMWh: Double
    public let cumulativeSharePercent: Double
    public let cpuPercent: Double
    public let wakeupsPerSec: Double
    public let totalMemoryBytes: UInt64
    public let processes: [ProcessEnergyDetail]
}

/// Pure helper functions for process-to-app grouping and energy math (unit-testable).
public enum BatteryAppEnergyClassifier {
    public struct ProcessSample: Sendable {
        public let pid: pid_t
        public let executablePath: String
        public let energyNanojoules: UInt64
        public let cpuTimeAbs: UInt64
        public let idleWakeups: UInt64
        public let startAbsTime: UInt64
        public let physFootprintBytes: UInt64

        public init(
            pid: pid_t,
            executablePath: String,
            energyNanojoules: UInt64,
            cpuTimeAbs: UInt64,
            idleWakeups: UInt64,
            startAbsTime: UInt64,
            physFootprintBytes: UInt64 = 0
        ) {
            self.pid = pid
            self.executablePath = executablePath
            self.energyNanojoules = energyNanojoules
            self.cpuTimeAbs = cpuTimeAbs
            self.idleWakeups = idleWakeups
            self.startAbsTime = startAbsTime
            self.physFootprintBytes = physFootprintBytes
        }
    }

    public struct AppGroupKey: Hashable, Sendable {
        public let id: String
        public let displayName: String
        public let bundlePath: String?

        public init(id: String, displayName: String, bundlePath: String?) {
            self.id = id
            self.displayName = displayName
            self.bundlePath = bundlePath
        }
    }

    /// Extracts the outermost `.app` bundle path from an executable path, if any.
    /// Example: `/Applications/Google Chrome.app/Contents/.../Google Chrome Helper.app/Contents/MacOS/...`
    /// returns `/Applications/Google Chrome.app`.
    public static func outermostAppBundlePath(for executablePath: String) -> String? {
        guard let range = executablePath.range(of: ".app/") else {
            if executablePath.hasSuffix(".app") {
                return executablePath
            }
            return nil
        }
        let endIndex = executablePath.index(before: range.upperBound)
        let bundlePath = String(executablePath[..<endIndex])
        return bundlePath.isEmpty ? nil : bundlePath
    }

    /// Returns nil for low-level system background daemons/XPC services so the UI stays focused on apps & user processes.
    public static func classify(
        executablePath: String,
        runningAppNameByBundlePath: [String: String]
    ) -> AppGroupKey? {
        guard !executablePath.isEmpty else { return nil }

        if let bundlePath = outermostAppBundlePath(for: executablePath) {
            // Skip internal system private framework / CoreServices helper apps unless they are known user-facing apps
            if bundlePath.hasPrefix("/System/Library/PrivateFrameworks/")
                || bundlePath.hasPrefix("/System/Library/Frameworks/")
                || bundlePath.hasPrefix("/System/Library/Input Methods/")
            {
                return nil
            }
            if bundlePath.hasPrefix("/System/Library/CoreServices/"),
               runningAppNameByBundlePath[bundlePath] == nil
            {
                return nil
            }

            let rawName = ((bundlePath as NSString).lastPathComponent as NSString).deletingPathExtension
            let displayName = runningAppNameByBundlePath[bundlePath] ?? rawName
            return AppGroupKey(id: "app:\(bundlePath)", displayName: displayName, bundlePath: bundlePath)
        }

        // Skip OS internal daemons/XPC services outside .app bundles
        if executablePath.hasPrefix("/System/")
            || executablePath.hasPrefix("/usr/libexec/")
            || executablePath.hasPrefix("/usr/sbin/")
            || executablePath.hasPrefix("/sbin/")
            || executablePath.hasPrefix("/Library/Apple/")
        {
            return nil
        }

        let execName = (executablePath as NSString).lastPathComponent
        guard !execName.isEmpty else { return nil }
        return AppGroupKey(id: "bin:\(execName)", displayName: execName, bundlePath: nil)
    }

    /// Computes energy impact fallback score when hardware nanojoule counters (`ri_energy_nj`) are unavailable (e.g. Intel).
    public static func fallbackEnergyImpact(cpuSeconds: Double, idleWakeups: Double, intervalSeconds: Double) -> Double {
        guard intervalSeconds > 0 else { return 0 }
        let cpuPct = (cpuSeconds / intervalSeconds) * 100.0
        let wakeupsPerSec = idleWakeups / intervalSeconds
        return max(0, cpuPct + wakeupsPerSec * 0.02)
    }
}

@MainActor
public final class BatteryAppEnergyMonitor: ObservableObject {
    @Published public private(set) var realtimeItems: [AppEnergyUsage] = []
    @Published public private(set) var cumulativeItems: [AppEnergyUsage] = []
    @Published public private(set) var totalRealtimeWatts: Double = 0
    @Published public private(set) var totalCumulativeMWh: Double = 0
    @Published public private(set) var isHardwareEnergyAvailable: Bool = true
    @Published public private(set) var lastUpdated: Date?
    @Published public private(set) var isWarmingUp: Bool = true

    private struct IntervalRecord {
        let timestamp: Date
        let duration: TimeInterval
        let energyNJByApp: [BatteryAppEnergyClassifier.AppGroupKey: UInt64]
        let cpuSecondsByApp: [BatteryAppEnergyClassifier.AppGroupKey: Double]
        let idleWakeupsByApp: [BatteryAppEnergyClassifier.AppGroupKey: Double]
        let processCountByApp: [BatteryAppEnergyClassifier.AppGroupKey: Int]
        let primaryPIDByApp: [BatteryAppEnergyClassifier.AppGroupKey: pid_t]
    }

    private struct CachedRunningAppMeta {
        let bundlePath: String?
        let localizedName: String?
        let isRegular: Bool
    }

    private struct CachedProcessPath: Sendable {
        let startAbsTime: UInt64
        let path: String
    }

    private struct ProcessDeltaMetric {
        let watts: Double
        let cpuPercent: Double
        let wakeupsPerSec: Double
    }

    private var timer: Timer?
    private var isStarted = false
    private var isPopoverVisible = false
    private var isSampling = false
    private var previousSnapshot: [pid_t: BatteryAppEnergyClassifier.ProcessSample] = [:]
    private var previousTimestamp: Date?
    private var recentIntervals: [IntervalRecord] = []
    private var iconCache: [String: NSImage] = [:]
    private var runningAppMetaCache: [pid_t: CachedRunningAppMeta] = [:]
    private var latestPIDsByAppID: [String: [pid_t]] = [:]
    private var latestAppKeyByID: [String: BatteryAppEnergyClassifier.AppGroupKey] = [:]
    private var latestPrimaryPIDByAppID: [String: pid_t] = [:]
    private var latestProcessDeltas: [pid_t: ProcessDeltaMetric] = [:]

    private let maxRollingWindowSeconds: TimeInterval = 24.0
    private let maxDisplayedApps = 20

    public init() {}

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        scheduleTimer()
        sampleNow()
    }

    public func stop() {
        guard isStarted else { return }
        isStarted = false
        timer?.invalidate()
        timer = nil
        isSampling = false
        runningAppMetaCache.removeAll()
        latestPIDsByAppID.removeAll()
        latestAppKeyByID.removeAll()
        latestPrimaryPIDByAppID.removeAll()
        latestProcessDeltas.removeAll()
    }

    public func setPopoverVisible(_ visible: Bool) {
        guard isPopoverVisible != visible else { return }
        isPopoverVisible = visible
        if isStarted {
            scheduleTimer()
            if visible {
                sampleNow()
            }
        }
    }

    public func refreshNow() {
        sampleNow()
    }

    public func icon(for item: AppEnergyUsage) -> NSImage {
        icon(forAppID: item.id, displayName: item.displayName, bundlePath: item.bundlePath)
    }

    public func icon(forAppID id: String, displayName: String, bundlePath: String?) -> NSImage {
        if let cached = iconCache[id] {
            return cached
        }
        let img: NSImage
        if let bundlePath {
            img = NSWorkspace.shared.icon(forFile: bundlePath)
        } else {
            img = NSImage(systemSymbolName: "terminal.fill", accessibilityDescription: displayName)
                ?? NSWorkspace.shared.icon(forFile: "/bin/zsh")
        }
        img.size = NSSize(width: 20, height: 20)
        iconCache[id] = img
        return img
    }

    /// Builds a live per-process detail breakdown for the clicked app on demand (zero background cost).
    public func detail(forAppID appID: String, window: BatteryAppEnergyWindow) -> AppEnergyDetail? {
        guard let pids = latestPIDsByAppID[appID], !pids.isEmpty else {
            return nil
        }

        let realtimeItem = realtimeItems.first(where: { $0.id == appID })
        let cumulativeItem = cumulativeItems.first(where: { $0.id == appID })
        let appKey = latestAppKeyByID[appID]

        let displayName = realtimeItem?.displayName ?? cumulativeItem?.displayName ?? appKey?.displayName ?? appID
        let bundlePath = realtimeItem?.bundlePath ?? cumulativeItem?.bundlePath ?? appKey?.bundlePath
        let primaryPID = realtimeItem?.primaryPID ?? cumulativeItem?.primaryPID ?? latestPrimaryPIDByAppID[appID]
        let hw = isHardwareEnergyAvailable

        var totalMemory: UInt64 = 0
        var sumProcWatts: Double = 0
        var sumProcCPU: Double = 0
        var sumProcWakeups: Double = 0
        var sumProcMWh: Double = 0
        var processDetails: [ProcessEnergyDetail] = []
        processDetails.reserveCapacity(pids.count)

        for pid in pids {
            guard let sample = previousSnapshot[pid] else { continue }
            let delta = latestProcessDeltas[pid]
            let procWatts = delta?.watts ?? 0
            let procCPU = delta?.cpuPercent ?? 0
            let procWakeups = delta?.wakeupsPerSec ?? 0
            let procMWh = (Double(sample.energyNanojoules) / 1e9) / 3.6
            let procName = (sample.executablePath as NSString).lastPathComponent

            totalMemory &+= sample.physFootprintBytes
            sumProcWatts += procWatts
            sumProcCPU += procCPU
            sumProcWakeups += procWakeups
            sumProcMWh += procMWh

            processDetails.append(
                ProcessEnergyDetail(
                    pid: pid,
                    name: procName.isEmpty ? displayName : procName,
                    executablePath: sample.executablePath,
                    watts: procWatts,
                    energyMilliwattHours: procMWh,
                    cpuPercent: procCPU,
                    wakeupsPerSec: procWakeups,
                    memoryBytes: sample.physFootprintBytes,
                    isHardwareEnergy: hw
                )
            )
        }

        guard !processDetails.isEmpty else { return nil }

        processDetails.sort { lhs, rhs in
            switch window {
            case .realtime:
                if hw && abs(lhs.watts - rhs.watts) > 0.0005 {
                    return lhs.watts > rhs.watts
                }
                if abs(lhs.cpuPercent - rhs.cpuPercent) > 0.05 {
                    return lhs.cpuPercent > rhs.cpuPercent
                }
                return lhs.memoryBytes > rhs.memoryBytes
            case .cumulative:
                if hw && abs(lhs.energyMilliwattHours - rhs.energyMilliwattHours) > 0.05 {
                    return lhs.energyMilliwattHours > rhs.energyMilliwattHours
                }
                return lhs.memoryBytes > rhs.memoryBytes
            }
        }

        let effectiveWatts = realtimeItem?.watts ?? sumProcWatts
        let effectiveRealtimeShare = realtimeItem?.sharePercent
            ?? (totalRealtimeWatts > 0 ? (effectiveWatts / totalRealtimeWatts) * 100.0 : 0)
        let effectiveMWh = cumulativeItem?.energyMilliwattHours ?? sumProcMWh
        let effectiveCumShare = cumulativeItem?.sharePercent
            ?? (totalCumulativeMWh > 0 ? (effectiveMWh / totalCumulativeMWh) * 100.0 : 0)

        return AppEnergyDetail(
            id: appID,
            displayName: displayName,
            bundlePath: bundlePath,
            primaryPID: primaryPID,
            isHardwareEnergy: hw,
            realtimeWatts: effectiveWatts,
            realtimeSharePercent: effectiveRealtimeShare,
            cumulativeMWh: effectiveMWh,
            cumulativeSharePercent: effectiveCumShare,
            cpuPercent: realtimeItem?.cpuPercent ?? sumProcCPU,
            wakeupsPerSec: sumProcWakeups,
            totalMemoryBytes: totalMemory,
            processes: processDetails
        )
    }

    private func scheduleTimer() {
        timer?.invalidate()
        let interval: TimeInterval = isPopoverVisible ? 3.0 : 15.0
        let scheduled = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.sampleNow()
            }
        }
        scheduled.tolerance = isPopoverVisible ? 0.4 : 3.0
        timer = scheduled
    }

    private func sampleNow() {
        guard isStarted, !isSampling else { return }
        isSampling = true

        // Snapshot running app names & main PIDs on MainActor using a per-PID cache so we don't
        // re-query AppKit/LaunchServices bundleURL & localizedName for ~100 unchanged apps every tick.
        var runningAppNameByBundlePath: [String: String] = [:]
        var mainPIDByBundlePath: [String: pid_t] = [:]
        let runningApps = NSWorkspace.shared.runningApplications
        var livePIDs = Set<pid_t>(minimumCapacity: runningApps.count)

        for app in runningApps {
            let pid = app.processIdentifier
            livePIDs.insert(pid)
            let meta: CachedRunningAppMeta
            if let cached = runningAppMetaCache[pid] {
                meta = cached
            } else {
                let built = CachedRunningAppMeta(
                    bundlePath: app.bundleURL?.path,
                    localizedName: app.localizedName,
                    isRegular: app.activationPolicy == .regular
                )
                runningAppMetaCache[pid] = built
                meta = built
            }

            if let path = meta.bundlePath {
                if let name = meta.localizedName, !name.isEmpty {
                    runningAppNameByBundlePath[path] = name
                }
                if meta.isRegular || mainPIDByBundlePath[path] == nil {
                    mainPIDByBundlePath[path] = pid
                }
            }
        }
        if runningAppMetaCache.count > livePIDs.count + 32 {
            runningAppMetaCache = runningAppMetaCache.filter { livePIDs.contains($0.key) }
        }

        // Reuse executable paths for still-alive PIDs with identical startAbsTime to avoid ~900
        // redundant proc_pidpath syscalls and String allocations per sample.
        var cachedPaths: [pid_t: CachedProcessPath] = [:]
        cachedPaths.reserveCapacity(previousSnapshot.count)
        for (pid, sample) in previousSnapshot {
            cachedPaths[pid] = CachedProcessPath(startAbsTime: sample.startAbsTime, path: sample.executablePath)
        }

        Task { [weak self, cachedPaths] in
            let now = Date()
            let samples = await Task.detached(priority: .utility) {
                Self.captureProcessSamples(cachedPaths: cachedPaths)
            }.value

            guard let self, self.isStarted else { return }
            self.isSampling = false
            self.processSamples(
                samples,
                at: now,
                runningAppNameByBundlePath: runningAppNameByBundlePath,
                mainPIDByBundlePath: mainPIDByBundlePath
            )
        }
    }

    private func processSamples(
        _ current: [pid_t: BatteryAppEnergyClassifier.ProcessSample],
        at now: Date,
        runningAppNameByBundlePath: [String: String],
        mainPIDByBundlePath: [String: pid_t]
    ) {
        let timebaseSecondsPerTick = Self.machTimebaseSecondsPerTick()

        // Determine if hardware nanojoule energy counters are available on this Mac
        let anyHardwareEnergy = current.values.contains { $0.energyNanojoules > 0 }
        isHardwareEnergyAvailable = anyHardwareEnergy

        // 1. Update cumulative items immediately (works even on first sample!)
        var cumEnergyNJ: [BatteryAppEnergyClassifier.AppGroupKey: UInt64] = [:]
        var cumCPUSeconds: [BatteryAppEnergyClassifier.AppGroupKey: Double] = [:]
        var cumWakeups: [BatteryAppEnergyClassifier.AppGroupKey: Double] = [:]
        var procCountByApp: [BatteryAppEnergyClassifier.AppGroupKey: Int] = [:]
        var primaryPIDByApp: [BatteryAppEnergyClassifier.AppGroupKey: pid_t] = [:]
        var pidsByAppID: [String: [pid_t]] = [:]
        var appKeyByID: [String: BatteryAppEnergyClassifier.AppGroupKey] = [:]
        var primaryPIDByAppID: [String: pid_t] = [:]

        for sample in current.values {
            guard let key = BatteryAppEnergyClassifier.classify(
                executablePath: sample.executablePath,
                runningAppNameByBundlePath: runningAppNameByBundlePath
            ) else { continue }

            cumEnergyNJ[key, default: 0] &+= sample.energyNanojoules
            cumCPUSeconds[key, default: 0] += Double(sample.cpuTimeAbs) * timebaseSecondsPerTick
            cumWakeups[key, default: 0] += Double(sample.idleWakeups)
            procCountByApp[key, default: 0] += 1
            if let bp = key.bundlePath, let mainPID = mainPIDByBundlePath[bp] {
                primaryPIDByApp[key] = mainPID
            } else if primaryPIDByApp[key] == nil {
                primaryPIDByApp[key] = sample.pid
            }

            if isPopoverVisible {
                pidsByAppID[key.id, default: []].append(sample.pid)
                appKeyByID[key.id] = key
                if let p = primaryPIDByApp[key] {
                    primaryPIDByAppID[key.id] = p
                }
            }
        }

        if isPopoverVisible {
            latestPIDsByAppID = pidsByAppID
            latestAppKeyByID = appKeyByID
            latestPrimaryPIDByAppID = primaryPIDByAppID
        }

        if isPopoverVisible {
            let totalCumMWh: Double = cumEnergyNJ.values.reduce(0.0) { acc, nj in
                acc + (Double(nj) / 1e9) / 3.6
            }
            let totalCumFallback: Double = cumCPUSeconds.keys.reduce(0.0) { acc, key in
                let cpu = cumCPUSeconds[key] ?? 0
                let w = cumWakeups[key] ?? 0
                return acc + cpu + w * 0.0002
            }

            let builtCumulative: [AppEnergyUsage] = procCountByApp.keys.compactMap { key in
                let mWh = (Double(cumEnergyNJ[key] ?? 0) / 1e9) / 3.6
                let fallbackScore = (cumCPUSeconds[key] ?? 0) + (cumWakeups[key] ?? 0) * 0.0002
                let metric = anyHardwareEnergy ? mWh : fallbackScore
                guard metric > 0.01 else { return nil }

                let denom = anyHardwareEnergy ? totalCumMWh : totalCumFallback
                let share = denom > 0 ? (metric / denom) * 100.0 : 0
                return AppEnergyUsage(
                    id: key.id,
                    displayName: key.displayName,
                    bundlePath: key.bundlePath,
                    primaryPID: primaryPIDByApp[key],
                    processCount: procCountByApp[key] ?? 1,
                    watts: 0,
                    energyMilliwattHours: mWh,
                    energyImpact: fallbackScore,
                    cpuPercent: 0,
                    sharePercent: share,
                    isHardwareEnergy: anyHardwareEnergy
                )
            }
            .sorted { lhs, rhs in
                if anyHardwareEnergy {
                    return lhs.energyMilliwattHours > rhs.energyMilliwattHours
                }
                return lhs.energyImpact > rhs.energyImpact
            }

            cumulativeItems = Array(builtCumulative.prefix(maxDisplayedApps))
            totalCumulativeMWh = totalCumMWh
        }

        // 2. Compute interval delta for real-time rolling window
        if let prevTime = previousTimestamp {
            let dt = now.timeIntervalSince(prevTime)
            if dt >= 0.4 && dt <= 60.0 {
                var dEnergy: [BatteryAppEnergyClassifier.AppGroupKey: UInt64] = [:]
                var dCPU: [BatteryAppEnergyClassifier.AppGroupKey: Double] = [:]
                var dWakeups: [BatteryAppEnergyClassifier.AppGroupKey: Double] = [:]
                var procDeltas: [pid_t: ProcessDeltaMetric] = [:]
                if isPopoverVisible {
                    procDeltas.reserveCapacity(current.count)
                }

                for (pid, cur) in current {
                    guard let prev = previousSnapshot[pid], prev.startAbsTime == cur.startAbsTime else { continue }
                    guard let key = BatteryAppEnergyClassifier.classify(
                        executablePath: cur.executablePath,
                        runningAppNameByBundlePath: runningAppNameByBundlePath
                    ) else { continue }

                    var deltaNJ: UInt64 = 0
                    if cur.energyNanojoules >= prev.energyNanojoules {
                        deltaNJ = cur.energyNanojoules - prev.energyNanojoules
                        dEnergy[key, default: 0] &+= deltaNJ
                    }
                    var cpuSec: Double = 0
                    if cur.cpuTimeAbs >= prev.cpuTimeAbs {
                        cpuSec = Double(cur.cpuTimeAbs - prev.cpuTimeAbs) * timebaseSecondsPerTick
                        dCPU[key, default: 0] += cpuSec
                    }
                    var wakeups: Double = 0
                    if cur.idleWakeups >= prev.idleWakeups {
                        wakeups = Double(cur.idleWakeups - prev.idleWakeups)
                        dWakeups[key, default: 0] += wakeups
                    }

                    if isPopoverVisible {
                        procDeltas[pid] = ProcessDeltaMetric(
                            watts: (Double(deltaNJ) / 1e9) / dt,
                            cpuPercent: (cpuSec / dt) * 100.0,
                            wakeupsPerSec: wakeups / dt
                        )
                    }
                }

                if isPopoverVisible {
                    latestProcessDeltas = procDeltas
                }

                let record = IntervalRecord(
                    timestamp: now,
                    duration: dt,
                    energyNJByApp: dEnergy,
                    cpuSecondsByApp: dCPU,
                    idleWakeupsByApp: dWakeups,
                    processCountByApp: procCountByApp,
                    primaryPIDByApp: primaryPIDByApp
                )
                recentIntervals.append(record)

                // Prune intervals older than rolling window
                let cutoff = now.addingTimeInterval(-maxRollingWindowSeconds)
                recentIntervals.removeAll { $0.timestamp < cutoff }

                if isPopoverVisible {
                    rebuildRealtimeItems(anyHardwareEnergy: anyHardwareEnergy)
                }
                if isWarmingUp {
                    isWarmingUp = false
                }
            }
        } else if isPopoverVisible {
            // Schedule a quick follow-up sample 1.2s after the very first sample so realtime populates fast
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                self?.sampleNow()
            }
        }

        previousSnapshot = current
        previousTimestamp = now
        if isPopoverVisible {
            lastUpdated = now
        }
    }

    private func rebuildRealtimeItems(anyHardwareEnergy: Bool) {
        let totalDuration = recentIntervals.reduce(0.0) { $0 + $1.duration }
        guard totalDuration > 0 else { return }

        var sumEnergyNJ: [BatteryAppEnergyClassifier.AppGroupKey: UInt64] = [:]
        var sumCPUSec: [BatteryAppEnergyClassifier.AppGroupKey: Double] = [:]
        var sumWakeups: [BatteryAppEnergyClassifier.AppGroupKey: Double] = [:]
        var latestProcCount: [BatteryAppEnergyClassifier.AppGroupKey: Int] = [:]
        var latestPID: [BatteryAppEnergyClassifier.AppGroupKey: pid_t] = [:]

        for rec in recentIntervals {
            for (k, v) in rec.energyNJByApp { sumEnergyNJ[k, default: 0] &+= v }
            for (k, v) in rec.cpuSecondsByApp { sumCPUSec[k, default: 0] += v }
            for (k, v) in rec.idleWakeupsByApp { sumWakeups[k, default: 0] += v }
            for (k, v) in rec.processCountByApp { latestProcCount[k] = v }
            for (k, v) in rec.primaryPIDByApp { latestPID[k] = v }
        }

        let allKeys = Set(sumEnergyNJ.keys).union(sumCPUSec.keys).union(sumWakeups.keys)

        var wattsByKey: [BatteryAppEnergyClassifier.AppGroupKey: Double] = [:]
        var impactByKey: [BatteryAppEnergyClassifier.AppGroupKey: Double] = [:]
        var cpuPctByKey: [BatteryAppEnergyClassifier.AppGroupKey: Double] = [:]

        for key in allKeys {
            let joules = Double(sumEnergyNJ[key] ?? 0) / 1e9
            let watts = joules / totalDuration
            let cpuSec = sumCPUSec[key] ?? 0
            let wakeups = sumWakeups[key] ?? 0
            let impact = BatteryAppEnergyClassifier.fallbackEnergyImpact(
                cpuSeconds: cpuSec,
                idleWakeups: wakeups,
                intervalSeconds: totalDuration
            )
            let cpuPct = (cpuSec / totalDuration) * 100.0

            wattsByKey[key] = watts
            impactByKey[key] = impact
            cpuPctByKey[key] = cpuPct
        }

        let totalWatts = wattsByKey.values.reduce(0.0, +)
        let totalImpact = impactByKey.values.reduce(0.0, +)

        let built: [AppEnergyUsage] = allKeys.compactMap { key in
            let w = wattsByKey[key] ?? 0
            let imp = impactByKey[key] ?? 0
            let cpu = cpuPctByKey[key] ?? 0

            if anyHardwareEnergy {
                guard w >= 0.001 || cpu >= 0.1 else { return nil }
            } else {
                guard imp >= 0.1 else { return nil }
            }

            let share: Double
            if anyHardwareEnergy {
                share = totalWatts > 0 ? (w / totalWatts) * 100.0 : 0
            } else {
                share = totalImpact > 0 ? (imp / totalImpact) * 100.0 : 0
            }

            return AppEnergyUsage(
                id: key.id,
                displayName: key.displayName,
                bundlePath: key.bundlePath,
                primaryPID: latestPID[key],
                processCount: latestProcCount[key] ?? 1,
                watts: w,
                energyMilliwattHours: 0,
                energyImpact: imp,
                cpuPercent: cpu,
                sharePercent: share,
                isHardwareEnergy: anyHardwareEnergy
            )
        }
        .sorted { lhs, rhs in
            if anyHardwareEnergy {
                return lhs.watts > rhs.watts
            }
            return lhs.energyImpact > rhs.energyImpact
        }

        realtimeItems = Array(built.prefix(maxDisplayedApps))
        totalRealtimeWatts = totalWatts
    }

    // MARK: - Low-Level Darwin Process Sampling

    private nonisolated static func captureProcessSamples(
        cachedPaths: [pid_t: CachedProcessPath] = [:]
    ) -> [pid_t: BatteryAppEnergyClassifier.ProcessSample] {
        var capacity = 2048
        var pids = [pid_t](repeating: 0, count: capacity)
        var bytes = proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.stride))
        if bytes <= 0 {
            return [:]
        }
        var count = Int(bytes) / MemoryLayout<pid_t>.stride
        if count >= capacity {
            capacity = count + 1024
            pids = [pid_t](repeating: 0, count: capacity)
            bytes = proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.stride))
            if bytes <= 0 { return [:] }
            count = Int(bytes) / MemoryLayout<pid_t>.stride
        }

        var result: [pid_t: BatteryAppEnergyClassifier.ProcessSample] = [:]
        result.reserveCapacity(count)

        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)

        for i in 0..<count {
            let pid = pids[i]
            guard pid > 0 else { continue }

            var info = rusage_info_v6()
            let ret = withUnsafeMutablePointer(to: &info) { ptr -> Int32 in
                let raw = UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: rusage_info_t?.self)
                return proc_pid_rusage(pid, RUSAGE_INFO_V6, raw)
            }
            guard ret == 0 else { continue }

            let path: String
            if let cached = cachedPaths[pid], cached.startAbsTime == info.ri_proc_start_abstime {
                path = cached.path
            } else {
                pathBuffer[0] = 0
                let pathLen = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
                guard pathLen > 0 else { continue }
                path = String(cString: pathBuffer)
            }

            result[pid] = BatteryAppEnergyClassifier.ProcessSample(
                pid: pid,
                executablePath: path,
                energyNanojoules: info.ri_energy_nj,
                cpuTimeAbs: info.ri_user_time &+ info.ri_system_time,
                idleWakeups: info.ri_pkg_idle_wkups,
                startAbsTime: info.ri_proc_start_abstime,
                physFootprintBytes: info.ri_phys_footprint
            )
        }

        return result
    }

    private nonisolated static func machTimebaseSecondsPerTick() -> Double {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        guard info.denom != 0 else { return 1e-9 }
        return (Double(info.numer) / Double(info.denom)) / 1e9
    }
}
