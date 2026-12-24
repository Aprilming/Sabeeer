import AppKit
import CoreGraphics
import MacSaberShared
@testable import ModuleMenuBar
import Testing

struct MenuBarVisibilityPlanTests {
    private func makeItem(
        id: String,
        pid: pid_t,
        bundleID: String?,
        name: String,
        x: CGFloat,
        section: MenuBarItemSection
    ) -> MenuBarStatusItemInfo {
        MenuBarStatusItemInfo(
            id: id,
            windowID: 0,
            ownerPID: pid,
            ownerName: name,
            bundleIdentifier: bundleID,
            windowName: name,
            displayName: name,
            frame: CGRect(x: x, y: 3, width: 28, height: 24),
            isOnScreen: true,
            isSystemFixed: false,
            section: section,
            appIcon: NSImage(size: NSSize(width: 16, height: 16)),
            menuBarSnapshot: nil
        )
    }

    @Test func testSavedAlwaysShowAndBrandNewAppsStayAllowedWhileHiddenAppsStayExcluded() {
        let running: Set<String> = [
            "app.clashmac",
            "com.tencent.xinWeChat",
            "com.apple.TextInputMenuAgent",
            "com.apple.weather.menu",
            "com.purelind.Pulsar",
            "top.z-tools",
            "com.googlecode.iterm2",
            "com.brandnew.menubarapp",
            "com.apple.Safari",
        ]

        // Only ClashMac has been scanned into managedItems so far at early boot (+350ms).
        let managed = [
            makeItem(
                id: "app.clashmac::item0",
                pid: 980,
                bundleID: "app.clashmac",
                name: "ClashMac",
                x: 1311,
                section: .alwaysShow
            )
        ]

        // Includes stale legacy title keys alongside current `::item0` indexed keys.
        let saved: [String: MenuBarItemSection] = [
            "app.clashmac::item0": .alwaysShow,
            "com.tencent.xinWeChat:: 2": .hidden,
            "com.tencent.xinWeChat::item0": .alwaysShow,
            "com.apple.TextInputMenuAgent::item0": .alwaysShow,
            "com.apple.weather.menu::夜间局部多云": .hidden,
            "com.apple.weather.menu::item0": .alwaysShow,
            "com.purelind.Pulsar::item0": .hidden,
            "top.z-tools::default": .hidden,
            "top.z-tools::item0": .alwaysHidden,
            "com.googlecode.iterm2::item0": .alwaysHidden,
        ]

        let plan = MenuBarOrganizerController.computeNativeVisibilityPlan(
            runningBundleIDs: running,
            managedItems: managed,
            savedAssignments: saved,
            inlineExpanded: false
        )

        #expect(plan.hiddenBundleIDs == ["com.purelind.Pulsar", "top.z-tools", "com.googlecode.iterm2"])

        let allowed = Set(plan.allowedBundleIDs ?? [])
        // Saved alwaysShow apps must be allowed immediately even before their NSStatusItem initializes.
        #expect(allowed.contains("app.clashmac"))
        #expect(allowed.contains("com.tencent.xinWeChat"))
        #expect(allowed.contains("com.apple.TextInputMenuAgent"))
        #expect(allowed.contains("com.apple.weather.menu"))
        // Brand-new unscanned apps must also be allowed so MenuBarAgent exposes AXExtrasMenuBar.
        #expect(allowed.contains("com.brandnew.menubarapp"))
        #expect(allowed.contains(MacSaberConstants.appBundleID))

        // Known hidden / alwaysHidden apps must NOT be in allowed while collapsed.
        #expect(!allowed.contains("com.purelind.Pulsar"))
        #expect(!allowed.contains("top.z-tools"))
        #expect(!allowed.contains("com.googlecode.iterm2"))
    }

    @Test func testExtraAllowedBundleOverridesHiddenForMicroProbeAndPanelTrigger() {
        let running: Set<String> = ["app.clashmac", "com.purelind.Pulsar", "top.z-tools"]
        let saved: [String: MenuBarItemSection] = [
            "app.clashmac::item0": .alwaysShow,
            "com.purelind.Pulsar::item0": .hidden,
            "top.z-tools::item0": .alwaysHidden,
        ]

        let plan = MenuBarOrganizerController.computeNativeVisibilityPlan(
            runningBundleIDs: running,
            managedItems: [],
            savedAssignments: saved,
            inlineExpanded: false,
            extraAllowedBundleIDs: ["com.purelind.Pulsar"]
        )

        let allowed = Set(plan.allowedBundleIDs ?? [])
        #expect(allowed.contains("com.purelind.Pulsar"))
        #expect(!allowed.contains("top.z-tools"))
    }

    @Test func testInlineExpandRevealsHiddenButKeepsAlwaysHiddenExcluded() {
        let running: Set<String> = ["app.clashmac", "com.purelind.Pulsar", "top.z-tools"]
        let managed = [
            makeItem(id: "app.clashmac::item0", pid: 1, bundleID: "app.clashmac", name: "ClashMac", x: 1300, section: .alwaysShow),
            makeItem(id: "com.purelind.Pulsar::item0", pid: 2, bundleID: "com.purelind.Pulsar", name: "Pulsar", x: 920, section: .hidden),
            makeItem(id: "top.z-tools::item0", pid: 3, bundleID: "top.z-tools", name: "ZTools", x: 855, section: .alwaysHidden),
        ]

        let plan = MenuBarOrganizerController.computeNativeVisibilityPlan(
            runningBundleIDs: running,
            managedItems: managed,
            savedAssignments: [:],
            inlineExpanded: true
        )

        #expect(plan.hiddenBundleIDs == ["top.z-tools"])
        let allowed = Set(plan.allowedBundleIDs ?? [])
        #expect(allowed.contains("app.clashmac"))
        #expect(allowed.contains("com.purelind.Pulsar"))
        #expect(!allowed.contains("top.z-tools"))
    }

    @Test func testInlineExpandRestoresAllWhenNoAlwaysHiddenItemsExist() {
        let running: Set<String> = ["app.clashmac", "com.purelind.Pulsar"]
        let managed = [
            makeItem(id: "app.clashmac::item0", pid: 1, bundleID: "app.clashmac", name: "ClashMac", x: 1300, section: .alwaysShow),
            makeItem(id: "com.purelind.Pulsar::item0", pid: 2, bundleID: "com.purelind.Pulsar", name: "Pulsar", x: 920, section: .hidden),
        ]

        let plan = MenuBarOrganizerController.computeNativeVisibilityPlan(
            runningBundleIDs: running,
            managedItems: managed,
            savedAssignments: [:],
            inlineExpanded: true
        )

        #expect(plan.hiddenBundleIDs.isEmpty)
        #expect(plan.allowedBundleIDs == nil)
    }

    @Test func testLegacyFallbackAppliesOnlyWhenNoIndexedKeyExists() {
        let running: Set<String> = ["cn.better365.Battery", "org.yuanli.utools"]
        let saved: [String: MenuBarItemSection] = [
            "cn.better365.Battery::default": .alwaysShow,
            "org.yuanli.utools::default": .hidden,
        ]

        let plan = MenuBarOrganizerController.computeNativeVisibilityPlan(
            runningBundleIDs: running,
            managedItems: [],
            savedAssignments: saved,
            inlineExpanded: false
        )

        #expect(plan.hiddenBundleIDs == ["org.yuanli.utools"])
        let allowed = Set(plan.allowedBundleIDs ?? [])
        #expect(allowed.contains("cn.better365.Battery"))
        #expect(!allowed.contains("org.yuanli.utools"))
    }
}
