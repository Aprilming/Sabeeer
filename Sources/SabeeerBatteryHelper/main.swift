import Darwin
import Foundation
import IOKit
import IOKit.pwr_mgt
import IOKit.ps

// MARK: - Constants

private let kHelperVersion = "1.0.0"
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

// MARK: - Low-Level AppleSMC Controller

private final class SMCController {
    private var conn: io_connect_t = 0
    private var keyInfoCache: [String: SMCKeyMeta] = [:]
    private(set) var capabilities = SMCCapabilities()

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
                activeInhibitAdapter: desiredInhibitAdapter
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
                activeInhibitAdapter: desiredInhibitAdapter
            )

        case "status":
            return HelperResponse(
                ok: true,
                version: kHelperVersion,
                pid: getpid(),
                capabilities: smc.capabilities,
                smcValues: smc.snapshotValues(),
                activeInhibitCharging: desiredInhibitCharging,
                activeInhibitAdapter: desiredInhibitAdapter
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

    func handleWillSleep() {
        lock.lock()
        defer { lock.unlock() }

        // If the desktop app crashed / vanished, release all SMC locks before sleeping.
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
        smcValues: smc.snapshotValues()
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
