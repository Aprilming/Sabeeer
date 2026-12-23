import AppKit
import CoreGraphics
import Foundation

@_silgen_name("CGSMainConnectionID")
private func _sabeeerCGSMainConnectionID() -> Int32

@_silgen_name("CGSSetConnectionProperty")
private func _sabeeerCGSSetConnectionProperty(
    _ cid: Int32,
    _ targetCID: Int32,
    _ key: CFString,
    _ value: CFTypeRef
) -> CGError

/// Destination anchor for moving a menu bar status item window on macOS 15 and earlier.
public enum MenuBarMoveDestination {
    case leftOfWindow(CGWindowID)
    case rightOfWindow(CGWindowID)

    var targetWindowID: CGWindowID {
        switch self {
        case .leftOfWindow(let wid), .rightOfWindow(let wid):
            return wid
        }
    }
}

/// Moves macOS menu bar status items (`NSStatusItem`) directly via window-targeted CoreGraphics
/// event handshakes — without expanding hidden spacers, without flashing the menu bar,
/// without visible cursor movement (even from background `.accessory` state), and even when
/// the item or target is currently off-screen.
@MainActor
public final class MenuBarItemMover {
    public static let shared = MenuBarItemMover()

    private static let windowIDField = CGEventField(rawValue: 0x33)!
    private static let matchFields: [CGEventField] = [
        .eventSourceUserData,
        .mouseEventWindowUnderMousePointer,
        .mouseEventWindowUnderMousePointerThatCanHandleThisEvent,
        windowIDField,
    ]

    private var didConfigureBackgroundCursor = false

    private init() {
        enableBackgroundCursorControl()
    }

    /// Enables `CGDisplayHideCursor` / `CGDisplayShowCursor` for this process even when it is
    /// not the active foreground application (required for `.accessory` menu bar utilities).
    public func enableBackgroundCursorControl() {
        let cid = _sabeeerCGSMainConnectionID()
        _ = _sabeeerCGSSetConnectionProperty(
            cid,
            cid,
            "SetsCursorInBackground" as CFString,
            kCFBooleanTrue
        )
        didConfigureBackgroundCursor = true
    }

    /// Looks up a window's Quartz frame across all windows (including off-screen hidden status items).
    public nonisolated static func windowFrame(for windowID: CGWindowID) -> CGRect? {
        guard windowID > 0 else { return nil }
        if let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
           let dict = list.first,
           let boundsDict = dict[kCGWindowBounds as String] as? NSDictionary,
           let bounds = CGRect(dictionaryRepresentation: boundsDict) {
            return bounds
        }
        guard let allList = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for dict in allList {
            if let num = (dict[kCGWindowNumber as String] as? NSNumber)?.int64Value,
               CGWindowID(exactly: num) == windowID,
               let boundsDict = dict[kCGWindowBounds as String] as? NSDictionary,
               let bounds = CGRect(dictionaryRepresentation: boundsDict) {
                return bounds
            }
        }
        return nil
    }

    public func isInPosition(windowID: CGWindowID, for destination: MenuBarMoveDestination) -> Bool {
        guard let itemFrame = Self.windowFrame(for: windowID),
              let targetFrame = Self.windowFrame(for: destination.targetWindowID)
        else { return false }
        switch destination {
        case .leftOfWindow:
            return abs(itemFrame.maxX - targetFrame.minX) <= 2
        case .rightOfWindow:
            return abs(itemFrame.minX - targetFrame.maxX) <= 2
        }
    }

    /// Teleports `windowID` (owned by `ownerPID`) immediately to the left or right of the
    /// target window without expanding hidden spacers or visibly moving the mouse cursor.
    public func move(
        windowID: CGWindowID,
        ownerPID: pid_t,
        to destination: MenuBarMoveDestination
    ) async -> Bool {
        guard MenuBarWindowService.isAccessibilityTrusted else { return false }
        guard windowID > 0, destination.targetWindowID > 0, windowID != destination.targetWindowID else {
            return false
        }
        if isInPosition(windowID: windowID, for: destination) {
            return true
        }

        if !didConfigureBackgroundCursor {
            enableBackgroundCursorControl()
        }

        // Wait until the physical left mouse button is released so we never collide with an active drag.
        for _ in 0..<20 where (NSEvent.pressedMouseButtons & 1) != 0 {
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        // Only pause briefly for non-Command modifiers (Command itself is compatible with move events).
        for _ in 0..<10 where !NSEvent.modifierFlags.intersection([.option, .control, .shift]).isEmpty {
            try? await Task.sleep(nanoseconds: 15_000_000)
        }

        guard let initialFrame = Self.windowFrame(for: windowID) else { return false }

        for attempt in 1...4 {
            let moved = await performSingleMoveAttempt(
                windowID: windowID,
                ownerPID: ownerPID,
                to: destination,
                initialFrame: initialFrame
            )
            if moved {
                return true
            }
            if attempt < 4 {
                await wakeUpWindow(windowID: windowID, ownerPID: ownerPID)
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
        }

        return false
    }

    private func performSingleMoveAttempt(
        windowID: CGWindowID,
        ownerPID: pid_t,
        to destination: MenuBarMoveDestination,
        initialFrame: CGRect
    ) async -> Bool {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let combined = CGEventSource(stateID: .combinedSessionState),
              let currentFrame = Self.windowFrame(for: windowID),
              let targetFrame = Self.windowFrame(for: destination.targetWindowID)
        else { return false }

        let permitAll: CGEventFilterMask = [
            .permitLocalMouseEvents,
            .permitLocalKeyboardEvents,
            .permitSystemDefinedEvents,
        ]
        combined.setLocalEventsFilterDuringSuppressionState(permitAll, state: .eventSuppressionStateRemoteMouseDrag)
        combined.setLocalEventsFilterDuringSuppressionState(permitAll, state: .eventSuppressionStateSuppressionInterval)
        combined.localEventsSuppressionInterval = 0

        let startPoint = CGPoint(x: 20_000, y: 20_000)
        let endPoint: CGPoint
        switch destination {
        case .leftOfWindow:
            endPoint = CGPoint(x: targetFrame.minX, y: targetFrame.midY)
        case .rightOfWindow:
            endPoint = CGPoint(x: targetFrame.maxX, y: targetFrame.midY)
        }
        let fallbackPoint = CGPoint(x: currentFrame.midX, y: currentFrame.midY)

        guard let mouseDown = makeMoveEvent(
                type: .leftMouseDown,
                location: startPoint,
                targetWindowID: windowID,
                ownerPID: ownerPID,
                source: source
            ),
            let mouseUp = makeMoveEvent(
                type: .leftMouseUp,
                location: endPoint,
                targetWindowID: destination.targetWindowID,
                ownerPID: ownerPID,
                source: source
            ),
            let fallbackUp = makeMoveEvent(
                type: .leftMouseUp,
                location: fallbackPoint,
                targetWindowID: windowID,
                ownerPID: ownerPID,
                source: source
            )
        else { return false }

        // Keep cursor hidden and mouse decoupled ONLY across the two micro-events (~20-35ms),
        // then immediately warp back & unhide BEFORE any post-move verification polling.
        enableBackgroundCursorControl()
        let savedCursor = CGEvent(source: nil)?.location
        CGAssociateMouseAndMouseCursorPosition(0)
        CGDisplayHideCursor(CGMainDisplayID())

        var eventsDelivered = false
        let downOK = await scrombleEvent(mouseDown, pid: ownerPID)
        if downOK,
           let midFrame = await waitForFrameChange(windowID: windowID, from: currentFrame, timeoutMs: 55) {
            let upOK = await scrombleEvent(mouseUp, pid: ownerPID)
            if upOK {
                _ = await waitForFrameChange(windowID: windowID, from: midFrame, timeoutMs: 60)
                eventsDelivered = true
            } else {
                fallbackUp.post(tap: .cgSessionEventTap)
            }
        } else {
            fallbackUp.post(tap: .cgSessionEventTap)
        }

        if let savedCursor {
            CGWarpMouseCursorPosition(savedCursor)
        }
        CGDisplayShowCursor(CGMainDisplayID())
        CGAssociateMouseAndMouseCursorPosition(1)

        guard eventsDelivered else { return false }

        // Verify WindowServer settled the icon at the target side (cursor is already restored!).
        for _ in 0..<8 {
            if isInPosition(windowID: windowID, for: destination) {
                return true
            }
            if let finalFrame = Self.windowFrame(for: windowID),
               finalFrame != initialFrame,
               finalFrame.minY <= 60,
               let tf = Self.windowFrame(for: destination.targetWindowID) {
                let onRightSide: Bool = switch destination {
                case .leftOfWindow: finalFrame.maxX <= tf.minX + 4
                case .rightOfWindow: finalFrame.minX >= tf.maxX - 4
                }
                if onRightSide {
                    return true
                }
            }
            try? await Task.sleep(nanoseconds: 12_000_000)
        }

        return false
    }

    private func wakeUpWindow(windowID: CGWindowID, ownerPID: pid_t) async {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let frame = Self.windowFrame(for: windowID)
        else { return }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        guard let down = makeMoveEvent(type: .leftMouseDown, location: center, targetWindowID: windowID, ownerPID: ownerPID, source: source),
              let up = makeMoveEvent(type: .leftMouseUp, location: center, targetWindowID: windowID, ownerPID: ownerPID, source: source)
        else { return }

        enableBackgroundCursorControl()
        let savedCursor = CGEvent(source: nil)?.location
        CGAssociateMouseAndMouseCursorPosition(0)
        CGDisplayHideCursor(CGMainDisplayID())
        _ = await scrombleEvent(down, pid: ownerPID)
        _ = await scrombleEvent(up, pid: ownerPID)
        if let savedCursor {
            CGWarpMouseCursorPosition(savedCursor)
        }
        CGDisplayShowCursor(CGMainDisplayID())
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    private func makeMoveEvent(
        type: CGEventType,
        location: CGPoint,
        targetWindowID: CGWindowID,
        ownerPID: pid_t,
        source: CGEventSource
    ) -> CGEvent? {
        guard let event = CGEvent(
            mouseEventSource: source,
            mouseType: type,
            mouseCursorPosition: location,
            mouseButton: .left
        ) else { return nil }

        event.flags = .maskCommand
        let userData = Int64(truncatingIfNeeded: Int(bitPattern: ObjectIdentifier(event)))
        event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(ownerPID))
        event.setIntegerValueField(.eventSourceUserData, value: userData)
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(targetWindowID))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(targetWindowID))
        event.setIntegerValueField(Self.windowIDField, value: Int64(targetWindowID))
        return event
    }

    private func eventsMatch(_ lhs: CGEvent, _ rhs: CGEvent) -> Bool {
        for field in Self.matchFields {
            if lhs.getIntegerValueField(field) != rhs.getIntegerValueField(field) {
                return false
            }
        }
        return true
    }

    /// Synchronized PID ↔ SessionEventTap handshake (same technique used by Ice) that delivers
    /// a window-targeted move event directly to WindowServer and the owning process.
    private func scrombleEvent(_ event: CGEvent, pid: pid_t) async -> Bool {
        guard let nullEvent = CGEvent(source: nil) else { return false }
        let nullUserData = Int64(truncatingIfNeeded: Int(bitPattern: ObjectIdentifier(nullEvent)))
        nullEvent.setIntegerValueField(.eventSourceUserData, value: nullUserData)

        return await withCheckedContinuation { continuation in
            var resumed = false
            var tap1: ScrombleEventTap?
            var tap2: ScrombleEventTap?

            func finish(_ ok: Bool) {
                guard !resumed else { return }
                resumed = true
                tap1?.disable()
                tap2?.disable()
                tap1 = nil
                tap2 = nil
                continuation.resume(returning: ok)
            }

            tap1 = ScrombleEventTap(
                pid: pid,
                location: nil,
                options: .defaultTap,
                types: [nullEvent.type]
            ) { _, type, received in
                if type == .tapDisabledByUserInput || type == .tapDisabledByTimeout {
                    tap1?.enable()
                    return nil
                }
                guard received.getIntegerValueField(.eventSourceUserData) == nullUserData else {
                    return nil
                }
                tap1?.disable()
                event.post(tap: .cgSessionEventTap)
                return nil
            }

            tap2 = ScrombleEventTap(
                pid: nil,
                location: .cgSessionEventTap,
                options: .listenOnly,
                types: [event.type]
            ) { [weak self] _, type, received in
                guard let self else {
                    finish(false)
                    return nil
                }
                if type == .tapDisabledByUserInput || type == .tapDisabledByTimeout {
                    tap2?.enable()
                    return nil
                }
                guard self.eventsMatch(received, event) else {
                    return nil
                }
                guard tap2?.isEnabled == true else {
                    return nil
                }
                tap2?.disable()
                event.postToPid(pid)
                finish(true)
                return nil
            }

            guard tap1?.isValid == true, tap2?.isValid == true else {
                finish(false)
                return
            }

            tap1?.enable()
            tap2?.enable()

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                finish(false)
            }

            nullEvent.postToPid(pid)
        }
    }

    private func waitForFrameChange(windowID: CGWindowID, from initial: CGRect, timeoutMs: Int) async -> CGRect? {
        let iterations = max(1, timeoutMs / 4)
        for _ in 0..<iterations {
            if let current = Self.windowFrame(for: windowID), current != initial {
                return current
            }
            try? await Task.sleep(nanoseconds: 4_000_000)
        }
        return nil
    }
}

private final class ScrombleEventTap {
    private var machPort: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private let handler: (CGEventTapProxy, CGEventType, CGEvent) -> Unmanaged<CGEvent>?

    var isValid: Bool { machPort != nil && runLoopSource != nil }

    var isEnabled: Bool {
        guard let machPort else { return false }
        return CGEvent.tapIsEnabled(tap: machPort)
    }

    init(
        pid: pid_t?,
        location: CGEventTapLocation?,
        options: CGEventTapOptions,
        types: [CGEventType],
        handler: @escaping (CGEventTapProxy, CGEventType, CGEvent) -> Unmanaged<CGEvent>?
    ) {
        self.handler = handler
        let mask: CGEventMask = types.reduce(into: 0) { $0 |= (1 << $1.rawValue) }
        let callback: CGEventTapCallBack = { proxy, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let tap = Unmanaged<ScrombleEventTap>.fromOpaque(refcon).takeUnretainedValue()
            return tap.handler(proxy, type, event)
        }
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        if let pid {
            machPort = CGEvent.tapCreateForPid(
                pid: pid,
                place: .tailAppendEventTap,
                options: options,
                eventsOfInterest: mask,
                callback: callback,
                userInfo: userInfo
            )
        } else if let location {
            machPort = CGEvent.tapCreate(
                tap: location,
                place: .tailAppendEventTap,
                options: options,
                eventsOfInterest: mask,
                callback: callback,
                userInfo: userInfo
            )
        }
        if let machPort {
            runLoopSource = CFMachPortCreateRunLoopSource(nil, machPort, 0)
        }
    }

    func enable() {
        guard let machPort, let runLoopSource else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: machPort, enable: true)
    }

    func disable() {
        guard let machPort, let runLoopSource else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: machPort, enable: false)
    }

    deinit {
        disable()
        if let machPort {
            CFMachPortInvalidate(machPort)
        }
    }
}
