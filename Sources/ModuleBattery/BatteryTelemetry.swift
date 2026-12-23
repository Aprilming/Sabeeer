import Foundation
import IOKit
import IOKit.ps

public struct BatterySnapshot: Equatable, Sendable {
    public var hasBattery: Bool
    public var percentage: Int
    public var currentCapacityMah: Int
    public var fullChargeCapacityMah: Int
    public var designCapacityMah: Int
    public var nominalChargeCapacityMah: Int
    public var cycleCount: Int
    public var healthPercent: Int
    public var temperatureCelsius: Double?
    public var voltageMillivolts: Int
    public var amperageMilliamps: Int
    public var chargingPowerWatts: Double
    public var systemPowerInWatts: Double?
    public var isCharging: Bool
    public var isFullyCharged: Bool
    public var isExternalConnected: Bool
    public var isExternalChargeCapable: Bool
    public var timeToFullMinutes: Int?
    public var timeToEmptyMinutes: Int?
    public var adapterWatts: Int?
    public var adapterName: String?
    public var notChargingReason: Int

    public static let empty = BatterySnapshot(
        hasBattery: false,
        percentage: 0,
        currentCapacityMah: 0,
        fullChargeCapacityMah: 0,
        designCapacityMah: 0,
        nominalChargeCapacityMah: 0,
        cycleCount: 0,
        healthPercent: 100,
        temperatureCelsius: nil,
        voltageMillivolts: 0,
        amperageMilliamps: 0,
        chargingPowerWatts: 0,
        systemPowerInWatts: nil,
        isCharging: false,
        isFullyCharged: false,
        isExternalConnected: false,
        isExternalChargeCapable: false,
        timeToFullMinutes: nil,
        timeToEmptyMinutes: nil,
        adapterWatts: nil,
        adapterName: nil,
        notChargingReason: 0
    )

    // MARK: - Formatted Display Strings

    public var percentageText: String {
        "\(percentage)%"
    }

    public var currentCapacityText: String {
        currentCapacityMah > 0 ? "\(currentCapacityMah)mAh" : "--"
    }

    public var fullChargeCapacityText: String {
        fullChargeCapacityMah > 0 ? "\(fullChargeCapacityMah)mAh" : "--"
    }

    public var designCapacityText: String {
        designCapacityMah > 0 ? "\(designCapacityMah)mAh" : "--"
    }

    public var cycleCountText: String {
        "\(cycleCount)"
    }

    public var healthText: String {
        "\(healthPercent)%"
    }

    public var temperatureText: String {
        guard let temp = temperatureCelsius else { return "--" }
        return String(format: "%.1f°C", temp)
    }

    public var temperatureShortText: String {
        guard let temp = temperatureCelsius else { return "--" }
        return "\(Int(temp.rounded(.towardZero)))°C"
    }

    public var powerText: String {
        if abs(chargingPowerWatts) < 0.05 {
            return "0.0 W"
        }
        return String(format: "%.1f W", abs(chargingPowerWatts))
    }

    public var signedPowerText: String {
        if abs(chargingPowerWatts) < 0.05 {
            return "0.0 W"
        }
        if chargingPowerWatts > 0 {
            return String(format: "+%.1f W", chargingPowerWatts)
        }
        return String(format: "%.1f W", chargingPowerWatts)
    }

    public var timeToFullText: String {
        if isFullyCharged {
            return "已充满"
        }
        if !isCharging {
            return "未在充电"
        }
        guard let mins = timeToFullMinutes, mins > 0 else {
            return "计算中..."
        }
        return Self.formatDuration(minutes: mins)
    }

    public var powerSourceText: String {
        if isExternalConnected {
            return "电源适配器"
        }
        return "电池"
    }

    public var adapterDetailText: String {
        if !isExternalConnected {
            return "电池供电"
        }
        if let watts = adapterWatts, watts > 0 {
            if let name = adapterName, !name.isEmpty {
                return "\(name) (\(watts)W)"
            }
            return "电源适配器 (\(watts)W)"
        }
        return "电源适配器"
    }

    public var timeRemainingText: String {
        if isExternalConnected && chargingPowerWatts >= -0.2 {
            return "无限制"
        }
        guard let mins = timeToEmptyMinutes, mins > 0 else {
            return "计算中..."
        }
        return Self.formatDuration(minutes: mins)
    }

    public static func formatDuration(minutes: Int) -> String {
        let hours = minutes / 60
        let mins = minutes % 60
        if hours > 0 && mins > 0 {
            return "\(hours) 小时 \(mins) 分钟"
        } else if hours > 0 {
            return "\(hours) 小时"
        } else {
            return "\(mins) 分钟"
        }
    }
}

public final class BatteryTelemetryReader: @unchecked Sendable {
    private let cacheLock = NSLock()
    private var cachedSystemHealthPercent: Int?
    private var lastSystemHealthFetch: Date = .distantPast
    private var isFetchingSystemHealth = false

    public init() {}

    public func readSnapshot() -> BatterySnapshot {
        refreshSystemHealthIfNeeded()

        let matching = IOServiceMatching("AppleSmartBattery")
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else {
            return .empty
        }
        defer { IOObjectRelease(service) }

        var propsRef: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == kIOReturnSuccess,
              let props = propsRef?.takeRetainedValue() as? [String: Any]
        else {
            return .empty
        }

        let batteryInstalled = (props["BatteryInstalled"] as? Bool) ?? true
        if !batteryInstalled {
            return .empty
        }

        let batteryData = props["BatteryData"] as? [String: Any] ?? [:]
        let chargerData = props["ChargerData"] as? [String: Any] ?? [:]
        let adapterDetails = props["AdapterDetails"] as? [String: Any] ?? [:]
        let powerTelemetry = props["PowerTelemetryData"] as? [String: Any] ?? [:]

        // Percentage
        let rawCurrentPct = intValue(props["CurrentCapacity"]) ?? intValue(batteryData["CurrentCapacity"]) ?? 0
        let rawMaxPct = max(intValue(props["MaxCapacity"]) ?? intValue(batteryData["MaxCapacity"]) ?? 100, 1)
        let percentage: Int
        if rawMaxPct == 100 {
            percentage = min(max(rawCurrentPct, 0), 100)
        } else {
            percentage = min(max(Int((Double(rawCurrentPct) / Double(rawMaxPct) * 100.0).rounded()), 0), 100)
        }

        // Capacities in mAh
        let currentMah = intValue(props["AppleRawCurrentCapacity"])
            ?? intValue(batteryData["AppleRawCurrentCapacity"])
            ?? intValue(batteryData["RemainingCapacity"])
            ?? 0
        let fullChargeMah = intValue(props["AppleRawMaxCapacity"])
            ?? intValue(batteryData["AppleRawMaxCapacity"])
            ?? intValue(batteryData["FullChargeCapacity"])
            ?? 0
        let designMah = intValue(props["DesignCapacity"])
            ?? intValue(batteryData["DesignCapacity"])
            ?? 0
        let nominalMah = intValue(props["NominalChargeCapacity"])
            ?? intValue(batteryData["NominalChargeCapacity"])
            ?? fullChargeMah

        let cycleCount = intValue(props["CycleCount"]) ?? intValue(batteryData["CycleCount"]) ?? 0

        // Health percentage: prefer macOS System Profiler maximum capacity (matches System Settings), fallback to IOKit ratio
        let healthPercent: Int
        cacheLock.lock()
        let sysHealth = cachedSystemHealthPercent
        cacheLock.unlock()
        if let sysHealth {
            healthPercent = sysHealth
        } else if designMah > 0 {
            let basis = nominalMah > 0 ? nominalMah : fullChargeMah
            healthPercent = min(max(Int((Double(basis) / Double(designMah) * 100.0).rounded()), 0), 100)
        } else {
            healthPercent = 100
        }

        // Temperature: check top-level, BatteryData, child AppleSmartBatteryPack, then SMC TB0T fallback
        let temperatureC = readBatteryTemperatureCelsius(service: service, topProps: props, topBatteryData: batteryData)

        // Voltage & signed Amperage
        let voltageMv = intValue(props["Voltage"])
            ?? intValue(props["AppleRawBatteryVoltage"])
            ?? intValue(batteryData["Voltage"])
            ?? 0

        let amperageMa = signedIntValue(props["InstantAmperage"])
            ?? signedIntValue(props["Amperage"])
            ?? signedIntValue(batteryData["InstantAmperage"])
            ?? 0

        let computedWatts: Double
        if voltageMv > 0 {
            computedWatts = (Double(voltageMv) / 1000.0) * (Double(amperageMa) / 1000.0)
        } else if let battPowerMw = signedIntValue(powerTelemetry["BatteryPower"]) ?? signedIntValue(batteryData["BatteryPower"]) {
            computedWatts = Double(battPowerMw) / 1000.0
        } else {
            computedWatts = 0.0
        }

        let sysPowerInWatts: Double? = intValue(powerTelemetry["SystemPowerIn"]).map { Double($0) / 1000.0 }

        let isCharging = (props["IsCharging"] as? Bool) ?? ((intValue(chargerData["IsCharging"]) ?? 0) != 0)
        let isFullyCharged = (props["FullyCharged"] as? Bool) ?? ((intValue(batteryData["FullyCharged"]) ?? 0) != 0)
        let isExternalConnected = (props["ExternalConnected"] as? Bool) ?? false
        let isExternalChargeCapable = (props["ExternalChargeCapable"] as? Bool) ?? isExternalConnected

        let rawTimeToFull = intValue(props["AvgTimeToFull"]) ?? intValue(batteryData["AvgTimeToFull"])
        let timeToFull = (rawTimeToFull != nil && rawTimeToFull! > 0 && rawTimeToFull! < 65535) ? rawTimeToFull : nil

        let rawTimeToEmpty = intValue(props["AvgTimeToEmpty"])
            ?? intValue(props["TimeRemaining"])
            ?? intValue(batteryData["AvgTimeToEmpty"])
        let timeToEmpty = (rawTimeToEmpty != nil && rawTimeToEmpty! > 0 && rawTimeToEmpty! < 65535) ? rawTimeToEmpty : nil

        let adapterWatts = intValue(adapterDetails["Watts"])
        let adapterName = adapterDetails["Name"] as? String
        let notChargingReason = intValue(chargerData["NotChargingReason"]) ?? 0

        return BatterySnapshot(
            hasBattery: true,
            percentage: percentage,
            currentCapacityMah: currentMah,
            fullChargeCapacityMah: fullChargeMah,
            designCapacityMah: designMah,
            nominalChargeCapacityMah: nominalMah,
            cycleCount: cycleCount,
            healthPercent: healthPercent,
            temperatureCelsius: temperatureC,
            voltageMillivolts: voltageMv,
            amperageMilliamps: amperageMa,
            chargingPowerWatts: computedWatts,
            systemPowerInWatts: sysPowerInWatts,
            isCharging: isCharging,
            isFullyCharged: isFullyCharged,
            isExternalConnected: isExternalConnected,
            isExternalChargeCapable: isExternalChargeCapable,
            timeToFullMinutes: timeToFull,
            timeToEmptyMinutes: timeToEmpty,
            adapterWatts: adapterWatts,
            adapterName: adapterName,
            notChargingReason: notChargingReason
        )
    }

    // MARK: - Temperature Helpers

    private func readBatteryTemperatureCelsius(
        service: io_service_t,
        topProps: [String: Any],
        topBatteryData: [String: Any]
    ) -> Double? {
        if let raw = intValue(topProps["Temperature"]), let parsed = parseIOKitTemperature(raw) {
            return parsed
        }
        if let raw = intValue(topBatteryData["Temperature"]) ?? intValue(topBatteryData["VirtualTemperature"]),
           let parsed = parseIOKitTemperature(raw) {
            return parsed
        }

        // Apple Silicon macOS 15+/26+/27+: Temperature resides in child AppleSmartBatteryPack -> BatteryData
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
                   let raw = intValue(childBattData["Temperature"]) ?? intValue(childBattData["VirtualTemperature"]),
                   let parsed = parseIOKitTemperature(raw) {
                    return parsed
                }
            }
        }

        return readSMCBatteryTemperatureFallback()
    }

    private func parseIOKitTemperature(_ raw: Int) -> Double? {
        guard raw > 0 else { return nil }
        // Older Macs expose centi-Kelvin (e.g. 30515 => 32.0°C)
        if raw > 20000 {
            let celsius = (Double(raw) / 100.0) - 273.15
            return (celsius > -20 && celsius < 100) ? celsius : nil
        }
        // Apple Silicon AppleSmartBatteryPack exposes centi-Celsius (e.g. 3259 => 32.59°C)
        if raw > 200 {
            let celsius = Double(raw) / 100.0
            return (celsius > -20 && celsius < 100) ? celsius : nil
        }
        let celsius = Double(raw)
        return (celsius > -20 && celsius < 100) ? celsius : nil
    }

    private func readSMCBatteryTemperatureFallback() -> Double? {
        let smcService = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard smcService != 0 else { return nil }
        var conn: io_connect_t = 0
        let openKr = IOServiceOpen(smcService, mach_task_self_, 0, &conn)
        IOObjectRelease(smcService)
        guard openKr == kIOReturnSuccess else { return nil }
        defer { IOServiceClose(conn) }

        for key in ["TB0T", "TB1T", "TB2T"] {
            if let value = readSMCTemperatureKey(conn: conn, key: key), value > 0 && value < 95 {
                return value
            }
        }
        return nil
    }

    private struct ReadOnlySMCData {
        var key: UInt32 = 0
        var vers_major: UInt8 = 0
        var vers_minor: UInt8 = 0
        var vers_build: UInt8 = 0
        var vers_reserved: UInt8 = 0
        var vers_release: UInt16 = 0
        var vers_pad: UInt16 = 0
        var pl_version: UInt16 = 0
        var pl_length: UInt16 = 0
        var pl_cpuPLimit: UInt32 = 0
        var pl_gpuPLimit: UInt32 = 0
        var pl_memPLimit: UInt32 = 0
        var ki_dataSize: UInt32 = 0
        var ki_dataType: UInt32 = 0
        var ki_dataAttributes: UInt8 = 0
        var ki_pad1: UInt8 = 0
        var ki_pad2: UInt8 = 0
        var ki_pad3: UInt8 = 0
        var result: UInt8 = 0
        var status: UInt8 = 0
        var data8: UInt8 = 0
        var pad43: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: (
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
        ) = (
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
        )
    }

    private func fourCC(_ s: String) -> UInt32 {
        var r: UInt32 = 0
        for b in s.utf8.prefix(4) { r = (r << 8) | UInt32(b) }
        return r
    }

    private func readSMCTemperatureKey(conn: io_connect_t, key: String) -> Double? {
        var infoIn = ReadOnlySMCData()
        infoIn.key = fourCC(key)
        infoIn.data8 = 9
        var infoOut = ReadOnlySMCData()
        var outSize = MemoryLayout<ReadOnlySMCData>.stride
        guard IOConnectCallStructMethod(conn, 2, &infoIn, MemoryLayout<ReadOnlySMCData>.stride, &infoOut, &outSize) == kIOReturnSuccess,
              infoOut.result == 0, infoOut.ki_dataSize > 0
        else { return nil }

        var readIn = ReadOnlySMCData()
        readIn.key = fourCC(key)
        readIn.ki_dataSize = infoOut.ki_dataSize
        readIn.data8 = 5
        var readOut = ReadOnlySMCData()
        outSize = MemoryLayout<ReadOnlySMCData>.stride
        guard IOConnectCallStructMethod(conn, 2, &readIn, MemoryLayout<ReadOnlySMCData>.stride, &readOut, &outSize) == kIOReturnSuccess,
              readOut.result == 0
        else { return nil }

        let rawBytes: [UInt8] = withUnsafeBytes(of: readOut.bytes) { Array($0.prefix(Int(infoOut.ki_dataSize))) }
        let fltType = fourCC("flt ")
        let sp78Type = fourCC("sp78")
        if infoOut.ki_dataType == fltType, rawBytes.count >= 4 {
            let bits = UInt32(rawBytes[0])
                | (UInt32(rawBytes[1]) << 8)
                | (UInt32(rawBytes[2]) << 16)
                | (UInt32(rawBytes[3]) << 24)
            return Double(Float(bitPattern: bits))
        } else if infoOut.ki_dataType == sp78Type, rawBytes.count >= 2 {
            let signed = Int16(bitPattern: (UInt16(rawBytes[0]) << 8) | UInt16(rawBytes[1]))
            return Double(signed) / 256.0
        }
        return nil
    }

    // MARK: - Background System Battery Health (Matches System Settings)

    private func refreshSystemHealthIfNeeded() {
        cacheLock.lock()
        let shouldFetch = !isFetchingSystemHealth && Date().timeIntervalSince(lastSystemHealthFetch) > 600
        if shouldFetch {
            isFetchingSystemHealth = true
        }
        cacheLock.unlock()

        guard shouldFetch else { return }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            let fetched = Self.fetchSystemProfilerBatteryHealth()
            guard let self else { return }
            self.cacheLock.lock()
            if let fetched {
                self.cachedSystemHealthPercent = fetched
            }
            self.lastSystemHealthFetch = Date()
            self.isFetchingSystemHealth = false
            self.cacheLock.unlock()
        }
    }

    private static func fetchSystemProfilerBatteryHealth() -> Int? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        proc.arguments = ["SPPowerDataType", "-json"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0,
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let entries = root["SPPowerDataType"] as? [[String: Any]]
            else { return nil }

            for entry in entries {
                if let healthInfo = entry["sppower_battery_health_info"] as? [String: Any],
                   let raw = healthInfo["sppower_battery_health_maximum_capacity"] as? String {
                    let digits = raw.trimmingCharacters(in: CharacterSet.decimalDigits.inverted)
                    if let val = Int(digits), val > 0, val <= 100 {
                        return val
                    }
                }
            }
        } catch {
            return nil
        }
        return nil
    }

    // MARK: - Number Extraction

    private func intValue(_ value: Any?) -> Int? {
        if let n = value as? NSNumber {
            return n.intValue
        }
        if let i = value as? Int {
            return i
        }
        return nil
    }

    private func signedIntValue(_ value: Any?) -> Int? {
        if let n = value as? NSNumber {
            let signed64 = Int64(bitPattern: n.uint64Value)
            return Int(clamping: signed64)
        }
        if let i = value as? Int {
            return i
        }
        return nil
    }
}
