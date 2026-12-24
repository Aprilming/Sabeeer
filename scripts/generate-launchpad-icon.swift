// Generates a brand-new, standalone Launchpad Dock icon (Big Sur / Sonoma style
// rounded-square base + classic 3x3 colorful launchpad grid) into an .iconset folder.
//
// Usage:
//   swift scripts/generate-launchpad-icon.swift <output.iconset>
//   iconutil -c icns <output.iconset> -o Resources/LaunchpadIcon.icns
//
// This icon is drawn entirely from scratch with CoreGraphics; it does not reuse
// any pixels or artwork from AppIcon.icns or any other icon in the repository.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let canvas: CGFloat = 1024

struct RGB {
    let r: CGFloat
    let g: CGFloat
    let b: CGFloat

    var color: CGColor {
        CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [r, g, b, 1])!
    }

    var alphaColor: (CGFloat) -> CGColor {
        { alpha in
            CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [r, g, b, alpha])!
        }
    }
}

let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

/// Converts a top-left-origin design rectangle into CoreGraphics' bottom-left space.
func topRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
    CGRect(x: x, y: canvas - y - h, width: w, height: h)
}

func fillLinearGradient(
    _ ctx: CGContext,
    path: CGPath,
    colors: [CGColor],
    locations: [CGFloat],
    start: CGPoint,
    end: CGPoint
) {
    guard let gradient = CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: locations) else { return }
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    ctx.drawLinearGradient(gradient, start: start, end: end, options: [])
    ctx.restoreGState()
}

/// Classic 3x3 launchpad glyph palette: each cell has a lighter top stop and deeper bottom stop.
let cellPalette: [(top: RGB, bottom: RGB)] = [
    (RGB(r: 0.38, g: 0.67, b: 1.00), RGB(r: 0.12, g: 0.40, b: 0.92)), // blue
    (RGB(r: 0.35, g: 0.88, b: 0.66), RGB(r: 0.04, g: 0.61, b: 0.44)), // green
    (RGB(r: 1.00, g: 0.76, b: 0.28), RGB(r: 0.94, g: 0.45, b: 0.08)), // amber-orange
    (RGB(r: 0.98, g: 0.46, b: 0.50), RGB(r: 0.84, g: 0.13, b: 0.25)), // rose-red
    (RGB(r: 0.74, g: 0.58, b: 0.99), RGB(r: 0.49, g: 0.24, b: 0.90)), // violet
    (RGB(r: 0.34, g: 0.85, b: 0.95), RGB(r: 0.03, g: 0.55, b: 0.72)), // cyan
    (RGB(r: 0.99, g: 0.89, b: 0.35), RGB(r: 0.88, g: 0.67, b: 0.06)), // yellow
    (RGB(r: 0.99, g: 0.55, b: 0.78), RGB(r: 0.86, g: 0.20, b: 0.53)), // pink
    (RGB(r: 0.52, g: 0.58, b: 0.99), RGB(r: 0.28, g: 0.31, b: 0.86)), // indigo
]

func renderIcon(size: Int) -> CGImage? {
    guard let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    let scale = CGFloat(size) / canvas
    ctx.scaleBy(x: scale, y: scale)
    let isSmall = size <= 32

    // MARK: Rounded-square macOS app icon base (Big Sur / Sonoma grid)
    let bodyRect = topRect(88, 88, 848, 848)
    let cornerRadius: CGFloat = 190
    let bodyPath = CGPath(roundedRect: bodyRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // Soft ambient drop shadow under the squircle
    if !isSmall {
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -16),
            blur: 34,
            color: CGColor(colorSpace: colorSpace, components: [0.05, 0.09, 0.18, 0.30])!
        )
        ctx.addPath(bodyPath)
        ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.86, 0.89, 0.94, 1])!)
        ctx.fillPath()
        ctx.restoreGState()
    }

    // Main silver-blue vertical gradient
    fillLinearGradient(
        ctx,
        path: bodyPath,
        colors: [
            CGColor(colorSpace: colorSpace, components: [0.985, 0.990, 0.998, 1])!,
            CGColor(colorSpace: colorSpace, components: [0.915, 0.940, 0.975, 1])!,
            CGColor(colorSpace: colorSpace, components: [0.780, 0.835, 0.915, 1])!,
        ],
        locations: [0.0, 0.48, 1.0],
        start: CGPoint(x: canvas / 2, y: bodyRect.maxY),
        end: CGPoint(x: canvas / 2, y: bodyRect.minY)
    )

    // Subtle diagonal sheen from top-left
    fillLinearGradient(
        ctx,
        path: bodyPath,
        colors: [
            CGColor(colorSpace: colorSpace, components: [1, 1, 1, 0.30])!,
            CGColor(colorSpace: colorSpace, components: [1, 1, 1, 0.0])!,
        ],
        locations: [0.0, 1.0],
        start: CGPoint(x: bodyRect.minX + 60, y: bodyRect.maxY - 20),
        end: CGPoint(x: bodyRect.minX + 520, y: bodyRect.maxY - 520)
    )

    // Inner rim highlight + faint outer edge definition
    ctx.saveGState()
    ctx.addPath(bodyPath)
    ctx.clip()
    ctx.addPath(bodyPath)
    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [1, 1, 1, 0.65])!)
    ctx.setLineWidth(12)
    ctx.strokePath()
    ctx.restoreGState()

    ctx.addPath(bodyPath)
    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [0.38, 0.47, 0.62, 0.35])!)
    ctx.setLineWidth(isSmall ? 4 : 3)
    ctx.strokePath()

    // MARK: Classic 3x3 colorful launchpad grid
    let gridOrigin: CGFloat = 238
    let cellSize: CGFloat = 148
    let gap: CGFloat = 52
    let cellRadius: CGFloat = 34

    for index in 0..<9 {
        let row = index / 3
        let col = index % 3
        let x = gridOrigin + CGFloat(col) * (cellSize + gap)
        let y = gridOrigin + CGFloat(row) * (cellSize + gap)
        let rect = topRect(x, y, cellSize, cellSize)
        let path = CGPath(roundedRect: rect, cornerWidth: cellRadius, cornerHeight: cellRadius, transform: nil)
        let palette = cellPalette[index]

        // Soft per-cell lift
        if !isSmall {
            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: -7),
                blur: 11,
                color: CGColor(colorSpace: colorSpace, components: [0.06, 0.10, 0.22, 0.24])!
            )
            ctx.addPath(path)
            ctx.setFillColor(palette.bottom.color)
            ctx.fillPath()
            ctx.restoreGState()
        }

        // Color gradient (lighter top -> deeper bottom)
        fillLinearGradient(
            ctx,
            path: path,
            colors: [palette.top.color, palette.bottom.color],
            locations: [0.0, 1.0],
            start: CGPoint(x: rect.midX, y: rect.maxY),
            end: CGPoint(x: rect.midX, y: rect.minY)
        )

        if !isSmall {
            // Top gloss highlight inside each tile
            let glossColors = [
                CGColor(colorSpace: colorSpace, components: [1, 1, 1, 0.34])!,
                CGColor(colorSpace: colorSpace, components: [1, 1, 1, 0.0])!,
            ]
            if let gloss = CGGradient(colorsSpace: colorSpace, colors: glossColors as CFArray, locations: [0.0, 1.0]) {
                ctx.saveGState()
                ctx.addPath(path)
                ctx.clip()
                ctx.drawLinearGradient(
                    gloss,
                    start: CGPoint(x: rect.midX, y: rect.maxY),
                    end: CGPoint(x: rect.midX, y: rect.midY - cellSize * 0.06),
                    options: []
                )
                ctx.restoreGState()
            }
        }

        // Crisp inner rim
        ctx.addPath(path)
        ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [1, 1, 1, isSmall ? 0.35 : 0.42])!)
        ctx.setLineWidth(isSmall ? 4 : 4.5)
        ctx.strokePath()
    }

    return ctx.makeImage()
}

// MARK: - Entry point

let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    fputs("Usage: swift generate-launchpad-icon.swift <output.iconset>\n", stderr)
    exit(1)
}

let outputDirectory = URL(fileURLWithPath: arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

let variants: [(name: String, pixels: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

var cache: [Int: CGImage] = [:]
for variant in variants {
    let image: CGImage
    if let cached = cache[variant.pixels] {
        image = cached
    } else {
        guard let rendered = renderIcon(size: variant.pixels) else {
            fputs("Failed to render \(variant.pixels)px icon\n", stderr)
            exit(1)
        }
        cache[variant.pixels] = rendered
        image = rendered
    }

    let destinationURL = outputDirectory.appendingPathComponent(variant.name)
    guard let destination = CGImageDestinationCreateWithURL(
        destinationURL as CFURL,
        UTType.png.identifier as CFString,
        1,
        nil
    ) else {
        fputs("Failed to create PNG destination for \(variant.name)\n", stderr)
        exit(1)
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        fputs("Failed to write \(variant.name)\n", stderr)
        exit(1)
    }
}

print("Generated Launchpad icon iconset at \(outputDirectory.path)")
