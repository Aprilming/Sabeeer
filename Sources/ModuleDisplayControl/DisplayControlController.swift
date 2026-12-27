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
    @Published public private(set) var powerState: DisplayPowerState = .awake
    @Published public private(set) var powerEvents: [DisplayPowerEvent] = []

    private let hardware: DisplayHardwareService
    private var screenObserver: NSObjectProtocol?
    private var isStarted = false
    private var probeGeneration = 0
    /// Monotonically increasing per-display operation generation. Incremented whenever a new
    /// apply/reset operation is issued or the display list is rebuilt, so stale callbacks can
    /// never overwrite newer state or errors.
    private var operationSequence = 0
    private var displayGenerations: [String: Int] = [:]
    private var powerStateMachine: DisplayPowerStateMachine?
    private var powerHardwareBridge: DisplayPowerHardwareBridge?

    public init() {
        self.hardware = DisplayHardwareService()
    }

    init(hardware: DisplayHardwareService, displays: [DisplayControlState] = []) {
        self.hardware = hardware
        self.displays = displays
    }

    public var builtinDisplays: [DisplayControlState] {
        displays.filter(\.isBuiltin)
    }

    public var externalDisplays: [DisplayControlState] {
        displays.filter { !$0.isBuiltin }
    }

    public var diagnosticsByStableID: [String: DisplayDDCDiagnostics] {
        var result: [String: DisplayDDCDiagnostics] = [:]
        for state in displays {
            if let diagnostics = state.diagnostics {
                result[state.stableID] = diagnostics
            }
        }
        return result
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        setupPowerStateMachineIfNeeded()
        powerStateMachine?.startObserving()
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
        displayGenerations.removeAll()
        powerStateMachine?.stop()
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        hardware.stop()
    }

    public func rescan() {
        guard isStarted else { return }
        rescan(with: DisplayDiscovery.currentDisplays())
    }

    func rescan(with descriptors: [DisplayDescriptor]) {
        probeGeneration += 1
        let generation = probeGeneration
        // A rescan replaces the display list; invalidate all in-flight apply/reset callbacks.
        displayGenerations.removeAll()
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
                    lastError: nil,
                    diagnostics: nil
                )
                newStates.append(state)
            } else {
                // Never pretend DDC support before probing finishes: show a probing
                // placeholder and unavailable transports until the probe result arrives.
                let state = DisplayControlState(
                    descriptor: descriptor,
                    brightness: initialBrightness,
                    contrast: initialContrast,
                    brightnessTransport: .unavailable,
                    contrastTransport: .unavailable,
                    supportsDDC: false,
                    isProbing: true,
                    lastError: nil,
                    diagnostics: nil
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
                // An explicit rescan must not reuse potentially stale IOAVService handles.
                probeExternalDisplay(
                    state.descriptor,
                    generation: generation,
                    refreshTransport: true
                )
            }
        }
    }

    /// Re-probes one external display's DDC capabilities without rescanning all displays.
    public func reprobeDisplay(_ displayID: CGDirectDisplayID) {
        guard let index = displays.firstIndex(where: { $0.descriptor.displayID == displayID }) else { return }
        let state = displays[index]
        guard !state.isBuiltin else { return }
        displays[index].isProbing = true
        displays[index].lastError = nil
        probeExternalDisplay(
            state.descriptor,
            generation: probeGeneration,
            refreshTransport: true
        )
    }

    /// Sends the configured sleep power mode (0x04 standby or 0x05 off) to test the
    /// display, then sends On (0x01) shortly after so the test does not leave it dark.
    public func testPowerAction(for displayID: CGDirectDisplayID) {
        guard let state = displays.first(where: { $0.descriptor.displayID == displayID }) else { return }
        guard state.supportsPowerControl else {
            lastError = "该显示器不支持 DDC 电源控制（0xD6）"
            return
        }
        let cfg = ConfigStore.shared.config.displayControl
        let mode = DDCPowerMode(rawValue: cfg.sleepPowerOffMode.ddcValue) ?? .standby
        let descriptor = state.descriptor
        hardware.writePowerMode(mode, descriptor: descriptor) { [weak self] success in
            guard let self else { return }
            if success {
                self.lastError = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                    self?.hardware.writePowerMode(.on, descriptor: descriptor) { _ in }
                }
            } else {
                self.lastError = String(format: "测试发送 0xD6=0x%02X 失败", mode.rawValue)
            }
        }
    }

    private func probeExternalDisplay(
        _ descriptor: DisplayDescriptor,
        generation: Int,
        refreshTransport: Bool = false
    ) {
        hardware.probe(descriptor: descriptor, refreshTransport: refreshTransport) { [weak self] result in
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
        let diagnostics = result.diagnostics
        state.diagnostics = diagnostics

        let brightnessState = diagnostics?.state(for: DDCVCP.brightness)
            ?? (result.brightness != nil ? .supported : .blocked)
        let contrastState = diagnostics?.state(for: DDCVCP.contrast)
            ?? (result.contrast != nil ? .supported : .blocked)
        let powerState = diagnostics?.state(for: DDCVCP.powerMode) ?? .blocked
        let inputState = diagnostics?.state(for: DDCVCP.inputSource) ?? .blocked

        let hasDDCBrightness = brightnessState == .supported
        let hasDDCContrast = contrastState == .supported
        state.supportsDDC = hasDDCBrightness || hasDDCContrast || powerState == .supported || inputState == .supported

        if state.isBuiltin {
            // Built-in displays keep native/software behavior; this path is defensive.
            if !hasDDCBrightness && state.brightnessTransport == .ddc {
                state.brightnessTransport = allowFallback ? .software : .unavailable
            }
        } else {
            // Brightness: DDC when 0x10 is supported; otherwise software Gamma fallback
            // when allowed. Contrast: only DDC when 0x12 is explicitly supported.
            state.brightnessTransport = hasDDCBrightness
                ? .ddc
                : (allowFallback ? .software : .unavailable)
            state.contrastTransport = hasDDCContrast ? .ddc : .unavailable
        }

        if profile == nil {
            if hasDDCBrightness,
               let brightness = result.brightness ?? diagnostics?.result(for: DDCVCP.brightness)?.reading {
                state.setBrightness(brightness.percent)
            }
            if hasDDCContrast,
               let contrast = result.contrast ?? diagnostics?.result(for: DDCVCP.contrast)?.reading {
                state.setContrast(contrast.percent)
            }
        }
        displays[index] = state

        if profile != nil || (!state.isBuiltin && state.brightnessTransport == .software) {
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
        guard displays[index].showsContrastSlider else { return }
        displays[index].setContrast(value)
        let state = displays[index]
        persistProfile(for: state)
        scheduleApply(for: state)
    }

    /// Resets this display to the fixed defaults: native/DDC hardware dimensions go to 50%
    /// (written to hardware) and software/unavailable dimensions go to 100% (restoring the
    /// original Gamma table when software Gamma was involved). Cancels any pending debounced
    /// apply and removes the local profile.
    public func resetDisplay(_ displayID: CGDirectDisplayID) {
        guard let index = displays.firstIndex(where: { $0.descriptor.displayID == displayID }) else { return }
        let state = displays[index]
        let plan = DisplayResetPolicy.plan(for: state)
        let generation = nextOperationGeneration(for: state.stableID)

        hardware.cancelPendingApply(for: state.stableID)
        ConfigStore.shared.config.displayControl.profiles.removeValue(forKey: state.stableID)

        var updated = state
        updated.setBrightness(plan.brightness)
        updated.setContrast(plan.contrast)
        updated.lastError = nil
        displays[index] = updated

        hardware.reset(descriptor: state.descriptor, plan: plan) { [weak self] outcome in
            self?.handleResetOutcome(outcome, generation: generation)
        }
    }

    private func handleResetOutcome(_ outcome: DisplayResetOutcome, generation: Int) {
        guard isCurrentOperation(generation, for: outcome.stableID) else { return }
        guard let index = displays.firstIndex(where: { $0.stableID == outcome.stableID }) else { return }
        lastError = outcome.error
        guard displays[index].lastError != outcome.error else { return }
        displays[index].lastError = outcome.error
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
            if !state.isBuiltin, state.diagnostics?.state(for: DDCVCP.brightness) == .supported {
                state.brightnessTransport = .ddc
            } else {
                state.brightnessTransport = enabled ? .software : .unavailable
            }
        }
        if state.contrastTransport == .software || state.contrastTransport == .unavailable {
            if !state.isBuiltin {
                if state.diagnostics?.state(for: DDCVCP.contrast) == .supported {
                    state.contrastTransport = .ddc
                } else {
                    state.contrastTransport = .unavailable
                }
            } else {
                state.contrastTransport = enabled ? .software : .unavailable
            }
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
                if !updated.isBuiltin, updated.diagnostics?.state(for: DDCVCP.brightness) == .supported {
                    updated.brightnessTransport = .ddc
                } else {
                    updated.brightnessTransport = fallbackTransport
                }
            }
            if updated.contrastTransport == .software || updated.contrastTransport == .unavailable {
                if !updated.isBuiltin {
                    updated.contrastTransport = updated.diagnostics?.state(for: DDCVCP.contrast) == .supported
                        ? .ddc
                        : .unavailable
                } else {
                    updated.contrastTransport = fallbackTransport
                }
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
        let generation = nextOperationGeneration(for: state.stableID)
        hardware.apply(
            descriptor: state.descriptor,
            brightness: state.brightness,
            contrast: state.contrast,
            brightnessTransport: state.brightnessTransport,
            contrastTransport: state.contrastTransport,
            allowSoftwareFallback: allowFallback
        ) { [weak self] outcome in
            self?.handleApplyOutcome(outcome, generation: generation)
        }
    }

    private func handleApplyOutcome(_ outcome: DisplayApplyOutcome, generation: Int) {
        guard isCurrentOperation(generation, for: outcome.stableID) else { return }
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

    @discardableResult
    private func nextOperationGeneration(for stableID: String) -> Int {
        operationSequence += 1
        displayGenerations[stableID] = operationSequence
        return operationSequence
    }

    /// A callback is valid only if it belongs to the latest operation for a display that is
    /// still present in `displays`.
    private func isCurrentOperation(_ generation: Int, for stableID: String) -> Bool {
        guard displayGenerations[stableID] == generation else { return false }
        return displays.contains { $0.stableID == stableID }
    }

    // MARK: - Power state machine integration

    private func setupPowerStateMachineIfNeeded() {
        guard powerStateMachine == nil else { return }
        let bridge = DisplayPowerHardwareBridge(controller: self, hardware: hardware)
        powerHardwareBridge = bridge
        let machine = DisplayPowerStateMachine(
            hardware: bridge,
            scheduler: MainQueueDisplayPowerScheduler(),
            targetProvider: { [weak self] in
                guard let self else { return [] }
                return self.displays.compactMap { state -> DisplayDescriptor? in
                    guard !state.isBuiltin,
                          !state.isProbing,
                          state.diagnostics?.state(for: DDCVCP.powerMode) == .supported
                    else { return nil }
                    return state.descriptor
                }
            },
            configProvider: {
                ConfigStore.shared.config.displayControl
            },
            onStateChange: { [weak self] newState in
                self?.powerState = newState
            },
            onEventsChange: { [weak self] events in
                self?.powerEvents = events
            }
        )
        powerStateMachine = machine
    }

    fileprivate func applyProbeResultForPowerRecovery(_ result: DDCProbeResult) {
        handleProbeResult(result)
    }

    fileprivate func restoreAfterWake(for descriptor: DisplayDescriptor) {
        guard let state = displays.first(where: { $0.stableID == descriptor.stableID }) else { return }
        scheduleApply(for: state)
    }
}

/// Bridges `DisplayPowerStateMachine` hardware calls to `DisplayHardwareService` and the
/// main-actor controller.
private final class DisplayPowerHardwareBridge: DisplayPowerHardware {
    weak var controller: DisplayControlController?
    let hardware: DisplayHardwareService

    init(controller: DisplayControlController?, hardware: DisplayHardwareService) {
        self.controller = controller
        self.hardware = hardware
    }

    func writePowerMode(_ mode: DDCPowerMode, to display: DisplayDescriptor, completion: @escaping (Bool) -> Void) {
        hardware.writePowerMode(mode, descriptor: display) { success in
            completion(success)
        }
    }

    func probePowerMode(of display: DisplayDescriptor, completion: @escaping (DDCFeatureProbeResult) -> Void) {
        hardware.probeVCP(DDCVCP.powerMode, descriptor: display) { result in
            completion(result)
        }
    }

    func probeInputSource(of display: DisplayDescriptor, completion: @escaping (DDCFeatureProbeResult) -> Void) {
        hardware.probeVCP(DDCVCP.inputSource, descriptor: display) { result in
            completion(result)
        }
    }

    func reprobeDisplay(_ display: DisplayDescriptor, completion: @escaping () -> Void) {
        hardware.probe(descriptor: display) { [weak self] result in
            Task { @MainActor [weak self] in
                self?.controller?.applyProbeResultForPowerRecovery(result)
                completion()
            }
        }
    }

    func restoreDisplayState(_ display: DisplayDescriptor, completion: @escaping () -> Void) {
        Task { @MainActor [weak self] in
            self?.controller?.restoreAfterWake(for: display)
            completion()
        }
    }
}
