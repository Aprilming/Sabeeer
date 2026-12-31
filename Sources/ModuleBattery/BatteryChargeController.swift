import AppKit
import Combine
import Foundation
import IOKit.ps
import MacSaberCore
import MacSaberShared

public enum BatteryControlMode: Equatable {
    case noBattery
    case disabled
    case needsHelper
    case toppingUp
    case thermalPaused
    case forceDischarging
    case holdingAtLimit
    case sailingWait
    case charging
    case onBattery

    public var displayTitle: String {
        switch self {
        case .noBattery: return "未检测到内置电池"
        case .disabled: return "充电控制未开启"
        case .needsHelper: return "需安装控制插件"
        case .toppingUp: return "临时充满至 100%"
        case .thermalPaused: return "热保护已暂停充电"
        case .forceDischarging: return "正在放电至上限"
        case .holdingAtLimit: return "已达上限 · 适配器供电"
        case .sailingWait: return "区间航行维持中"
        case .charging: return "正常充电中"
        case .onBattery: return "电池供电中"
        }
    }

    public var isLimitingActive: Bool {
        switch self {
        case .holdingAtLimit, .sailingWait, .forceDischarging, .thermalPaused:
            return true
        default:
            return false
        }
    }
}

@MainActor
public final class BatteryChargeController: ObservableObject {
    @Published public private(set) var snapshot: BatterySnapshot = .empty
    @Published public private(set) var helperInstalled: Bool = false
    @Published public private(set) var helperRunning: Bool = false
    @Published public private(set) var helperCapabilities: BatteryHelperCapabilities = BatteryHelperCapabilities()
    @Published public private(set) var nativeMCLSupported: Bool = false
    @Published public private(set) var nativeMCLLimits: [Int] = []
    @Published public private(set) var activeMode: BatteryControlMode = .disabled
    @Published public private(set) var statusDetail: String = ""
    @Published public private(set) var isToppingUp: Bool = false
    @Published public private(set) var isBusyWithHelper: Bool = false
    @Published public var feedbackMessage: String?
    @Published public var errorMessage: String?

    public let appEnergyMonitor = BatteryAppEnergyMonitor()

    private let telemetry = BatteryTelemetryReader()
    private var isRefreshingSnapshot = false
    private let helperClient = BatteryHelperClient.shared
    private let nativeMCL = PowerUIMCLClient.shared

    private var pollTimer: Timer?
    private var powerSourceRunLoopSource: CFRunLoopSource?
    private var configCancellable: AnyCancellable?
    private var workspaceObservers: [NSObjectProtocol] = []

    private var isStarted = false
    private var lifecycleGeneration: UInt64 = 0
    private var isHoldingAtLimit = false
    private var isThermallyPaused = false
    private var didApplyNativeMCL = false
    private var lastAppliedNativeLimit: Int?
    private var lastConfirmedHelperState: AppliedHelperState?
    private var pendingHelperCommand: PendingHelperCommand?
    private var helperDrainTask: Task<Void, Never>?

    private enum PendingHelperCommand: Equatable {
        case apply(AppliedHelperState)
        case reset
    }

    private struct AppliedHelperState: Equatable {
        var inhibitCharging: Bool
        var inhibitAdapter: Bool
        var bclmLimit: Int?
        var magSafeLED: Int?
        var sleepBehavior: BatterySleepBehavior
        var dischargeFloor: Int
    }

    public init() {
        self.nativeMCLSupported = nativeMCL.isSupported
        self.nativeMCLLimits = nativeMCL.availableLimits
        self.helperInstalled = helperClient.isInstalledOnDisk
        self.snapshot = telemetry.readSnapshot()
        if !self.snapshot.hasBattery {
            // Delayed one-shot retry in case IOKit power sources were not ready at early login
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                self?.recheckBatteryAvailability()
            }
        }
    }

    public func recheckBatteryAvailability(onDone: (() -> Void)? = nil) {
        let reader = telemetry
        Task { @MainActor [weak self] in
            let snap = await Task.detached(priority: .utility) {
                reader.readSnapshot()
            }.value
            guard let self else { return }
            if self.snapshot != snap {
                self.snapshot = snap
            }
            onDone?()
        }
    }

    public var backendSummary: String {
        var parts: [String] = []
        if helperRunning {
            let keys = helperCapabilities.summaryKeys
            if !keys.isEmpty {
                parts.append("SMC 插件 (\(keys.joined(separator: "/")))")
            } else {
                parts.append("SMC 插件已运行")
            }
        }
        if nativeMCLSupported {
            let minL = nativeMCL.minSupportedLimit
            parts.append("macOS 原生上限 (\(minL)%–95%)")
        }
        if parts.isEmpty {
            return helperInstalled ? "控制插件未连接" : "未安装 SMC 控制插件"
        }
        return parts.joined(separator: " + ")
    }

    public var hasAnyControlBackend: Bool {
        (helperRunning && (helperCapabilities.canInhibitChargingDirectly || helperCapabilities.canInhibitAdapter))
            || nativeMCLSupported
    }

    public var canForceDischarge: Bool {
        helperRunning && helperCapabilities.canInhibitAdapter
    }

    public var canControlMagSafeLED: Bool {
        helperRunning && helperCapabilities.hasACLC
    }

    /// True when the active upper-limit backend is macOS Native PowerUI MCL (without direct SMC charge inhibit).
    public var isUsingNativeMCLOnlyForLimit: Bool {
        let upper = min(max(ConfigStore.shared.config.battery.upperLimit, 40), 100)
        let hasDirectSMC = helperRunning && helperCapabilities.canInhibitChargingDirectly
        return !hasDirectSMC && nativeMCLSupported && upper >= nativeMCL.minSupportedLimit && upper < 100
    }

    /// Effective upper limit actually enforced by hardware/OS (reflects Native MCL step snapping when applicable).
    public var effectiveUpperLimit: Int {
        let upper = min(max(ConfigStore.shared.config.battery.upperLimit, 40), 100)
        if isUsingNativeMCLOnlyForLimit {
            return nativeMCL.nearestSupportedLimit(for: upper)
        }
        return upper
    }

    private func formattedUpperLimit(configured: Int, effective: Int) -> String {
        if effective != configured {
            return "\(effective)%（原生档位，设定 \(configured)%）"
        }
        return "\(effective)%"
    }

    // MARK: - Lifecycle

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        lifecycleGeneration &+= 1

        refreshSnapshot()
        refreshHelperStatusAndEvaluate()
        registerPowerSourceCallback()
        registerSleepWakeObservers()
        appEnergyMonitor.start()

        pollTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tick()
            }
        }
        pollTimer?.tolerance = 1.0

        // Debounce rapid slider changes slightly so we don't spam SMC/PowerUI during drag
        configCancellable = ConfigStore.shared.$config
            .map(\.battery)
            .removeDuplicates()
            .debounce(for: .milliseconds(180), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.evaluateAndApplyControl(forceApply: true)
            }
    }

    public func stop() {
        guard isStarted else { return }
        isStarted = false
        lifecycleGeneration &+= 1

        pollTimer?.invalidate()
        pollTimer = nil
        appEnergyMonitor.stop()
        isRefreshingSnapshot = false
        isBusyWithHelper = false
        helperDrainTask?.cancel()
        helperDrainTask = nil
        pendingHelperCommand = nil
        configCancellable?.cancel()
        configCancellable = nil

        if let source = powerSourceRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
            powerSourceRunLoopSource = nil
        }

        for obs in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        workspaceObservers.removeAll()

        // Safely release adapter inhibit & restore defaults when module stops
        if helperRunning || lastConfirmedHelperState != nil {
            Task {
                _ = await helperClient.reset()
            }
        }
        if didApplyNativeMCL {
            _ = nativeMCL.disableMCL()
            didApplyNativeMCL = false
            lastAppliedNativeLimit = nil
        }
        lastConfirmedHelperState = nil
    }

    // MARK: - Public Actions

    public func refreshSnapshot() {
        refreshSnapshotAsync(evaluateAfter: false, forceApply: false)
    }

    private func refreshSnapshotAsync(
        evaluateAfter: Bool,
        forceApply: Bool,
        checkHelperIfNeeded: Bool = false
    ) {
        guard !isRefreshingSnapshot else { return }
        isRefreshingSnapshot = true
        let gen = lifecycleGeneration
        let reader = telemetry

        Task { [weak self] in
            let snap = await Task.detached(priority: .utility) {
                reader.readSnapshot()
            }.value

            guard let self else { return }
            guard self.isStarted, self.lifecycleGeneration == gen else {
                if self.lifecycleGeneration == gen {
                    self.isRefreshingSnapshot = false
                }
                return
            }
            self.isRefreshingSnapshot = false
            if self.snapshot != snap {
                self.snapshot = snap
            }

            if checkHelperIfNeeded && self.helperInstalled && !self.helperRunning {
                if let resp = await self.helperClient.fetchCapabilities(), resp.ok {
                    guard self.isStarted, self.lifecycleGeneration == gen else { return }
                    self.helperRunning = true
                    self.helperCapabilities = resp.capabilities ?? BatteryHelperCapabilities()
                    self.evaluateAndApplyControl(forceApply: true)
                    return
                }
            }

            if evaluateAfter, self.isStarted, self.lifecycleGeneration == gen {
                self.evaluateAndApplyControl(forceApply: forceApply)
            }
        }
    }

    public func refreshHelperStatusAndEvaluate() {
        helperInstalled = helperClient.isInstalledOnDisk
        let gen = lifecycleGeneration
        Task { @MainActor [weak self] in
            guard let self else { return }
            let resp = await self.helperClient.fetchCapabilities()
            guard self.isStarted, self.lifecycleGeneration == gen else { return }
            if let resp, resp.ok {
                self.helperRunning = true
                self.helperCapabilities = resp.capabilities ?? BatteryHelperCapabilities()
            } else {
                self.helperRunning = false
                self.helperCapabilities = BatteryHelperCapabilities()
            }
            self.evaluateAndApplyControl(forceApply: true)
        }
    }

    public func toggleTopUpToFull() {
        if isToppingUp {
            isToppingUp = false
            feedbackMessage = "已取消临时充满，恢复充电上限控制"
        } else {
            isToppingUp = true
            feedbackMessage = "已开启临时充满至 100%（充满或拔掉电源后自动恢复限制）"
        }
        evaluateAndApplyControl(forceApply: true)
    }

    /// Toggles charging control; when enabling on a Mac with a battery and no running helper,
    /// automatically prompts for administrator authorization to install & start the helper in one click.
    public func setChargingControlEnabled(_ enabled: Bool, onStateChanged: (() -> Void)? = nil) {
        if enabled && !snapshot.hasBattery {
            ConfigStore.shared.config.battery.chargingControlEnabled = false
            errorMessage = "当前设备未检测到内置电池，无法开启充电限制。"
            onStateChanged?()
            return
        }
        ConfigStore.shared.config.battery.chargingControlEnabled = enabled
        onStateChanged?()

        guard enabled else {
            evaluateAndApplyControl(forceApply: true)
            return
        }

        let gen = lifecycleGeneration
        Task { @MainActor [weak self] in
            guard let self else { return }
            // Wait for a fresh snapshot instead of deciding from a stale/not-yet-ready value.
            let fresh = await self.readSnapshotOffMain()
            guard self.isStarted, self.lifecycleGeneration == gen else { return }
            guard ConfigStore.shared.config.battery.chargingControlEnabled else {
                self.evaluateAndApplyControl(forceApply: true)
                return
            }
            if self.snapshot != fresh {
                self.snapshot = fresh
            }
            guard fresh.hasBattery else {
                self.evaluateAndApplyControl(forceApply: true)
                return
            }

            if !self.helperRunning && !self.isBusyWithHelper {
                self.installHelper(revertControlOnCancelOrFailure: !self.nativeMCLSupported, onComplete: onStateChanged)
            } else {
                self.evaluateAndApplyControl(forceApply: true)
            }
        }
    }

    private func readSnapshotOffMain() async -> BatterySnapshot {
        let reader = telemetry
        return await Task.detached(priority: .utility) {
            reader.readSnapshot()
        }.value
    }

    public func installHelper(
        revertControlOnCancelOrFailure: Bool = false,
        onComplete: (() -> Void)? = nil
    ) {
        guard !isBusyWithHelper else { return }
        isBusyWithHelper = true
        errorMessage = nil
        feedbackMessage = nil
        let gen = lifecycleGeneration

        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.helperClient.installHelper()
            guard self.isStarted, self.lifecycleGeneration == gen else { return }
            switch result {
            case .success:
                // Give LaunchDaemon a moment to bind the socket
                for _ in 0..<15 {
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    guard self.isStarted, self.lifecycleGeneration == gen else { return }
                    if let resp = await self.helperClient.fetchCapabilities(), resp.ok {
                        guard self.isStarted, self.lifecycleGeneration == gen else { return }
                        self.helperInstalled = true
                        self.helperRunning = true
                        self.helperCapabilities = resp.capabilities ?? BatteryHelperCapabilities()
                        break
                    }
                }
                self.helperInstalled = self.helperClient.isInstalledOnDisk
                self.isBusyWithHelper = false
                if self.helperRunning {
                    self.feedbackMessage = "充电控制插件已安装并启动"
                } else {
                    self.errorMessage = "插件已安装，但未能建立连接，请稍后点击刷新状态"
                    if revertControlOnCancelOrFailure {
                        ConfigStore.shared.config.battery.chargingControlEnabled = false
                    }
                }
                self.evaluateAndApplyControl(forceApply: true)
                onComplete?()

            case .failure(let err):
                self.isBusyWithHelper = false
                self.errorMessage = err.localizedDescription
                if revertControlOnCancelOrFailure {
                    ConfigStore.shared.config.battery.chargingControlEnabled = false
                }
                self.evaluateAndApplyControl(forceApply: true)
                onComplete?()
            }
        }
    }

    public func uninstallHelper() {
        guard !isBusyWithHelper else { return }
        isBusyWithHelper = true
        errorMessage = nil
        feedbackMessage = nil
        let gen = lifecycleGeneration

        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.didApplyNativeMCL {
                _ = self.nativeMCL.disableMCL()
                self.didApplyNativeMCL = false
                self.lastAppliedNativeLimit = nil
            }

            let result = await self.helperClient.uninstallHelper()
            guard self.isStarted, self.lifecycleGeneration == gen else { return }
            self.helperInstalled = self.helperClient.isInstalledOnDisk
            self.helperRunning = false
            self.helperCapabilities = BatteryHelperCapabilities()
            self.lastConfirmedHelperState = nil
            self.pendingHelperCommand = nil
            self.isBusyWithHelper = false

            switch result {
            case .success:
                self.feedbackMessage = "已卸载充电控制插件并恢复正常充电"
                self.evaluateAndApplyControl(forceApply: true)
            case .failure(let err):
                self.errorMessage = err.localizedDescription
            }
        }
    }

    // MARK: - Polling & Power Events

    private func tick() {
        refreshSnapshotAsync(evaluateAfter: true, forceApply: false, checkHelperIfNeeded: true)
    }

    private func registerPowerSourceCallback() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        let source = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let controller = Unmanaged<BatteryChargeController>.fromOpaque(ctx).takeUnretainedValue()
            Task { @MainActor in
                controller.refreshSnapshotAsync(evaluateAfter: true, forceApply: false)
            }
        }, context).takeRetainedValue()
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        powerSourceRunLoopSource = source
    }

    private func registerSleepWakeObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        let sleepObs = nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.handleSystemWillSleep()
            }
        }
        let wakeObs = nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                self?.refreshSnapshotAsync(evaluateAfter: true, forceApply: true)
            }
        }
        workspaceObservers = [sleepObs, wakeObs]
    }

    private func handleSystemWillSleep() {
        let cfg = ConfigStore.shared.config.battery
        guard cfg.enabled && cfg.chargingControlEnabled else { return }

        // Coordinate native MCL sleep behavior if used
        if didApplyNativeMCL && nativeMCLSupported {
            switch cfg.sleepBehavior {
            case .allowCharging:
                _ = nativeMCL.temporarilyDisableMCL()
            case .keepCurrent, .disableCharging:
                break
            }
        }
    }

    // MARK: - Core Charge Control State Machine

    public func evaluateAndApplyControl(forceApply: Bool) {
        guard isStarted else { return }
        let cfg = ConfigStore.shared.config.battery
        let snap = snapshot

        guard snap.hasBattery else {
            activeMode = .noBattery
            statusDetail = "当前 Mac 未检测到内置电池"
            return
        }

        // Auto-clear one-time top-up when full or unplugged
        if isToppingUp && (!snap.isExternalConnected || snap.percentage >= 100 || !cfg.chargingControlEnabled) {
            isToppingUp = false
        }

        // 1. Control disabled
        if !cfg.enabled || !cfg.chargingControlEnabled {
            isHoldingAtLimit = false
            isThermallyPaused = false
            activeMode = .disabled
            statusDetail = "未限制充电，遵循 macOS 默认充电策略"
            applyNeutralStateIfNeeded(forceApply: forceApply)
            return
        }

        // 2. Check available backend (always reset local/native state cleanly so UI & hardware never diverge)
        if !hasAnyControlBackend {
            isHoldingAtLimit = false
            isThermallyPaused = false
            applyNeutralStateIfNeeded(forceApply: true)
            activeMode = .needsHelper
            if helperInstalled {
                statusDetail = "控制插件未连接，正在尝试重连（插件内置看门狗会在异常时自动恢复正常充电）"
            } else {
                statusDetail = "请先安装充电控制插件以接管 SMC 充电控制"
            }
            return
        }

        let upper = min(max(cfg.upperLimit, 40), 100)
        let hasDirectSMCInhibit = helperRunning && helperCapabilities.canInhibitChargingDirectly
        let hasAdapterCutoff = helperRunning && helperCapabilities.canInhibitAdapter
        let canUseNativeMCLForUpper = nativeMCLSupported && upper >= nativeMCL.minSupportedLimit && upper < 100
        let effectiveUpper = (!hasDirectSMCInhibit && canUseNativeMCLForUpper)
            ? nativeMCL.nearestSupportedLimit(for: upper)
            : upper
        let lower = min(max(cfg.lowerLimit, 10), max(10, effectiveUpper - 5))
        let pct = snap.percentage
        let limitLabel = formattedUpperLimit(configured: upper, effective: effectiveUpper)

        // 3. One-time Top Up to 100%
        if isToppingUp {
            activeMode = .toppingUp
            statusDetail = "正在临时充至 100%，充满或断开电源后自动恢复上限 \(limitLabel)"
            applyControlOutput(
                inhibitCharging: false,
                inhibitAdapter: false,
                desiredUpperLimit: 100,
                bclmLimit: 100,
                magSafeLED: cfg.controlMagSafeLED ? 4 : nil,
                useNativeMCL: false,
                temporarilyDisableNativeMCL: true,
                cfg: cfg,
                forceApply: forceApply
            )
            return
        }

        // 4. Thermal Protection Hysteresis (clamped 30...55°C; pause at >= maxTemp, resume at <= maxTemp - 3°C)
        let clampedMaxTemp = min(max(cfg.maxTemperatureCelsius, 30), 55)
        if cfg.thermalProtectionEnabled, let temp = snap.temperatureCelsius {
            let ceiling = Double(clampedMaxTemp)
            if temp >= ceiling {
                isThermallyPaused = true
            } else if temp <= ceiling - 3.0 {
                isThermallyPaused = false
            }
        } else {
            isThermallyPaused = false
        }

        // 5. Update sailing / holding latch using actual effective upper limit
        if pct >= effectiveUpper {
            isHoldingAtLimit = true
        } else if pct <= lower {
            isHoldingAtLimit = false
        }

        // 6. Thermal Pause overrides charging
        if isThermallyPaused && snap.isExternalConnected {
            let tempStr = snap.temperatureText
            activeMode = .thermalPaused
            statusDetail = "电池温度 \(tempStr) ≥ \(clampedMaxTemp)°C，已暂停充电待降温"

            let needAdapterCutoffForThermal = !hasDirectSMCInhibit && hasAdapterCutoff && pct > 15
            applyControlOutput(
                inhibitCharging: true,
                inhibitAdapter: needAdapterCutoffForThermal,
                desiredUpperLimit: effectiveUpper,
                bclmLimit: max(10, pct),
                magSafeLED: cfg.controlMagSafeLED ? 3 : nil,
                useNativeMCL: canUseNativeMCLForUpper,
                temporarilyDisableNativeMCL: false,
                cfg: cfg,
                forceApply: forceApply
            )
            return
        }

        // 7. Battery above effective upper limit while connected to AC
        if pct > effectiveUpper {
            if cfg.overLimitBehavior == .dischargeToLimit && snap.isExternalConnected && hasAdapterCutoff && pct > 15 {
                activeMode = .forceDischarging
                statusDetail = "当前电量 \(pct)% 高于上限 \(limitLabel)，正在使用电池放电至上限"
                applyControlOutput(
                    inhibitCharging: true,
                    inhibitAdapter: true,
                    desiredUpperLimit: effectiveUpper,
                    bclmLimit: effectiveUpper,
                    magSafeLED: cfg.controlMagSafeLED ? 3 : nil,
                    useNativeMCL: canUseNativeMCLForUpper,
                    temporarilyDisableNativeMCL: false,
                    cfg: cfg,
                    forceApply: forceApply
                )
            } else {
                activeMode = .holdingAtLimit
                if cfg.overLimitBehavior == .dischargeToLimit && !hasAdapterCutoff && snap.isExternalConnected {
                    statusDetail = "电量 \(pct)% 高于上限 \(limitLabel)（请安装控制插件以启用主动放电）"
                } else {
                    statusDetail = "电量 \(pct)% ≥ 上限 \(limitLabel)，已停止充电并保持当前电量"
                }
                let useAdapterCycling = !hasDirectSMCInhibit && !canUseNativeMCLForUpper && hasAdapterCutoff && pct > 15
                applyControlOutput(
                    inhibitCharging: true,
                    inhibitAdapter: useAdapterCycling,
                    desiredUpperLimit: effectiveUpper,
                    bclmLimit: effectiveUpper,
                    magSafeLED: cfg.controlMagSafeLED ? 3 : nil,
                    useNativeMCL: canUseNativeMCLForUpper,
                    temporarilyDisableNativeMCL: false,
                    cfg: cfg,
                    forceApply: forceApply
                )
            }
            return
        }

        // 8. Battery exactly at effective upper limit
        if pct == effectiveUpper {
            activeMode = snap.isExternalConnected ? .holdingAtLimit : .onBattery
            if canUseNativeMCLForUpper && !hasDirectSMCInhibit {
                statusDetail = "已达到上限 \(limitLabel)，由电源适配器直接供电"
            } else {
                statusDetail = "已达到上限 \(limitLabel)，低于 \(lower)% 时重新开始充电"
            }
            let useAdapterCycling = !hasDirectSMCInhibit && !canUseNativeMCLForUpper && hasAdapterCutoff && pct > 15
            applyControlOutput(
                inhibitCharging: true,
                inhibitAdapter: useAdapterCycling,
                desiredUpperLimit: effectiveUpper,
                bclmLimit: effectiveUpper,
                magSafeLED: cfg.controlMagSafeLED ? 3 : nil,
                useNativeMCL: canUseNativeMCLForUpper,
                temporarilyDisableNativeMCL: false,
                cfg: cfg,
                forceApply: forceApply
            )
            return
        }

        // 9. Inside sailing range (lower < pct < effectiveUpper)
        if pct > lower && isHoldingAtLimit {
            activeMode = snap.isExternalConnected ? .sailingWait : .onBattery
            statusDetail = "航行区间维持中（\(lower)% – \(limitLabel)），电量低于 \(lower)% 后自动复充"

            let shouldInhibitDirect = hasDirectSMCInhibit
            let shouldInhibitAdapter = !hasDirectSMCInhibit && !canUseNativeMCLForUpper && hasAdapterCutoff && pct > max(lower, 15)

            applyControlOutput(
                inhibitCharging: shouldInhibitDirect,
                inhibitAdapter: shouldInhibitAdapter,
                desiredUpperLimit: effectiveUpper,
                bclmLimit: max(10, pct),
                magSafeLED: cfg.controlMagSafeLED ? 3 : nil,
                useNativeMCL: canUseNativeMCLForUpper,
                temporarilyDisableNativeMCL: false,
                cfg: cfg,
                forceApply: forceApply
            )
            return
        }

        // 10. Below lower limit (or charging upward toward effective upper limit)
        activeMode = snap.isExternalConnected ? .charging : .onBattery
        if snap.isExternalConnected {
            statusDetail = "正在充电至上限 \(limitLabel)（下限复充阈值 \(lower)%）"
        } else {
            statusDetail = "当前使用电池供电，接通电源后将限制充至 \(limitLabel)"
        }
        applyControlOutput(
            inhibitCharging: false,
            inhibitAdapter: false,
            desiredUpperLimit: effectiveUpper,
            bclmLimit: effectiveUpper,
            magSafeLED: cfg.controlMagSafeLED ? (snap.isExternalConnected ? 4 : 0) : nil,
            useNativeMCL: canUseNativeMCLForUpper,
            temporarilyDisableNativeMCL: false,
            cfg: cfg,
            forceApply: forceApply
        )
    }

    // MARK: - Applying Hardware / Native Backend State (Serialized Coalescing Queue)

    private func applyNeutralStateIfNeeded(forceApply: Bool) {
        if didApplyNativeMCL {
            _ = nativeMCL.disableMCL()
            didApplyNativeMCL = false
            lastAppliedNativeLimit = nil
        }

        guard helperRunning else {
            lastConfirmedHelperState = nil
            pendingHelperCommand = nil
            return
        }

        if forceApply || lastConfirmedHelperState != nil || pendingHelperCommand != nil {
            enqueueHelperCommand(.reset, forceApply: true)
        }
    }

    private func applyControlOutput(
        inhibitCharging: Bool,
        inhibitAdapter: Bool,
        desiredUpperLimit: Int,
        bclmLimit: Int?,
        magSafeLED: Int?,
        useNativeMCL: Bool,
        temporarilyDisableNativeMCL: Bool,
        cfg: BatteryConfig,
        forceApply: Bool
    ) {
        // 1. Native PowerUI MCL (macOS 26.4+/27+ when upperLimit >= 80)
        if nativeMCLSupported {
            if temporarilyDisableNativeMCL {
                if didApplyNativeMCL || nativeMCL.isMCLCurrentlyEnabled() {
                    _ = nativeMCL.temporarilyDisableMCL()
                    lastAppliedNativeLimit = nil
                }
            } else if useNativeMCL && desiredUpperLimit < 100 {
                let target = nativeMCL.nearestSupportedLimit(for: desiredUpperLimit)
                // Reconcile against the OS's real MCL state every tick so an external reset
                // (e.g. macOS reverting to 80%) can never leave the UI and hardware diverging.
                let osLimitMatches = nativeMCL.currentMCLLimit() == target && nativeMCL.isMCLCurrentlyEnabled()
                if forceApply || lastAppliedNativeLimit != target || !didApplyNativeMCL || !osLimitMatches {
                    switch nativeMCL.setMCLLimit(target) {
                    case .success(let applied):
                        didApplyNativeMCL = true
                        lastAppliedNativeLimit = applied
                        errorMessage = nil
                    case .failure(let err):
                        didApplyNativeMCL = false
                        lastAppliedNativeLimit = nil
                        if !helperRunning {
                            errorMessage = err.localizedDescription
                        }
                    }
                }
            } else if didApplyNativeMCL {
                _ = nativeMCL.disableMCL()
                didApplyNativeMCL = false
                lastAppliedNativeLimit = nil
            }
        }

        // 2. Privileged SMC Helper (strictly serialized & coalesced, never concurrent/out-of-order)
        guard helperRunning else { return }

        let floor = cfg.overLimitBehavior == .dischargeToLimit ? desiredUpperLimit : max(cfg.lowerLimit, 15)
        let targetState = AppliedHelperState(
            inhibitCharging: inhibitCharging,
            inhibitAdapter: inhibitAdapter,
            bclmLimit: bclmLimit,
            magSafeLED: cfg.controlMagSafeLED ? magSafeLED : nil,
            sleepBehavior: cfg.sleepBehavior,
            dischargeFloor: max(floor, 15)
        )

        enqueueHelperCommand(.apply(targetState), forceApply: forceApply)
    }

    /// Coalesces rapid changes into a single serial in-flight RPC loop so the final SMC state
    /// always matches the latest UI target and `lastConfirmedHelperState` only advances on confirmed success.
    private func enqueueHelperCommand(_ command: PendingHelperCommand, forceApply: Bool) {
        if !forceApply && helperDrainTask == nil && pendingHelperCommand == nil {
            switch command {
            case .apply(let state):
                if lastConfirmedHelperState == state { return }
            case .reset:
                if lastConfirmedHelperState == nil { return }
            }
        }

        pendingHelperCommand = command
        guard helperDrainTask == nil else { return }

        helperDrainTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.helperDrainTask = nil }

            while let next = self.pendingHelperCommand {
                if Task.isCancelled { break }
                self.pendingHelperCommand = nil

                switch next {
                case .reset:
                    let resp = await self.helperClient.reset()
                    if Task.isCancelled { break }
                    if let resp {
                        if resp.ok {
                            self.lastConfirmedHelperState = nil
                        } else if let err = resp.error {
                            self.errorMessage = err
                        }
                    } else {
                        self.helperRunning = false
                        self.lastConfirmedHelperState = nil
                    }

                case .apply(let state):
                    let resp = await self.helperClient.applyState(
                        inhibitCharging: state.inhibitCharging,
                        inhibitAdapter: state.inhibitAdapter,
                        bclmLimit: state.bclmLimit,
                        magSafeLED: state.magSafeLED,
                        sleepBehavior: state.sleepBehavior,
                        dischargeFloor: state.dischargeFloor
                    )
                    if Task.isCancelled { break }
                    if let resp {
                        if resp.ok {
                            self.lastConfirmedHelperState = state
                            self.errorMessage = nil
                        } else {
                            self.lastConfirmedHelperState = nil
                            if let err = resp.error {
                                self.errorMessage = err
                            }
                        }
                    } else {
                        self.helperRunning = false
                        self.lastConfirmedHelperState = nil
                    }
                }
            }
        }
    }
}
