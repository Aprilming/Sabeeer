import CoreGraphics
import Foundation

public struct DDCProbeResult: Equatable {
    public let stableID: String
    public let brightness: DDCReading?
    public let contrast: DDCReading?
    public let diagnostics: DisplayDDCDiagnostics?

    public init(
        stableID: String,
        brightness: DDCReading?,
        contrast: DDCReading?,
        diagnostics: DisplayDDCDiagnostics? = nil
    ) {
        self.stableID = stableID
        self.brightness = brightness
        self.contrast = contrast
        self.diagnostics = diagnostics
    }

    public var brightnessState: DDCFeatureSupportState {
        diagnostics?.brightnessState ?? (brightness != nil ? .supported : .blocked)
    }

    public var contrastState: DDCFeatureSupportState {
        diagnostics?.contrastState ?? (contrast != nil ? .supported : .blocked)
    }

    public var powerModeState: DDCFeatureSupportState {
        diagnostics?.powerModeState ?? .blocked
    }

    public var inputSourceState: DDCFeatureSupportState {
        diagnostics?.inputSourceState ?? .blocked
    }

    public var powerModeReading: DDCReading? {
        diagnostics?.result(for: DDCVCP.powerMode)?.reading
    }

    public var inputSourceReading: DDCReading? {
        diagnostics?.result(for: DDCVCP.inputSource)?.reading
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

public struct DisplayResetOutcome: Equatable {
    public let stableID: String
    public let error: String?

    public init(stableID: String, error: String?) {
        self.stableID = stableID
        self.error = error
    }
}

/// Serializes all DDC/CI I2C transactions, native brightness writes and software Gamma
/// updates onto one background queue, with trailing debounce for slider drags.
final class DisplayHardwareService {
    typealias NativeBrightnessWriter = (CGDirectDisplayID, Float) -> Bool
    typealias GammaCapture = (CGDirectDisplayID) -> GammaTableSnapshot?
    typealias GammaApply = (CGDirectDisplayID, Double, Double, Int) -> Bool
    typealias GammaRestorer = (CGDirectDisplayID, GammaTableSnapshot) -> Bool
    typealias DDCTransportProvider = (DisplayDescriptor) -> DDCTransport?
    typealias DDCTransportMapProvider = ([DisplayDescriptor]) -> [String: DDCTransport]

    private let queue: DispatchQueue
    private let lock = NSLock()
    private let debounceInterval: TimeInterval = 0.06
    private let interProbeDelay: TimeInterval
    private let ddcWriteVerifyDelay: TimeInterval
    private let gammaTableSize = GammaCompositor.defaultTableSize
    private let transportProvider: DDCTransportMapProvider

    private let nativeSetBrightness: NativeBrightnessWriter
    private let gammaCapture: GammaCapture
    private let gammaApply: GammaApply
    private let gammaRestore: GammaRestorer
    private let ddcTransportProvider: DDCTransportProvider?

    private var pendingTokens: [String: UUID] = [:]
    private var transports: [String: DDCTransport] = [:]
    private var knownDisplays: [DisplayDescriptor] = []
    /// Original calibration Gamma tables captured before the first software write.
    /// Presence also marks the display as currently Gamma-modified by this module.
    private var gammaTracker = GammaCalibrationTracker()
    private var ddcMaximums: [String: (brightness: UInt16?, contrast: UInt16?)] = [:]
    private var ddcLastKnownValues: [String: (brightness: UInt16?, contrast: UInt16?)] = [:]
    /// Per-display DDC write verification cache:
    /// - `nil`: not yet verified
    /// - `true`: monitor accepted and reflected a DDC write (or is write-only)
    /// - `false`: monitor ACKed the I2C write but silently ignored it (e.g. OSD Eco/DCR/sRGB lock)
    private var ddcWriteVerified: [String: (brightness: Bool?, contrast: Bool?)] = [:]

    init(
        nativeSetBrightness: @escaping NativeBrightnessWriter = {
            DisplayServicesBridge.shared.setBrightness($0, value: $1)
        },
        gammaCapture: @escaping GammaCapture = { GammaCompositor.capture(displayID: $0) },
        gammaApply: @escaping GammaApply = {
            GammaCompositor.apply(displayID: $0, brightnessPercent: $1, contrastPercent: $2, tableSize: $3)
        },
        gammaRestore: @escaping GammaRestorer = {
            GammaCompositor.restore(displayID: $0, snapshot: $1)
        },
        ddcTransportProvider: DDCTransportProvider? = nil,
        transportProvider: @escaping DDCTransportMapProvider = DDCTransportFactory.makeTransports,
        interProbeDelay: TimeInterval = 0.03,
        ddcWriteVerifyDelay: TimeInterval = 0.08,
        queue: DispatchQueue = DispatchQueue(
            label: "com.ming.sabeeer.display.hardware",
            qos: .userInitiated
        )
    ) {
        self.interProbeDelay = interProbeDelay
        self.ddcWriteVerifyDelay = ddcWriteVerifyDelay
        self.nativeSetBrightness = nativeSetBrightness
        self.gammaCapture = gammaCapture
        self.gammaApply = gammaApply
        self.gammaRestore = gammaRestore
        self.ddcTransportProvider = ddcTransportProvider
        self.transportProvider = transportProvider
        self.queue = queue
    }

    func updateKnownDisplays(_ descriptors: [DisplayDescriptor]) {
        queue.async { [weak self] in
            guard let self else { return }
            self.knownDisplays = descriptors
            let validIDs = Set(descriptors.map(\.stableID))
            let removedKeys = self.transports.keys.filter { !validIDs.contains($0) }
            for key in removedKeys {
                self.closeTransport(for: key)
                self.ddcMaximums[key] = nil
                self.ddcLastKnownValues[key] = nil
                self.ddcWriteVerified[key] = nil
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
                _ = self.restoreGammaSnapshotIfNeeded(displayID: item.displayID)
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
            _ = self.restoreGammaSnapshotIfNeeded(displayID: displayID)
        }
    }

    /// Applies a reset plan on the hardware queue: restores the original Gamma table for
    /// software dimensions and writes the fixed 50% value to native/DDC hardware dimensions.
    /// Every write failure is reported through the outcome instead of being swallowed.
    func reset(
        descriptor: DisplayDescriptor,
        plan: DisplayResetPlan,
        completion: @escaping (DisplayResetOutcome) -> Void
    ) {
        let key = descriptor.stableID
        let token = UUID()
        lock.lock()
        pendingTokens[key] = token
        lock.unlock()

        queue.async { [weak self] in
            guard let self, self.hasPendingToken(for: key) else { return }
            var failures: [String] = []

            if plan.restoreSoftwareGamma,
               let restored = self.restoreGammaSnapshotIfNeeded(displayID: descriptor.displayID),
               !restored {
                failures.append("软件 Gamma 还原失败")
            }

            if plan.needsNativeBrightnessWrite {
                let value = Float(plan.brightness / 100.0)
                if !self.nativeSetBrightness(descriptor.displayID, value) {
                    failures.append("原生亮度重置失败")
                }
            }

            if plan.needsDDCBrightnessWrite || plan.needsDDCContrastWrite {
                if let transport = self.transport(for: descriptor) {
                    if plan.needsDDCBrightnessWrite {
                        let maximum = self.maximum(
                            for: DDCVCP.brightness,
                            descriptor: descriptor,
                            transport: transport
                        )
                        let rawValue = Self.scaledDDCValue(percent: plan.brightness, maximum: maximum)
                        if !transport.writeVCP(DDCVCP.brightness, value: rawValue) {
                            failures.append("DDC 亮度重置失败")
                        }
                    }
                    if plan.needsDDCContrastWrite {
                        let maximum = self.maximum(
                            for: DDCVCP.contrast,
                            descriptor: descriptor,
                            transport: transport
                        )
                        let rawValue = Self.scaledDDCValue(percent: plan.contrast, maximum: maximum)
                        if !transport.writeVCP(DDCVCP.contrast, value: rawValue) {
                            failures.append("DDC 对比度重置失败")
                        }
                    }
                } else {
                    if plan.needsDDCBrightnessWrite {
                        failures.append("DDC 亮度重置失败")
                    }
                    if plan.needsDDCContrastWrite {
                        failures.append("DDC 对比度重置失败")
                    }
                }
            }

            let error = failures.isEmpty ? nil : failures.joined(separator: "；")
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isCurrentToken(token, for: key) else { return }
                completion(DisplayResetOutcome(stableID: key, error: error))
            }
        }
    }

    func probe(
        descriptor: DisplayDescriptor,
        refreshTransport: Bool = false,
        completion: @escaping (DDCProbeResult) -> Void
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            let result = self.performProbe(
                descriptor: descriptor,
                refreshTransport: refreshTransport
            )
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    /// Synchronous probe entry point used by unit tests; must not be called from the queue.
    func probeSynchronously(
        descriptor: DisplayDescriptor,
        refreshTransport: Bool = false
    ) -> DDCProbeResult {
        queue.sync {
            performProbe(descriptor: descriptor, refreshTransport: refreshTransport)
        }
    }

    /// Closes and drops cached transports for the given displays so the next probe builds
    /// fresh IOAVService/I2C handles. Runs in order with other hardware-queue work.
    func invalidateTransports(for stableIDs: Set<String>) {
        queue.async { [weak self] in
            guard let self else { return }
            for stableID in stableIDs {
                self.closeTransport(for: stableID)
            }
        }
    }

    /// Probes a single VCP feature without closing/recreating the transport.
    func probeVCP(
        _ command: UInt8,
        descriptor: DisplayDescriptor,
        completion: @escaping (DDCFeatureProbeResult) -> Void
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            let result = self.performProbeVCP(command, descriptor: descriptor)
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    func probeVCPSynchronously(_ command: UInt8, descriptor: DisplayDescriptor) -> DDCFeatureProbeResult {
        queue.sync {
            performProbeVCP(command, descriptor: descriptor)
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

    /// Writes an arbitrary VCP value to a display.
    func writeVCP(
        _ command: UInt8,
        value: UInt16,
        descriptor: DisplayDescriptor,
        completion: @escaping (Bool, String?) -> Void
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            let outcome = self.performWriteVCP(command, value: value, descriptor: descriptor)
            DispatchQueue.main.async {
                completion(outcome.success, outcome.error)
            }
        }
    }

    func writeVCP(
        _ command: UInt8,
        value: UInt16,
        descriptor: DisplayDescriptor
    ) -> Bool {
        queue.sync {
            performWriteVCP(command, value: value, descriptor: descriptor).success
        }
    }

    func writePowerMode(
        _ mode: DDCPowerMode,
        descriptor: DisplayDescriptor,
        completion: @escaping (Bool) -> Void
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            var outcome = self.performWriteVCP(DDCVCP.powerMode, value: mode.rawValue, descriptor: descriptor)
            // After display sleep, a cached IOAVService handle can become stale; rebuild it
            // once when attempting to wake the display (0xD6 = 0x01) so wake has the best chance.
            if !outcome.success, mode == .on, !descriptor.isBuiltin {
                self.closeTransport(for: descriptor.stableID)
                outcome = self.performWriteVCP(DDCVCP.powerMode, value: mode.rawValue, descriptor: descriptor)
            }
            DispatchQueue.main.async {
                completion(outcome.success)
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
            guard self.isCurrentToken(token, for: key) else { return }

            let outcome = self.performApply(
                descriptor: descriptor,
                brightness: brightness,
                contrast: contrast,
                brightnessTransport: brightnessTransport,
                contrastTransport: contrastTransport,
                allowSoftwareFallback: allowSoftwareFallback
            )
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isCurrentToken(token, for: key) else { return }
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
                _ = self.gammaRestore(displayID, snapshot)
            }
            for transport in self.transports.values {
                transport.close()
            }
            self.transports.removeAll()
            self.ddcMaximums.removeAll()
            self.ddcLastKnownValues.removeAll()
            self.ddcWriteVerified.removeAll()
            self.knownDisplays.removeAll()
        }
    }

    // MARK: - Queue-confined helpers

    private func isCurrentToken(_ token: UUID, for stableID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return pendingTokens[stableID] == token
    }

    private func hasPendingToken(for stableID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return pendingTokens[stableID] != nil
    }

    /// Restores the captured calibration Gamma table for a display if this module modified it.
    /// Returns `nil` when there was nothing to restore.
    private func restoreGammaSnapshotIfNeeded(displayID: CGDirectDisplayID) -> Bool? {
        guard let snapshot = gammaTracker.takeOriginal(for: displayID) else { return nil }
        return gammaRestore(displayID, snapshot)
    }

    private func maximum(
        for command: UInt8,
        descriptor: DisplayDescriptor,
        transport: DDCTransport
    ) -> UInt16 {
        let cached = command == DDCVCP.brightness
            ? ddcMaximums[descriptor.stableID]?.brightness
            : ddcMaximums[descriptor.stableID]?.contrast
        if let cached, cached > 0 {
            return cached
        }
        if let reading = transport.readVCP(command), reading.maximum > 0 {
            var existing = ddcMaximums[descriptor.stableID] ?? (brightness: nil, contrast: nil)
            if command == DDCVCP.brightness {
                existing.brightness = reading.maximum
            } else {
                existing.contrast = reading.maximum
            }
            ddcMaximums[descriptor.stableID] = existing
            return reading.maximum
        }
        return 100
    }

    private func performProbe(
        descriptor: DisplayDescriptor,
        refreshTransport: Bool = false
    ) -> DDCProbeResult {
        guard !descriptor.isBuiltin else {
            return DDCProbeResult(
                stableID: descriptor.stableID,
                brightness: nil,
                contrast: nil,
                diagnostics: nil
            )
        }

        let key = descriptor.stableID
        // Tracks instances already closed during this probe so a provider that hands back
        // the same instance after a rebuild never gets `close()` called twice.
        var closedTransports: [DDCTransport] = []
        if refreshTransport {
            closeTransportOnce(for: key, closed: &closedTransports)
        }
        var transport = self.transport(for: descriptor)
        let probedAt = Date()
        var results = probeAllVCPs(using: transport, probedAt: probedAt)

        // A cached IOAVService handle can silently go stale after display sleep/wake or
        // cable events. When every VCP is blocked (nothing supported/unsupported), close it
        // and rebuild the transport once so one bad handle cannot wipe out all controls.
        if transport != nil, results.allSatisfy({ $0.state == .blocked }) {
            closeTransportOnce(for: key, closed: &closedTransports)
            transport = self.transport(for: descriptor)
            if let rebuilt = transport {
                results = probeAllVCPs(using: rebuilt, probedAt: Date())
            }
        }

        let diagnostics = DisplayDDCDiagnostics(
            descriptor: descriptor,
            results: results,
            probedAt: Date()
        )
        let brightness = diagnostics.brightnessState == .supported
            ? diagnostics.result(for: DDCVCP.brightness)?.reading
            : nil
        let contrast = diagnostics.contrastState == .supported
            ? diagnostics.result(for: DDCVCP.contrast)?.reading
            : nil

        if let brightness, brightness.maximum > 0 {
            let existing = ddcMaximums[descriptor.stableID]?.contrast ?? 100
            ddcMaximums[descriptor.stableID] = (brightness.maximum, existing)
            let existingVal = ddcLastKnownValues[descriptor.stableID]?.contrast
            ddcLastKnownValues[descriptor.stableID] = (brightness.current, existingVal)
        }
        if let contrast, contrast.maximum > 0 {
            let existing = ddcMaximums[descriptor.stableID]?.brightness ?? 100
            ddcMaximums[descriptor.stableID] = (existing, contrast.maximum)
            let existingVal = ddcLastKnownValues[descriptor.stableID]?.brightness
            ddcLastKnownValues[descriptor.stableID] = (existingVal, contrast.current)
        }

        // Close the transport only when the monitor exposes no usable VCP at all;
        // a working 0xD6/0x60 channel must stay open for power state management.
        if !results.contains(where: { $0.state == .supported }) {
            closeTransportOnce(for: key, closed: &closedTransports)
        }

        return DDCProbeResult(
            stableID: descriptor.stableID,
            brightness: brightness,
            contrast: contrast,
            diagnostics: diagnostics
        )
    }

    private func probeAllVCPs(
        using transport: DDCTransport?,
        probedAt: Date
    ) -> [DDCFeatureProbeResult] {
        guard let transport else {
            return DDCVCP.probeOrder.map { vcp in
                DDCFeatureProbeResult(
                    vcpCode: vcp,
                    name: DDCVCP.displayName(for: vcp),
                    state: .blocked,
                    reading: nil,
                    detail: DDCTransportFailure.noChannel.detail,
                    probedAt: probedAt
                )
            }
        }
        // Sequential probing on the serial queue avoids flooding cheap monitor I2C.
        // A short breather between VCP reads keeps flaky panels from dropping packets.
        var results: [DDCFeatureProbeResult] = []
        for (index, vcp) in DDCVCP.probeOrder.enumerated() {
            if index > 0, interProbeDelay > 0 {
                Thread.sleep(forTimeInterval: interProbeDelay)
            }
            results.append(transport.probeVCP(vcp))
        }
        return results
    }

    private func closeTransport(for stableID: String) {
        transports[stableID]?.close()
        transports[stableID] = nil
        ddcLastKnownValues[stableID] = nil
        ddcWriteVerified[stableID] = nil
    }

    /// Drops the cached transport for `stableID` and closes it only if that exact instance
    /// has not already been closed during the current operation.
    private func closeTransportOnce(for stableID: String, closed: inout [DDCTransport]) {
        ddcLastKnownValues[stableID] = nil
        ddcWriteVerified[stableID] = nil
        guard let transport = transports[stableID] else { return }
        transports[stableID] = nil
        guard !closed.contains(where: { $0 === transport }) else { return }
        closed.append(transport)
        transport.close()
    }

    private func performProbeVCP(_ command: UInt8, descriptor: DisplayDescriptor) -> DDCFeatureProbeResult {
        let now = Date()
        guard !descriptor.isBuiltin else {
            return DDCFeatureProbeResult(
                vcpCode: command,
                name: DDCVCP.displayName(for: command),
                state: .blocked,
                reading: nil,
                detail: "内置显示器不走 DDC/CI",
                probedAt: now
            )
        }
        guard let transport = transport(for: descriptor) else {
            return DDCFeatureProbeResult(
                vcpCode: command,
                name: DDCVCP.displayName(for: command),
                state: .blocked,
                reading: nil,
                detail: DDCTransportFailure.noChannel.detail,
                probedAt: now
            )
        }
        return transport.probeVCP(command)
    }

    private func performWriteVCP(
        _ command: UInt8,
        value: UInt16,
        descriptor: DisplayDescriptor
    ) -> (success: Bool, error: String?) {
        guard !descriptor.isBuiltin else {
            return (false, "内置显示器不走 DDC/CI")
        }
        guard let transport = transport(for: descriptor) else {
            return (false, DDCTransportFailure.noChannel.detail)
        }
        let success = transport.writeVCP(command, value: value)
        return (
            success,
            success ? nil : String(format: "写入 VCP 0x%02X 失败", command)
        )
    }

    private func transport(for descriptor: DisplayDescriptor) -> DDCTransport? {
        if let existing = transports[descriptor.stableID] {
            return existing
        }
        if let ddcTransportProvider {
            guard let created = ddcTransportProvider(descriptor) else { return nil }
            transports[descriptor.stableID] = created
            return created
        }
        let mapping = transportProvider(knownDisplays.isEmpty ? [descriptor] : knownDisplays)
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
        var ddcWriteIgnoredDimensions: [String] = []

        switch brightnessTransport {
        case .native:
            let didSet = nativeSetBrightness(
                descriptor.displayID,
                Float(brightnessPercent / 100.0)
            )
            if !didSet {
                effectiveBrightnessTransport = allowSoftwareFallback ? .software : .unavailable
            }
        case .ddc:
            if let transport = transport(for: descriptor) {
                let maximum = ddcMaximums[descriptor.stableID]?.brightness ?? 100
                let rawValue = Self.scaledDDCValue(percent: brightnessPercent, maximum: maximum)
                switch writeAndVerifyDDC(
                    command: DDCVCP.brightness,
                    value: rawValue,
                    descriptor: descriptor,
                    transport: transport
                ) {
                case .applied:
                    supportsDDC = true
                case .writeIgnored:
                    ddcWriteIgnoredDimensions.append("亮度")
                    effectiveBrightnessTransport = allowSoftwareFallback ? .software : .unavailable
                case .transportFailed:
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
                switch writeAndVerifyDDC(
                    command: DDCVCP.contrast,
                    value: rawValue,
                    descriptor: descriptor,
                    transport: transport
                ) {
                case .applied:
                    supportsDDC = true
                case .writeIgnored:
                    ddcWriteIgnoredDimensions.append("对比度")
                    effectiveContrastTransport = allowSoftwareFallback ? .software : .unavailable
                case .transportFailed:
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
                if let snapshot = gammaCapture(descriptor.displayID) {
                    gammaTracker.recordIfNeeded(snapshot, for: descriptor.displayID)
                } else {
                    gammaError = "无法读取原始 Gamma 表，未应用软件调节"
                }
            }
            if gammaError == nil {
                if !gammaApply(
                    descriptor.displayID,
                    gammaBrightness,
                    gammaContrast,
                    gammaTableSize
                ) {
                    _ = gammaTracker.takeOriginal(for: descriptor.displayID)
                    gammaError = "软件 Gamma 写入失败"
                }
            }
        } else if let snapshot = gammaTracker.takeOriginal(for: descriptor.displayID) {
            // Neutral software controls (or hardware-only mode): restore the exact original
            // calibration table instead of overwriting it with a synthetic linear table.
            _ = gammaRestore(descriptor.displayID, snapshot)
        }

        let failedRequestedDimension =
            (brightnessTransport != .unavailable && effectiveBrightnessTransport == .unavailable)
            || (contrastTransport != .unavailable && effectiveContrastTransport == .unavailable)
        let error: String?
        if let gammaError {
            error = gammaError
        } else if !ddcWriteIgnoredDimensions.isEmpty {
            let names = ddcWriteIgnoredDimensions.joined(separator: "/")
            if allowSoftwareFallback {
                error = "显示器忽略 DDC \(names)写入（可能被 OSD 节能/Eco/DCR/护眼模式锁定），已自动降级为软件 Gamma 调节"
            } else {
                error = "显示器忽略 DDC \(names)写入（可能被 OSD 节能/Eco/DCR/护眼模式锁定），请检查显示器 OSD 设置或开启软件 Gamma 兜底"
            }
        } else if failedRequestedDimension {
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

    private enum DDCWriteVerificationOutcome {
        case applied
        case writeIgnored
        case transportFailed
    }

    /// Writes a DDC VCP value and, on the first unverified write that actually requests a
    /// different value from the monitor's current reading, reads back the value to detect
    /// monitors whose firmware ACKs I2C writes while silently ignoring them (e.g. AOC
    /// Eco/DCR/LowBlue/sRGB OSD locks).
    private func writeAndVerifyDDC(
        command: UInt8,
        value: UInt16,
        descriptor: DisplayDescriptor,
        transport: DDCTransport
    ) -> DDCWriteVerificationOutcome {
        let key = descriptor.stableID
        let cachedState: Bool? = command == DDCVCP.brightness
            ? ddcWriteVerified[key]?.brightness
            : ddcWriteVerified[key]?.contrast

        if cachedState == false {
            return .writeIgnored
        }

        if cachedState == true {
            return transport.writeVCP(command, value: value) ? .applied : .transportFailed
        }

        // Unverified: determine the monitor's current value before writing so writing the
        // same value (e.g. contrast already at 50 when dragging brightness) never falsely
        // marks this VCP as writable.
        let baseline: UInt16?
        if let cachedValue = lastKnownDDCValue(for: command, stableID: key) {
            baseline = cachedValue
        } else if let beforeRead = transport.readVCP(command) {
            recordLastKnownDDCValue(beforeRead.current, for: command, stableID: key)
            baseline = beforeRead.current
        } else {
            // Write-only monitor: do not falsely classify as write-ignored.
            guard transport.writeVCP(command, value: value) else {
                return .transportFailed
            }
            recordDDCWriteVerified(true, for: command, stableID: key)
            return .applied
        }

        guard transport.writeVCP(command, value: value) else {
            return .transportFailed
        }

        // Target matches the current hardware value: leave verification pending (`nil`) so
        // the next write to a different value actually tests mutability.
        if let baseline, abs(Int(baseline) - Int(value)) <= 1 {
            return .applied
        }

        // Read back after a short settle delay to verify the value actually changed.
        if ddcWriteVerifyDelay > 0 {
            Thread.sleep(forTimeInterval: ddcWriteVerifyDelay)
        }
        guard let firstRead = transport.readVCP(command) else {
            recordDDCWriteVerified(true, for: command, stableID: key)
            return .applied
        }
        if abs(Int(firstRead.current) - Int(value)) <= 1 {
            recordLastKnownDDCValue(firstRead.current, for: command, stableID: key)
            recordDDCWriteVerified(true, for: command, stableID: key)
            return .applied
        }

        // Some monitors drop a single Set-VCP packet; retry once before declaring ignored.
        guard transport.writeVCP(command, value: value) else {
            return .transportFailed
        }
        if ddcWriteVerifyDelay > 0 {
            Thread.sleep(forTimeInterval: ddcWriteVerifyDelay)
        }
        if let secondRead = transport.readVCP(command),
           abs(Int(secondRead.current) - Int(value)) > 1 {
            recordLastKnownDDCValue(secondRead.current, for: command, stableID: key)
            recordDDCWriteVerified(false, for: command, stableID: key)
            return .writeIgnored
        }

        recordLastKnownDDCValue(value, for: command, stableID: key)
        recordDDCWriteVerified(true, for: command, stableID: key)
        return .applied
    }

    private func lastKnownDDCValue(for command: UInt8, stableID: String) -> UInt16? {
        command == DDCVCP.brightness
            ? ddcLastKnownValues[stableID]?.brightness
            : ddcLastKnownValues[stableID]?.contrast
    }

    private func recordLastKnownDDCValue(_ value: UInt16, for command: UInt8, stableID: String) {
        var entry = ddcLastKnownValues[stableID] ?? (brightness: nil, contrast: nil)
        if command == DDCVCP.brightness {
            entry.brightness = value
        } else if command == DDCVCP.contrast {
            entry.contrast = value
        }
        ddcLastKnownValues[stableID] = entry
    }

    private func recordDDCWriteVerified(_ verified: Bool, for command: UInt8, stableID: String) {
        var entry = ddcWriteVerified[stableID] ?? (brightness: nil, contrast: nil)
        if command == DDCVCP.brightness {
            entry.brightness = verified
        } else if command == DDCVCP.contrast {
            entry.contrast = verified
        }
        ddcWriteVerified[stableID] = entry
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
