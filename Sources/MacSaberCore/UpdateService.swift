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

    public enum Phase: Equatable {
        case idle
        case checking
        case upToDate(latest: String)
        case available(SabeeerReleaseInfo)
        case downloading(progress: Double)
        case installing
        case failed(String)
    }

    @Published public private(set) var phase: Phase = .idle

    private var hasAttemptedAutoCheck = false
    private var activeDownload: UpdateDownloadDelegate?

    private init() {}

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

    public func checkIfNeeded() async {
        guard !hasAttemptedAutoCheck else { return }
        hasAttemptedAutoCheck = true
        await checkForUpdates()
    }

    public func checkForUpdates() async {
        guard !isBusy else { return }
        phase = .checking
        hasAttemptedAutoCheck = true
        do {
            let release = try await fetchLatestRelease()
            if Self.compareVersions(release.version, currentVersion) > 0 {
                phase = .available(release)
            } else {
                phase = .upToDate(latest: release.version)
            }
        } catch {
            phase = .failed("检查更新失败：\(error.localizedDescription)")
        }
    }

    public func downloadAndInstall() async {
        guard case .available(let release) = phase else { return }
        phase = .downloading(progress: 0)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SabeeerUpdate-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            let dmgURL = tempDir.appendingPathComponent(release.assetName)
            try await download(from: release.assetURL, to: dmgURL) { [weak self] progress in
                self?.phase = .downloading(progress: progress)
            }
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

    // MARK: - GitHub Release

    private func fetchLatestRelease() async throws -> SabeeerReleaseInfo {
        var request = URLRequest(url: MacSaberConstants.githubLatestReleaseAPI)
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
        let delegate = UpdateDownloadDelegate(destination: destination, onProgress: progress)
        activeDownload = delegate
        defer { activeDownload = nil }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            delegate.start(url: url, continuation: continuation)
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

private final class UpdateDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    private let destination: URL
    private let onProgress: @MainActor (Double) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var session: URLSession?
    private var moveError: Error?

    init(destination: URL, onProgress: @escaping @MainActor (Double) -> Void) {
        self.destination = destination
        self.onProgress = onProgress
    }

    func start(url: URL, continuation: CheckedContinuation<Void, Error>) {
        self.continuation = continuation
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 600
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        self.session = session
        var request = URLRequest(url: url)
        let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.0.0"
        request.setValue("Sabeeer-\(version)", forHTTPHeaderField: "User-Agent")
        session.downloadTask(with: request).resume()
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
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
        guard let continuation else { return }
        self.continuation = nil
        session?.finishTasksAndInvalidate()
        session = nil
        continuation.resume(with: result)
    }
}
