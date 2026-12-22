import AppKit
import CoreGraphics
import Foundation
import MacSaberShared
import ScreenCaptureKit
import UniformTypeIdentifiers
import Vision

public struct CapturedDisplay {
    public let screen: NSScreen
    public let displayID: CGDirectDisplayID
    public let image: CGImage
    public let scale: CGFloat
    /// Visible window frames in screen-local top-left point coordinates (front-to-back).
    public let windowRects: [CGRect]
}

public enum ScreenCaptureError: LocalizedError {
    case permissionDenied
    case displayNotFound
    case captureFailed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "需要授予「录屏与系统录音」权限才能截图和录屏。"
        case .displayNotFound:
            return "未找到可用显示器。"
        case .captureFailed(let reason):
            return "屏幕捕获失败：\(reason)"
        }
    }
}

public enum ScreenCaptureEngine {
    public static var hasScreenRecordingPermission: Bool {
        CGPreflightScreenCaptureAccess()
    }

    public static func requestScreenRecordingPermission(openSystemSettings: Bool = true) {
        _ = CGRequestScreenCaptureAccess()
        if openSystemSettings,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    public static func displayID(for screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            ?? CGMainDisplayID()
    }

    /// Converts an NSScreen's AppKit frame to Quartz global top-left coordinates.
    public static func quartzFrame(for screen: NSScreen) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let f = screen.frame
        return CGRect(
            x: f.origin.x,
            y: primaryHeight - f.origin.y - f.size.height,
            width: f.size.width,
            height: f.size.height
        )
    }

    /// Captures all connected displays at native Retina resolution along with visible window bounds.
    @MainActor
    public static func captureAllDisplays(excludingPID: pid_t? = nil) async throws -> [CapturedDisplay] {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { throw ScreenCaptureError.displayNotFound }

        if #available(macOS 14.0, *) {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                var results: [CapturedDisplay] = []

                for screen in screens {
                    let did = displayID(for: screen)
                    guard let scDisplay = content.displays.first(where: { $0.displayID == did }) else { continue }

                    let excludedApps = excludingPID.map { pid in
                        content.applications.filter { $0.processID == pid }
                    } ?? []
                    let filter = SCContentFilter(
                        display: scDisplay,
                        excludingApplications: excludedApps,
                        exceptingWindows: []
                    )

                    let scale = max(1, screen.backingScaleFactor)
                    let cfg = SCStreamConfiguration()
                    cfg.width = Int(screen.frame.width * scale)
                    cfg.height = Int(screen.frame.height * scale)
                    cfg.scalesToFit = false
                    cfg.showsCursor = false

                    let cgImage = try await SCScreenshotManager.captureImage(
                        contentFilter: filter,
                        configuration: cfg
                    )

                    let displayQuartz = quartzFrame(for: screen)
                    let winRects = extractWindowRects(
                        from: content.windows,
                        displayQuartzFrame: displayQuartz,
                        excludingPID: excludingPID
                    )

                    results.append(CapturedDisplay(
                        screen: screen,
                        displayID: did,
                        image: cgImage,
                        scale: CGFloat(cgImage.width) / max(1, screen.frame.width),
                        windowRects: winRects
                    ))
                }

                if !results.isEmpty {
                    return results
                }
            } catch {
                if !hasScreenRecordingPermission {
                    throw ScreenCaptureError.permissionDenied
                }
                throw ScreenCaptureError.captureFailed(error.localizedDescription)
            }
        }

        // Fallback for macOS 13
        var fallbackResults: [CapturedDisplay] = []
        for screen in screens {
            let did = displayID(for: screen)
            if let img = CGDisplayCreateImage(did) {
                let scale = CGFloat(img.width) / max(1, screen.frame.width)
                fallbackResults.append(CapturedDisplay(
                    screen: screen,
                    displayID: did,
                    image: img,
                    scale: scale,
                    windowRects: []
                ))
            }
        }
        guard !fallbackResults.isEmpty else {
            throw hasScreenRecordingPermission ? ScreenCaptureError.captureFailed("无法读取显示画面") : ScreenCaptureError.permissionDenied
        }
        return fallbackResults
    }

    /// Captures a specific live region in display-local top-left point coordinates (used for scrolling capture).
    @MainActor
    public static func captureRegion(
        displayLocalRect: CGRect,
        on screen: NSScreen,
        excludingWindowIDs: Set<CGWindowID> = []
    ) async throws -> CGImage {
        let did = displayID(for: screen)
        let scale = max(1, screen.backingScaleFactor)

        if #available(macOS 14.0, *) {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let scDisplay = content.displays.first(where: { $0.displayID == did }) else {
                throw ScreenCaptureError.displayNotFound
            }
            let excludedWindows = content.windows.filter { excludingWindowIDs.contains($0.windowID) }
            let filter = SCContentFilter(display: scDisplay, excludingWindows: excludedWindows)

            let cfg = SCStreamConfiguration()
            cfg.sourceRect = displayLocalRect
            cfg.width = max(2, Int(round(displayLocalRect.width * scale)))
            cfg.height = max(2, Int(round(displayLocalRect.height * scale)))
            cfg.scalesToFit = false
            cfg.showsCursor = false

            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        }

        guard let full = CGDisplayCreateImage(did) else {
            throw ScreenCaptureError.captureFailed("无法捕获区域")
        }
        let imgScale = CGFloat(full.width) / max(1, screen.frame.width)
        let cropRect = CGRect(
            x: displayLocalRect.minX * imgScale,
            y: displayLocalRect.minY * imgScale,
            width: displayLocalRect.width * imgScale,
            height: displayLocalRect.height * imgScale
        ).integral
        guard let cropped = full.cropping(to: cropRect) else {
            throw ScreenCaptureError.captureFailed("区域裁剪失败")
        }
        return cropped
    }

    @MainActor
    private static func extractWindowRects(
        from windows: [SCWindow],
        displayQuartzFrame: CGRect,
        excludingPID: pid_t?
    ) -> [CGRect] {
        var candidates: [(layer: Int, rect: CGRect)] = []
        let skipOwners: Set<String> = ["Window Server", "WindowServer", "Dock", "Control Center", "Notification Center"]
        let ownPID = ProcessInfo.processInfo.processIdentifier
        // Own-app panels (Launchpad, battery, shelf, clipboard…) often live above layer 0;
        // only snap to those that are actually visible.
        let ownVisibleWindowNumbers: Set<Int> = Set(
            NSApp.windows
                .filter { $0.isVisible && $0.alphaValue > 0.01 }
                .map(\.windowNumber)
        )
        for win in windows {
            guard win.isOnScreen else { continue }
            let isOwn = win.owningApplication?.processID == ownPID
            if isOwn {
                guard ownVisibleWindowNumbers.contains(Int(win.windowID)) else { continue }
            } else {
                guard win.windowLayer == 0 else { continue }
            }
            if let pid = excludingPID, win.owningApplication?.processID == pid { continue }
            if let appName = win.owningApplication?.applicationName, skipOwners.contains(appName) { continue }
            let f = win.frame
            guard f.width >= 40, f.height >= 40 else { continue }
            let clipped = f.intersection(displayQuartzFrame)
            guard !clipped.isNull, clipped.width >= 40, clipped.height >= 40 else { continue }
            let local = CGRect(
                x: clipped.minX - displayQuartzFrame.minX,
                y: clipped.minY - displayQuartzFrame.minY,
                width: clipped.width,
                height: clipped.height
            )
            candidates.append((win.windowLayer, local))
        }
        // Higher layers sit in front; keep original order within the same layer.
        return candidates.enumerated()
            .sorted { lhs, rhs in
                lhs.element.layer != rhs.element.layer
                    ? lhs.element.layer > rhs.element.layer
                    : lhs.offset < rhs.offset
            }
            .map(\.element.rect)
    }

    // MARK: - OCR (Vision)

    public static func performOCR(on image: CGImage) async -> String {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
                request.usesLanguageCorrection = true

                let handler = VNImageRequestHandler(cgImage: image, options: [:])
                do {
                    try handler.perform([request])
                    let lines = (request.results ?? []).compactMap { obs in
                        obs.topCandidates(1).first?.string
                    }
                    continuation.resume(returning: lines.joined(separator: "\n"))
                } catch {
                    continuation.resume(returning: "")
                }
            }
        }
    }

    // MARK: - Output Helpers

    @MainActor
    public static func copyImageToPasteboard(_ cgImage: CGImage, pointSize: NSSize? = nil) {
        let size = pointSize ?? NSSize(
            width: CGFloat(cgImage.width) / (NSScreen.main?.backingScaleFactor ?? 2),
            height: CGFloat(cgImage.height) / (NSScreen.main?.backingScaleFactor ?? 2)
        )
        let nsImage = NSImage(cgImage: cgImage, size: size)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([nsImage])
        if let pngData = pngData(from: cgImage) {
            pb.setData(pngData, forType: .png)
        }
    }

    public static func pngData(from cgImage: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    public static func timestampFilename(prefix: String, ext: String) -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return "\(prefix)_\(df.string(from: Date())).\(ext)"
    }

    @discardableResult
    public static func savePNG(_ cgImage: CGImage, toDirectory directoryPath: String, prefix: String = "Sabeeer") -> URL? {
        guard let data = pngData(from: cgImage) else { return nil }
        let dirURL = URL(fileURLWithPath: (directoryPath as NSString).expandingTildeInPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        let fileURL = dirURL.appendingPathComponent(timestampFilename(prefix: prefix, ext: "png"))
        do {
            try data.write(to: fileURL, options: .atomic)
            return fileURL
        } catch {
            return nil
        }
    }

    public static func playCaptureSoundIfEnabled(_ enabled: Bool) {
        guard enabled else { return }
        NSSound(named: NSSound.Name("Glass"))?.play()
    }
}
