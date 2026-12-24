import Foundation
import MacSaberShared

// MARK: - Errors

public enum LaunchpadDockIconError: Error, LocalizedError, Equatable {
    /// The embedded `SabeeerLaunchpad.app` helper could not be resolved (e.g. running via `swift run` without an `.app` bundle).
    case helperAppNotFound
    /// Writing `com.apple.dock` `persistent-apps` failed.
    case dockPreferencesWriteFailed

    public var errorDescription: String? {
        switch self {
        case .helperAppNotFound:
            return "未找到内嵌的启动台 Helper（开发模式下直接运行可执行文件时不可用，请使用打包后的 Sabeeer.app）。"
        case .dockPreferencesWriteFailed:
            return "写入程序坞（Dock）配置失败，请稍后重试。"
        }
    }
}

// MARK: - Dock preferences backend

/// Abstraction over `com.apple.dock` `persistent-apps` so the service can be unit-tested
/// without ever touching the real Dock preferences of the current user.
public protocol DockPreferencesAccessing: AnyObject {
    func readPersistentAppTiles() -> [[String: Any]]
    /// Writes the tiles back; returns `false` if the preferences domain could not be synchronized.
    func writePersistentAppTiles(_ tiles: [[String: Any]]) -> Bool
    /// Asks the Dock to reload its configuration (`killall Dock`).
    func reloadDock()
}

public final class SystemDockPreferencesAccess: DockPreferencesAccessing {
    public static let dockBundleID = "com.apple.dock"
    public static let persistentAppsKey = "persistent-apps"

    private let domain: CFString
    private let key: CFString

    public init(bundleID: String = SystemDockPreferencesAccess.dockBundleID) {
        self.domain = bundleID as CFString
        self.key = Self.persistentAppsKey as CFString
    }

    public func readPersistentAppTiles() -> [[String: Any]] {
        guard let value = CFPreferencesCopyAppValue(key, domain) else { return [] }
        if let typed = value as? [[String: Any]] {
            return typed
        }
        if let array = value as? [Any] {
            return array.compactMap { $0 as? [String: Any] }
        }
        return []
    }

    public func writePersistentAppTiles(_ tiles: [[String: Any]]) -> Bool {
        CFPreferencesSetAppValue(key, tiles as CFArray, domain)
        return CFPreferencesAppSynchronize(domain)
    }

    public func reloadDock() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        process.arguments = ["Dock"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            // Best effort: a failed reload only means the Dock refreshes on its next cycle.
        }
    }
}

// MARK: - Launchpad Dock icon service

/// Manages the standalone classic Launchpad icon inside the macOS Dock by editing
/// `com.apple.dock`'s `persistent-apps` array through `CFPreferences`.
///
/// All reads/writes are serialized on a private queue. The Dock is only restarted
/// (`killall Dock`) when an actual change was written.
public final class LaunchpadDockIconService {
    public static let shared = LaunchpadDockIconService()

    public static let helperAppRelativePath = "Contents/Helpers/\(MacSaberConstants.launchpadHelperAppName)"
    public static let dockTileType = "file-tile"
    public static let dockFileTypeApp: NSNumber = 41
    public static let dockURLStringTypeFileURL: NSNumber = 15

    private let preferences: DockPreferencesAccessing
    private let helperBundleID: String
    private let helperAppURLProvider: () -> URL?
    private let queue: DispatchQueue

    public init(
        preferences: DockPreferencesAccessing = SystemDockPreferencesAccess(),
        helperBundleID: String = MacSaberConstants.launchpadHelperBundleID,
        helperAppURLProvider: @escaping () -> URL? = LaunchpadDockIconService.defaultHelperAppURL
    ) {
        self.preferences = preferences
        self.helperBundleID = helperBundleID
        self.helperAppURLProvider = helperAppURLProvider
        self.queue = DispatchQueue(label: "com.ming.sabeeer.launchpad.dock-icon", qos: .userInitiated)
    }

    // MARK: Helper app resolution

    /// Default helper location: `<host>.app/Contents/Helpers/SabeeerLaunchpad.app`.
    /// Returns `nil` when not running from an `.app` bundle (e.g. `swift run`) or the helper is missing.
    public static func defaultHelperAppURL() -> URL? {
        helperAppURL(inHostBundle: Bundle.main.bundleURL)
    }

    public static func helperAppURL(inHostBundle hostBundleURL: URL) -> URL? {
        guard hostBundleURL.pathExtension.lowercased() == "app" else { return nil }
        let helperURL = hostBundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Helpers", isDirectory: true)
            .appendingPathComponent(MacSaberConstants.launchpadHelperAppName, isDirectory: true)
        guard FileManager.default.fileExists(atPath: helperURL.path) else { return nil }
        return helperURL
    }

    /// Resolved helper app URL for the current host bundle, or `nil` outside a packaged app.
    public var helperAppURL: URL? {
        helperAppURLProvider()
    }

    public var isHelperAvailable: Bool {
        helperAppURLProvider() != nil
    }

    // MARK: Public API

    /// Returns `true` when a Launchpad helper tile exists in `com.apple.dock` `persistent-apps`
    /// (matched by bundle identifier or by the `SabeeerLaunchpad.app` path suffix).
    public func isInstalledInDock() -> Bool {
        queue.sync { isInstalledLocked() }
    }

    /// Installs or removes the Launchpad helper tile. Deduplicates existing entries, updates a
    /// stale path in place (preserving Dock order), and restarts the Dock only when something changed.
    public func setInstalled(_ installed: Bool) -> Result<Void, LaunchpadDockIconError> {
        queue.sync { setInstalledLocked(installed) }
    }

    /// Startup / settings self-healing.
    ///
    /// - When `desired == true` and the user manually dragged the icon out of the Dock, returns
    ///   `false` without re-adding it so the caller can silently sync `showInDock = false`.
    /// - When `desired == true` and a stale entry exists (app moved / updated), updates the URL
    ///   in place, removes stale `book` bookmark data, deduplicates and restarts the Dock.
    /// - When `desired == false`, removes any residual Launchpad tile and returns `false`.
    ///
    /// - Returns: whether the Dock icon is installed (and should stay enabled) after reconciliation.
    @discardableResult
    public func reconcileOnLaunch(desired: Bool) -> Bool {
        queue.sync {
            if !desired {
                if isInstalledLocked() {
                    _ = setInstalledLocked(false)
                }
                return false
            }
            // Respect a manual removal by the user: never force the icon back on launch.
            guard isInstalledLocked() else { return false }
            // Normalize duplicates and refresh a stale path while keeping the user's Dock position.
            _ = setInstalledLocked(true)
            return true
        }
    }

    // MARK: Locked implementation (must run on `queue`)

    private func isInstalledLocked() -> Bool {
        let tiles = preferences.readPersistentAppTiles()
        return tiles.contains { Self.isLaunchpadTile($0, helperBundleID: helperBundleID) }
    }

    private func setInstalledLocked(_ installed: Bool) -> Result<Void, LaunchpadDockIconError> {
        let tiles = preferences.readPersistentAppTiles()
        let matchIndices = tiles.indices.filter {
            Self.isLaunchpadTile(tiles[$0], helperBundleID: helperBundleID)
        }

        if !installed {
            guard !matchIndices.isEmpty else { return .success(()) }
            var updated = tiles
            for idx in matchIndices.reversed() {
                updated.remove(at: idx)
            }
            return commitChange(from: tiles, to: updated)
        }

        guard let helperURL = helperAppURLProvider() else {
            return .failure(.helperAppNotFound)
        }

        var updated = tiles
        if let firstIndex = matchIndices.first {
            var tile = tiles[firstIndex]
            if !Self.tile(tile, matchesHelperPath: helperURL) {
                tile = Self.tileByUpdatingPath(
                    tile,
                    helperURL: helperURL,
                    bundleID: helperBundleID,
                    fallbackLabel: MacSaberConstants.launchpadHelperDisplayName
                )
                updated[firstIndex] = tile
            }
            // Deduplicate: keep only the first matched tile to preserve the user's Dock position.
            for idx in matchIndices.dropFirst().reversed() {
                updated.remove(at: idx)
            }
        } else {
            updated.append(
                Self.makeFileTile(
                    helperURL: helperURL,
                    bundleID: helperBundleID,
                    label: MacSaberConstants.launchpadHelperDisplayName,
                    existingTiles: tiles
                )
            )
        }

        return commitChange(from: tiles, to: updated)
    }

    private func commitChange(
        from original: [[String: Any]],
        to updated: [[String: Any]]
    ) -> Result<Void, LaunchpadDockIconError> {
        if (original as NSArray).isEqual(updated as NSArray) {
            return .success(())
        }
        guard preferences.writePersistentAppTiles(updated) else {
            return .failure(.dockPreferencesWriteFailed)
        }
        preferences.reloadDock()
        return .success(())
    }

    // MARK: Pure tile helpers (testable)

    public static func isLaunchpadTile(_ tile: [String: Any], helperBundleID: String) -> Bool {
        if let bundleID = tileBundleIdentifier(tile), bundleID == helperBundleID {
            return true
        }
        if let url = tileFileURL(tile),
           url.lastPathComponent.lowercased() == MacSaberConstants.launchpadHelperAppName.lowercased() {
            return true
        }
        return false
    }

    public static func tileBundleIdentifier(_ tile: [String: Any]) -> String? {
        (tile["tile-data"] as? [String: Any])?["bundle-identifier"] as? String
    }

    public static func tileFileURLString(_ tile: [String: Any]) -> String? {
        guard let tileData = tile["tile-data"] as? [String: Any],
              let fileData = tileData["file-data"] as? [String: Any]
        else { return nil }
        return fileData["_CFURLString"] as? String
    }

    public static func tileFileURL(_ tile: [String: Any]) -> URL? {
        guard let raw = tileFileURLString(tile)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty
        else { return nil }
        if let url = URL(string: raw), url.isFileURL {
            return url
        }
        return URL(fileURLWithPath: raw)
    }

    public static func tile(_ tile: [String: Any], matchesHelperPath helperURL: URL) -> Bool {
        guard let existingURL = tileFileURL(tile) else { return false }
        return normalizedPath(existingURL) == normalizedPath(helperURL)
    }

    public static func fileURLString(for appURL: URL) -> String {
        let directoryURL = URL(fileURLWithPath: appURL.path, isDirectory: true)
        var string = directoryURL.absoluteString
        if !string.hasSuffix("/") {
            string += "/"
        }
        return string
    }

    public static func normalizedPath(_ url: URL) -> String {
        var path = url.standardizedFileURL.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    public static func makeFileTile(
        helperURL: URL,
        bundleID: String,
        label: String,
        existingTiles: [[String: Any]] = []
    ) -> [String: Any] {
        let existingGUIDs = Set(existingTiles.compactMap { ($0["GUID"] as? NSNumber)?.intValue })
        var guid = Int.random(in: 100_000_000...2_100_000_000)
        for _ in 0..<16 where existingGUIDs.contains(guid) {
            guid = Int.random(in: 100_000_000...2_100_000_000)
        }

        let fileData: [String: Any] = [
            "_CFURLString": fileURLString(for: helperURL),
            "_CFURLStringType": dockURLStringTypeFileURL,
        ]
        let tileData: [String: Any] = [
            "bundle-identifier": bundleID,
            "dock-extra": NSNumber(value: 0),
            "file-data": fileData,
            "file-label": label,
            "file-type": dockFileTypeApp,
            "is-beta": NSNumber(value: 0),
        ]
        return [
            "GUID": NSNumber(value: guid),
            "tile-data": tileData,
            "tile-type": dockTileType,
        ]
    }

    public static func tileByUpdatingPath(
        _ tile: [String: Any],
        helperURL: URL,
        bundleID: String,
        fallbackLabel: String
    ) -> [String: Any] {
        var updated = tile
        var tileData = (updated["tile-data"] as? [String: Any]) ?? [:]
        tileData["bundle-identifier"] = bundleID
        let fileData: [String: Any] = [
            "_CFURLString": fileURLString(for: helperURL),
            "_CFURLStringType": dockURLStringTypeFileURL,
        ]
        tileData["file-data"] = fileData
        // Stale bookmark would keep pointing at the old location, so drop it and let Dock rebuild it.
        tileData.removeValue(forKey: "book")
        let existingLabel = (tileData["file-label"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if existingLabel.isEmpty {
            tileData["file-label"] = fallbackLabel
        }
        updated["tile-data"] = tileData
        updated["tile-type"] = dockTileType
        return updated
    }
}
