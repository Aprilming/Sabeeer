import Darwin
import Foundation
import IOKit

// MARK: - Telemetry Models

public struct FanHardwareInfo: Identifiable, Equatable, Sendable {
    public var id: Int { index }
    public var index: Int
    public var name: String
    public var rawIdentifier: String
    public var currentRPM: Double
    public var minRPM: Double
    public var maxRPM: Double
    public var targetRPM: Double
    public var hardwareModeManual: Bool

    public init(
        index: Int,
        name: String,
        rawIdentifier: String = "",
        currentRPM: Double,
        minRPM: Double,
        maxRPM: Double,
        targetRPM: Double,
        hardwareModeManual: Bool
    ) {
        self.index = index
        self.name = name
        self.rawIdentifier = rawIdentifier
        self.currentRPM = currentRPM
        self.minRPM = minRPM
        self.maxRPM = maxRPM
        self.targetRPM = targetRPM
        self.hardwareModeManual = hardwareModeManual
    }

    public var speedRatio: Double {
        let span = max(maxRPM - minRPM, 1.0)
        return min(max((currentRPM - minRPM) / span, 0.0), 1.0)
    }

    public var roundedRPM: Int {
        max(0, Int(currentRPM.rounded()))
    }

    public var roundedMinRPM: Int {
        max(0, Int(minRPM.rounded()))
    }

    public var roundedMaxRPM: Int {
        max(roundedMinRPM + 100, Int(maxRPM.rounded()))
    }

    public var roundedTargetRPM: Int {
        max(0, Int(targetRPM.rounded()))
    }

    public var rpmText: String {
        "\(roundedRPM) RPM"
    }

    public var shortRPMText: String {
        "\(roundedRPM)rpm"
    }
}

public enum ThermalSensorCategory: String, CaseIterable, Identifiable, Equatable, Sendable {
    case summary
    case cpu
    case gpu
    case storage
    case battery
    case board
    case other

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .summary: return "核心汇总"
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .storage: return "存储"
        case .battery: return "电池"
        case .board: return "主板与电源"
        case .other: return "其他"
        }
    }

    public var symbolName: String {
        switch self {
        case .summary: return "gauge.with.dots.needle.67percent"
        case .cpu: return "cpu"
        case .gpu: return "rectangle.3.group"
        case .storage: return "internaldrive"
        case .battery: return "battery.75percent"
        case .board: return "memorychip"
        case .other: return "thermometer.medium"
        }
    }

    public var sortRank: Int {
        switch self {
        case .summary: return 0
        case .cpu: return 1
        case .gpu: return 2
        case .storage: return 3
        case .battery: return 4
        case .board: return 5
        case .other: return 6
        }
    }
}

public struct ThermalSensorInfo: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var rawKey: String
    public var category: ThermalSensorCategory
    public var celsius: Double
    public var isVirtual: Bool
    /// True for curated primary sensors shown by default; false for dense raw per-probe SMC/HID entries.
    public var isPrimary: Bool

    public init(
        id: String,
        name: String,
        rawKey: String,
        category: ThermalSensorCategory,
        celsius: Double,
        isVirtual: Bool = false,
        isPrimary: Bool = true
    ) {
        self.id = id
        self.name = name
        self.rawKey = rawKey
        self.category = category
        self.celsius = celsius
        self.isVirtual = isVirtual
        self.isPrimary = isPrimary
    }
}

public struct FanTelemetrySnapshot: Equatable, Sendable {
    public var fans: [FanHardwareInfo]
    public var sensors: [ThermalSensorInfo]
    public var timestamp: Date
    public var hardwareModel: String
    public var cpuBrand: String
    public var smcConnected: Bool

    public static let empty = FanTelemetrySnapshot(
        fans: [],
        sensors: [],
        timestamp: Date(timeIntervalSince1970: 0),
        hardwareModel: "",
        cpuBrand: "",
        smcConnected: false
    )

    public init(
        fans: [FanHardwareInfo],
        sensors: [ThermalSensorInfo],
        timestamp: Date = Date(),
        hardwareModel: String = "",
        cpuBrand: String = "",
        smcConnected: Bool = false
    ) {
        self.fans = fans
        self.sensors = sensors
        self.timestamp = timestamp
        self.hardwareModel = hardwareModel
        self.cpuBrand = cpuBrand
        self.smcConnected = smcConnected
    }

    public func sensor(for id: String) -> ThermalSensorInfo? {
        sensors.first(where: { $0.id == id })
    }

    public var primarySensors: [ThermalSensorInfo] {
        sensors.filter(\.isPrimary)
    }

    public var summarySensors: [ThermalSensorInfo] {
        sensors.filter { $0.category == .summary }
    }

    public var cpuAverageCelsius: Double? {
        sensor(for: "virtual:cpu_avg")?.celsius
    }

    public var cpuMaxCelsius: Double? {
        sensor(for: "virtual:cpu_max")?.celsius
    }
}

// MARK: - Exact 80-byte C ABI SMC Struct (Read-Only Non-Root Access)

private struct SMCParamStruct {
    var key: UInt32 = 0                        // 0..3
    var vers_major: UInt8 = 0                  // 4
    var vers_minor: UInt8 = 0                  // 5
    var vers_build: UInt8 = 0                  // 6
    var vers_reserved: UInt8 = 0               // 7
    var vers_release: UInt16 = 0               // 8..9
    var vers_pad: UInt16 = 0                   // 10..11
    var pl_version: UInt16 = 0                 // 12..13
    var pl_length: UInt16 = 0                  // 14..15
    var pl_cpuPLimit: UInt32 = 0               // 16..19
    var pl_gpuPLimit: UInt32 = 0               // 20..23
    var pl_memPLimit: UInt32 = 0               // 24..27
    var ki_dataSize: UInt32 = 0                // 28..31
    var ki_dataType: UInt32 = 0                // 32..35
    var ki_dataAttributes: UInt8 = 0           // 36
    var ki_pad1: UInt8 = 0                     // 37
    var ki_pad2: UInt8 = 0                     // 38
    var ki_pad3: UInt8 = 0                     // 39
    var result: UInt8 = 0                      // 40
    var status: UInt8 = 0                      // 41
    var data8: UInt8 = 0                       // 42
    var pad43: UInt8 = 0                       // 43
    var data32: UInt32 = 0                     // 44..47
    var bytes: (
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
    ) = (
        0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0
    )                                          // 48..79
}

private struct SMCKeyMeta {
    let dataSize: UInt32
    let dataType: String
}

// MARK: - Non-Root Hardware Telemetry Service

public final class FanTelemetryService: @unchecked Sendable {
    public static let shared = FanTelemetryService()

    private let lock = NSLock()

    /// 硬件 I/O 串行队列：采集与断开都在这里排队执行，保证「先结束在途采集、再关闭句柄」的顺序，
    /// 同时让主线程关闭模块时无需等待可能耗时很久的 SMC 枚举 / IOHID 释放。
    private let hardwareQueue = DispatchQueue(label: "com.ming.sabeeer.fan.telemetry.hardware", qos: .utility)

    /// 采集会话状态专用小锁：只做 O(1) 读写，绝不跨硬件 I/O 持有。
    /// 锁序固定为 `lock` → `sessionLock`。
    private let sessionLock = NSLock()
    /// 会话代次：`beginSession()` / `endSession()` 都会换新，用于作废关闭前在途的采集。
    private var sessionGeneration: UInt64 = 0
    /// 当前是否处于已开启的采集会话中（模块停用后为 false）。
    private var sessionIsOpen = false

    private var smcConn: io_connect_t = 0
    private var keyMetaCache: [String: SMCKeyMeta] = [:]
    private var discoveredTempKeys: [String] = []
    private var hasDiscoveredTempKeys = false

    private let hardwareModel: String
    private let cpuBrand: String

    // Dynamic IOHIDEventSystemClient handles (loaded once via dlopen).
    // Create/Copy CoreFoundation functions return +1 retained objects -> must use Unmanaged + takeRetainedValue()
    // so ARC releases them properly instead of leaking Mach ports & CF objects on every poll.
    private typealias HIDCreateFn = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
    private typealias HIDSetMatchingFn = @convention(c) (CFTypeRef, CFDictionary) -> Void
    private typealias HIDCopyServicesFn = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    private typealias HIDCopyPropertyFn = @convention(c) (CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?
    private typealias HIDCopyEventFn = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> Unmanaged<CFTypeRef>?
    private typealias HIDGetFloatValueFn = @convention(c) (CFTypeRef, UInt32) -> Double

    private var hidCreate: HIDCreateFn?
    private var hidSetMatching: HIDSetMatchingFn?
    private var hidCopyServices: HIDCopyServicesFn?
    private var hidCopyProperty: HIDCopyPropertyFn?
    private var hidCopyEvent: HIDCopyEventFn?
    private var hidGetFloatValue: HIDGetFloatValueFn?
    private var cachedHIDClient: CFTypeRef?

    private let kSMCHandleYPCEvent: UInt32 = 2
    private let kSMCReadKey: UInt8 = 5
    private let kSMCGetKeyFromIndex: UInt8 = 8
    private let kSMCGetKeyInfo: UInt8 = 9

    private init() {
        self.hardwareModel = Self.readSysctlString("hw.model") ?? "Mac"
        self.cpuBrand = Self.readSysctlString("machdep.cpu.brand_string") ?? "Apple Silicon"
        loadIOHIDThermalSymbols()
    }

    deinit {
        sessionLock.lock()
        sessionIsOpen = false
        sessionGeneration &+= 1
        sessionLock.unlock()
        lock.lock()
        closeHardwareLocked()
        clearSensorCacheLocked()
        lock.unlock()
    }

    // MARK: - Sampling Session (hardware connection lifetime)

    /// 开启一轮采集会话并返回会话令牌；模块关闭后重新开启时会换新令牌。
    public func beginSession() -> UInt64 {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        sessionGeneration &+= 1
        sessionIsOpen = true
        return sessionGeneration
    }

    /// 结束当前会话：立即作废在途与后续采集（主线程只做 O(1) 状态切换，不碰硬件锁），
    /// 真正的 SMC / IOHID 断开动作排到后台串行队列，等所有在途采集结束后再执行。
    public func endSession() {
        sessionLock.lock()
        sessionIsOpen = false
        sessionGeneration &+= 1
        let shutdownGeneration = sessionGeneration
        sessionLock.unlock()

        hardwareQueue.async { [weak self] in
            self?.performDisconnect(shutdownGeneration: shutdownGeneration)
        }
    }

    /// 在后台串行队列上采集一次快照。会话已结束（模块关闭）时立刻返回空快照，
    /// 并且不会重新打开 SMC / IOHID 句柄。
    public func captureSnapshot(session: UInt64) async -> FanTelemetrySnapshot {
        await withCheckedContinuation { continuation in
            hardwareQueue.async {
                continuation.resume(returning: self.captureSnapshotOnHardwareQueue(session: session))
            }
        }
    }

    private func captureSnapshotOnHardwareQueue(session: UInt64) -> FanTelemetrySnapshot {
        // 会话已关闭：直接早退，绝不重新打开任何硬件句柄。
        guard isSessionCurrent(session) else { return .empty }

        lock.lock()
        defer { lock.unlock() }
        // 拿到硬件锁后再校验一次：断开任务可能刚好排在这之前。
        guard isSessionCurrent(session) else { return .empty }

        let connected = ensureSMCConnectedLocked(session: session)
        let fans = connected ? readFansLocked(session: session) : []
        let sensors = readAllSensorsLocked(smcConnected: connected, session: session)

        // 采集途中模块被关闭：丢弃半成品，已打开的句柄交给排队中的断开任务清理。
        guard isSessionCurrent(session) else { return .empty }

        return FanTelemetrySnapshot(
            fans: fans,
            sensors: sensors,
            timestamp: Date(),
            hardwareModel: hardwareModel,
            cpuBrand: cpuBrand,
            smcConnected: connected
        )
    }

    private func performDisconnect(shutdownGeneration: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        // 传感器键缓存无论是否有新会话都可以安全清空，下次采集会重新发现。
        clearSensorCacheLocked()
        // 期间若已开启新会话，句柄归新会话所有，不能关掉。
        guard isShutdownCurrent(shutdownGeneration) else { return }
        closeHardwareLocked()
    }

    private func closeHardwareLocked() {
        cachedHIDClient = nil
        if smcConn != 0 {
            IOServiceClose(smcConn)
            smcConn = 0
        }
    }

    private func clearSensorCacheLocked() {
        keyMetaCache.removeAll()
        discoveredTempKeys.removeAll()
        hasDiscoveredTempKeys = false
    }

    /// 会话令牌是否仍属于当前开启中的会话。
    private func isSessionCurrent(_ session: UInt64) -> Bool {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        return sessionIsOpen && sessionGeneration == session
    }

    /// 是否仍停留在同一次关闭状态（期间没有重新开启会话）。
    private func isShutdownCurrent(_ shutdownGeneration: UInt64) -> Bool {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        return !sessionIsOpen && sessionGeneration == shutdownGeneration
    }

    // MARK: - Low-Level AppleSMC Helpers

    @discardableResult
    private func ensureSMCConnectedLocked(session: UInt64) -> Bool {
        if smcConn != 0 { return true }
        // 会话已关闭时不再重开 SMC 连接，避免关闭瞬间重新占用硬件句柄。
        guard isSessionCurrent(session) else { return false }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return false }
        var conn: io_connect_t = 0
        let kr = IOServiceOpen(service, mach_task_self_, 0, &conn)
        IOObjectRelease(service)
        guard kr == kIOReturnSuccess else { return false }
        smcConn = conn
        return true
    }

    private func fourCC(_ s: String) -> UInt32 {
        var r: UInt32 = 0
        for b in s.utf8.prefix(4) { r = (r << 8) | UInt32(b) }
        return r
    }

    private func fromFourCC(_ v: UInt32) -> String {
        let bytes: [UInt8] = [
            UInt8((v >> 24) & 0xFF),
            UInt8((v >> 16) & 0xFF),
            UInt8((v >> 8) & 0xFF),
            UInt8(v & 0xFF),
        ]
        return String(bytes: bytes, encoding: .ascii) ?? ""
    }

    private func smcCallLocked(_ input: inout SMCParamStruct) -> (kern_return_t, SMCParamStruct) {
        guard smcConn != 0 else { return (kIOReturnNotOpen, SMCParamStruct()) }
        var output = SMCParamStruct()
        var outSize = MemoryLayout<SMCParamStruct>.stride
        let kr = IOConnectCallStructMethod(
            smcConn,
            kSMCHandleYPCEvent,
            &input,
            MemoryLayout<SMCParamStruct>.stride,
            &output,
            &outSize
        )
        return (kr, output)
    }

    private func keyMetaLocked(_ key: String) -> SMCKeyMeta? {
        if let cached = keyMetaCache[key] { return cached }
        var inp = SMCParamStruct()
        inp.key = fourCC(key)
        inp.data8 = kSMCGetKeyInfo
        let (kr, out) = smcCallLocked(&inp)
        guard kr == kIOReturnSuccess, out.result == 0, out.ki_dataSize > 0 else { return nil }
        let meta = SMCKeyMeta(dataSize: out.ki_dataSize, dataType: fromFourCC(out.ki_dataType))
        keyMetaCache[key] = meta
        return meta
    }

    private func readRawKeyLocked(_ key: String) -> (meta: SMCKeyMeta, bytes: [UInt8])? {
        guard let meta = keyMetaLocked(key) else { return nil }
        var inp = SMCParamStruct()
        inp.key = fourCC(key)
        inp.ki_dataSize = meta.dataSize
        inp.data8 = kSMCReadKey
        let (kr, out) = smcCallLocked(&inp)
        guard kr == kIOReturnSuccess, out.result == 0 else { return nil }
        let count = min(Int(meta.dataSize), 32)
        let bytes = withUnsafeBytes(of: out.bytes) { Array($0.prefix(count)) }
        return (meta, bytes)
    }

    private func readNumericLocked(_ key: String) -> Double? {
        guard let (meta, bytes) = readRawKeyLocked(key) else { return nil }
        switch meta.dataType {
        case "flt ":
            guard bytes.count >= 4 else { return nil }
            let bits = UInt32(bytes[0])
                | (UInt32(bytes[1]) << 8)
                | (UInt32(bytes[2]) << 16)
                | (UInt32(bytes[3]) << 24)
            let v = Double(Float(bitPattern: bits))
            return v.isFinite ? v : nil
        case "fpe2":
            guard bytes.count >= 2 else { return nil }
            let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
            return Double(raw) / 4.0
        case "sp78":
            guard bytes.count >= 2 else { return nil }
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            return Double(raw) / 256.0
        case "ui8 ":
            guard bytes.count >= 1 else { return nil }
            return Double(bytes[0])
        case "ui16":
            guard bytes.count >= 2 else { return nil }
            return Double((UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
        case "ui32":
            guard bytes.count >= 4 else { return nil }
            let raw = (UInt32(bytes[0]) << 24)
                | (UInt32(bytes[1]) << 16)
                | (UInt32(bytes[2]) << 8)
                | UInt32(bytes[3])
            return Double(raw)
        default:
            return nil
        }
    }

    // MARK: - Fan Discovery & Reading

    private func readFansLocked(session: UInt64) -> [FanHardwareInfo] {
        guard let rawCount = readNumericLocked("FNum") else { return [] }
        let count = min(max(Int(rawCount.rounded()), 0), 8)
        guard count > 0 else { return [] }

        let fsForceMask = Int((readNumericLocked("FS! ") ?? 0).rounded())
        var result: [FanHardwareInfo] = []

        for idx in 0..<count {
            // 会话中途被关闭：立刻停止后续 SMC 读取。
            guard isSessionCurrent(session) else { return [] }
            let current = max(0.0, readNumericLocked("F\(idx)Ac") ?? 0.0)
            let minRPM = max(200.0, readNumericLocked("F\(idx)Mn") ?? 1000.0)
            let maxRPM = max(minRPM + 500.0, readNumericLocked("F\(idx)Mx") ?? 5000.0)
            let target = max(0.0, readNumericLocked("F\(idx)Tg") ?? current)

            let manual: Bool
            if let modeVal = readNumericLocked("F\(idx)Md") {
                manual = Int(modeVal.rounded()) != 0
            } else {
                manual = (fsForceMask & (1 << idx)) != 0
            }

            let rawID = readFanIdentifierLocked(index: idx)
            let displayName = localizedFanName(rawIdentifier: rawID, index: idx, totalCount: count)

            result.append(FanHardwareInfo(
                index: idx,
                name: displayName,
                rawIdentifier: rawID,
                currentRPM: current,
                minRPM: minRPM,
                maxRPM: maxRPM,
                targetRPM: target,
                hardwareModeManual: manual
            ))
        }

        return result
    }

    private func readFanIdentifierLocked(index: Int) -> String {
        guard let (_, bytes) = readRawKeyLocked("F\(index)ID"), bytes.count > 4 else { return "" }
        // F{i}ID typically has a 4-byte header followed by a null-terminated ASCII descriptor
        let tail = bytes.dropFirst(4).prefix(while: { $0 != 0 })
        let cleaned = tail.filter { $0 >= 32 && $0 < 127 }
        return String(bytes: cleaned, encoding: .ascii)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private func localizedFanName(rawIdentifier: String, index: Int, totalCount: Int) -> String {
        let lower = rawIdentifier.lowercased()
        if lower.contains("left") { return "左侧风扇" }
        if lower.contains("right") { return "右侧风扇" }
        if lower.contains("exhaust") { return "排气风扇" }
        if lower.contains("intake") { return "进气风扇" }
        if lower.contains("main") || lower.contains("system") { return "主风扇" }
        if lower.contains("cpu") { return "CPU 风扇" }
        if lower.contains("gpu") { return "GPU 风扇" }
        if lower.contains("psu") || lower.contains("power") { return "电源风扇" }
        if !rawIdentifier.isEmpty { return rawIdentifier }
        if totalCount == 1 { return "系统风扇" }
        if totalCount == 2 { return index == 0 ? "左侧风扇" : "右侧风扇" }
        return "风扇 \(index + 1)"
    }

    // MARK: - Temperature Sensors (AppleSMC + IOHID + AppleSmartBattery)

    private func discoverSMCTempKeysLocked(session: UInt64) {
        guard !hasDiscoveredTempKeys else { return }
        hasDiscoveredTempKeys = true

        guard let totalVal = readNumericLocked("#KEY") else { return }
        let total = min(max(Int(totalVal.rounded()), 0), 4096)
        var keys: [String] = []
        keys.reserveCapacity(160)

        for idx in 0..<total {
            // 会话中途被关闭：放弃本轮发现，且不缓存半成品结果（下次新会话重新发现）。
            if idx % 32 == 0, !isSessionCurrent(session) {
                discoveredTempKeys = []
                hasDiscoveredTempKeys = false
                return
            }
            var inp = SMCParamStruct()
            inp.data8 = kSMCGetKeyFromIndex
            inp.data32 = UInt32(idx)
            let (kr, out) = smcCallLocked(&inp)
            guard kr == kIOReturnSuccess, out.result == 0 else { continue }
            let name = fromFourCC(out.key)
            guard name.hasPrefix("T"), name.count == 4 else { continue }
            if let v = readNumericLocked(name), v > 10.0 && v < 125.0 {
                keys.append(name)
            }
        }
        discoveredTempKeys = keys.sorted()
    }

    private func readAllSensorsLocked(smcConnected: Bool, session: UInt64) -> [ThermalSensorInfo] {
        var rawSensors: [ThermalSensorInfo] = []

        var cpuTemps: [Double] = []
        var cpuPeakCandidates: [Double] = []
        var gpuTemps: [Double] = []
        var ssdTemps: [Double] = []
        var socTemps: [Double] = []
        var batteryTemps: [Double] = []

        // 1. AppleSMC temperature sensors
        if smcConnected, isSessionCurrent(session) {
            discoverSMCTempKeysLocked(session: session)
            var pCorePrimaryCount = 0
            var eCorePrimaryCount = 0
            var gpuPrimaryCount = 0
            var socPrimaryCount = 0
            var pmuPrimaryCount = 0

            var iterIndex = 0
            for key in discoveredTempKeys {
                iterIndex += 1
                // 长循环每 32 个键校验一次会话，停用后立刻退出，避免继续占用 SMC。
                if iterIndex % 32 == 0, !isSessionCurrent(session) { break }
                guard let temp = readNumericLocked(key), temp > 10.0 && temp < 125.0 else { continue }
                let meta = classifySMCSensor(
                    key: key,
                    pCorePrimaryCount: &pCorePrimaryCount,
                    eCorePrimaryCount: &eCorePrimaryCount,
                    gpuPrimaryCount: &gpuPrimaryCount,
                    socPrimaryCount: &socPrimaryCount,
                    pmuPrimaryCount: &pmuPrimaryCount
                )
                rawSensors.append(ThermalSensorInfo(
                    id: "smc:\(key)",
                    name: meta.name,
                    rawKey: "SMC: \(key)",
                    category: meta.category,
                    celsius: temp,
                    isVirtual: false,
                    isPrimary: meta.isPrimary
                ))

                switch meta.aggregateBucket {
                case .cpuAvg:
                    cpuTemps.append(temp)
                    cpuPeakCandidates.append(temp)
                case .cpuPeak:
                    cpuPeakCandidates.append(temp)
                case .gpu:
                    gpuTemps.append(temp)
                case .ssd:
                    ssdTemps.append(temp)
                case .soc:
                    socTemps.append(temp)
                case .battery:
                    batteryTemps.append(temp)
                case .none:
                    break
                }
            }
        }

        // 2. IOHIDEventSystemClient Apple Silicon thermal sensors
        let hidSensors = isSessionCurrent(session) ? readIOHIDThermalSensors(session: session) : []
        var hidPMUCount = 0
        for (product, temp) in hidSensors {
            let lower = product.lowercased()
            let (name, cat, primary, bucket) = classifyHIDSensor(
                product: product,
                lower: lower,
                hidPMUCount: &hidPMUCount,
                hasSMCSensors: !discoveredTempKeys.isEmpty
            )
            rawSensors.append(ThermalSensorInfo(
                id: "hid:\(product)",
                name: name,
                rawKey: "HID: \(product)",
                category: cat,
                celsius: temp,
                isVirtual: false,
                isPrimary: primary
            ))
            switch bucket {
            case .cpuAvg:
                cpuTemps.append(temp)
                cpuPeakCandidates.append(temp)
            case .cpuPeak:
                cpuPeakCandidates.append(temp)
            case .gpu:
                gpuTemps.append(temp)
            case .ssd:
                ssdTemps.append(temp)
            case .soc:
                socTemps.append(temp)
            case .battery:
                batteryTemps.append(temp)
            case .none:
                break
            }
        }

        // 3. AppleSmartBattery temperature (MacBooks)
        if isSessionCurrent(session), let battTemp = readAppleSmartBatteryTempCelsius() {
            batteryTemps.append(battTemp)
            rawSensors.append(ThermalSensorInfo(
                id: "iokit:battery",
                name: "内置电池温度",
                rawKey: "AppleSmartBattery",
                category: .battery,
                celsius: battTemp,
                isVirtual: false,
                isPrimary: true
            ))
        }

        // 4. Build Macs Fan Control style aggregate/summary virtual sensors
        var summary: [ThermalSensorInfo] = []

        if !cpuTemps.isEmpty {
            let avg = cpuTemps.reduce(0, +) / Double(cpuTemps.count)
            summary.append(ThermalSensorInfo(
                id: "virtual:cpu_avg",
                name: "CPU 核心平均温度",
                rawKey: "综合 · \(cpuTemps.count) 传感器",
                category: .summary,
                celsius: avg,
                isVirtual: true,
                isPrimary: true
            ))
        }

        if let maxCPU = cpuPeakCandidates.max() {
            summary.append(ThermalSensorInfo(
                id: "virtual:cpu_max",
                name: "CPU 峰值温度",
                rawKey: "综合 · 最高核心",
                category: .summary,
                celsius: maxCPU,
                isVirtual: true,
                isPrimary: true
            ))
        }

        if !gpuTemps.isEmpty {
            let avgGPU = gpuTemps.reduce(0, +) / Double(gpuTemps.count)
            summary.append(ThermalSensorInfo(
                id: "virtual:gpu_avg",
                name: "GPU 平均温度",
                rawKey: "综合 · \(gpuTemps.count) 传感器",
                category: .summary,
                celsius: avgGPU,
                isVirtual: true,
                isPrimary: true
            ))
        }

        if let maxSSD = ssdTemps.max() {
            summary.append(ThermalSensorInfo(
                id: "virtual:ssd_max",
                name: "SSD 固态硬盘温度",
                rawKey: "综合 · NAND 存储",
                category: .summary,
                celsius: maxSSD,
                isVirtual: true,
                isPrimary: true
            ))
        }

        if !socTemps.isEmpty {
            let avgSoC = socTemps.reduce(0, +) / Double(socTemps.count)
            summary.append(ThermalSensorInfo(
                id: "virtual:soc_avg",
                name: "SoC 芯片平均温度",
                rawKey: "综合 · \(socTemps.count) 传感器",
                category: .summary,
                celsius: avgSoC,
                isVirtual: true,
                isPrimary: true
            ))
        }

        if let maxBatt = batteryTemps.max() {
            summary.append(ThermalSensorInfo(
                id: "virtual:battery",
                name: "电池温度",
                rawKey: "综合 · 电池",
                category: .summary,
                celsius: maxBatt,
                isVirtual: true,
                isPrimary: true
            ))
        }

        // Deduplicate by id (preserving first occurrence) and sort cleanly
        var seen = Set<String>()
        var combined: [ThermalSensorInfo] = []
        for s in summary + rawSensors {
            if seen.insert(s.id).inserted {
                combined.append(s)
            }
        }

        combined.sort { lhs, rhs in
            if lhs.category.sortRank != rhs.category.sortRank {
                return lhs.category.sortRank < rhs.category.sortRank
            }
            if lhs.isPrimary != rhs.isPrimary {
                return lhs.isPrimary && !rhs.isPrimary
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }

        return combined
    }

    private enum AggregateBucket {
        case cpuAvg
        case cpuPeak
        case gpu
        case ssd
        case soc
        case battery
        case none
    }

    private struct SensorClassification {
        let name: String
        let category: ThermalSensorCategory
        let isPrimary: Bool
        let aggregateBucket: AggregateBucket
    }

    private func classifySMCSensor(
        key: String,
        pCorePrimaryCount: inout Int,
        eCorePrimaryCount: inout Int,
        gpuPrimaryCount: inout Int,
        socPrimaryCount: inout Int,
        pmuPrimaryCount: inout Int
    ) -> SensorClassification {
        // Explicit well-known Intel & Apple Silicon SMC keys
        let exactNames: [String: (String, ThermalSensorCategory, Bool, AggregateBucket)] = [
            "TCMb": ("CPU 综合集群", .cpu, true, .cpuAvg),
            "TCMz": ("CPU 核心热峰值", .cpu, true, .cpuPeak),
            "TC0D": ("CPU 核心 Die", .cpu, true, .cpuAvg),
            "TC0P": ("CPU 附近", .cpu, true, .cpuAvg),
            "TC0E": ("CPU 封装 E", .cpu, true, .cpuAvg),
            "TC0F": ("CPU 封装 F", .cpu, true, .cpuAvg),
            "TC0H": ("CPU 散热片", .cpu, true, .none),
            "TG0D": ("GPU 核心 Die", .gpu, true, .gpu),
            "TG0P": ("GPU 附近", .gpu, true, .gpu),
            "TG0H": ("GPU 散热片", .gpu, true, .none),
            "TH0a": ("SSD 固态硬盘 A", .storage, true, .ssd),
            "TH0b": ("SSD 固态硬盘 B", .storage, true, .ssd),
            "TH0p": ("SSD 控制器附近", .storage, true, .ssd),
            "TH0x": ("SSD NAND 模组", .storage, false, .ssd),
            "TH0P": ("硬盘附近", .storage, true, .ssd),
            "TB0T": ("电池温度主传感器", .battery, true, .battery),
            "TB1T": ("电池温度传感器 1", .battery, true, .battery),
            "TB2T": ("电池温度传感器 2", .battery, true, .battery),
            "Tm0p": ("主板内存附近 1", .board, true, .none),
            "Tm1p": ("主板内存附近 2", .board, true, .none),
            "Tm2p": ("主板附近 3", .board, false, .none),
            "Tm0P": ("主板附近", .board, true, .none),
            "TM0P": ("内存插槽附近", .board, true, .none),
            "Ta0p": ("机箱气流温度", .board, true, .none),
            "Ta0P": ("环境进风温度", .board, true, .none),
            "TaLP": ("左侧进风气流", .board, true, .none),
            "TaRF": ("右侧进风气流", .board, true, .none),
            "TW0P": ("Wi-Fi 无线模块", .board, true, .none),
            "Ts0P": ("掌托表面", .board, true, .none),
            "TN0D": ("芯片组 Die", .board, true, .none),
            "TN0P": ("芯片组附近", .board, true, .none),
            "TPSD": ("电源模块 Die", .board, true, .none),
            "TPSP": ("电源供电附近", .board, true, .none),
            "TSCD": ("系统控制电路", .board, false, .none),
            "TPDX": ("PMU 供电峰值", .board, true, .none),
            "TRDX": ("稳压模块峰值", .board, false, .none),
        ]

        if let match = exactNames[key] {
            return SensorClassification(
                name: match.0,
                category: match.1,
                isPrimary: match.2,
                aggregateBucket: match.3
            )
        }

        // Prefix-based classification for Apple Silicon (M1 / M2 / M3 / M4) & multi-core Intel
        if key.hasPrefix("TC") {
            let coreLabel = String(key.dropFirst(2))
            return SensorClassification(
                name: "CPU 核心 \(coreLabel)",
                category: .cpu,
                isPrimary: true,
                aggregateBucket: .cpuAvg
            )
        }

        if key.hasPrefix("Tp") {
            pCorePrimaryCount += 1
            let isPrimary = pCorePrimaryCount <= 8
            return SensorClassification(
                name: "CPU 性能核 \(pCorePrimaryCount) (\(key))",
                category: .cpu,
                isPrimary: isPrimary,
                aggregateBucket: .cpuAvg
            )
        }

        if key.hasPrefix("Te") {
            eCorePrimaryCount += 1
            let isPrimary = eCorePrimaryCount <= 4
            return SensorClassification(
                name: "CPU 能效核 \(eCorePrimaryCount) (\(key))",
                category: .cpu,
                isPrimary: isPrimary,
                aggregateBucket: .cpuAvg
            )
        }

        if key.hasPrefix("Tg") || key.hasPrefix("TG") {
            gpuPrimaryCount += 1
            let isPrimary = gpuPrimaryCount <= 6
            return SensorClassification(
                name: "GPU 核心 \(gpuPrimaryCount) (\(key))",
                category: .gpu,
                isPrimary: isPrimary,
                aggregateBucket: .gpu
            )
        }

        if key.hasPrefix("TH") {
            return SensorClassification(
                name: "存储传感器 (\(key))",
                category: .storage,
                isPrimary: false,
                aggregateBucket: .ssd
            )
        }

        if key.hasPrefix("TB") {
            return SensorClassification(
                name: "电池传感器 (\(key))",
                category: .battery,
                isPrimary: false,
                aggregateBucket: .battery
            )
        }

        if key.hasPrefix("Ts") {
            socPrimaryCount += 1
            let isPrimary = socPrimaryCount <= 4
            return SensorClassification(
                name: "SoC 芯片传感器 \(socPrimaryCount) (\(key))",
                category: .board,
                isPrimary: isPrimary,
                aggregateBucket: .soc
            )
        }

        if key.hasPrefix("TP") || key.hasPrefix("TR") {
            pmuPrimaryCount += 1
            let isPrimary = pmuPrimaryCount <= 2
            return SensorClassification(
                name: "电源管理传感器 (\(key))",
                category: .board,
                isPrimary: isPrimary,
                aggregateBucket: .none
            )
        }

        return SensorClassification(
            name: "硬件传感器 (\(key))",
            category: .other,
            isPrimary: false,
            aggregateBucket: .none
        )
    }

    private func classifyHIDSensor(
        product: String,
        lower: String,
        hidPMUCount: inout Int,
        hasSMCSensors: Bool
    ) -> (String, ThermalSensorCategory, Bool, AggregateBucket) {
        if lower.contains("nand") {
            return ("SSD NAND 闪存 (\(product))", .storage, true, .ssd)
        }
        if lower.contains("battery") || lower.contains("gas gauge") {
            return ("电池温度 (\(product))", .battery, true, .battery)
        }
        if lower.contains("gpu") {
            return ("GPU 核心 (\(product))", .gpu, !hasSMCSensors, .gpu)
        }
        if lower.contains("pacc") || lower.contains("eacc") {
            return ("CPU 核心 (\(product))", .cpu, !hasSMCSensors, .cpuAvg)
        }
        if lower.contains("soc") {
            return ("SoC 芯片 (\(product))", .board, !hasSMCSensors, .soc)
        }
        if lower.contains("tdie") {
            hidPMUCount += 1
            let primary = !hasSMCSensors && hidPMUCount <= 6
            return ("PMU 芯片核心 (\(product))", .other, primary, hasSMCSensors ? .none : .cpuAvg)
        }
        if lower.contains("tdev") {
            return ("PMU 主板设备 (\(product))", .other, false, .none)
        }
        return (product, .other, false, .none)
    }

    // MARK: - IOHIDEventSystemClient Dynamic Loader

    private func loadIOHIDThermalSymbols() {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW) else {
            return
        }
        if let s = dlsym(handle, "IOHIDEventSystemClientCreate") {
            hidCreate = unsafeBitCast(s, to: HIDCreateFn.self)
        }
        if let s = dlsym(handle, "IOHIDEventSystemClientSetMatching") {
            hidSetMatching = unsafeBitCast(s, to: HIDSetMatchingFn.self)
        }
        if let s = dlsym(handle, "IOHIDEventSystemClientCopyServices") {
            hidCopyServices = unsafeBitCast(s, to: HIDCopyServicesFn.self)
        }
        if let s = dlsym(handle, "IOHIDServiceClientCopyProperty") {
            hidCopyProperty = unsafeBitCast(s, to: HIDCopyPropertyFn.self)
        }
        if let s = dlsym(handle, "IOHIDServiceClientCopyEvent") {
            hidCopyEvent = unsafeBitCast(s, to: HIDCopyEventFn.self)
        }
        if let s = dlsym(handle, "IOHIDEventGetFloatValue") {
            hidGetFloatValue = unsafeBitCast(s, to: HIDGetFloatValueFn.self)
        }
    }

    private func readIOHIDThermalSensors(session: UInt64) -> [(String, Double)] {
        guard let create = hidCreate,
              let setMatching = hidSetMatching,
              let copyServices = hidCopyServices,
              let copyProperty = hidCopyProperty,
              let copyEvent = hidCopyEvent,
              let getFloat = hidGetFloatValue
        else { return [] }
        // 会话已关闭：不创建也不复用 IOHID 客户端。
        guard isSessionCurrent(session) else { return [] }

        let client: CFTypeRef
        if let existing = cachedHIDClient {
            client = existing
        } else {
            guard let created = create(kCFAllocatorDefault)?.takeRetainedValue() else { return [] }
            let matching: [String: Any] = ["PrimaryUsagePage": 0xFF00, "PrimaryUsage": 5]
            setMatching(created, matching as CFDictionary)
            cachedHIDClient = created
            client = created
        }

        guard let services = copyServices(client)?.takeRetainedValue() as? [AnyObject] else { return [] }

        var results: [(String, Double)] = []
        results.reserveCapacity(services.count)
        for (svcIndex, svc) in services.enumerated() {
            // 服务数量较多时同样支持中途退出，防止关闭后仍长时间占用 IOHID。
            if svcIndex % 16 == 0, !isSessionCurrent(session) { return [] }
            guard let product = copyProperty(svc, "Product" as CFString)?.takeRetainedValue() as? String, !product.isEmpty else {
                continue
            }
            if let event = copyEvent(svc, 15, 0, 0)?.takeRetainedValue() { // kIOHIDEventTypeTemperature = 15
                let celsius = getFloat(event, 15 << 16)
                if celsius.isFinite && celsius > 10.0 && celsius < 125.0 {
                    results.append((product, celsius))
                }
            }
        }
        return results
    }

    private func readAppleSmartBatteryTempCelsius() -> Double? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var propsRef: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == kIOReturnSuccess,
              let props = propsRef?.takeRetainedValue() as? [String: Any],
              let rawTemp = props["Temperature"] as? Int, rawTemp > 0
        else { return nil }
        // AppleSmartBattery reports Temperature in centi-Kelvin or centi-Celsius depending on hardware
        let celsius: Double
        if rawTemp > 20000 {
            celsius = Double(rawTemp) / 100.0 - 273.15
        } else {
            celsius = Double(rawTemp) / 100.0
        }
        guard celsius > 5.0 && celsius < 95.0 else { return nil }
        return celsius
    }

    private static func readSysctlString(_ name: String) -> String? {
        var size: Int = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }
}
