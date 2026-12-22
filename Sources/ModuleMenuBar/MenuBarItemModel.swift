import AppKit
import CoreGraphics
import Foundation
import MacSaberShared

public struct MenuBarStatusItemInfo: Identifiable {
    public var id: String
    public let windowID: CGWindowID
    public let ownerPID: pid_t
    public let ownerName: String
    public let bundleIdentifier: String?
    public let windowName: String
    public let displayName: String
    public let frame: CGRect
    public let isOnScreen: Bool
    public let isSystemFixed: Bool
    public var section: MenuBarItemSection
    public let appIcon: NSImage
    public let menuBarSnapshot: NSImage?

    public init(
        id: String,
        windowID: CGWindowID,
        ownerPID: pid_t,
        ownerName: String,
        bundleIdentifier: String?,
        windowName: String,
        displayName: String,
        frame: CGRect,
        isOnScreen: Bool,
        isSystemFixed: Bool,
        section: MenuBarItemSection,
        appIcon: NSImage,
        menuBarSnapshot: NSImage?
    ) {
        self.id = id
        self.windowID = windowID
        self.ownerPID = ownerPID
        self.ownerName = ownerName
        self.bundleIdentifier = bundleIdentifier
        self.windowName = windowName
        self.displayName = displayName
        self.frame = frame
        self.isOnScreen = isOnScreen
        self.isSystemFixed = isSystemFixed
        self.section = section
        self.appIcon = appIcon
        self.menuBarSnapshot = menuBarSnapshot
    }
}
