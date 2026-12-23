import Darwin
import Foundation
import MacSaberShared

public struct BatteryHelperCapabilities: Codable, Equatable, Sendable {
    public var hasCHTE: Bool = false
    public var hasCH0B: Bool = false
    public var hasCH0C: Bool = false
    public var hasBCLM: Bool = false
    public var hasCHIE: Bool = false
    public var hasCH0I: Bool = false
    public var hasCH0J: Bool = false
    public var hasACLC: Bool = false

    public init() {}

    public var canInhibitChargingDirectly: Bool {
        hasCHTE || hasCH0B || hasCH0C || hasBCLM
    }

    public var canInhibitAdapter: Bool {
        hasCHIE || hasCH0I || hasCH0J
    }

    public var summaryKeys: [String] {
        var keys: [String] = []
        if hasCHTE { keys.append("CHTE") }
        if hasCH0B { keys.append("CH0B") }
        if hasCH0C { keys.append("CH0C") }
        if hasBCLM { keys.append("BCLM") }
        if hasCHIE { keys.append("CHIE") }
        if hasCH0I { keys.append("CH0I") }
        if hasCH0J { keys.append("CH0J") }
        if hasACLC { keys.append("ACLC") }
        return keys
    }
}

public struct BatteryHelperResponse: Codable, Sendable {
    public var ok: Bool
    public var version: String
    public var pid: Int32
    public var error: String?
    public var capabilities: BatteryHelperCapabilities?
    public var writtenKeys: [String]?
    public var smcValues: [String: String]?
    public var activeInhibitCharging: Bool?
    public var activeInhibitAdapter: Bool?
}

private struct BatteryHelperRequest: Codable {
    var cmd: String
    var inhibitCharging: Bool?
    var inhibitAdapter: Bool?
    var bclmLimit: Int?
    var magSafeLED: Int?
    var sleepBehavior: String?
    var dischargeFloor: Int?
    var clientPID: Int32?
}

private final class SocketCancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var activeFD: Int32 = -1

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    /// Registers an open socket FD; returns false if already cancelled before registration.
    func attach(fd: Int32) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if cancelled { return false }
        activeFD = fd
        return true
    }

    func detach(fd: Int32) {
        lock.lock()
        if activeFD == fd {
            activeFD = -1
        }
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let fd = activeFD
        lock.unlock()
        if fd >= 0 {
            _ = Darwin.shutdown(fd, SHUT_RDWR)
        }
    }
}

public final class BatteryHelperClient: @unchecked Sendable {
    public static let shared = BatteryHelperClient()

    /// Dedicated serial queue ensures helper RPCs arrive strictly in order without races.
    private let rpcQueue = DispatchQueue(label: "com.ming.sabeeer.battery.helper.rpc", qos: .userInitiated)

    private init() {}

    public var isInstalledOnDisk: Bool {
        FileManager.default.fileExists(atPath: MacSaberConstants.batteryHelperInstallPath)
            && FileManager.default.fileExists(atPath: MacSaberConstants.batteryHelperPlistPath)
    }

    public var isSocketPresent: Bool {
        FileManager.default.fileExists(atPath: MacSaberConstants.batteryHelperSocketPath)
    }

    /// Locates the bundled helper binary inside Sabeeer.app/Contents/Helpers or dev build directory.
    public func bundledHelperBinaryPath() -> String? {
        let bundleURL = Bundle.main.bundleURL
        let candidates = [
            bundleURL.appendingPathComponent("Contents/Helpers/SabeeerBatteryHelper").path,
            bundleURL.appendingPathComponent("Contents/MacOS/SabeeerBatteryHelper").path,
            URL(fileURLWithPath: CommandLine.arguments.first ?? "")
                .deletingLastPathComponent()
                .appendingPathComponent("SabeeerBatteryHelper").path,
        ]
        for path in candidates {
            if FileManager.default.isExecutableFile(atPath: path) {
                return path
            }
        }
        return nil
    }

    // MARK: - Socket RPC (Non-blocking async wrappers)

    public func ping() async -> BatteryHelperResponse? {
        await send(BatteryHelperRequest(cmd: "ping"))
    }

    public func fetchCapabilities() async -> BatteryHelperResponse? {
        await send(BatteryHelperRequest(cmd: "capabilities"))
    }

    public func applyState(
        inhibitCharging: Bool,
        inhibitAdapter: Bool,
        bclmLimit: Int?,
        magSafeLED: Int?,
        sleepBehavior: BatterySleepBehavior,
        dischargeFloor: Int
    ) async -> BatteryHelperResponse? {
        await send(BatteryHelperRequest(
            cmd: "apply",
            inhibitCharging: inhibitCharging,
            inhibitAdapter: inhibitAdapter,
            bclmLimit: bclmLimit,
            magSafeLED: magSafeLED,
            sleepBehavior: sleepBehavior.rawValue,
            dischargeFloor: dischargeFloor,
            clientPID: getpid()
        ))
    }

    public func reset() async -> BatteryHelperResponse? {
        await send(BatteryHelperRequest(cmd: "reset", clientPID: getpid()))
    }

    private func send(_ request: BatteryHelperRequest) async -> BatteryHelperResponse? {
        let token = SocketCancelToken()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                rpcQueue.async {
                    if token.isCancelled {
                        continuation.resume(returning: nil)
                        return
                    }
                    let response = Self.sendSync(request, cancelToken: token)
                    continuation.resume(returning: token.isCancelled ? nil : response)
                }
            }
        } onCancel: {
            token.cancel()
        }
    }

    private static func sendSync(_ request: BatteryHelperRequest, cancelToken: SocketCancelToken) -> BatteryHelperResponse? {
        guard !cancelToken.isCancelled else { return nil }
        let socketPath = MacSaberConstants.batteryHelperSocketPath
        guard FileManager.default.fileExists(atPath: socketPath) else {
            return nil
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer {
            cancelToken.detach(fd: fd)
            close(fd)
        }
        guard cancelToken.attach(fd: fd) else { return nil }

        var tv = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for i in 0..<bytes.count { buf[i] = bytes[i] }
            buf[bytes.count] = 0
        }

        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connRes = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(fd, sockPtr, addrLen)
            }
        }
        guard connRes == 0 else { return nil }

        guard var payload = try? JSONEncoder().encode(request) else { return nil }
        payload.append(0x0A)
        let writeOK = payload.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var offset = 0
            while offset < payload.count {
                let n = write(fd, base.advanced(by: offset), payload.count - offset)
                if n <= 0 { return false }
                offset += n
            }
            return true
        }
        guard writeOK else { return nil }

        var responseData = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while responseData.count < 65536 {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { break }
            responseData.append(contentsOf: chunk[0..<n])
            if responseData.contains(0x0A) { break }
        }

        if let nl = responseData.firstIndex(of: 0x0A) {
            return try? JSONDecoder().decode(BatteryHelperResponse.self, from: responseData[..<nl])
        }
        return try? JSONDecoder().decode(BatteryHelperResponse.self, from: responseData)
    }

    // MARK: - Admin-Authorized Install & Uninstall

    public func installHelper() async -> Result<Void, Error> {
        guard let sourceBinary = bundledHelperBinaryPath() else {
            return .failure(NSError(
                domain: "BatteryHelper",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "未找到内置的充电控制插件（SabeeerBatteryHelper），请重新编译打包 Sabeeer.app。"]
            ))
        }

        let label = MacSaberConstants.batteryHelperLabel
        let destBinary = MacSaberConstants.batteryHelperInstallPath
        let plistPath = MacSaberConstants.batteryHelperPlistPath
        let sockPath = MacSaberConstants.batteryHelperSocketPath

        let plistContent = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(label)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(destBinary)</string>
            </array>
            <key>RunAtLoad</key>
            <true/>
            <key>KeepAlive</key>
            <true/>
            <key>StandardErrorPath</key>
            <string>/var/log/sabeeer-battery-helper.log</string>
        </dict>
        </plist>
        """

        // Write temp plist into user's temp directory before elevating copy
        let tempPlist = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(label).plist")
        do {
            try plistContent.write(to: tempPlist, atomically: true, encoding: .utf8)
        } catch {
            return .failure(error)
        }

        let shellCmd = """
        (launchctl bootout system/\(label) 2>/dev/null || true); \
        sleep 0.3; \
        mkdir -p /Library/PrivilegedHelperTools /Library/LaunchDaemons && \
        cp -f \(shellQuote(sourceBinary)) \(shellQuote(destBinary)) && \
        (xattr -d com.apple.quarantine \(shellQuote(destBinary)) 2>/dev/null || true) && \
        chown root:wheel \(shellQuote(destBinary)) && \
        chmod 755 \(shellQuote(destBinary)) && \
        cp -f \(shellQuote(tempPlist.path)) \(shellQuote(plistPath)) && \
        chown root:wheel \(shellQuote(plistPath)) && \
        chmod 644 \(shellQuote(plistPath)) && \
        rm -f \(shellQuote(sockPath)) && \
        (launchctl enable system/\(label) 2>/dev/null || true) && \
        (launchctl bootstrap system \(shellQuote(plistPath)) || launchctl load -w \(shellQuote(plistPath))) && \
        (launchctl kickstart -k system/\(label) 2>/dev/null || true)
        """

        let result = await runWithAdminPrivileges(shellCommand: shellCmd)
        try? FileManager.default.removeItem(at: tempPlist)
        return result
    }

    public func uninstallHelper() async -> Result<Void, Error> {
        // Always restore safe hardware charging state before unloading
        _ = await reset()

        let label = MacSaberConstants.batteryHelperLabel
        let destBinary = MacSaberConstants.batteryHelperInstallPath
        let plistPath = MacSaberConstants.batteryHelperPlistPath
        let sockPath = MacSaberConstants.batteryHelperSocketPath

        let shellCmd = """
        launchctl bootout system/\(label) 2>/dev/null || launchctl unload -w \(shellQuote(plistPath)) 2>/dev/null || true; \
        rm -f \(shellQuote(plistPath)) \(shellQuote(destBinary)) \(shellQuote(sockPath))
        """
        return await runWithAdminPrivileges(shellCommand: shellCmd)
    }

    private func shellQuote(_ raw: String) -> String {
        "'" + raw.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func runWithAdminPrivileges(shellCommand: String) async -> Result<Void, Error> {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let escaped = shellCommand
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "\"", with: "\\\"")
                let appleScript = "do shell script \"\(escaped)\" with administrator privileges"

                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                proc.arguments = ["-e", appleScript]
                let errPipe = Pipe()
                proc.standardError = errPipe
                proc.standardOutput = FileHandle.nullDevice

                do {
                    try proc.run()
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    proc.waitUntilExit()
                    if proc.terminationStatus == 0 {
                        continuation.resume(returning: .success(()))
                    } else {
                        let msg = String(data: errData, encoding: .utf8)?
                            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "管理员授权取消或执行失败"
                        let friendly = msg.contains("-128") || msg.localizedCaseInsensitiveContains("cancel")
                            ? "已取消管理员授权"
                            : msg
                        continuation.resume(returning: .failure(NSError(
                            domain: "BatteryHelperAdmin",
                            code: Int(proc.terminationStatus),
                            userInfo: [NSLocalizedDescriptionKey: friendly]
                        )))
                    }
                } catch {
                    continuation.resume(returning: .failure(error))
                }
            }
        }
    }
}
