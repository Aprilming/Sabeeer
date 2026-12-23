import AppKit
import CoreImage
import Foundation
import ImageIO
@preconcurrency import MacSaberShared

public struct LaunchpadBackgroundRender: Equatable {
    public let image: NSImage?
    public let solidColor: NSColor?
    public let useVisualEffect: Bool
    /// Perceived luminance of the background (0 = dark, 1 = bright white).
    public let luminance: Double
    /// Scrim opacity to maintain classic Launchpad icon contrast.
    public let scrimOpacity: Double

    public static func == (lhs: LaunchpadBackgroundRender, rhs: LaunchpadBackgroundRender) -> Bool {
        lhs.image === rhs.image
            && lhs.solidColor == rhs.solidColor
            && lhs.useVisualEffect == rhs.useVisualEffect
            && abs(lhs.luminance - rhs.luminance) < 0.01
            && abs(lhs.scrimOpacity - rhs.scrimOpacity) < 0.01
    }
}

public final class LaunchpadWallpaperProvider: @unchecked Sendable {
    public static let shared = LaunchpadWallpaperProvider()

    private struct FileIdentity: Hashable {
        let modTime: TimeInterval
        let size: Int64
        let inode: UInt64
    }

    private struct CacheKey: Hashable {
        let path: String
        let identity: FileIdentity
        let blurBucket: Int
        let aspectBucket: Int
    }

    private struct FastCacheKey: Hashable {
        let sourcePath: String
        let blurBucket: Int
        let aspectBucket: Int
    }

    private struct FastCacheEntry {
        let image: NSImage
        let luminance: Double
        let filePath: String
        let identity: FileIdentity
    }

    private let lock = NSLock()
    private var cache: [CacheKey: (NSImage, Double)] = [:]
    private var fastCache: [FastCacheKey: FastCacheEntry] = [:]
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let renderQueue = DispatchQueue(label: "com.ming.sabeeer.launchpad.wallpaper", qos: .userInitiated)

    private init() {}

    /// Synchronous render (instant if cached; used for tests or immediate fallback).
    @MainActor
    public func renderBackground(for screen: NSScreen, config: LaunchpadConfig) -> LaunchpadBackgroundRender {
        let desktopURL = (config.backgroundStyle == .systemWallpaper) ? NSWorkspace.shared.desktopImageURL(for: screen) : nil
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return computeBackground(
            desktopURL: desktopURL,
            targetSize: screen.frame.size,
            config: config,
            isDarkAppearance: isDark
        )
    }

    /// Returns a cached result immediately if available without touching disk/CoreImage on the main thread.
    @MainActor
    public func cachedBackgroundIfAvailable(for screen: NSScreen, config: LaunchpadConfig) -> LaunchpadBackgroundRender? {
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        switch config.backgroundStyle {
        case .frostedGlass:
            return LaunchpadBackgroundRender(
                image: nil,
                solidColor: nil,
                useVisualEffect: true,
                luminance: isDark ? 0.18 : 0.72,
                scrimOpacity: isDark ? 0.12 : 0.06
            )
        case .solidColor:
            let color = NSColor(launchpadHex: config.solidBackgroundHex) ?? NSColor(calibratedRed: 0.14, green: 0.15, blue: 0.17, alpha: 1)
            return LaunchpadBackgroundRender(
                image: nil,
                solidColor: color,
                useVisualEffect: false,
                luminance: perceivedLuminance(of: color),
                scrimOpacity: 0.0
            )
        case .customImage:
            guard !config.customBackgroundImagePath.isEmpty,
                  let (img, lum) = lookupFastCache(
                      sourcePath: config.customBackgroundImagePath,
                      blurLevel: config.blurLevel,
                      targetSize: screen.frame.size
                  )
            else { return nil }
            return LaunchpadBackgroundRender(image: img, solidColor: nil, useVisualEffect: false, luminance: lum, scrimOpacity: 0.18)
        case .systemWallpaper:
            guard let desktopURL = NSWorkspace.shared.desktopImageURL(for: screen),
                  let (img, lum) = lookupFastCache(
                      sourcePath: desktopURL.path,
                      blurLevel: config.blurLevel,
                      targetSize: screen.frame.size
                  )
            else { return nil }
            return LaunchpadBackgroundRender(image: img, solidColor: nil, useVisualEffect: false, luminance: lum, scrimOpacity: 0.22)
        }
    }

    /// Renders the blurred wallpaper asynchronously off the main thread so opening Launchpad never hitches!
    @MainActor
    public func renderBackgroundAsync(
        for screen: NSScreen,
        config: LaunchpadConfig,
        completion: @escaping @MainActor (LaunchpadBackgroundRender) -> Void
    ) {
        if let cached = cachedBackgroundIfAvailable(for: screen, config: config) {
            completion(cached)
            return
        }
        let desktopURL = (config.backgroundStyle == .systemWallpaper) ? NSWorkspace.shared.desktopImageURL(for: screen) : nil
        let targetSize = screen.frame.size
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        renderQueue.async { [weak self] in
            guard let self else { return }
            let render = self.computeBackground(
                desktopURL: desktopURL,
                targetSize: targetSize,
                config: config,
                isDarkAppearance: isDark
            )
            DispatchQueue.main.async {
                completion(render)
            }
        }
    }

    public func clearCache() {
        lock.lock()
        cache.removeAll()
        fastCache.removeAll()
        lock.unlock()
    }

    private func computeBackground(
        desktopURL: URL?,
        targetSize: CGSize,
        config: LaunchpadConfig,
        isDarkAppearance: Bool
    ) -> LaunchpadBackgroundRender {
        switch config.backgroundStyle {
        case .frostedGlass:
            return LaunchpadBackgroundRender(
                image: nil,
                solidColor: nil,
                useVisualEffect: true,
                luminance: isDarkAppearance ? 0.18 : 0.72,
                scrimOpacity: isDarkAppearance ? 0.12 : 0.06
            )

        case .solidColor:
            let color = NSColor(launchpadHex: config.solidBackgroundHex) ?? NSColor(calibratedRed: 0.14, green: 0.15, blue: 0.17, alpha: 1)
            return LaunchpadBackgroundRender(
                image: nil,
                solidColor: color,
                useVisualEffect: false,
                luminance: perceivedLuminance(of: color),
                scrimOpacity: 0.0
            )

        case .customImage:
            if !config.customBackgroundImagePath.isEmpty,
               let url = resolveImageFileURL(from: URL(fileURLWithPath: config.customBackgroundImagePath)),
               let (img, lum) = loadAndBlurImage(
                   at: url,
                   sourcePath: config.customBackgroundImagePath,
                   blurLevel: config.blurLevel,
                   targetSize: targetSize
               ) {
                return LaunchpadBackgroundRender(
                    image: img,
                    solidColor: nil,
                    useVisualEffect: false,
                    luminance: lum,
                    scrimOpacity: 0.18
                )
            }
            return fallbackFrostedRender()

        case .systemWallpaper:
            if let desktopURL,
               let fileURL = resolveImageFileURL(from: desktopURL),
               let (img, lum) = loadAndBlurImage(
                   at: fileURL,
                   sourcePath: desktopURL.path,
                   blurLevel: config.blurLevel,
                   targetSize: targetSize
               ) {
                return LaunchpadBackgroundRender(
                    image: img,
                    solidColor: nil,
                    useVisualEffect: false,
                    luminance: lum,
                    scrimOpacity: 0.22
                )
            }
            return fallbackFrostedRender()
        }
    }

    private func fallbackFrostedRender() -> LaunchpadBackgroundRender {
        LaunchpadBackgroundRender(
            image: nil,
            solidColor: nil,
            useVisualEffect: true,
            luminance: 0.22,
            scrimOpacity: 0.16
        )
    }

    private func resolveImageFileURL(from url: URL) -> URL? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return nil }
        if !isDir.boolValue {
            return url
        }
        let allowedExts: Set<String> = ["heic", "jpg", "jpeg", "png", "tiff", "webp"]
        guard let children = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return nil
        }
        return children.first { allowedExts.contains($0.pathExtension.lowercased()) }
    }

    private func fileIdentity(for url: URL) -> FileIdentity? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        let modTime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        return FileIdentity(modTime: modTime, size: size, inode: inode)
    }

    private func makeCacheKey(url: URL, identity: FileIdentity, blurLevel: Double, targetSize: CGSize) -> CacheKey {
        let blurBucket = Int((min(max(blurLevel, 0), 1) * 20).rounded())
        let aspect = targetSize.height > 0 ? targetSize.width / targetSize.height : 1.6
        let aspectBucket = Int((aspect * 20).rounded())
        return CacheKey(path: url.path, identity: identity, blurBucket: blurBucket, aspectBucket: aspectBucket)
    }

    private func makeFastCacheKey(
        sourcePath: String,
        blurLevel: Double,
        targetSize: CGSize
    ) -> FastCacheKey {
        let blurBucket = Int((min(max(blurLevel, 0), 1) * 20).rounded())
        let aspect = targetSize.height > 0 ? targetSize.width / targetSize.height : 1.6
        let aspectBucket = Int((aspect * 20).rounded())
        return FastCacheKey(sourcePath: sourcePath, blurBucket: blurBucket, aspectBucket: aspectBucket)
    }

    private func lookupFastCache(sourcePath: String, blurLevel: Double, targetSize: CGSize) -> (NSImage, Double)? {
        let key = makeFastCacheKey(sourcePath: sourcePath, blurLevel: blurLevel, targetSize: targetSize)
        lock.lock()
        let entry = fastCache[key]
        lock.unlock()
        guard let entry else { return nil }
        // Verify the cached file identity cheaply (stat) so overwritten files at the same path invalidate.
        guard let currentIdentity = fileIdentity(for: URL(fileURLWithPath: entry.filePath)),
              currentIdentity == entry.identity
        else {
            lock.lock()
            fastCache.removeValue(forKey: key)
            lock.unlock()
            return nil
        }
        return (entry.image, entry.luminance)
    }

    private func loadAndBlurImage(at url: URL, sourcePath: String, blurLevel: Double, targetSize: CGSize) -> (NSImage, Double)? {
        let identity = fileIdentity(for: url) ?? FileIdentity(modTime: 0, size: 0, inode: 0)
        let key = makeCacheKey(url: url, identity: identity, blurLevel: blurLevel, targetSize: targetSize)
        let fastKey = makeFastCacheKey(
            sourcePath: sourcePath,
            blurLevel: blurLevel,
            targetSize: targetSize
        )
        lock.lock()
        if let cached = cache[key] {
            fastCache[fastKey] = FastCacheEntry(
                image: cached.0,
                luminance: cached.1,
                filePath: url.path,
                identity: identity
            )
            lock.unlock()
            return cached
        }
        lock.unlock()

        let clampedBlur = min(max(blurLevel, 0.0), 1.0)
        // Decode directly to a downsampled bitmap via ImageIO so 5K/6K HEIC wallpapers don't allocate huge buffers
        let decodeMaxDim: Int = clampedBlur > 0.25 ? 1152 : 1680
        let cgSource: CGImage
        let sourceOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        if let imageSource = CGImageSourceCreateWithURL(url as CFURL, sourceOpts as CFDictionary) {
            let thumbOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: decodeMaxDim,
            ]
            if let thumb = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, thumbOpts as CFDictionary) {
                cgSource = thumb
            } else if let fallbackImage = NSImage(contentsOf: url),
                      let fallbackCG = fallbackImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                cgSource = fallbackCG
            } else {
                return nil
            }
        } else if let fallbackImage = NSImage(contentsOf: url),
                  let fallbackCG = fallbackImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            cgSource = fallbackCG
        } else {
            return nil
        }

        let srcW = CGFloat(cgSource.width)
        let srcH = CGFloat(cgSource.height)
        guard srcW > 0, srcH > 0 else { return nil }

        let aspect = targetSize.height > 0 ? targetSize.width / targetSize.height : 1.6
        let dstAspect = max(0.3, aspect)
        let srcAspect = srcW / srcH
        var cropRect = CGRect(x: 0, y: 0, width: srcW, height: srcH)
        if srcAspect > dstAspect {
            let newW = srcH * dstAspect
            cropRect = CGRect(x: (srcW - newW) * 0.5, y: 0, width: newW, height: srcH)
        } else {
            let newH = srcW / dstAspect
            cropRect = CGRect(x: 0, y: (srcH - newH) * 0.5, width: srcW, height: newH)
        }

        var ciImage = CIImage(cgImage: cgSource).cropped(to: cropRect)
        ciImage = ciImage.transformed(by: CGAffineTransform(translationX: -cropRect.origin.x, y: -cropRect.origin.y))

        // Downscale more aggressively when blurred (visually identical, 3x faster & lighter on GPU)
        let maxDim: CGFloat = clampedBlur > 0.25 ? 960 : 1440
        let scale = min(1.0, maxDim / max(cropRect.width, cropRect.height))
        if scale < 1.0 {
            ciImage = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }

        let extent = ciImage.extent.integral
        let lum = computeAverageLuminance(of: ciImage, extent: extent)

        // Scale blur sigma proportionally to downscaled resolution
        let radius = clampedBlur * (clampedBlur > 0.25 ? 28.0 : 38.0)
        let outputCI: CIImage
        if radius > 0.5 {
            outputCI = ciImage
                .clampedToExtent()
                .applyingGaussianBlur(sigma: radius)
                .cropped(to: extent)
        } else {
            outputCI = ciImage.cropped(to: extent)
        }

        guard let outputCG = ciContext.createCGImage(outputCI, from: extent) else {
            return nil
        }
        let resultNSImage = NSImage(cgImage: outputCG, size: targetSize)

        lock.lock()
        if cache.count > 10 {
            cache.removeAll()
        }
        if fastCache.count > 10 {
            fastCache.removeAll()
        }
        cache[key] = (resultNSImage, lum)
        fastCache[fastKey] = FastCacheEntry(
            image: resultNSImage,
            luminance: lum,
            filePath: url.path,
            identity: identity
        )
        lock.unlock()
        return (resultNSImage, lum)
    }

    private func computeAverageLuminance(of image: CIImage, extent: CGRect) -> Double {
        guard let filter = CIFilter(name: "CIAreaAverage") else { return 0.3 }
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(CIVector(cgRect: extent), forKey: kCIInputExtentKey)
        guard let output = filter.outputImage else { return 0.3 }

        var bitmap = [UInt8](repeating: 0, count: 4)
        ciContext.render(
            output,
            toBitmap: &bitmap,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )
        let r = Double(bitmap[0]) / 255.0
        let g = Double(bitmap[1]) / 255.0
        let b = Double(bitmap[2]) / 255.0
        return 0.2126 * r + 0.7152 * g + 0.7222 * b
    }

    private func perceivedLuminance(of color: NSColor) -> Double {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        return 0.2126 * Double(rgb.redComponent) + 0.7152 * Double(rgb.greenComponent) + 0.7222 * Double(rgb.blueComponent)
    }
}

public extension NSColor {
    convenience init?(launchpadHex: String) {
        var cleaned = launchpadHex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") {
            cleaned.removeFirst()
        }
        guard cleaned.count == 6, let val = UInt64(cleaned, radix: 16) else { return nil }
        let r = CGFloat((val >> 16) & 0xFF) / 255.0
        let g = CGFloat((val >> 8) & 0xFF) / 255.0
        let b = CGFloat(val & 0xFF) / 255.0
        self.init(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }

    var launchpadHexString: String {
        let rgb = usingColorSpace(.sRGB) ?? self
        let r = Int((rgb.redComponent * 255).rounded())
        let g = Int((rgb.greenComponent * 255).rounded())
        let b = Int((rgb.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", min(max(r, 0), 255), min(max(g, 0), 255), min(max(b, 0), 255))
    }
}
