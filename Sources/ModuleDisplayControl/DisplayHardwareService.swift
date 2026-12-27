import CoreGraphics
import Foundation

public struct DDCProbeResult: Equatable {
    public let stableID: String
    public let brightness: DDCReading?
    public let contrast: DDCReading?

    public init(stableID: String, brightness: DDCReading?, contrast: DDCReading?) {
        self.stableID = stableID
        self.brightness = brightness
        self.contrast = contrast
    }
}

public struct DisplayApplyOutcome: Equatable {
    public let stableID: String
    public let brightnessTransport: DisplayControlTransport
    public let contrastTransport: DisplayControlTransport
    public let supportsDDC: Bool
    public let error: String?

    public init(
        stableID: String,
        brightnessTransport: DisplayControlTransport,
        contrastTransport: DisplayControlTransport,
        supportsDDC: Bool,
        error: String?
    ) {
        self.stableID = stableID
        self.brightnessTransport = brightnessTransport
        self.contrastTransport = contrastTransport
        self.supportsDDC = supportsDDC
        self.error = error
    }
}

/// Serializes all DDC/CI I2C transactions, native brightness writes and software Gamma
/// updates onto one background queue, with trailing debounce for slider drags.
final class DisplayHardwareService {
    private let queue = DispatchQueue(label: "com.ming.sabeeer.display.hardware", qos: .userInitiated)
    private let lock = NSLock()
    private let debounceInterval: TimeInterval = 0.06
    private let gammaTableSize = GammaCompositor.defaultTableSize

    private var pendingTokens: [String: UUID] = [:]
    private var transports: [String: DDCTransport] = [:]
    private var knownDisplays: [DisplayDescriptor] = []
    /// Original calibration Gamma tables captured before the first software write.
    /// Presence also marks the display as currently Gamma-modified by this module.
    private var gammaTracker = GammaCalibrationTracker()
    private var ddcMaximums: [String: (brightness: UInt16, contrast: UInt16)] = [:]

    func updateKnownDisplays(_ descriptors: [DisplayDescriptor]) {
        queue.async { [weak self] in
            guard let self else { return }
            self.knownDisplays = descriptors
            let validIDs = Set(descriptors.map(\.stableID))
            let removedKeys = self.transports.keys.filter { !validIDs.contains($0) }
            for key in removedKeys {
                self.transports[key]?.close()
                self.transports[key] = nil
                self.ddcMaximums[key] = nil
            }
        }
    }

    /// Restores the cached calibration Gamma for removed displays only if this module
    /// actually modified their Gamma tables, and invalidates any pending apply.
    func restoreGamma(for removed: [(stableID: String, displayID: CGDirectDisplayID)]) {
        guard !removed.isEmpty else { return }
        lock.lock()
        for item in removed {
            pendingTokens[item.stableID] = nil
        }
        lock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            for item in removed {
                if let snapshot = self.gammaTracker.takeOriginal(for: item.displayID) {
                    _ = GammaCompositor.restore(displayID: item.displayID, snapshot: snapshot)
                }
            }
        }
    }

    func cancelPendingApply(for stableID: String) {
        lock.lock()
        pendingTokens[stableID] = nil
        lock.unlock()
    }

    /// Cancels pending software writes for a display and restores its original calibration
    /// Gamma table if it was modified. Displays never touched by software Gamma are ignored.
    func restoreSoftwareGamma(displayID: CGDirectDisplayID, stableID: String) {
        lock.lock()
        pendingTokens[stableID] = nil
        lock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            if let snapshot = self.gammaTracker.takeOriginal(for: displayID) {
                _ = GammaCompositor.restore(displayID: displayID, snapshot: snapshot)
            }
        }
    }

    func probe(descriptor: DisplayDescriptor, completion: @escaping (DDCProbeResult) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            guard !descriptor.isBuiltin else {
                DispatchQueue.main.async {
                    completion(DDCProbeResult(stableID: descriptor.stableID, brightness: nil, contrast: nil))
                }
                return
            }
            let transport = self.transport(for: descriptor)
            let brightness = transport?.readVCP(DDCVCP.brightness)
            let contrast = transport?.readVCP(DDCVCP.contrast)
            if let brightness, brightness.maximum > 0 {
                let existing = self.ddcMaximums[descriptor.stableID]?.contrast ?? 100
                self.ddcMaximums[descriptor.stableID] = (brightness.maximum, existing)
            }
            if let contrast, contrast.maximum > 0 {
                let existing = self.ddcMaximums[descriptor.stableID]?.brightness ?? 100
                self.ddcMaximums[descriptor.stableID] = (existing, contrast.maximum)
            }
            if brightness == nil && contrast == nil, let transport {
                transport.close()
                self.transports[descriptor.stableID] = nil
            }
            DispatchQueue.main.async {
                completion(DDCProbeResult(
                    stableID: descriptor.stableID,
                    brightness: brightness,
                    contrast: contrast
                ))
            }
        }
    }

    /// Reads current DDC values without writing anything (used by reset read-back).
    func readDDCValues(
        descriptor: DisplayDescriptor,
        completion: @escaping (DDCReading?, DDCReading?) -> Void
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            guard !descriptor.isBuiltin, let transport = self.transport(for: descriptor) else {
                DispatchQueue.main.async { completion(nil, nil) }
                return
            }
            let brightness = transport.readVCP(DDCVCP.brightness)
            let contrast = transport.readVCP(DDCVCP.contrast)
            DispatchQueue.main.async {
                completion(brightness, contrast)
            }
        }
    }

    func apply(
        descriptor: DisplayDescriptor,
        brightness: Double,
        contrast: Double,
        brightnessTransport: DisplayControlTransport,
        contrastTransport: DisplayControlTransport,
        allowSoftwareFallback: Bool,
        completion: @escaping (DisplayApplyOutcome) -> Void
    ) {
        let key = descriptor.stableID
        let token = UUID()
        lock.lock()
        pendingTokens[key] = token
        lock.unlock()

        queue.asyncAfter(deadline: .now() + debounceInterval) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let isCurrent = self.pendingTokens[key] == token
            self.lock.unlock()
            guard isCurrent else { return }

            let outcome = self.performApply(
                descriptor: descriptor,
                brightness: brightness,
                contrast: contrast,
                brightnessTransport: brightnessTransport,
                contrastTransport: contrastTransport,
                allowSoftwareFallback: allowSoftwareFallback
            )
            DispatchQueue.main.async {
                completion(outcome)
            }
        }
    }

    /// Cancels pending work, restores only the displays whose software Gamma was actually
    /// modified back to their captured calibration tables, and closes transports without
    /// touching hardware brightness/contrast (DDC or native).
    func stop() {
        lock.lock()
        pendingTokens.removeAll()
        lock.unlock()

        queue.sync {
            for (displayID, snapshot) in self.gammaTracker.takeAll() {
                _ = GammaCompositor.restore(displayID: displayID, snapshot: snapshot)
            }
            for transport in self.transports.values {
                transport.close()
            }
            self.transports.removeAll()
            self.ddcMaximums.removeAll()
            self.knownDisplays.removeAll()
        }
    }

    // MARK: - Queue-confined helpers

    private func transport(for descriptor: DisplayDescriptor) -> DDCTransport? {
        if let existing = transports[descriptor.stableID] {
            return existing
        }
        let mapping = DDCTransportFactory.makeTransports(for: knownDisplays.isEmpty ? [descriptor] : knownDisplays)
        for (key, value) in mapping {
            if transports[key] == nil {
                transports[key] = value
            } else {
                value.close()
            }
        }
        return transports[descriptor.stableID]
    }

    private func performApply(
        descriptor: DisplayDescriptor,
        brightness: Double,
        contrast: Double,
        brightnessTransport: DisplayControlTransport,
        contrastTransport: DisplayControlTransport,
        allowSoftwareFallback: Bool
    ) -> DisplayApplyOutcome {
        // Defensive floor for every write path (native brightness, DDC VCP 0x10/0x12 and
        // software Gamma). Read-back/probe paths never call performApply, so initialization
        // and reset never overwrite the user's existing hardware values.
        let brightnessPercent = DisplayControlState.clampBrightness(brightness)
        let contrastPercent = DisplayControlState.clampContrast(contrast)

        var effectiveBrightnessTransport = brightnessTransport
        var effectiveContrastTransport = contrastTransport
        var supportsDDC = false

        switch brightnessTransport {
        case .native:
            let didSet = DisplayServicesBridge.shared.setBrightness(
                descriptor.displayID,
                value: Float(brightnessPercent / 100.0)
            )
            if !didSet {
                effectiveBrightnessTransport = allowSoftwareFallback ? .software : .unavailable
            }
        case .ddc:
            if let transport = transport(for: descriptor) {
                let maximum = ddcMaximums[descriptor.stableID]?.brightness ?? 100
                let rawValue = Self.scaledDDCValue(percent: brightnessPercent, maximum: maximum)
                if transport.writeVCP(DDCVCP.brightness, value: rawValue) {
                    supportsDDC = true
                } else {
                    effectiveBrightnessTransport = allowSoftwareFallback ? .software : .unavailable
                }
            } else {
                effectiveBrightnessTransport = allowSoftwareFallback ? .software : .unavailable
            }
        case .software:
            if !allowSoftwareFallback {
                effectiveBrightnessTransport = .unavailable
            }
        case .unavailable:
            break
        }

        switch contrastTransport {
        case .ddc:
            if let transport = transport(for: descriptor) {
                let maximum = ddcMaximums[descriptor.stableID]?.contrast ?? 100
                let rawValue = Self.scaledDDCValue(percent: contrastPercent, maximum: maximum)
                if transport.writeVCP(DDCVCP.contrast, value: rawValue) {
                    supportsDDC = true
                } else {
                    effectiveContrastTransport = allowSoftwareFallback ? .software : .unavailable
                }
            } else {
                effectiveContrastTransport = allowSoftwareFallback ? .software : .unavailable
            }
        case .native:
            effectiveContrastTransport = allowSoftwareFallback ? .software : .unavailable
        case .software:
            if !allowSoftwareFallback {
                effectiveContrastTransport = .unavailable
            }
        case .unavailable:
            break
        }

        let usesSoftwareBrightness = effectiveBrightnessTransport == .software
        let usesSoftwareContrast = effectiveContrastTransport == .software
        let needsSoftwareGamma = usesSoftwareBrightness || usesSoftwareContrast
        let gammaBrightness = usesSoftwareBrightness ? brightnessPercent : 100
        let gammaContrast = usesSoftwareContrast ? contrastPercent : 100
        let gammaIsNeutral = GammaCompositor.isNeutral(
            brightnessPercent: gammaBrightness,
            contrastPercent: gammaContrast
        )

        var gammaError: String?
        if needsSoftwareGamma && !gammaIsNeutral {
            if gammaTracker.original(for: descriptor.displayID) == nil {
                if let snapshot = GammaCompositor.capture(displayID: descriptor.displayID) {
                    gammaTracker.recordIfNeeded(snapshot, for: descriptor.displayID)
                } else {
                    gammaError = "无法读取原始 Gamma 表，未应用软件调节"
                }
            }
            if gammaError == nil {
                if !GammaCompositor.apply(
                    displayID: descriptor.displayID,
                    brightnessPercent: gammaBrightness,
                    contrastPercent: gammaContrast,
                    tableSize: gammaTableSize
                ) {
                    _ = gammaTracker.takeOriginal(for: descriptor.displayID)
                    gammaError = "软件 Gamma 写入失败"
                }
            }
        } else if let snapshot = gammaTracker.takeOriginal(for: descriptor.displayID) {
            // Neutral software controls (or hardware-only mode): restore the exact original
            // calibration table instead of overwriting it with a synthetic linear table.
            _ = GammaCompositor.restore(displayID: descriptor.displayID, snapshot: snapshot)
        }

        let error: String?
        if let gammaError {
            error = gammaError
        } else if effectiveBrightnessTransport == .unavailable || effectiveContrastTransport == .unavailable {
            error = "软件 Gamma 兜底已禁用"
        } else {
            error = nil
        }

        return DisplayApplyOutcome(
            stableID: descriptor.stableID,
            brightnessTransport: effectiveBrightnessTransport,
            contrastTransport: effectiveContrastTransport,
            supportsDDC: supportsDDC,
            error: error
        )
    }

    private static func scaledDDCValue(percent: Double, maximum: UInt16) -> UInt16 {
        let safePercent = DisplayControlState.clampPercent(percent)
        let floor = max(DisplayControlState.minimumBrightnessPercent, DisplayControlState.minimumContrastPercent)
        let clamped = max(safePercent, floor)
        let maxValue = max(maximum, 1)
        let scaled = (clamped / 100.0 * Double(maxValue)).rounded()
        return UInt16(min(max(scaled, 0), Double(maxValue)))
    }
}
