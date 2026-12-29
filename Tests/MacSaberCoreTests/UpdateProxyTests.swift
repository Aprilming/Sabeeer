import Foundation
import MacSaberCore
import MacSaberShared
import Testing

struct UpdateProxyTests {
    private let sampleAPIURL = URL(string: "https://api.github.com/repos/Aprilming/Sabeeer/releases/latest")!
    private let sampleAssetURL = URL(string: "https://github.com/Aprilming/Sabeeer/releases/download/v1.0.31/Sabeeer-1.0.31-arm64.dmg")!

    @Test func normalizedProxyBaseAcceptsValidInputs() {
        #expect(
            GitHubProxy.normalizedProxyBase("https://gh-proxy.com/")?.absoluteString
                == "https://gh-proxy.com"
        )
        #expect(
            GitHubProxy.normalizedProxyBase("  https://gh-proxy.com///  ")?.absoluteString
                == "https://gh-proxy.com"
        )
        #expect(
            GitHubProxy.normalizedProxyBase("gh-proxy.com")?.absoluteString
                == "https://gh-proxy.com"
        )
        #expect(
            GitHubProxy.normalizedProxyBase("http://127.0.0.1:8080/gh/")?.absoluteString
                == "http://127.0.0.1:8080/gh"
        )
    }

    @Test func normalizedProxyBaseRejectsInvalidInputs() {
        #expect(GitHubProxy.normalizedProxyBase("") == nil)
        #expect(GitHubProxy.normalizedProxyBase("   ") == nil)
        #expect(GitHubProxy.normalizedProxyBase("ftp://proxy.example.com") == nil)
        #expect(GitHubProxy.normalizedProxyBase("https://user:pass@proxy.example.com") == nil)
        #expect(GitHubProxy.normalizedProxyBase("https://proxy.example.com?a=1") == nil)
        #expect(GitHubProxy.normalizedProxyBase("https://proxy.example.com#frag") == nil)
        #expect(GitHubProxy.normalizedProxyBase("https://github.com") == nil)
    }

    @Test func resolveRequestURLForAllModes() throws {
        let direct = try UpdateService.resolveRequestURL(
            for: sampleAssetURL,
            config: UpdateConfig(mode: .direct)
        )
        #expect(direct == sampleAssetURL)

        let kfc = try UpdateService.resolveRequestURL(
            for: sampleAPIURL,
            config: UpdateConfig(mode: .builtIn91Kfc)
        )
        #expect(
            kfc.absoluteString
                == "https://github.91kfc.vip/https://api.github.com/repos/Aprilming/Sabeeer/releases/latest"
        )

        let ghProxy = try UpdateService.resolveRequestURL(
            for: sampleAssetURL,
            config: UpdateConfig(mode: .builtInGhProxy)
        )
        #expect(
            ghProxy.absoluteString
                == "https://gh-proxy.com/https://github.com/Aprilming/Sabeeer/releases/download/v1.0.31/Sabeeer-1.0.31-arm64.dmg"
        )

        let custom = try UpdateService.resolveRequestURL(
            for: sampleAssetURL,
            config: UpdateConfig(mode: .custom, customProxyURL: "https://mirror.example.com/proxy/")
        )
        #expect(
            custom.absoluteString
                == "https://mirror.example.com/proxy/https://github.com/Aprilming/Sabeeer/releases/download/v1.0.31/Sabeeer-1.0.31-arm64.dmg"
        )
    }

    @Test func resolveRequestURLRejectsInvalidCustomProxyAndNonGitHubURL() {
        #expect(throws: UpdateError.self) {
            try UpdateService.resolveRequestURL(
                for: sampleAssetURL,
                config: UpdateConfig(mode: .custom, customProxyURL: "")
            )
        }
        #expect(throws: UpdateError.self) {
            try UpdateService.resolveRequestURL(
                for: sampleAssetURL,
                config: UpdateConfig(mode: .custom, customProxyURL: "ftp://bad.example.com")
            )
        }
        let nonGitHub = URL(string: "https://example.com/file.dmg")!
        #expect(throws: UpdateError.self) {
            try UpdateService.resolveRequestURL(
                for: nonGitHub,
                config: UpdateConfig(mode: .direct)
            )
        }
    }

    @Test func appConfigDecodesLegacyJSONWithoutUpdateField() throws {
        let legacyJSON = Data("{\"launchAtLogin\":true}".utf8)
        let decoded = try JSONDecoder().decode(AppConfig.self, from: legacyJSON)
        #expect(decoded.launchAtLogin == true)
        #expect(decoded.update == UpdateConfig(
            mode: .builtIn91Kfc,
            customProxyURL: "",
            checkInterval: .daily,
            autoInstall: true
        ))
    }

    @Test func updateConfigDecodesLegacyJSONWithoutIntervalOrAutoInstall() throws {
        let legacyUpdateJSON = Data("{\"mode\":\"direct\",\"customProxyURL\":\"\"}".utf8)
        let decoded = try JSONDecoder().decode(UpdateConfig.self, from: legacyUpdateJSON)
        #expect(decoded.mode == .direct)
        #expect(decoded.checkInterval == .daily)
        #expect(decoded.autoInstall == true)
    }

    @Test func updateConfigRoundTrip() throws {
        let original = UpdateConfig(
            mode: .custom,
            customProxyURL: "https://my-proxy.example.com/",
            checkInterval: .weekly,
            autoInstall: false
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(UpdateConfig.self, from: data)
        #expect(decoded == original)
    }

    @Test func scheduledCheckPolicyRespectsIntervalAndCustomProxy() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let dailyConfig = UpdateConfig(mode: .builtIn91Kfc, checkInterval: .daily)
        #expect(UpdateService.shouldRunScheduledCheck(config: dailyConfig, lastCheckAt: nil, now: now) == true)
        #expect(UpdateService.shouldRunScheduledCheck(
            config: dailyConfig,
            lastCheckAt: now.addingTimeInterval(-23 * 3600),
            now: now
        ) == false)
        #expect(UpdateService.shouldRunScheduledCheck(
            config: dailyConfig,
            lastCheckAt: now.addingTimeInterval(-24 * 3600),
            now: now
        ) == true)

        let weeklyConfig = UpdateConfig(mode: .direct, checkInterval: .weekly)
        #expect(UpdateService.shouldRunScheduledCheck(
            config: weeklyConfig,
            lastCheckAt: now.addingTimeInterval(-3 * 24 * 3600),
            now: now
        ) == false)
        #expect(UpdateService.shouldRunScheduledCheck(
            config: weeklyConfig,
            lastCheckAt: now.addingTimeInterval(-7 * 24 * 3600),
            now: now
        ) == true)

        let manualConfig = UpdateConfig(mode: .direct, checkInterval: .manual)
        #expect(UpdateService.shouldRunScheduledCheck(config: manualConfig, lastCheckAt: nil, now: now) == false)

        let invalidCustomConfig = UpdateConfig(mode: .custom, customProxyURL: "", checkInterval: .daily)
        #expect(UpdateService.shouldRunScheduledCheck(config: invalidCustomConfig, lastCheckAt: nil, now: now) == false)
    }

    @Test func autoInstallPromptPolicyRespectsSourceToggleAndDismissedVersion() {
        #expect(UpdateService.shouldPromptAutoInstall(
            source: .scheduled,
            autoInstallEnabled: true,
            releaseVersion: "1.0.33",
            dismissedVersion: nil
        ) == true)

        #expect(UpdateService.shouldPromptAutoInstall(
            source: .scheduled,
            autoInstallEnabled: false,
            releaseVersion: "1.0.33",
            dismissedVersion: nil
        ) == false)

        #expect(UpdateService.shouldPromptAutoInstall(
            source: .manual,
            autoInstallEnabled: true,
            releaseVersion: "1.0.33",
            dismissedVersion: nil
        ) == false)

        #expect(UpdateService.shouldPromptAutoInstall(
            source: .scheduled,
            autoInstallEnabled: true,
            releaseVersion: "1.0.33",
            dismissedVersion: "1.0.33"
        ) == false)

        #expect(UpdateService.shouldPromptAutoInstall(
            source: .scheduled,
            autoInstallEnabled: true,
            releaseVersion: "1.0.34",
            dismissedVersion: "1.0.33"
        ) == true)

        #expect(UpdateService.autoInstallCountdownSeconds == 5)
    }
}
