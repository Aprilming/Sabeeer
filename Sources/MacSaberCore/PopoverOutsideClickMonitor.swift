import AppKit

/// Reliably dismisses transient `NSPopover` instances on outside clicks, including
/// clicks on the desktop or other applications when Sabeeer is running as a background
/// `.accessory` app and `NSApp.isActive` is `false`.
@MainActor
public final class PopoverOutsideClickMonitor {
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private weak var popover: NSPopover?
    private weak var anchorView: NSView?
    private var onDismiss: (() -> Void)?

    public init() {}

    public func start(
        popover: NSPopover,
        anchorView: NSView?,
        onDismiss: @escaping () -> Void
    ) {
        stop()
        self.popover = popover
        self.anchorView = anchorView
        self.onDismiss = onDismiss

        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            let mouseLocation = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                self?.handleOutsideMouseDown(eventWindow: nil, screenLocation: mouseLocation)
            }
        }

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handleOutsideMouseDown(eventWindow: event.window, screenLocation: NSEvent.mouseLocation)
            return event
        }
    }

    public func stop() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        popover = nil
        anchorView = nil
        onDismiss = nil
    }

    private func handleOutsideMouseDown(eventWindow: NSWindow?, screenLocation: NSPoint) {
        guard let popover, popover.isShown else {
            stop()
            return
        }
        guard let popoverWindow = popover.contentViewController?.view.window else {
            return
        }

        let ownedFrames = Self.collectOwnedFrames(of: popoverWindow)
        let anchorWindow = anchorView?.window
        let anchorScreenRect: NSRect? = {
            guard let anchorView, let anchorWindow else { return nil }
            let rectInWindow = anchorView.convert(anchorView.bounds, to: nil)
            return anchorWindow.convertToScreen(rectInWindow)
        }()

        let isOwnedEventWindow = eventWindow.map {
            Self.isOwnedWindow($0, root: popoverWindow)
        } ?? false

        let isAnchorEventWindow = (eventWindow != nil && anchorWindow != nil && eventWindow === anchorWindow)

        let shouldDismiss = Self.shouldDismiss(
            isTransient: popover.behavior == .transient,
            hasModalWindow: NSApp.modalWindow != nil,
            hasAttachedSheet: popoverWindow.attachedSheet != nil,
            isOwnedEventWindow: isOwnedEventWindow,
            isAnchorEventWindow: isAnchorEventWindow,
            screenLocation: screenLocation,
            ownedFrames: ownedFrames,
            anchorScreenRect: anchorScreenRect
        )

        if shouldDismiss {
            let dismiss = onDismiss
            stop()
            dismiss?()
        }
    }

    /// Pure decision logic for whether a mouse-down event should dismiss a popover.
    public static func shouldDismiss(
        isTransient: Bool,
        hasModalWindow: Bool,
        hasAttachedSheet: Bool,
        isOwnedEventWindow: Bool,
        isAnchorEventWindow: Bool,
        screenLocation: NSPoint,
        ownedFrames: [NSRect],
        anchorScreenRect: NSRect?
    ) -> Bool {
        guard isTransient, !hasModalWindow, !hasAttachedSheet else {
            return false
        }
        if isOwnedEventWindow || isAnchorEventWindow {
            return false
        }
        if ownedFrames.contains(where: { $0.contains(screenLocation) }) {
            return false
        }
        if let anchorScreenRect, anchorScreenRect.contains(screenLocation) {
            return false
        }
        return true
    }

    private static func isOwnedWindow(_ candidate: NSWindow, root: NSWindow) -> Bool {
        if candidate === root {
            return true
        }
        if let sheet = root.attachedSheet, isOwnedWindow(candidate, root: sheet) {
            return true
        }
        for child in root.childWindows ?? [] {
            if isOwnedWindow(candidate, root: child) {
                return true
            }
        }
        return false
    }

    private static func collectOwnedFrames(of root: NSWindow) -> [NSRect] {
        var frames: [NSRect] = [root.frame]
        if let sheet = root.attachedSheet {
            frames.append(contentsOf: collectOwnedFrames(of: sheet))
        }
        for child in root.childWindows ?? [] where child.isVisible {
            frames.append(contentsOf: collectOwnedFrames(of: child))
        }
        return frames
    }
}
