import AppKit
import Combine
import MacSaberCore
import MacSaberShared
import SwiftUI

@MainActor
public final class ScreenshotModule: ToolModule {
    public let id = "screenshot"
    public let displayName = "截图与录屏"
    public let subtitle = "区域截图、批注、贴图 Pin、长截图、OCR 与区域录屏"
    public let symbolName = "camera.viewfinder"

    private let captureSession = CaptureSessionController()
    private let scrollingCapture = ScrollingCaptureController()
    private let screenRecorder = ScreenRecorderController()
    private var hotkeyCancellable: AnyCancellable?
    private let hotkeyRegistrationName = "screenshot_capture"
    private let onOpenSettings: (() -> Void)?

    public var isEnabled: Bool {
        get { ConfigStore.shared.config.screenshot.enabled }
        set { ConfigStore.shared.config.screenshot.enabled = newValue }
    }

    public init(onOpenSettings: (() -> Void)? = nil) {
        self.onOpenSettings = onOpenSettings
    }

    public func start() {
        _ = ScreenshotHistoryStore.shared
        ScreenshotHistoryStore.shared.pruneIfNeeded()
        registerHotkey()
        hotkeyCancellable = ConfigStore.shared.$config
            .map(\.screenshot.hotkey)
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.registerHotkey()
            }
    }

    public func stop() {
        hotkeyCancellable?.cancel()
        hotkeyCancellable = nil
        HotkeyManager.shared.unregister(name: hotkeyRegistrationName)
        captureSession.cancelAll()
        scrollingCapture.stopAndCleanup()
        screenRecorder.cancelRecording()
    }

    private func registerHotkey() {
        HotkeyManager.shared.unregister(name: hotkeyRegistrationName)
        guard isEnabled else { return }
        let hotkey = ConfigStore.shared.config.screenshot.hotkey
        HotkeyManager.shared.register(name: hotkeyRegistrationName, hotkey: hotkey) { [weak self] in
            self?.triggerCapture()
        }
    }

    public func triggerCapture() {
        guard isEnabled else { return }
        if scrollingCapture.isRunning {
            scrollingCapture.stopAndCleanup()
            return
        }
        if screenRecorder.isRecording {
            return
        }
        captureSession.beginCapture { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .cancelled:
                break
            case let .startScrollCapture(screen, rect, initialImage):
                self.scrollingCapture.start(screen: screen, displayLocalRect: rect, initialImage: initialImage)
            case let .startRecording(screen, rect, formatOverride):
                self.screenRecorder.startRecording(screen: screen, displayLocalRect: rect, formatOverride: formatOverride)
            }
        }
    }

    public func pinClipboardImage() {
        _ = PinnedWindowManager.shared.pinClipboardImage()
    }

    public func closeAllPins() {
        PinnedWindowManager.shared.closeAll()
    }

    public func makeSettingsView() -> AnyView {
        AnyView(ScreenshotSettingsView(module: self))
    }

    public func makeMenuBarItems() -> [NSMenuItem] {
        let hotkeyText = ConfigStore.shared.config.screenshot.hotkey.displayString
        let captureItem = NSMenuItem(
            title: "区域截图 / 录屏 (\(hotkeyText))",
            action: #selector(handleCaptureAction),
            keyEquivalent: ""
        )
        captureItem.target = self

        let pinClipItem = NSMenuItem(
            title: "贴图剪贴板图片 (Pin)",
            action: #selector(handlePinClipboardAction),
            keyEquivalent: ""
        )
        pinClipItem.target = self

        let historyCount = ScreenshotHistoryStore.shared.items.count
        let historyItem = NSMenuItem(
            title: historyCount > 0 ? "查看截图记录 (\(historyCount))" : "查看截图记录",
            action: #selector(handleOpenHistory),
            keyEquivalent: ""
        )
        historyItem.target = self

        var items = [captureItem, pinClipItem, historyItem]
        if PinnedWindowManager.shared.count > 0 {
            let closePins = NSMenuItem(
                title: "关闭全部贴图 (\(PinnedWindowManager.shared.count))",
                action: #selector(handleCloseAllPins),
                keyEquivalent: ""
            )
            closePins.target = self
            items.append(closePins)
        }
        return items
    }

    @objc private func handleCaptureAction() {
        triggerCapture()
    }

    @objc private func handlePinClipboardAction() {
        pinClipboardImage()
    }

    @objc private func handleOpenHistory() {
        onOpenSettings?()
    }

    @objc private func handleCloseAllPins() {
        closeAllPins()
    }
}
