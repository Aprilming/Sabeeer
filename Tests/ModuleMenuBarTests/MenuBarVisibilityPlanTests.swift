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

    @Test func testLateHiddenAppObservedDirectlyTriggersForceReapplyOnce() {
        let earlyShown = makeItem(
            id: "app.clashmac::item0",
            pid: 100,
            bundleID: "app.clashmac",
            name: "ClashMac",
            x: 1300,
            section: .alwaysShow
        )
        let earlyHidden = makeItem(
            id: "com.early.Hidden::item0",
            pid: 101,
            bundleID: "com.early.Hidden",
            name: "EarlyHidden",
            x: 1100,
            section: .hidden
        )
        let lateHiddenRaw = makeItem(
            id: "com.late.App::item0",
            pid: 205,
            bundleID: "com.late.App",
            name: "LateApp",
            x: 1020,
            section: .alwaysShow
        )
        let lateHiddenResolved = makeItem(
            id: "com.late.App::item0",
            pid: 205,
            bundleID: "com.late.App",
            name: "LateApp",
            x: 1020,
            section: .hidden
        )

        let previousManaged = [earlyShown, earlyHidden]
        let directScanned = [earlyShown, earlyHidden, lateHiddenRaw]
        let updatedManaged = [earlyShown, earlyHidden, lateHiddenResolved]
        let hiddenBundles: Set<String> = ["com.early.Hidden", "com.late.App"]

        // First scan after late app creates its status item -> must force reapply.
        #expect(MenuBarOrganizerController.shouldForceReapplyNativeVisibility(
            previousManaged: previousManaged,
            directScanned: directScanned,
            updatedManaged: updatedManaged,
            hiddenBundleIDs: hiddenBundles
        ) == true)

        // Subsequent steady-state scan with the same PID already tracked -> must NOT force reapply.
        #expect(MenuBarOrganizerController.shouldForceReapplyNativeVisibility(
            previousManaged: updatedManaged,
            directScanned: directScanned,
            updatedManaged: updatedManaged,
            hiddenBundleIDs: hiddenBundles
        ) == false)

        // App relaunches with a new PID -> must force reapply once for the new instance.
        let relaunchedRaw = makeItem(
            id: "com.late.App::item0",
            pid: 309,
            bundleID: "com.late.App",
            name: "LateApp",
            x: 1020,
            section: .alwaysShow
        )
        let relaunchedResolved = makeItem(
            id: "com.late.App::item0",
            pid: 309,
            bundleID: "com.late.App",
            name: "LateApp",
            x: 1020,
            section: .hidden
        )
        #expect(MenuBarOrganizerController.shouldForceReapplyNativeVisibility(
            previousManaged: updatedManaged,
            directScanned: [earlyShown, earlyHidden, relaunchedRaw],
            updatedManaged: [earlyShown, earlyHidden, relaunchedResolved],
            hiddenBundleIDs: hiddenBundles
        ) == true)
    }

    @Test func testForceReapplySkipsAlwaysShowAndInlineExpandedHiddenAndProbedItems() {
        let earlyShown = makeItem(
            id: "app.clashmac::item0",
            pid: 100,
            bundleID: "app.clashmac",
            name: "ClashMac",
            x: 1300,
            section: .alwaysShow
        )
        let lateShown = makeItem(
            id: "com.late.Visible::item0",
            pid: 201,
            bundleID: "com.late.Visible",
            name: "LateVisible",
            x: 1200,
            section: .alwaysShow
        )
        let lateHidden = makeItem(
            id: "com.late.Hidden::item0",
            pid: 202,
            bundleID: "com.late.Hidden",
            name: "LateHidden",
            x: 1120,
            section: .hidden
        )
        let lateAlwaysHidden = makeItem(
            id: "com.late.AlwaysHidden::item0",
            pid: 203,
            bundleID: "com.late.AlwaysHidden",
            name: "LateAlwaysHidden",
            x: 1040,
            section: .alwaysHidden
        )

        // Late `.alwaysShow` app should not trigger force reapply.
        #expect(MenuBarOrganizerController.shouldForceReapplyNativeVisibility(
            previousManaged: [earlyShown],
            directScanned: [earlyShown, lateShown],
            updatedManaged: [earlyShown, lateShown],
            hiddenBundleIDs: ["com.late.Hidden"]
        ) == false)

        // While inline-expanded, `.hidden` is not in `hiddenBundleIDs` so it stays visible,
        // whereas `.alwaysHidden` IS in `hiddenBundleIDs` and still forces reapply.
        #expect(MenuBarOrganizerController.shouldForceReapplyNativeVisibility(
            previousManaged: [earlyShown],
            directScanned: [earlyShown, lateHidden],
            updatedManaged: [earlyShown, lateHidden],
            hiddenBundleIDs: ["com.late.AlwaysHidden"]
        ) == false)

        #expect(MenuBarOrganizerController.shouldForceReapplyNativeVisibility(
            previousManaged: [earlyShown],
            directScanned: [earlyShown, lateAlwaysHidden],
            updatedManaged: [earlyShown, lateAlwaysHidden],
            hiddenBundleIDs: ["com.late.AlwaysHidden"]
        ) == true)

        // Suppressed item found only via micro-probe (absent from `directScanned`) does not
        // trigger an extra redundant reapply.
        #expect(MenuBarOrganizerController.shouldForceReapplyNativeVisibility(
            previousManaged: [earlyShown],
            directScanned: [earlyShown],
            updatedManaged: [earlyShown, lateHidden],
            hiddenBundleIDs: ["com.late.Hidden"]
        ) == false)
    }

    @Test func testNoAXReapplyCoalescerDeduplicatesCoalescesAndRespectsCooldown() {
        var coalescer = MenuBarOrganizerController.NoAXReapplyCoalescer(
            debounceInterval: 2.5,
            maxWaitInterval: 5.0,
            cooldownInterval: 3.0
        )
        let t0 = Date(timeIntervalSince1970: 1_000)

        // Single hidden launch schedules once with debounce interval.
        #expect(coalescer.recordHiddenLaunch(pid: 101, now: t0) == 2.5)
        // Concurrent launches during boot storm coalesce into the same pending batch.
        #expect(coalescer.recordHiddenLaunch(pid: 102, now: t0.addingTimeInterval(1.0)) == 2.5)
        // Continuous burst is capped by maxWaitInterval (t0 + 5.0s -> remaining 1.0s at t0 + 4.0s).
        #expect(coalescer.recordHiddenLaunch(pid: 103, now: t0.addingTimeInterval(4.0)) == 1.0)
        #expect(coalescer.pendingPIDs == [101, 102, 103])

        // Single coalesced consume settles all 3 PIDs at once.
        let tReapply = t0.addingTimeInterval(5.0)
        #expect(coalescer.consumeIfDue(now: tReapply) == true)
        #expect(coalescer.pendingPIDs.isEmpty)
        #expect(coalescer.handledPIDs == [101, 102, 103])

        // Re-recording an already-handled PID is a no-op (prevents duplicate reapply for same app).
        #expect(coalescer.recordHiddenLaunch(pid: 101, now: tReapply.addingTimeInterval(0.5)) == nil)

        // A new hidden app launching immediately after reapply respects global cooldown (3.0s).
        let tNewLaunch = tReapply.addingTimeInterval(0.5)
        let delay = coalescer.recordHiddenLaunch(pid: 204, now: tNewLaunch)
        #expect(delay == 2.5) // max(debounce 2.5s, remaining cooldown 2.5s) == 2.5s
        // Attempting to consume before cooldown elapses is rejected.
        #expect(coalescer.consumeIfDue(now: tReapply.addingTimeInterval(2.0)) == false)
        // Once cooldown elapses, consume succeeds.
        #expect(coalescer.consumeIfDue(now: tReapply.addingTimeInterval(3.0)) == true)
        #expect(coalescer.handledPIDs.contains(204))

        // Terminating a PID clears it so relaunching with the same PID can be handled again.
        coalescer.removePID(101)
        #expect(coalescer.recordHiddenLaunch(pid: 101, now: tReapply.addingTimeInterval(10.0)) == 2.5)
    }

    @Test func testHiddenProbeTrackerEnforcesCooldownAttemptCapAndCancellationSafety() {
        var tracker = MenuBarOrganizerController.HiddenProbeTracker(maxAttempts: 5, minInterval: 4.0)
        let t0 = Date(timeIntervalSince1970: 2_000)

        // First probe is allowed immediately.
        #expect(tracker.shouldProbe(pid: 500, now: t0, userInitiated: false) == true)

        // Cancelled probe (recordCompleted not called) does NOT burn an attempt or start cooldown.
        #expect(tracker.shouldProbe(pid: 500, now: t0.addingTimeInterval(0.2), userInitiated: false) == true)

        // Completed unfound probes enforce 4s cooldown and cap at 5 attempts.
        var current = t0
        for attempt in 1...5 {
            #expect(tracker.shouldProbe(pid: 500, now: current, userInitiated: false) == true)
            tracker.recordCompleted(foundPIDs: [], unfoundPIDs: [500], now: current, userInitiated: false)
            // Immediately within cooldown -> blocked for auto-probe, allowed for userInitiated.
            #expect(tracker.shouldProbe(pid: 500, now: current.addingTimeInterval(1.0), userInitiated: false) == false)
            #expect(tracker.shouldProbe(pid: 500, now: current.addingTimeInterval(1.0), userInitiated: true) == true)
            #expect(tracker.statesByPID[500]?.attempts == attempt)
            current = current.addingTimeInterval(4.0)
        }

        // After 5 attempts, auto-probe is permanently stopped even after cooldown elapses.
        #expect(tracker.shouldProbe(pid: 500, now: current.addingTimeInterval(60.0), userInitiated: false) == false)
        // User-initiated refresh still works and does not mutate auto attempt count.
        #expect(tracker.shouldProbe(pid: 500, now: current.addingTimeInterval(60.0), userInitiated: true) == true)
        tracker.recordCompleted(foundPIDs: [], unfoundPIDs: [500], now: current.addingTimeInterval(60.0), userInitiated: true)
        #expect(tracker.statesByPID[500]?.attempts == 5)

        // Finding the item clears tracker state.
        tracker.recordCompleted(foundPIDs: [500], unfoundPIDs: [], now: current.addingTimeInterval(61.0), userInitiated: true)
        #expect(tracker.statesByPID[500] == nil)
        #expect(tracker.shouldProbe(pid: 500, now: current.addingTimeInterval(61.0), userInitiated: false) == true)
    }

    @MainActor
    private final class MockMenuBarAssertionBackend: MenuBarAssertionBackend {
        private final class Token {
            let id: Int
            init(id: Int) { self.id = id }
        }

        var isSupported: Bool = true
        var nextResults: [Bool] = []
        var deferCompletion: Bool = false
        private(set) var events: [String] = []
        private(set) var deferredCompletions: [(Bool) -> Void] = []
        private var nextID = 0

        func activate(
            allowedBundleIdentifiers: [String],
            completion: @escaping (Bool) -> Void
        ) -> AnyObject? {
            nextID += 1
            let token = Token(id: nextID)
            events.append("activate:\(token.id)")
            let result = nextResults.isEmpty ? true : nextResults.removeFirst()
            if deferCompletion {
                deferredCompletions.append(completion)
            } else {
                completion(result)
            }
            return token
        }

        func invalidate(_ assertion: AnyObject) {
            if let token = assertion as? Token {
                events.append("invalidate:\(token.id)")
            }
        }
    }

    @Test @MainActor func testAssertionForceReapplyAndBootFailureRecovery() async {
        let backend = MockMenuBarAssertionBackend()
        let assertion = MenuBarVisibilityAssertion(backend: backend)

        // 1. Initial boot activation fails -> rolls back state so recovery detects !isActive.
        backend.nextResults = [false, true, true]
        let firstOK = await assertion.applyAsync(allowedBundleIdentifiers: ["app.clashmac"])
        #expect(firstOK == false)
        #expect(assertion.isActive == false)
        #expect(assertion.currentAllowedBundleIDs == nil)
        #expect(MenuBarOrganizerController.needsNativeAssertionRecovery(
            allowedBundleIDs: ["app.clashmac"],
            isAssertionActive: assertion.isActive
        ) == true)

        // 2. Recovery retry succeeds -> assertion becomes active.
        let retryOK = await assertion.applyAsync(allowedBundleIdentifiers: ["app.clashmac"])
        #expect(retryOK == true)
        #expect(assertion.isActive == true)
        #expect(MenuBarOrganizerController.needsNativeAssertionRecovery(
            allowedBundleIDs: ["app.clashmac"],
            isAssertionActive: assertion.isActive
        ) == false)

        // 3. Same allowed set without forceReapply is deduplicated (no invalidate / reactivate).
        let dedupOK = await assertion.applyAsync(allowedBundleIdentifiers: ["app.clashmac"], forceReapply: false)
        #expect(dedupOK == true)
        #expect(backend.events == ["activate:1", "activate:2"])

        // 4. Same allowed set WITH forceReapply invalidates previous assertion BEFORE activating replacement.
        let forceOK = await assertion.applyAsync(allowedBundleIdentifiers: ["app.clashmac"], forceReapply: true)
        #expect(forceOK == true)
        #expect(assertion.isActive == true)
        #expect(backend.events == ["activate:1", "activate:2", "invalidate:2", "activate:3"])
    }

    @Test @MainActor func testStaleAssertionFailureDoesNotClobberNewerActivation() async {
        let backend = MockMenuBarAssertionBackend()
        backend.deferCompletion = true
        let assertion = MenuBarVisibilityAssertion(backend: backend)

        var firstResult: Bool?
        var secondResult: Bool?

        assertion.apply(allowedBundleIdentifiers: ["app.first"]) { firstResult = $0 }
        assertion.apply(allowedBundleIdentifiers: ["app.second"]) { secondResult = $0 }

        #expect(backend.deferredCompletions.count == 2)
        // Newer activation succeeds first; older activation then fails out-of-order.
        backend.deferredCompletions[1](true)
        backend.deferredCompletions[0](false)

        // Drain MainActor tasks spawned by completion handlers.
        await Task.yield()
        await Task.yield()

        #expect(secondResult == true)
        #expect(firstResult == false)
        #expect(assertion.isActive == true)
        #expect(assertion.currentAllowedBundleIDs?.contains("app.second") == true)
    }

    @Test func testClockHotZoneGeometryWithAXAndControlCenterClamp() {
        let primary = MenuBarClockHotZoneGeometry.ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1050)
        )
        // Mirrors macOS 27 MenuBarAgent AX frames: ControlCenter at 1821..1847, Clock at 1861..1898.
        let ccQuartz = CGRect(x: 1821, y: 0, width: 26, height: 30)
        let clockQuartz = CGRect(x: 1861, y: 0, width: 37, height: 30)

        let zones = MenuBarClockHotZoneGeometry.computeHotZones(
            screens: [primary],
            primaryScreenHeight: 1080,
            axClockQuartzRect: clockQuartz,
            axControlCenterQuartzRect: ccQuartz
        )

        #expect(zones.count == 1)
        let zone = zones[0]
        // 1861 - 8 = 1853, safely right of ControlCenter maxX (1847 + 2 = 1849)
        #expect(zone.minX == 1853)
        #expect(zone.maxX == 1920)
        #expect(zone.minY == 1044) // 1080 - 30 - 6
        #expect(zone.maxY == 1080)
        // Control Center center (1834, 1065) is NOT inside the Clock hot zone.
        #expect(zone.contains(CGPoint(x: 1834, y: 1065)) == false)
        // Clock center (1880, 1065) and right edge (1915, 1065) ARE inside.
        #expect(zone.contains(CGPoint(x: 1880, y: 1065)) == true)
        #expect(zone.contains(CGPoint(x: 1915, y: 1065)) == true)
    }

    @Test func testClockHotZoneGeometryMultiScreenAndFallback() {
        let primary = MenuBarClockHotZoneGeometry.ScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1050)
        )
        let secondary = MenuBarClockHotZoneGeometry.ScreenGeometry(
            frame: CGRect(x: 1920, y: 0, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 1920, y: 0, width: 2560, height: 1440) // auto-hidden menu bar
        )
        let clockQuartz = CGRect(x: 1861, y: 0, width: 37, height: 30)

        let zones = MenuBarClockHotZoneGeometry.computeHotZones(
            screens: [primary, secondary],
            primaryScreenHeight: 1080,
            axClockQuartzRect: clockQuartz,
            axControlCenterQuartzRect: nil
        )

        #expect(zones.count == 2)
        // Secondary inherits primary's clock span (1920 - 1861 = 59) + 8 = 67 from right edge.
        let secZone = zones[1]
        #expect(secZone.minX == CGFloat(1920 + 2560 - 67))
        #expect(secZone.maxX == CGFloat(1920 + 2560))
        #expect(secZone.minY == 1440 - MenuBarClockHotZoneGeometry.defaultFallbackMenuBarHeight - 6)
        #expect(secZone.maxY == 1440)

        // Fallback when AX is unavailable.
        let fallbackZones = MenuBarClockHotZoneGeometry.computeHotZones(
            screens: [primary],
            primaryScreenHeight: 1080,
            axClockQuartzRect: nil,
            axControlCenterQuartzRect: nil,
            fallbackWidth: 120
        )
        #expect(fallbackZones.count == 1)
        #expect(fallbackZones[0].minX == CGFloat(1920 - 128))
        #expect(fallbackZones[0].maxX == 1920)
    }

    @Test @MainActor func testClockInteractionGuardClickOnlyLifecycle() {
        var assertionActive = true
        var suspendCount = 0
        var resumeCount = 0
        var replayCount = 0

        let guardObj = MenuBarClockInteractionGuard(
            postClickHoldSeconds: 0.35,
            isAssertionCurrentlyActive: { assertionActive },
            onSuspend: {
                suspendCount += 1
                assertionActive = false
            },
            onResume: {
                resumeCount += 1
                assertionActive = true
            },
            onReplayClockClick: {
                replayCount += 1
            }
        )
        guardObj.setHotZonesForTesting([CGRect(x: 1853, y: 1044, width: 67, height: 36)])

        // 1. Click outside Clock does nothing.
        guardObj.handleMouseDown(at: CGPoint(x: 900, y: 500), isLeftClick: true)
        #expect(guardObj.isSuspended == false)
        #expect(suspendCount == 0)
        #expect(replayCount == 0)

        // 2. Right-click on Clock does nothing.
        guardObj.handleMouseDown(at: CGPoint(x: 1880, y: 1065), isLeftClick: false)
        #expect(guardObj.isSuspended == false)
        #expect(suspendCount == 0)

        // 3. Left-click on Clock suspends assertion AND replays click via AX.
        guardObj.handleMouseDown(at: CGPoint(x: 1880, y: 1065), isLeftClick: true)
        #expect(guardObj.isSuspended == true)
        #expect(suspendCount == 1)
        #expect(replayCount == 1)
        #expect(assertionActive == false)

        // 4. Rapid second left-click while already suspended does NOT replay again.
        guardObj.handleMouseDown(at: CGPoint(x: 1880, y: 1065), isLeftClick: true)
        #expect(guardObj.isSuspended == true)
        #expect(suspendCount == 1)
        #expect(replayCount == 1)

        // 5. Completing resume re-applies assertion.
        guardObj.completePendingResumeNow()
        #expect(guardObj.isSuspended == false)
        #expect(resumeCount == 1)
        #expect(assertionActive == true)

        // 6. Clean up via stop() resets suspended flag.
        guardObj.handleMouseDown(at: CGPoint(x: 1880, y: 1065), isLeftClick: true)
        #expect(guardObj.isSuspended == true)
        guardObj.stop()
        #expect(guardObj.isSuspended == false)
    }
}
