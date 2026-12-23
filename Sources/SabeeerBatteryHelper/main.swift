import Darwin
import Foundation
import IOKit
import IOKit.pwr_mgt
import IOKit.ps

// MARK: - Constants

private let kHelperVersion = "1.1.0"
private let kSocketPath = "/var/run/com.ming.sabeeer.batteryhelper.sock"
private let kSMCAttrWrite: UInt8 = 0x40
private let kSMCHandleYPCEvent: UInt32 = 2
private let kSMCReadKey: UInt8 = 5
private let kSMCWriteKey: UInt8 = 6
private let kSMCGetKeyInfo: UInt8 = 9

// MARK: - Exact 80-byte C ABI SMCParamStruct

private struct SMCKeyData {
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
    let key: String
    let dataSize: UInt32
    let dataType: UInt32
    let attributes: UInt8

    var isWritable: Bool {
        dataSize > 0 && (attributes & kSMCAttrWrite) != 0
    }
}

private struct SMCCapabilities: Codable {
    var hasCHTE: Bool = false
    var hasCH0B: Bool = false
    var hasCH0C: Bool = false
    var hasBCLM: Bool = false
    var hasCHIE: Bool = false
    var hasCH0I: Bool = false
    var hasCH0J: Bool = false
    var hasACLC: Bool = false

    var canInhibitChargingDirectly: Bool {
        hasCHTE || hasCH0B || hasCH0C || hasBCLM
    }

    var canInhibitAdapter: Bool {
        hasCHIE || hasCH0I || hasCH0J
    }
}

private struct FanCapabilities: Codable {
    var fanCount: Int = 0
    var hasFanModeKey: Bool = false
    var hasFSForce: Bool = false
    var hasFtst: Bool = false
    var hasTargetRPMKey: Bool = false
    var minRPMs: [Double] = []
    var maxRPMs: [Double] = []

    var canControlFans: Bool {
        fanCount > 0 && hasTargetRPMKey && (hasFanModeKey || hasFSForce)
    }
}

private struct FanTargetSpec: Codable {
    var fanIndex: Int
    var manual: Bool
    var targetRPM: Double?
}

// MARK: - Low-Level AppleSMC Controller

private final class SMCController {
    private var conn: io_connect_t = 0
    private var keyInfoCache: [String: SMCKeyMeta] = [:]
    private(set) var capabilities = SMCCapabilities()
    private(set) var fanCapabilities = FanCapabilities()

    init() {
        _ = ensureConnected()
        refreshCapabilities()
    }

    deinit {
        disconnect()
    }

    @discardableResult
    func ensureConnected() -> Bool {
        if conn != 0 { return true }
        let matching = IOServiceMatching("AppleSMC")
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return false }
        var newConn: io_connect_t = 0
        let kr = IOServiceOpen(service, mach_task_self_, 0, &newConn)
        IOObjectRelease(service)
        guard kr == kIOReturnSuccess else { return false }
        conn = newConn
        return true
    }

    func disconnect() {
        if conn != 0 {
            IOServiceClose(conn)
            conn = 0
        }
    }

    private func fourCC(_ s: String) -> UInt32 {
        var result: UInt32 = 0
        for b in s.utf8.prefix(4) {
            result = (result << 8) | UInt32(b)
        }
        return result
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

    private func smcCall(_ input: inout SMCKeyData) -> (kern_return_t, SMCKeyData) {
        guard ensureConnected() else {
            return (kIOReturnNotOpen, SMCKeyData())
        }
        var output = SMCKeyData()
        var outSize = MemoryLayout<SMCKeyData>.stride
        let kr = IOConnectCallStructMethod(
            conn,
            kSMCHandleYPCEvent,
            &input,
            MemoryLayout<SMCKeyData>.stride,
            &output,
            &outSize
        )
        return (kr, output)
    }

    func keyInfo(_ key: String) -> SMCKeyMeta? {
        if let cached = keyInfoCache[key] { return cached }
        var inp = SMCKeyData()
        inp.key = fourCC(key)
        inp.data8 = kSMCGetKeyInfo
        let (kr, out) = smcCall(&inp)
        guard kr == kIOReturnSuccess, out.result == 0, out.ki_dataSize > 0 else {
            return nil
        }
        let meta = SMCKeyMeta(
            key: key,
            dataSize: out.ki_dataSize,
            dataType: out.ki_dataType,
            attributes: out.ki_dataAttributes
        )
        keyInfoCache[key] = meta
        return meta
    }

    func readKey(_ key: String) -> [UInt8]? {
        guard let meta = keyInfo(key) else { return nil }
        var inp = SMCKeyData()
        inp.key = fourCC(key)
        inp.ki_dataSize = meta.dataSize
        inp.data8 = kSMCReadKey
        let (kr, out) = smcCall(&inp)
        guard kr == kIOReturnSuccess, out.result == 0 else { return nil }
        let count = min(Int(meta.dataSize), 32)
        return withUnsafeBytes(of: out.bytes) { Array($0.prefix(count)) }
    }

    func writeKey(_ key: String, bytes: [UInt8]) -> Result<Void, NSError> {
        guard let meta = keyInfo(key) else {
            return .failure(NSError(domain: "SMC", code: -1, userInfo: [NSLocalizedDescriptionKey: "SMC key \(key) not found"]))
        }
        guard meta.isWritable else {
            return .failure(NSError(domain: "SMC", code: -2, userInfo: [NSLocalizedDescriptionKey: "SMC key \(key) is read-only"]))
        }
        let expected = Int(meta.dataSize)
        var padded = Array(bytes.prefix(expected))
        while padded.count < expected {
            padded.append(0)
        }

        var inp = SMCKeyData()
        inp.key = fourCC(key)
        inp.ki_dataSize = meta.dataSize
        inp.ki_dataType = meta.dataType
        inp.data8 = kSMCWriteKey
        withUnsafeMutableBytes(of: &inp.bytes) { buf in
            for i in 0..<min(padded.count, 32) {
                buf[i] = padded[i]
            }
        }
        let (kr, out) = smcCall(&inp)
        if kr == kIOReturnSuccess && out.result == 0 {
            return .success(())
        }
        return .failure(NSError(
            domain: "SMC",
            code: Int(kr != kIOReturnSuccess ? kr : Int32(out.result)),
            userInfo: [NSLocalizedDescriptionKey: String(format: "SMC write %@ failed (kr=0x%x, res=%u)", key, kr, out.result)]
        ))
    }

    func readNumeric(_ key: String) -> Double? {
        guard let meta = keyInfo(key), let bytes = readKey(key) else { return nil }
        let type = fromFourCC(meta.dataType)
        switch type {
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

    func writeRPM(_ key: String, rpm: Double) -> Result<Void, NSError> {
        guard let meta = keyInfo(key) else {
            return .failure(NSError(domain: "SMC", code: -1, userInfo: [NSLocalizedDescriptionKey: "SMC key \(key) not found"]))
        }
        let type = fromFourCC(meta.dataType)
        switch type {
        case "flt ":
            let bits = Float(rpm).bitPattern
            let bytes: [UInt8] = [
                UInt8(bits & 0xFF),
                UInt8((bits >> 8) & 0xFF),
                UInt8((bits >> 16) & 0xFF),
                UInt8((bits >> 24) & 0xFF),
            ]
            return writeKey(key, bytes: bytes)
        case "fpe2":
            let clamped = max(0.0, min(rpm, 16383.75))
            let raw = UInt16((clamped * 4.0).rounded())
            let bytes: [UInt8] = [
                UInt8((raw >> 8) & 0xFF),
                UInt8(raw & 0xFF),
            ]
            return writeKey(key, bytes: bytes)
        default:
            return .failure(NSError(domain: "SMC", code: -3, userInfo: [NSLocalizedDescriptionKey: "Unsupported fan RPM type '\(type)' for \(key)"]))
        }
    }

    func readMaxCriticalTempCelsius() -> Double? {
        // Fast check across common Apple Silicon & Intel peak CPU/SoC keys
        let probeKeys = [
            "TCMz", "TCMb",
            "Tp0Z", "Tp02", "Tp06", "Tp0W", "Tp01", "Tp05", "Tp09", "Tp0D",
            "Te06", "Te0A", "Te0V",
            "TC0D", "TC0P", "TC0E", "TC0F", "TC1C", "TC2C",
        ]
        var peak: Double?
        for k in probeKeys {
            if let v = readNumeric(k), v > 15.0 && v < 125.0 {
                peak = max(peak ?? v, v)
            }
        }
        return peak
    }

    func refreshCapabilities() {
        keyInfoCache.removeAll()
        var cap = SMCCapabilities()
        cap.hasCHTE = keyInfo("CHTE")?.isWritable ?? false
        cap.hasCH0B = keyInfo("CH0B")?.isWritable ?? false
        cap.hasCH0C = keyInfo("CH0C")?.isWritable ?? false
        cap.hasBCLM = keyInfo("BCLM")?.isWritable ?? false
        cap.hasCHIE = keyInfo("CHIE")?.isWritable ?? false
        cap.hasCH0I = keyInfo("CH0I")?.isWritable ?? false
        cap.hasCH0J = keyInfo("CH0J")?.isWritable ?? false
        cap.hasACLC = keyInfo("ACLC")?.isWritable ?? false
        capabilities = cap

        var fcap = FanCapabilities()
        let rawCount = Int((readNumeric("FNum") ?? 0).rounded())
        fcap.fanCount = min(max(rawCount, 0), 8)
        fcap.hasFSForce = keyInfo("FS! ")?.isWritable ?? false
        fcap.hasFtst = keyInfo("Ftst")?.isWritable ?? false
        if fcap.fanCount > 0 {
            fcap.hasFanModeKey = keyInfo("F0Md")?.isWritable ?? false
            fcap.hasTargetRPMKey = keyInfo("F0Tg")?.isWritable ?? false
            for idx in 0..<fcap.fanCount {
                let mn = readNumeric("F\(idx)Mn") ?? 1000.0
                let mx = readNumeric("F\(idx)Mx") ?? 5000.0
                fcap.minRPMs.append(max(200.0, mn))
                fcap.maxRPMs.append(max(mn + 500.0, mx))
            }
        }
        fanCapabilities = fcap
    }

    func snapshotValues() -> [String: String] {
        var result: [String: String] = [:]
        for k in ["CHTE", "CH0B", "CH0C", "BCLM", "CHIE", "CH0I", "CH0J", "ACLC", "CHLT"] {
            if let data = readKey(k) {
                result[k] = data.map { String(format: "%02x", $0) }.joined(separator: " ")
            }
        }
        return result
    }
}

// MARK: - Live Battery Level Reader (for Safety Watchdog)

private func readBatterySafetyInfo() -> (percentage: Int, externalConnected: Bool)? {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
    guard service != 0 else { return nil }
    defer { IOObjectRelease(service) }
    var propsRef: Unmanaged<CFMutableDictionary>?
    guard IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == kIOReturnSuccess,
          let props = propsRef?.takeRetainedValue() as? [String: Any]
    else { return nil }

    let current = (props["CurrentCapacity"] as? Int) ?? 0
    let maxCap = max((props["MaxCapacity"] as? Int) ?? 100, 1)
    let pct = maxCap == 100 ? current : Int((Double(current) / Double(maxCap) * 100.0).rounded())
    let external = (props["ExternalConnected"] as? Bool) ?? false
    return (min(max(pct, 0), 100), external)
}

// MARK: - RPC Protocol

private struct HelperRequest: Codable {
    var cmd: String
    var inhibitCharging: Bool?
    var inhibitAdapter: Bool?
    var bclmLimit: Int?
    var magSafeLED: Int?
    var sleepBehavior: String?
    var dischargeFloor: Int?
    var clientPID: Int32?
    var fanTargets: [FanTargetSpec]?
    var overheatFailsafeCelsius: Int?
}

private struct HelperResponse: Codable {
    var ok: Bool
    var version: String
    var pid: Int32
    var error: String?
    var capabilities: SMCCapabilities?
    var writtenKeys: [String]?
    var smcValues: [String: String]?
    var activeInhibitCharging: Bool?
    var activeInhibitAdapter: Bool?
    var fanCapabilities: FanCapabilities?
    var activeFanManualIndices: [Int]?
    var fanOverheatTriggered: Bool?
}

// MARK: - Daemon State Manager

private final class BatteryHelperDaemon {
    static let shared = BatteryHelperDaemon()

    private let lock = NSLock()
    private let smc = SMCController()

    private var desiredInhibitCharging = false
    private var desiredInhibitAdapter = false
    private var desiredBCLMLimit: Int? = nil
    private var desiredMagSafeLED: Int? = nil
    private var sleepBehavior: String = "keepCurrent"
    private var dischargeFloor: Int = 20
    private var didTouchMagSafeLED = false
    private var lastClientPID: Int32 = 0

    // Fan control state (isolated from battery charge limiting)
    private var desiredFanTargets: [Int: FanTargetSpec] = [:]
    private var lastFanClientPID: Int32 = 0
    private var didEnableFtst = false
    private var fanOverheatFailsafeCelsius: Int = 95
    private var fanOverheatTriggered = false

    private let kHardBatteryFloor = 15

    private var rootPowerPort: io_connect_t = 0
    private var notifyPortRef: IONotificationPortRef?
    private var powerNotifier: io_object_t = 0
    private var listenFD: Int32 = -1

    func currentCapabilities() -> SMCCapabilities {
        lock.lock()
        defer { lock.unlock() }
        return smc.capabilities
    }

    func handleRequest(_ req: HelperRequest) -> HelperResponse {
        lock.lock()
        defer { lock.unlock() }

        switch req.cmd {
        case "ping":
            return HelperResponse(
                ok: true,
                version: kHelperVersion,
                pid: getpid(),
                capabilities: smc.capabilities,
                activeInhibitCharging: desiredInhibitCharging,
                activeInhibitAdapter: desiredInhibitAdapter,
                fanCapabilities: smc.fanCapabilities,
                activeFanManualIndices: activeFanManualIndicesLocked(),
                fanOverheatTriggered: fanOverheatTriggered
            )

        case "capabilities":
            smc.refreshCapabilities()
            return HelperResponse(
                ok: true,
                version: kHelperVersion,
                pid: getpid(),
                capabilities: smc.capabilities,
                smcValues: smc.snapshotValues(),
                activeInhibitCharging: desiredInhibitCharging,
                activeInhibitAdapter: desiredInhibitAdapter,
                fanCapabilities: smc.fanCapabilities,
                activeFanManualIndices: activeFanManualIndicesLocked(),
                fanOverheatTriggered: fanOverheatTriggered
            )

        case "status":
            return HelperResponse(
                ok: true,
                version: kHelperVersion,
                pid: getpid(),
                capabilities: smc.capabilities,
                smcValues: smc.snapshotValues(),
                activeInhibitCharging: desiredInhibitCharging,
                activeInhibitAdapter: desiredInhibitAdapter,
                fanCapabilities: smc.fanCapabilities,
                activeFanManualIndices: activeFanManualIndicesLocked(),
                fanOverheatTriggered: fanOverheatTriggered
            )

        case "fan_capabilities":
            smc.refreshCapabilities()
            return HelperResponse(
                ok: true,
                version: kHelperVersion,
                pid: getpid(),
                capabilities: smc.capabilities,
                fanCapabilities: smc.fanCapabilities,
                activeFanManualIndices: activeFanManualIndicesLocked(),
                fanOverheatTriggered: fanOverheatTriggered
            )

        case "fan_apply":
            if let pid = req.clientPID, pid > 0 {
                lastFanClientPID = pid
            }
            if let failsafe = req.overheatFailsafeCelsius {
                fanOverheatFailsafeCelsius = min(max(failsafe, 80), 105)
            }
            let targets = req.fanTargets ?? []
            fanOverheatTriggered = false

            // Overheat failsafe check before applying manual RPM targets
            let anyManual = targets.contains { $0.manual }
            if anyManual, let peak = smc.readMaxCriticalTempCelsius(), peak >= Double(fanOverheatFailsafeCelsius) {
                fanOverheatTriggered = true
                let resetErrs = resetFansLocked()
                return HelperResponse(
                    ok: resetErrs.isEmpty,
                    version: kHelperVersion,
                    pid: getpid(),
                    error: "检测到芯片温度达到 \(Int(peak.rounded()))°C，已触发过热保护并恢复系统自动散热",
                    fanCapabilities: smc.fanCapabilities,
                    activeFanManualIndices: activeFanManualIndicesLocked(),
                    fanOverheatTriggered: true
                )
            }

            let (written, errors) = applyFansLocked(targets: targets)
            return HelperResponse(
                ok: errors.isEmpty,
                version: kHelperVersion,
                pid: getpid(),
                error: errors.isEmpty ? nil : errors.joined(separator: "; "),
                writtenKeys: written,
                fanCapabilities: smc.fanCapabilities,
                activeFanManualIndices: activeFanManualIndicesLocked(),
                fanOverheatTriggered: fanOverheatTriggered
            )

        case "fan_reset":
            fanOverheatTriggered = false
            let errors = resetFansLocked()
            return HelperResponse(
                ok: errors.isEmpty,
                version: kHelperVersion,
                pid: getpid(),
                error: errors.isEmpty ? nil : errors.joined(separator: "; "),
                fanCapabilities: smc.fanCapabilities,
                activeFanManualIndices: activeFanManualIndicesLocked(),
                fanOverheatTriggered: false
            )

        case "reset":
            let errors = resetLocked()
            return HelperResponse(
                ok: errors.isEmpty,
                version: kHelperVersion,
                pid: getpid(),
                error: errors.isEmpty ? nil : errors.joined(separator: "; "),
                capabilities: smc.capabilities,
                smcValues: smc.snapshotValues(),
                activeInhibitCharging: desiredInhibitCharging,
                activeInhibitAdapter: desiredInhibitAdapter
            )

        case "apply":
            if let pid = req.clientPID, pid > 0 {
                lastClientPID = pid
            }
            if let sb = req.sleepBehavior {
                sleepBehavior = sb
            }
            if let floor = req.dischargeFloor {
                dischargeFloor = max(floor, kHardBatteryFloor)
            }
            var wantInhibitCharging = req.inhibitCharging ?? false
            var wantInhibitAdapter = req.inhibitAdapter ?? false

            // Hard safety fail-safe: require a valid battery telemetry reading before cutting adapter or inhibiting charging.
            if wantInhibitAdapter || wantInhibitCharging {
                if let info = readBatterySafetyInfo() {
                    if wantInhibitAdapter && info.percentage <= max(kHardBatteryFloor, dischargeFloor) {
                        wantInhibitAdapter = false
                    }
                    if wantInhibitCharging && info.percentage <= kHardBatteryFloor {
                        wantInhibitCharging = false
                    }
                } else {
                    // Fail-safe: unreadable battery telemetry must NEVER allow adapter cutoff or charging lock.
                    wantInhibitAdapter = false
                    wantInhibitCharging = false
                }
            }

            desiredInhibitCharging = wantInhibitCharging
            desiredInhibitAdapter = wantInhibitAdapter
            desiredBCLMLimit = wantInhibitCharging ? req.bclmLimit : (req.bclmLimit.map { max($0, 100) } ?? req.bclmLimit)
            desiredMagSafeLED = req.magSafeLED

            let (written, errors) = applyLocked(
                inhibitCharging: wantInhibitCharging,
                inhibitAdapter: wantInhibitAdapter,
                bclmLimit: desiredBCLMLimit,
                magSafeLED: req.magSafeLED
            )
            return HelperResponse(
                ok: errors.isEmpty,
                version: kHelperVersion,
                pid: getpid(),
                error: errors.isEmpty ? nil : errors.joined(separator: "; "),
                capabilities: smc.capabilities,
                writtenKeys: written,
                smcValues: smc.snapshotValues(),
                activeInhibitCharging: desiredInhibitCharging,
                activeInhibitAdapter: desiredInhibitAdapter
            )

        default:
            return HelperResponse(
                ok: false,
                version: kHelperVersion,
                pid: getpid(),
                error: "Unknown command: \(req.cmd)"
            )
        }
    }

    private func applyLocked(
        inhibitCharging: Bool,
        inhibitAdapter: Bool,
        bclmLimit: Int?,
        magSafeLED: Int?
    ) -> ([String], [String]) {
        var written: [String] = []
        var errors: [String] = []
        let cap = smc.capabilities

        // 1. Adapter inhibit (force discharge / AC cutoff)
        // Always clear adapter inhibit before or alongside charging control changes if false
        if cap.hasCHIE {
            let val: [UInt8] = inhibitAdapter ? [0x08] : [0x00]
            switch smc.writeKey("CHIE", bytes: val) {
            case .success: written.append("CHIE=\(inhibitAdapter ? "08" : "00")")
            case .failure(let err): errors.append(err.localizedDescription)
            }
        } else if cap.hasCH0I {
            let val: [UInt8] = inhibitAdapter ? [0x01] : [0x00]
            switch smc.writeKey("CH0I", bytes: val) {
            case .success: written.append("CH0I=\(inhibitAdapter ? "01" : "00")")
            case .failure(let err): errors.append(err.localizedDescription)
            }
        } else if cap.hasCH0J {
            let val: [UInt8] = inhibitAdapter ? [0x01] : [0x00]
            switch smc.writeKey("CH0J", bytes: val) {
            case .success: written.append("CH0J=\(inhibitAdapter ? "01" : "00")")
            case .failure(let err): errors.append(err.localizedDescription)
            }
        }

        // 2. Direct charging inhibit (pause charging while staying on AC)
        if cap.hasCHTE {
            let val: [UInt8] = inhibitCharging ? [0x01, 0x00, 0x00, 0x00] : [0x00, 0x00, 0x00, 0x00]
            switch smc.writeKey("CHTE", bytes: val) {
            case .success: written.append("CHTE=\(inhibitCharging ? "01000000" : "00000000")")
            case .failure(let err): errors.append(err.localizedDescription)
            }
        } else if cap.hasCH0B || cap.hasCH0C {
            let byte: UInt8 = inhibitCharging ? 0x02 : 0x00
            if cap.hasCH0B {
                switch smc.writeKey("CH0B", bytes: [byte]) {
                case .success: written.append("CH0B=\(String(format: "%02x", byte))")
                case .failure(let err): errors.append(err.localizedDescription)
                }
            }
            if cap.hasCH0C {
                switch smc.writeKey("CH0C", bytes: [byte]) {
                case .success: written.append("CH0C=\(String(format: "%02x", byte))")
                case .failure(let err): errors.append(err.localizedDescription)
                }
            }
        } else if cap.hasBCLM {
            let target = UInt8(min(max(bclmLimit ?? (inhibitCharging ? 80 : 100), 10), 100))
            switch smc.writeKey("BCLM", bytes: [target]) {
            case .success: written.append("BCLM=\(target)")
            case .failure(let err): errors.append(err.localizedDescription)
            }
        }

        // 3. Optional MagSafe LED sync
        if cap.hasACLC, let led = magSafeLED {
            let clamped = UInt8(min(max(led, 0), 4))
            switch smc.writeKey("ACLC", bytes: [clamped]) {
            case .success:
                written.append("ACLC=\(String(format: "%02x", clamped))")
                didTouchMagSafeLED = (clamped != 0)
            case .failure(let err):
                errors.append(err.localizedDescription)
            }
        }

        return (written, errors)
    }

    private func resetLocked() -> [String] {
        var errors: [String] = []
        let cap = smc.capabilities

        // Restore adapter first
        if cap.hasCHIE {
            if case .failure(let e) = smc.writeKey("CHIE", bytes: [0x00]) { errors.append(e.localizedDescription) }
        }
        if cap.hasCH0I {
            if case .failure(let e) = smc.writeKey("CH0I", bytes: [0x00]) { errors.append(e.localizedDescription) }
        }
        if cap.hasCH0J {
            if case .failure(let e) = smc.writeKey("CH0J", bytes: [0x00]) { errors.append(e.localizedDescription) }
        }
        if cap.hasCHTE {
            if case .failure(let e) = smc.writeKey("CHTE", bytes: [0x00, 0x00, 0x00, 0x00]) { errors.append(e.localizedDescription) }
        }
        if cap.hasCH0B {
            if case .failure(let e) = smc.writeKey("CH0B", bytes: [0x00]) { errors.append(e.localizedDescription) }
        }
        if cap.hasCH0C {
            if case .failure(let e) = smc.writeKey("CH0C", bytes: [0x00]) { errors.append(e.localizedDescription) }
        }
        if cap.hasBCLM {
            if case .failure(let e) = smc.writeKey("BCLM", bytes: [100]) { errors.append(e.localizedDescription) }
        }
        if cap.hasACLC && didTouchMagSafeLED {
            if case .failure(let e) = smc.writeKey("ACLC", bytes: [0x00]) { errors.append(e.localizedDescription) }
            didTouchMagSafeLED = false
        }

        desiredInhibitCharging = false
        desiredInhibitAdapter = false
        desiredBCLMLimit = nil
        desiredMagSafeLED = nil
        lastClientPID = 0
        return errors
    }

    private func clearAdapterInhibitLocked() {
        let cap = smc.capabilities
        if cap.hasCHIE { _ = smc.writeKey("CHIE", bytes: [0x00]) }
        if cap.hasCH0I { _ = smc.writeKey("CH0I", bytes: [0x00]) }
        if cap.hasCH0J { _ = smc.writeKey("CH0J", bytes: [0x00]) }
        desiredInhibitAdapter = false
    }

    private func clearChargingInhibitLocked() {
        let cap = smc.capabilities
        if cap.hasCHTE { _ = smc.writeKey("CHTE", bytes: [0x00, 0x00, 0x00, 0x00]) }
        if cap.hasCH0B { _ = smc.writeKey("CH0B", bytes: [0x00]) }
        if cap.hasCH0C { _ = smc.writeKey("CH0C", bytes: [0x00]) }
        if cap.hasBCLM { _ = smc.writeKey("BCLM", bytes: [100]) }
        desiredInhibitCharging = false
        desiredBCLMLimit = nil
    }

    private func isRegisteredClientDeadLocked() -> Bool {
        guard lastClientPID > 0 else { return false }
        if kill(lastClientPID, 0) != 0 && errno == ESRCH {
            return true
        }
        return false
    }

    private func isRegisteredFanClientDeadLocked() -> Bool {
        guard lastFanClientPID > 0 else { return false }
        if kill(lastFanClientPID, 0) != 0 && errno == ESRCH {
            return true
        }
        return false
    }

    private func activeFanManualIndicesLocked() -> [Int] {
        desiredFanTargets.values
            .filter(\.manual)
            .map(\.fanIndex)
            .sorted()
    }

    private func applyFansLocked(targets: [FanTargetSpec]) -> ([String], [String]) {
        var written: [String] = []
        var errors: [String] = []
        let fcap = smc.fanCapabilities

        guard fcap.fanCount > 0 else {
            return ([], ["未检测到硬件风扇"])
        }
        guard fcap.canControlFans else {
            return ([], ["当前硬件 SMC 不支持风扇控制写入"])
        }

        // Update desired map for valid fan indices
        for spec in targets where spec.fanIndex >= 0 && spec.fanIndex < fcap.fanCount {
            desiredFanTargets[spec.fanIndex] = spec
        }

        let anyManual = desiredFanTargets.values.contains { $0.manual }

        if fcap.hasFanModeKey {
            // Apple Silicon per-fan F{i}Md + F{i}Tg control
            for idx in 0..<fcap.fanCount {
                guard let spec = desiredFanTargets[idx] else { continue }
                let modeKey = "F\(idx)Md"
                let targetKey = "F\(idx)Tg"

                if !spec.manual {
                    switch smc.writeKey(modeKey, bytes: [0x00]) {
                    case .success: written.append("\(modeKey)=0")
                    case .failure(let err): errors.append(err.localizedDescription)
                    }
                    continue
                }

                // Clamp strictly within live hardware [minRPM, maxRPM]
                let minRPM = smc.readNumeric("F\(idx)Mn") ?? (idx < fcap.minRPMs.count ? fcap.minRPMs[idx] : 1000.0)
                let maxRPM = smc.readNumeric("F\(idx)Mx") ?? (idx < fcap.maxRPMs.count ? fcap.maxRPMs[idx] : 5000.0)
                let clampedRPM = min(max(spec.targetRPM ?? minRPM, minRPM), maxRPM)

                var modeWriteRes = smc.writeKey(modeKey, bytes: [0x01])
                if case .failure = modeWriteRes, fcap.hasFtst, !didEnableFtst {
                    if case .success = smc.writeKey("Ftst", bytes: [0x01]) {
                        didEnableFtst = true
                        written.append("Ftst=1")
                        modeWriteRes = smc.writeKey(modeKey, bytes: [0x01])
                    }
                }
                switch modeWriteRes {
                case .success:
                    written.append("\(modeKey)=1")
                case .failure(let err):
                    errors.append(err.localizedDescription)
                    continue
                }

                switch smc.writeRPM(targetKey, rpm: clampedRPM) {
                case .success:
                    written.append("\(targetKey)=\(Int(clampedRPM.rounded()))")
                case .failure(let err):
                    errors.append(err.localizedDescription)
                }
            }

            if !anyManual && didEnableFtst {
                _ = smc.writeKey("Ftst", bytes: [0x00])
                didEnableFtst = false
                written.append("Ftst=0")
            }
        } else if fcap.hasFSForce {
            // Intel FS! bitmask + F{i}Tg control
            var mask: UInt16 = 0
            for idx in 0..<fcap.fanCount {
                if desiredFanTargets[idx]?.manual == true {
                    mask |= (1 << idx)
                }
            }
            let forceBytes: [UInt8]
            if let meta = smc.keyInfo("FS! "), meta.dataSize == 1 {
                forceBytes = [UInt8(mask & 0xFF)]
            } else {
                forceBytes = [UInt8((mask >> 8) & 0xFF), UInt8(mask & 0xFF)]
            }
            switch smc.writeKey("FS! ", bytes: forceBytes) {
            case .success:
                written.append(String(format: "FS!=0x%04x", mask))
            case .failure(let err):
                errors.append(err.localizedDescription)
            }

            for idx in 0..<fcap.fanCount {
                guard let spec = desiredFanTargets[idx], spec.manual else { continue }
                let minRPM = smc.readNumeric("F\(idx)Mn") ?? (idx < fcap.minRPMs.count ? fcap.minRPMs[idx] : 1000.0)
                let maxRPM = smc.readNumeric("F\(idx)Mx") ?? (idx < fcap.maxRPMs.count ? fcap.maxRPMs[idx] : 5000.0)
                let clampedRPM = min(max(spec.targetRPM ?? minRPM, minRPM), maxRPM)
                let targetKey = "F\(idx)Tg"
                switch smc.writeRPM(targetKey, rpm: clampedRPM) {
                case .success:
                    written.append("\(targetKey)=\(Int(clampedRPM.rounded()))")
                case .failure(let err):
                    errors.append(err.localizedDescription)
                }
            }
        }

        return (written, errors)
    }

    private func restoreFansToAutoHardwareOnlyLocked() -> [String] {
        var errors: [String] = []
        let fcap = smc.fanCapabilities
        guard fcap.fanCount > 0 else { return errors }

        if fcap.hasFanModeKey {
            for idx in 0..<fcap.fanCount {
                let modeKey = "F\(idx)Md"
                if case .failure(let e) = smc.writeKey(modeKey, bytes: [0x00]) {
                    errors.append(e.localizedDescription)
                }
            }
            if didEnableFtst {
                _ = smc.writeKey("Ftst", bytes: [0x00])
                didEnableFtst = false
            }
        } else if fcap.hasFSForce {
            let zeroBytes: [UInt8] = (smc.keyInfo("FS! ")?.dataSize == 1) ? [0x00] : [0x00, 0x00]
            if case .failure(let e) = smc.writeKey("FS! ", bytes: zeroBytes) {
                errors.append(e.localizedDescription)
            }
        }
        return errors
    }

    private func resetFansLocked() -> [String] {
        let errors = restoreFansToAutoHardwareOnlyLocked()
        desiredFanTargets.removeAll()
        lastFanClientPID = 0
        return errors
    }

    func handleWillSleep() {
        lock.lock()
        defer { lock.unlock() }

        // Safety: always return fans to macOS automatic control during sleep
        if isRegisteredFanClientDeadLocked() {
            _ = resetFansLocked()
        } else if !activeFanManualIndicesLocked().isEmpty {
            _ = restoreFansToAutoHardwareOnlyLocked()
        }

        // If the desktop app crashed / vanished, release all battery SMC locks before sleeping.
        if isRegisteredClientDeadLocked() {
            _ = resetLocked()
            return
        }

        // Safety: NEVER leave adapter cut off during sleep
        let cap = smc.capabilities
        if cap.hasCHIE { _ = smc.writeKey("CHIE", bytes: [0x00]) }
        if cap.hasCH0I { _ = smc.writeKey("CH0I", bytes: [0x00]) }
        if cap.hasCH0J { _ = smc.writeKey("CH0J", bytes: [0x00]) }

        let safetyInfo = readBatterySafetyInfo()

        switch sleepBehavior {
        case "allowCharging":
            _ = applyLocked(inhibitCharging: false, inhibitAdapter: false, bclmLimit: 100, magSafeLED: nil)
        case "disableCharging":
            // Only inhibit charging during sleep if telemetry is readable and strictly above critical floor
            if let info = safetyInfo, info.percentage > kHardBatteryFloor {
                _ = applyLocked(inhibitCharging: true, inhibitAdapter: false, bclmLimit: info.percentage, magSafeLED: nil)
            } else {
                _ = applyLocked(inhibitCharging: false, inhibitAdapter: false, bclmLimit: 100, magSafeLED: nil)
            }
        default:
            // keepCurrent: clear charging inhibit if battery is critically low or unreadable
            if desiredInhibitCharging {
                if let info = safetyInfo, info.percentage > kHardBatteryFloor {
                    break
                } else {
                    clearChargingInhibitLocked()
                }
            }
        }
    }

    func handleDidWake() {
        lock.lock()
        defer { lock.unlock() }

        // Restore desired fan targets after wake if client app is still alive
        if isRegisteredFanClientDeadLocked() {
            _ = resetFansLocked()
        } else if !activeFanManualIndicesLocked().isEmpty {
            let targets = Array(desiredFanTargets.values)
            _ = applyFansLocked(targets: targets)
        }

        if isRegisteredClientDeadLocked() {
            _ = resetLocked()
            return
        }

        var inhibitAdapter = desiredInhibitAdapter
        var inhibitCharging = desiredInhibitCharging
        if inhibitAdapter || inhibitCharging {
            if let info = readBatterySafetyInfo() {
                if inhibitAdapter && info.percentage <= max(kHardBatteryFloor, dischargeFloor) {
                    inhibitAdapter = false
                    desiredInhibitAdapter = false
                }
                if inhibitCharging && info.percentage <= kHardBatteryFloor {
                    inhibitCharging = false
                    desiredInhibitCharging = false
                    desiredBCLMLimit = nil
                }
            } else {
                // Fail-safe on unreadable telemetry after wake
                inhibitAdapter = false
                desiredInhibitAdapter = false
                inhibitCharging = false
                desiredInhibitCharging = false
                desiredBCLMLimit = nil
            }
        }
        _ = applyLocked(
            inhibitCharging: inhibitCharging,
            inhibitAdapter: inhibitAdapter,
            bclmLimit: inhibitCharging ? desiredBCLMLimit : 100,
            magSafeLED: desiredMagSafeLED
        )
    }

    func runSafetyWatchdogTick() {
        lock.lock()
        defer { lock.unlock() }

        // Fan safety watchdog (independent from battery control)
        if !activeFanManualIndicesLocked().isEmpty {
            if isRegisteredFanClientDeadLocked() {
                _ = resetFansLocked()
            } else if let peak = smc.readMaxCriticalTempCelsius(), peak >= Double(fanOverheatFailsafeCelsius) {
                fanOverheatTriggered = true
                _ = resetFansLocked()
            }
        }

        guard desiredInhibitAdapter || desiredInhibitCharging else { return }

        // 1. Dead-client recovery: if Sabeeer.app crashed while SMC restrictions were active, restore everything.
        if isRegisteredClientDeadLocked() {
            _ = resetLocked()
            return
        }

        // 2. Sensor fail-safe: if battery telemetry cannot be read, release both adapter & charging locks.
        guard let info = readBatterySafetyInfo() else {
            if desiredInhibitAdapter { clearAdapterInhibitLocked() }
            if desiredInhibitCharging { clearChargingInhibitLocked() }
            return
        }

        // 3. Discharge floor watchdog for adapter cutoff
        if desiredInhibitAdapter && info.percentage <= max(kHardBatteryFloor, dischargeFloor) {
            clearAdapterInhibitLocked()
        }

        // 4. Critical low-battery watchdog for charging inhibit (CHTE/CH0B/CH0C/BCLM)
        if desiredInhibitCharging && info.percentage <= kHardBatteryFloor {
            clearChargingInhibitLocked()
        }
    }

    func shutdownSafely() {
        lock.lock()
        _ = resetLocked()
        _ = resetFansLocked()
        if listenFD >= 0 {
            close(listenFD)
            listenFD = -1
        }
        unlink(kSocketPath)
        lock.unlock()
    }

    // MARK: - System Sleep/Wake Registration

    func startSleepMonitoring() {
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        var notifyPort: IONotificationPortRef?
        var notifier: io_object_t = 0
        let rootPort = IORegisterForSystemPower(
            selfPtr,
            &notifyPort,
            { refcon, _, messageType, messageArgument in
                guard let refcon else { return }
                let daemon = Unmanaged<BatteryHelperDaemon>.fromOpaque(refcon).takeUnretainedValue()
                let kIOMsgCanSystemSleep: UInt32 = 0xe0000270
                let kIOMsgSystemWillSleep: UInt32 = 0xe0000280
                let kIOMsgSystemHasPoweredOn: UInt32 = 0xe0000300

                switch messageType {
                case kIOMsgCanSystemSleep:
                    IOAllowPowerChange(daemon.rootPowerPort, Int(bitPattern: messageArgument))
                case kIOMsgSystemWillSleep:
                    daemon.handleWillSleep()
                    IOAllowPowerChange(daemon.rootPowerPort, Int(bitPattern: messageArgument))
                case kIOMsgSystemHasPoweredOn:
                    daemon.handleDidWake()
                default:
                    break
                }
            },
            &notifier
        )
        if rootPort != 0, let port = notifyPort {
            rootPowerPort = rootPort
            notifyPortRef = port
            powerNotifier = notifier
            CFRunLoopAddSource(
                CFRunLoopGetMain(),
                IONotificationPortGetRunLoopSource(port).takeUnretainedValue(),
                .commonModes
            )
        }
    }

    // MARK: - Unix Domain Socket Server

    func startSocketServer() -> Bool {
        unlink(kSocketPath)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            fputs("SabeeerBatteryHelper: socket() failed: \(errno)\n", stderr)
            return false
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(kSocketPath.utf8)
        guard pathBytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            close(fd)
            return false
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuf in
            for i in 0..<pathBytes.count {
                rawBuf[i] = pathBytes[i]
            }
            rawBuf[pathBytes.count] = 0
        }

        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bindResult = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, addrLen)
            }
        }
        guard bindResult == 0 else {
            fputs("SabeeerBatteryHelper: bind() failed: \(errno)\n", stderr)
            close(fd)
            return false
        }

        // Allow desktop user Sabeeer.app to connect to our root LaunchDaemon socket
        chmod(kSocketPath, 0o666)

        guard listen(fd, 16) == 0 else {
            fputs("SabeeerBatteryHelper: listen() failed: \(errno)\n", stderr)
            close(fd)
            return false
        }

        listenFD = fd

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.acceptLoop(listenFD: fd)
        }
        return true
    }

    private func acceptLoop(listenFD: Int32) {
        while true {
            var clientAddr = sockaddr_un()
            var clientLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr -> Int32 in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    accept(listenFD, sockPtr, &clientLen)
                }
            }
            if clientFD < 0 {
                if errno == EINTR { continue }
                break
            }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.handleClient(fd: clientFD)
            }
        }
    }

    private func handleClient(fd: Int32) {
        defer { close(fd) }

        var tv = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while buffer.count < 65536 {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { break }
            buffer.append(contentsOf: chunk[0..<n])
            if buffer.contains(0x0A) { break }
        }

        let response: HelperResponse
        if let lineEnd = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer[..<lineEnd]
            if let req = try? JSONDecoder().decode(HelperRequest.self, from: lineData) {
                response = handleRequest(req)
            } else {
                response = HelperResponse(ok: false, version: kHelperVersion, pid: getpid(), error: "Invalid JSON request")
            }
        } else if !buffer.isEmpty, let req = try? JSONDecoder().decode(HelperRequest.self, from: buffer) {
            response = handleRequest(req)
        } else {
            response = HelperResponse(ok: false, version: kHelperVersion, pid: getpid(), error: "Empty request")
        }

        if var outData = try? JSONEncoder().encode(response) {
            outData.append(0x0A)
            outData.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var written = 0
                while written < outData.count {
                    let n = write(fd, base.advanced(by: written), outData.count - written)
                    if n <= 0 { break }
                    written += n
                }
            }
        }
    }
}

// MARK: - Entry Point

let args = CommandLine.arguments
if args.contains("--probe") {
    let smc = SMCController()
    let resp = HelperResponse(
        ok: true,
        version: kHelperVersion,
        pid: getpid(),
        capabilities: smc.capabilities,
        smcValues: smc.snapshotValues(),
        fanCapabilities: smc.fanCapabilities
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    if let data = try? encoder.encode(resp), let str = String(data: data, encoding: .utf8) {
        print(str)
    }
    exit(0)
}

private let daemon = BatteryHelperDaemon.shared

// Graceful shutdown signals (SIGTERM / SIGINT)
signal(SIGTERM, SIG_IGN)
signal(SIGINT, SIG_IGN)
signal(SIGPIPE, SIG_IGN)

let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
termSource.setEventHandler {
    daemon.shutdownSafely()
    exit(0)
}
termSource.resume()

let intSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
intSource.setEventHandler {
    daemon.shutdownSafely()
    exit(0)
}
intSource.resume()

// Safety watchdog timer every 10 seconds
let watchdogTimer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
watchdogTimer.schedule(deadline: .now() + 10, repeating: 10)
watchdogTimer.setEventHandler {
    daemon.runSafetyWatchdogTick()
}
watchdogTimer.resume()

guard daemon.startSocketServer() else {
    exit(1)
}
daemon.startSleepMonitoring()

CFRunLoopRun()
