import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import MacSaberShared

public enum MenuBarWindowService {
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
    public static func menuBarLeftBoundaryX() -> CGFloat {
        var leftBoundary: CGFloat = 340

        // Account for MacBook notch right edge if available
        if let mainScreen = NSScreen.main,
           let auxRight = mainScreen.auxiliaryTopRightArea,
           auxRight.minX > 0 {
            leftBoundary = max(leftBoundary, auxRight.minX + 4)
        }

        if isAccessibilityTrusted, let front = NSWorkspace.shared.frontmostApplication {
            let axApp = AXUIElementCreateApplication(front.processIdentifier)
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
                        leftBoundary = max(leftBoundary, maxX + 8)
                    }
                }
            }
        }

        return leftBoundary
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

    /// Scans all macOS status bar windows (`kCGStatusWindowLevel`), falling back to
    /// Accessibility (`kAXExtrasMenuBarAttribute`) on macOS versions where CGWindowList
    /// no longer exposes status bar item windows.
    public static func scanMenuBarItems(
        excludingWindowNumbers: Set<CGWindowID>,
        excludingFrames: [CGRect] = [],
        captureSnapshots: Bool = true
    ) -> [MenuBarStatusItemInfo] {
        let cgResults = scanMenuBarItemsViaCGWindowList(
            excludingWindowNumbers: excludingWindowNumbers,
            captureSnapshots: captureSnapshots
        )
        if !cgResults.isEmpty {
            return cgResults
        }
        return scanMenuBarItemsViaAccessibility(excludingFrames: excludingFrames)
    }

    private static func scanMenuBarItemsViaCGWindowList(
        excludingWindowNumbers: Set<CGWindowID>,
        captureSnapshots: Bool
    ) -> [MenuBarStatusItemInfo] {
        let statusLevel = Int(CGWindowLevelForKey(.statusWindow))

        guard let allList = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        let onScreenList = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
        var onScreenIDs = Set<CGWindowID>()
        for dict in onScreenList {
            if let num = (dict[kCGWindowNumber as String] as? NSNumber)?.int64Value,
               let wid = CGWindowID(exactly: num) {
                onScreenIDs.insert(wid)
            }
        }

        let canCapture = captureSnapshots && isScreenRecordingGranted
        var results: [MenuBarStatusItemInfo] = []

        for dict in allList {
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
            guard bounds.width >= 2, bounds.width <= 320,
                  bounds.height >= 10, bounds.height <= 48,
                  bounds.minY >= -5, bounds.minY <= 60
            else { continue }

            let ownerPID = (dict[kCGWindowOwnerPID as String] as? pid_t) ?? 0
            let ownerName = (dict[kCGWindowOwnerName as String] as? String) ?? ""
            let windowName = (dict[kCGWindowName as String] as? String) ?? ""

            // Skip internal WindowServer / empty system overlays
            if ownerName == "Window Server" || ownerName == "WindowServer" { continue }
            if ownerName.isEmpty && windowName.isEmpty { continue }

            let app = NSRunningApplication(processIdentifier: ownerPID)
            let bundleID = app?.bundleIdentifier

            // Check if this is a system-fixed (non-movable) status item
            let isSystemFixed = isFixedSystemItem(bundleID: bundleID, ownerName: ownerName, windowName: windowName)

            let displayName = resolveDisplayName(
                bundleID: bundleID,
                ownerName: ownerName,
                windowName: windowName,
                app: app
            )
            let icon = resolveIcon(
                bundleID: bundleID,
                ownerName: ownerName,
                windowName: windowName,
                app: app
            )

            let isOnScreen = onScreenIDs.contains(windowNum) && bounds.maxX > 0
            var snapshot: NSImage?
            if canCapture && isOnScreen {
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
        excludingFrames: [CGRect]
    ) -> [MenuBarStatusItemInfo] {
        guard isAccessibilityTrusted else { return [] }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        var results: [MenuBarStatusItemInfo] = []

        for app in NSWorkspace.shared.runningApplications {
            let pid = app.processIdentifier
            let axApp = AXUIElementCreateApplication(pid)
            var extrasRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, kAXExtrasMenuBarAttribute as CFString, &extrasRef) == .success,
                  let extras = extrasRef
            else { continue }

            var childrenRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(extras as! AXUIElement, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                  let children = childrenRef as? [AXUIElement],
                  !children.isEmpty
            else { continue }

            let ownerName = app.localizedName ?? ""
            let bundleID = app.bundleIdentifier

            // 按屏幕 X 排序，保证同一 App 多个状态项的序号稳定
            let orderedChildren = children.sorted { axFrame(of: $0).minX < axFrame(of: $1).minX }
            for child in orderedChildren {
                let bounds = axFrame(of: child)
                // Skip spacer windows or tiny invisible 0-4px placeholders
                guard bounds.width >= 6, bounds.width <= 320,
                      bounds.height >= 10, bounds.height <= 48
                else { continue }

                let title = axString(child, kAXTitleAttribute) ?? ""
                let desc = axString(child, kAXDescriptionAttribute) ?? ""
                let ident = axString(child, kAXIdentifierAttribute) ?? ""
                let subrole = axString(child, kAXSubroleAttribute) ?? ""

                // Exclude our own organizer control/separator/battery status items
                if pid == ownPID {
                    if desc == "菜单栏收纳" || desc == "SabeeerSpacer" || ident == "SabeeerSpacer" || desc == "Sabeeer 电池电量与充电控制" { continue }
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
                    app: app
                )
                let icon = resolveIcon(
                    bundleID: bundleID,
                    ownerName: ownerName,
                    windowName: windowName,
                    app: app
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
        guard windowID > 0,
              let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
              let dict = list.first,
              let boundsDict = dict[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: boundsDict)
        else { return nil }
        return bounds
    }

    public static func currentFrame(for item: MenuBarStatusItemInfo) -> CGRect? {
        if item.windowID > 0, let frame = currentFrame(for: item.windowID) {
            return frame
        }
        guard isAccessibilityTrusted else { return nil }
        let axApp = AXUIElementCreateApplication(item.ownerPID)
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
            guard bounds.width >= 6, bounds.width <= 320, bounds.height >= 10, bounds.height <= 48 else { continue }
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
        if bundleID == "com.apple.MenuBarAgent" || subrole == "AXHostingView" {
            return true
        }
        if bundleID == "com.apple.controlcenter" {
            let lower = windowName.lowercased()
            if lower.contains("bentobox") || lower.contains("clock") {
                return true
            }
        }
        if bundleID == "com.apple.Siri" || ownerName == "Siri" {
            return true
        }
        if bundleID == "com.apple.Spotlight" || ownerName == "Spotlight" {
            return true
        }
        if bundleID == "com.apple.notificationcenterui" {
            return true
        }
        if bundleID == "com.apple.systemuiserver" && windowName.lowercased().contains("timemachine") {
            return true
        }
        return false
    }

    private static func resolveDisplayName(
        bundleID: String?,
        ownerName: String,
        windowName: String,
        app: NSRunningApplication?
    ) -> String {
        if bundleID == "com.apple.controlcenter" {
            let lower = windowName.lowercased()
            if lower.contains("wifi") { return "Wi-Fi" }
            if lower.contains("bluetooth") { return "蓝牙" }
            if lower.contains("battery") { return "电池" }
            if lower.contains("sound") || lower.contains("audio") { return "声音" }
            if lower.contains("focus") { return "专注模式" }
            if lower.contains("nowplaying") { return "播放中" }
            if lower.contains("screenmirroring") { return "屏幕镜像" }
            if lower.contains("airdrop") { return "隔空投送" }
            if lower.contains("clock") { return "时钟" }
            if lower.contains("bentobox") { return "控制中心" }
            if !windowName.isEmpty { return windowName }
        }
        if bundleID == "com.apple.TextInputMenuAgent" || ownerName == "TextInputMenuAgent" {
            return "输入法"
        }
        if let localized = app?.localizedName, !localized.isEmpty {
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
        app: NSRunningApplication?
    ) -> NSImage {
        if bundleID == "com.apple.controlcenter" {
            let lower = windowName.lowercased()
            if lower.contains("wifi") {
                return makeBadgeIcon(symbol: "wifi", background: .systemBlue)
            }
            if lower.contains("bluetooth") {
                return makeBadgeIcon(symbol: "wave.3.right", background: .systemBlue)
            }
            if lower.contains("battery") {
                return makeBadgeIcon(symbol: "battery.100.bolt", background: .systemGreen)
            }
            if lower.contains("sound") || lower.contains("audio") {
                return makeBadgeIcon(symbol: "speaker.wave.2.fill", background: .systemPink)
            }
            if lower.contains("focus") {
                return makeBadgeIcon(symbol: "moon.fill", background: .systemIndigo)
            }
            if lower.contains("nowplaying") {
                return makeBadgeIcon(symbol: "play.fill", background: .systemRed)
            }
            if lower.contains("screenmirroring") {
                return makeBadgeIcon(symbol: "rectangle.on.rectangle", background: .systemBlue)
            }
        }
        if bundleID == "com.apple.TextInputMenuAgent" || ownerName == "TextInputMenuAgent" {
            return makeBadgeIcon(symbol: "globe", background: .systemBlue)
        }
        if let icon = app?.icon {
            return icon
        }
        return makeBadgeIcon(symbol: "app.fill", background: .systemGray)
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

    /// Performs a macOS native Command + Drag in Quartz screen coordinates (origin top-left)
    /// to move a menu bar status item to a new horizontal position.
    public static func performCommandDrag(from start: CGPoint, to end: CGPoint) async -> Bool {
        guard isAccessibilityTrusted else { return false }
        let originalCursor = CGEvent(source: nil)?.location

        guard let source = CGEventSource(stateID: .hidSystemState) else { return false }
        source.localEventsSuppressionInterval = 0

        // Move cursor to the item's center
        if let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: start, mouseButton: .left) {
            move.post(tap: .cghidEventTap)
        }
        try? await Task.sleep(nanoseconds: 40_000_000)

        // Command + Left Mouse Down
        if let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: start, mouseButton: .left) {
            down.flags = .maskCommand
            down.setIntegerValueField(.mouseEventClickState, value: 1)
            down.post(tap: .cghidEventTap)
        }
        try? await Task.sleep(nanoseconds: 60_000_000)

        // Smooth drag steps across the menu bar
        let distance = hypot(end.x - start.x, end.y - start.y)
        let steps = max(12, min(40, Int(distance / 18)))
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let pt = CGPoint(
                x: start.x + (end.x - start.x) * t,
                y: start.y + (end.y - start.y) * t
            )
            if let drag = CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: pt, mouseButton: .left) {
                drag.flags = .maskCommand
                drag.post(tap: .cghidEventTap)
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        try? await Task.sleep(nanoseconds: 50_000_000)

        // Left Mouse Up
        if let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: end, mouseButton: .left) {
            up.flags = .maskCommand
            up.setIntegerValueField(.mouseEventClickState, value: 1)
            up.post(tap: .cghidEventTap)
        }
        try? await Task.sleep(nanoseconds: 40_000_000)

        // Restore cursor with cleared modifier flags
        if let originalCursor {
            CGWarpMouseCursorPosition(originalCursor)
            CGAssociateMouseAndMouseCursorPosition(1)
            if let resetMove = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: originalCursor, mouseButton: .left) {
                resetMove.flags = []
                resetMove.post(tap: .cghidEventTap)
            }
        }

        return true
    }

    /// Synthesizes a left or right click at a Quartz screen coordinate (origin top-left).
    /// The cursor is warped to `point` for the click and returned to its original position afterwards.
    public static func synthesizeClick(at point: CGPoint, rightClick: Bool = false) async -> Bool {
        guard isAccessibilityTrusted else { return false }
        guard let source = CGEventSource(stateID: .hidSystemState) else { return false }
        let originalCursor = CGEvent(source: nil)?.location

        let downType: CGEventType = rightClick ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = rightClick ? .rightMouseUp : .leftMouseUp
        let button: CGMouseButton = rightClick ? .right : .left

        if let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: button) {
            move.post(tap: .cghidEventTap)
        }
        try? await Task.sleep(nanoseconds: 25_000_000)

        if let down = CGEvent(mouseEventSource: source, mouseType: downType, mouseCursorPosition: point, mouseButton: button) {
            down.post(tap: .cghidEventTap)
        }
        try? await Task.sleep(nanoseconds: 35_000_000)

        if let up = CGEvent(mouseEventSource: source, mouseType: upType, mouseCursorPosition: point, mouseButton: button) {
            up.post(tap: .cghidEventTap)
        }

        if let originalCursor {
            CGWarpMouseCursorPosition(originalCursor)
        }
        return true
    }

    /// Performs the accessibility "press" (left click) or "show menu" (right click)
    /// action on a menu bar status item directly, without moving the real cursor.
    public static func performAXPress(for item: MenuBarStatusItemInfo, rightClick: Bool) -> Bool {
        guard isAccessibilityTrusted else { return false }
        let axApp = AXUIElementCreateApplication(item.ownerPID)
        var extrasRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXExtrasMenuBarAttribute as CFString, &extrasRef) == .success,
              let extras = extrasRef
        else { return false }

        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(extras as! AXUIElement, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement], !children.isEmpty
        else { return false }

        let prefix = stablePrefix(bundleID: item.bundleIdentifier, ownerName: item.ownerName)
        let orderedChildren = children.sorted { axFrame(of: $0).minX < axFrame(of: $1).minX }
        var counts: [String: Int] = [:]
        for child in orderedChildren {
            let bounds = axFrame(of: child)
            guard bounds.width >= 6, bounds.width <= 320, bounds.height >= 10, bounds.height <= 48 else { continue }
            let count = counts[prefix, default: 0]
            counts[prefix] = count + 1
            guard "\(prefix)::item\(count)" == item.id else { continue }

            let wantedAction = rightClick ? "AXShowMenu" : "AXPress"
            var namesRef: CFArray?
            guard AXUIElementCopyActionNames(child, &namesRef) == .success,
                  let names = namesRef as? [String], names.contains(wantedAction)
            else { return false }
            return AXUIElementPerformAction(child, wantedAction as CFString) == .success
        }
        return false
    }
}
