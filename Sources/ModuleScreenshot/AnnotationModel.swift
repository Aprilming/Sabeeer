import AppKit
import CoreGraphics
import CoreImage
import Foundation

public enum AnnotationTool: String, CaseIterable, Equatable, Hashable {
    case select
    case rectangle
    case ellipse
    case line
    case arrow
    case freehand
    case mosaic
    case text
    case number

    public var isDrawingTool: Bool {
        self != .select
    }
}

public enum MosaicStyle: String, CaseIterable, Equatable, Hashable {
    case rect
    case brush

    public var displayName: String {
        switch self {
        case .rect: return "矩形"
        case .brush: return "涂抹"
        }
    }
}

public enum MosaicFillMode: String, CaseIterable, Equatable, Hashable {
    case pixelate
    case solidColor

    public var displayName: String {
        switch self {
        case .pixelate: return "像素"
        case .solidColor: return "纯色"
        }
    }
}

public enum AnnotationHandle: Equatable, Hashable {
    case topLeft
    case top
    case topRight
    case right
    case bottomRight
    case bottom
    case bottomLeft
    case left
    case lineStart
    case lineEnd
}

public struct AnnotationItem: Identifiable, Equatable {
    public let id: UUID
    public let tool: AnnotationTool
    public var color: NSColor
    public var lineWidth: CGFloat
    public var start: CGPoint
    public var end: CGPoint
    public var points: [CGPoint]
    public var text: String
    public var fontSize: CGFloat
    public var stepNumber: Int
    public var mosaicScale: CGFloat
    public var mosaicStyle: MosaicStyle
    public var mosaicFillMode: MosaicFillMode

    public init(
        id: UUID = UUID(),
        tool: AnnotationTool,
        color: NSColor = .systemRed,
        lineWidth: CGFloat = 3,
        start: CGPoint = .zero,
        end: CGPoint = .zero,
        points: [CGPoint] = [],
        text: String = "",
        fontSize: CGFloat = 18,
        stepNumber: Int = 1,
        mosaicScale: CGFloat = 16,
        mosaicStyle: MosaicStyle = .brush,
        mosaicFillMode: MosaicFillMode = .pixelate
    ) {
        self.id = id
        self.tool = tool
        self.color = color
        self.lineWidth = lineWidth
        self.start = start
        self.end = end
        self.points = points
        self.text = text
        self.fontSize = fontSize
        self.stepNumber = stepNumber
        self.mosaicScale = mosaicScale
        self.mosaicStyle = mosaicStyle
        self.mosaicFillMode = mosaicFillMode
    }

    public var hasResizeHandles: Bool {
        switch tool {
        case .rectangle, .ellipse, .line, .arrow:
            return true
        case .mosaic:
            return mosaicStyle == .rect
        case .select, .freehand, .text, .number:
            return false
        }
    }

    public var boundingRect: CGRect {
        switch tool {
        case .select:
            return .zero
        case .rectangle, .ellipse, .line, .arrow:
            return AnnotationRenderer.normalizedRect(from: start, to: end)
        case .mosaic:
            switch mosaicStyle {
            case .rect:
                return AnnotationRenderer.normalizedRect(from: start, to: end)
            case .brush:
                let pad = max(14, lineWidth * 5.5) / 2
                return Self.pointsBoundingRect(points).insetBy(dx: -pad, dy: -pad)
            }
        case .freehand:
            let pad = max(4, lineWidth / 2 + 2)
            return Self.pointsBoundingRect(points).insetBy(dx: -pad, dy: -pad)
        case .text:
            return AnnotationRenderer.textBoundingRect(for: self)
        case .number:
            let radius = max(12, lineWidth * 3.5 + 4)
            let pad = radius + 2
            return CGRect(x: start.x - pad, y: start.y - pad, width: pad * 2, height: pad * 2)
        }
    }

    public func handlePositions() -> [(handle: AnnotationHandle, point: CGPoint)] {
        switch tool {
        case .rectangle, .ellipse:
            return Self.rectHandlePositions(for: AnnotationRenderer.normalizedRect(from: start, to: end))
        case .mosaic where mosaicStyle == .rect:
            return Self.rectHandlePositions(for: AnnotationRenderer.normalizedRect(from: start, to: end))
        case .line, .arrow:
            return [
                (.lineStart, start),
                (.lineEnd, end),
            ]
        default:
            return []
        }
    }

    public func hitTestHandle(at point: CGPoint, tolerance: CGFloat = 9) -> AnnotationHandle? {
        var bestHandle: AnnotationHandle?
        var bestDist = tolerance
        for entry in handlePositions() {
            let d = hypot(entry.point.x - point.x, entry.point.y - point.y)
            if d <= bestDist {
                bestDist = d
                bestHandle = entry.handle
            }
        }
        return bestHandle
    }

    public func hitTest(at point: CGPoint) -> Bool {
        switch tool {
        case .select:
            return false

        case .text:
            return AnnotationRenderer.textBoundingRect(for: self).contains(point)

        case .number:
            let radius = max(12, lineWidth * 3.5 + 4)
            return hypot(point.x - start.x, point.y - start.y) <= radius + 4

        case .rectangle:
            let r = AnnotationRenderer.normalizedRect(from: start, to: end)
            let tol = max(8, lineWidth + 5)
            guard r.insetBy(dx: -tol, dy: -tol).contains(point) else { return false }
            if r.width > tol * 2 && r.height > tol * 2 {
                return !r.insetBy(dx: tol, dy: tol).contains(point)
            }
            return true

        case .ellipse:
            let r = AnnotationRenderer.normalizedRect(from: start, to: end)
            let tol = max(8, lineWidth + 5)
            guard r.insetBy(dx: -tol, dy: -tol).contains(point) else { return false }
            let rx = r.width / 2
            let ry = r.height / 2
            if rx <= tol || ry <= tol {
                return true
            }
            let dx = point.x - r.midX
            let dy = point.y - r.midY
            let nx = dx / rx
            let ny = dy / ry
            let normDist = hypot(nx, ny)
            guard normDist > 0.001 else { return false }
            let gradLen = hypot(nx / rx, ny / ry)
            guard gradLen > 0.0001 else { return false }
            return abs(normDist - 1.0) / gradLen <= tol

        case .line, .arrow:
            let tol: CGFloat = tool == .arrow ? max(10, lineWidth * 1.8 + 5) : max(8, lineWidth + 5)
            return AnnotationRenderer.distanceFromPoint(point, toSegmentFrom: start, to: end) <= tol

        case .freehand:
            guard points.count >= 2 else { return false }
            let tol = max(8, lineWidth + 5)
            for i in 0..<(points.count - 1) {
                if AnnotationRenderer.distanceFromPoint(point, toSegmentFrom: points[i], to: points[i + 1]) <= tol {
                    return true
                }
            }
            return false

        case .mosaic:
            switch mosaicStyle {
            case .rect:
                let r = AnnotationRenderer.normalizedRect(from: start, to: end)
                return r.insetBy(dx: -4, dy: -4).contains(point)
            case .brush:
                guard points.count >= 2 else { return false }
                let tol = max(14, lineWidth * 5.5) / 2 + 4
                for i in 0..<(points.count - 1) {
                    if AnnotationRenderer.distanceFromPoint(point, toSegmentFrom: points[i], to: points[i + 1]) <= tol {
                        return true
                    }
                }
                return false
            }
        }
    }

    public mutating func translate(dx: CGFloat, dy: CGFloat) {
        start.x += dx
        start.y += dy
        end.x += dx
        end.y += dy
        for i in points.indices {
            points[i].x += dx
            points[i].y += dy
        }
    }

    public func translated(dx: CGFloat, dy: CGFloat) -> AnnotationItem {
        var copy = self
        copy.translate(dx: dx, dy: dy)
        return copy
    }

    public func resized(handle: AnnotationHandle, to point: CGPoint, minSize: CGFloat = 8) -> AnnotationItem {
        var copy = self
        switch handle {
        case .lineStart:
            copy.start = point
            return copy
        case .lineEnd:
            copy.end = point
            return copy
        default:
            let initial = AnnotationRenderer.normalizedRect(from: start, to: end)
            var minX = initial.minX
            var maxX = initial.maxX
            var minY = initial.minY
            var maxY = initial.maxY

            switch handle {
            case .topLeft:
                minX = min(point.x, maxX - minSize)
                minY = min(point.y, maxY - minSize)
            case .top:
                minY = min(point.y, maxY - minSize)
            case .topRight:
                maxX = max(point.x, minX + minSize)
                minY = min(point.y, maxY - minSize)
            case .right:
                maxX = max(point.x, minX + minSize)
            case .bottomRight:
                maxX = max(point.x, minX + minSize)
                maxY = max(point.y, minY + minSize)
            case .bottom:
                maxY = max(point.y, minY + minSize)
            case .bottomLeft:
                minX = min(point.x, maxX - minSize)
                maxY = max(point.y, minY + minSize)
            case .left:
                minX = min(point.x, maxX - minSize)
            case .lineStart, .lineEnd:
                break
            }

            copy.start = CGPoint(x: minX, y: minY)
            copy.end = CGPoint(x: maxX, y: maxY)
            return copy
        }
    }

    private static func rectHandlePositions(for rect: CGRect) -> [(handle: AnnotationHandle, point: CGPoint)] {
        [
            (.topLeft, CGPoint(x: rect.minX, y: rect.minY)),
            (.top, CGPoint(x: rect.midX, y: rect.minY)),
            (.topRight, CGPoint(x: rect.maxX, y: rect.minY)),
            (.right, CGPoint(x: rect.maxX, y: rect.midY)),
            (.bottomRight, CGPoint(x: rect.maxX, y: rect.maxY)),
            (.bottom, CGPoint(x: rect.midX, y: rect.maxY)),
            (.bottomLeft, CGPoint(x: rect.minX, y: rect.maxY)),
            (.left, CGPoint(x: rect.minX, y: rect.midY)),
        ]
    }

    private static func pointsBoundingRect(_ points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .zero }
        var minX = first.x
        var maxX = first.x
        var minY = first.y
        var maxY = first.y
        for pt in points.dropFirst() {
            minX = min(minX, pt.x)
            maxX = max(maxX, pt.x)
            minY = min(minY, pt.y)
            maxY = max(maxY, pt.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

public enum AnnotationRenderer {
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    /// Pre-computes a pixelated version of `baseImage` for smooth live mosaic brushing.
    public static func makePixelatedImage(from baseImage: CGImage, pixelScale: CGFloat = 18) -> CGImage? {
        let ciImage = CIImage(cgImage: baseImage)
        guard let filter = CIFilter(name: "CIPixellate") else { return nil }
        filter.setValue(ciImage, forKey: kCIInputImageKey)
        filter.setValue(max(8, pixelScale), forKey: kCIInputScaleKey)
        filter.setValue(CIVector(x: 0, y: 0), forKey: kCIInputCenterKey)
        guard let output = filter.outputImage else { return nil }
        let cropped = output.cropped(to: ciImage.extent)
        return ciContext.createCGImage(cropped, from: ciImage.extent)
    }

    /// Draws all annotations into a **flipped (top-left origin)** `CGContext` whose coordinate space
    /// matches display-local points (0..displayWidth, 0..displayHeight).
    public static func drawAnnotations(
        _ items: [AnnotationItem],
        in ctx: CGContext,
        pixelatedImage: CGImage?,
        displayBounds: CGRect,
        clipRect: CGRect
    ) {
        ctx.saveGState()
        ctx.clip(to: clipRect)

        for item in items {
            drawSingle(item, in: ctx, pixelatedImage: pixelatedImage, displayBounds: displayBounds)
        }

        ctx.restoreGState()
    }

    private static func drawSingle(
        _ item: AnnotationItem,
        in ctx: CGContext,
        pixelatedImage: CGImage?,
        displayBounds: CGRect
    ) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        ctx.setStrokeColor(item.color.cgColor)
        ctx.setFillColor(item.color.cgColor)
        ctx.setLineWidth(item.lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        switch item.tool {
        case .select:
            break

        case .rectangle:
            let rect = normalizedRect(from: item.start, to: item.end)
            guard rect.width > 1 || rect.height > 1 else { return }
            let path = CGPath(roundedRect: rect, cornerWidth: 3, cornerHeight: 3, transform: nil)
            ctx.addPath(path)
            ctx.strokePath()

        case .ellipse:
            let rect = normalizedRect(from: item.start, to: item.end)
            guard rect.width > 1 || rect.height > 1 else { return }
            ctx.strokeEllipse(in: rect)

        case .line:
            ctx.move(to: item.start)
            ctx.addLine(to: item.end)
            ctx.strokePath()

        case .arrow:
            drawArrow(from: item.start, to: item.end, lineWidth: item.lineWidth, color: item.color, in: ctx)

        case .freehand:
            guard item.points.count >= 2 else { return }
            let path = CGMutablePath()
            path.move(to: item.points[0])
            if item.points.count == 2 {
                path.addLine(to: item.points[1])
            } else {
                for i in 1..<item.points.count {
                    let prev = item.points[i - 1]
                    let curr = item.points[i]
                    let mid = CGPoint(x: (prev.x + curr.x) / 2, y: (prev.y + curr.y) / 2)
                    path.addQuadCurve(to: mid, control: prev)
                }
                if let last = item.points.last {
                    path.addLine(to: last)
                }
            }
            ctx.addPath(path)
            ctx.strokePath()

        case .mosaic:
            let shapePath: CGPath
            switch item.mosaicStyle {
            case .rect:
                let rect = normalizedRect(from: item.start, to: item.end)
                guard rect.width >= 2, rect.height >= 2 else { return }
                shapePath = CGPath(roundedRect: rect, cornerWidth: 2, cornerHeight: 2, transform: nil)
            case .brush:
                guard item.points.count >= 2 else { return }
                let path = CGMutablePath()
                path.move(to: item.points[0])
                for pt in item.points.dropFirst() {
                    path.addLine(to: pt)
                }
                let brushWidth = max(14, item.lineWidth * 5.5)
                shapePath = path.copy(
                    strokingWithWidth: brushWidth,
                    lineCap: .round,
                    lineJoin: .round,
                    miterLimit: 10
                )
            }

            switch item.mosaicFillMode {
            case .pixelate:
                guard let pixImg = pixelatedImage else { return }
                ctx.addPath(shapePath)
                ctx.clip()
                // Draw pixelated CGImage upright inside our flipped (top-left origin) context
                ctx.saveGState()
                ctx.translateBy(x: displayBounds.minX, y: displayBounds.maxY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(pixImg, in: CGRect(origin: .zero, size: displayBounds.size))
                ctx.restoreGState()

            case .solidColor:
                // Solid opaque redaction — completely erases underlying pixels to prevent AI recovery
                ctx.setFillColor(item.color.cgColor)
                ctx.addPath(shapePath)
                ctx.fillPath()
            }

        case .text:
            guard !item.text.isEmpty else { return }
            let font = NSFont.systemFont(ofSize: item.fontSize, weight: .semibold)
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
            shadow.shadowBlurRadius = 2.5
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: item.color,
                .shadow: shadow,
            ]
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            (item.text as NSString).draw(at: item.start, withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()

        case .number:
            let radius: CGFloat = max(12, item.lineWidth * 3.5 + 4)
            let circleRect = CGRect(
                x: item.start.x - radius,
                y: item.start.y - radius,
                width: radius * 2,
                height: radius * 2
            )
            // Subtle drop shadow + white outer ring + solid fill
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 3, color: NSColor.black.withAlphaComponent(0.35).cgColor)
            ctx.setFillColor(item.color.cgColor)
            ctx.fillEllipse(in: circleRect)
            ctx.restoreGState()

            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.92).cgColor)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: circleRect)

            let numStr = "\(item.stepNumber)"
            let font = NSFont.systemFont(ofSize: radius * 1.08, weight: .bold)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor.white,
            ]
            let textSize = (numStr as NSString).size(withAttributes: attrs)
            let textOrigin = CGPoint(
                x: item.start.x - textSize.width / 2,
                y: item.start.y - textSize.height / 2 - 0.5
            )
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            (numStr as NSString).draw(at: textOrigin, withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private static func drawArrow(
        from start: CGPoint,
        to end: CGPoint,
        lineWidth: CGFloat,
        color: NSColor,
        in ctx: CGContext
    ) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 2 else { return }

        let angle = atan2(dy, dx)
        let headLength = max(14, lineWidth * 4.2)
        let headHalfWidth = max(6.5, lineWidth * 2.1)
        let shaftTailHalfWidth = max(1.0, lineWidth * 0.35)
        let shaftHeadHalfWidth = max(2.0, lineWidth * 0.72)

        let effectiveHead = min(headLength, length * 0.55)
        let neckDist = length - effectiveHead

        // Build clean tapered arrow polygon in local coordinates along +X, then transform
        let ux = cos(angle)
        let uy = sin(angle)
        let px = -uy
        let py = ux

        func pt(_ along: CGFloat, _ perp: CGFloat) -> CGPoint {
            CGPoint(x: start.x + ux * along + px * perp, y: start.y + uy * along + py * perp)
        }

        let path = CGMutablePath()
        path.move(to: pt(0, -shaftTailHalfWidth))
        path.addLine(to: pt(neckDist, -shaftHeadHalfWidth))
        path.addLine(to: pt(neckDist - effectiveHead * 0.12, -headHalfWidth))
        path.addLine(to: pt(length, 0))
        path.addLine(to: pt(neckDist - effectiveHead * 0.12, headHalfWidth))
        path.addLine(to: pt(neckDist, shaftHeadHalfWidth))
        path.addLine(to: pt(0, shaftTailHalfWidth))
        path.closeSubpath()

        ctx.setFillColor(color.cgColor)
        ctx.addPath(path)
        ctx.fillPath()
    }

    public static func normalizedRect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(
            x: min(a.x, b.x),
            y: min(a.y, b.y),
            width: abs(a.x - b.x),
            height: abs(a.y - b.y)
        )
    }

    public static func distanceFromPoint(_ p: CGPoint, toSegmentFrom a: CGPoint, to b: CGPoint) -> CGFloat {
        let abx = b.x - a.x
        let aby = b.y - a.y
        let lenSq = abx * abx + aby * aby
        if lenSq <= 0.0001 {
            return hypot(p.x - a.x, p.y - a.y)
        }
        let t = max(0, min(1, ((p.x - a.x) * abx + (p.y - a.y) * aby) / lenSq))
        let projX = a.x + t * abx
        let projY = a.y + t * aby
        return hypot(p.x - projX, p.y - projY)
    }

    public static func textBoundingRect(for item: AnnotationItem) -> CGRect {
        let font = NSFont.systemFont(ofSize: item.fontSize, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let textSize = (item.text as NSString).size(withAttributes: attrs)
        return CGRect(
            x: item.start.x - 6,
            y: item.start.y - 4,
            width: max(28, textSize.width + 12),
            height: max(item.fontSize + 8, textSize.height + 8)
        )
    }

    /// Renders the final Retina cropped CGImage with all annotations baked in.
    public static func renderFinalImage(
        baseImage: CGImage,
        pixelatedImage: CGImage?,
        cropRectInPoints: CGRect,
        displaySizeInPoints: CGSize,
        scale: CGFloat,
        annotations: [AnnotationItem]
    ) -> CGImage? {
        let clampedCrop = cropRectInPoints.intersection(CGRect(origin: .zero, size: displaySizeInPoints))
        guard clampedCrop.width >= 2, clampedCrop.height >= 2 else { return nil }

        let pixelW = max(2, Int(round(clampedCrop.width * scale)))
        let pixelH = max(2, Int(round(clampedCrop.height * scale)))

        let colorSpace = baseImage.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.interpolationQuality = .high

        // 1. Draw the cropped base display image at full native resolution
        let sourcePixelRect = CGRect(
            x: clampedCrop.minX * scale,
            y: clampedCrop.minY * scale,
            width: clampedCrop.width * scale,
            height: clampedCrop.height * scale
        ).integral
        if let croppedBase = baseImage.cropping(to: sourcePixelRect) {
            ctx.draw(croppedBase, in: CGRect(x: 0, y: 0, width: pixelW, height: pixelH))
        }

        // 2. Transform context to top-left display-local point coordinates so annotations align pixel-for-pixel
        if !annotations.isEmpty {
            ctx.saveGState()
            ctx.translateBy(x: 0, y: CGFloat(pixelH))
            ctx.scaleBy(x: scale, y: -scale)
            ctx.translateBy(x: -clampedCrop.minX, y: -clampedCrop.minY)
            drawAnnotations(
                annotations,
                in: ctx,
                pixelatedImage: pixelatedImage,
                displayBounds: CGRect(origin: .zero, size: displaySizeInPoints),
                clipRect: clampedCrop
            )
            ctx.restoreGState()
        }

        return ctx.makeImage()
    }
}
