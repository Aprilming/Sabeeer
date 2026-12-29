import AppKit
import Combine
import Foundation
import MacSaberShared

public struct SabeeerReleaseInfo: Equatable, Identifiable {
    public let version: String
    public let name: String
    public let notes: String
    public let pageURL: URL
    public let assetName: String
    public let assetURL: URL
    public let assetSize: Int
    public var id: String { version }
}

public struct UpdateError: LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
    public init(_ message: String) { self.message = message }
}

@MainActor
public final class UpdateService: ObservableObject {
    public static let shared = UpdateService()
    public nonisolated static let autoInstallCountdownSeconds: Int = 5

    public enum CheckSource: Equatable, Sendable {
        case manual
        case scheduled
    }

    public enum Phase: Equatable {
        case idle
        case checking
        case upToDate(latest: String)
        case available(SabeeerReleaseInfo)
        case downloading(progress: Double)
        case installing
        case failed(String)
    }

    private static let lastCheckAtDefaultsKey = "com.ming.sabeeer.update.lastCheckAt"
    private static let dismissedAutoInstallVersionKey = "com.ming.sabeeer.update.dismissedAutoInstallVersion"
    private static let schedulerPollIntervalSeconds: TimeInterval = 60 * 60

    @Published public private(set) var phase: Phase = .idle
    @Published public private(set) var lastCheckAt: Date?

    /// Invoked when a scheduled check finds a new version and `config.update.autoInstall` is enabled.
    public var onAutoInstallPromptRequested: ((SabeeerReleaseInfo) -> Void)?
    /// Invoked when a download/install starts so any active countdown prompt can dismiss itself.
    public var onAutoInstallPromptDismissedExternally: (() -> Void)?

    private var nextDownloadAttemptID: UInt64 = 0
    private var activeDownloadAttemptID: UInt64?
    private var schedulerTimer: Timer?
    private var initialCheckTask: Task<Void, Never>?
    private var configCancellable: AnyCancellable?
    private var isSchedulerRunning = false

    private init() {
        if let timestamp = UserDefaults.standard.object(forKey: Self.lastCheckAtDefaultsKey) as? Double,
           timestamp > 0 {
            self.lastCheckAt = Date(timeIntervalSince1970: timestamp)
        }
    }

    public var currentVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.0.0"
    }

    public var currentArch: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }

    public var isBusy: Bool {
        switch phase {
        case .checking, .downloading, .installing:
            return true
        default:
            return false
        }
    }

    public var dismissedAutoInstallVersion: String? {
        UserDefaults.standard.string(forKey: Self.dismissedAutoInstallVersionKey)
    }

    public func markAutoInstallDismissed(for version: String) {
        UserDefaults.standard.set(version, forKey: Self.dismissedAutoInstallVersionKey)
    }

    public nonisolated static func shouldRunScheduledCheck(
        config: UpdateConfig,
        lastCheckAt: Date?,
        now: Date = Date()
    ) -> Bool {
        guard let intervalSeconds = config.checkInterval.intervalSeconds else {
            return false
        }
        if config.mode == .custom {
            let trimmed = config.customProxyURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard GitHubProxy.normalizedProxyBase(trimmed) != nil else { return false }
        }
        guard let lastCheckAt else { return true }
        return now.timeIntervalSince(lastCheckAt) >= intervalSeconds
    }

    public nonisolated static func shouldPromptAutoInstall(
        source: CheckSource,
        autoInstallEnabled: Bool,
        releaseVersion: String,
        dismissedVersion: String?
    ) -> Bool {
        guard source == .scheduled, autoInstallEnabled else { return false }
        return dismissedVersion != releaseVersion
    }

    public func startAutoCheckScheduler() {
        guard !isSchedulerRunning else { return }
        isSchedulerRunning = true

        initialCheckTask?.cancel()
        initialCheckTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard let self, !Task.isCancelled else { return }
            await self.checkIfNeeded()
        }

        schedulerTimer?.invalidate()
        schedulerTimer = Timer.scheduledTimer(
            withTimeInterval: Self.schedulerPollIntervalSeconds,
            repeats: true
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.checkIfNeeded()
            }
        }

        configCancellable?.cancel()
        configCancellable = ConfigStore.shared.$config
            .map(\.update.checkInterval)
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.checkIfNeeded()
                }
            }
    }

    public func stopAutoCheckScheduler() {
        isSchedulerRunning = false
        initialCheckTask?.cancel()
        initialCheckTask = nil
        schedulerTimer?.invalidate()
        schedulerTimer = nil
        configCancellable?.cancel()
        configCancellable = nil
    }

    public func checkIfNeeded() async {
        guard !isBusy else { return }
        guard Self.shouldRunScheduledCheck(
            config: ConfigStore.shared.config.update,
            lastCheckAt: lastCheckAt
        ) else { return }
        await checkForUpdates(source: .scheduled)
    }

    public func checkForUpdates(source: CheckSource = .manual) async {
        guard !isBusy else { return }
        let previousPhase = phase
        phase = .checking
        do {
            let release = try await fetchLatestRelease()
            recordCheckTime(Date())
            if Self.compareVersions(release.version, currentVersion) > 0 {
                phase = .available(release)
                if Self.shouldPromptAutoInstall(
                    source: source,
                    autoInstallEnabled: ConfigStore.shared.config.update.autoInstall,
                    releaseVersion: release.version,
                    dismissedVersion: dismissedAutoInstallVersion
                ) {
                    onAutoInstallPromptRequested?(release)
                }
            } else {
                phase = .upToDate(latest: release.version)
            }
        } catch {
            if source == .scheduled {
                // Silent failure on background scheduled checks (e.g. offline after wake);
                // keep previous non-checking phase so we don't alarm the user.
                phase = previousPhase == .checking ? .idle : previousPhase
            } else {
                phase = .failed("检查更新失败：\(error.localizedDescription)")
            }
        }
    }

    public func downloadAndInstall() async {
        guard case .available(let release) = phase else { return }
        onAutoInstallPromptDismissedExternally?()
        phase = .downloading(progress: 0)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SabeeerUpdate-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            let dmgURL = tempDir.appendingPathComponent(release.assetName)
            try await download(from: release.assetURL, to: dmgURL) { [weak self] progress in
                self?.phase = .downloading(progress: progress)
            }
            try Task.checkCancellation()
            phase = .installing
            try installDownloadedUpdate(dmgURL: dmgURL, tempDir: tempDir, release: release)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                NSApp.terminate(nil)
            }
        } catch {
            try? FileManager.default.removeItem(at: tempDir)
            phase = .failed("更新失败：\(error.localizedDescription)")
        }
    }

    private func recordCheckTime(_ date: Date) {
        lastCheckAt = date
        UserDefaults.standard.set(date.timeIntervalSince1970, forKey: Self.lastCheckAtDefaultsKey)
    }

    // MARK: - GitHub Release

    private func fetchLatestRelease() async throws -> SabeeerReleaseInfo {
        let requestURL = try Self.resolveRequestURL(
            for: MacSaberConstants.githubLatestReleaseAPI,
            config: ConfigStore.shared.config.update
        )
        return try await fetchLatestRelease(from: requestURL)
    }

    private func fetchLatestRelease(from url: URL) async throws -> SabeeerReleaseInfo {
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Sabeeer-\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateError("无效的网络响应")
        }
        guard http.statusCode == 200 else {
            throw UpdateError("GitHub 返回状态码 \(http.statusCode)")
        }
        let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
        let version = Self.normalizedVersion(release.tagName)
        guard let asset = Self.pickAsset(from: release.assets) else {
            throw UpdateError("该版本没有适用于当前芯片（\(currentArch)）的安装包")
        }
        guard GitHubProxy.isGitHubURL(asset.browserDownloadURL) else {
            throw UpdateError("该版本的安装包下载地址不是有效的 GitHub HTTPS 链接")
        }
        return SabeeerReleaseInfo(
            version: version,
            name: release.name ?? release.tagName,
            notes: release.body ?? "",
            pageURL: release.htmlURL,
            assetName: asset.name,
            assetURL: asset.browserDownloadURL,
            assetSize: asset.size
        )
    }

    private static func pickAsset(from assets: [GitHubRelease.Asset]) -> GitHubRelease.Asset? {
        let arch = UpdateService.shared.currentArch.lowercased()
        let dmgs = assets.filter { $0.name.lowercased().hasSuffix(".dmg") }
        if let exact = dmgs.first(where: { $0.name.lowercased().contains(arch) }) {
            return exact
        }
        return dmgs.first
    }

    static func normalizedVersion(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("v") || value.hasPrefix("V") {
            value.removeFirst()
        }
        return value
    }

    static func compareVersions(_ lhs: String, _ rhs: String) -> Int {
        func parts(_ raw: String) -> [Int] {
            normalizedVersion(raw).split(separator: ".").map { part in
                Int(part.prefix(while: { $0.isNumber })) ?? 0
            }
        }
        let a = parts(lhs)
        let b = parts(rhs)
        let count = max(a.count, b.count)
        for i in 0..<count {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x < y ? -1 : 1 }
        }
        return 0
    }

    // MARK: - Download

    private func download(
        from url: URL,
        to destination: URL,
        progress: @escaping @MainActor (Double) -> Void
    ) async throws {
        let targetURL = try Self.resolveRequestURL(
            for: url,
            config: ConfigStore.shared.config.update
        )
        try await performDownload(from: targetURL, to: destination, progress: progress)
    }

    private func performDownload(
        from url: URL,
        to destination: URL,
        progress: @escaping @MainActor (Double) -> Void
    ) async throws {
        try Task.checkCancellation()
        nextDownloadAttemptID &+= 1
        let attemptID = nextDownloadAttemptID
        activeDownloadAttemptID = attemptID
        defer {
            if activeDownloadAttemptID == attemptID {
                activeDownloadAttemptID = nil
            }
        }
        let delegate = UpdateDownloadDelegate(destination: destination) { [weak self] value in
            guard let self, self.activeDownloadAttemptID == attemptID else { return }
            progress(value)
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                delegate.start(url: url, continuation: continuation)
            }
        } onCancel: {
            delegate.cancel()
        }
        try Task.checkCancellation()
    }

    // MARK: - Update Channel Resolution

    /// 根据用户选择的更新方式解析实际请求 URL（直连、内置加速代理或自定义加速代理）。
    public nonisolated static func resolveRequestURL(
        for githubURL: URL,
        config: UpdateConfig
    ) throws -> URL {
        guard GitHubProxy.isGitHubURL(githubURL) else {
            throw UpdateError("下载地址不是有效的 GitHub HTTPS 链接")
        }
        switch config.mode {
        case .direct:
            return githubURL
        case .builtIn91Kfc:
            guard let accelerated = GitHubProxy.acceleratedURL(
                for: githubURL,
                proxyOrigin: GitHubProxy.acceleratorOrigin
            ) else {
                throw UpdateError("无法生成加速代理地址（github.91kfc.vip）")
            }
            return accelerated
        case .builtInGhProxy:
            guard let accelerated = GitHubProxy.acceleratedURL(
                for: githubURL,
                proxyOrigin: GitHubProxy.ghProxyOrigin
            ) else {
                throw UpdateError("无法生成加速代理地址（gh-proxy.com）")
            }
            return accelerated
        case .custom:
            let trimmed = config.customProxyURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw UpdateError("请先填写自定义加速代理地址（例如 https://gh-proxy.com/）")
            }
            guard let accelerated = GitHubProxy.acceleratedURL(
                for: githubURL,
                proxyOrigin: trimmed
            ) else {
                throw UpdateError("自定义加速代理地址无效，请填写合法的 http(s) 代理前缀（例如 https://gh-proxy.com/）")
            }
            return accelerated
        }
    }

    // MARK: - Install

    private var installDestination: URL {
        let current = Bundle.main.bundleURL
        if current.path.hasPrefix("/Applications/") { return current }
        let installed = URL(fileURLWithPath: "/Applications/Sabeeer.app")
        if FileManager.default.fileExists(atPath: installed.path) { return installed }
        return current
    }

    private func installDownloadedUpdate(dmgURL: URL, tempDir: URL, release: SabeeerReleaseInfo) throws {
        let mountPoint = tempDir.appendingPathComponent("mnt", isDirectory: true)
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        try runProcess("/usr/bin/hdiutil", ["attach", "-nobrowse", "-quiet", "-readonly", "-mountpoint", mountPoint.path, dmgURL.path])

        var detached = false
        func detach() {
            guard !detached else { return }
            detached = true
            try? runProcess("/usr/bin/hdiutil", ["detach", mountPoint.path, "-quiet"])
        }
        defer { detach() }

        guard let sourceApp = Self.findAppBundle(in: mountPoint) else {
            throw UpdateError("安装包中未找到 Sabeeer.app")
        }
        let plistURL = sourceApp.appendingPathComponent("Contents/Info.plist")
        guard let info = NSDictionary(contentsOf: plistURL) else {
            throw UpdateError("无法读取安装包内的 Info.plist")
        }
        guard (info["CFBundleIdentifier"] as? String) == MacSaberConstants.appBundleID else {
            throw UpdateError("安装包内的 App 标识不正确")
        }
        let newVersion = (info["CFBundleShortVersionString"] as? String) ?? release.version
        guard Self.compareVersions(newVersion, release.version) >= 0 else {
            throw UpdateError("安装包版本（\(newVersion)）与发布版本（\(release.version)）不一致")
        }

        let stagingApp = tempDir.appendingPathComponent("Sabeeer.app")
        try runProcess("/usr/bin/ditto", [sourceApp.path, stagingApp.path])
        detach()

        try launchReplacement(stagingApp: stagingApp, destination: installDestination, tempDir: tempDir)
    }

    private static func findAppBundle(in directory: URL) -> URL? {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return nil }
        return items.first { $0.pathExtension.lowercased() == "app" }
    }

    private func launchReplacement(stagingApp: URL, destination: URL, tempDir: URL) throws {
        let pid = ProcessInfo.processInfo.processIdentifier
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("sabeeer-apply-update-\(UUID().uuidString).sh")
        let logURL = tempDir.appendingPathComponent("apply-update.log")
        let qDest = Self.shellQuote(destination.path)
        let qStage = Self.shellQuote(stagingApp.path)
        let qTmp = Self.shellQuote(tempDir.path)
        let qSelf = Self.shellQuote(scriptURL.path)
        let qLog = Self.shellQuote(logURL.path)

        let script = [
            "#!/bin/sh",
            "exec >> \(qLog) 2>&1",
            "echo \"=== Sabeeer update \(Date()) ===\"",
            "while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done",
            "sleep 0.3",
            "rm -rf \(qDest)",
            "/usr/bin/ditto \(qStage) \(qDest)",
            "/usr/bin/xattr -dr com.apple.quarantine \(qDest) >/dev/null 2>&1",
            "/usr/bin/open \(qDest)",
            "rm -rf \(qTmp)",
            "rm -f \(qSelf)",
            ""
        ].joined(separator: "\n")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let process = Process()
        let parentWritable = FileManager.default.isWritableFile(atPath: destination.deletingLastPathComponent().path)
        if parentWritable {
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = [scriptURL.path]
        } else {
            let command = "/bin/sh \(Self.shellQuote(scriptURL.path))"
            let appleScript = "do shell script \"\(Self.appleScriptEscape(command))\" with administrator privileges"
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", appleScript]
        }
        try process.run()
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func appleScriptEscape(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private func runProcess(_ executable: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = URL(fileURLWithPath: executable).lastPathComponent
            throw UpdateError(message.isEmpty ? "\(name) 执行失败" : message)
        }
    }
}

// MARK: - GitHub API Models

private struct GitHubRelease: Decodable {
    struct Asset: Decodable {
        let name: String
        let browserDownloadURL: URL
        let size: Int

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
            case size
        }
    }

    let tagName: String
    let name: String?
    let body: String?
    let htmlURL: URL
    let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case assets
    }
}

// MARK: - Download Delegate

private final class UpdateDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let onProgress: @MainActor (Double) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var moveError: Error?
    private var cancelled = false
    private var finished = false

    init(destination: URL, onProgress: @escaping @MainActor (Double) -> Void) {
        self.destination = destination
        self.onProgress = onProgress
    }

    func start(url: URL, continuation: CheckedContinuation<Void, Error>) {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 600
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        var request = URLRequest(url: url)
        let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.0.0"
        request.setValue("Sabeeer-\(version)", forHTTPHeaderField: "User-Agent")
        let task = session.downloadTask(with: request)

        lock.lock()
        if cancelled {
            lock.unlock()
            session.invalidateAndCancel()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.continuation = continuation
        self.session = session
        self.task = task
        task.resume()
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        if cancelled || finished {
            lock.unlock()
            return
        }
        cancelled = true
        let task = self.task
        lock.unlock()
        task?.cancel()
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        lock.lock()
        let canReport = !cancelled && !finished
        lock.unlock()
        guard canReport else { return }
        let value = min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
        let callback = onProgress
        Task { @MainActor in
            callback(value)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            moveError = UpdateError("下载失败（HTTP \(http.statusCode)）")
            return
        }
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            moveError = error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(.failure(error))
        } else if let moveError {
            finish(.failure(moveError))
        } else {
            finish(.success(()))
        }
    }

    private func finish(_ result: Result<Void, Error>) {
        lock.lock()
        guard let continuation else {
            lock.unlock()
            return
        }
        self.finished = true
        self.continuation = nil
        let session = self.session
        self.session = nil
        self.task = nil
        lock.unlock()
        session?.finishTasksAndInvalidate()
        continuation.resume(with: result)
    }
}
