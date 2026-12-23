import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import MacSaberCore
import MacSaberShared
import SwiftUI

@MainActor
public final class ScrollingCaptureController {
    private var borderPanel: NSPanel?
    private var controlPanel: NSPanel?
    private var pollTimer: Timer?
    private var autoScrollTimer: Timer?
    private var localKeyMonitor: Any?
    private var isCapturingFrame = false
    private var isActive = false

    private var targetScreen: NSScreen?
    private var displayLocalRect: CGRect = .zero
    private var scale: CGFloat = 2.0
    private var stitchedImage: CGImage?
    private var lastFrame: CGImage?
    private var unchangedTicks: Int = 0

    private let model = ScrollingCaptureControlModel()

    public init() {}

    public var isRunning: Bool { isActive }

    public func start(screen: NSScreen, displayLocalRect: CGRect, initialImage: CGImage) {
        stopAndCleanup()
        isActive = true
        targetScreen = screen
        self.displayLocalRect = displayLocalRect
        self.scale = max(1, CGFloat(initialImage.width) / max(1, displayLocalRect.width))
        self.stitchedImage = initialImage
        self.lastFrame = initialImage
        self.unchangedTicks = 0

        model.frameCount = 1
        model.stitchedWidthPt = Int(round(displayLocalRect.width))
        model.stitchedHeightPt = Int(round(CGFloat(initialImage.height) / scale))
        model.previewImage = NSImage(cgImage: initialImage, size: displayLocalRect.size)
        model.isAutoScrolling = false
        model.statusHint = "向下滚动页面即可自动拼接，或点击「自动滚屏」"

        model.onToggleAutoScroll = { [weak self] in self?.toggleAutoScroll() }
        model.onPin = { [weak self] in self?.finishWithPin() }
        model.onSave = { [weak self] in self?.finishWithSave() }
        model.onCopyAndFinish = { [weak self] in self?.finishWithCopy() }
        model.onCancel = { [weak self] in self?.stopAndCleanup() }

        showBorderOverlay(screen: screen, localRect: displayLocalRect)
        showControlPanel(screen: screen, localRect: displayLocalRect)
        installKeyMonitor()

        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.16, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.captureAndStitchTick()
            }
        }
    }

    public func stopAndCleanup() {
        isActive = false
        pollTimer?.invalidate()
        pollTimer = nil
        autoScrollTimer?.invalidate()
        autoScrollTimer = nil
        model.isAutoScrolling = false
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        borderPanel?.orderOut(nil)
        borderPanel = nil
        controlPanel?.orderOut(nil)
        controlPanel = nil
        stitchedImage = nil
        lastFrame = nil
    }

    // MARK: - Overlays

    private func showBorderOverlay(screen: NSScreen, localRect: CGRect) {
        let pad: CGFloat = 4
        let appKitRect = NSRect(
            x: screen.frame.minX + localRect.minX - pad,
            y: screen.frame.maxY - localRect.maxY - pad,
            width: localRect.width + pad * 2,
            height: localRect.height + pad * 2
        )

        let panel = NSPanel(
            contentRect: appKitRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let borderView = HollowDashedBorderView(
            frame: NSRect(origin: .zero, size: appKitRect.size),
            strokeColor: NSColor.systemBlue
        )
        borderView.autoresizingMask = [.width, .height]
        panel.contentView = borderView
        panel.orderFrontRegardless()
        borderPanel = panel
    }

    private func showControlPanel(screen: NSScreen, localRect: CGRect) {
        let host = NSHostingView(rootView: ScrollingCaptureControlBar(model: model).sabeeerDisableFocusRing())
        let fitting = host.fittingSize
        let panelW = max(460, fitting.width)
        let panelH = max(56, fitting.height)

        let anchorAppKitX = screen.frame.minX + localRect.midX - panelW / 2
        var x = min(max(screen.visibleFrame.minX + 12, anchorAppKitX), screen.visibleFrame.maxX - panelW - 12)
        var y = screen.frame.maxY - localRect.maxY - panelH - 14
        if y < screen.visibleFrame.minY + 12 {
            y = min(screen.visibleFrame.maxY - panelH - 12, screen.frame.maxY - localRect.minY + 14)
        }
        x = round(x)
        y = round(y)

        let panel = NSPanel(
            contentRect: NSRect(x: x, y: y, width: panelW, height: panelH),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        host.frame = NSRect(origin: .zero, size: NSSize(width: panelW, height: panelH))
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        panel.orderFrontRegardless()
        controlPanel = panel
    }

    private func installKeyMonitor() {
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Esc
                self?.stopAndCleanup()
                return nil
            }
            if event.keyCode == 36 || event.keyCode == 76 { // Return
                self?.finishWithCopy()
                return nil
            }
            return event
        }
    }

    // MARK: - Auto-Scroll

    private func toggleAutoScroll() {
        if model.isAutoScrolling {
            stopAutoScroll()
            return
        }
        guard AXIsProcessTrusted() else {
            model.statusHint = "自动滚屏需要「辅助功能」权限，您也可以直接手动滚轮滚动"
            return
        }
        model.isAutoScrolling = true
        model.statusHint = "正在自动向下滚屏拼接..."
        unchangedTicks = 0

        // Move cursor into center of target capture region so scroll wheel hits the scrollable content
        if let screen = targetScreen {
            let quartzScreen = ScreenCaptureEngine.quartzFrame(for: screen)
            let centerPt = CGPoint(
                x: quartzScreen.minX + displayLocalRect.midX,
                y: quartzScreen.minY + displayLocalRect.midY
            )
            CGWarpMouseCursorPosition(centerPt)
        }

        autoScrollTimer = Timer.scheduledTimer(withTimeInterval: 0.24, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.postDownwardScrollEvent()
            }
        }
    }

    private func stopAutoScroll() {
        autoScrollTimer?.invalidate()
        autoScrollTimer = nil
        model.isAutoScrolling = false
        model.statusHint = "已暂停自动滚屏，可继续手动滚动或点击完成"
    }

    private func postDownwardScrollEvent() {
        guard isActive, model.isAutoScrolling else { return }
        if let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 1,
            wheel1: -Int32(min(220, max(80, Int(displayLocalRect.height * 0.28)))),
            wheel2: 0,
            wheel3: 0
        ) {
            event.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Live Frame Capture & Stitching

    private func captureAndStitchTick() async {
        guard isActive, !isCapturingFrame,
              let screen = targetScreen,
              let prev = lastFrame,
              let currentStitched = stitchedImage
        else { return }

        // Cap max height at 24,000px to keep memory bounded
        if currentStitched.height >= 24_000 {
            stopAutoScroll()
            model.statusHint = "已达到最大拼接高度，请点击完成"
            return
        }

        isCapturingFrame = true
        defer { isCapturingFrame = false }

        var excluded = Set<CGWindowID>()
        if let num = borderPanel?.windowNumber, let wid = CGWindowID(exactly: num), wid > 0 { excluded.insert(wid) }
        if let num = controlPanel?.windowNumber, let wid = CGWindowID(exactly: num), wid > 0 { excluded.insert(wid) }

        guard let nextFrame = try? await ScreenCaptureEngine.captureRegion(
            displayLocalRect: displayLocalRect,
            on: screen,
            excludingWindowIDs: excluded
        ) else { return }

        guard isActive else { return }

        if let deltaPixels = VerticalImageStitcher.findVerticalScrollDelta(previous: prev, next: nextFrame),
           deltaPixels >= 8 {
            if let combined = VerticalImageStitcher.appendBottomSlice(
                base: currentStitched,
                nextFrame: nextFrame,
                scrollDeltaPixels: deltaPixels
            ) {
                self.stitchedImage = combined
                self.lastFrame = nextFrame
                self.unchangedTicks = 0
                self.model.frameCount += 1
                self.model.stitchedHeightPt = Int(round(CGFloat(combined.height) / scale))
                let previewH = CGFloat(combined.height) / scale
                self.model.previewImage = NSImage(
                    cgImage: combined,
                    size: NSSize(width: displayLocalRect.width, height: previewH)
                )
            }
        } else if model.isAutoScrolling {
            unchangedTicks += 1
            if unchangedTicks >= 6 {
                stopAutoScroll()
                model.statusHint = "已滚动到底部，请点击「完成并复制」或「保存」"
            }
        }
    }

    // MARK: - Finish Actions

    private func finishWithCopy() {
        guard let img = stitchedImage else {
            stopAndCleanup()
            return
        }
        let ptSize = NSSize(width: displayLocalRect.width, height: CGFloat(img.height) / scale)
        ScreenCaptureEngine.copyImageToPasteboard(img, pointSize: ptSize)
        ScreenshotHistoryStore.shared.record(cgImage: img, pointSize: ptSize, kind: .scrolling)
        ScreenCaptureEngine.playCaptureSoundIfEnabled(ConfigStore.shared.config.screenshot.playCaptureSound)
        stopAndCleanup()
    }

    private func finishWithSave() {
        guard let img = stitchedImage else {
            stopAndCleanup()
            return
        }
        let cfg = ConfigStore.shared.config.screenshot
        let ptSize = NSSize(width: displayLocalRect.width, height: CGFloat(img.height) / scale)
        let url = ScreenCaptureEngine.savePNG(img, toDirectory: cfg.saveDirectory, prefix: "Sabeeer_Long")
        if cfg.copyToClipboardOnSave {
            ScreenCaptureEngine.copyImageToPasteboard(img, pointSize: ptSize)
        }
        ScreenshotHistoryStore.shared.record(cgImage: img, pointSize: ptSize, kind: .scrolling)
        ScreenCaptureEngine.playCaptureSoundIfEnabled(cfg.playCaptureSound)
        stopAndCleanup()
        if let url {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    private func finishWithPin() {
        guard let img = stitchedImage else {
            stopAndCleanup()
            return
        }
        let ptSize = NSSize(width: displayLocalRect.width, height: CGFloat(img.height) / scale)
        ScreenshotHistoryStore.shared.record(cgImage: img, pointSize: ptSize, kind: .scrolling)
        ScreenCaptureEngine.playCaptureSoundIfEnabled(ConfigStore.shared.config.screenshot.playCaptureSound)
        stopAndCleanup()
        PinnedWindowManager.shared.pin(cgImage: img, pointSize: ptSize, originAppKit: nil)
    }
}

// MARK: - Vertical Overlap Image Stitcher

private enum VerticalImageStitcher {
    /// Returns the downward scroll shift in **pixels** between `previous` and `next`,
    /// or `nil` if the frames are unchanged or cannot be aligned reliably.
    static func findVerticalScrollDelta(previous: CGImage, next: CGImage) -> Int? {
        guard previous.width == next.width, previous.height == next.height else { return nil }
        let fullW = previous.width
        let fullH = previous.height
        guard fullW >= 32, fullH >= 64 else { return nil }

        // Downsample horizontally to <= 160 columns (trimming right 18px scrollbar area)
        let usableW = max(24, fullW - 24)
        let sampleW = min(160, usableW)
        let sampleH = fullH

        guard let prevGray = grayscaleStrip(from: previous, cropWidth: usableW, targetWidth: sampleW, targetHeight: sampleH),
              let nextGray = grayscaleStrip(from: next, cropWidth: usableW, targetWidth: sampleW, targetHeight: sampleH)
        else { return nil }

        // Quick check: did the middle content actually change?
        let topIgnore = Int(Double(sampleH) * 0.10)
        let botIgnore = Int(Double(sampleH) * 0.10)
        var diffSum = 0
        var diffCount = 0
        for y in stride(from: topIgnore, to: sampleH - botIgnore, by: 4) {
            let rowOff = y * sampleW
            for x in stride(from: 0, to: sampleW, by: 2) {
                diffSum += abs(Int(prevGray[rowOff + x]) - Int(nextGray[rowOff + x]))
                diffCount += 1
            }
        }
        if diffCount == 0 || Double(diffSum) / Double(diffCount) < 2.2 {
            return nil // Frame hasn't scrolled
        }

        // Take a 44-pixel-tall anchor band near the lower portion of `previous` (avoiding sticky footers)
        let bandH = min(48, max(24, sampleH / 8))
        let anchorBottomMargin = max(16, Int(Double(sampleH) * 0.12))
        let anchorY = max(bandH, sampleH - anchorBottomMargin - bandH)

        let minShift = 8
        let maxShift = min(anchorY - 4, Int(Double(sampleH) * 0.85))
        guard maxShift > minShift else { return nil }

        func score(shift: Int, rowStride: Int, colStride: Int) -> Double {
            let nextStartY = anchorY - shift
            var total = 0
            var count = 0
            for r in stride(from: 0, to: bandH, by: rowStride) {
                let pOff = (anchorY + r) * sampleW
                let nOff = (nextStartY + r) * sampleW
                for c in stride(from: 0, to: sampleW, by: colStride) {
                    total += abs(Int(prevGray[pOff + c]) - Int(nextGray[nOff + c]))
                    count += 1
                }
            }
            return count > 0 ? Double(total) / Double(count) : 999
        }

        // Coarse search (step 4px)
        var bestShift = -1
        var bestScore = Double.greatestFiniteMagnitude
        for s in stride(from: minShift, through: maxShift, by: 4) {
            let sc = score(shift: s, rowStride: 2, colStride: 2)
            if sc < bestScore {
                bestScore = sc
                bestShift = s
            }
        }

        // Fine search around bestShift (±5px at step 1px)
        let refineLo = max(minShift, bestShift - 5)
        let refineHi = min(maxShift, bestShift + 5)
        bestScore = Double.greatestFiniteMagnitude
        for s in refineLo...refineHi {
            let sc = score(shift: s, rowStride: 1, colStride: 1)
            if sc < bestScore {
                bestScore = sc
                bestShift = s
            }
        }

        // Reject poor matches (e.g. page switched or jumped completely past overlap)
        guard bestShift >= minShift, bestScore < 14.5 else {
            return nil
        }
        return bestShift
    }

    static func appendBottomSlice(base: CGImage, nextFrame: CGImage, scrollDeltaPixels: Int) -> CGImage? {
        guard scrollDeltaPixels > 0, scrollDeltaPixels < nextFrame.height else { return nil }
        let width = base.width
        let newHeight = base.height + scrollDeltaPixels
        let colorSpace = base.colorSpace ?? CGColorSpaceCreateDeviceRGB()

        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: newHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // In CGContext (origin bottom-left):
        // 1. Place existing `base` at the TOP (y = scrollDeltaPixels)
        ctx.draw(base, in: CGRect(x: 0, y: scrollDeltaPixels, width: width, height: base.height))

        // 2. Crop newly revealed bottom `scrollDeltaPixels` (+ small blend margin above sticky footer)
        let bottomMargin = max(0, min(Int(Double(nextFrame.height) * 0.08), nextFrame.height - scrollDeltaPixels))
        let sliceStartY = nextFrame.height - scrollDeltaPixels - bottomMargin
        let sliceHeight = scrollDeltaPixels + bottomMargin

        if let slice = nextFrame.cropping(to: CGRect(x: 0, y: sliceStartY, width: width, height: sliceHeight)) {
            ctx.draw(slice, in: CGRect(x: 0, y: 0, width: width, height: sliceHeight))
        }

        return ctx.makeImage()
    }

    private static func grayscaleStrip(from image: CGImage, cropWidth: Int, targetWidth: Int, targetHeight: Int) -> [UInt8]? {
        var buffer = [UInt8](repeating: 0, count: targetWidth * targetHeight)
        let cs = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &buffer,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: targetWidth,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }

        ctx.interpolationQuality = .low
        let src = image.cropping(to: CGRect(x: 0, y: 0, width: cropWidth, height: image.height)) ?? image
        ctx.draw(src, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        return buffer
    }
}

// MARK: - Hollow Click-Through Dashed Border View

public final class HollowDashedBorderView: NSView {
    private let strokeColor: NSColor

    public init(frame: NSRect, strokeColor: NSColor) {
        self.strokeColor = strokeColor
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override public func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)
        let insetRect = bounds.insetBy(dx: 2, dy: 2)
        ctx.setStrokeColor(strokeColor.cgColor)
        ctx.setLineWidth(2.5)
        ctx.setLineDash(phase: 0, lengths: [6, 4])
        ctx.stroke(insetRect)
    }
}

// MARK: - Scrolling Capture Control Bar UI

@MainActor
private final class ScrollingCaptureControlModel: ObservableObject {
    @Published var frameCount: Int = 1
    @Published var stitchedWidthPt: Int = 0
    @Published var stitchedHeightPt: Int = 0
    @Published var isAutoScrolling: Bool = false
    @Published var statusHint: String = ""
    @Published var previewImage: NSImage?

    var onToggleAutoScroll: (() -> Void)?
    var onPin: (() -> Void)?
    var onSave: (() -> Void)?
    var onCopyAndFinish: (() -> Void)?
    var onCancel: (() -> Void)?
}

private struct ScrollingCaptureControlBar: View {
    @ObservedObject var model: ScrollingCaptureControlModel

    var body: some View {
        HStack(spacing: 12) {
            if let img = model.previewImage {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 36, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(Color.secondary.opacity(0.3), lineWidth: 0.75)
                    )
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("长截图")
                        .font(.subheadline.weight(.semibold))
                    Text("\(model.stitchedWidthPt) × \(model.stitchedHeightPt) pt")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text("· \(model.frameCount) 帧")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(model.statusHint)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button {
                model.onToggleAutoScroll?()
            } label: {
                Label(
                    model.isAutoScrolling ? "暂停滚屏" : "自动滚屏",
                    systemImage: model.isAutoScrolling ? "pause.fill" : "arrow.down.circle"
                )
                .font(.caption.weight(.medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                model.onPin?()
            } label: {
                Image(systemName: "pin.fill")
            }
            .buttonStyle(.borderless)
            .help("贴图到屏幕")

            Button {
                model.onSave?()
            } label: {
                Image(systemName: "square.and.arrow.down")
            }
            .buttonStyle(.borderless)
            .help("保存长截图")

            Button {
                model.onCopyAndFinish?()
            } label: {
                Label("完成", systemImage: "checkmark")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            Button {
                model.onCancel?()
            } label: {
                Image(systemName: "xmark")
                    .foregroundStyle(.red)
            }
            .buttonStyle(.borderless)
            .help("取消 (Esc)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.regularMaterial)
                .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.35), lineWidth: 0.75)
        )
    }
}
