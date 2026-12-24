import Foundation
import MacSaberShared
import Testing

struct LaunchpadDockConfigTests {
    @Test func defaultShowInDockIsFalse() {
        let config = LaunchpadConfig()
        #expect(config.showInDock == false)
        #expect(config.showInMenuBar == false)
        #expect(config.enabled == true)
    }

    @Test func roundTripPersistsShowInDock() throws {
        var config = LaunchpadConfig()
        config.showInDock = true
        config.showInMenuBar = true

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(LaunchpadConfig.self, from: data)

        #expect(decoded.showInDock == true)
        #expect(decoded.showInMenuBar == true)
        #expect(decoded == config)
    }

    @Test func legacyConfigWithoutShowInDockDefaultsToFalse() throws {
        var config = LaunchpadConfig()
        config.showInDock = true
        config.showInMenuBar = true
        config.rows = 4

        let data = try JSONEncoder().encode(config)
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["showInDock"] as? Bool == true)
        json.removeValue(forKey: "showInDock")

        let legacyData = try JSONSerialization.data(withJSONObject: json)
        let decoded = try JSONDecoder().decode(LaunchpadConfig.self, from: legacyData)

        #expect(decoded.showInDock == false)
        #expect(decoded.showInMenuBar == true)
        #expect(decoded.rows == 4)
        #expect(decoded == LaunchpadConfig(showInMenuBar: true, rows: 4))
    }

    @Test func decodingEmptyJSONUsesDefaults() throws {
        let decoded = try JSONDecoder().decode(LaunchpadConfig.self, from: Data("{}".utf8))
        #expect(decoded == LaunchpadConfig())
        #expect(decoded.showInDock == false)
    }

    @Test func appConfigLegacyDecodingDefaultsShowInDock() throws {
        var appConfig = AppConfig()
        appConfig.launchpad.showInDock = true
        appConfig.launchpad.showInMenuBar = true

        let data = try JSONEncoder().encode(appConfig)
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var launchpadJSON = try #require(json["launchpad"] as? [String: Any])
        launchpadJSON.removeValue(forKey: "showInDock")
        json["launchpad"] = launchpadJSON

        let legacyData = try JSONSerialization.data(withJSONObject: json)
        let legacy = try JSONDecoder().decode(AppConfig.self, from: legacyData)

        #expect(legacy.launchpad.showInDock == false)
        #expect(legacy.launchpad.showInMenuBar == true)
        #expect(legacy.launchpad == LaunchpadConfig(showInMenuBar: true))
    }
}
