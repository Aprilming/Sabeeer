import AppKit
import Testing
@testable import MacSaberCore

@MainActor
struct PopoverOutsideClickMonitorTests {
    private let popoverFrame = NSRect(x: 900, y: 500, width: 296, height: 420)
    private let childFrame = NSRect(x: 1200, y: 760, width: 260, height: 140)
    private let anchorFrame = NSRect(x: 1020, y: 924, width: 38, height: 22)

    @Test func dismissesOnClickOutsideAllOwnedFramesAndAnchor() {
        let shouldDismiss = PopoverOutsideClickMonitor.shouldDismiss(
            isTransient: true,
            hasModalWindow: false,
            hasAttachedSheet: false,
            isOwnedEventWindow: false,
            isAnchorEventWindow: false,
            screenLocation: NSPoint(x: 400, y: 400),
            ownedFrames: [popoverFrame, childFrame],
            anchorScreenRect: anchorFrame
        )
        #expect(shouldDismiss)
    }

    @Test func doesNotDismissWhenClickInsidePopoverFrame() {
        let shouldDismiss = PopoverOutsideClickMonitor.shouldDismiss(
            isTransient: true,
            hasModalWindow: false,
            hasAttachedSheet: false,
            isOwnedEventWindow: false,
            isAnchorEventWindow: false,
            screenLocation: NSPoint(x: 1000, y: 700),
            ownedFrames: [popoverFrame],
            anchorScreenRect: anchorFrame
        )
        #expect(!shouldDismiss)
    }

    @Test func doesNotDismissWhenClickInsideChildPopoverFrame() {
        let shouldDismiss = PopoverOutsideClickMonitor.shouldDismiss(
            isTransient: true,
            hasModalWindow: false,
            hasAttachedSheet: false,
            isOwnedEventWindow: false,
            isAnchorEventWindow: false,
            screenLocation: NSPoint(x: 1260, y: 800),
            ownedFrames: [popoverFrame, childFrame],
            anchorScreenRect: anchorFrame
        )
        #expect(!shouldDismiss)
    }

    @Test func doesNotDismissWhenClickInsideAnchorButton() {
        let shouldDismiss = PopoverOutsideClickMonitor.shouldDismiss(
            isTransient: true,
            hasModalWindow: false,
            hasAttachedSheet: false,
            isOwnedEventWindow: false,
            isAnchorEventWindow: false,
            screenLocation: NSPoint(x: 1035, y: 935),
            ownedFrames: [popoverFrame],
            anchorScreenRect: anchorFrame
        )
        #expect(!shouldDismiss)
    }

    @Test func doesNotDismissWhenEventTargetsAnchorOrOwnedWindow() {
        #expect(
            !PopoverOutsideClickMonitor.shouldDismiss(
                isTransient: true,
                hasModalWindow: false,
                hasAttachedSheet: false,
                isOwnedEventWindow: true,
                isAnchorEventWindow: false,
                screenLocation: NSPoint(x: 10, y: 10),
                ownedFrames: [popoverFrame],
                anchorScreenRect: anchorFrame
            )
        )
        #expect(
            !PopoverOutsideClickMonitor.shouldDismiss(
                isTransient: true,
                hasModalWindow: false,
                hasAttachedSheet: false,
                isOwnedEventWindow: false,
                isAnchorEventWindow: true,
                screenLocation: NSPoint(x: 10, y: 10),
                ownedFrames: [popoverFrame],
                anchorScreenRect: anchorFrame
            )
        )
    }

    @Test func doesNotDismissWhenNotTransientOrModalOrSheetActive() {
        #expect(
            !PopoverOutsideClickMonitor.shouldDismiss(
                isTransient: false,
                hasModalWindow: false,
                hasAttachedSheet: false,
                isOwnedEventWindow: false,
                isAnchorEventWindow: false,
                screenLocation: NSPoint(x: 100, y: 100),
                ownedFrames: [popoverFrame],
                anchorScreenRect: anchorFrame
            )
        )
        #expect(
            !PopoverOutsideClickMonitor.shouldDismiss(
                isTransient: true,
                hasModalWindow: true,
                hasAttachedSheet: false,
                isOwnedEventWindow: false,
                isAnchorEventWindow: false,
                screenLocation: NSPoint(x: 100, y: 100),
                ownedFrames: [popoverFrame],
                anchorScreenRect: anchorFrame
            )
        )
        #expect(
            !PopoverOutsideClickMonitor.shouldDismiss(
                isTransient: true,
                hasModalWindow: false,
                hasAttachedSheet: true,
                isOwnedEventWindow: false,
                isAnchorEventWindow: false,
                screenLocation: NSPoint(x: 100, y: 100),
                ownedFrames: [popoverFrame],
                anchorScreenRect: anchorFrame
            )
        )
    }
}
