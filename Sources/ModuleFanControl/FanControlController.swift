import AppKit
import Combine
import Foundation
import MacSaberCore
import MacSaberShared

@MainActor
public final class FanControlController: ObservableObject {
    @Published public private(set) var snapshot: FanTelemetrySnapshot = .empty
    @Published public private(set) var helperInstalled: Bool = false
    @Published public private(set) var helperRunning: Bool = false
    @Published public private(set) var helperVersion: String = ""
    @Published public private(set) var helperNeedsUpgrade: Bool = false
    @Published public private(set) var helperCapabilities: FanHelperCapabilities = FanHelperCapabilities()
    @Published public private(set) var isBusyWithHelper: Bool = false
    @Published public private(set) var computedTargetRPMs: [Int: Int] = [:]
    @Published public private(set) var overheatProtectionActive: Bool = false
    @Published public private(set) var conflictingApps: [String] = []
    @Published public var feedbackMessage: String?
    @Published public var errorMessage: String?

    private var isStarted = false
    private var pollTimer: Timer?
    private var currentPollInterval: Double = 2.0
    private var cancellables: Set<AnyCancellable> = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var isPolling = false
    private var pollTask: Task<Void, Never>?
    private var applyTask: Task<Void, Never>?
    private var helperProbeTask: Task<Void, Never>?
    /// 递增的代次：每次 start()/stop() 都会换新，用于丢弃关闭/重开前后的在途异步结果。
    private var sessionGeneration: UInt64 = 0
    /// 当前持有的遥测采集会话令牌：只有真正采集过才需要断开 SMC / HID 连接。
    private var telemetrySession: UInt64?

    /// Tracks the last manual RPM sent per fan to avoid rapid micro-oscillations.
    private var lastAppliedSpecs: [Int: FanHelperTargetSpec] = [:]
    private var hasEverAppliedManual = false
    private var lastHelperProbeTime: Date = .distantPast

    public init() {}

    public var config: FanControlConfig {
        ConfigStore.shared.config.fanControl
    }

    public var canWriteFanControl: Bool {
        helperRunning && !helperNeedsUpgrade && helperCapabilities.canControlFans
    }

    public var activePresetDisplayName: String {
        let cfg = config
        if cfg.activePresetID == FanPreset.builtinAutoID {
            return "自动"
        }
        if cfg.activePresetID == FanPreset.builtinFullBlastID {
            return "全速散热"
        }
        if let preset = cfg.presets.first(where: { $0.id.uuidString == cfg.activePresetID }) {
            return preset.name
        }
        return cfg.hasManualControlActive ? "自定义" : "自动"
    }

    public var backendSummary: String {
        if !config.enabled {
            return "模块已关闭"
        }
        if helperRunning {
            if helperNeedsUpgrade {
                return "SMC 控制插件 v\(helperVersion)（需升级至 v\(FanHelperClient.minimumSupportedVersion) 以支持风扇控速）"
            }
            let keys = helperCapabilities.summaryKeys.joined(separator: " / ")
            let suffix = keys.isEmpty ? "只读" : keys
            return "SMC 控制插件 v\(helperVersion)（\(suffix)）"
        }
        if helperInstalled {
            return "SMC 控制插件已安装但未连接"
        }
        return "只读监控模式（安装 SMC 控制插件可自定义调节转速）"
    }

    // MARK: - Lifecycle

    public func start() {
        guard !isStarted, config.enabled else { return }
        isStarted = true
        sessionGeneration &+= 1

        ConfigStore.shared.$config
            .map(\.fanControl)
            .removeDuplicates()
            .sink { [weak self] newCfg in
                guard let self else { return }
                if !newCfg.enabled {
                    // ConfigStore 的 @Published 在 willSet 阶段触发 sink，此刻读取 config.enabled 仍是旧值 true，
                    // 因此必须显式告知 stop() 这是「模块被关闭」，否则 restoreAutoOnQuit == false 时不会恢复自动控速。
                    self.stop(deactivatingModule: true)
                    return
                }
                if abs(newCfg.pollIntervalSeconds - self.currentPollInterval) > 0.05 {
                    self.rescheduleTimer(interval: newCfg.pollIntervalSeconds)
                }
                self.evaluateAndApplyFans(force: true)
            }
            .store(in: &cancellables)

        refreshHelperStatus()
        refreshConflictingApps()
        installWorkspaceObservers()
        pollOnce(forceApply: true)
        rescheduleTimer(interval: config.pollIntervalSeconds)
    }

    /// - Parameter deactivatingModule: 由关闭模块（而非退出应用）触发时为 true，
    ///   此时无条件恢复系统自动控速，不受 `restoreAutoOnQuit` 影响。
    public func stop(deactivatingModule: Bool = false) {
        let wasStarted = isStarted
        isStarted = false
        sessionGeneration &+= 1
        pollTimer?.invalidate()
        pollTimer = nil
        cancellables.removeAll()
        removeWorkspaceObservers()
        pollTask?.cancel()
        pollTask = nil
        applyTask?.cancel()
        applyTask = nil
        helperProbeTask?.cancel()
        helperProbeTask = nil

        // 模块被关闭时（无论 sink 还是注册表触发）必须恢复系统自动控速；退出应用时仍由 restoreAutoOnQuit 决定。
        let shouldRestoreFans = deactivatingModule || !config.enabled || config.restoreAutoOnQuit
        if wasStarted && shouldRestoreFans && (hasEverAppliedManual || config.hasManualControlActive) && canWriteFanControl {
            FanHelperClient.shared.resetFansSyncBestEffort()
            hasEverAppliedManual = false
            lastAppliedSpecs.removeAll()
        }

        // 结束遥测会话并排队断开 SMC / IOHID 连接：主线程只切状态，断开动作在后台串行队列里
        // 排在在途采集之后执行，既不阻塞 UI，也不会在关闭后残留硬件句柄。
        if telemetrySession != nil {
            telemetrySession = nil
            FanTelemetryService.shared.endSession()
        }

        // 模块彻底关闭后清理残留的探测与监控状态，避免设置页再次渲染时误显示活跃状态。
        isPolling = false
        snapshot = .empty
        isBusyWithHelper = false
        helperInstalled = false
        helperRunning = false
        helperVersion = ""
        helperNeedsUpgrade = false
        helperCapabilities = FanHelperCapabilities()
        computedTargetRPMs = [:]
        overheatProtectionActive = false
        conflictingApps = []
        feedbackMessage = nil
        errorMessage = nil
        lastHelperProbeTime = .distantPast
        lastAppliedSpecs.removeAll()
        hasEverAppliedManual = false
    }

    private func rescheduleTimer(interval: Double) {
        guard isStarted, config.enabled else {
            pollTimer?.invalidate()
            pollTimer = nil
            return
        }
        let clamped = min(max(interval, 1.0), 10.0)
        currentPollInterval = clamped
        pollTimer?.invalidate()
        let timer = Timer(timeInterval: clamped, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pollOnce(forceApply: false)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    // MARK: - Telemetry Polling & Control Evaluation

    public func pollOnce(forceApply: Bool = false) {
        guard config.enabled, isStarted else { return }
        guard !isPolling else { return }
        isPolling = true
        let generation = sessionGeneration
        let session = ensureTelemetrySession()

        pollTask?.cancel()
        pollTask = Task { [weak self] in
            // 采集在 FanTelemetryService 的后台串行队列上执行，MainActor 只等待结果；
            // 模块被关闭时会话立即失效，在途采集直接早退且不会重开硬件句柄。
            let snap = await FanTelemetryService.shared.captureSnapshot(session: session)

            guard let self else { return }
            // 代次不匹配说明期间已 stop()/start()，陈旧结果直接丢弃，不能改写新会话状态。
            guard generation == self.sessionGeneration else { return }
            guard self.config.enabled, self.isStarted else {
                self.isPolling = false
                return
            }
            self.isPolling = false
            guard !Task.isCancelled else { return }
            self.snapshot = snap

            // Periodically re-check helper status if installed but not yet connected
            if Date().timeIntervalSince(self.lastHelperProbeTime) >= 15 {
                self.refreshHelperStatus(silent: true)
            }

            self.evaluateAndApplyFans(force: forceApply)
        }
    }

    private func ensureTelemetrySession() -> UInt64 {
        if let existing = telemetrySession { return existing }
        let session = FanTelemetryService.shared.beginSession()
        telemetrySession = session
        return session
    }

    public func refreshHelperStatus(silent: Bool = false) {
        guard config.enabled, isStarted else { return }
        let generation = sessionGeneration
        lastHelperProbeTime = Date()
        helperInstalled = FanHelperClient.shared.isInstalledOnDisk

        helperProbeTask?.cancel()
        helperProbeTask = Task { [weak self] in
            let pingResp = await FanHelperClient.shared.ping()
            guard let self,
                  !Task.isCancelled,
                  generation == self.sessionGeneration,
                  self.config.enabled,
                  self.isStarted
            else { return }

            guard let ping = pingResp, ping.ok else {
                self.helperRunning = false
                self.helperVersion = ""
                self.helperNeedsUpgrade = false
                self.helperCapabilities = FanHelperCapabilities()
                return
            }

            self.helperVersion = ping.version
            self.helperRunning = true
            let supported = FanHelperClient.isVersionSupported(ping.version)
            self.helperNeedsUpgrade = !supported

            if supported {
                let capResp = await FanHelperClient.shared.fetchFanCapabilities()
                guard !Task.isCancelled,
                      generation == self.sessionGeneration,
                      self.config.enabled,
                      self.isStarted
                else { return }
                if let capResp, capResp.ok, let caps = capResp.fanCapabilities {
                    self.helperCapabilities = caps
                    self.overheatProtectionActive = capResp.fanOverheatTriggered ?? false
                } else if let caps = ping.fanCapabilities {
                    self.helperCapabilities = caps
                }
            } else {
                self.helperCapabilities = FanHelperCapabilities()
            }

            if !silent {
                self.evaluateAndApplyFans(force: true)
            }
        }
    }

    /// Evaluates active rules against current sensor temperatures and sends SMC commands if needed.
    public func evaluateAndApplyFans(force: Bool) {
        let cfg = config
        guard cfg.enabled, isStarted else {
            computedTargetRPMs = [:]
            overheatProtectionActive = false
            return
        }
        let generation = sessionGeneration
        let fans = snapshot.fans
        guard !fans.isEmpty else {
            computedTargetRPMs = [:]
            return
        }

        // Compute desired target spec per fan
        var specs: [FanHelperTargetSpec] = []
        var newComputed: [Int: Int] = [:]
        var anyManual = false

        let cpuPeak = snapshot.cpuMaxCelsius ?? snapshot.cpuAverageCelsius
        let isOverheat = (cpuPeak ?? 0) >= Double(cfg.overheatFailsafeCelsius)

        for fan in fans {
            let spec = computeTargetSpec(for: fan, config: cfg, isOverheat: isOverheat)
            specs.append(spec)
            if spec.manual, let rpm = spec.targetRPM {
                anyManual = true
                newComputed[fan.index] = Int(rpm.rounded())
            }
        }

        computedTargetRPMs = newComputed
        if isOverheat && anyManual {
            overheatProtectionActive = true
        } else if !isOverheat {
            overheatProtectionActive = false
        }

        // If everything is Auto and we never took manual control, stay 100% read-only!
        if !anyManual && !hasEverAppliedManual {
            return
        }

        // If user wants manual control, helper v1.1.0+ must be running
        guard canWriteFanControl else {
            return
        }

        // Apply hysteresis / change detection so we don't spam SMC writes when unchanged
        let needsSend: Bool
        if force {
            needsSend = true
        } else if !anyManual && hasEverAppliedManual {
            needsSend = true
        } else {
            needsSend = specs.contains { spec in
                guard let prev = lastAppliedSpecs[spec.fanIndex] else { return true }
                if prev.manual != spec.manual { return true }
                if !spec.manual { return false }
                let delta = abs((spec.targetRPM ?? 0) - (prev.targetRPM ?? 0))
                // 40 RPM deadband prevents audible hunting on ±0.5°C fluctuations
                return delta >= 40.0
            }
        }

        guard needsSend else { return }

        let failsafe = cfg.overheatFailsafeCelsius
        applyTask?.cancel()
        applyTask = Task { [weak self] in
            guard let self else { return }
            let resp: FanHelperResponse?
            if anyManual {
                resp = await FanHelperClient.shared.applyFans(
                    targets: specs,
                    overheatFailsafeCelsius: failsafe
                )
            } else {
                resp = await FanHelperClient.shared.resetFans()
            }
            guard !Task.isCancelled,
                  generation == self.sessionGeneration,
                  self.config.enabled,
                  self.isStarted
            else { return }

            if let resp {
                if resp.fanOverheatTriggered == true {
                    self.overheatProtectionActive = true
                    self.errorMessage = resp.error ?? "检测到芯片温度过高，已自动恢复系统温控"
                    self.hasEverAppliedManual = false
                    self.lastAppliedSpecs.removeAll()
                } else if resp.ok {
                    self.overheatProtectionActive = false
                    if anyManual {
                        self.hasEverAppliedManual = true
                        for s in specs {
                            self.lastAppliedSpecs[s.fanIndex] = s
                        }
                    } else {
                        self.hasEverAppliedManual = false
                        self.lastAppliedSpecs.removeAll()
                    }
                } else if let err = resp.error {
                    self.errorMessage = "应用风扇控制失败：\(err)"
                }
            }
        }
    }

    private func computeTargetSpec(
        for fan: FanHardwareInfo,
        config cfg: FanControlConfig,
        isOverheat: Bool
    ) -> FanHelperTargetSpec {
        // Built-in Auto preset
        if cfg.activePresetID == FanPreset.builtinAutoID {
            return FanHelperTargetSpec(fanIndex: fan.index, manual: false)
        }

        // Built-in Full Blast preset
        if cfg.activePresetID == FanPreset.builtinFullBlastID {
            return FanHelperTargetSpec(fanIndex: fan.index, manual: true, targetRPM: fan.maxRPM)
        }

        let rule = cfg.rule(for: fan.index)
        switch rule.mode {
        case .auto:
            return FanHelperTargetSpec(fanIndex: fan.index, manual: false)

        case .constantRPM:
            // Safety: if critical overheat occurs while constant RPM is below 90% max, blast to maxRPM
            let clamped = min(max(Double(rule.constantRPM), fan.minRPM), fan.maxRPM)
            let safeRPM = isOverheat ? fan.maxRPM : clamped
            return FanHelperTargetSpec(fanIndex: fan.index, manual: true, targetRPM: safeRPM)

        case .sensorBased:
            // Look up chosen sensor; fallback to CPU average; fail-safe to Auto if unreadable
            guard let sensor = snapshot.sensor(for: rule.sensorID)
                ?? snapshot.sensor(for: FanRuleConfig.defaultSensorID)
            else {
                return FanHelperTargetSpec(fanIndex: fan.index, manual: false)
            }
            let rpm = Self.interpolateRPM(
                temperatureCelsius: sensor.celsius,
                rule: rule,
                minRPM: fan.minRPM,
                maxRPM: fan.maxRPM
            )
            let safeRPM = isOverheat ? fan.maxRPM : rpm
            return FanHelperTargetSpec(fanIndex: fan.index, manual: true, targetRPM: safeRPM)
        }
    }

    public nonisolated static func interpolateRPM(
        temperatureCelsius temp: Double,
        rule: FanRuleConfig,
        minRPM: Double,
        maxRPM: Double
    ) -> Double {
        FanCurveMath.evaluateRPM(
            temperatureCelsius: temp,
            points: rule.resolvedCurvePoints,
            style: rule.curveStyle,
            minRPM: minRPM,
            maxRPM: maxRPM
        )
    }

    public nonisolated static func interpolateRPM(
        temperatureCelsius temp: Double,
        points: [FanCurvePoint],
        style: FanCurveStyle = .smooth,
        minRPM: Double,
        maxRPM: Double
    ) -> Double {
        FanCurveMath.evaluateRPM(
            temperatureCelsius: temp,
            points: points,
            style: style,
            minRPM: minRPM,
            maxRPM: maxRPM
        )
    }

    public nonisolated static func interpolateRPM(
        temperatureCelsius temp: Double,
        startTemp: Double,
        maxTemp: Double,
        minRPM: Double,
        maxRPM: Double
    ) -> Double {
        let derived = FanCurveMath.derivePoints(startTempCelsius: startTemp, maxTempCelsius: maxTemp)
        return FanCurveMath.evaluateRPM(
            temperatureCelsius: temp,
            points: derived,
            style: .smooth,
            minRPM: minRPM,
            maxRPM: maxRPM
        )
    }

    // MARK: - User Actions & Preset Management

    public func applyAutoPreset() {
        guard config.enabled, isStarted else { return }
        var cfg = ConfigStore.shared.config.fanControl
        cfg.activePresetID = FanPreset.builtinAutoID
        for fan in snapshot.fans {
            cfg.setRule(FanRuleConfig(fanIndex: fan.index, mode: .auto))
        }
        ConfigStore.shared.config.fanControl = cfg
        errorMessage = nil
        feedbackMessage = "已切换为自动模式，风扇交由 macOS 系统控制。"
        evaluateAndApplyFans(force: true)
    }

    public func applyFullBlastPreset() {
        guard config.enabled, isStarted else { return }
        guard ensureHelperReadyForManualControl() else { return }
        var cfg = ConfigStore.shared.config.fanControl
        cfg.activePresetID = FanPreset.builtinFullBlastID
        for fan in snapshot.fans {
            cfg.setRule(FanRuleConfig(
                fanIndex: fan.index,
                mode: .constantRPM,
                constantRPM: fan.roundedMaxRPM
            ))
        }
        ConfigStore.shared.config.fanControl = cfg
        errorMessage = nil
        feedbackMessage = "已开启全速散热模式。"
        evaluateAndApplyFans(force: true)
    }

    public func applyPreset(_ preset: FanPreset) {
        guard config.enabled, isStarted else { return }
        let needsManual = preset.rules.contains { $0.mode != .auto }
        if needsManual && !ensureHelperReadyForManualControl() {
            return
        }
        var cfg = ConfigStore.shared.config.fanControl
        cfg.activePresetID = preset.id.uuidString

        let fanIndices = snapshot.fans.isEmpty ? [0] : snapshot.fans.map(\.index)
        for idx in fanIndices {
            if let matched = preset.rules.first(where: { $0.fanIndex == idx }) {
                cfg.setRule(matched)
            } else if let template = preset.rules.first {
                var cloned = template
                cloned.fanIndex = idx
                cfg.setRule(cloned)
            } else {
                cfg.setRule(FanRuleConfig(fanIndex: idx, mode: .auto))
            }
        }
        ConfigStore.shared.config.fanControl = cfg
        errorMessage = nil
        feedbackMessage = "已切换预设「\(preset.name)」。"
        evaluateAndApplyFans(force: true)
    }

    public func updateRule(_ rule: FanRuleConfig) {
        guard config.enabled, isStarted else { return }
        if rule.mode != .auto && !ensureHelperReadyForManualControl() {
            return
        }
        var cfg = ConfigStore.shared.config.fanControl
        cfg.setRule(rule)
        let anyManual = snapshot.fans.contains { cfg.rule(for: $0.index).mode != .auto }
        cfg.activePresetID = anyManual ? FanPreset.customActiveID : FanPreset.builtinAutoID
        ConfigStore.shared.config.fanControl = cfg
        errorMessage = nil
        evaluateAndApplyFans(force: true)
    }

    public func setFanToAuto(fanIndex: Int) {
        var rule = config.rule(for: fanIndex)
        rule.mode = .auto
        updateRule(rule)
    }

    public func saveCurrentAsPreset(name: String) {
        guard config.enabled, isStarted else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        var cfg = ConfigStore.shared.config.fanControl
        let fanIndices = snapshot.fans.isEmpty ? [0] : snapshot.fans.map(\.index)
        let rules: [FanRuleConfig] = fanIndices.map { idx in
            if cfg.activePresetID == FanPreset.builtinFullBlastID,
               let fan = snapshot.fans.first(where: { $0.index == idx }) {
                return FanRuleConfig(fanIndex: idx, mode: .constantRPM, constantRPM: fan.roundedMaxRPM)
            }
            return cfg.rule(for: idx)
        }
        let preset = FanPreset(name: trimmed, rules: rules)
        cfg.presets.append(preset)
        cfg.activePresetID = preset.id.uuidString
        ConfigStore.shared.config.fanControl = cfg
        feedbackMessage = "已保存预设「\(trimmed)」。"
    }

    public func deletePreset(id: UUID) {
        guard config.enabled, isStarted else { return }
        var cfg = ConfigStore.shared.config.fanControl
        cfg.presets.removeAll { $0.id == id }
        if cfg.activePresetID == id.uuidString {
            cfg.activePresetID = cfg.hasManualControlActive ? FanPreset.customActiveID : FanPreset.builtinAutoID
        }
        ConfigStore.shared.config.fanControl = cfg
    }

    public func renamePreset(id: UUID, newName: String) {
        guard config.enabled, isStarted else { return }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var cfg = ConfigStore.shared.config.fanControl
        if let idx = cfg.presets.firstIndex(where: { $0.id == id }) {
            cfg.presets[idx].name = trimmed
            ConfigStore.shared.config.fanControl = cfg
        }
    }

    public func overwritePresetWithCurrent(id: UUID) {
        guard config.enabled, isStarted else { return }
        var cfg = ConfigStore.shared.config.fanControl
        guard let idx = cfg.presets.firstIndex(where: { $0.id == id }) else { return }
        let fanIndices = snapshot.fans.isEmpty ? [0] : snapshot.fans.map(\.index)
        let rules: [FanRuleConfig] = fanIndices.map { fIdx in
            if cfg.activePresetID == FanPreset.builtinFullBlastID,
               let fan = snapshot.fans.first(where: { $0.index == fIdx }) {
                return FanRuleConfig(fanIndex: fIdx, mode: .constantRPM, constantRPM: fan.roundedMaxRPM)
            }
            return cfg.rule(for: fIdx)
        }
        cfg.presets[idx].rules = rules
        cfg.activePresetID = id.uuidString
        ConfigStore.shared.config.fanControl = cfg
        feedbackMessage = "已更新预设「\(cfg.presets[idx].name)」。"
    }

    private func ensureHelperReadyForManualControl() -> Bool {
        guard config.enabled, isStarted else { return false }
        if canWriteFanControl { return true }
        if helperNeedsUpgrade {
            errorMessage = "当前 SMC 控制插件为旧版本 (v\(helperVersion))，请点击下方「升级控制插件」至 v\(FanHelperClient.minimumSupportedVersion) 后再调节风扇转速。"
        } else if !helperRunning {
            errorMessage = "修改风扇转速需要先安装 SMC 控制插件（与充电限制共用同一个安全插件）。"
        } else if !helperCapabilities.canControlFans {
            errorMessage = "当前设备的 AppleSMC 未开放风扇写入接口，仅支持只读监控。"
        }
        return false
    }

    // MARK: - Helper Installation / Upgrade / Uninstall

    public func installOrUpgradeHelper() {
        guard config.enabled, isStarted else { return }
        guard !isBusyWithHelper else { return }
        let generation = sessionGeneration
        isBusyWithHelper = true
        errorMessage = nil
        feedbackMessage = nil

        let wasUpgrade = helperNeedsUpgrade || helperInstalled
        Task { [weak self] in
            let result = await FanHelperClient.shared.installOrUpgradeHelper()
            guard let self,
                  generation == self.sessionGeneration,
                  self.config.enabled,
                  self.isStarted
            else { return }
            switch result {
            case .success:
                try? await Task.sleep(nanoseconds: 650_000_000)
                guard generation == self.sessionGeneration,
                      self.config.enabled,
                      self.isStarted
                else { return }
                self.isBusyWithHelper = false
                self.refreshHelperStatus()
                self.feedbackMessage = wasUpgrade
                    ? "SMC 控制插件已成功升级至 v\(FanHelperClient.minimumSupportedVersion)，现在可以自定义调节风扇转速。"
                    : "SMC 控制插件安装成功！风扇温控与充电限制均已就绪。"
            case .failure(let err):
                self.isBusyWithHelper = false
                self.errorMessage = err.localizedDescription
            }
        }
    }

    public func uninstallHelper() {
        guard config.enabled, isStarted else { return }
        guard !isBusyWithHelper else { return }
        let generation = sessionGeneration
        isBusyWithHelper = true
        errorMessage = nil
        feedbackMessage = nil

        Task { [weak self] in
            let result = await FanHelperClient.shared.uninstallHelper()
            guard let self,
                  generation == self.sessionGeneration,
                  self.config.enabled,
                  self.isStarted
            else { return }
            self.isBusyWithHelper = false
            switch result {
            case .success:
                self.hasEverAppliedManual = false
                self.lastAppliedSpecs.removeAll()
                var cfg = ConfigStore.shared.config.fanControl
                cfg.activePresetID = FanPreset.builtinAutoID
                for fan in self.snapshot.fans {
                    cfg.setRule(FanRuleConfig(fanIndex: fan.index, mode: .auto))
                }
                ConfigStore.shared.config.fanControl = cfg
                self.refreshHelperStatus()
                self.feedbackMessage = "SMC 控制插件已卸载，所有风扇已恢复系统自动控制。"
            case .failure(let err):
                self.errorMessage = err.localizedDescription
            }
        }
    }

    // MARK: - Description Helpers

    public func ruleSummaryText(for fan: FanHardwareInfo) -> String {
        let cfg = config
        if cfg.activePresetID == FanPreset.builtinAutoID {
            return "自动（系统控制）"
        }
        if cfg.activePresetID == FanPreset.builtinFullBlastID {
            return "全速（\(fan.roundedMaxRPM) RPM）"
        }
        let rule = cfg.rule(for: fan.index)
        switch rule.mode {
        case .auto:
            return "自动（系统控制）"
        case .constantRPM:
            let clamped = min(max(rule.constantRPM, fan.roundedMinRPM), fan.roundedMaxRPM)
            return "恒定 \(clamped) RPM"
        case .sensorBased:
            let sensorName = snapshot.sensor(for: rule.sensorID)?.name ?? "CPU 平均温度"
            let bounds = FanCurveMath.summaryTempBounds(for: rule.resolvedCurvePoints)
            let startStr = cfg.temperatureUnit.format(bounds.startTemp)
            let maxStr = cfg.temperatureUnit.format(bounds.maxTemp)
            let styleTag = rule.curveStyle == .smooth ? "曲线" : "折线"
            return "基于 \(sensorName)（\(styleTag) \(startStr)–\(maxStr) · \(rule.resolvedCurvePoints.count)点）"
        }
    }

    private func installWorkspaceObservers() {
        removeWorkspaceObservers()
        let nc = NSWorkspace.shared.notificationCenter
        let launchObs = nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshConflictingApps()
            }
        }
        let termObs = nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshConflictingApps()
            }
        }
        workspaceObservers = [launchObs, termObs]
    }

    private func removeWorkspaceObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            nc.removeObserver(obs)
        }
        workspaceObservers.removeAll()
    }

    private func refreshConflictingApps() {
        guard config.enabled, isStarted else { return }
        let detected = Self.detectConflictingFanApps()
        if conflictingApps != detected {
            conflictingApps = detected
        }
    }

    private static func detectConflictingFanApps() -> [String] {
        let knownFanControlApps: [(bundleID: String, displayName: String)] = [
            ("com.crystalidea.macsfancontrol", "Macs Fan Control"),
            ("com.tunabellysoftware.tgpro", "TG Pro"),
            ("com.eidac.smcFanControl2", "smcFanControl"),
        ]
        let runningIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        return knownFanControlApps.compactMap { pair in
            runningIDs.contains(pair.bundleID) ? pair.displayName : nil
        }
    }
}
