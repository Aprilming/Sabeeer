import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import MacSaberShared

public enum MenuBarWindowService {
    /// Dedicated serial background queue for CGWindowList / AX IPC / snapshot scans so the main thread never blocks.
    private static let scanQueue = DispatchQueue(
        label: "com.ming.sabeeer.menubar.scan",
        qos: .userInitiated
    )

    /// AX IPC timeout for background scans (seconds) so an unresponsive app never freezes menu bar scanning.
    private static let axScanTimeoutSeconds: Float = 0.5
    /// Slightly more generous timeout for user-initiated AX press actions so slow/Electron apps don't drop clicks.
    private static let axPressTimeoutSeconds: Float = 1.0
    /// Upper width bound for legitimate menu bar items (wide enough for lyrics/MeetingBar/combined monitors,
    /// while still excluding 10,000pt spacer items created by menu bar organizers).
    private static let maxStatusItemWidth: CGFloat = 800

    private final class ScanCancellationFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false

        func cancel() {
            lock.lock()
            cancelled = true
            lock.unlock()
        }

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }
    }

    /// Immutable snapshot of a running application gathered on the main thread so background
    /// scans never touch NSWorkspace/NSImage AppKit APIs off-main.
    private struct RunningAppSnapshot: @unchecked Sendable {
        let pid: pid_t
        let bundleIdentifier: String?
        let localizedName: String
        let icon: NSImage?
        let isProhibited: Bool
    }

    private struct CachedAppMeta {
        let bundleIdentifier: String?
        let localizedName: String
        let isProhibited: Bool
    }

    private final class ProhibitedAXCache: @unchecked Sendable {
        private let lock = NSLock()
        private var nonMenuBarPIDs: Set<pid_t> = []

        func contains(_ pid: pid_t) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return nonMenuBarPIDs.contains(pid)
        }

        func insert(_ pid: pid_t) {
            lock.lock()
            nonMenuBarPIDs.insert(pid)
            lock.unlock()
        }

        func prune(keeping livePIDs: Set<pid_t>) {
            lock.lock()
            if nonMenuBarPIDs.count > livePIDs.count + 32 {
                nonMenuBarPIDs.formIntersection(livePIDs)
            }
            lock.unlock()
        }
    }

    private static let prohibitedAXCache = ProhibitedAXCache()

    private struct BadgeIconSet: @unchecked Sendable {
        let icons: [String: NSImage]
        let fallback: NSImage
    }

    private struct ScanContext: @unchecked Sendable {
        let appsByPID: [pid_t: RunningAppSnapshot]
        let apps: [RunningAppSnapshot]
        let badgeIcons: [String: NSImage]
        let fallbackBadgeIcon: NSImage
        let prefersDirectAccessibilityScan: Bool
    }

    @MainActor private static var cachedAppIcons: [String: NSImage] = [:]
    @MainActor private static var cachedAppMeta: [pid_t: CachedAppMeta] = [:]
    @MainActor private static var cachedBadgeIcons: BadgeIconSet?

    public static var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    public static func requestAccessibilityPermission(openSystemSettings: Bool = true) {
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [promptKey: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)

        if openSystemSettings,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    public static var isScreenRecordingGranted: Bool {
        CGPreflightScreenCaptureAccess()
    }

    public static func openMenuBarSystemSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension",
            "x-apple.systempreferences:com.apple.preference.dock"
        ]
        for raw in candidates {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    /// Returns the rightmost X coordinate (in Quartz screen coordinates) of the frontmost app's
    /// left-side menu bar items, plus MacBook notch right edge if present.
    @MainActor
    public static func menuBarLeftBoundaryX() -> CGFloat {
        var leftBoundary: CGFloat = 120

        // Account for MacBook notch right edge if available
        if let mainScreen = NSScreen.main,
           let auxRight = mainScreen.auxiliaryTopRightArea,
           auxRight.minX > 0 {
            leftBoundary = max(leftBoundary, auxRight.minX + 4)
        }

        if isAccessibilityTrusted, let front = NSWorkspace.shared.frontmostApplication {
            let axApp = AXUIElementCreateApplication(front.processIdentifier)
            AXUIElementSetMessagingTimeout(axApp, axScanTimeoutSeconds)
            var mbRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(axApp, kAXMenuBarAttribute as CFString, &mbRef) == .success,
               let mb = mbRef {
                var childrenRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(mb as! AXUIElement, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                   let children = childrenRef as? [AXUIElement] {
                    var maxX: CGFloat = 0
                    for child in children {
                        let f = axFrame(of: child)
                        if f.width > 0 && f.minY < 60 {
                            maxX = max(maxX, f.maxX)
                        }
                    }
                    if maxX > 0 {
                        leftBoundary = max(leftBoundary, maxX + 6)
                    }
                }
            }
        }

        return leftBoundary
    }

    public static func onScreenWindowIDs() -> Set<CGWindowID> {
        let onScreenList = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
        var ids = Set<CGWindowID>()
        for dict in onScreenList {
            if let num = (dict[kCGWindowNumber as String] as? NSNumber)?.int64Value,
               let wid = CGWindowID(exactly: num) {
                ids.insert(wid)
            }
        }
        return ids
    }

    public static func isWindowOnScreen(_ windowID: CGWindowID) -> Bool {
        guard windowID > 0 else { return false }
        return onScreenWindowIDs().contains(windowID)
    }

    /// Returns the leftmost X coordinate (in Quartz screen coordinates) of fixed right-edge
    /// system menu bar items (Clock, Control Center, Siri, etc.), falling back near screen right edge.
    @MainActor
    public static func fixedRightSystemBoundaryX(excludingWindowNumbers: Set<CGWindowID> = []) -> CGFloat {
        let screenWidth = NSScreen.screens.first?.frame.width ?? NSScreen.main?.frame.width ?? 1440
        let items = scanMenuBarItems(
            excludingWindowNumbers: excludingWindowNumbers,
            captureSnapshots: false
        )
        let fixedRightMinX = items
            .filter { $0.isSystemFixed && $0.isOnScreen && $0.frame.minX > screenWidth * 0.5 }
            .map(\.frame.minX)
            .min()
        if let fixedRightMinX, fixedRightMinX > screenWidth * 0.5 {
            return fixedRightMinX
        }
        return max(screenWidth * 0.65, screenWidth - 160)
    }

    /// Converts an AppKit window frame (origin bottom-left of primary screen) to Quartz screen coordinates (origin top-left).
    public static func quartzFrame(for window: NSWindow) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 0
        let f = window.frame
        return CGRect(
            x: f.origin.x,
            y: primaryHeight - f.origin.y - f.size.height,
            width: f.size.width,
            height: f.size.height
        )
    }

    /// Off-main-thread async wrapper for `scanMenuBarItems` so CGWindowList, AX IPC,
    /// and optional `CGWindowListCreateImage` snapshots never block `@MainActor`.
    /// Running-app metadata and icons are gathered on the main thread before dispatching to the scan queue.
    @MainActor
    public static func scanMenuBarItemsAsync(
        excludingWindowNumbers: Set<CGWindowID>,
        excludingFrames: [CGRect] = [],
        captureSnapshots: Bool = true,
        screenWidth: CGFloat? = nil
    ) async -> [MenuBarStatusItemInfo] {
        let context = makeScanContext()
        let cancelFlag = ScanCancellationFlag()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                scanQueue.async {
                    let items = scanMenuBarItemsWithContext(
                        excludingWindowNumbers: excludingWindowNumbers,
                        excludingFrames: excludingFrames,
                        captureSnapshots: captureSnapshots,
                        screenWidth: screenWidth,
                        context: context,
                        isCancelled: { cancelFlag.isCancelled }
                    )
                    continuation.resume(returning: items)
                }
            }
        } onCancel: {
            cancelFlag.cancel()
        }
    }

    /// Fast targeted AX scan restricted to specific PIDs (used during 0ms micro-probes of newly
    /// launched hidden apps on macOS 26/27 so probing finishes in a few milliseconds).
    @MainActor
    public static func scanMenuBarItemsForPIDsAsync(
        _ targetPIDs: Set<pid_t>,
        excludingFrames: [CGRect] = []
    ) async -> [MenuBarStatusItemInfo] {
        guard !targetPIDs.isEmpty else { return [] }
        let context = makeScanContext(onlyPIDs: targetPIDs)
        let cancelFlag = ScanCancellationFlag()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                scanQueue.async {
                    let items = scanMenuBarItemsViaAccessibility(
                        excludingFrames: excludingFrames,
                        context: context,
                        isCancelled: { cancelFlag.isCancelled }
                    )
                    continuation.resume(returning: items)
                }
            }
        } onCancel: {
            cancelFlag.cancel()
        }
    }

    /// Scans all macOS status bar windows (`kCGStatusWindowLevel`), falling back to
    /// Accessibility (`kAXExtrasMenuBarAttribute`) on macOS versions where CGWindowList
    /// no longer exposes status bar item windows.
    @MainActor
    public static func scanMenuBarItems(
        excludingWindowNumbers: Set<CGWindowID>,
        excludingFrames: [CGRect] = [],
        captureSnapshots: Bool = true,
        screenWidth: CGFloat? = nil
    ) -> [MenuBarStatusItemInfo] {
        scanMenuBarItemsWithContext(
            excludingWindowNumbers: excludingWindowNumbers,
            excludingFrames: excludingFrames,
            captureSnapshots: captureSnapshots,
            screenWidth: screenWidth,
            context: makeScanContext(),
            isCancelled: { false }
        )
    }

    @MainActor
    private static func makeScanContext(onlyPIDs: Set<pid_t>? = nil) -> ScanContext {
        let badgeSet: BadgeIconSet
        if let cached = cachedBadgeIcons {
            badgeSet = cached
        } else {
            let built = makeBadgeIconSet()
            cachedBadgeIcons = built
            badgeSet = built
        }

        var appsByPID: [pid_t: RunningAppSnapshot] = [:]
        var apps: [RunningAppSnapshot] = []
        let runningApps = NSWorkspace.shared.runningApplications
        var livePIDs: Set<pid_t>? = onlyPIDs == nil ? Set<pid_t>(minimumCapacity: runningApps.count) : nil

        for app in runningApps {
            let pid = app.processIdentifier
            livePIDs?.insert(pid)
            if let onlyPIDs, !onlyPIDs.contains(pid) {
                continue
            }

            let meta: CachedAppMeta
            if let existing = cachedAppMeta[pid] {
                meta = existing
            } else {
                let built = CachedAppMeta(
                    bundleIdentifier: app.bundleIdentifier,
                    localizedName: app.localizedName ?? "",
                    isProhibited: app.activationPolicy == .prohibited
                )
                cachedAppMeta[pid] = built
                meta = built
            }

            let bundleID = meta.bundleIdentifier
            let cacheKey = bundleID ?? "pid:\(pid)"
            var icon = cachedAppIcons[cacheKey]
            // Only regular/accessory apps can own visible menu bar status items; skip expensive icon
            // lookups for background agents (.prohibited) unless specifically targeted.
            if icon == nil, !meta.isProhibited || onlyPIDs != nil {
                icon = app.icon
                if let icon {
                    cachedAppIcons[cacheKey] = icon
                }
            }
            let snapshot = RunningAppSnapshot(
                pid: pid,
                bundleIdentifier: bundleID,
                localizedName: meta.localizedName,
                icon: icon,
                isProhibited: meta.isProhibited
            )
            apps.append(snapshot)
            appsByPID[pid] = snapshot
        }
        if let livePIDs, cachedAppMeta.count > livePIDs.count + 32 {
            cachedAppMeta = cachedAppMeta.filter { livePIDs.contains($0.key) }
        }
        if cachedAppIcons.count > 300 {
            cachedAppIcons.removeAll()
        }
        return ScanContext(
            appsByPID: appsByPID,
            apps: apps,
            badgeIcons: badgeSet.icons,
            fallbackBadgeIcon: badgeSet.fallback,
            prefersDirectAccessibilityScan: MenuBarVisibilityAssertion.shared.isSupported
        )
    }

    @MainActor
    private static func makeBadgeIconSet() -> BadgeIconSet {
        let specs: [(key: String, symbol: String, background: NSColor)] = [
            ("wifi", "wifi", .systemBlue),
            ("bluetooth", "wave.3.right", .systemBlue),
            ("battery", "battery.100.bolt", .systemGreen),
            ("sound", "speaker.wave.2.fill", .systemPink),
            ("focus", "moon.fill", .systemIndigo),
            ("nowplaying", "play.fill", .systemRed),
            ("screenmirroring", "rectangle.on.rectangle", .systemBlue),
            ("globe", "globe", .systemBlue),
            ("app", "app.fill", .systemGray),
        ]
        var icons: [String: NSImage] = [:]
        for spec in specs {
            icons[spec.key] = makeBadgeIcon(symbol: spec.symbol, background: spec.background)
        }
        let fallback = icons["app"] ?? makeBadgeIcon(symbol: "app.fill", background: .systemGray)
        return BadgeIconSet(icons: icons, fallback: fallback)
    }

    private static func scanMenuBarItemsWithContext(
        excludingWindowNumbers: Set<CGWindowID>,
        excludingFrames: [CGRect],
        captureSnapshots: Bool,
        screenWidth: CGFloat?,
        context: ScanContext,
        isCancelled: () -> Bool
    ) -> [MenuBarStatusItemInfo] {
        if isCancelled() { return [] }
        // On macOS 26/27 (MenuBarClientCore), status bar items are hosted by MenuBarAgent scenes rather
        // than per-item kCGStatusWindowLevel CGWindows. Scanning via AX directly avoids letting any stray
        // status-level floating/overlay window short-circuit and discard real menu bar items.
        if !context.prefersDirectAccessibilityScan {
            let cgResults = scanMenuBarItemsViaCGWindowList(
                excludingWindowNumbers: excludingWindowNumbers,
                captureSnapshots: captureSnapshots,
                screenWidth: screenWidth,
                context: context,
                isCancelled: isCancelled
            )
            if !cgResults.isEmpty {
                return cgResults
            }
            if isCancelled() { return [] }
        }
        return scanMenuBarItemsViaAccessibility(
            excludingFrames: excludingFrames,
            context: context,
            isCancelled: isCancelled
        )
    }

    private struct AXExtraMetadata {
        let frame: CGRect
        let identifier: String
        let description: String
        let title: String

        var combinedName: String {
            [identifier, description, title]
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        }
    }

    /// Queries Accessibility metadata only for fast system menu bar hosts (`ControlCenter`,
    /// `SystemUIServer`) so we can accurately identify Clock / Control Center / Siri / Wi-Fi
    /// and filter disabled ControlCenter ghost windows even when Screen Recording isn't granted.
    private static func systemAXExtrasByPID(
        context: ScanContext,
        isCancelled: () -> Bool
    ) -> [pid_t: [AXExtraMetadata]] {
        guard isAccessibilityTrusted else { return [:] }
        let targetBundleIDs: Set<String> = [
            "com.apple.controlcenter",
            "com.apple.systemuiserver"
        ]
        var map: [pid_t: [AXExtraMetadata]] = [:]
        for app in context.apps {
            if isCancelled() { return map }
            guard let bid = app.bundleIdentifier, targetBundleIDs.contains(bid) else { continue }
            let pid = app.pid
            let axApp = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(axApp, axScanTimeoutSeconds)
            var extrasRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, kAXExtrasMenuBarAttribute as CFString, &extrasRef) == .success,
                  let extras = extrasRef
            else { continue }
            var childrenRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(extras as! AXUIElement, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                  let children = childrenRef as? [AXUIElement]
            else { continue }
            var entries: [AXExtraMetadata] = []
            for child in children {
                if isCancelled() { return map }
                let frame = axFrame(of: child)
                guard frame.width >= 4, frame.width <= maxStatusItemWidth, frame.height >= 10, frame.height <= 48 else { continue }
                entries.append(AXExtraMetadata(
                    frame: frame,
                    identifier: axString(child, kAXIdentifierAttribute) ?? "",
                    description: axString(child, kAXDescriptionAttribute) ?? "",
                    title: axString(child, kAXTitleAttribute) ?? ""
                ))
            }
            if !entries.isEmpty {
                map[pid] = entries
            }
        }
        return map
    }

    private static func scanMenuBarItemsViaCGWindowList(
        excludingWindowNumbers: Set<CGWindowID>,
        captureSnapshots: Bool,
        screenWidth: CGFloat? = nil,
        context: ScanContext,
        isCancelled: () -> Bool
    ) -> [MenuBarStatusItemInfo] {
        let statusLevel = Int(CGWindowLevelForKey(.statusWindow))

        guard let allList = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        let onScreenIDs = onScreenWindowIDs()
        let systemAXMap = systemAXExtrasByPID(context: context, isCancelled: isCancelled)
        let resolvedScreenWidth = screenWidth
            ?? (Thread.isMainThread ? (NSScreen.screens.first?.frame.width ?? NSScreen.main?.frame.width) : nil)
            ?? 1440

        let canCapture = captureSnapshots && isScreenRecordingGranted
        var results: [MenuBarStatusItemInfo] = []

        for dict in allList {
            if isCancelled() { return [] }
            guard let layer = dict[kCGWindowLayer as String] as? Int, layer == statusLevel else {
                continue
            }
            guard let rawNum = (dict[kCGWindowNumber as String] as? NSNumber)?.int64Value,
                  let windowNum = CGWindowID(exactly: rawNum)
            else { continue }
            if excludingWindowNumbers.contains(windowNum) { continue }

            guard let boundsDict = dict[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict)
            else { continue }

            // Filter out non-menu-bar status windows or huge spacer windows from other organizers
            guard bounds.width >= 2, bounds.width <= maxStatusItemWidth,
                  bounds.height >= 10, bounds.height <= 48,
                  bounds.minY >= -5, bounds.minY <= 60
            else { continue }

            let ownerPID = (dict[kCGWindowOwnerPID as String] as? pid_t) ?? 0
            let ownerName = (dict[kCGWindowOwnerName as String] as? String) ?? ""
            var windowName = (dict[kCGWindowName as String] as? String) ?? ""

            // Skip internal WindowServer / empty system overlays
            if ownerName == "Window Server" || ownerName == "WindowServer" { continue }
            if ownerName.isEmpty && windowName.isEmpty { continue }

            let app = context.appsByPID[ownerPID]
            let bundleID = app?.bundleIdentifier
            let isOnScreen = onScreenIDs.contains(windowNum) && bounds.maxX > 0

            // Skip hidden/disabled NSStatusItems (isVisible == false) that AppKit parks off-screen at (0, 0).
            if !isOnScreen && abs(bounds.minX) < 1 && abs(bounds.minY) < 1 {
                continue
            }

            // Enrich ControlCenter / SystemUIServer items via Accessibility when kCGWindowName is redacted
            if let axEntries = systemAXMap[ownerPID] {
                let matchedAX = axEntries.min { lhs, rhs in
                    abs(lhs.frame.midX - bounds.midX) < abs(rhs.frame.midX - bounds.midX)
                }.flatMap { candidate -> AXExtraMetadata? in
                    let tolerance = max(14, (bounds.width + candidate.frame.width) * 0.55)
                    return abs(candidate.frame.midX - bounds.midX) <= tolerance ? candidate : nil
                }

                if let matchedAX {
                    let enriched = matchedAX.combinedName
                    if !enriched.isEmpty {
                        windowName = windowName.isEmpty ? enriched : "\(windowName) \(enriched)"
                    }
                } else if bundleID == "com.apple.controlcenter" && !isOnScreen {
                    // Disabled ControlCenter modules stay as offscreen CGWindows absent from AXExtrasMenuBar
                    continue
                }
            }

            // Check if this is a system-fixed (non-movable) status item
            var isSystemFixed = isFixedSystemItem(bundleID: bundleID, ownerName: ownerName, windowName: windowName)
            // Fallback when AX & Screen Recording are both unavailable: Clock sits flush at the right edge
            if !isSystemFixed, bundleID == "com.apple.controlcenter", isOnScreen, bounds.maxX >= resolvedScreenWidth - 6 {
                isSystemFixed = true
            }

            let displayName = resolveDisplayName(
                bundleID: bundleID,
                ownerName: ownerName,
                windowName: windowName,
                localizedName: app?.localizedName
            )
            let icon = resolveIcon(
                bundleID: bundleID,
                ownerName: ownerName,
                windowName: windowName,
                appIcon: app?.icon,
                context: context
            )

            var snapshot: NSImage?
            if canCapture && isOnScreen && !isCancelled() {
                snapshot = captureWindowSnapshot(windowID: windowNum)
            }

            let info = MenuBarStatusItemInfo(
                id: "",
                windowID: windowNum,
                ownerPID: ownerPID,
                ownerName: ownerName,
                bundleIdentifier: bundleID,
                windowName: windowName,
                displayName: displayName,
                frame: bounds,
                isOnScreen: isOnScreen,
                isSystemFixed: isSystemFixed,
                section: .alwaysShow,
                appIcon: icon,
                menuBarSnapshot: snapshot
            )
            results.append(info)
        }

        // Sort left-to-right by X coordinate
        results.sort { lhs, rhs in
            if abs(lhs.frame.minX - rhs.frame.minX) > 0.5 {
                return lhs.frame.minX < rhs.frame.minX
            }
            return lhs.windowID < rhs.windowID
        }
        assignStableIDs(&results)

        return results
    }

    private static func scanMenuBarItemsViaAccessibility(
        excludingFrames: [CGRect],
        context: ScanContext,
        isCancelled: () -> Bool
    ) -> [MenuBarStatusItemInfo] {
        guard isAccessibilityTrusted else { return [] }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        var results: [MenuBarStatusItemInfo] = []

        let livePIDs = Set(context.appsByPID.keys)
        prohibitedAXCache.prune(keeping: livePIDs)

        for app in context.apps {
            if isCancelled() { return [] }
            let pid = app.pid
            let isNonAppleProhibited = app.isProhibited && !(app.bundleIdentifier?.hasPrefix("com.apple.") ?? false)
            if isNonAppleProhibited && prohibitedAXCache.contains(pid) {
                continue
            }

            let axApp = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(axApp, axScanTimeoutSeconds)
            var extrasRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, kAXExtrasMenuBarAttribute as CFString, &extrasRef) == .success,
                  let extras = extrasRef
            else {
                if isNonAppleProhibited {
                    prohibitedAXCache.insert(pid)
                }
                continue
            }

            var childrenRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(extras as! AXUIElement, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                  let children = childrenRef as? [AXUIElement],
                  !children.isEmpty
            else { continue }

            let ownerName = app.localizedName
            let bundleID = app.bundleIdentifier

            // 预取并缓存每个子项的 frame，避免排序比较器和循环体重复发跨进程 AX IPC
            var framedChildren: [(element: AXUIElement, bounds: CGRect)] = []
            framedChildren.reserveCapacity(children.count)
            for child in children {
                if isCancelled() { return [] }
                let bounds = axFrame(of: child)
                // Skip spacer windows or tiny invisible 0-4px placeholders
                guard bounds.width >= 6, bounds.width <= maxStatusItemWidth,
                      bounds.height >= 10, bounds.height <= 48
                else { continue }
                framedChildren.append((child, bounds))
            }
            // 按屏幕 X 排序，保证同一 App 多个状态项的序号稳定
            framedChildren.sort { $0.bounds.minX < $1.bounds.minX }

            for (child, bounds) in framedChildren {
                if isCancelled() { return [] }

                let title = axString(child, kAXTitleAttribute) ?? ""
                let desc = axString(child, kAXDescriptionAttribute) ?? ""
                let ident = axString(child, kAXIdentifierAttribute) ?? ""
                let subrole = axString(child, kAXSubroleAttribute) ?? ""

                // Exclude our own organizer control/separator/battery/fan/calendar status items
                if pid == ownPID {
                    if desc == "菜单栏收纳" ||
                        desc == "SabeeerSpacer" || ident == "SabeeerSpacer" ||
                        desc == "SabeeerAlwaysHiddenSpacer" || ident == "SabeeerAlwaysHiddenSpacer" ||
                        desc == "Sabeeer 电池电量与充电控制" ||
                        desc == "Sabeeer 风扇与温控" ||
                        ident == "SabeeerMenuBarCalendar" || desc.hasPrefix("菜单栏日历") ||
                        ident == "SabeeerAIQuota" || desc.hasPrefix("AI 额度") {
                        continue
                    }
                    if excludingFrames.contains(where: { abs($0.midX - bounds.midX) < 6 && abs($0.width - bounds.width) < 10 }) {
                        continue
                    }
                }

                let windowName = !desc.isEmpty ? desc : title
                let isSystemFixed = isFixedSystemItem(
                    bundleID: bundleID,
                    ownerName: ownerName,
                    windowName: windowName,
                    subrole: subrole
                )

                let displayName = resolveDisplayName(
                    bundleID: bundleID,
                    ownerName: ownerName,
                    windowName: windowName,
                    localizedName: app.localizedName
                )
                let icon = resolveIcon(
                    bundleID: bundleID,
                    ownerName: ownerName,
                    windowName: windowName,
                    appIcon: app.icon,
                    context: context
                )

                let isOnScreen = bounds.minY >= -5 && bounds.minY <= 60 && bounds.maxX > 0

                let info = MenuBarStatusItemInfo(
                    id: "",
                    windowID: 0,
                    ownerPID: pid,
                    ownerName: ownerName,
                    bundleIdentifier: bundleID,
                    windowName: windowName,
                    displayName: displayName,
                    frame: bounds,
                    isOnScreen: isOnScreen,
                    isSystemFixed: isSystemFixed,
                    section: .alwaysShow,
                    appIcon: icon,
                    menuBarSnapshot: nil
                )
                results.append(info)
            }
        }

        results.sort { lhs, rhs in
            if abs(lhs.frame.minX - rhs.frame.minX) > 0.5 {
                return lhs.frame.minX < rhs.frame.minX
            }
            if lhs.ownerPID != rhs.ownerPID { return lhs.ownerPID < rhs.ownerPID }
            return lhs.ownerName < rhs.ownerName
        }
        assignStableIDs(&results)

        return results
    }

    private static func axString(_ element: AXUIElement, _ attribute: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    private static func axFrame(of element: AXUIElement) -> CGRect {
        var pos = CGPoint.zero
        var size = CGSize.zero
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success, let v = posRef {
            AXValueGetValue(v as! AXValue, .cgPoint, &pos)
        }
        if AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success, let v = sizeRef {
            AXValueGetValue(v as! AXValue, .cgSize, &size)
        }
        return CGRect(origin: pos, size: size)
    }

    public static func currentFrame(for windowID: CGWindowID) -> CGRect? {
        MenuBarItemMover.windowFrame(for: windowID)
    }

    public static func currentFrame(for item: MenuBarStatusItemInfo) -> CGRect? {
        if item.windowID > 0, let frame = currentFrame(for: item.windowID) {
            return frame
        }
        guard isAccessibilityTrusted else { return nil }
        let axApp = AXUIElementCreateApplication(item.ownerPID)
        AXUIElementSetMessagingTimeout(axApp, axScanTimeoutSeconds)
        var extrasRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXExtrasMenuBarAttribute as CFString, &extrasRef) == .success,
              let extras = extrasRef
        else { return nil }

        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(extras as! AXUIElement, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement]
        else { return nil }

        let orderedChildren = children.sorted { axFrame(of: $0).minX < axFrame(of: $1).minX }
        var counts: [String: Int] = [:]
        let prefix = stablePrefix(bundleID: item.bundleIdentifier, ownerName: item.ownerName)
        for child in orderedChildren {
            let bounds = axFrame(of: child)
            guard bounds.width >= 6, bounds.width <= maxStatusItemWidth, bounds.height >= 10, bounds.height <= 48 else { continue }
            let count = counts[prefix, default: 0]
            counts[prefix] = count + 1
            let stableID = "\(prefix)::item\(count)"
            if stableID == item.id {
                return bounds
            }
        }
        return nil
    }

    private static func captureWindowSnapshot(windowID: CGWindowID) -> NSImage? {
        guard let cgImage = CGWindowListCreateImage(
            .null,
            .optionIncludingWindow,
            windowID,
            [.boundsIgnoreFraming, .bestResolution]
        ) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width / 2, height: cgImage.height / 2))
    }

    /// 状态项身份只由所属 App + 同类项序号决定，不包含会随状态变化的标题文字（例如电池百分比、天气、未读数）。
    private static func stablePrefix(bundleID: String?, ownerName: String) -> String {
        if let bundleID, !bundleID.isEmpty { return bundleID }
        return ownerName.isEmpty ? "unknown" : ownerName
    }

    private static func assignStableIDs(_ items: inout [MenuBarStatusItemInfo]) {
        var counts: [String: Int] = [:]
        for index in items.indices {
            let prefix = stablePrefix(bundleID: items[index].bundleIdentifier, ownerName: items[index].ownerName)
            let occurrence = counts[prefix, default: 0]
            counts[prefix] = occurrence + 1
            items[index].id = "\(prefix)::item\(occurrence)"
        }
    }

    private static func isFixedSystemItem(
        bundleID: String?,
        ownerName: String,
        windowName: String,
        subrole: String = ""
    ) -> Bool {
        let lower = windowName.lowercased()
        if bundleID == "com.apple.MenuBarAgent" || subrole == "AXHostingView" {
            return true
        }
        if bundleID == "com.apple.controlcenter" {
            if lower.contains("bentobox") ||
                lower.contains("clock") ||
                lower.contains("menuextra.controlcenter") ||
                lower.contains("时钟") ||
                lower.contains("控制中心") {
                return true
            }
        }
        if bundleID == "com.apple.Siri" || ownerName == "Siri" || lower.contains("siri") {
            return true
        }
        if bundleID == "com.apple.Spotlight" || ownerName == "Spotlight" {
            return true
        }
        if bundleID == "com.apple.notificationcenterui" {
            return true
        }
        if bundleID == "com.apple.systemuiserver" && lower.contains("timemachine") {
            return true
        }
        return false
    }

    private static func resolveDisplayName(
        bundleID: String?,
        ownerName: String,
        windowName: String,
        localizedName: String?
    ) -> String {
        if bundleID == "com.apple.controlcenter" {
            let lower = windowName.lowercased()
            if lower.contains("wifi") || lower.contains("wi-fi") || lower.contains("wi‑fi") { return "Wi-Fi" }
            if lower.contains("bluetooth") || lower.contains("蓝牙") { return "蓝牙" }
            if lower.contains("battery") || lower.contains("电池") { return "电池" }
            if lower.contains("sound") || lower.contains("audio") || lower.contains("声音") { return "声音" }
            if lower.contains("focus") || lower.contains("专注") { return "专注模式" }
            if lower.contains("nowplaying") || lower.contains("播放") { return "播放中" }
            if lower.contains("screenmirroring") || lower.contains("镜像") { return "屏幕镜像" }
            if lower.contains("airdrop") || lower.contains("隔空投送") { return "隔空投送" }
            if lower.contains("clock") || lower.contains("时钟") { return "时钟" }
            if lower.contains("bentobox") || lower.contains("menuextra.controlcenter") { return "控制中心" }
            if !windowName.isEmpty { return windowName }
        }
        if bundleID == "com.apple.TextInputMenuAgent" || ownerName == "TextInputMenuAgent" {
            return "输入法"
        }
        if bundleID == "com.apple.weather.menu" || ownerName == "WeatherMenu" {
            return "天气"
        }
        if let localized = localizedName, !localized.isEmpty {
            return localized
        }
        if !ownerName.isEmpty {
            return ownerName
        }
        return windowName.isEmpty ? "未知图标" : windowName
    }

    private static func resolveIcon(
        bundleID: String?,
        ownerName: String,
        windowName: String,
        appIcon: NSImage?,
        context: ScanContext
    ) -> NSImage {
        if bundleID == "com.apple.controlcenter" {
            let lower = windowName.lowercased()
            if lower.contains("wifi") || lower.contains("wi-fi") || lower.contains("wi‑fi") {
                return context.badgeIcons["wifi"] ?? context.fallbackBadgeIcon
            }
            if lower.contains("bluetooth") || lower.contains("蓝牙") {
                return context.badgeIcons["bluetooth"] ?? context.fallbackBadgeIcon
            }
            if lower.contains("battery") || lower.contains("电池") {
                return context.badgeIcons["battery"] ?? context.fallbackBadgeIcon
            }
            if lower.contains("sound") || lower.contains("audio") || lower.contains("声音") {
                return context.badgeIcons["sound"] ?? context.fallbackBadgeIcon
            }
            if lower.contains("focus") || lower.contains("专注") {
                return context.badgeIcons["focus"] ?? context.fallbackBadgeIcon
            }
            if lower.contains("nowplaying") || lower.contains("播放") {
                return context.badgeIcons["nowplaying"] ?? context.fallbackBadgeIcon
            }
            if lower.contains("screenmirroring") || lower.contains("镜像") {
                return context.badgeIcons["screenmirroring"] ?? context.fallbackBadgeIcon
            }
        }
        if bundleID == "com.apple.TextInputMenuAgent" || ownerName == "TextInputMenuAgent" {
            return context.badgeIcons["globe"] ?? context.fallbackBadgeIcon
        }
        if let icon = appIcon {
            return icon
        }
        return context.fallbackBadgeIcon
    }

    private static func makeBadgeIcon(symbol: String, background: NSColor) -> NSImage {
        let size = NSSize(width: 48, height: 48)
        let image = NSImage(size: size)
        image.lockFocus()

        let rect = NSRect(origin: .zero, size: size).insetBy(dx: 4, dy: 4)
        let path = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
        background.setFill()
        path.fill()

        if let sym = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            let config = NSImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
            let configured = sym.withSymbolConfiguration(config) ?? sym
            let tinted = NSImage(size: configured.size)
            tinted.lockFocus()
            NSColor.white.set()
            NSRect(origin: .zero, size: configured.size).fill()
            configured.draw(in: NSRect(origin: .zero, size: configured.size), from: .zero, operation: .destinationIn, fraction: 1.0)
            tinted.unlockFocus()

            let drawRect = NSRect(
                x: (size.width - configured.size.width) / 2,
                y: (size.height - configured.size.height) / 2,
                width: configured.size.width,
                height: configured.size.height
            )
            tinted.draw(in: drawRect)
        }

        image.unlockFocus()
        return image
    }

    /// Synthesizes a left or right click at a Quartz screen coordinate (origin top-left).
    /// The cursor is hidden and decoupled during the brief click and restored immediately afterwards.
    public static func synthesizeClick(at point: CGPoint, rightClick: Bool = false) async -> Bool {
        guard isAccessibilityTrusted else { return false }
        guard let source = CGEventSource(stateID: .hidSystemState) else { return false }
        await MainActor.run { MenuBarItemMover.shared.enableBackgroundCursorControl() }
        let originalCursor = CGEvent(source: nil)?.location

        let downType: CGEventType = rightClick ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = rightClick ? .rightMouseUp : .leftMouseUp
        let button: CGMouseButton = rightClick ? .right : .left

        CGAssociateMouseAndMouseCursorPosition(0)
        CGDisplayHideCursor(CGMainDisplayID())
        defer {
            if let originalCursor {
                CGWarpMouseCursorPosition(originalCursor)
            }
            CGDisplayShowCursor(CGMainDisplayID())
            CGAssociateMouseAndMouseCursorPosition(1)
        }

        if let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: button) {
            move.post(tap: .cghidEventTap)
        }
        try? await Task.sleep(nanoseconds: 20_000_000)

        if let down = CGEvent(mouseEventSource: source, mouseType: downType, mouseCursorPosition: point, mouseButton: button) {
            down.post(tap: .cghidEventTap)
        }
        try? await Task.sleep(nanoseconds: 30_000_000)

        if let up = CGEvent(mouseEventSource: source, mouseType: upType, mouseCursorPosition: point, mouseButton: button) {
            up.post(tap: .cghidEventTap)
        }

        return true
    }

    /// Performs the accessibility "press" (left click) or "show menu" (right click)
    /// action on a menu bar status item directly, without moving the real cursor.
    public static func performAXPress(for item: MenuBarStatusItemInfo, rightClick: Bool) -> Bool {
        guard isAccessibilityTrusted else { return false }
        let axApp = AXUIElementCreateApplication(item.ownerPID)
        AXUIElementSetMessagingTimeout(axApp, axPressTimeoutSeconds)
        var extrasRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXExtrasMenuBarAttribute as CFString, &extrasRef) == .success,
              let extras = extrasRef
        else { return false }

        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(extras as! AXUIElement, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement], !children.isEmpty
        else { return false }

        let wantedAction = rightClick ? "AXShowMenu" : "AXPress"
        func trigger(_ element: AXUIElement) -> Bool {
            var namesRef: CFArray?
            guard AXUIElementCopyActionNames(element, &namesRef) == .success,
                  let names = namesRef as? [String], names.contains(wantedAction)
            else { return false }
            return AXUIElementPerformAction(element, wantedAction as CFString) == .success
        }

        // First match by live window frame overlap when available (most accurate for multi-item apps like iStat Menus).
        if item.windowID > 0, let liveFrame = currentFrame(for: item.windowID) {
            var bestChild: AXUIElement?
            var bestDist = CGFloat.greatestFiniteMagnitude
            for child in children {
                let f = axFrame(of: child)
                guard f.width >= 4, f.width <= maxStatusItemWidth, f.height >= 10, f.height <= 48 else { continue }
                let dist = abs(f.midX - liveFrame.midX)
                if dist < bestDist {
                    bestDist = dist
                    bestChild = child
                }
            }
            if let bestChild, bestDist <= max(16, liveFrame.width * 0.6) {
                return trigger(bestChild)
            }
        }

        let prefix = stablePrefix(bundleID: item.bundleIdentifier, ownerName: item.ownerName)
        let orderedChildren = children.sorted { axFrame(of: $0).minX < axFrame(of: $1).minX }
        var counts: [String: Int] = [:]
        for child in orderedChildren {
            let bounds = axFrame(of: child)
            guard bounds.width >= 6, bounds.width <= maxStatusItemWidth, bounds.height >= 10, bounds.height <= 48 else { continue }
            let count = counts[prefix, default: 0]
            counts[prefix] = count + 1
            guard "\(prefix)::item\(count)" == item.id else { continue }
            return trigger(child)
        }
        return false
    }

    // MARK: - macOS 27 MenuBarAgent Clock Lookup

    private static let clockAXIdentifier = "com.apple.menuextra.clock"
    private static let controlCenterAXIdentifier = "com.apple.menuextra.controlcenter"

    /// Locates the Clock (`com.apple.menuextra.clock`) and Control Center
    /// (`com.apple.menuextra.controlcenter`) Accessibility items hosted by `MenuBarAgent`
    /// on macOS 26/27 (or `ControlCenter` on earlier macOS), returning their Quartz screen frames.
    public static func menuBarAgentClockAndControlCenterFrames() -> (clock: CGRect?, controlCenter: CGRect?) {
        guard isAccessibilityTrusted else { return (nil, nil) }
        var clockRect: CGRect?
        var controlCenterRect: CGRect?

        for element in menuBarSystemExtraItems() {
            let ident = axString(element.item, kAXIdentifierAttribute) ?? ""
            let frame = element.hostFrame.width >= 10 && element.hostFrame.height >= 10
                ? element.hostFrame
                : axFrame(of: element.item)
            guard frame.width >= 10, frame.height >= 10 else { continue }
            if ident == clockAXIdentifier {
                clockRect = frame
            } else if ident == controlCenterAXIdentifier {
                controlCenterRect = frame
            }
            if clockRect != nil && controlCenterRect != nil {
                break
            }
        }
        return (clockRect, controlCenterRect)
    }

    /// Triggers `AXPress` directly on the system menu bar Clock item.
    /// Used as a fallback when a click landed on the Clock before hover could release
    /// `MBAssessmentModeAssertion`.
    public static func pressMenuBarClockViaAccessibility() -> Bool {
        guard isAccessibilityTrusted else { return false }
        for element in menuBarSystemExtraItems() {
            if axString(element.item, kAXIdentifierAttribute) == clockAXIdentifier {
                return AXUIElementPerformAction(element.item, kAXPressAction as CFString) == .success
            }
        }
        return false
    }

    private static func menuBarSystemExtraItems() -> [(item: AXUIElement, hostFrame: CGRect)] {
        let hostBundles = ["com.apple.MenuBarAgent", "com.apple.controlcenter"]
        var results: [(item: AXUIElement, hostFrame: CGRect)] = []

        for bundleID in hostBundles {
            for app in NSWorkspace.shared.runningApplications where app.bundleIdentifier == bundleID {
                let axApp = AXUIElementCreateApplication(app.processIdentifier)
                AXUIElementSetMessagingTimeout(axApp, axPressTimeoutSeconds)
                var extrasRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(axApp, kAXExtrasMenuBarAttribute as CFString, &extrasRef) == .success,
                      let extras = extrasRef
                else { continue }

                var childrenRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(extras as! AXUIElement, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                      let children = childrenRef as? [AXUIElement]
                else { continue }

                for child in children {
                    let hostFrame = axFrame(of: child)
                    if let ident = axString(child, kAXIdentifierAttribute), !ident.isEmpty {
                        results.append((child, hostFrame))
                    }
                    // macOS 27 MenuBarAgent wraps AXMenuBarItem inside an AXGroup/AXHostingView.
                    var subRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(child, kAXChildrenAttribute as CFString, &subRef) == .success,
                       let subChildren = subRef as? [AXUIElement] {
                        for sub in subChildren {
                            results.append((sub, hostFrame))
                        }
                    }
                }
            }
            if !results.isEmpty {
                break
            }
        }
        return results
    }
}
