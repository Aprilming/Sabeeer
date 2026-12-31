// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Sabeeer",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "Sabeeer", targets: ["MacSaberApp"]),
        .executable(name: "SabeeerBatteryHelper", targets: ["SabeeerBatteryHelper"]),
        .executable(name: "SabeeerLaunchpadHelper", targets: ["SabeeerLaunchpadHelper"]),
        .library(name: "MacSaberShared", targets: ["MacSaberShared"]),
        .library(name: "MacSaberCore", targets: ["MacSaberCore"]),
        .library(name: "ModuleQuickShelf", targets: ["ModuleQuickShelf"]),
        .library(name: "ModuleSuperRightClick", targets: ["ModuleSuperRightClick"]),
        .library(name: "ModuleClipboard", targets: ["ModuleClipboard"]),
        .library(name: "ModuleMenuBar", targets: ["ModuleMenuBar"]),
        .library(name: "ModuleScreenshot", targets: ["ModuleScreenshot"]),
        .library(name: "ModuleBattery", targets: ["ModuleBattery"]),
        .library(name: "ModuleFanControl", targets: ["ModuleFanControl"]),
        .library(name: "ModuleLaunchpad", targets: ["ModuleLaunchpad"]),
        .library(name: "ModuleMenuBarCalendar", targets: ["ModuleMenuBarCalendar"]),
        .library(name: "ModuleAIQuota", targets: ["ModuleAIQuota"]),
        .library(name: "ModuleDisplayControl", targets: ["ModuleDisplayControl"]),
    ],
    targets: [
        .target(
            name: "MacSaberShared",
            dependencies: [],
            path: "Sources/MacSaberShared"
        ),
        .target(
            name: "MacSaberCore",
            dependencies: ["MacSaberShared"],
            path: "Sources/MacSaberCore"
        ),
        .target(
            name: "ModuleQuickShelf",
            dependencies: ["MacSaberShared", "MacSaberCore"],
            path: "Sources/ModuleQuickShelf"
        ),
        .target(
            name: "ModuleSuperRightClick",
            dependencies: ["MacSaberShared", "MacSaberCore"],
            path: "Sources/ModuleSuperRightClick"
        ),
        .target(
            name: "ModuleClipboard",
            dependencies: ["MacSaberShared", "MacSaberCore"],
            path: "Sources/ModuleClipboard"
        ),
        .target(
            name: "ModuleMenuBar",
            dependencies: ["MacSaberShared", "MacSaberCore"],
            path: "Sources/ModuleMenuBar"
        ),
        .target(
            name: "ModuleScreenshot",
            dependencies: ["MacSaberShared", "MacSaberCore"],
            path: "Sources/ModuleScreenshot"
        ),
        .target(
            name: "ModuleBattery",
            dependencies: ["MacSaberShared", "MacSaberCore"],
            path: "Sources/ModuleBattery"
        ),
        .target(
            name: "ModuleFanControl",
            dependencies: ["MacSaberShared", "MacSaberCore"],
            path: "Sources/ModuleFanControl"
        ),
        .target(
            name: "ModuleLaunchpad",
            dependencies: ["MacSaberShared", "MacSaberCore", "ModuleAIQuota"],
            path: "Sources/ModuleLaunchpad"
        ),
        .target(
            name: "ModuleMenuBarCalendar",
            dependencies: ["MacSaberShared", "MacSaberCore"],
            path: "Sources/ModuleMenuBarCalendar"
        ),
        .target(
            name: "ModuleAIQuota",
            dependencies: ["MacSaberShared", "MacSaberCore"],
            path: "Sources/ModuleAIQuota"
        ),
        .target(
            name: "ModuleDisplayControl",
            dependencies: ["MacSaberShared", "MacSaberCore"],
            path: "Sources/ModuleDisplayControl"
        ),
        .executableTarget(
            name: "SabeeerBatteryHelper",
            dependencies: [],
            path: "Sources/SabeeerBatteryHelper"
        ),
        .executableTarget(
            name: "SabeeerLaunchpadHelper",
            dependencies: ["MacSaberShared"],
            path: "Sources/SabeeerLaunchpadHelper"
        ),
        .executableTarget(
            name: "MacSaberApp",
            dependencies: [
                "MacSaberShared",
                "MacSaberCore",
                "ModuleQuickShelf",
                "ModuleSuperRightClick",
                "ModuleClipboard",
                "ModuleMenuBar",
                "ModuleScreenshot",
                "ModuleBattery",
                "ModuleFanControl",
                "ModuleLaunchpad",
                "ModuleMenuBarCalendar",
                "ModuleAIQuota",
                "ModuleDisplayControl",
            ],
            path: "Sources/MacSaberApp"
        ),
        .testTarget(
            name: "ModuleMenuBarCalendarTests",
            dependencies: ["ModuleMenuBarCalendar", "MacSaberShared", "MacSaberCore"],
            path: "Tests/ModuleMenuBarCalendarTests"
        ),
        .testTarget(
            name: "ModuleAIQuotaTests",
            dependencies: ["ModuleAIQuota", "MacSaberShared", "MacSaberCore"],
            path: "Tests/ModuleAIQuotaTests"
        ),
        .testTarget(
            name: "ModuleScreenshotTests",
            dependencies: ["ModuleScreenshot", "MacSaberShared", "MacSaberCore"],
            path: "Tests/ModuleScreenshotTests"
        ),
        .testTarget(
            name: "ModuleMenuBarTests",
            dependencies: ["ModuleMenuBar", "MacSaberShared", "MacSaberCore"],
            path: "Tests/ModuleMenuBarTests"
        ),
        .testTarget(
            name: "ModuleLaunchpadTests",
            dependencies: ["ModuleLaunchpad", "MacSaberShared", "MacSaberCore"],
            path: "Tests/ModuleLaunchpadTests"
        ),
        .testTarget(
            name: "ModuleDisplayControlTests",
            dependencies: ["ModuleDisplayControl", "MacSaberShared", "MacSaberCore"],
            path: "Tests/ModuleDisplayControlTests"
        ),
        .testTarget(
            name: "MacSaberCoreTests",
            dependencies: ["MacSaberShared", "MacSaberCore"],
            path: "Tests/MacSaberCoreTests"
        ),
        .testTarget(
            name: "ModuleFanControlTests",
            dependencies: ["ModuleFanControl", "MacSaberShared", "MacSaberCore"],
            path: "Tests/ModuleFanControlTests"
        ),
        .testTarget(
            name: "ModuleBatteryTests",
            dependencies: ["ModuleBattery", "MacSaberShared", "MacSaberCore"],
            path: "Tests/ModuleBatteryTests"
        ),
    ]
)
