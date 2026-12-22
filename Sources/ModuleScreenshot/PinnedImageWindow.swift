import AppKit
import CoreGraphics
import Foundation
import MacSaberCore
import MacSaberShared

@MainActor
public final class PinnedWindowManager {
    public static let shared = PinnedWindowManager()

    private var panels: [PinnedImagePanel] = []

    public var count: Int { panels.count }

    private init() {}

    @discardableResult
    public func pin(cgImage: CGImage, pointSize: NSSize, originAppKit: NSPoint? = nil) -> PinnedImagePanel {
        let panel = PinnedImagePanel(cgImage: cgImage, basePointSize: pointSize, originAppKit: originAppKit) { [weak self] closed in
            self?.panels.removeAll { $0 === closed }
        }
        panels.append(panel)
        panel.orderFrontRegardless()
        return panel
    }

    /// Pins whatever image is currently on the macOS clipboard (Snipaste-style).
    @discardableResult
    public func pinClipboardImage() -> Bool {
        let pb = NSPasteboard.general
        guard let img = NSImage(pasteboard: pb) else { return false }
        var rect = NSRect(origin: .zero, size: img.size)
        guard let cg = img.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return false }
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let ptSize = NSSize(
            width: max(40, CGFloat(cg.width) / scale),
            height: max(40, CGFloat(cg.height) / scale)
        )
        pin(cgImage: cg, pointSize: ptSize, originAppKit: nil)
        return true
    }

    public func closeAll() {
        let copy = panels
        panels.removeAll()
        for p in copy {
            p.orderOut(nil)
        }
    }
}

public final class PinnedImagePanel: NSPanel {
    private let cgImage: CGImage
    private let basePointSize: NSSize
    private var zoomScale: CGFloat = 1.0
    private var contentOpacity: CGFloat = 1.0
    private let onClosed: (PinnedImagePanel) -> Void
    private var contentViewRef: PinnedImageContentView?

    override public var canBecomeKey: Bool { true }
    override public var canBecomeMain: Bool { false }

    public init(
        cgImage: CGImage,
        basePointSize: NSSize,
        originAppKit: NSPoint?,
        onClosed: @escaping (PinnedImagePanel) -> Void
    ) {
        self.cgImage = cgImage
        self.basePointSize = basePointSize
        self.onClosed = onClosed

        let clampedSize = Self.initialClampedSize(basePointSize)
        let origin: NSPoint
        if let originAppKit {
            origin = originAppKit
        } else if let screen = NSScreen.main {
            let vf = screen.visibleFrame
            origin = NSPoint(
                x: vf.midX - clampedSize.width / 2,
                y: vf.midY - clampedSize.height / 2
            )
        } else {
            origin = NSPoint(x: 200, y: 200)
        }

        super.init(
            contentRect: NSRect(origin: origin, size: clampedSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.zoomScale = clampedSize.width / max(1, basePointSize.width)
        self.level = .floating
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.isMovableByWindowBackground = true
        self.hidesOnDeactivate = false
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let view = PinnedImageContentView(
            image: NSImage(cgImage: cgImage, size: basePointSize),
            frame: NSRect(origin: .zero, size: clampedSize)
        )
        view.autoresizingMask = [.width, .height]
        view.onScrollZoom = { [weak self] delta, isOption in
            self?.handleScroll(delta: delta, adjustOpacity: isOption)
        }
        view.onDoubleClick = { [weak self] in
            self?.closePin()
        }
        view.onCopyImage = { [weak self] in
            self?.copyImage()
        }
        view.onRunOCR = { [weak self] in
            self?.runOCR()
        }
        view.onSaveImage = { [weak self] in
            self?.saveImage()
        }
        view.onResetZoom = { [weak self] in
            self?.applyZoom(1.0)
        }
        view.onSetOpacity = { [weak self] op in
            self?.applyOpacity(op)
        }
        view.onClosePin = { [weak self] in
            self?.closePin()
        }
        view.onCloseAll = {
            PinnedWindowManager.shared.closeAll()
        }

        self.contentView = view
        self.contentViewRef = view
    }

    private static func initialClampedSize(_ size: NSSize) -> NSSize {
        guard let vf = NSScreen.main?.visibleFrame else { return size }
        let maxW = vf.width * 0.85
        let maxH = vf.height * 0.85
        let ratio = min(1.0, min(maxW / max(1, size.width), maxH / max(1, size.height)))
        return NSSize(width: round(size.width * ratio), height: round(size.height * ratio))
    }

    override public func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            closePin()
            return
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command {
            if event.charactersIgnoringModifiers?.lowercased() == "c" {
                copyImage()
                return
            }
            if event.charactersIgnoringModifiers?.lowercased() == "s" {
                saveImage()
                return
            }
            if event.charactersIgnoringModifiers?.lowercased() == "w" {
                closePin()
                return
            }
            if event.charactersIgnoringModifiers == "0" {
                applyZoom(1.0)
                return
            }
        }
        super.keyDown(with: event)
    }

    private func handleScroll(delta: CGFloat, adjustOpacity: Bool) {
        guard abs(delta) > 0.01 else { return }
        if adjustOpacity {
            let next = min(1.0, max(0.25, contentOpacity + delta * 0.015))
            applyOpacity(next)
        } else {
            let factor = 1.0 + delta * 0.018
            let next = min(5.0, max(0.2, zoomScale * factor))
            applyZoom(next)
        }
    }

    private func applyZoom(_ newScale: CGFloat) {
        zoomScale = newScale
        let newSize = NSSize(
            width: max(48, round(basePointSize.width * newScale)),
            height: max(48, round(basePointSize.height * newScale))
        )
        let oldFrame = frame
        let newOrigin = NSPoint(
            x: round(oldFrame.midX - newSize.width / 2),
            y: round(oldFrame.midY - newSize.height / 2)
        )
        setFrame(NSRect(origin: newOrigin, size: newSize), display: true)
        contentViewRef?.showHUD("\(Int(round(newScale * 100)))%")
    }

    private func applyOpacity(_ opacity: CGFloat) {
        contentOpacity = opacity
        alphaValue = opacity
        contentViewRef?.showHUD("透明度 \(Int(round(opacity * 100)))%")
    }

    private func copyImage() {
        ScreenCaptureEngine.copyImageToPasteboard(cgImage, pointSize: basePointSize)
        contentViewRef?.showHUD("已复制图片")
    }

    private func runOCR() {
        contentViewRef?.showHUD("正在识别文字...")
        let img = cgImage
        Task { @MainActor [weak self] in
            let text = await ScreenCaptureEngine.performOCR(on: img)
            if text.isEmpty {
                self?.contentViewRef?.showHUD("未识别到文字")
            } else {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
                self?.contentViewRef?.showHUD("已复制识别文字")
            }
        }
    }

    private func saveImage() {
        let dir = ConfigStore.shared.config.screenshot.saveDirectory
        if let url = ScreenCaptureEngine.savePNG(cgImage, toDirectory: dir, prefix: "Sabeeer_Pin") {
            contentViewRef?.showHUD("已保存：\(url.lastPathComponent)")
        } else {
            contentViewRef?.showHUD("保存失败")
        }
    }

    public func closePin() {
        orderOut(nil)
        onClosed(self)
    }
}

private final class PassthroughImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class PinnedImageContentView: NSView {
    private let imageView = PassthroughImageView()
    private let hudLabel = NSTextField(labelWithString: "")
    private var hudTimer: Timer?
    private var isHovering = false
    private var trackingArea: NSTrackingArea?

    var onScrollZoom: ((CGFloat, Bool) -> Void)?
    var onDoubleClick: (() -> Void)?
    var onCopyImage: (() -> Void)?
    var onRunOCR: (() -> Void)?
    var onSaveImage: (() -> Void)?
    var onResetZoom: (() -> Void)?
    var onSetOpacity: ((CGFloat) -> Void)?
    var onClosePin: (() -> Void)?
    var onCloseAll: (() -> Void)?

    init(image: NSImage, frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor

        imageView.image = image
        imageView.imageScaling = .scaleAxesIndependently
        imageView.frame = bounds
        imageView.autoresizingMask = [.width, .height]
        addSubview(imageView)

        hudLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        hudLabel.textColor = .white
        hudLabel.alignment = .center
        hudLabel.wantsLayer = true
        hudLabel.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        hudLabel.layer?.cornerRadius = 6
        hudLabel.layer?.masksToBounds = true
        hudLabel.isHidden = true
        addSubview(hudLabel)
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        layer?.borderWidth = 1.5
        layer?.borderColor = NSColor.systemBlue.withAlphaComponent(0.85).cgColor
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
    }

    override var mouseDownCanMoveWindow: Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        window?.performDrag(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY
        let isOption = event.modifierFlags.contains(.option)
        onScrollZoom?(delta, isOption)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()

        let copyItem = NSMenuItem(title: "复制图片", action: #selector(handleCopy), keyEquivalent: "c")
        copyItem.target = self
        menu.addItem(copyItem)

        let ocrItem = NSMenuItem(title: "识别文字 (OCR)", action: #selector(handleOCR), keyEquivalent: "")
        ocrItem.target = self
        menu.addItem(ocrItem)

        let saveItem = NSMenuItem(title: "保存到目录", action: #selector(handleSave), keyEquivalent: "s")
        saveItem.target = self
        menu.addItem(saveItem)

        menu.addItem(.separator())

        let resetItem = NSMenuItem(title: "重置为 100% 大小", action: #selector(handleResetZoom), keyEquivalent: "0")
        resetItem.target = self
        menu.addItem(resetItem)

        let opacityMenuItem = NSMenuItem(title: "透明度（⌥ + 滚轮）", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for pct in [100, 85, 70, 50, 35] {
            let item = NSMenuItem(title: "\(pct)%", action: #selector(handleOpacity(_:)), keyEquivalent: "")
            item.target = self
            item.tag = pct
            sub.addItem(item)
        }
        opacityMenuItem.submenu = sub
        menu.addItem(opacityMenuItem)

        menu.addItem(.separator())

        let closeItem = NSMenuItem(title: "关闭此贴图（双击 / Esc）", action: #selector(handleClose), keyEquivalent: "")
        closeItem.target = self
        menu.addItem(closeItem)

        if PinnedWindowManager.shared.count > 1 {
            let closeAllItem = NSMenuItem(title: "关闭全部贴图", action: #selector(handleCloseAll), keyEquivalent: "")
            closeAllItem.target = self
            menu.addItem(closeAllItem)
        }

        return menu
    }

    func showHUD(_ text: String) {
        hudLabel.stringValue = "  \(text)  "
        hudLabel.sizeToFit()
        let w = min(bounds.width - 16, hudLabel.frame.width + 12)
        let h: CGFloat = 26
        hudLabel.frame = NSRect(
            x: (bounds.width - w) / 2,
            y: (bounds.height - h) / 2,
            width: w,
            height: h
        )
        hudLabel.isHidden = false
        hudTimer?.invalidate()
        hudTimer = Timer.scheduledTimer(withTimeInterval: 0.9, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.hudLabel.isHidden = true
            }
        }
    }

    @objc private func handleCopy() { onCopyImage?() }
    @objc private func handleOCR() { onRunOCR?() }
    @objc private func handleSave() { onSaveImage?() }
    @objc private func handleResetZoom() { onResetZoom?() }
    @objc private func handleOpacity(_ sender: NSMenuItem) { onSetOpacity?(CGFloat(sender.tag) / 100.0) }
    @objc private func handleClose() { onClosePin?() }
    @objc private func handleCloseAll() { onCloseAll?() }
}
