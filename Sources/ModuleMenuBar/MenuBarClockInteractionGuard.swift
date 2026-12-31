import AppKit
import CoreGraphics
import Foundation

/// Pure geometry helpers for computing the menu bar Clock hot zones in AppKit screen coordinates.
enum MenuBarClockHotZoneGeometry {
    struct ScreenGeometry: Equatable {
        let frame: CGRect
        let visibleFrame: CGRect
    }

    static let defaultFallbackWidth: CGFloat = 120
    static let defaultFallbackMenuBarHeight: CGFloat = 38
    static let leftPadding: CGFloat = 8
    static let bottomPadding: CGFloat = 6

    /// Converts a Quartz screen rect (origin top-left of primary screen) to AppKit screen coordinates
    /// (origin bottom-left of primary screen).
    static func appKitRect(fromQuartz quartzRect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: quartzRect.origin.x,
            y: primaryScreenHeight - quartzRect.origin.y - quartzRect.size.height,
            width: quartzRect.size.width,
            height: quartzRect.size.height
        )
    }

    /// Computes AppKit-coordinate hot zones covering the menu bar Clock on every screen.
    /// When `axClockQuartzRect` is available, its exact bounds are used on its screen (clamped so
    /// it never overlaps `axControlCenterQuartzRect`) and its right-edge span is reused on other
    /// displays. Otherwise a right-edge fallback width is used.
    static func computeHotZones(
        screens: [ScreenGeometry],
        primaryScreenHeight: CGFloat,
        axClockQuartzRect: CGRect?,
        axControlCenterQuartzRect: CGRect?,
        fallbackWidth: CGFloat = defaultFallbackWidth
    ) -> [CGRect] {
        guard !screens.isEmpty else { return [] }

        let axClockAppKit: CGRect? = axClockQuartzRect.flatMap { rect in
            guard rect.width >= 10, rect.height >= 10 else { return nil }
            return appKitRect(fromQuartz: rect, primaryScreenHeight: primaryScreenHeight)
        }
        let axCCAppKit: CGRect? = axControlCenterQuartzRect.flatMap { rect in
            guard rect.width >= 10, rect.height >= 10 else { return nil }
            return appKitRect(fromQuartz: rect, primaryScreenHeight: primaryScreenHeight)
        }

        let preferredSpanFromRight: CGFloat? = axClockAppKit.flatMap { clock in
            guard let ownerScreen = screens.first(where: { screen in
                clock.midX >= screen.frame.minX &&
                clock.midX <= screen.frame.maxX &&
                clock.maxY >= screen.frame.maxY - 80 &&
                clock.minY <= screen.frame.maxY + 4
            }) else { return nil }
            let rawSpan = ownerScreen.frame.maxX - clock.minX
            return min(max(rawSpan, 36), 260)
        }

        return screens.map { screen in
            let rawBarHeight = screen.frame.maxY - screen.visibleFrame.maxY
            let menuBarHeight: CGFloat = (rawBarHeight >= 18 && rawBarHeight <= 72)
                ? rawBarHeight
                : defaultFallbackMenuBarHeight
            let minY = screen.frame.maxY - menuBarHeight - bottomPadding
            let height = menuBarHeight + bottomPadding

            if let clock = axClockAppKit,
               clock.midX >= screen.frame.minX,
               clock.midX <= screen.frame.maxX,
               clock.maxY >= screen.frame.maxY - 80,
               clock.minY <= screen.frame.maxY + 4 {
                var minX = clock.minX - leftPadding
                if let cc = axCCAppKit,
                   cc.midX >= screen.frame.minX,
                   cc.midX <= screen.frame.maxX,
                   cc.maxX <= clock.minX {
                    minX = max(minX, cc.maxX + 2)
                }
                minX = max(screen.frame.minX, minX)
                return CGRect(
                    x: minX,
                    y: minY,
                    width: max(1, screen.frame.maxX - minX),
                    height: height
                )
            }

            let span = (preferredSpanFromRight ?? fallbackWidth) + leftPadding
            let minX = max(screen.frame.minX, screen.frame.maxX - span)
            return CGRect(
                x: minX,
                y: minY,
                width: max(1, screen.frame.maxX - minX),
                height: height
            )
        }
    }
}

/// Temporarily suspends `MBAssessmentModeAssertion` ONLY when the user clicks the macOS
/// menu bar Clock so clicking the Clock opens Notification Center normally on macOS 26/27,
/// without ever disturbing or shifting the menu bar on pointer hover/movement.
///
/// Why this is needed:
/// Holding `MBAssessmentModeAssertion` puts `MenuBarAgent` / `ControlCenter` into assessment
/// visibility-restriction mode, which causes ControlCenter to dismiss Clock clicks instead of
/// forwarding them to Notification Center. Releasing the assertion on `leftMouseDown` inside
/// the Clock zone, replaying the Clock press via Accessibility, and resuming after a short
/// hold restores Clock clicks while keeping the menu bar completely stationary during hover.
@MainActor
final class MenuBarClockInteractionGuard {
    private(set) var isSuspended: Bool = false
    private(set) var cachedHotZones: [CGRect] = []

    private let postClickHoldSeconds: TimeInterval
    private let onSuspend: () -> Void
    private let onResume: () -> Void
    private let isAssertionCurrentlyActive: () -> Bool
    private let onReplayClockClick: () -> Void

    private var mouseClickMonitor: Any?
    private var screenObserver: NSObjectProtocol?
    private var resumeTimer: Timer?
    private var isStarted = false

    init(
        postClickHoldSeconds: TimeInterval = 0.35,
        isAssertionCurrentlyActive: @escaping () -> Bool,
        onSuspend: @escaping () -> Void,
        onResume: @escaping () -> Void,
        onReplayClockClick: @escaping () -> Void = {}
    ) {
        self.postClickHoldSeconds = postClickHoldSeconds
        self.isAssertionCurrentlyActive = isAssertionCurrentlyActive
        self.onSuspend = onSuspend
        self.onResume = onResume
        self.onReplayClockClick = onReplayClockClick
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        refreshHotZones()

        mouseClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] _ in
            guard let self else { return }
            let loc = NSEvent.mouseLocation
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self.handleMouseDown(at: loc, isLeftClick: true)
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.handleMouseDown(at: loc, isLeftClick: true)
                }
            }
        }

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshHotZones()
            }
        }
    }

    func stop() {
        isStarted = false

        if let mouseClickMonitor {
            NSEvent.removeMonitor(mouseClickMonitor)
            self.mouseClickMonitor = nil
        }
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        resumeTimer?.invalidate()
        resumeTimer = nil
        isSuspended = false
    }

    func refreshHotZones() {
        let screens = NSScreen.screens
        let primaryHeight = screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 0
        let geometries = screens.map {
            MenuBarClockHotZoneGeometry.ScreenGeometry(frame: $0.frame, visibleFrame: $0.visibleFrame)
        }
        let frames = MenuBarWindowService.menuBarAgentClockAndControlCenterFrames()
        cachedHotZones = MenuBarClockHotZoneGeometry.computeHotZones(
            screens: geometries,
            primaryScreenHeight: primaryHeight,
            axClockQuartzRect: frames.clock,
            axControlCenterQuartzRect: frames.controlCenter
        )
    }

    /// Allows tests to inject deterministic hot zones without querying `NSScreen` or AX.
    func setHotZonesForTesting(_ zones: [CGRect]) {
        cachedHotZones = zones
    }

    func handleMouseDown(at location: CGPoint, isLeftClick: Bool) {
        guard isLeftClick, cachedHotZones.contains(where: { $0.contains(location) }) else { return }

        if !isSuspended && isAssertionCurrentlyActive() {
            isSuspended = true
            onSuspend()
            onReplayClockClick()
            scheduleResume(after: postClickHoldSeconds)
        } else if isSuspended {
            // Already suspended (e.g. rapid second click on Clock): extend hold window,
            // let macOS handle the click natively without replaying AXPress.
            scheduleResume(after: postClickHoldSeconds)
        }
    }

    /// Triggers the pending resume immediately (exposed for unit tests).
    func completePendingResumeNow() {
        resumeTimer?.invalidate()
        resumeTimer = nil
        guard isSuspended else { return }
        isSuspended = false
        onResume()
    }

    private func scheduleResume(after delay: TimeInterval) {
        resumeTimer?.invalidate()
        resumeTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.resumeTimer = nil
                guard self.isSuspended else { return }
                self.isSuspended = false
                self.onResume()
            }
        }
    }
}
