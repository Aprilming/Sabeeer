import Darwin
import Foundation
import JavaScriptCore

// MARK: - Safe Non-Deadlocking Subprocess Runner (Concurrent Pipe Draining + Timeout + Task Cancellation)

private final class LockedDataBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.lock()
        data.append(chunk)
        lock.unlock()
    }

    func snapshot() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}

final class ProcessHandleBox: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var isCancelled = false

    func attach(_ proc: Process) {
        lock.lock()
        process = proc
        let shouldCancel = isCancelled
        lock.unlock()
        if shouldCancel {
            terminate(proc)
        }
    }

    func cancel() {
        lock.lock()
        isCancelled = true
        let proc = process
        lock.unlock()
        if let proc {
            terminate(proc)
        }
    }

    private func terminate(_ proc: Process) {
        guard proc.isRunning else { return }
        proc.terminate()
        let pid = proc.processIdentifier
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.35) {
            if proc.isRunning && pid > 0 {
                kill(pid, SIGKILL)
            }
        }
    }
}

struct AIQuotaProcessResult: Sendable {
    let stdout: Data
    let stderr: Data
    let terminationStatus: Int32
    let timedOut: Bool
    let launchError: Error?
}

enum AIQuotaProcessRunner {
    static func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String]? = nil,
        timeout: TimeInterval
    ) async -> AIQuotaProcessResult {
        let box = ProcessHandleBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    let result = runSync(
                        executablePath: executablePath,
                        arguments: arguments,
                        environment: environment,
                        timeout: timeout,
                        box: box
                    )
                    continuation.resume(returning: result)
                }
            }
        } onCancel: {
            box.cancel()
        }
    }

    static func runSync(
        executablePath: String,
        arguments: [String],
        environment: [String: String]? = nil,
        timeout: TimeInterval,
        box: ProcessHandleBox? = nil
    ) -> AIQuotaProcessResult {
        let proc = Process()
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: executablePath)
        proc.arguments = arguments
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        if let environment {
            proc.environment = environment
        }

        let outBuf = LockedDataBuffer()
        let errBuf = LockedDataBuffer()
        let sem = DispatchSemaphore(value: 0)
        let drainGroup = DispatchGroup()
        let outClosedLock = NSLock()
        var outEOF = false
        var errEOF = false

        drainGroup.enter()
        drainGroup.enter()

        // Set handlers BEFORE proc.run() to avoid race conditions and 64KB pipe deadlocks
        outPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                outClosedLock.lock()
                let shouldLeave = !outEOF
                outEOF = true
                outClosedLock.unlock()
                if shouldLeave { drainGroup.leave() }
            } else {
                outBuf.append(chunk)
            }
        }
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                outClosedLock.lock()
                let shouldLeave = !errEOF
                errEOF = true
                outClosedLock.unlock()
                if shouldLeave { drainGroup.leave() }
            } else {
                errBuf.append(chunk)
            }
        }
        proc.terminationHandler = { _ in
            sem.signal()
        }

        do {
            try proc.run()
        } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            try? outPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForReading.close()
            return AIQuotaProcessResult(
                stdout: Data(),
                stderr: Data(),
                terminationStatus: -1,
                timedOut: false,
                launchError: error
            )
        }

        box?.attach(proc)

        let timedOut = (sem.wait(timeout: .now() + timeout) == .timedOut)
        if timedOut && proc.isRunning {
            let pid = proc.processIdentifier
            proc.terminate()
            if sem.wait(timeout: .now() + 0.4) == .timedOut && proc.isRunning && pid > 0 {
                kill(pid, SIGKILL)
                _ = sem.wait(timeout: .now() + 0.3)
            }
        }

        // Wait briefly for readabilityHandler to drain remaining pipe bytes up to EOF;
        // bounded wait guarantees a spawned grandchild holding stdout/stderr FDs can never deadlock us.
        if !timedOut {
            _ = drainGroup.wait(timeout: .now() + 0.25)
        }
        outPipe.fileHandleForReading.readabilityHandler = nil
        errPipe.fileHandleForReading.readabilityHandler = nil
        try? outPipe.fileHandleForReading.close()
        try? errPipe.fileHandleForReading.close()

        return AIQuotaProcessResult(
            stdout: outBuf.snapshot(),
            stderr: errBuf.snapshot(),
            terminationStatus: timedOut ? -1 : proc.terminationStatus,
            timedOut: timedOut,
            launchError: nil
        )
    }
}

// MARK: - Shared CLI Locator (Cached + Fast Path + Timeout-Protected Login Shell Fallback)

public enum AIQuotaCLILocator {
    private struct CacheEntry {
        let path: String?
        let resolvedViaShell: Bool
        let resolvedViaInteractiveShell: Bool
        let foundNonCLIBinary: Bool
        let timestamp: Date
    }

    private static let cacheLock = NSLock()
    private static let agyVerifyLock = NSLock()
    private static var pathCache: [String: CacheEntry] = [:]
    private static let positiveCacheTTL: TimeInterval = 1800 // 30 minutes for verified/found paths
    private static let negativeCacheTTL: TimeInterval = 300  // 5 minutes for negative results

    private static func isCacheFresh(_ entry: CacheEntry) -> Bool {
        let ttl = (entry.path != nil) ? positiveCacheTTL : negativeCacheTTL
        return Date().timeIntervalSince(entry.timestamp) < ttl
    }

    public static func invalidateCache(for command: String? = nil) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let command {
            pathCache.removeValue(forKey: command)
            pathCache.removeValue(forKey: "\(command):verified")
        } else {
            pathCache.removeAll()
        }
    }

    public static func quickCandidatePaths(for command: String) -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var paths = [
            "\(home)/.local/bin/\(command)",
            "\(home)/.gemini/bin/\(command)",
            "\(home)/.gemini/antigravity/bin/\(command)",
            "\(home)/.antigravity/bin/\(command)",
            "/opt/homebrew/bin/\(command)",
            "/usr/local/bin/\(command)",
            "/usr/bin/\(command)",
            "\(home)/bin/\(command)",
            "\(home)/.volta/bin/\(command)",
            "\(home)/.fnm/current/bin/\(command)",
            "\(home)/.asdf/shims/\(command)",
            "\(home)/.npm-global/bin/\(command)",
            "\(home)/Library/pnpm/\(command)",
            "\(home)/.pnpm/\(command)",
        ]

        if let envPath = ProcessInfo.processInfo.environment["PATH"], !envPath.isEmpty {
            for dir in envPath.split(separator: ":").map(String.init) where !dir.isEmpty {
                let candidate = dir.hasSuffix("/") ? "\(dir)\(command)" : "\(dir)/\(command)"
                if !paths.contains(candidate) {
                    paths.append(candidate)
                }
            }
        }

        let nvmVersionsDir = "\(home)/.nvm/versions/node"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvmVersionsDir) {
            for ver in versions.sorted(by: { $0.localizedStandardCompare($1) == .orderedDescending }) {
                paths.append("\(nvmVersionsDir)/\(ver)/bin/\(command)")
            }
        }

        // Desktop app bundled binaries
        if command == "codex" {
            paths.append("/Applications/Codex.app/Contents/Resources/codex")
            paths.append("\(home)/Applications/Codex.app/Contents/Resources/codex")
        } else if command == "claude" {
            let claudeCodeDir = "\(home)/Library/Application Support/Claude/claude-code"
            if let versions = try? FileManager.default.contentsOfDirectory(atPath: claudeCodeDir) {
                for ver in versions.sorted(by: { $0.localizedStandardCompare($1) == .orderedDescending }) {
                    paths.append("\(claudeCodeDir)/\(ver)/claude")
                }
            }
            paths.append("/Applications/Claude.app/Contents/Resources/claude")
            paths.append("\(home)/Applications/Claude.app/Contents/Resources/claude")
        }

        return paths
    }

    public static func hasCodexDesktopOrAuth() -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let paths = [
            "/Applications/Codex.app",
            "\(home)/Applications/Codex.app",
            "\(home)/.codex/auth.json",
        ]
        return paths.contains { FileManager.default.fileExists(atPath: $0) }
    }

    public static func hasClaudeDesktopOrAuth() -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let paths = [
            "/Applications/Claude.app",
            "\(home)/Applications/Claude.app",
            "\(home)/.claude/.credentials.json",
        ]
        return paths.contains { FileManager.default.fileExists(atPath: $0) }
    }

    public static func hasCachedLocalOrShellBinary(named command: String) -> Bool {
        cacheLock.lock()
        let cached = pathCache[command]
        cacheLock.unlock()
        if let cached, isCacheFresh(cached),
           let p = cached.path, FileManager.default.isExecutableFile(atPath: p) {
            return true
        }
        return hasQuickLocalBinary(named: command)
    }

    public static func hasQuickCodexAvailable() -> Bool {
        hasCachedLocalOrShellBinary(named: "codex") || hasCodexDesktopOrAuth()
    }

    public static func hasQuickClaudeAvailable() -> Bool {
        hasCachedLocalOrShellBinary(named: "claude") || hasClaudeDesktopOrAuth()
    }

    public static func isCodexAvailable(
        allowLoginShell: Bool = false,
        allowInteractiveShell: Bool = false,
        forceRefresh: Bool = false
    ) async -> Bool {
        if !forceRefresh && hasQuickCodexAvailable() { return true }
        if hasCodexDesktopOrAuth() { return true }
        return await isInstalled(
            named: "codex",
            allowLoginShell: allowLoginShell,
            allowInteractiveShell: allowInteractiveShell,
            forceRefresh: forceRefresh
        )
    }

    public static func isClaudeAvailable(
        allowLoginShell: Bool = false,
        allowInteractiveShell: Bool = false,
        forceRefresh: Bool = false
    ) async -> Bool {
        if !forceRefresh && hasQuickClaudeAvailable() { return true }
        if hasClaudeDesktopOrAuth() { return true }
        return await isInstalled(
            named: "claude",
            allowLoginShell: allowLoginShell,
            allowInteractiveShell: allowInteractiveShell,
            forceRefresh: forceRefresh
        )
    }

    public static func quickLocalBinaryPath(named command: String) -> String? {
        for path in quickCandidatePaths(for: command) where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    public static func hasQuickLocalBinary(named command: String) -> Bool {
        quickLocalBinaryPath(named: command) != nil
    }

    public static func resolveExecutablePath(
        named command: String,
        allowLoginShell: Bool = true,
        allowInteractiveShell: Bool = false,
        forceRefresh: Bool = false
    ) -> String? {
        if !forceRefresh {
            cacheLock.lock()
            let cached = pathCache[command]
            cacheLock.unlock()
            if let cached, isCacheFresh(cached) {
                if let p = cached.path, FileManager.default.isExecutableFile(atPath: p) {
                    return p
                }
                let coversLogin = cached.resolvedViaShell || !allowLoginShell
                let coversInteractive = cached.resolvedViaInteractiveShell || !allowInteractiveShell
                if cached.path == nil && coversLogin && coversInteractive {
                    return nil
                }
            }
        }

        if let quick = quickLocalBinaryPath(named: command) {
            storeCache(command: command, path: quick, viaShell: false, viaInteractiveShell: false)
            return quick
        }

        guard allowLoginShell else {
            storeCache(command: command, path: nil, viaShell: false, viaInteractiveShell: false)
            return nil
        }

        // Timeout-protected login zsh fallback; only fall back to interactive zsh (-ilc) when explicitly requested
        var shellProbes: [[String]] = [["-lc", "which -a \(command) 2>/dev/null"]]
        if allowInteractiveShell {
            shellProbes.append(["-ilc", "whence -a \(command) 2>/dev/null"])
        }
        for args in shellProbes {
            let res = AIQuotaProcessRunner.runSync(
                executablePath: "/bin/zsh",
                arguments: args,
                timeout: 5.0
            )
            if !res.timedOut && res.launchError == nil {
                let output = String(data: res.stdout, encoding: .utf8) ?? ""
                for line in output.components(separatedBy: .newlines) {
                    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: trimmed) {
                        storeCache(
                            command: command,
                            path: trimmed,
                            viaShell: true,
                            viaInteractiveShell: args.first == "-ilc"
                        )
                        return trimmed
                    }
                }
            }
        }

        storeCache(command: command, path: nil, viaShell: true, viaInteractiveShell: allowInteractiveShell)
        return nil
    }

    internal static func storeCache(
        command: String,
        path: String?,
        viaShell: Bool,
        viaInteractiveShell: Bool = false,
        foundNonCLIBinary: Bool = false
    ) {
        cacheLock.lock()
        pathCache[command] = CacheEntry(
            path: path,
            resolvedViaShell: viaShell,
            resolvedViaInteractiveShell: viaInteractiveShell,
            foundNonCLIBinary: foundNonCLIBinary,
            timestamp: Date()
        )
        cacheLock.unlock()
    }

    /// Collects all executable paths for `command` across standard paths, nvm, and optionally login/interactive zsh.
    public static func resolveAllExecutablePaths(
        named command: String,
        allowLoginShell: Bool,
        allowInteractiveShell: Bool = false
    ) -> [String] {
        var candidates: [String] = []
        var seenResolved = Set<String>()

        func appendIfExecutable(_ rawPath: String) {
            let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, FileManager.default.isExecutableFile(atPath: trimmed) else { return }
            let resolved = URL(fileURLWithPath: trimmed).resolvingSymlinksInPath().path
            if seenResolved.insert(resolved).inserted {
                candidates.append(trimmed)
            }
        }

        for p in quickCandidatePaths(for: command) {
            appendIfExecutable(p)
        }

        if allowLoginShell {
            func collectFromShell(arguments: [String]) {
                let res = AIQuotaProcessRunner.runSync(
                    executablePath: "/bin/zsh",
                    arguments: arguments,
                    timeout: 5.0
                )
                if !res.timedOut && res.launchError == nil {
                    let output = String(data: res.stdout, encoding: .utf8) ?? ""
                    for line in output.components(separatedBy: .newlines) {
                        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.hasPrefix("/") {
                            appendIfExecutable(trimmed)
                        }
                    }
                }
            }

            collectFromShell(arguments: ["-lc", "which -a \(command) 2>/dev/null"])

            // Only run interactive login shell (-ilc) when explicitly allowed (e.g. manual re-detect or startup fallback)
            if allowInteractiveShell {
                let needsInteractiveFallback: Bool = {
                    if candidates.isEmpty { return true }
                    if command == "agy" {
                        return candidates.allSatisfy { looksLikeNonCLIAgyBinary(atPath: $0) }
                    }
                    return false
                }()
                if needsInteractiveFallback {
                    collectFromShell(arguments: ["-ilc", "whence -a \(command) 2>/dev/null"])
                }
            }
        }

        return candidates
    }

    /// Pure static (zero-subprocess) heuristic to detect obvious non-CLI `agy` launchers (e.g. IDE/App wrappers).
    public static func looksLikeNonCLIAgyBinary(atPath path: String) -> Bool {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        if resolved.contains(".app/Contents/") {
            return true
        }
        // Inspect first 512 bytes if it's a small shell script pointing to Antigravity.app / Electron
        if let fh = FileHandle(forReadingAtPath: resolved) {
            defer { try? fh.close() }
            if let head = try? fh.read(upToCount: 512),
               let text = String(data: head, encoding: .utf8),
               text.hasPrefix("#!") {
                let lower = text.lowercased()
                if lower.contains("antigravity.app") || lower.contains("electron") || lower.contains("contents/macos") {
                    return true
                }
            }
        }
        return false
    }

    /// Zero-subprocess static check for `agy` used at app launch so we never execute an IDE launcher on startup.
    /// Respects both positive and negative verified caches so a confirmed non-CLI binary is not flipped back to installed.
    public static func hasQuickStaticAgyCLI() -> (hasLikelyCLI: Bool, foundNonCLI: Bool) {
        cacheLock.lock()
        let cached = pathCache["agy:verified"]
        cacheLock.unlock()
        if let cached, isCacheFresh(cached) {
            if let p = cached.path, FileManager.default.isExecutableFile(atPath: p) {
                return (true, false)
            }
            if cached.path == nil {
                return (false, cached.foundNonCLIBinary)
            }
        }

        let candidates = resolveAllExecutablePaths(named: "agy", allowLoginShell: false)
        guard !candidates.isEmpty else { return (false, false) }
        for c in candidates {
            if !looksLikeNonCLIAgyBinary(atPath: c) {
                return (true, false)
            }
        }
        return (false, true)
    }

    /// Resolves an `agy` executable that actually supports `agy usage --json` (Antigravity CLI),
    /// filtering out non-CLI `agy` launchers installed by Antigravity IDE / Desktop App.
    /// Uses `agyVerifyLock` to deduplicate concurrent in-flight verifications.
    public static func resolveValidAgyCLIPath(
        allowLoginShell: Bool = false,
        allowInteractiveShell: Bool = false,
        forceRefresh: Bool = false
    ) -> (path: String?, foundNonCLIBinary: Bool) {
        agyVerifyLock.lock()
        defer { agyVerifyLock.unlock() }

        let cacheKey = "agy:verified"
        if !forceRefresh {
            cacheLock.lock()
            let cached = pathCache[cacheKey]
            cacheLock.unlock()
            if let cached, isCacheFresh(cached) {
                if let p = cached.path, FileManager.default.isExecutableFile(atPath: p) {
                    return (p, false)
                }
                let coversLogin = cached.resolvedViaShell || !allowLoginShell
                let coversInteractive = cached.resolvedViaInteractiveShell || !allowInteractiveShell
                if cached.path == nil && coversLogin && coversInteractive {
                    return (nil, cached.foundNonCLIBinary)
                }
            }
        }

        let candidates = resolveAllExecutablePaths(
            named: "agy",
            allowLoginShell: allowLoginShell,
            allowInteractiveShell: allowInteractiveShell
        )
        guard !candidates.isEmpty else {
            storeCache(
                command: cacheKey,
                path: nil,
                viaShell: allowLoginShell,
                viaInteractiveShell: allowInteractiveShell,
                foundNonCLIBinary: false
            )
            return (nil, false)
        }

        for candidate in candidates {
            // Skip obvious IDE/App wrappers without ever executing them
            if looksLikeNonCLIAgyBinary(atPath: candidate) {
                continue
            }
            if isAgyQuotaCLICapable(executablePath: candidate) {
                storeCache(
                    command: cacheKey,
                    path: candidate,
                    viaShell: allowLoginShell,
                    viaInteractiveShell: allowInteractiveShell,
                    foundNonCLIBinary: false
                )
                return (candidate, false)
            }
        }

        // At least one `agy` exists, but none supports `agy usage --json` (e.g. IDE/App launcher)
        storeCache(
            command: cacheKey,
            path: nil,
            viaShell: allowLoginShell,
            viaInteractiveShell: allowInteractiveShell,
            foundNonCLIBinary: true
        )
        return (nil, true)
    }

    private static func isAgyQuotaCLICapable(executablePath: String) -> Bool {
        let res = AIQuotaProcessRunner.runSync(
            executablePath: executablePath,
            arguments: ["usage", "--help"],
            environment: enrichedEnvironment(forExecutablePath: executablePath),
            timeout: 8.0
        )
        guard !res.timedOut, res.launchError == nil, res.terminationStatus == 0 else {
            return false
        }
        let out = (String(data: res.stdout, encoding: .utf8) ?? "") + "\n" + (String(data: res.stderr, encoding: .utf8) ?? "")
        return out.localizedCaseInsensitiveContains("usage") && out.contains("--json")
    }

    public static func isInstalled(
        named command: String,
        allowLoginShell: Bool = false,
        allowInteractiveShell: Bool = false,
        forceRefresh: Bool = false
    ) async -> Bool {
        if !forceRefresh && hasCachedLocalOrShellBinary(named: command) {
            return true
        }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let found = resolveExecutablePath(
                    named: command,
                    allowLoginShell: allowLoginShell,
                    allowInteractiveShell: allowInteractiveShell,
                    forceRefresh: forceRefresh
                ) != nil
                continuation.resume(returning: found)
            }
        }
    }

    public static func enrichedEnvironment(forExecutablePath executablePath: String) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        env["HOME"] = home
        let execDir = URL(fileURLWithPath: executablePath).deletingLastPathComponent().path
        var extraPaths = [
            execDir,
            "\(home)/.local/bin",
            "\(home)/.gemini/bin",
            "\(home)/.antigravity/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
        ]
        if let existing = env["PATH"], !existing.isEmpty {
            extraPaths.append(existing)
        }
        env["PATH"] = extraPaths.joined(separator: ":")
        return env
    }
}

// MARK: - 1. Agy CLI Quota Fetcher

enum AIQuotaAgyFetcher {
    private static func makeError(_ message: String) -> NSError {
        NSError(domain: "AIQuotaAgy", code: -1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    static func fetch() async -> Result<AIQuotaSnapshot, Error> {
        let resolved: (path: String?, foundNonCLIBinary: Bool) = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: AIQuotaCLILocator.resolveValidAgyCLIPath(allowLoginShell: true))
            }
        }
        guard let agyPath = resolved.path else {
            if resolved.foundNonCLIBinary {
                return .failure(makeError("检测到非 CLI 版 agy（不支持 usage 额度查询），请安装 Antigravity CLI"))
            }
            return .failure(makeError("未找到 agy 命令（请确认已安装 Antigravity CLI）"))
        }

        let res = await AIQuotaProcessRunner.run(
            executablePath: agyPath,
            arguments: ["usage", "--json"],
            environment: AIQuotaCLILocator.enrichedEnvironment(forExecutablePath: agyPath),
            timeout: 20.0
        )

        if let launchErr = res.launchError {
            return .failure(makeError("无法启动 agy：\(launchErr.localizedDescription)"))
        }
        if res.timedOut {
            return .failure(makeError("查询 Agy 额度超时，请稍后重试"))
        }
        guard res.terminationStatus == 0 else {
            let errText = String(data: res.stderr, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if errText.localizedCaseInsensitiveContains("login") || errText.localizedCaseInsensitiveContains("auth") {
                return .failure(makeError("Agy 尚未登录，请先在终端运行 agy login"))
            }
            let detail = errText.isEmpty ? "退出码 \(res.terminationStatus)" : String(errText.prefix(100))
            return .failure(makeError("查询 Agy 额度失败：\(detail)"))
        }

        guard var rawString = String(data: res.stdout, encoding: .utf8) else {
            return .failure(makeError("无法读取 Agy 输出"))
        }
        if let firstBrace = rawString.firstIndex(of: "{") {
            rawString = String(rawString[firstBrace...])
        }
        guard let cleanData = rawString.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: cleanData) as? [String: Any]
        else {
            return .failure(makeError("解析 Agy 额度 JSON 失败"))
        }

        if let status = root["status"] as? String, status.uppercased() != "SUCCESS" {
            let msg = (root["error"] as? String) ?? (root["response"] as? String) ?? status
            return .failure(makeError("Agy 返回错误：\(String(msg.prefix(80)))"))
        }

        guard let command = root["command"] as? [String: Any],
              let cmdData = command["data"] as? [String: Any],
              let rawGroups = cmdData["groups"] as? [[String: Any]]
        else {
            return .failure(makeError("Agy 额度数据结构异常"))
        }

        var groups: [AIQuotaGroup] = []
        for g in rawGroups {
            let name = (g["name"] as? String) ?? "Models"
            let buckets = (g["buckets"] as? [[String: Any]]) ?? []
            var fiveH: Double?
            var fiveHReset: String?
            var weekly: Double?
            var weeklyReset: String?

            for bucket in buckets {
                let window = ((bucket["window"] as? String) ?? "").lowercased()
                let id = ((bucket["id"] as? String) ?? "").lowercased()
                let fraction: Double? = (bucket["remaining_fraction"] as? Double)
                    ?? (bucket["remaining_fraction"] as? NSNumber)?.doubleValue
                let reset = bucket["reset_time"] as? String

                if window == "5h" || id.contains("5h") {
                    fiveH = fraction
                    fiveHReset = reset
                } else if window == "weekly" || id.contains("weekly") {
                    weekly = fraction
                    weeklyReset = reset
                }
            }

            if fiveH != nil || weekly != nil {
                groups.append(AIQuotaGroup(
                    name: name,
                    fiveHourRemaining: fiveH,
                    fiveHourResetTime: fiveHReset,
                    weeklyRemaining: weekly,
                    weeklyResetTime: weeklyReset
                ))
            }
        }

        guard !groups.isEmpty else {
            return .failure(makeError("未获取到有效的 Agy 额度分组"))
        }
        return .success(AIQuotaSnapshot(groups: groups, updatedAt: Date()))
    }
}

// MARK: - 2. Codex / ChatGPT Quota Fetcher (With Concurrent Stderr Drain + Exit Distinction + Cancellation)

enum AIQuotaCodexFetcher {
    private static func makeError(_ message: String) -> NSError {
        NSError(domain: "AIQuotaCodex", code: -1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private static let whamSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 16
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg)
    }()

    static func fetch() async -> Result<AIQuotaSnapshot, Error> {
        let box = ProcessHandleBox()
        let rpcResult: Result<AIQuotaSnapshot, Error> = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(returning: fetchSync(box: box))
                }
            }
        } onCancel: {
            box.cancel()
        }

        if case .success = rpcResult {
            return rpcResult
        }

        // Only fall back to direct wham/usage if RPC failed without timing out (prevents 15s + 16s = 31s stall)
        if case .failure(let err) = rpcResult, err.localizedDescription.contains("超时") {
            return rpcResult
        }

        // Fallback: query ChatGPT backend directly using ~/.codex/auth.json (supports Codex Desktop / auth.json without CLI)
        if let fallback = await fetchViaWhamAuthJSON() {
            return fallback
        }
        return rpcResult
    }

    private static func fetchViaWhamAuthJSON() async -> Result<AIQuotaSnapshot, Error>? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let authPath = "\(home)/.codex/auth.json"
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: authPath)),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }

        let tokens = root["tokens"] as? [String: Any]
        let accessToken = (tokens?["access_token"] as? String) ?? (root["access_token"] as? String)
        let accountID = (tokens?["account_id"] as? String) ?? (root["account_id"] as? String)
        guard let accessToken, !accessToken.isEmpty else { return nil }
        guard let url = URL(string: "https://chatgpt.com/backend-api/wham/usage") else { return nil }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        if let accountID, !accountID.isEmpty {
            req.setValue(accountID, forHTTPHeaderField: "ChatGPT-Account-Id")
        }
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (respData, response) = try await whamSession.data(for: req)
            if let http = response as? HTTPURLResponse {
                if http.statusCode == 401 || http.statusCode == 403 {
                    return .failure(makeError("Codex / ChatGPT 登录已过期，请在 Codex 桌面版或终端重新登录"))
                }
                guard (200..<300).contains(http.statusCode) else { return nil }
            }
            return parseWhamUsageJSON(respData)
        } catch {
            return nil
        }
    }

    static func parseWhamUsageJSON(_ data: Data) -> Result<AIQuotaSnapshot, Error>? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rateLimit = root["rate_limit"] as? [String: Any]
        else { return nil }

        func parseWhamWindow(_ raw: Any?) -> (remaining: Double, windowSecs: Int?, resetISO: String?)? {
            guard let w = raw as? [String: Any] else { return nil }
            guard let used = (w["used_percent"] as? Double) ?? (w["used_percent"] as? NSNumber)?.doubleValue else { return nil }
            let remaining = min(max((100.0 - used) / 100.0, 0.0), 1.0)
            let secs = (w["limit_window_seconds"] as? Int) ?? (w["limit_window_seconds"] as? NSNumber)?.intValue
            let resetEpoch: Double? = (w["reset_at"] as? Int64).map(Double.init)
                ?? (w["reset_at"] as? Int).map(Double.init)
                ?? (w["reset_at"] as? NSNumber)?.doubleValue
            let resetISO = resetEpoch.map { AIQuotaDateFormatters.formatISO8601(Date(timeIntervalSince1970: $0)) }
            return (remaining, secs, resetISO)
        }

        var fiveH: Double?
        var fiveHReset: String?
        var weekly: Double?
        var weeklyReset: String?

        if let p = parseWhamWindow(rateLimit["primary_window"]) {
            if let s = p.windowSecs, s > 28800 {
                weekly = p.remaining
                weeklyReset = p.resetISO
            } else {
                fiveH = p.remaining
                fiveHReset = p.resetISO
            }
        }
        if let sec = parseWhamWindow(rateLimit["secondary_window"]) {
            if let s = sec.windowSecs, s <= 28800, fiveH == nil {
                fiveH = sec.remaining
                fiveHReset = sec.resetISO
            } else {
                weekly = sec.remaining
                weeklyReset = sec.resetISO
            }
        }

        guard fiveH != nil || weekly != nil else { return nil }
        let plan = (root["plan_type"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = (!plan.isEmpty && plan.lowercased() != "unknown") ? "ChatGPT (\(plan.capitalized))" : "Codex / ChatGPT"
        return .success(AIQuotaSnapshot(
            groups: [AIQuotaGroup(
                name: name,
                fiveHourRemaining: fiveH,
                fiveHourResetTime: fiveHReset,
                weeklyRemaining: weekly,
                weeklyResetTime: weeklyReset
            )],
            updatedAt: Date()
        ))
    }

    private static func fetchSync(box: ProcessHandleBox) -> Result<AIQuotaSnapshot, Error> {
        guard let codexPath = AIQuotaCLILocator.resolveExecutablePath(named: "codex", allowLoginShell: true) else {
            return .failure(makeError("未找到 codex 命令或 Codex 桌面版（请先安装并登录 Codex）"))
        }

        let proc = Process()
        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: codexPath)
        proc.arguments = ["app-server"]
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        proc.environment = AIQuotaCLILocator.enrichedEnvironment(forExecutablePath: codexPath)

        let errBuf = LockedDataBuffer()
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            } else {
                errBuf.append(chunk)
            }
        }

        do {
            try proc.run()
        } catch {
            errPipe.fileHandleForReading.readabilityHandler = nil
            return .failure(makeError("无法启动 codex：\(error.localizedDescription)"))
        }

        box.attach(proc)
        defer {
            errPipe.fileHandleForReading.readabilityHandler = nil
            try? inPipe.fileHandleForWriting.close()
            if proc.isRunning {
                let pid = proc.processIdentifier
                proc.terminate()
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.35) {
                    if proc.isRunning && pid > 0 { kill(pid, SIGKILL) }
                }
            }
        }

        let payload = [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"sabeeer","version":"1.0"},"capabilities":{}}}"#,
            #"{"jsonrpc":"2.0","method":"initialized","params":{}}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"account/rateLimits/read","params":{"excludeResetCreditDetails":true}}"#,
        ].joined(separator: "\n") + "\n"

        if let data = payload.data(using: .utf8) {
            do {
                try inPipe.fileHandleForWriting.write(contentsOf: data)
            } catch {
                try? inPipe.fileHandleForWriting.close()
                let errText = String(data: errBuf.snapshot(), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let detail = errText.isEmpty ? error.localizedDescription : String(errText.prefix(100))
                return .failure(makeError("写入 Codex 进程失败：\(detail)"))
            }
        }

        let outFD = outPipe.fileHandleForReading.fileDescriptor
        let deadline = Date().addingTimeInterval(15)
        var buffer = Data()
        var responseObject: [String: Any]? = nil
        var processExitedEarly = false

        while Date() < deadline {
            var pfd = pollfd(fd: outFD, events: Int16(POLLIN), revents: 0)
            let remainingMs = max(50, Int32(deadline.timeIntervalSinceNow * 1000))
            let rc = poll(&pfd, 1, min(remainingMs, 250))
            if rc > 0 && (pfd.revents & Int16(POLLIN)) != 0 {
                var chunk = [UInt8](repeating: 0, count: 4096)
                let n = read(outFD, &chunk, chunk.count)
                if n > 0 {
                    buffer.append(contentsOf: chunk[0..<n])
                    while let nlIdx = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                        let lineData = buffer[..<nlIdx]
                        buffer.removeSubrange(...nlIdx)
                        if let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] {
                            let idVal = (obj["id"] as? Int) ?? (obj["id"] as? NSNumber)?.intValue
                            if idVal == 2 {
                                responseObject = obj
                                break
                            }
                        }
                    }
                    if responseObject != nil { break }
                } else if n == 0 {
                    processExitedEarly = true
                    break
                }
            } else if !proc.isRunning {
                processExitedEarly = true
                break
            }
        }

        guard let resp = responseObject else {
            if processExitedEarly {
                let errText = String(data: errBuf.snapshot(), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let detail = errText.isEmpty ? "退出码 \(proc.terminationStatus)" : String(errText.prefix(100))
                return .failure(makeError("Codex 进程异常退出：\(detail)"))
            }
            return .failure(makeError("查询 Codex / ChatGPT 额度超时，请稍后重试"))
        }

        if let errObj = resp["error"] as? [String: Any] {
            let msg = (errObj["message"] as? String) ?? "未知错误"
            if msg.localizedCaseInsensitiveContains("auth") || msg.localizedCaseInsensitiveContains("login") {
                return .failure(makeError("Codex / ChatGPT 尚未登录，请先在终端运行 codex login"))
            }
            return .failure(makeError("Codex 返回错误：\(String(msg.prefix(80)))"))
        }

        guard let result = resp["result"] as? [String: Any] else {
            return .failure(makeError("Codex 额度数据结构异常"))
        }

        var groups: [AIQuotaGroup] = []
        if let byID = result["rateLimitsByLimitId"] as? [String: [String: Any]], !byID.isEmpty {
            let sortedKeys = byID.keys.sorted { a, b in
                if a.lowercased() == "codex" { return true }
                if b.lowercased() == "codex" { return false }
                return a.localizedStandardCompare(b) == .orderedAscending
            }
            for key in sortedKeys {
                if let snap = byID[key], let g = parseSnapshot(snap, fallbackName: key) {
                    groups.append(g)
                }
            }
        }
        if groups.isEmpty, let primary = result["rateLimits"] as? [String: Any],
           let g = parseSnapshot(primary, fallbackName: "Codex") {
            groups.append(g)
        }

        guard !groups.isEmpty else {
            return .failure(makeError("未获取到有效的 Codex / ChatGPT 额度信息"))
        }
        return .success(AIQuotaSnapshot(groups: groups, updatedAt: Date()))
    }

    private static func parseSnapshot(_ dict: [String: Any], fallbackName: String) -> AIQuotaGroup? {
        func parseWindow(_ raw: Any?) -> (remaining: Double, durationMins: Int?, resetISO: String?)? {
            guard let w = raw as? [String: Any] else { return nil }
            guard let used = (w["usedPercent"] as? Double) ?? (w["usedPercent"] as? NSNumber)?.doubleValue else { return nil }
            let remaining = min(max((100.0 - used) / 100.0, 0.0), 1.0)
            let duration = (w["windowDurationMins"] as? Int) ?? (w["windowDurationMins"] as? NSNumber)?.intValue
            let resetsAtSec: Double? = (w["resetsAt"] as? Int64).map(Double.init)
                ?? (w["resetsAt"] as? Int).map(Double.init)
                ?? (w["resetsAt"] as? NSNumber)?.doubleValue
            let resetISO = resetsAtSec.map { AIQuotaDateFormatters.formatISO8601(Date(timeIntervalSince1970: $0)) }
            return (remaining, duration, resetISO)
        }

        var fiveH: Double?
        var fiveHReset: String?
        var weekly: Double?
        var weeklyReset: String?

        if let p = parseWindow(dict["primary"]) {
            if let dur = p.durationMins, dur > 480 {
                weekly = p.remaining
                weeklyReset = p.resetISO
            } else {
                fiveH = p.remaining
                fiveHReset = p.resetISO
            }
        }
        if let s = parseWindow(dict["secondary"]) {
            if let dur = s.durationMins, dur <= 480, fiveH == nil {
                fiveH = s.remaining
                fiveHReset = s.resetISO
            } else {
                weekly = s.remaining
                weeklyReset = s.resetISO
            }
        }

        guard fiveH != nil || weekly != nil else { return nil }

        let limitName = (dict["limitName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let planType = (dict["planType"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let displayName: String = {
            if !limitName.isEmpty { return limitName }
            if fallbackName.lowercased() == "codex" && !planType.isEmpty && planType.lowercased() != "unknown" {
                return "ChatGPT (\(planType.capitalized))"
            }
            return fallbackName.capitalized
        }()

        return AIQuotaGroup(
            name: displayName,
            fiveHourRemaining: fiveH,
            fiveHourResetTime: fiveHReset,
            weeklyRemaining: weekly,
            weeklyResetTime: weeklyReset
        )
    }
}

// MARK: - 3. Claude Code Quota Fetcher (Timeout-Protected Keychain Lookup)

enum AIQuotaClaudeFetcher {
    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 16
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg)
    }()

    private static func makeError(_ message: String) -> NSError {
        NSError(domain: "AIQuotaClaude", code: -1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    static func fetch() async -> Result<AIQuotaSnapshot, Error> {
        guard await AIQuotaCLILocator.isClaudeAvailable(allowLoginShell: true) else {
            return .failure(makeError("未找到 Claude Code 或 Claude 桌面版（请先安装）"))
        }

        let tokenResult = await readOAuthAccessToken()
        let accessToken: String
        switch tokenResult {
        case .success(let token): accessToken = token
        case .failure(let err): return .failure(err)
        }

        guard let url = URL(string: "https://api.anthropic.com/api/oauth/usage") else {
            return .failure(makeError("无效的 Claude 额度接口地址"))
        }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        req.setValue("claude-code/2.0", forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")

        do {
            let (data, response) = try await session.data(for: req)
            if let http = response as? HTTPURLResponse {
                if http.statusCode == 401 || http.statusCode == 403 {
                    return .failure(makeError("Claude 登录凭据已过期，请先运行 claude auth login"))
                }
                if http.statusCode == 429 {
                    return .failure(makeError("Claude 额度接口请求频繁，请稍后重试"))
                }
                if http.statusCode < 200 || http.statusCode >= 300 {
                    return .failure(makeError("查询 Claude 额度失败（HTTP \(http.statusCode)）"))
                }
            }
            return parseUsageJSON(data)
        } catch {
            return .failure(makeError("查询 Claude 额度网络失败：\(error.localizedDescription)"))
        }
    }

    private static func readOAuthAccessToken() async -> Result<String, Error> {
        let home = FileManager.default.homeDirectoryForCurrentUser.path

        let credFile = "\(home)/.claude/.credentials.json"
        if let data = try? Data(contentsOf: URL(fileURLWithPath: credFile)),
           let token = extractAccessToken(fromJSONData: data) {
            return .success(token)
        }

        let username = NSUserName()
        let attempts: [[String]] = [
            ["find-generic-password", "-s", "Claude Code-credentials", "-a", username, "-w"],
            ["find-generic-password", "-s", "Claude Code-credentials", "-w"],
        ]
        for args in attempts {
            let res = await AIQuotaProcessRunner.run(
                executablePath: "/usr/bin/security",
                arguments: args,
                timeout: 5.0
            )
            if !res.timedOut && res.launchError == nil && res.terminationStatus == 0 {
                if let token = extractAccessToken(fromJSONData: res.stdout) {
                    return .success(token)
                }
                if let str = String(data: res.stdout, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   str.hasPrefix("sk-ant-oat") {
                    return .success(str)
                }
            }
        }

        let settingsFile = "\(home)/.claude/settings.json"
        if let data = try? Data(contentsOf: URL(fileURLWithPath: settingsFile)),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let env = root["env"] as? [String: Any],
           (env["ANTHROPIC_BASE_URL"] != nil || env["ANTHROPIC_AUTH_TOKEN"] != nil) {
            return .failure(makeError("当前为自定义 API 模式，仅 Claude 订阅 OAuth 登录支持额度查询"))
        }

        return .failure(makeError("Claude Code 尚未登录，请先在终端运行 claude auth login"))
    }

    private static func extractAccessToken(fromJSONData data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let oauth = root["claudeAiOauth"] as? [String: Any],
           let token = oauth["accessToken"] as? String, !token.isEmpty {
            return token
        }
        if let token = root["accessToken"] as? String, !token.isEmpty {
            return token
        }
        return nil
    }

    private static func parseUsageJSON(_ data: Data) -> Result<AIQuotaSnapshot, Error> {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .failure(makeError("解析 Claude 额度 JSON 失败"))
        }

        func parseBucket(_ key: String) -> (remaining: Double, resetISO: String?)? {
            guard let obj = root[key] as? [String: Any] else { return nil }
            guard let u = (obj["utilization"] as? Double) ?? (obj["utilization"] as? NSNumber)?.doubleValue else { return nil }
            let remaining = min(max((100.0 - u) / 100.0, 0.0), 1.0)
            return (remaining, obj["resets_at"] as? String)
        }

        var groups: [AIQuotaGroup] = []
        let fiveH = parseBucket("five_hour")
        let sevenD = parseBucket("seven_day")
        if fiveH != nil || sevenD != nil {
            groups.append(AIQuotaGroup(
                name: "Claude",
                fiveHourRemaining: fiveH?.remaining,
                fiveHourResetTime: fiveH?.resetISO,
                weeklyRemaining: sevenD?.remaining,
                weeklyResetTime: sevenD?.resetISO
            ))
        }
        if let sonnet = parseBucket("seven_day_sonnet") {
            groups.append(AIQuotaGroup(name: "Sonnet", weeklyRemaining: sonnet.remaining, weeklyResetTime: sonnet.resetISO))
        } else if let opus = parseBucket("seven_day_opus") {
            groups.append(AIQuotaGroup(name: "Opus", weeklyRemaining: opus.remaining, weeklyResetTime: opus.resetISO))
        }

        guard !groups.isEmpty else {
            return .failure(makeError("未获取到有效的 Claude 额度信息"))
        }
        return .success(AIQuotaSnapshot(groups: groups, updatedAt: Date()))
    }
}

// MARK: - 4. Custom JavaScript Quota Script Runner (Node.js + Timeout-Protected JavaScriptCore Fallback)

private final class LockedStringBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String = ""

    func set(_ str: String) {
        lock.lock()
        value = str
        lock.unlock()
    }

    func get() -> String {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

public enum AIQuotaJSScriptRunner {
    private static let resultMarker = "__SABEEER_AI_QUOTA_RESULT__:"

    private static func makeError(_ message: String) -> NSError {
        NSError(domain: "AIQuotaJS", code: -1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    public static func run(script: String, defaultLabel: String) async -> Result<AIQuotaSnapshot, Error> {
        let trimmed = script.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(makeError("JS 代码不能为空"))
        }

        let nodePath = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: AIQuotaCLILocator.resolveExecutablePath(named: "node", allowLoginShell: true))
            }
        }

        if let nodePath {
            return await runWithNode(nodePath: nodePath, script: trimmed, defaultLabel: defaultLabel)
        }
        return await runWithJavaScriptCore(script: trimmed, defaultLabel: defaultLabel)
    }

    private static func runWithNode(nodePath: String, script: String, defaultLabel: String) async -> Result<AIQuotaSnapshot, Error> {
        let wrapped = """
        (async () => {
          const __userFn = async () => {
        \(script)
          };
          const __res = await __userFn();
          if (__res !== undefined) {
            process.stdout.write("\\n\(resultMarker)" + JSON.stringify(__res) + "\\n");
          }
        })().catch((err) => {
          console.error(err && err.stack ? err.stack : String(err));
          process.exit(1);
        });
        """

        let res = await AIQuotaProcessRunner.run(
            executablePath: nodePath,
            arguments: ["-e", wrapped],
            environment: AIQuotaCLILocator.enrichedEnvironment(forExecutablePath: nodePath),
            timeout: 20.0
        )

        if let launchErr = res.launchError {
            return .failure(makeError("无法启动 Node.js：\(launchErr.localizedDescription)"))
        }
        if res.timedOut {
            return .failure(makeError("JS 脚本执行超时（超过 20 秒）"))
        }

        let outText = String(data: res.stdout, encoding: .utf8) ?? ""
        let errText = String(data: res.stderr, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        guard res.terminationStatus == 0 else {
            let msg = errText.isEmpty ? "脚本退出码 \(res.terminationStatus)" : String(errText.prefix(200))
            return .failure(makeError("JS 执行出错：\(msg)"))
        }

        let lines = outText.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        if let markerLine = lines.last(where: { $0.hasPrefix(resultMarker) }) {
            let jsonPart = String(markerLine.dropFirst(resultMarker.count))
            return parseScriptResultJSON(jsonPart, defaultLabel: defaultLabel)
        }
        if let lastLine = lines.last(where: { !$0.isEmpty }) {
            return parseScriptResultJSON(lastLine, defaultLabel: defaultLabel)
        }
        return .failure(makeError("JS 脚本未返回任何数据（请 return 一个 JSON 对象）"))
    }

    private static let jscQueue = DispatchQueue(label: "com.macsaber.aiquota.jsc", qos: .utility)

    private static func runWithJavaScriptCore(script: String, defaultLabel: String) async -> Result<AIQuotaSnapshot, Error> {
        await withCheckedContinuation { continuation in
            let doneLock = NSLock()
            var finished = false

            func finishOnce(_ result: Result<AIQuotaSnapshot, Error>) {
                doneLock.lock()
                let shouldResume = !finished
                finished = true
                doneLock.unlock()
                if shouldResume {
                    continuation.resume(returning: result)
                }
            }

            // Timeout guard (15s) so infinite loops cannot permanently hang the UI
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 15.0) {
                finishOnce(.failure(makeError("JS 脚本执行超时（超过 15 秒）")))
            }

            // Use a dedicated serial queue so a stuck JSC script cannot exhaust the global concurrent thread pool
            jscQueue.async {
                let result = evaluateJSC(script: script, defaultLabel: defaultLabel)
                finishOnce(result)
            }
        }
    }

    private static func evaluateJSC(script: String, defaultLabel: String) -> Result<AIQuotaSnapshot, Error> {
        guard let ctx = JSContext() else {
            return .failure(makeError("无法初始化内置 JSContext"))
        }

        var jsExceptionMessage: String?
        ctx.exceptionHandler = { _, exception in
            jsExceptionMessage = exception?.toString() ?? "JS 运行异常"
        }

        let httpRequestBlock: @convention(block) (String, String, [String: String]?, String?) -> String = { method, urlStr, headers, body in
            guard let url = URL(string: urlStr) else { return "" }
            var req = URLRequest(url: url)
            req.httpMethod = method
            req.timeoutInterval = 8
            if let headers {
                for (k, v) in headers {
                    req.setValue(v, forHTTPHeaderField: k)
                }
            }
            if let body, !body.isEmpty {
                req.httpBody = body.data(using: .utf8)
            }
            let sem = DispatchSemaphore(value: 0)
            let box = LockedStringBox()
            let task = URLSession.shared.dataTask(with: req) { data, _, _ in
                if let data, let str = String(data: data, encoding: .utf8) {
                    box.set(str)
                }
                sem.signal()
            }
            task.resume()
            if sem.wait(timeout: .now() + 9) == .timedOut {
                task.cancel()
            }
            return box.get()
        }
        ctx.setObject(httpRequestBlock, forKeyedSubscript: "__nativeHttp" as NSString)
        ctx.evaluateScript("""
        function httpGet(url, headers) { return __nativeHttp("GET", url, headers || {}, ""); }
        function httpPost(url, body, headers) {
          var b = (typeof body === "string") ? body : JSON.stringify(body || {});
          return __nativeHttp("POST", url, headers || {}, b);
        }
        """)

        let wrapped = """
        (function() {
          var __res = (function() {
        \(script)
          })();
          return (__res === undefined) ? "" : JSON.stringify(__res);
        })()
        """

        let value = ctx.evaluateScript(wrapped)
        if let ex = jsExceptionMessage {
            return .failure(makeError("JS 执行出错：\(ex)"))
        }
        let raw = value?.toString() ?? ""
        guard !raw.isEmpty && raw != "undefined" else {
            return .failure(makeError("JS 脚本未返回数据（未安装 Node.js 时请使用同步 return + httpGet/httpPost）"))
        }
        return parseScriptResultJSON(raw, defaultLabel: defaultLabel)
    }

    static func parseScriptResultJSON(_ jsonText: String, defaultLabel: String) -> Result<AIQuotaSnapshot, Error> {
        let trimmed = jsonText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let directNum = Double(trimmed) {
            let frac = normalizeFraction(directNum)
            return .success(AIQuotaSnapshot(
                groups: [AIQuotaGroup(name: defaultLabel, fiveHourRemaining: frac)],
                updatedAt: Date()
            ))
        }

        guard let data = trimmed.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return .failure(makeError("JS 返回值不是有效的 JSON 对象：\(String(trimmed.prefix(80)))"))
        }

        let subtitle = (root["subtitle"] as? String) ?? (root["note"] as? String)

        if let rawGroups = root["groups"] as? [[String: Any]], !rawGroups.isEmpty {
            var groups: [AIQuotaGroup] = []
            for g in rawGroups {
                let name = (g["name"] as? String) ?? (g["label"] as? String) ?? defaultLabel
                let fiveH = extractFraction(g, keys: ["fiveHourPercent", "five_hour_percent", "remainingPercent", "remaining_percent", "percent", "fiveHourRemaining", "remaining_fraction"])
                let weekly = extractFraction(g, keys: ["weeklyPercent", "weekly_percent", "weeklyRemaining", "weekly_remaining"])
                let fiveHReset = (g["fiveHourResetTime"] as? String) ?? (g["resetAt"] as? String) ?? (g["reset_time"] as? String)
                let weeklyReset = (g["weeklyResetTime"] as? String) ?? (g["weekly_reset_time"] as? String)
                if fiveH != nil || weekly != nil {
                    groups.append(AIQuotaGroup(
                        name: name,
                        fiveHourRemaining: fiveH,
                        fiveHourResetTime: fiveHReset,
                        weeklyRemaining: weekly,
                        weeklyResetTime: weeklyReset
                    ))
                }
            }
            if !groups.isEmpty {
                return .success(AIQuotaSnapshot(groups: groups, subtitle: subtitle, updatedAt: Date()))
            }
        }

        let label = (root["label"] as? String) ?? (root["name"] as? String) ?? defaultLabel
        let primary = extractFraction(root, keys: ["remainingPercent", "remaining_percent", "fiveHourPercent", "percent", "remaining", "remaining_fraction"])
        let weekly = extractFraction(root, keys: ["weeklyPercent", "weekly_percent", "weeklyRemaining"])
        let resetAt = (root["resetAt"] as? String) ?? (root["resetTime"] as? String) ?? (root["reset_time"] as? String)
        let weeklyReset = (root["weeklyResetTime"] as? String) ?? (root["weekly_reset_time"] as? String)

        if primary != nil || weekly != nil {
            let group = AIQuotaGroup(
                name: label,
                fiveHourRemaining: primary,
                fiveHourResetTime: resetAt,
                weeklyRemaining: weekly,
                weeklyResetTime: weeklyReset
            )
            return .success(AIQuotaSnapshot(groups: [group], subtitle: subtitle, updatedAt: Date()))
        }

        if let sub = subtitle, !sub.isEmpty {
            return .success(AIQuotaSnapshot(
                groups: [AIQuotaGroup(name: label, fiveHourRemaining: nil, fiveHourResetTime: resetAt)],
                subtitle: sub,
                updatedAt: Date()
            ))
        }

        return .failure(makeError("JSON 缺少 remainingPercent 或 groups 字段"))
    }

    private static func extractFraction(_ dict: [String: Any], keys: [String]) -> Double? {
        for key in keys {
            if let d = dict[key] as? Double { return normalizeFraction(d) }
            if let i = dict[key] as? Int { return normalizeFraction(Double(i)) }
            if let n = dict[key] as? NSNumber { return normalizeFraction(n.doubleValue) }
        }
        return nil
    }

    private static func normalizeFraction(_ raw: Double) -> Double {
        if raw > 1.0 {
            return min(max(raw / 100.0, 0.0), 1.0)
        }
        return min(max(raw, 0.0), 1.0)
    }
}
