import Foundation

public enum MacSaberConstants {
    public static let appName = "Sabeeer"
    public static let appBundleID = "com.ming.sabeeer"
    public static let finderSyncBundleID = "com.ming.sabeeer.findersync"
    public static let launchpadHelperBundleID = "com.ming.sabeeer.launchpad"
    public static let launchpadHelperAppName = "SabeeerLaunchpad.app"
    public static let launchpadHelperDisplayName = "经典启动台"
    public static let batteryHelperLabel = "com.ming.sabeeer.batteryhelper"
    public static let batteryHelperSocketPath = "/var/run/com.ming.sabeeer.batteryhelper.sock"
    public static let batteryHelperInstallPath = "/Library/PrivilegedHelperTools/com.ming.sabeeer.batteryhelper"
    public static let batteryHelperPlistPath = "/Library/LaunchDaemons/com.ming.sabeeer.batteryhelper.plist"
    public static let urlScheme = "sabeeer"

    public static let githubRepoSlug = "Aprilming/Sabeeer"
    public static let githubRepoDisplayURL = "https://github.com/Aprilming/Sabeeer"
    public static let githubRepoURL = URL(string: "https://github.com/Aprilming/Sabeeer")!
    public static let githubLatestReleaseAPI = URL(string: "https://api.github.com/repos/Aprilming/Sabeeer/releases/latest")!
    public static let githubReleasesPageURL = URL(string: "https://github.com/Aprilming/Sabeeer/releases")!

    public static let executeActionNotification = Notification.Name("com.ming.sabeeer.executeAction")
    public static let configDidChangeNotification = Notification.Name("com.ming.sabeeer.configDidChange")
    public static let requestConfigNotification = Notification.Name("com.ming.sabeeer.requestConfig")
    public static let clipboardStateDidChangeNotification = Notification.Name("com.ming.sabeeer.clipboardStateDidChange")
    public static let launchpadToggleNotification = Notification.Name("com.ming.sabeeer.launchpad.toggle")
    public static let launchpadOpenNotification = Notification.Name("com.ming.sabeeer.launchpad.open")

    public static var appSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent(appName, isDirectory: true)
    }

    public static var configFileURL: URL {
        appSupportDirectory.appendingPathComponent("config.json")
    }

    public static var templatesDirectory: URL {
        appSupportDirectory.appendingPathComponent("Templates", isDirectory: true)
    }

    public static var clipboardDirectory: URL {
        appSupportDirectory.appendingPathComponent("Clipboard", isDirectory: true)
    }

    public static var clipboardImagesDirectory: URL {
        clipboardDirectory.appendingPathComponent("Images", isDirectory: true)
    }

    public static var clipboardHistoryFileURL: URL {
        clipboardDirectory.appendingPathComponent("history.json")
    }

    public static var screenshotsDirectory: URL {
        appSupportDirectory.appendingPathComponent("Screenshots", isDirectory: true)
    }

    public static var screenshotsHistoryFileURL: URL {
        screenshotsDirectory.appendingPathComponent("history.json")
    }

    public static var launchpadDirectory: URL {
        appSupportDirectory.appendingPathComponent("Launchpad", isDirectory: true)
    }

    public static var launchpadLayoutsFileURL: URL {
        launchpadDirectory.appendingPathComponent("layouts.json")
    }

    public static var launchpadWeatherCacheFileURL: URL {
        launchpadDirectory.appendingPathComponent("weather_cache.json")
    }

    public static var launchpadAgyQuotaCacheFileURL: URL {
        launchpadDirectory.appendingPathComponent("agy_quota_cache.json")
    }

    public static var launchpadCodexQuotaCacheFileURL: URL {
        launchpadDirectory.appendingPathComponent("codex_quota_cache.json")
    }

    public static var launchpadClaudeQuotaCacheFileURL: URL {
        launchpadDirectory.appendingPathComponent("claude_quota_cache.json")
    }

    public static var aiQuotaDirectory: URL {
        appSupportDirectory.appendingPathComponent("AIQuota", isDirectory: true)
    }

    public static var aiQuotaCacheFileURL: URL {
        aiQuotaDirectory.appendingPathComponent("quota_cache.json")
    }
}
