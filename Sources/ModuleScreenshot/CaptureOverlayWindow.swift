import AppKit
import CoreGraphics
import Foundation
import MacSaberCore
import MacSaberShared
import SwiftUI

public enum CaptureOverlayOutcome {
    case cancelled
    case startScrollCapture(screen: NSScreen, displayLocalRect: CGRect, initialImage: CGImage)
    case startRecording(screen: NSScreen, displayLocalRect: CGRect, formatOverride: ScreenshotRecordingFormat?)
}

@MainActor
public final class CaptureSessionController {
    private var panels: [CaptureOverlayPanel] = []
    private var isActive = false
    private var onOutcome: ((CaptureOverlayOutcome) -> Void)?

    public init() {}

    public func beginCapture(onOutcome: @escaping (CaptureOverlayOutcome) -> Void) {
        guard !isActive else { return }
        self.onOutcome = onOutcome

        guard ScreenCaptureEngine.hasScreenRecordingPermission else {
            showPermissionAlert()
            onOutcome(.cancelled)
            return
        }

        isActive = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                // Capture overlays are not on screen yet, so our own windows
                // (Launchpad, battery, shelf…) are intentionally included.
                let displays = try await ScreenCaptureEngine.captureAllDisplays()
                self.presentOverlays(for: displays)
            } catch {
                self.isActive = false
                if case ScreenCaptureError.permissionDenied = error {
                    self.showPermissionAlert()
                }
                self.onOutcome?(.cancelled)
            }
        }
    }

    public func cancelAll() {
        guard isActive else { return }
        dismissAllOverlays()
        onOutcome?(.cancelled)
    }

    private func presentOverlays(for displays: [CapturedDisplay]) {
        dismissAllOverlays()
        isActive = true

        let mouseLoc = NSEvent.mouseLocation
        var keyPanel: CaptureOverlayPanel?

        for display in displays {
            let panel = CaptureOverlayPanel(
                capturedDisplay: display,
                onBecameActiveSelection: { [weak self] activePanel in
                    // Clear any selection on sibling displays if user starts selecting on another monitor
                    self?.panels.filter { $0 !== activePanel }.forEach { $0.clearSelection() }
                },
                onFinish: { [weak self] outcome in
                    self?.dismissAllOverlays()
                    self?.onOutcome?(outcome)
                }
            )
            panels.append(panel)
            panel.orderFrontRegardless()
            if display.screen.frame.contains(mouseLoc) {
                keyPanel = panel
            }
        }

        NSApp.activate(ignoringOtherApps: true)
        (keyPanel ?? panels.first)?.makeKeyAndOrderFront(nil)
    }

    private func dismissAllOverlays() {
        isActive = false
        let current = panels
        panels.removeAll()
        for p in current {
            p.orderOut(nil)
        }
    }

    private func showPermissionAlert() {
        let alert = NSAlert()
        alert.messageText = "需要「录屏与系统录音」权限"
        alert.informativeText = "Sabeeer 截图、长截图与录屏功能需要获取屏幕画面。请在「系统设置 → 隐私与安全性 → 录屏与系统录音」中勾选 Sabeeer，然后重试。"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            ScreenCaptureEngine.requestScreenRecordingPermission(openSystemSettings: true)
        }
    }
}

// MARK: - Overlay Panel

@MainActor
private final class CaptureOverlayPanel: NSPanel {
    private let canvasView: CaptureCanvasView

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    init(
        capturedDisplay: CapturedDisplay,
        onBecameActiveSelection: @escaping (CaptureOverlayPanel) -> Void,
        onFinish: @escaping (CaptureOverlayOutcome) -> Void
    ) {
        let screenFrame = capturedDisplay.screen.frame
        self.canvasView = CaptureCanvasView(capturedDisplay: capturedDisplay, frame: NSRect(origin: .zero, size: screenFrame.size))

        super.init(
            contentRect: screenFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.level = .screenSaver
        self.isOpaque = true
        self.backgroundColor = .black
        self.hasShadow = false
        self.ignoresMouseEvents = false
        self.acceptsMouseMovedEvents = true
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        self.hidesOnDeactivate = false

        canvasView.onStartedSelection = { [weak self] in
            guard let self else { return }
            onBecameActiveSelection(self)
        }
        canvasView.onFinish = onFinish

        self.contentView = canvasView
    }

    func clearSelection() {
        canvasView.clearSelection()
    }

    override func keyDown(with event: NSEvent) {
        if canvasView.handleKeyDown(event) {
            return
        }
        super.keyDown(with: event)
    }
}

// MARK: - Toolbar ViewModel

@MainActor
private final class CaptureToolbarModel: ObservableObject {
    @Published var activeTool: AnnotationTool = .select
    @Published var selectedAnnotationTool: AnnotationTool?
    @Published var mosaicStyle: MosaicStyle = .rect
    @Published var mosaicFillMode: MosaicFillMode = .pixelate
    @Published var selectedColorIndex: Int = 0
    @Published var mosaicColorIndex: Int = 0
    @Published var lineWidth: CGFloat = 3.5
    @Published var fontSize: CGFloat = 18
    @Published var canUndo: Bool = false
    @Published var isRunningOCR: Bool = false
    @Published var ocrText: String?
    @Published var toastMessage: String?

    var effectiveStyleTool: AnnotationTool {
        activeTool.isDrawingTool ? activeTool : (selectedAnnotationTool ?? .select)
    }

    static let palette: [NSColor] = [
        NSColor(srgbRed: 1.0, green: 0.23, blue: 0.19, alpha: 1.0), // Red
        NSColor(srgbRed: 1.0, green: 0.58, blue: 0.0, alpha: 1.0),  // Orange
        NSColor(srgbRed: 1.0, green: 0.80, blue: 0.0, alpha: 1.0),  // Yellow
        NSColor(srgbRed: 0.20, green: 0.78, blue: 0.35, alpha: 1.0), // Green
        NSColor(srgbRed: 0.04, green: 0.52, blue: 1.0, alpha: 1.0),  // Blue
        NSColor(srgbRed: 0.69, green: 0.32, blue: 0.87, alpha: 1.0), // Purple
        NSColor.white,
        NSColor(srgbRed: 0.12, green: 0.12, blue: 0.14, alpha: 1.0), // Black
    ]

    /// Solid redaction color palette starting with Pure Black & Pure White (anti-AI recovery).
    static let mosaicPalette: [NSColor] = [
        NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 1.0),     // 纯黑
        NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0),     // 纯白
        NSColor(srgbRed: 0.23, green: 0.23, blue: 0.24, alpha: 1.0),  // 深灰
        NSColor(srgbRed: 0.90, green: 0.90, blue: 0.92, alpha: 1.0),  // 浅灰
        NSColor(srgbRed: 1.0, green: 0.23, blue: 0.19, alpha: 1.0),   // 红
        NSColor(srgbRed: 0.04, green: 0.52, blue: 1.0, alpha: 1.0),   // 蓝
        NSColor(srgbRed: 0.20, green: 0.78, blue: 0.35, alpha: 1.0),  // 绿
        NSColor(srgbRed: 1.0, green: 0.80, blue: 0.0, alpha: 1.0),    // 黄
    ]

    var currentColor: NSColor {
        Self.palette[min(max(0, selectedColorIndex), Self.palette.count - 1)]
    }

    var currentMosaicColor: NSColor {
        Self.mosaicPalette[min(max(0, mosaicColorIndex), Self.mosaicPalette.count - 1)]
    }

    var onSelectTool: ((AnnotationTool) -> Void)?
    var onStyleLayoutChanged: (() -> Void)?
    var onStylePropertyChanged: (() -> Void)?
    var onUndo: (() -> Void)?
    var onOCR: (() -> Void)?
    var onScrollCapture: (() -> Void)?
    var onStartRecordVideo: (() -> Void)?
    var onStartRecordGIF: (() -> Void)?
    var onCancel: (() -> Void)?
    var onPin: (() -> Void)?
    var onSave: (() -> Void)?
    var onConfirmCopy: (() -> Void)?
}

// MARK: - Capture Canvas View (Flipped Top-Left Coordinates)

@MainActor
private final class CaptureCanvasView: NSView, NSTextFieldDelegate {
    private enum DragInteraction {
        case none
        case creatingSelection(anchor: CGPoint)
        case movingSelection(startMouse: CGPoint, initialRect: CGRect)
        case resizingSelection(handle: ResizeHandle, initialRect: CGRect)
        case drawingAnnotation
        case movingAnnotation(id: UUID, startMouse: CGPoint, initialItem: AnnotationItem, snapshotBeforeDrag: [AnnotationItem])
        case resizingAnnotation(id: UUID, handle: AnnotationHandle, initialItem: AnnotationItem, snapshotBeforeDrag: [AnnotationItem])
    }

    private enum ResizeHandle: CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    }

    private let display: CapturedDisplay
    private var pixelatedImage: CGImage?
    private var selectionRect: CGRect?
    private var hoveredWindowRect: CGRect?
    private var currentMouse: CGPoint = .zero
    private var interaction: DragInteraction = .none

    private var annotations: [AnnotationItem] = []
    private var undoStack: [[AnnotationItem]] = []
    private var redoStack: [[AnnotationItem]] = []
    private var activeDraft: AnnotationItem?
    private var activeTextField: NSTextField?
    private var textFieldOrigin: CGPoint = .zero
    private var selectedAnnotationID: UUID?
    private var editingTextOriginal: AnnotationItem?

    private let toolbarModel = CaptureToolbarModel()
    private var toolbarHost: NSHostingView<CaptureToolbarContainerView>?
    private var quickPinButton: NSButton?
    private var trackingArea: NSTrackingArea?

    var onStartedSelection: (() -> Void)?
    var onFinish: ((CaptureOverlayOutcome) -> Void)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(capturedDisplay: CapturedDisplay, frame: NSRect) {
        self.display = capturedDisplay
        super.init(frame: frame)
        self.wantsLayer = true
        setupToolbarCallbacks()
        setupQuickPinButton()
        setupToolbarHost()
    }

    required init?(coder: NSCoder) { nil }

    private func setupToolbarCallbacks() {
        toolbarModel.onSelectTool = { [weak self] tool in
            guard let self else { return }
            self.commitActiveTextField()
            if tool == .select || self.toolbarModel.activeTool == tool {
                self.toolbarModel.activeTool = .select
            } else {
                self.toolbarModel.activeTool = tool
                if let selID = self.selectedAnnotationID,
                   let selItem = self.annotations.first(where: { $0.id == selID }),
                   selItem.tool != tool {
                    self.selectedAnnotationID = nil
                    self.toolbarModel.selectedAnnotationTool = nil
                }
                if tool == .mosaic && self.pixelatedImage == nil {
                    self.pixelatedImage = AnnotationRenderer.makePixelatedImage(
                        from: self.display.image,
                        pixelScale: max(12, 10 * self.display.scale)
                    )
                }
            }
            self.repositionFloatingControls()
            self.needsDisplay = true
        }
        toolbarModel.onStyleLayoutChanged = { [weak self] in
            DispatchQueue.main.async {
                self?.repositionFloatingControls()
            }
        }
        toolbarModel.onStylePropertyChanged = { [weak self] in
            self?.applyToolbarStyleToSelectedAnnotation()
        }
        toolbarModel.onUndo = { [weak self] in self?.performUndo() }
        toolbarModel.onOCR = { [weak self] in self?.performOCR() }
        toolbarModel.onScrollCapture = { [weak self] in self?.triggerScrollCapture() }
        toolbarModel.onStartRecordVideo = { [weak self] in self?.triggerRecording(formatOverride: nil) }
        toolbarModel.onStartRecordGIF = { [weak self] in self?.triggerRecording(formatOverride: .gif) }
        toolbarModel.onCancel = { [weak self] in self?.onFinish?(.cancelled) }
        toolbarModel.onPin = { [weak self] in self?.performPin() }
        toolbarModel.onSave = { [weak self] in self?.performSave() }
        toolbarModel.onConfirmCopy = { [weak self] in self?.performConfirmCopy() }
    }

    private func setupQuickPinButton() {
        let btn = NSButton(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
        btn.isBordered = false
        btn.wantsLayer = true
        btn.layer?.cornerRadius = 16
        btn.layer?.backgroundColor = NSColor(calibratedWhite: 0.94, alpha: 0.92).cgColor
        btn.layer?.shadowColor = NSColor.black.cgColor
        btn.layer?.shadowOpacity = 0.25
        btn.layer?.shadowRadius = 4
        btn.layer?.shadowOffset = CGSize(width: 0, height: -1)
        let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        btn.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "贴图")?
            .withSymbolConfiguration(cfg)
        btn.contentTintColor = NSColor(calibratedWhite: 0.15, alpha: 1.0)
        btn.target = self
        btn.action = #selector(quickPinClicked)
        btn.toolTip = "贴图到屏幕 (⌘P)"
        btn.sabeeerDisableFocusRing()
        btn.isHidden = true
        addSubview(btn)
        quickPinButton = btn
    }

    @objc private func quickPinClicked() {
        performPin()
    }

    private func setupToolbarHost() {
        let host = NSHostingView(rootView: CaptureToolbarContainerView(model: toolbarModel))
        host.isHidden = true
        addSubview(host)
        toolbarHost = host
    }

    func clearSelection() {
        commitActiveTextField()
        selectionRect = nil
        selectedAnnotationID = nil
        editingTextOriginal = nil
        annotations.removeAll()
        undoStack.removeAll()
        redoStack.removeAll()
        activeDraft = nil
        toolbarModel.activeTool = .select
        toolbarModel.selectedAnnotationTool = nil
        toolbarModel.canUndo = false
        toolbarModel.ocrText = nil
        toolbarHost?.isHidden = true
        quickPinButton?.isHidden = true
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // 1. Draw frozen full-display screenshot upright inside flipped view
        ctx.saveGState()
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(display.image, in: bounds)
        ctx.restoreGState()

        // 2. Determine highlighted rect (either active selection or hovered smart window)
        let activeRect = selectionRect ?? hoveredWindowRect

        // 3. Dim backdrop outside selection using even-odd fill
        ctx.saveGState()
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.42).cgColor)
        let maskPath = CGMutablePath()
        maskPath.addRect(bounds)
        if let activeRect, activeRect.width >= 2, activeRect.height >= 2 {
            maskPath.addRect(activeRect)
        }
        ctx.addPath(maskPath)
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()

        // 4. Draw baked annotations + live draft inside selection
        if let sel = selectionRect, sel.width >= 2, sel.height >= 2 {
            var allItems = annotations.filter { $0.id != editingTextOriginal?.id }
            if let draft = activeDraft {
                allItems.append(draft)
            }
            if !allItems.isEmpty {
                AnnotationRenderer.drawAnnotations(
                    allItems,
                    in: ctx,
                    pixelatedImage: pixelatedImage,
                    displayBounds: bounds,
                    clipRect: sel
                )
            }
            // Show selection chrome (border, resize/endpoint handles, delete ×) for selected annotation
            if activeTextField == nil,
               let selID = selectedAnnotationID,
               let selectedItem = annotations.first(where: { $0.id == selID }) {
                drawSelectedAnnotationChrome(for: selectedItem, in: ctx)
            }
            // Show subtle guide outline while dragging a rectangle mosaic
            if let draft = activeDraft, draft.tool == .mosaic, draft.mosaicStyle == .rect {
                let r = AnnotationRenderer.normalizedRect(from: draft.start, to: draft.end)
                if r.width >= 2, r.height >= 2 {
                    ctx.saveGState()
                    ctx.clip(to: sel)
                    ctx.setStrokeColor(NSColor.systemBlue.withAlphaComponent(0.8).cgColor)
                    ctx.setLineWidth(1.2)
                    ctx.setLineDash(phase: 0, lengths: [4, 3])
                    ctx.stroke(r)
                    ctx.restoreGState()
                }
            }
        }

        // 5. Draw selection border, corner brackets, resize handles & top-left blue size badge
        if let activeRect, activeRect.width >= 2, activeRect.height >= 2 {
            drawSelectionChrome(rect: activeRect, isConfirmed: selectionRect != nil, in: ctx)
        }

        // 6. Draw magnifier loupe while choosing or resizing selection
        let shouldShowLoupe = ConfigStore.shared.config.screenshot.showMagnifier && {
            switch interaction {
            case .creatingSelection, .resizingSelection:
                return true
            case .none:
                return selectionRect == nil
            case .movingSelection, .drawingAnnotation, .movingAnnotation, .resizingAnnotation:
                return false
            }
        }()
        if shouldShowLoupe && bounds.contains(currentMouse) {
            drawMagnifier(at: currentMouse, in: ctx)
        }
    }

    private func drawSelectionChrome(rect: CGRect, isConfirmed: Bool, in ctx: CGContext) {
        let accent = NSColor(srgbRed: 0.04, green: 0.52, blue: 1.0, alpha: 1.0)

        // Crisp blue selection outline
        ctx.saveGState()
        ctx.setStrokeColor(accent.cgColor)
        ctx.setLineWidth(isConfirmed ? 1.5 : 2.0)
        ctx.stroke(rect.insetBy(dx: -0.75, dy: -0.75))
        ctx.restoreGState()

        // 4 corner L-brackets + edge midpoint handles (matching reference screenshot)
        if isConfirmed {
            let cornerLen: CGFloat = 10
            let bracketWidth: CGFloat = 2.5
            ctx.saveGState()
            ctx.setStrokeColor(accent.cgColor)
            ctx.setLineWidth(bracketWidth)
            ctx.setLineCap(.square)

            let r = rect.insetBy(dx: -1.5, dy: -1.5)
            // Top-left
            ctx.move(to: CGPoint(x: r.minX, y: r.minY + cornerLen))
            ctx.addLine(to: CGPoint(x: r.minX, y: r.minY))
            ctx.addLine(to: CGPoint(x: r.minX + cornerLen, y: r.minY))
            // Top-right
            ctx.move(to: CGPoint(x: r.maxX - cornerLen, y: r.minY))
            ctx.addLine(to: CGPoint(x: r.maxX, y: r.minY))
            ctx.addLine(to: CGPoint(x: r.maxX, y: r.minY + cornerLen))
            // Bottom-left
            ctx.move(to: CGPoint(x: r.minX, y: r.maxY - cornerLen))
            ctx.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            ctx.addLine(to: CGPoint(x: r.minX + cornerLen, y: r.maxY))
            // Bottom-right
            ctx.move(to: CGPoint(x: r.maxX - cornerLen, y: r.maxY))
            ctx.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            ctx.addLine(to: CGPoint(x: r.maxX, y: r.maxY - cornerLen))
            ctx.strokePath()

            // Edge midpoint white dots
            let midHandles: [CGPoint] = [
                CGPoint(x: rect.midX, y: rect.minY),
                CGPoint(x: rect.midX, y: rect.maxY),
                CGPoint(x: rect.minX, y: rect.midY),
                CGPoint(x: rect.maxX, y: rect.midY),
            ]
            for pt in midHandles {
                let dotRect = CGRect(x: pt.x - 3.5, y: pt.y - 3.5, width: 7, height: 7)
                ctx.setFillColor(NSColor.white.cgColor)
                ctx.fillEllipse(in: dotRect)
                ctx.setStrokeColor(accent.cgColor)
                ctx.setLineWidth(1.2)
                ctx.strokeEllipse(in: dotRect)
            }
            ctx.restoreGState()
        }

        // Top-left blue size badge ("876 × 664 pt")
        let sizeText = "\(Int(round(rect.width))) × \(Int(round(rect.height))) pt"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let textSize = (sizeText as NSString).size(withAttributes: attrs)
        let badgeW = textSize.width + 16
        let badgeH: CGFloat = 24
        var badgeX = rect.minX
        var badgeY = rect.minY - badgeH - 8
        if badgeY < 8 {
            badgeY = rect.minY + 8
            badgeX = rect.minX + 8
        }
        badgeX = min(max(8, badgeX), bounds.width - badgeW - 8)

        let badgeRect = CGRect(x: badgeX, y: badgeY, width: badgeW, height: badgeH)
        ctx.saveGState()
        let badgePath = CGPath(roundedRect: badgeRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
        ctx.setFillColor(accent.cgColor)
        ctx.addPath(badgePath)
        ctx.fillPath()
        ctx.restoreGState()

        (sizeText as NSString).draw(
            at: CGPoint(x: badgeRect.minX + 8, y: badgeRect.minY + (badgeH - textSize.height) / 2 - 0.5),
            withAttributes: attrs
        )
    }

    private func drawMagnifier(at cursor: CGPoint, in ctx: CGContext) {
        let loupeW: CGFloat = 136
        let zoomH: CGFloat = 96
        let infoH: CGFloat = 40
        let totalH = zoomH + infoH

        var lx = cursor.x + 20
        var ly = cursor.y + 20
        if lx + loupeW > bounds.width - 10 { lx = cursor.x - loupeW - 20 }
        if ly + totalH > bounds.height - 10 { ly = cursor.y - totalH - 20 }
        let loupeRect = CGRect(x: lx, y: ly, width: loupeW, height: totalH)

        ctx.saveGState()
        let outerPath = CGPath(roundedRect: loupeRect, cornerWidth: 10, cornerHeight: 10, transform: nil)
        ctx.setShadow(offset: CGSize(width: 0, height: 3), blur: 10, color: NSColor.black.withAlphaComponent(0.45).cgColor)
        ctx.setFillColor(NSColor(calibratedWhite: 0.12, alpha: 0.94).cgColor)
        ctx.addPath(outerPath)
        ctx.fillPath()
        ctx.restoreGState()

        // Crop magnified pixels around cursor
        let zoomFactor: CGFloat = 6.0
        let srcPtsW = loupeW / zoomFactor
        let srcPtsH = zoomH / zoomFactor
        let scale = display.scale
        let cropPixelRect = CGRect(
            x: round((cursor.x - srcPtsW / 2) * scale),
            y: round((cursor.y - srcPtsH / 2) * scale),
            width: max(2, round(srcPtsW * scale)),
            height: max(2, round(srcPtsH * scale))
        )

        let zoomRect = CGRect(x: lx, y: ly, width: loupeW, height: zoomH)
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: loupeRect, cornerWidth: 10, cornerHeight: 10, transform: nil))
        ctx.clip()
        ctx.clip(to: zoomRect)
        ctx.interpolationQuality = .none

        if let patch = display.image.cropping(to: cropPixelRect) {
            ctx.saveGState()
            ctx.translateBy(x: zoomRect.minX, y: zoomRect.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(patch, in: CGRect(origin: .zero, size: zoomRect.size))
            ctx.restoreGState()
        }

        // Crosshair
        ctx.setStrokeColor(NSColor.systemBlue.withAlphaComponent(0.85).cgColor)
        ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: zoomRect.midX, y: zoomRect.minY))
        ctx.addLine(to: CGPoint(x: zoomRect.midX, y: zoomRect.maxY))
        ctx.move(to: CGPoint(x: zoomRect.minX, y: zoomRect.midY))
        ctx.addLine(to: CGPoint(x: zoomRect.maxX, y: zoomRect.midY))
        ctx.strokePath()
        ctx.restoreGState()

        // Pixel info footer (coords + HEX color)
        let hex = sampledHexColor(at: cursor)
        let coordStr = "\(Int(cursor.x)), \(Int(cursor.y))  \(hex)"
        let tipStr = "按 C 复制色值"
        let infoAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let tipAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9.5, weight: .regular),
            .foregroundColor: NSColor.white.withAlphaComponent(0.65),
        ]
        (coordStr as NSString).draw(at: CGPoint(x: lx + 8, y: ly + zoomH + 6), withAttributes: infoAttrs)
        (tipStr as NSString).draw(at: CGPoint(x: lx + 8, y: ly + zoomH + 22), withAttributes: tipAttrs)

        // Outer border
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.3).cgColor)
        ctx.setLineWidth(1)
        ctx.addPath(outerPath)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func sampledHexColor(at point: CGPoint) -> String {
        let px = min(max(0, Int(round(point.x * display.scale))), display.image.width - 1)
        let py = min(max(0, Int(round(point.y * display.scale))), display.image.height - 1)
        guard let onePx = display.image.cropping(to: CGRect(x: px, y: py, width: 1, height: 1)) else {
            return "#000000"
        }
        var rgba: [UInt8] = [0, 0, 0, 0]
        let cs = CGColorSpaceCreateDeviceRGB()
        if let ctx = CGContext(
            data: &rgba,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) {
            ctx.draw(onePx, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return String(format: "#%02X%02X%02X", rgba[0], rgba[1], rgba[2])
    }

    // MARK: - Mouse Events

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        currentMouse = pt

        if selectionRect == nil {
            if ConfigStore.shared.config.screenshot.autoDetectWindows {
                hoveredWindowRect = display.windowRects.first(where: { $0.contains(pt) })
            } else {
                hoveredWindowRect = nil
            }
            NSCursor.crosshair.set()
            needsDisplay = true
        } else {
            updateCursor(for: pt)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        currentMouse = pt

        // Ignore clicks on floating toolbar or quick pin button
        if let host = toolbarHost, !host.isHidden, host.frame.contains(pt) {
            return
        }
        if let pinBtn = quickPinButton, !pinBtn.isHidden, pinBtn.frame.contains(pt) {
            return
        }

        // Commit any open text editor if clicking outside it
        if let tf = activeTextField {
            if !tf.frame.contains(pt) {
                commitActiveTextField()
            } else {
                return
            }
        }

        // Case 1: No selection yet -> start dragging custom selection (or click to snap hovered window on mouseUp)
        guard let sel = selectionRect else {
            onStartedSelection?()
            interaction = .creatingSelection(anchor: pt)
            needsDisplay = true
            return
        }

        // Case 1.5: Interact with currently selected annotation (delete badge, resize/endpoint handle, or drag body)
        if let selID = selectedAnnotationID,
           let selectedItem = annotations.first(where: { $0.id == selID }) {
            if deleteBadgeRect(for: selectedItem).contains(pt) {
                deleteAnnotation(id: selID)
                return
            }
            if let handle = selectedItem.hitTestHandle(at: pt) {
                interaction = .resizingAnnotation(
                    id: selID,
                    handle: handle,
                    initialItem: selectedItem,
                    snapshotBeforeDrag: annotations
                )
                needsDisplay = true
                return
            }
            if selectedItem.hitTest(at: pt) {
                if selectedItem.tool == .text && event.clickCount == 2 {
                    spawnInlineTextField(at: selectedItem.start, editingExisting: selectedItem)
                    return
                }
                interaction = .movingAnnotation(
                    id: selID,
                    startMouse: pt,
                    initialItem: selectedItem,
                    snapshotBeforeDrag: annotations
                )
                needsDisplay = true
                return
            }
        }

        // Case 1.6: Resize handle hit-test on screenshot selection (allowed even with tool active if directly on handle)
        if let handle = hitTestHandle(at: pt, in: sel) {
            clearSelectedAnnotation()
            interaction = .resizingSelection(handle: handle, initialRect: sel)
            hideFloatingControlsWhileDragging()
            return
        }

        // Case 1.7: Click / double-click on an existing annotation
        // - In .select mode: ANY annotation can be selected, moved, resized, or deleted
        // - In a drawing tool mode (rect/ellipse/line/arrow/text/number): clicking an existing item of the same tool selects & drags it
        if let hitItem = hitTestSelectableAnnotation(at: pt) {
            if hitItem.tool == .text && event.clickCount == 2 {
                spawnInlineTextField(at: hitItem.start, editingExisting: hitItem)
                return
            }
            selectAnnotation(hitItem)
            interaction = .movingAnnotation(
                id: hitItem.id,
                startMouse: pt,
                initialItem: hitItem,
                snapshotBeforeDrag: annotations
            )
            needsDisplay = true
            return
        }

        // Clicking elsewhere deselects any currently selected annotation
        if selectedAnnotationID != nil {
            clearSelectedAnnotation()
        }

        // Case 2: Double-click inside selection in select mode -> copy & finish
        if event.clickCount == 2 && toolbarModel.activeTool == .select && sel.contains(pt) {
            performConfirmCopy()
            return
        }

        // Case 4: Drawing tool active & click inside selection
        if toolbarModel.activeTool.isDrawingTool && sel.contains(pt) {
            beginDrawingAnnotation(at: pt)
            return
        }

        // Case 5: Drag inside selection in select mode -> move selection
        if sel.contains(pt) && toolbarModel.activeTool == .select {
            interaction = .movingSelection(startMouse: pt, initialRect: sel)
            hideFloatingControlsWhileDragging()
            return
        }

        // Case 6: Click outside selection when in select mode -> start a fresh selection
        if toolbarModel.activeTool == .select {
            annotations.removeAll()
            undoStack.removeAll()
            redoStack.removeAll()
            selectedAnnotationID = nil
            toolbarModel.selectedAnnotationTool = nil
            toolbarModel.canUndo = false
            selectionRect = nil
            hoveredWindowRect = nil
            hideFloatingControlsWhileDragging()
            interaction = .creatingSelection(anchor: pt)
            needsDisplay = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = clampedToBounds(convert(event.locationInWindow, from: nil))
        currentMouse = pt

        switch interaction {
        case .none:
            break

        case .creatingSelection(let anchor):
            hoveredWindowRect = nil
            selectionRect = AnnotationRenderer.normalizedRect(from: anchor, to: pt)
            needsDisplay = true

        case .movingSelection(let startMouse, let initialRect):
            let dx = pt.x - startMouse.x
            let dy = pt.y - startMouse.y
            var moved = initialRect.offsetBy(dx: dx, dy: dy)
            moved.origin.x = min(max(0, moved.origin.x), bounds.width - moved.width)
            moved.origin.y = min(max(0, moved.origin.y), bounds.height - moved.height)
            // Shift existing annotations together with selection
            if let old = selectionRect {
                let stepDX = moved.origin.x - old.origin.x
                let stepDY = moved.origin.y - old.origin.y
                offsetAnnotations(dx: stepDX, dy: stepDY)
            }
            selectionRect = moved
            needsDisplay = true

        case .resizingSelection(let handle, let initialRect):
            selectionRect = resizedRect(from: initialRect, handle: handle, to: pt)
            needsDisplay = true

        case .drawingAnnotation:
            guard var draft = activeDraft else { return }
            if draft.tool == .freehand || (draft.tool == .mosaic && draft.mosaicStyle == .brush) {
                draft.points.append(pt)
            } else {
                draft.end = pt
            }
            activeDraft = draft
            needsDisplay = true

        case .movingAnnotation(let id, let startMouse, let initialItem, _):
            guard let idx = annotations.firstIndex(where: { $0.id == id }) else { return }
            let dx = pt.x - startMouse.x
            let dy = pt.y - startMouse.y
            var moved = initialItem.translated(dx: dx, dy: dy)
            if moved.tool == .text, let sel = selectionRect {
                moved.start.x = min(max(sel.minX + 2, moved.start.x), sel.maxX - 16)
                moved.start.y = min(max(sel.minY + 2, moved.start.y), sel.maxY - 16)
            }
            annotations[idx] = moved
            needsDisplay = true

        case .resizingAnnotation(let id, let handle, let initialItem, _):
            guard let idx = annotations.firstIndex(where: { $0.id == id }) else { return }
            annotations[idx] = initialItem.resized(handle: handle, to: pt)
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        let pt = clampedToBounds(convert(event.locationInWindow, from: nil))
        currentMouse = pt

        switch interaction {
        case .none:
            return

        case .creatingSelection(let anchor):
            let rect = AnnotationRenderer.normalizedRect(from: anchor, to: pt)
            if rect.width < 6 && rect.height < 6, let winRect = hoveredWindowRect {
                // Single-click snaps to detected window!
                selectionRect = winRect
            } else if rect.width >= 6 && rect.height >= 6 {
                selectionRect = rect
            } else {
                selectionRect = nil
            }
            hoveredWindowRect = nil
            interaction = .none
            repositionFloatingControls()
            needsDisplay = true

        case .movingSelection, .resizingSelection:
            interaction = .none
            repositionFloatingControls()
            needsDisplay = true

        case .movingAnnotation(let id, _, let initialItem, let snapshotBeforeDrag),
             .resizingAnnotation(let id, _, let initialItem, let snapshotBeforeDrag):
            if let current = annotations.first(where: { $0.id == id }), current != initialItem {
                pushUndoSnapshot(snapshotBeforeDrag)
            }
            interaction = .none
            needsDisplay = true

        case .drawingAnnotation:
            if let draft = activeDraft {
                let valid: Bool
                switch draft.tool {
                case .freehand:
                    valid = draft.points.count >= 2
                case .mosaic:
                    if draft.mosaicStyle == .brush {
                        valid = draft.points.count >= 2
                    } else {
                        valid = abs(draft.end.x - draft.start.x) >= 3 && abs(draft.end.y - draft.start.y) >= 3
                    }
                case .rectangle, .ellipse, .line, .arrow:
                    valid = hypot(draft.end.x - draft.start.x, draft.end.y - draft.start.y) >= 3
                default:
                    valid = true
                }
                if valid {
                    pushUndoSnapshot()
                    annotations.append(draft)
                    if draft.hasResizeHandles {
                        selectAnnotation(draft)
                    }
                }
            }
            activeDraft = nil
            interaction = .none
            needsDisplay = true
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        // Right-click exits active drawing tool, deselects annotation, or cancels screenshot
        if toolbarModel.activeTool != .select {
            toolbarModel.activeTool = .select
            repositionFloatingControls()
            needsDisplay = true
        } else if selectedAnnotationID != nil {
            clearSelectedAnnotation()
        } else {
            onFinish?(.cancelled)
        }
    }

    // MARK: - Keyboard Shortcuts

    func handleKeyDown(_ event: NSEvent) -> Bool {
        // If typing into an active text field, let it handle keys except Escape
        if activeTextField != nil {
            if event.keyCode == 53 {
                cancelActiveTextField()
                return true
            }
            return false
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if event.keyCode == 53 { // Escape
            if toolbarModel.ocrText != nil {
                toolbarModel.ocrText = nil
                repositionFloatingControls()
                return true
            }
            if selectedAnnotationID != nil {
                clearSelectedAnnotation()
                return true
            }
            onFinish?(.cancelled)
            return true
        }

        // Delete / Forward-Delete removes selected annotation
        if (event.keyCode == 51 || event.keyCode == 117), let selID = selectedAnnotationID {
            deleteAnnotation(id: selID)
            return true
        }

        if event.keyCode == 36 || event.keyCode == 76 { // Return / Enter
            if selectionRect != nil {
                performConfirmCopy()
                return true
            }
        }

        if flags == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c":
                if selectionRect != nil {
                    performConfirmCopy()
                    return true
                }
            case "s":
                if selectionRect != nil {
                    performSave()
                    return true
                }
            case "p":
                if selectionRect != nil {
                    performPin()
                    return true
                }
            case "z":
                performUndo()
                return true
            default:
                break
            }
        } else if flags == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "z" {
            performRedo()
            return true
        } else if flags.isEmpty {
            if event.charactersIgnoringModifiers?.lowercased() == "c" && selectionRect == nil {
                let hex = sampledHexColor(at: currentMouse)
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(hex, forType: .string)
                NSSound(named: NSSound.Name("Pop"))?.play()
                onFinish?(.cancelled)
                return true
            }
        }

        // Arrow keys nudge selected annotation OR whole selection
        if let selID = selectedAnnotationID, let idx = annotations.firstIndex(where: { $0.id == selID }) {
            let step: CGFloat = flags.contains(.shift) ? 10 : 1
            var dx: CGFloat = 0
            var dy: CGFloat = 0
            switch event.keyCode {
            case 123: dx = -step
            case 124: dx = step
            case 125: dy = step
            case 126: dy = -step
            default: return false
            }
            pushUndoSnapshot()
            annotations[idx].translate(dx: dx, dy: dy)
            needsDisplay = true
            return true
        }

        if var sel = selectionRect {
            let step: CGFloat = flags.contains(.shift) ? 10 : 1
            var dx: CGFloat = 0
            var dy: CGFloat = 0
            switch event.keyCode {
            case 123: dx = -step
            case 124: dx = step
            case 125: dy = step
            case 126: dy = -step
            default: return false
            }
            sel.origin.x = min(max(0, sel.origin.x + dx), bounds.width - sel.width)
            sel.origin.y = min(max(0, sel.origin.y + dy), bounds.height - sel.height)
            offsetAnnotations(dx: dx, dy: dy)
            selectionRect = sel
            repositionFloatingControls()
            needsDisplay = true
            return true
        }

        return false
    }

    // MARK: - Annotations

    private func beginDrawingAnnotation(at pt: CGPoint) {
        let tool = toolbarModel.activeTool
        switch tool {
        case .text:
            spawnInlineTextField(at: pt)
            return

        case .number:
            let nextNum = (annotations.filter { $0.tool == .number }.map(\.stepNumber).max() ?? 0) + 1
            let item = AnnotationItem(
                tool: .number,
                color: toolbarModel.currentColor,
                lineWidth: toolbarModel.lineWidth,
                start: pt,
                stepNumber: nextNum
            )
            pushUndoSnapshot()
            annotations.append(item)
            selectAnnotation(item)
            needsDisplay = true
            return

        case .freehand:
            activeDraft = AnnotationItem(
                tool: .freehand,
                color: toolbarModel.currentColor,
                lineWidth: toolbarModel.lineWidth,
                start: pt,
                end: pt,
                points: [pt]
            )
            interaction = .drawingAnnotation
            needsDisplay = true

        case .mosaic:
            let fillMode = toolbarModel.mosaicFillMode
            if fillMode == .pixelate && pixelatedImage == nil {
                pixelatedImage = AnnotationRenderer.makePixelatedImage(
                    from: display.image,
                    pixelScale: max(12, 10 * display.scale)
                )
            }
            let style = toolbarModel.mosaicStyle
            activeDraft = AnnotationItem(
                tool: .mosaic,
                color: toolbarModel.currentMosaicColor,
                lineWidth: toolbarModel.lineWidth,
                start: pt,
                end: pt,
                points: style == .brush ? [pt] : [],
                mosaicStyle: style,
                mosaicFillMode: fillMode
            )
            interaction = .drawingAnnotation
            needsDisplay = true

        case .rectangle, .ellipse, .line, .arrow:
            activeDraft = AnnotationItem(
                tool: tool,
                color: toolbarModel.currentColor,
                lineWidth: toolbarModel.lineWidth,
                start: pt,
                end: pt
            )
            interaction = .drawingAnnotation
            needsDisplay = true

        case .select:
            break
        }
    }

    private func spawnInlineTextField(at pt: CGPoint, editingExisting: AnnotationItem? = nil) {
        commitActiveTextField()
        editingTextOriginal = editingExisting
        selectedAnnotationID = editingExisting?.id
        toolbarModel.selectedAnnotationTool = editingExisting?.tool
        textFieldOrigin = editingExisting?.start ?? pt

        let fontSize = editingExisting?.fontSize ?? toolbarModel.fontSize
        let textColor = editingExisting?.color ?? toolbarModel.currentColor
        let initialText = editingExisting?.text ?? ""

        if let editingExisting {
            toolbarModel.fontSize = editingExisting.fontSize
            syncPaletteIndex(for: editingExisting.color)
        }

        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let measuredW = (initialText as NSString).size(withAttributes: [.font: font]).width
        let initialW = max(180, measuredW + 28)
        let initialH = max(fontSize + 12, 28)

        let tf = NSTextField(frame: NSRect(x: textFieldOrigin.x - 4, y: textFieldOrigin.y - 4, width: initialW, height: initialH))
        tf.stringValue = initialText
        tf.font = font
        tf.textColor = textColor
        tf.isBordered = false
        tf.drawsBackground = true
        tf.backgroundColor = NSColor.black.withAlphaComponent(0.42)
        tf.focusRingType = .none
        tf.wantsLayer = true
        tf.layer?.cornerRadius = 4
        tf.layer?.borderWidth = 1.2
        tf.layer?.borderColor = NSColor.systemBlue.withAlphaComponent(0.9).cgColor
        tf.placeholderString = "输入文字，回车确认"
        tf.delegate = self
        addSubview(tf)
        window?.makeFirstResponder(tf)
        if !initialText.isEmpty, let editor = tf.currentEditor() {
            editor.selectedRange = NSRange(location: initialText.utf16.count, length: 0)
        }
        activeTextField = tf
        needsDisplay = true
    }

    func controlTextDidChange(_ obj: Notification) {
        resizeActiveTextFieldToFit()
    }

    private func resizeActiveTextFieldToFit() {
        guard let tf = activeTextField, let font = tf.font else { return }
        let str = tf.stringValue.isEmpty ? "输入文字，回车确认" : tf.stringValue
        let textSize = (str as NSString).size(withAttributes: [.font: font])
        let maxW = max(180, bounds.width - tf.frame.minX - 16)
        let newW = min(maxW, max(180, textSize.width + 28))
        let newH = max(font.pointSize + 12, textSize.height + 10)
        tf.frame = NSRect(x: tf.frame.minX, y: tf.frame.minY, width: newW, height: newH)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(insertNewline(_:)) {
            commitActiveTextField()
            return true
        }
        if commandSelector == #selector(cancelOperation(_:)) {
            cancelActiveTextField()
            return true
        }
        return false
    }

    private func commitActiveTextField() {
        guard let tf = activeTextField else { return }
        let trimmed = tf.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let editing = editingTextOriginal
        let finalColor = tf.textColor ?? toolbarModel.currentColor
        let finalFontSize = tf.font?.pointSize ?? toolbarModel.fontSize

        tf.removeFromSuperview()
        activeTextField = nil
        editingTextOriginal = nil
        window?.makeFirstResponder(self)

        if let editing {
            if trimmed.isEmpty {
                // Clearing text and hitting Return deletes the annotation
                pushUndoSnapshot()
                annotations.removeAll { $0.id == editing.id }
                clearSelectedAnnotation()
            } else if let idx = annotations.firstIndex(where: { $0.id == editing.id }) {
                if annotations[idx].text != trimmed || annotations[idx].color != finalColor || annotations[idx].fontSize != finalFontSize {
                    pushUndoSnapshot()
                    annotations[idx].text = trimmed
                    annotations[idx].color = finalColor
                    annotations[idx].fontSize = finalFontSize
                }
                selectAnnotation(annotations[idx])
            }
            needsDisplay = true
            return
        }

        if !trimmed.isEmpty {
            let item = AnnotationItem(
                tool: .text,
                color: finalColor,
                start: textFieldOrigin,
                text: trimmed,
                fontSize: finalFontSize
            )
            pushUndoSnapshot()
            annotations.append(item)
            selectAnnotation(item)
            needsDisplay = true
        }
    }

    private func cancelActiveTextField() {
        activeTextField?.removeFromSuperview()
        activeTextField = nil
        // Keep original text annotation intact if we were editing one
        if let editing = editingTextOriginal {
            selectedAnnotationID = editing.id
            toolbarModel.selectedAnnotationTool = editing.tool
            editingTextOriginal = nil
        }
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    // MARK: - Annotation Selection / Edit / Delete Helpers

    private func hitTestSelectableAnnotation(at pt: CGPoint) -> AnnotationItem? {
        let activeTool = toolbarModel.activeTool
        for item in annotations.reversed() where item.id != editingTextOriginal?.id {
            let allowHit: Bool
            switch activeTool {
            case .select:
                allowHit = true
            case .rectangle, .ellipse, .line, .arrow, .text, .number:
                allowHit = (item.tool == activeTool)
            case .freehand, .mosaic:
                allowHit = false
            }
            if allowHit && item.hitTest(at: pt) {
                return item
            }
        }
        return nil
    }

    private func deleteBadgeRect(for item: AnnotationItem) -> CGRect {
        let size: CGFloat = 17
        let box = item.boundingRect
        let safeBounds = bounds.insetBy(dx: 4, dy: 4)

        if !item.hasResizeHandles {
            let x = min(max(safeBounds.minX, box.maxX - 8), safeBounds.maxX - size)
            let y = min(max(safeBounds.minY, box.minY - 8), safeBounds.maxY - size)
            return CGRect(x: x, y: y, width: size, height: size)
        }

        // Place outside top-right so it never overlaps corner/endpoint resize handles
        let candidates: [CGPoint] = [
            CGPoint(x: box.maxX + 6, y: box.minY - size - 6),
            CGPoint(x: box.maxX + 6, y: box.maxY + 6),
            CGPoint(x: box.minX - size - 6, y: box.minY - size - 6),
            CGPoint(x: box.maxX - size - 10, y: box.minY - size - 8),
            CGPoint(x: box.maxX - size - 10, y: box.maxY + 8),
        ]
        let handles = item.handlePositions().map(\.point)
        for origin in candidates {
            let rect = CGRect(x: origin.x, y: origin.y, width: size, height: size)
            guard safeBounds.contains(rect) else { continue }
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let overlapsHandle = handles.contains { hypot($0.x - center.x, $0.y - center.y) < 14 }
            if !overlapsHandle {
                return rect
            }
        }

        let fallbackX = min(max(safeBounds.minX, box.maxX + 6), safeBounds.maxX - size)
        let fallbackY = min(max(safeBounds.minY, box.minY - size - 6), safeBounds.maxY - size)
        return CGRect(x: fallbackX, y: fallbackY, width: size, height: size)
    }

    private func drawSelectedAnnotationChrome(for item: AnnotationItem, in ctx: CGContext) {
        let box = item.boundingRect
        ctx.saveGState()

        // Dashed blue bounding border (skip box for line/arrow since endpoint handles are cleaner)
        if item.tool != .line && item.tool != .arrow {
            let borderPath = CGPath(roundedRect: box, cornerWidth: 4, cornerHeight: 4, transform: nil)
            ctx.setStrokeColor(NSColor.systemBlue.withAlphaComponent(0.9).cgColor)
            ctx.setLineWidth(1.25)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.addPath(borderPath)
            ctx.strokePath()
        }

        // Resize / endpoint handles
        let handles = item.handlePositions()
        if !handles.isEmpty {
            ctx.setLineDash(phase: 0, lengths: [])
            let handleRadius: CGFloat = (item.tool == .line || item.tool == .arrow) ? 5.0 : 4.2
            for entry in handles {
                let handleRect = CGRect(
                    x: entry.point.x - handleRadius,
                    y: entry.point.y - handleRadius,
                    width: handleRadius * 2,
                    height: handleRadius * 2
                )
                ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 2, color: NSColor.black.withAlphaComponent(0.25).cgColor)
                ctx.setFillColor(NSColor.white.cgColor)
                ctx.fillEllipse(in: handleRect)
                ctx.setShadow(offset: .zero, blur: 0, color: nil)
                ctx.setStrokeColor(NSColor.systemBlue.cgColor)
                ctx.setLineWidth(1.5)
                ctx.strokeEllipse(in: handleRect)
            }
        }

        // Crisp red × delete button
        let delRect = deleteBadgeRect(for: item)
        ctx.setLineDash(phase: 0, lengths: [])
        ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 2, color: NSColor.black.withAlphaComponent(0.3).cgColor)
        ctx.setFillColor(NSColor.systemRed.cgColor)
        ctx.fillEllipse(in: delRect)
        ctx.setShadow(offset: .zero, blur: 0, color: nil)

        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1.6)
        ctx.setLineCap(.round)
        let inset: CGFloat = 4.8
        ctx.move(to: CGPoint(x: delRect.minX + inset, y: delRect.minY + inset))
        ctx.addLine(to: CGPoint(x: delRect.maxX - inset, y: delRect.maxY - inset))
        ctx.move(to: CGPoint(x: delRect.maxX - inset, y: delRect.minY + inset))
        ctx.addLine(to: CGPoint(x: delRect.minX + inset, y: delRect.maxY - inset))
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func selectAnnotation(_ item: AnnotationItem) {
        selectedAnnotationID = item.id
        let prevTool = toolbarModel.selectedAnnotationTool
        toolbarModel.selectedAnnotationTool = item.tool
        switch item.tool {
        case .text:
            toolbarModel.fontSize = item.fontSize
            syncPaletteIndex(for: item.color)
        case .mosaic:
            toolbarModel.mosaicStyle = item.mosaicStyle
            toolbarModel.mosaicFillMode = item.mosaicFillMode
            toolbarModel.lineWidth = item.lineWidth
            syncMosaicPaletteIndex(for: item.color)
        default:
            toolbarModel.lineWidth = item.lineWidth
            syncPaletteIndex(for: item.color)
        }
        if prevTool != item.tool && toolbarModel.activeTool == .select {
            DispatchQueue.main.async { [weak self] in
                self?.repositionFloatingControls()
            }
        }
    }

    private func clearSelectedAnnotation() {
        let hadSelection = selectedAnnotationID != nil
        selectedAnnotationID = nil
        let hadTool = toolbarModel.selectedAnnotationTool != nil
        toolbarModel.selectedAnnotationTool = nil
        if hadTool && toolbarModel.activeTool == .select {
            DispatchQueue.main.async { [weak self] in
                self?.repositionFloatingControls()
            }
        }
        if hadSelection {
            needsDisplay = true
        }
    }

    private func deleteAnnotation(id: UUID) {
        guard let idx = annotations.firstIndex(where: { $0.id == id }) else { return }
        pushUndoSnapshot()
        annotations.remove(at: idx)
        if selectedAnnotationID == id {
            clearSelectedAnnotation()
        }
        needsDisplay = true
    }

    private func applyToolbarStyleToSelectedAnnotation() {
        let color = toolbarModel.currentColor
        let fontSize = toolbarModel.fontSize
        if let tf = activeTextField {
            tf.textColor = color
            tf.font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
            resizeActiveTextFieldToFit()
        }
        guard let selID = selectedAnnotationID,
              let idx = annotations.firstIndex(where: { $0.id == selID }) else { return }

        var updated = annotations[idx]
        switch updated.tool {
        case .text:
            updated.color = color
            updated.fontSize = fontSize
        case .mosaic:
            updated.mosaicFillMode = toolbarModel.mosaicFillMode
            updated.color = toolbarModel.currentMosaicColor
            updated.lineWidth = toolbarModel.lineWidth
            if updated.mosaicFillMode == .pixelate && pixelatedImage == nil {
                pixelatedImage = AnnotationRenderer.makePixelatedImage(
                    from: display.image,
                    pixelScale: max(12, 10 * display.scale)
                )
            }
        case .rectangle, .ellipse, .line, .arrow, .freehand, .number:
            updated.color = color
            updated.lineWidth = toolbarModel.lineWidth
        case .select:
            break
        }

        if updated != annotations[idx] {
            pushUndoSnapshot()
            annotations[idx] = updated
            needsDisplay = true
        }
    }

    private func syncPaletteIndex(for color: NSColor) {
        guard let targetRGB = color.usingColorSpace(.sRGB) else { return }
        var bestIdx = 0
        var bestDist = CGFloat.greatestFiniteMagnitude
        for (i, candidate) in CaptureToolbarModel.palette.enumerated() {
            guard let c = candidate.usingColorSpace(.sRGB) else { continue }
            let d = abs(c.redComponent - targetRGB.redComponent)
                + abs(c.greenComponent - targetRGB.greenComponent)
                + abs(c.blueComponent - targetRGB.blueComponent)
            if d < bestDist {
                bestDist = d
                bestIdx = i
            }
        }
        toolbarModel.selectedColorIndex = bestIdx
    }

    private func syncMosaicPaletteIndex(for color: NSColor) {
        guard let targetRGB = color.usingColorSpace(.sRGB) else { return }
        var bestIdx = 0
        var bestDist = CGFloat.greatestFiniteMagnitude
        for (i, candidate) in CaptureToolbarModel.mosaicPalette.enumerated() {
            guard let c = candidate.usingColorSpace(.sRGB) else { continue }
            let d = abs(c.redComponent - targetRGB.redComponent)
                + abs(c.greenComponent - targetRGB.greenComponent)
                + abs(c.blueComponent - targetRGB.blueComponent)
            if d < bestDist {
                bestDist = d
                bestIdx = i
            }
        }
        toolbarModel.mosaicColorIndex = bestIdx
    }

    private func pushUndoSnapshot(_ snapshot: [AnnotationItem]? = nil) {
        undoStack.append(snapshot ?? annotations)
        redoStack.removeAll()
        toolbarModel.canUndo = !undoStack.isEmpty
    }

    private func performUndo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(annotations)
        annotations = previous
        if let selID = selectedAnnotationID, !annotations.contains(where: { $0.id == selID }) {
            clearSelectedAnnotation()
        }
        toolbarModel.canUndo = !undoStack.isEmpty
        needsDisplay = true
    }

    private func performRedo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(annotations)
        annotations = next
        if let selID = selectedAnnotationID, !annotations.contains(where: { $0.id == selID }) {
            clearSelectedAnnotation()
        }
        toolbarModel.canUndo = !undoStack.isEmpty
        needsDisplay = true
    }

    private func offsetAnnotations(dx: CGFloat, dy: CGFloat) {
        guard dx != 0 || dy != 0 else { return }
        for i in annotations.indices {
            annotations[i].start.x += dx
            annotations[i].start.y += dy
            annotations[i].end.x += dx
            annotations[i].end.y += dy
            for j in annotations[i].points.indices {
                annotations[i].points[j].x += dx
                annotations[i].points[j].y += dy
            }
        }
    }

    // MARK: - Actions (Copy / Save / Pin / OCR / Scroll / Record)

    private func renderCroppedImage() -> CGImage? {
        commitActiveTextField()
        guard let sel = selectionRect else { return nil }
        return AnnotationRenderer.renderFinalImage(
            baseImage: display.image,
            pixelatedImage: pixelatedImage,
            cropRectInPoints: sel,
            displaySizeInPoints: bounds.size,
            scale: display.scale,
            annotations: annotations
        )
    }

    private func performConfirmCopy() {
        guard let sel = selectionRect, let finalImg = renderCroppedImage() else { return }
        ScreenCaptureEngine.copyImageToPasteboard(finalImg, pointSize: sel.size)
        ScreenshotHistoryStore.shared.record(cgImage: finalImg, pointSize: sel.size, kind: .region)
        ScreenCaptureEngine.playCaptureSoundIfEnabled(ConfigStore.shared.config.screenshot.playCaptureSound)
        onFinish?(.cancelled)
    }

    private func performSave() {
        guard let sel = selectionRect, let finalImg = renderCroppedImage() else { return }
        let cfg = ConfigStore.shared.config.screenshot
        let saved = ScreenCaptureEngine.savePNG(finalImg, toDirectory: cfg.saveDirectory, prefix: "Sabeeer")
        if cfg.copyToClipboardOnSave {
            ScreenCaptureEngine.copyImageToPasteboard(finalImg, pointSize: sel.size)
        }
        ScreenshotHistoryStore.shared.record(cgImage: finalImg, pointSize: sel.size, kind: .region)
        ScreenCaptureEngine.playCaptureSoundIfEnabled(cfg.playCaptureSound)
        if let saved {
            NSWorkspace.shared.activateFileViewerSelecting([saved])
        }
        onFinish?(.cancelled)
    }

    private func performPin() {
        guard let sel = selectionRect, let finalImg = renderCroppedImage() else { return }
        // Place pinned window right on top of the exact selected region!
        let screenFrame = display.screen.frame
        let appKitOrigin = NSPoint(
            x: screenFrame.minX + sel.minX,
            y: screenFrame.maxY - sel.maxY
        )
        ScreenshotHistoryStore.shared.record(cgImage: finalImg, pointSize: sel.size, kind: .pinned)
        ScreenCaptureEngine.playCaptureSoundIfEnabled(ConfigStore.shared.config.screenshot.playCaptureSound)
        onFinish?(.cancelled)
        PinnedWindowManager.shared.pin(cgImage: finalImg, pointSize: sel.size, originAppKit: appKitOrigin)
    }

    private func performOCR() {
        guard let finalImg = renderCroppedImage() else { return }
        toolbarModel.isRunningOCR = true
        toolbarModel.ocrText = nil
        repositionFloatingControls()

        Task { @MainActor [weak self] in
            let text = await ScreenCaptureEngine.performOCR(on: finalImg)
            guard let self else { return }
            self.toolbarModel.isRunningOCR = false
            if text.isEmpty {
                self.toolbarModel.toastMessage = "未识别到文字"
            } else {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
                self.toolbarModel.ocrText = text
                self.toolbarModel.toastMessage = "已复制识别文字"
            }
            self.repositionFloatingControls()
        }
    }

    private func triggerScrollCapture() {
        guard let sel = selectionRect, let initialImg = renderCroppedImage() else { return }
        onFinish?(.startScrollCapture(screen: display.screen, displayLocalRect: sel, initialImage: initialImg))
    }

    private func triggerRecording(formatOverride: ScreenshotRecordingFormat?) {
        guard let sel = selectionRect else { return }
        onFinish?(.startRecording(screen: display.screen, displayLocalRect: sel, formatOverride: formatOverride))
    }

    // MARK: - Floating Controls Layout

    private func hideFloatingControlsWhileDragging() {
        toolbarHost?.isHidden = true
        quickPinButton?.isHidden = true
    }

    private func repositionFloatingControls() {
        guard let sel = selectionRect, sel.width >= 10, sel.height >= 10 else {
            hideFloatingControlsWhileDragging()
            return
        }

        // Quick Pin button right outside top-right corner (matching reference screenshot)
        if let pinBtn = quickPinButton {
            var px = sel.maxX + 10
            var py = sel.minY - 6
            if px + 34 > bounds.width - 8 {
                px = sel.maxX - 38
                py = sel.minY + 8
            }
            py = min(max(8, py), bounds.height - 40)
            pinBtn.frame = NSRect(x: px, y: py, width: 32, height: 32)
            pinBtn.isHidden = false
        }

        // Bottom frosted toolbar pill (auto-flips above/inside if near bottom edge)
        if let host = toolbarHost {
            host.layoutSubtreeIfNeeded()
            let size = host.fittingSize
            let barW = min(bounds.width - 24, max(480, size.width))
            let barH = max(44, size.height)

            var bx = sel.midX - barW / 2
            bx = min(max(12, bx), bounds.width - barW - 12)

            var by = sel.maxY + 12
            if by + barH > bounds.height - 12 {
                // Place above selection if space allows, else inside bottom of selection
                let aboveY = sel.minY - barH - 12
                if aboveY >= 12 {
                    by = aboveY
                } else {
                    by = max(12, sel.maxY - barH - 12)
                }
            }

            host.frame = NSRect(x: round(bx), y: round(by), width: round(barW), height: round(barH))
            host.isHidden = false
        }
    }

    // MARK: - Resize Handle Math

    private func hitTestHandle(at pt: CGPoint, in rect: CGRect) -> ResizeHandle? {
        let tol: CGFloat = 10
        let nearLeft = abs(pt.x - rect.minX) <= tol
        let nearRight = abs(pt.x - rect.maxX) <= tol
        let nearTop = abs(pt.y - rect.minY) <= tol
        let nearBottom = abs(pt.y - rect.maxY) <= tol
        let withinX = pt.x >= rect.minX - tol && pt.x <= rect.maxX + tol
        let withinY = pt.y >= rect.minY - tol && pt.y <= rect.maxY + tol

        if nearTop && nearLeft { return .topLeft }
        if nearTop && nearRight { return .topRight }
        if nearBottom && nearLeft { return .bottomLeft }
        if nearBottom && nearRight { return .bottomRight }
        if nearTop && withinX { return .top }
        if nearBottom && withinX { return .bottom }
        if nearLeft && withinY { return .left }
        if nearRight && withinY { return .right }
        return nil
    }

    private func updateCursor(for pt: CGPoint) {
        if let host = toolbarHost, !host.isHidden, host.frame.contains(pt) {
            NSCursor.arrow.set()
            return
        }
        if let pinBtn = quickPinButton, !pinBtn.isHidden, pinBtn.frame.contains(pt) {
            NSCursor.pointingHand.set()
            return
        }
        guard let sel = selectionRect else {
            NSCursor.crosshair.set()
            return
        }
        if let selID = selectedAnnotationID,
           let selectedItem = annotations.first(where: { $0.id == selID }) {
            if deleteBadgeRect(for: selectedItem).contains(pt) {
                NSCursor.pointingHand.set()
                return
            }
            if let handle = selectedItem.hitTestHandle(at: pt) {
                switch handle {
                case .left, .right: NSCursor.resizeLeftRight.set()
                case .top, .bottom: NSCursor.resizeUpDown.set()
                default: NSCursor.crosshair.set()
                }
                return
            }
            if selectedItem.hitTest(at: pt) {
                NSCursor.openHand.set()
                return
            }
        }
        if let handle = hitTestHandle(at: pt, in: sel) {
            switch handle {
            case .left, .right: NSCursor.resizeLeftRight.set()
            case .top, .bottom: NSCursor.resizeUpDown.set()
            default: NSCursor.crosshair.set()
            }
            return
        }
        if hitTestSelectableAnnotation(at: pt) != nil {
            NSCursor.openHand.set()
            return
        }
        if sel.contains(pt) {
            if toolbarModel.activeTool == .text {
                NSCursor.iBeam.set()
            } else if toolbarModel.activeTool.isDrawingTool {
                NSCursor.crosshair.set()
            } else {
                NSCursor.openHand.set()
            }
        } else {
            NSCursor.arrow.set()
        }
    }

    private func resizedRect(from initial: CGRect, handle: ResizeHandle, to pt: CGPoint) -> CGRect {
        var minX = initial.minX
        var maxX = initial.maxX
        var minY = initial.minY
        var maxY = initial.maxY
        let minSize: CGFloat = 16

        switch handle {
        case .topLeft:
            minX = min(pt.x, maxX - minSize)
            minY = min(pt.y, maxY - minSize)
        case .top:
            minY = min(pt.y, maxY - minSize)
        case .topRight:
            maxX = max(pt.x, minX + minSize)
            minY = min(pt.y, maxY - minSize)
        case .right:
            maxX = max(pt.x, minX + minSize)
        case .bottomRight:
            maxX = max(pt.x, minX + minSize)
            maxY = max(pt.y, minY + minSize)
        case .bottom:
            maxY = max(pt.y, minY + minSize)
        case .bottomLeft:
            minX = min(pt.x, maxX - minSize)
            maxY = max(pt.y, minY + minSize)
        case .left:
            minX = min(pt.x, maxX - minSize)
        }

        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func clampedToBounds(_ pt: CGPoint) -> CGPoint {
        CGPoint(x: min(max(0, pt.x), bounds.width), y: min(max(0, pt.y), bounds.height))
    }
}

// MARK: - SwiftUI Frosted Pill Toolbar (Matching Reference Screenshot)

private struct CaptureToolbarContainerView: View {
    @ObservedObject var model: CaptureToolbarModel

    var body: some View {
        VStack(spacing: 8) {
            // Main frosted pill toolbar
            HStack(spacing: 2) {
                toolButton(tool: .select, symbol: "cursorarrow", help: "选择 / 移动标注")
                toolButton(tool: .rectangle, symbol: "rectangle", help: "矩形")
                toolButton(tool: .ellipse, symbol: "circle", help: "椭圆")
                toolButton(tool: .line, symbol: "line.diagonal", help: "直线")
                toolButton(tool: .arrow, symbol: "arrow.up.right", help: "箭头")
                toolButton(tool: .freehand, symbol: "pencil.tip", help: "画笔")
                toolButton(tool: .mosaic, symbol: "checkerboard.rectangle", help: "马赛克")
                textToolButton
                toolButton(tool: .number, symbol: "1.circle", help: "序号标注")

                actionButton(symbol: "arrow.uturn.backward", disabled: !model.canUndo, help: "撤销 (⌘Z)") {
                    model.onUndo?()
                }

                toolbarDivider

                actionButton(
                    symbol: model.isRunningOCR ? "hourglass" : "text.viewfinder",
                    help: "OCR 文字识别"
                ) {
                    model.onOCR?()
                }
                actionButton(symbol: "scroll", help: "长截图（滚动拼接）") {
                    model.onScrollCapture?()
                }

                toolbarDivider

                actionButton(symbol: "record.circle", help: "区域录屏（视频）") {
                    model.onStartRecordVideo?()
                }
                gifRecordButton
                actionButton(symbol: "xmark", tint: .red, help: "取消 (Esc)") {
                    model.onCancel?()
                }
                actionButton(symbol: "pin.fill", help: "贴图到屏幕 (⌘P)") {
                    model.onPin?()
                }
                actionButton(symbol: "square.and.arrow.down", help: "保存图片 (⌘S)") {
                    model.onSave?()
                }
                confirmCopyButton
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(.regularMaterial)
                    .shadow(color: .black.opacity(0.28), radius: 12, y: 4)
            )
            .overlay(
                Capsule()
                    .stroke(Color.white.opacity(0.35), lineWidth: 0.75)
            )

            // Secondary style strip when an annotation tool is active or an annotation is selected
            if model.effectiveStyleTool.isDrawingTool {
                styleBar
            }

            // OCR Result card if OCR ran
            if let ocrText = model.ocrText {
                ocrResultBanner(ocrText)
            } else if let toast = model.toastMessage {
                Text(toast)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.black.opacity(0.75)))
            }
        }
        .padding(4)
        .sabeeerDisableFocusRing()
    }

    private var styleBar: some View {
        let styleTool = model.effectiveStyleTool
        return HStack(spacing: 10) {
            if styleTool == .mosaic {
                HStack(spacing: 4) {
                    mosaicModeButton(style: .rect, symbol: "rectangle.dashed", title: "矩形")
                    mosaicModeButton(style: .brush, symbol: "scribble.variable", title: "涂抹")
                }

                Divider().frame(height: 16)

                HStack(spacing: 4) {
                    mosaicFillButton(mode: .pixelate, symbol: "checkerboard.rectangle", title: "像素", help: "像素马赛克")
                    mosaicFillButton(mode: .solidColor, symbol: "square.fill", title: "纯色", help: "纯色遮盖（彻底擦除原像素，防 AI 逆向还原）")
                }

                if model.mosaicFillMode == .solidColor {
                    Divider().frame(height: 16)

                    HStack(spacing: 6) {
                        ForEach(0..<CaptureToolbarModel.mosaicPalette.count, id: \.self) { idx in
                            let nsColor = CaptureToolbarModel.mosaicPalette[idx]
                            Button {
                                model.mosaicColorIndex = idx
                                model.onStylePropertyChanged?()
                            } label: {
                                Circle()
                                    .fill(Color(nsColor: nsColor))
                                    .frame(width: 16, height: 16)
                                    .overlay(
                                        Circle()
                                            .stroke(
                                                model.mosaicColorIndex == idx ? Color.accentColor : Color.gray.opacity(0.45),
                                                lineWidth: model.mosaicColorIndex == idx ? 2.2 : 0.9
                                            )
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if model.mosaicStyle == .brush {
                    Divider().frame(height: 16)
                }
            } else {
                HStack(spacing: 6) {
                    ForEach(0..<CaptureToolbarModel.palette.count, id: \.self) { idx in
                        let nsColor = CaptureToolbarModel.palette[idx]
                        Button {
                            model.selectedColorIndex = idx
                            model.onStylePropertyChanged?()
                        } label: {
                            Circle()
                                .fill(Color(nsColor: nsColor))
                                .frame(width: 16, height: 16)
                                .overlay(
                                    Circle()
                                        .stroke(
                                            model.selectedColorIndex == idx ? Color.accentColor : Color.black.opacity(0.2),
                                            lineWidth: model.selectedColorIndex == idx ? 2.2 : 0.8
                                        )
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }

                Divider().frame(height: 16)
            }

            if styleTool == .text {
                HStack(spacing: 6) {
                    ForEach([14.0, 18.0, 26.0], id: \.self) { sz in
                        Button {
                            model.fontSize = sz
                            model.onStylePropertyChanged?()
                        } label: {
                            Text(sz == 14 ? "小" : (sz == 18 ? "中" : "大"))
                                .font(.caption.weight(model.fontSize == sz ? .bold : .regular))
                                .frame(width: 24, height: 22)
                                .background(
                                    RoundedRectangle(cornerRadius: 5)
                                        .fill(model.fontSize == sz ? Color.accentColor.opacity(0.2) : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else if styleTool != .mosaic || model.mosaicStyle == .brush {
                HStack(spacing: 8) {
                    ForEach([(2.0, 6.0), (3.5, 9.0), (6.0, 13.0)], id: \.0) { width, dotSize in
                        Button {
                            model.lineWidth = width
                            model.onStylePropertyChanged?()
                        } label: {
                            Circle()
                                .fill(model.lineWidth == width ? Color.accentColor : Color.primary.opacity(0.6))
                                .frame(width: dotSize, height: dotSize)
                                .frame(width: 22, height: 22)
                                .background(
                                    Circle()
                                        .fill(model.lineWidth == width ? Color.accentColor.opacity(0.18) : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(
            Capsule()
                .fill(.regularMaterial)
                .shadow(color: .black.opacity(0.2), radius: 8, y: 2)
        )
        .overlay(
            Capsule()
                .stroke(Color.white.opacity(0.3), lineWidth: 0.6)
        )
    }

    private func mosaicModeButton(style: MosaicStyle, symbol: String, title: String) -> some View {
        let active = model.mosaicStyle == style
        return Button {
            model.mosaicStyle = style
            model.onStyleLayoutChanged?()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.caption.weight(active ? .semibold : .regular))
            }
            .foregroundStyle(active ? Color.white : Color.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(active ? Color.accentColor : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }

    private func mosaicFillButton(mode: MosaicFillMode, symbol: String, title: String, help: String) -> some View {
        let active = model.mosaicFillMode == mode
        return Button {
            model.mosaicFillMode = mode
            model.onStylePropertyChanged?()
            model.onStyleLayoutChanged?()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.caption.weight(active ? .semibold : .regular))
            }
            .foregroundStyle(active ? Color.white : Color.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(active ? Color.accentColor : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func ocrResultBanner(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("OCR 识别结果（已复制到剪贴板）", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
                Spacer()
                Button("关闭") {
                    model.ocrText = nil
                    model.toastMessage = nil
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }
            ScrollView {
                Text(text)
                    .font(.system(size: 12))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 110)
        }
        .padding(10)
        .frame(width: 380)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.regularMaterial)
                .shadow(color: .black.opacity(0.25), radius: 10, y: 3)
        )
    }

    private var gifRecordButton: some View {
        Button {
            model.onStartRecordGIF?()
        } label: {
            Text("GIF")
                .font(.system(size: 10.5, weight: .heavy, design: .rounded))
                .foregroundStyle(Color.primary)
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .stroke(Color.primary.opacity(0.75), lineWidth: 1.2)
                )
                .frame(width: 32, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("录制 GIF 动图")
    }

    private var confirmCopyButton: some View {
        Button {
            model.onConfirmCopy?()
        } label: {
            ZStack {
                Circle()
                    .fill(Color(nsColor: .systemGreen))
                    .frame(width: 26, height: 26)
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 30, height: 30)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("复制并完成 (↩)")
    }

    private var textToolButton: some View {
        let active = model.activeTool == .text
        return Button {
            model.onSelectTool?(.text)
        } label: {
            Text("字")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(active ? Color.white : Color.primary)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(active ? Color.accentColor : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("文字批注")
    }

    private func toolButton(tool: AnnotationTool, symbol: String, help: String) -> some View {
        let active = model.activeTool == tool
        return Button {
            model.onSelectTool?(tool)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(active ? Color.white : Color.primary)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(active ? Color.accentColor : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func actionButton(
        symbol: String,
        tint: Color = .primary,
        weight: Font.Weight = .medium,
        disabled: Bool = false,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: weight))
                .foregroundStyle(disabled ? Color.secondary.opacity(0.4) : tint)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
    }

    private var toolbarDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.18))
            .frame(width: 1, height: 18)
            .padding(.horizontal, 4)
    }
}
