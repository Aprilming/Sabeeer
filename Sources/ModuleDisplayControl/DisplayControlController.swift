import AppKit
import Combine
import CoreGraphics
import Foundation
import MacSaberCore
import MacSaberShared

@MainActor
public final class DisplayControlController: ObservableObject {
    @Published public private(set) var displays: [DisplayControlState] = []
    @Published public private(set) var lastError: String?

    private let hardware = DisplayHardwareService()
    private var screenObserver: NSObjectProtocol?
    private var isStarted = false
    private var probeGeneration = 0

    public init() {}

    public var builtinDisplays: [DisplayControlState] {
        displays.filter(\.isBuiltin)
    }

    public var externalDisplays: [DisplayControlState] {
        displays.filter { !$0.isBuiltin }
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.rescan()
            }
        }
        rescan()
    }

    /// Restores software Gamma tables and stops hardware activity. Hardware brightness
    /// and contrast values (native/DDC) are intentionally left untouched.
    public func stop() {
        guard isStarted else { return }
        isStarted = false
        probeGeneration += 1
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        hardware.stop()
    }

    public func rescan() {
        guard isStarted else { return }
        probeGeneration += 1
        let generation = probeGeneration
        let descriptors = DisplayDiscovery.currentDisplays()
        let cfg = ConfigStore.shared.config.displayControl
        let previousByStableID = Dictionary(uniqueKeysWithValues: displays.map { ($0.stableID, $0) })

        let newStableIDs = Set(descriptors.map(\.stableID))
        let removedStates = displays.filter { !newStableIDs.contains($0.stableID) }
        if !removedStates.isEmpty {
            hardware.restoreGamma(for: removedStates.map {
                (stableID: $0.stableID, displayID: $0.descriptor.displayID)
            })
        }
        hardware.updateKnownDisplays(descriptors)

        var newStates: [DisplayControlState] = []
        for descriptor in descriptors {
            let previous = previousByStableID[descriptor.stableID]
            let profile = cfg.profiles[descriptor.stableID]
            let allowFallback = cfg.effectiveAllowSoftwareFallback(for: descriptor.stableID)

            let initialBrightness = profile.map { Double($0.brightness) } ?? previous?.brightness ?? 100
            let initialContrast = profile.map { Double($0.contrast) } ?? previous?.contrast ?? 100

            if descriptor.isBuiltin {
                let canNative = DisplayServicesBridge.shared.canChangeBrightness(descriptor.displayID)
                let brightnessTransport: DisplayControlTransport = canNative
                    ? .native
                    : (allowFallback ? .software : .unavailable)
                let contrastTransport: DisplayControlTransport = allowFallback ? .software : .unavailable

                var brightness = initialBrightness
                if profile == nil,
                   let nativeValue = DisplayServicesBridge.shared.getBrightness(descriptor.displayID) {
                    brightness = Double(nativeValue) * 100.0
                }

                let state = DisplayControlState(
                    descriptor: descriptor,
                    brightness: brightness,
                    contrast: initialContrast,
                    brightnessTransport: brightnessTransport,
                    contrastTransport: contrastTransport,
                    supportsDDC: false,
                    isProbing: false,
                    lastError: nil
                )
                newStates.append(state)
            } else {
                let state = DisplayControlState(
                    descriptor: descriptor,
                    brightness: initialBrightness,
                    contrast: initialContrast,
                    brightnessTransport: allowFallback ? .software : .unavailable,
                    contrastTransport: allowFallback ? .software : .unavailable,
                    supportsDDC: previous?.supportsDDC ?? false,
                    isProbing: true,
                    lastError: nil
                )
                newStates.append(state)
            }
        }
        displays = newStates

        for state in newStates {
            if state.isBuiltin {
                if cfg.profiles[state.stableID] != nil {
                    scheduleApply(for: state)
                }
            } else {
                probeExternalDisplay(state.descriptor, generation: generation)
            }
        }
    }

    private func probeExternalDisplay(_ descriptor: DisplayDescriptor, generation: Int) {
        hardware.probe(descriptor: descriptor) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self, self.isStarted, self.probeGeneration == generation else { return }
                self.handleProbeResult(result)
            }
        }
    }

    private func handleProbeResult(_ result: DDCProbeResult) {
        guard let index = displays.firstIndex(where: { $0.stableID == result.stableID }) else { return }
        let cfg = ConfigStore.shared.config.displayControl
        let allowFallback = cfg.effectiveAllowSoftwareFallback(for: result.stableID)
        let profile = cfg.profiles[result.stableID]

        var state = displays[index]
        state.isProbing = false
        let hasDDCBrightness = result.brightness != nil
        let hasDDCContrast = result.contrast != nil
        state.supportsDDC = hasDDCBrightness || hasDDCContrast
        state.brightnessTransport = hasDDCBrightness ? .ddc : (allowFallback ? .software : .unavailable)
        state.contrastTransport = hasDDCContrast ? .ddc : (allowFallback ? .software : .unavailable)

        if profile == nil {
            if let brightness = result.brightness {
                state.setBrightness(brightness.percent)
            }
            if let contrast = result.contrast {
                state.setContrast(contrast.percent)
            }
        }
        displays[index] = state

        if profile != nil {
            scheduleApply(for: state)
        }
    }

    public func setBrightness(_ value: Double, for displayID: CGDirectDisplayID) {
        guard let index = displays.firstIndex(where: { $0.descriptor.displayID == displayID }) else { return }
        displays[index].setBrightness(value)
        let state = displays[index]
        persistProfile(for: state)
        scheduleApply(for: state)
    }

    public func setContrast(_ value: Double, for displayID: CGDirectDisplayID) {
        guard let index = displays.firstIndex(where: { $0.descriptor.displayID == displayID }) else { return }
        displays[index].setContrast(value)
        let state = displays[index]
        persistProfile(for: state)
        scheduleApply(for: state)
    }

    /// Resets software Gamma adjustments for this display and removes its local profile,
    /// while preserving hardware brightness/contrast (native or DDC) and reading those
    /// values back so the UI reflects what the display is actually using.
    public func resetDisplay(_ displayID: CGDirectDisplayID) {
        guard let index = displays.firstIndex(where: { $0.descriptor.displayID == displayID }) else { return }
        let state = displays[index]
        let plan = DisplayResetPolicy.plan(for: state)

        hardware.cancelPendingApply(for: state.stableID)
        ConfigStore.shared.config.displayControl.profiles.removeValue(forKey: state.stableID)

        var updated = state
        updated.brightness = plan.brightness
        updated.contrast = plan.contrast
        updated.lastError = nil
        displays[index] = updated

        if plan.restoreSoftwareGamma {
            hardware.restoreSoftwareGamma(
                displayID: state.descriptor.displayID,
                stableID: state.stableID
            )
        }

        if plan.needsNativeBrightnessReadBack,
           let nativeValue = DisplayServicesBridge.shared.getBrightness(state.descriptor.displayID) {
            if let currentIndex = displays.firstIndex(where: { $0.stableID == state.stableID }) {
                displays[currentIndex].setBrightness(Double(nativeValue) * 100.0)
            }
        }

        if plan.needsDDCBrightnessReadBack || plan.needsDDCContrastReadBack {
            hardware.readDDCValues(descriptor: state.descriptor) { [weak self] brightness, contrast in
                Task { @MainActor [weak self] in
                    guard let self,
                          let currentIndex = self.displays.firstIndex(where: { $0.stableID == state.stableID })
                    else { return }
                    if plan.needsDDCBrightnessReadBack, let brightness {
                        self.displays[currentIndex].setBrightness(brightness.percent)
                    }
                    if plan.needsDDCContrastReadBack, let contrast {
                        self.displays[currentIndex].setContrast(contrast.percent)
                    }
                }
            }
        }
    }

    public func resetAllDisplays() {
        let displayIDs = displays.map(\.descriptor.displayID)
        for displayID in displayIDs {
            resetDisplay(displayID)
        }
    }

    /// Overrides the software Gamma fallback policy for a single display.
    public func setSoftwareFallback(_ enabled: Bool, for displayID: CGDirectDisplayID) {
        guard let index = displays.firstIndex(where: { $0.descriptor.displayID == displayID }) else { return }
        var state = displays[index]
        var profile = ConfigStore.shared.config.displayControl.profiles[state.stableID]
            ?? DisplayProfile(
                brightness: Int(state.brightness.rounded()),
                contrast: Int(state.contrast.rounded())
            )
        profile.brightness = Int(state.brightness.rounded())
        profile.contrast = Int(state.contrast.rounded())
        profile.allowSoftwareFallback = enabled
        ConfigStore.shared.config.displayControl.profiles[state.stableID] = profile

        if state.brightnessTransport == .software || state.brightnessTransport == .unavailable {
            state.brightnessTransport = enabled ? .software : .unavailable
        }
        if state.contrastTransport == .software || state.contrastTransport == .unavailable {
            state.contrastTransport = enabled ? .software : .unavailable
        }
        displays[index] = state
        scheduleApply(for: state)
    }

    /// Re-evaluates the global software fallback policy for displays without a per-display override.
    public func refreshSoftwareFallbackPolicy() {
        let cfg = ConfigStore.shared.config.displayControl
        for index in displays.indices {
            let state = displays[index]
            guard !state.isProbing else { continue }
            guard cfg.profiles[state.stableID]?.allowSoftwareFallback == nil else { continue }
            var updated = state
            let fallbackTransport: DisplayControlTransport = cfg.allowSoftwareFallback ? .software : .unavailable
            if updated.brightnessTransport == .software || updated.brightnessTransport == .unavailable {
                updated.brightnessTransport = fallbackTransport
            }
            if updated.contrastTransport == .software || updated.contrastTransport == .unavailable {
                updated.contrastTransport = fallbackTransport
            }
            if updated != state {
                displays[index] = updated
                scheduleApply(for: updated)
            }
        }
    }

    private func persistProfile(for state: DisplayControlState) {
        var profile = ConfigStore.shared.config.displayControl.profiles[state.stableID] ?? DisplayProfile()
        let brightness = min(max(Int(state.brightness.rounded()), 0), 100)
        let contrast = min(max(Int(state.contrast.rounded()), 0), 100)
        guard profile.brightness != brightness || profile.contrast != contrast
                || ConfigStore.shared.config.displayControl.profiles[state.stableID] == nil else { return }
        profile.brightness = brightness
        profile.contrast = contrast
        ConfigStore.shared.config.displayControl.profiles[state.stableID] = profile
    }

    private func scheduleApply(for state: DisplayControlState) {
        let cfg = ConfigStore.shared.config.displayControl
        let allowFallback = cfg.effectiveAllowSoftwareFallback(for: state.stableID)
        hardware.apply(
            descriptor: state.descriptor,
            brightness: state.brightness,
            contrast: state.contrast,
            brightnessTransport: state.brightnessTransport,
            contrastTransport: state.contrastTransport,
            allowSoftwareFallback: allowFallback
        ) { [weak self] outcome in
            self?.handleApplyOutcome(outcome)
        }
    }

    private func handleApplyOutcome(_ outcome: DisplayApplyOutcome) {
        guard let index = displays.firstIndex(where: { $0.stableID == outcome.stableID }) else { return }
        var state = displays[index]
        var changed = false
        if state.brightnessTransport != outcome.brightnessTransport {
            state.brightnessTransport = outcome.brightnessTransport
            changed = true
        }
        if state.contrastTransport != outcome.contrastTransport {
            state.contrastTransport = outcome.contrastTransport
            changed = true
        }
        if state.supportsDDC != outcome.supportsDDC {
            state.supportsDDC = outcome.supportsDDC
            changed = true
        }
        if state.lastError != outcome.error {
            state.lastError = outcome.error
            changed = true
        }
        if changed {
            displays[index] = state
        }
        lastError = outcome.error
    }
}
