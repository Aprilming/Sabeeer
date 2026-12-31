import Foundation
import ModuleBattery
import Testing

struct BatteryAppEnergyTests {
    @Test func outermostAppBundlePathGroupsNestedHelpers() {
        let helperPath = "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/130/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)"
        #expect(
            BatteryAppEnergyClassifier.outermostAppBundlePath(for: helperPath)
                == "/Applications/Google Chrome.app"
        )

        let directPath = "/Applications/Telegram.app/Contents/MacOS/Telegram"
        #expect(
            BatteryAppEnergyClassifier.outermostAppBundlePath(for: directPath)
                == "/Applications/Telegram.app"
        )

        #expect(BatteryAppEnergyClassifier.outermostAppBundlePath(for: "/opt/homebrew/bin/node") == nil)
    }

    @Test func classifyFiltersSystemDaemonsAndGroupsUserApps() {
        let runningNames = [
            "/Applications/WeChat.app": "微信",
            "/System/Library/CoreServices/Finder.app": "访达",
        ]

        let wechatHelper = BatteryAppEnergyClassifier.classify(
            executablePath: "/Applications/WeChat.app/Contents/MacOS/WeChatAppEx",
            runningAppNameByBundlePath: runningNames
        )
        #expect(wechatHelper?.id == "app:/Applications/WeChat.app")
        #expect(wechatHelper?.displayName == "微信")

        let finder = BatteryAppEnergyClassifier.classify(
            executablePath: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder",
            runningAppNameByBundlePath: runningNames
        )
        #expect(finder?.displayName == "访达")

        // System XPC / private framework helpers should be excluded
        #expect(
            BatteryAppEnergyClassifier.classify(
                executablePath: "/System/Library/Frameworks/VideoToolbox.framework/Versions/A/XPCServices/VTDecoderXPCService.xpc/Contents/MacOS/VTDecoderXPCService",
                runningAppNameByBundlePath: runningNames
            ) == nil
        )
        #expect(
            BatteryAppEnergyClassifier.classify(
                executablePath: "/usr/libexec/cfprefsd",
                runningAppNameByBundlePath: runningNames
            ) == nil
        )

        // User CLI binaries should be kept
        let node = BatteryAppEnergyClassifier.classify(
            executablePath: "/opt/homebrew/bin/node",
            runningAppNameByBundlePath: runningNames
        )
        #expect(node?.id == "bin:node")
        #expect(node?.displayName == "node")
        #expect(node?.bundlePath == nil)
    }

    @Test func powerAndEnergyFormatting() {
        #expect(AppEnergyUsage.formatPower(watts: 0.001) == "0 mW")
        #expect(AppEnergyUsage.formatPower(watts: 0.256) == "256 mW")
        #expect(AppEnergyUsage.formatPower(watts: 2.345) == "2.35 W")

        #expect(AppEnergyUsage.formatEnergy(milliwattHours: 0.4) == "<1 mWh")
        #expect(AppEnergyUsage.formatEnergy(milliwattHours: 404.2) == "404 mWh")
        #expect(AppEnergyUsage.formatEnergy(milliwattHours: 1450.0) == "1.45 Wh")

        #expect(AppEnergyUsage.formatMemory(bytes: 512 * 1024) == "512 KB")
        #expect(AppEnergyUsage.formatMemory(bytes: 256 * 1024 * 1024) == "256 MB")
        #expect(AppEnergyUsage.formatMemory(bytes: 2 * 1024 * 1024 * 1024) == "2.00 GB")

        #expect(AppEnergyUsage.formatWakeups(0.2) == "0 次/秒")
        #expect(AppEnergyUsage.formatWakeups(42.4) == "42 次/秒")
        #expect(AppEnergyUsage.formatWakeups(1500.0) == "1.5k 次/秒")
    }

    @Test func fallbackEnergyImpactCalculation() {
        let score = BatteryAppEnergyClassifier.fallbackEnergyImpact(
            cpuSeconds: 2.0,
            idleWakeups: 100.0,
            intervalSeconds: 10.0
        )
        // 20% CPU + (10 wakeups/s * 0.02 = 0.2) = 20.2
        #expect(abs(score - 20.2) < 0.001)
    }
}
