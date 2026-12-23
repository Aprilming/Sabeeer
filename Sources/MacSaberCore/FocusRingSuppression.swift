import AppKit
import SwiftUI

public extension View {
    /// Suppresses macOS default focus ring effects on SwiftUI controls (buttons, pickers,
    /// toggles, etc.) while keeping normal interaction and text editing intact.
    @ViewBuilder
    func sabeeerDisableFocusRing() -> some View {
        if #available(macOS 14.0, *) {
            self.focusEffectDisabled()
        } else {
            self
        }
    }
}

public extension NSWindow {
    /// Clears AppKit's auto-assigned initial first responder so opening a window or popover
    /// does not leave an unintended focus ring on the first button/control.
    @MainActor
    func sabeeerClearInitialFocus() {
        initialFirstResponder = nil
        if !(firstResponder is NSTextView) {
            makeFirstResponder(nil)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, !(self.firstResponder is NSTextView) else { return }
            self.makeFirstResponder(nil)
        }
    }
}

public extension NSPopover {
    /// Clears AppKit's auto-assigned initial first responder inside the popover window.
    @MainActor
    func sabeeerClearInitialFocus() {
        contentViewController?.view.window?.sabeeerClearInitialFocus()
    }
}

public extension NSButton {
    /// Disables system focus ring and prevents the button from taking keyboard first responder.
    func sabeeerDisableFocusRing() {
        focusRingType = .none
        refusesFirstResponder = true
    }
}
