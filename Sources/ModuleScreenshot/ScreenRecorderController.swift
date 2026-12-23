import AppKit
import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import ImageIO
import MacSaberCore
import MacSaberShared
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
public final class ScreenRecorderController {
    private var borderPanel: NSPanel?
    private var controlPanel: NSPanel?
    private var toastPanel: NSPanel?
    private var durationTimer: Timer?
    private var stream: SCStream?
    private var streamOutput: RecordingStreamOutput?
    private var isActive = false

    private let model = ScreenRecorderControlModel()

    public init() {}

    public var isRecording: Bool { isActive }

    public func startRecording(
        screen: NSScreen,
        displayLocalRect: CGRect,
        formatOverride: ScreenshotRecordingFormat? = nil
    ) {
        guard !isActive else { return }
        guard ScreenCaptureEngine.hasScreenRecordingPermission else {
            ScreenCaptureEngine.requestScreenRecordingPermission(openSystemSettings: true)
            return
        }

        isActive = true
        let cfg = ConfigStore.shared.config.screenshot
        // Clicking the video button records MP4/MOV; clicking the GIF button forces GIF
        let effectiveFormat: ScreenshotRecordingFormat
        if let formatOverride {
            effectiveFormat = formatOverride
        } else {
            effectiveFormat = (cfg.recordingFormat == .gif) ? .mp4 : cfg.recordingFormat
        }

        model.elapsedSeconds = 0
        model.gifFrameCount = 0
        model.isPaused = false
        model.formatLabel = effectiveFormat.rawValue.uppercased()
        model.isGIF = (effectiveFormat == .gif)
        model.statusError = nil

        model.onTogglePause = { [weak self] in self?.togglePause() }
        model.onStopAndSave = { [weak self] in self?.stopAndSave() }
        model.onCancel = { [weak self] in self?.cancelRecording() }

        showBorderOverlay(screen: screen, localRect: displayLocalRect)
        showControlPanel(screen: screen, localRect: displayLocalRect)

        Task { @MainActor [weak self] in
            await self?.beginSCStream(
                screen: screen,
                displayLocalRect: displayLocalRect,
                config: cfg,
                format: effectiveFormat
            )
        }
    }

    public func cancelRecording() {
        guard isActive else { return }
        let out = streamOutput
        let sc = stream
        teardownUI()

        Task {
            try? await sc?.stopCapture()
            await out?.cancelAndDelete()
        }
    }

    private func togglePause() {
        guard isActive else { return }
        model.isPaused.toggle()
        streamOutput?.setPaused(model.isPaused)
    }

    private func stopAndSave() {
        guard isActive else { return }
        let out = streamOutput
        let sc = stream
        teardownUI()

        Task { @MainActor [weak self] in
            try? await sc?.stopCapture()
            if let savedURL = await out?.finish() {
                self?.showSavedToast(fileURL: savedURL)
            }
        }
    }

    private func teardownUI() {
        isActive = false
        durationTimer?.invalidate()
        durationTimer = nil
        borderPanel?.orderOut(nil)
        borderPanel = nil
        controlPanel?.orderOut(nil)
        controlPanel = nil
        stream = nil
        streamOutput = nil
    }

    // MARK: - SCStream Setup

    private func beginSCStream(
        screen: NSScreen,
        displayLocalRect: CGRect,
        config: ScreenshotConfig,
        format: ScreenshotRecordingFormat
    ) async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let did = ScreenCaptureEngine.displayID(for: screen)
            guard let scDisplay = content.displays.first(where: { $0.displayID == did }) else {
                teardownUI()
                return
            }

            var excludedIDs = Set<CGWindowID>()
            if let num = borderPanel?.windowNumber, let wid = CGWindowID(exactly: num), wid > 0 { excludedIDs.insert(wid) }
            if let num = controlPanel?.windowNumber, let wid = CGWindowID(exactly: num), wid > 0 { excludedIDs.insert(wid) }
            let excludedWindows = content.windows.filter { excludedIDs.contains($0.windowID) }

            let filter = SCContentFilter(display: scDisplay, excludingWindows: excludedWindows)

            let scale = max(1, screen.backingScaleFactor)
            let fps: Int
            let pixelW: Int
            let pixelH: Int

            if format == .gif {
                fps = min(max(10, config.recordingFPS), 15)
                let rawW = displayLocalRect.width * scale
                let rawH = displayLocalRect.height * scale
                let downScale = rawW > 960 ? (960 / rawW) : 1.0
                pixelW = max(16, Int(round(rawW * downScale)) & ~1)
                pixelH = max(16, Int(round(rawH * downScale)) & ~1)
            } else {
                fps = min(max(15, config.recordingFPS), 60)
                pixelW = max(16, Int(round(displayLocalRect.width * scale)) & ~1)
                pixelH = max(16, Int(round(displayLocalRect.height * scale)) & ~1)
            }

            let streamCfg = SCStreamConfiguration()
            streamCfg.sourceRect = displayLocalRect
            streamCfg.width = pixelW
            streamCfg.height = pixelH
            streamCfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
            streamCfg.pixelFormat = kCVPixelFormatType_32BGRA
            streamCfg.showsCursor = true
            streamCfg.queueDepth = 6
            streamCfg.capturesAudio = (format != .gif) && config.recordSystemAudio
            streamCfg.sampleRate = 48_000
            streamCfg.channelCount = 2

            let dirURL = URL(fileURLWithPath: (config.recordingSaveDirectory as NSString).expandingTildeInPath, isDirectory: true)
            try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            let prefix = (format == .gif) ? "Sabeeer_GIF" : "Sabeeer_Rec"
            let outputURL = dirURL.appendingPathComponent(
                ScreenCaptureEngine.timestampFilename(prefix: prefix, ext: format.fileExtension)
            )

            let output = try RecordingStreamOutput(
                outputURL: outputURL,
                format: format,
                width: pixelW,
                height: pixelH,
                fps: fps,
                recordAudio: streamCfg.capturesAudio
            ) { [weak self] count in
                Task { @MainActor in
                    self?.model.gifFrameCount = count
                }
            }

            let scStream = SCStream(filter: filter, configuration: streamCfg, delegate: nil)
            try scStream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
            if streamCfg.capturesAudio {
                try scStream.addStreamOutput(output, type: .audio, sampleHandlerQueue: output.queue)
            }

            try await scStream.startCapture()

            guard isActive else {
                try? await scStream.stopCapture()
                await output.cancelAndDelete()
                return
            }

            self.stream = scStream
            self.streamOutput = output

            durationTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.isActive, !self.model.isPaused else { return }
                    self.model.elapsedSeconds += 1
                }
            }
        } catch {
            model.statusError = "录屏启动失败：\(error.localizedDescription)"
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                self?.teardownUI()
            }
        }
    }

    // MARK: - Overlays & Toast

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
            strokeColor: NSColor.systemRed
        )
        borderView.autoresizingMask = [.width, .height]
        panel.contentView = borderView
        panel.orderFrontRegardless()
        borderPanel = panel
    }

    private func showControlPanel(screen: NSScreen, localRect: CGRect) {
        let host = NSHostingView(rootView: ScreenRecorderControlBar(model: model).sabeeerDisableFocusRing())
        let fitting = host.fittingSize
        let panelW = max(290, fitting.width)
        let panelH = max(44, fitting.height)

        let anchorX = screen.frame.minX + localRect.midX - panelW / 2
        let x = round(min(max(screen.visibleFrame.minX + 12, anchorX), screen.visibleFrame.maxX - panelW - 12))
        var y = round(screen.frame.maxY - localRect.maxY - panelH - 14)
        if y < screen.visibleFrame.minY + 12 {
            y = round(min(screen.visibleFrame.maxY - panelH - 12, screen.frame.maxY - localRect.minY + 14))
        }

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

    private func showSavedToast(fileURL: URL) {
        toastPanel?.orderOut(nil)
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int64) ?? 0
        let sizeStr = ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)

        let toastView = RecordingSavedToastView(
            filename: fileURL.lastPathComponent,
            sizeText: sizeStr,
            onReveal: { [weak self] in
                NSWorkspace.shared.activateFileViewerSelecting([fileURL])
                self?.toastPanel?.orderOut(nil)
                self?.toastPanel = nil
            },
            onCopyFile: { [weak self] in
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.writeObjects([fileURL as NSURL])
                if fileURL.pathExtension.lowercased() == "gif", let gifData = try? Data(contentsOf: fileURL) {
                    pb.setData(gifData, forType: NSPasteboard.PasteboardType(UTType.gif.identifier))
                }
                self?.toastPanel?.orderOut(nil)
                self?.toastPanel = nil
            },
            onOpen: { [weak self] in
                NSWorkspace.shared.open(fileURL)
                self?.toastPanel?.orderOut(nil)
                self?.toastPanel = nil
            },
            onClose: { [weak self] in
                self?.toastPanel?.orderOut(nil)
                self?.toastPanel = nil
            }
        )

        let host = NSHostingView(rootView: toastView.sabeeerDisableFocusRing())
        let size = host.fittingSize
        let w = max(360, size.width)
        let h = max(62, size.height)

        let vf = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let rect = NSRect(x: vf.maxX - w - 20, y: vf.maxY - h - 20, width: w, height: h)

        let panel = NSPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        host.frame = NSRect(origin: .zero, size: rect.size)
        panel.contentView = host
        panel.orderFrontRegardless()
        toastPanel = panel

        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 7_000_000_000)
            if self?.toastPanel === panel {
                panel.orderOut(nil)
                self?.toastPanel = nil
            }
        }
    }
}

// MARK: - SCStream Output Writer (MP4 / MOV / GIF)

private final class RecordingStreamOutput: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "com.ming.sabeeer.recording.writer", qos: .userInitiated)

    private let outputURL: URL
    private let format: ScreenshotRecordingFormat
    private let fps: Int

    // AVAssetWriter state (MP4 / MOV)
    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var hasStartedSession = false

    // GIF state (buffers previous frame to compute accurate real-time inter-frame delay)
    private var gifDestination: CGImageDestination?
    private var gifFrameCount: Int = 0
    private var pendingGifImage: CGImage?
    private var pendingGifPTS: CMTime?
    private let onGifFrameCountChanged: ((Int) -> Void)?
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    // Pause timing adjustment
    private var isPaused = false
    private var pauseStartPTS: CMTime?
    private var totalPausedOffset: CMTime = .zero
    private var isFinished = false

    init(
        outputURL: URL,
        format: ScreenshotRecordingFormat,
        width: Int,
        height: Int,
        fps: Int,
        recordAudio: Bool,
        onGifFrameCountChanged: ((Int) -> Void)? = nil
    ) throws {
        self.outputURL = outputURL
        self.format = format
        self.fps = fps
        self.onGifFrameCountChanged = onGifFrameCountChanged
        super.init()

        try? FileManager.default.removeItem(at: outputURL)

        if format == .gif {
            guard let dest = CGImageDestinationCreateWithURL(
                outputURL as CFURL,
                UTType.gif.identifier as CFString,
                0,
                nil
            ) else {
                throw ScreenCaptureError.captureFailed("无法创建 GIF 文件")
            }
            let gifProps: [CFString: Any] = [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
            ]
            CGImageDestinationSetProperties(dest, gifProps as CFDictionary)
            self.gifDestination = dest
        } else {
            let fileType: AVFileType = (format == .mp4) ? .mp4 : .mov
            let writer = try AVAssetWriter(outputURL: outputURL, fileType: fileType)

            let bitrate = max(4_000_000, width * height * 6)
            let videoSettings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: bitrate,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                    AVVideoMaxKeyFrameIntervalKey: fps * 2,
                ],
            ]
            let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            vInput.expectsMediaDataInRealTime = true
            if writer.canAdd(vInput) {
                writer.add(vInput)
            }
            self.videoInput = vInput

            if recordAudio {
                let audioSettings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 48_000,
                    AVNumberOfChannelsKey: 2,
                    AVEncoderBitRateKey: 128_000,
                ]
                let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
                aInput.expectsMediaDataInRealTime = true
                if writer.canAdd(aInput) {
                    writer.add(aInput)
                }
                self.audioInput = aInput
            }

            writer.startWriting()
            self.assetWriter = writer
        }
    }

    func setPaused(_ paused: Bool) {
        queue.async { [weak self] in
            guard let self, self.isPaused != paused else { return }
            self.isPaused = paused
            if !paused {
                // Next arriving frame will finalize totalPausedOffset
            } else {
                self.pauseStartPTS = nil
            }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !isFinished, CMSampleBufferDataIsReady(sampleBuffer) else { return }

        if type == .screen {
            // Only accept complete frames from ScreenCaptureKit
            if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
               let statusRaw = attachments.first?[SCStreamFrameInfo.status] as? Int,
               let status = SCFrameStatus(rawValue: statusRaw),
               status != .complete {
                return
            }
        }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if isPaused {
            if pauseStartPTS == nil {
                pauseStartPTS = pts
            }
            return
        }
        if let pauseStart = pauseStartPTS {
            let delta = CMTimeSubtract(pts, pauseStart)
            if delta.isValid && delta > .zero {
                totalPausedOffset = CMTimeAdd(totalPausedOffset, delta)
            }
            pauseStartPTS = nil
        }

        if format == .gif {
            guard type == .screen,
                  let dest = gifDestination,
                  let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer)
            else { return }

            let adjustedPTS = CMTimeSubtract(pts, totalPausedOffset)
            let minGap = 1.0 / Double(max(8, fps))
            if let prevPTS = pendingGifPTS {
                let elapsed = CMTimeGetSeconds(CMTimeSubtract(adjustedPTS, prevPTS))
                if elapsed < minGap * 0.75 {
                    return // Throttle to target GIF FPS
                }
            }

            let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
            guard let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent) else { return }

            // Flush previous buffered frame using actual elapsed real-time delay
            if let prevImg = pendingGifImage, let prevPTS = pendingGifPTS {
                let rawDelay = CMTimeGetSeconds(CMTimeSubtract(adjustedPTS, prevPTS))
                let clampedDelay = min(2.0, max(minGap, rawDelay))
                appendGifFrame(prevImg, delay: clampedDelay, to: dest)
            }
            pendingGifImage = cgImage
            pendingGifPTS = adjustedPTS
            return
        }

        guard let writer = assetWriter, writer.status == .writing else { return }

        let adjustedBuffer = adjustTimestamp(sampleBuffer, subtracting: totalPausedOffset) ?? sampleBuffer
        let adjustedPTS = CMSampleBufferGetPresentationTimeStamp(adjustedBuffer)

        if !hasStartedSession {
            guard type == .screen else { return }
            writer.startSession(atSourceTime: adjustedPTS)
            hasStartedSession = true
        }

        if type == .screen, let vInput = videoInput, vInput.isReadyForMoreMediaData {
            vInput.append(adjustedBuffer)
        } else if type == .audio, let aInput = audioInput, aInput.isReadyForMoreMediaData {
            aInput.append(adjustedBuffer)
        }
    }

    func finish() async -> URL? {
        await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self, !self.isFinished else {
                    continuation.resume(returning: nil)
                    return
                }
                self.isFinished = true

                if self.format == .gif {
                    if let dest = self.gifDestination, let lastImg = self.pendingGifImage {
                        let fallbackDelay = 1.0 / Double(max(8, self.fps))
                        self.appendGifFrame(lastImg, delay: max(0.12, fallbackDelay), to: dest)
                        self.pendingGifImage = nil
                        self.pendingGifPTS = nil
                    }
                    guard let dest = self.gifDestination, self.gifFrameCount > 0 else {
                        try? FileManager.default.removeItem(at: self.outputURL)
                        continuation.resume(returning: nil)
                        return
                    }
                    let ok = CGImageDestinationFinalize(dest)
                    self.gifDestination = nil
                    continuation.resume(returning: ok ? self.outputURL : nil)
                    return
                }

                guard let writer = self.assetWriter, self.hasStartedSession else {
                    self.assetWriter?.cancelWriting()
                    try? FileManager.default.removeItem(at: self.outputURL)
                    continuation.resume(returning: nil)
                    return
                }

                self.videoInput?.markAsFinished()
                self.audioInput?.markAsFinished()
                writer.finishWriting {
                    let ok = writer.status == .completed
                    continuation.resume(returning: ok ? self.outputURL : nil)
                }
            }
        }
    }

    func cancelAndDelete() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume()
                    return
                }
                self.isFinished = true
                self.assetWriter?.cancelWriting()
                self.gifDestination = nil
                self.pendingGifImage = nil
                self.pendingGifPTS = nil
                try? FileManager.default.removeItem(at: self.outputURL)
                continuation.resume()
            }
        }
    }

    private func appendGifFrame(_ image: CGImage, delay: Double, to dest: CGImageDestination) {
        let frameProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFUnclampedDelayTime: delay,
                kCGImagePropertyGIFDelayTime: delay,
            ]
        ]
        CGImageDestinationAddImage(dest, image, frameProps as CFDictionary)
        gifFrameCount += 1
        onGifFrameCountChanged?(gifFrameCount)
    }

    private func adjustTimestamp(_ sampleBuffer: CMSampleBuffer, subtracting offset: CMTime) -> CMSampleBuffer? {
        guard offset > .zero else { return sampleBuffer }
        var count: CMItemCount = 0
        guard CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count) == noErr,
              count > 0
        else { return nil }

        var timing = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        guard CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: count, arrayToFill: &timing, entriesNeededOut: &count) == noErr else {
            return nil
        }

        for i in 0..<count {
            if timing[i].presentationTimeStamp.isValid {
                timing[i].presentationTimeStamp = CMTimeSubtract(timing[i].presentationTimeStamp, offset)
            }
            if timing[i].decodeTimeStamp.isValid {
                timing[i].decodeTimeStamp = CMTimeSubtract(timing[i].decodeTimeStamp, offset)
            }
        }

        var adjusted: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: count,
            sampleTimingArray: &timing,
            sampleBufferOut: &adjusted
        )
        return adjusted
    }
}

// MARK: - Recording Control Bar & Saved Toast Views

@MainActor
private final class ScreenRecorderControlModel: ObservableObject {
    @Published var elapsedSeconds: Int = 0
    @Published var gifFrameCount: Int = 0
    @Published var isPaused: Bool = false
    @Published var formatLabel: String = "MP4"
    @Published var isGIF: Bool = false
    @Published var statusError: String?

    var formattedTime: String {
        let m = elapsedSeconds / 60
        let s = elapsedSeconds % 60
        return String(format: "%02d:%02d", m, s)
    }

    var onTogglePause: (() -> Void)?
    var onStopAndSave: (() -> Void)?
    var onCancel: (() -> Void)?
}

private struct ScreenRecorderControlBar: View {
    @ObservedObject var model: ScreenRecorderControlModel

    var body: some View {
        HStack(spacing: 10) {
            if let err = model.statusError {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(err)
                    .font(.caption)
                    .lineLimit(2)
            } else {
                Circle()
                    .fill(model.isPaused ? Color.orange : Color.red)
                    .frame(width: 10, height: 10)

                Text(model.formattedTime)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))

                Text(model.formatLabel)
                    .font(.system(size: 10, weight: .bold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(model.isGIF ? Color.purple.opacity(0.22) : Color.primary.opacity(0.12)))
                    .foregroundStyle(model.isGIF ? Color.purple : Color.primary)

                if model.isGIF {
                    Text("\(model.gifFrameCount) 帧")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Divider().frame(height: 16)

                Button {
                    model.onTogglePause?()
                } label: {
                    Image(systemName: model.isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 13))
                }
                .buttonStyle(.borderless)
                .help(model.isPaused ? "继续录制" : "暂停录制")

                Button {
                    model.onStopAndSave?()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 11))
                        Text("停止")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.red))
                }
                .buttonStyle(.plain)

                Button {
                    model.onCancel?()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("取消录制")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            Capsule()
                .fill(.regularMaterial)
                .shadow(color: .black.opacity(0.28), radius: 12, y: 4)
        )
        .overlay(
            Capsule()
                .stroke(Color.white.opacity(0.35), lineWidth: 0.75)
        )
    }
}

private struct RecordingSavedToastView: View {
    let filename: String
    let sizeText: String
    let onReveal: () -> Void
    let onCopyFile: () -> Void
    let onOpen: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title2)
                .foregroundStyle(.green)

            VStack(alignment: .leading, spacing: 2) {
                Text("录屏已保存（\(sizeText)）")
                    .font(.subheadline.weight(.semibold))
                Text(filename)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 6)

            Button("访达") { onReveal() }
                .buttonStyle(.bordered)
                .controlSize(.small)

            Button("复制") { onCopyFile() }
                .buttonStyle(.bordered)
                .controlSize(.small)

            Button("播放") { onOpen() }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

            Button {
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.regularMaterial)
                .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.white.opacity(0.3), lineWidth: 0.75)
        )
    }
}
