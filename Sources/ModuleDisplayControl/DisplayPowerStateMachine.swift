import AppKit
import Foundation
import MacSaberShared

/// Power management state machine for external displays controlled via VCP 0xD6.
public enum DisplayPowerState: String, Equatable {
    case awake
    case sleeping
    case sleepVerifyPolling
    case waking

    public var displayName: String {
        switch self {
        case .awake: return "awake（唤醒）"
        case .sleeping: return "sleeping（休眠）"
        case .sleepVerifyPolling: return "sleepVerifyPolling（息屏轮询）"
        case .waking: return "waking（唤醒恢复中）"
        }
    }
}

public typealias DisplayPowerPhase = DisplayPowerState

/// One recorded power state machine event for the diagnostics page.
public struct DisplayPowerEvent: Equatable, Identifiable {
    public let id: UUID
    public let timestamp: Date
    public let displayStableID: String?
    public let displayName: String?
    public let action: String
    public let result: String
    public let succeeded: Bool

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        displayStableID: String? = nil,
        displayName: String? = nil,
        action: String,
        result: String,
        succeeded: Bool = true
    ) {
        self.id = id
        self.timestamp = timestamp
        self.displayStableID = displayStableID
        self.displayName = displayName
        self.action = action
        self.result = result
        self.succeeded = succeeded
    }

    public var displayLabel: String {
        if let displayName, !displayName.isEmpty { return displayName }
        if let displayStableID, !displayStableID.isEmpty { return displayStableID }
        return "系统"
    }
}

/// Hardware operations required by `DisplayPowerStateMachine`. Callbacks may be invoked
/// synchronously (tests) or asynchronously on the main queue (real hardware service).
public protocol DisplayPowerHardware: AnyObject {
    func writePowerMode(_ mode: DDCPowerMode, to display: DisplayDescriptor, completion: @escaping (Bool) -> Void)
    func probePowerMode(of display: DisplayDescriptor, completion: @escaping (DDCFeatureProbeResult) -> Void)
    func probeInputSource(of display: DisplayDescriptor, completion: @escaping (DDCFeatureProbeResult) -> Void)
    func reprobeDisplay(_ display: DisplayDescriptor, completion: @escaping () -> Void)
    func restoreDisplayState(_ display: DisplayDescriptor, completion: @escaping () -> Void)
}

public protocol DisplayPowerCancellable: AnyObject {
    func cancel()
}

public protocol DisplayPowerScheduler: AnyObject {
    @discardableResult
    func schedule(after delay: TimeInterval, _ work: @escaping () -> Void) -> DisplayPowerCancellable
}

/// Main-queue scheduler backed by `DispatchWorkItem`.
public final class MainQueueDisplayPowerScheduler: DisplayPowerScheduler {
    private final class WorkItemCancellable: DisplayPowerCancellable {
        let item: DispatchWorkItem

        init(_ item: DispatchWorkItem) {
            self.item = item
        }

        func cancel() {
            item.cancel()
        }
    }

    public init() {}

    @discardableResult
    public func schedule(after delay: TimeInterval, _ work: @escaping () -> Void) -> DisplayPowerCancellable {
        var item: DispatchWorkItem?
        let workItem = DispatchWorkItem {
            guard item?.isCancelled != true else { return }
            work()
        }
        item = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + max(delay, 0), execute: workItem)
        return WorkItemCancellable(workItem)
    }
}

/// Pure, testable state machine:
/// awake -> sleeping -> sleepVerifyPolling -> waking -> awake.
public final class DisplayPowerStateMachine {
    public private(set) var state: DisplayPowerState = .awake
    public private(set) var poweredOffDisplays: [DisplayDescriptor] = []
    public private(set) var events: [DisplayPowerEvent] = []
    public private(set) var resendCounts: [String: Int] = [:]
    public private(set) var isPolling: Bool = false

    /// Alias for the current state.
    public var phase: DisplayPowerState { state }
    public var currentState: DisplayPowerState { state }
    public var poweredOffStableIDs: [String] { poweredOffDisplays.map(\.stableID) }
    public var resendCount: Int { resendCounts.values.reduce(0, +) }

    /// Tunable safeguards against a monitor that keeps waking its input scanner.
    public var maxResendCount: Int
    public var pollInterval: TimeInterval
    public var wakeSettleDelay: TimeInterval
    public var eventLogLimit: Int

    public var onStateChange: ((DisplayPowerState) -> Void)?
    public var onEventsChange: (([DisplayPowerEvent]) -> Void)?

    private let hardware: DisplayPowerHardware
    private let scheduler: DisplayPowerScheduler
    private let targetProvider: () -> [DisplayDescriptor]
    private let configProvider: () -> DisplayControlConfig
    private let now: () -> Date

    private var sessionGeneration = 0
    private var pollTimer: DisplayPowerCancellable?
    private var wakeTimer: DisplayPowerCancellable?
    private var pollInFlight = false
    private var activePollingIDs = Set<String>()
    private var observers: [NSObjectProtocol] = []
    private var observingCenter: NotificationCenter?
    private var isObserving = false

    public init(
        hardware: DisplayPowerHardware,
        scheduler: DisplayPowerScheduler,
        targetProvider: @escaping () -> [DisplayDescriptor],
        configProvider: @escaping () -> DisplayControlConfig,
        maxResendCount: Int = 6,
        pollInterval: TimeInterval = 5,
        wakeSettleDelay: TimeInterval = 0.5,
        eventLogLimit: Int = 50,
        now: @escaping () -> Date = Date.init,
        onStateChange: ((DisplayPowerState) -> Void)? = nil,
        onEventsChange: (([DisplayPowerEvent]) -> Void)? = nil
    ) {
        self.hardware = hardware
        self.scheduler = scheduler
        self.targetProvider = targetProvider
        self.configProvider = configProvider
        self.maxResendCount = maxResendCount
        self.pollInterval = pollInterval
        self.wakeSettleDelay = wakeSettleDelay
        self.eventLogLimit = max(eventLogLimit, 1)
        self.now = now
        self.onStateChange = onStateChange
        self.onEventsChange = onEventsChange
    }

    deinit {
        stopObserving()
    }

    // MARK: - System notification observation

    public func startObserving(notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        guard !isObserving else { return }
        isObserving = true
        observingCenter = notificationCenter
        let center = notificationCenter
        let names: [(Notification.Name, (DisplayPowerStateMachine) -> () -> Void)] = [
            (NSWorkspace.screensDidSleepNotification, { $0.handleScreensDidSleep }),
            (NSWorkspace.willSleepNotification, { $0.handleWillSleep }),
            (NSWorkspace.screensDidWakeNotification, { $0.handleScreensDidWake }),
            (NSWorkspace.didWakeNotification, { $0.handleDidWake }),
        ]
        for (name, handler) in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                handler(self)()
            }
            observers.append(token)
        }
    }

    public func stopObserving() {
        guard isObserving else { return }
        isObserving = false
        let center = observingCenter ?? NSWorkspace.shared.notificationCenter
        for token in observers {
            center.removeObserver(token)
        }
        observers.removeAll()
        observingCenter = nil
    }

    /// Fully stops the state machine: removes system notification observers, cancels all
    /// pending poll/wake timers, invalidates every in-flight async callback/recovery chain
    /// via a new session generation, and resets to a clean `awake` state.
    public func stop() {
        stopObserving()
        cancelTimers()
        // Invalidate all in-flight callbacks and recovery chains.
        _ = nextSessionGeneration()
        isPolling = false
        pollInFlight = false
        activePollingIDs.removeAll()
        poweredOffDisplays = []
        resendCounts = [:]
        transition(to: .awake)
        appendEvent(action: "stopped", result: "状态机已停止并重置为 awake")
    }

    // MARK: - Sleep / wake entry points

    public func handleScreensDidSleep() {
        handleSleep()
    }

    public func handleWillSleep() {
        handleSleep()
    }

    public func handleScreensDidWake() {
        handleWake()
    }

    public func handleDidWake() {
        handleWake()
    }

    /// Sends power-off (0xD6) to supported external displays immediately, then enters
    /// `sleeping` and optionally starts verify polling.
    public func handleSleep() {
        guard state == .awake else { return }
        let config = configProvider()
        let generation = nextSessionGeneration()
        transition(to: .sleeping)
        appendEvent(action: "sleepDetected", result: "检测到息屏/系统休眠")

        guard config.sleepPowerOffEnabled else {
            appendEvent(action: "powerOffSkipped", result: "休眠断电已关闭")
            return
        }

        let targets = targetProvider().filter { !$0.isBuiltin }
        guard !targets.isEmpty else {
            appendEvent(action: "powerOffSkipped", result: "无支持 0xD6 的外置显示器")
            return
        }

        let mode = DDCPowerMode(rawValue: config.sleepPowerOffMode.ddcValue) ?? .standby
        poweredOffDisplays = targets
        resendCounts = [:]
        activePollingIDs = Set(targets.map(\.stableID))

        for target in targets {
            hardware.writePowerMode(mode, to: target) { [weak self] success in
                guard let self, self.sessionGeneration == generation else { return }
                self.appendEvent(
                    display: target,
                    action: String(format: "sleepPowerOff(0x%02X)", mode.rawValue),
                    result: success ? "成功" : "失败",
                    succeeded: success
                )
                if !success {
                    self.poweredOffDisplays.removeAll { $0.stableID == target.stableID }
                    self.activePollingIDs.remove(target.stableID)
                }
            }
        }

        if config.sleepPollingEnabled, !poweredOffDisplays.isEmpty {
            beginPolling(generation: generation)
        }
    }

    /// Stops polling first, then wakes previously powered-off displays with 0xD6 = 0x01,
    /// waits a short settle delay, re-probes DDC capabilities and restores saved values.
    public func handleWake() {
        guard state != .awake, state != .waking else { return }
        let targets = poweredOffDisplays
        let wasPolling = isPolling || state == .sleepVerifyPolling

        cancelTimers()
        isPolling = false
        pollInFlight = false
        activePollingIDs.removeAll()

        let generation = nextSessionGeneration()
        if wasPolling {
            appendEvent(action: "pollingStopped", result: "唤醒前停止息屏轮询")
        }
        transition(to: .waking)
        appendEvent(action: "wakeDetected", result: "检测到屏幕/系统唤醒")

        guard !targets.isEmpty else {
            poweredOffDisplays = []
            resendCounts = [:]
            transition(to: .awake)
            appendEvent(action: "awake", result: "无需恢复已断电显示器")
            return
        }

        sendWakeWrites(to: targets, index: 0, generation: generation)
    }

    // MARK: - Polling

    private func beginPolling(generation: Int) {
        guard state == .sleeping, sessionGeneration == generation else { return }
        isPolling = true
        transition(to: .sleepVerifyPolling)
        appendEvent(
            action: "pollingStarted",
            result: String(format: "每 %.1fs 探测 0xD6，最多补发 %d 次", pollInterval, maxResendCount)
        )
        scheduleNextPoll(generation: generation)
    }

    private func scheduleNextPoll(generation: Int) {
        guard isPolling, state == .sleepVerifyPolling, sessionGeneration == generation else { return }
        pollTimer?.cancel()
        pollTimer = scheduler.schedule(after: pollInterval) { [weak self] in
            self?.pollTick(generation: generation)
        }
    }

    private func pollTick(generation: Int) {
        guard isPolling, state == .sleepVerifyPolling, sessionGeneration == generation, !pollInFlight else {
            return
        }
        pollTimer = nil
        let targets = poweredOffDisplays.filter { activePollingIDs.contains($0.stableID) }
        guard !targets.isEmpty else {
            stopPolling(reason: "无可继续验证的显示器", generation: generation)
            return
        }

        pollInFlight = true
        let config = configProvider()
        let offMode = DDCPowerMode(rawValue: config.sleepPowerOffMode.ddcValue) ?? .standby
        var remaining = targets.count
        for target in targets {
            verifyTarget(target, generation: generation, offMode: offMode) { [weak self] in
                remaining -= 1
                if remaining == 0 {
                    self?.finishPollTick(generation: generation)
                }
            }
        }
    }

    private func finishPollTick(generation: Int) {
        guard sessionGeneration == generation, state == .sleepVerifyPolling, isPolling else { return }
        pollInFlight = false
        let remainingTargets = poweredOffDisplays.filter { activePollingIDs.contains($0.stableID) }
        if remainingTargets.isEmpty {
            stopPolling(reason: "所有显示器已停止验证或通道不可用", generation: generation)
        } else {
            scheduleNextPoll(generation: generation)
        }
    }

    private func verifyTarget(
        _ target: DisplayDescriptor,
        generation: Int,
        offMode: DDCPowerMode,
        completion: @escaping () -> Void
    ) {
        hardware.probePowerMode(of: target) { [weak self] result in
            guard let self,
                  self.isPolling,
                  self.state == .sleepVerifyPolling,
                  self.sessionGeneration == generation
            else {
                completion()
                return
            }
            switch result.state {
            case .blocked:
                self.appendEvent(
                    display: target,
                    action: "verifyProbe",
                    result: "通道不可用：\(result.detail ?? "blocked")",
                    succeeded: false
                )
                self.deactivatePollingTarget(target.stableID)
                completion()
            case .unsupported:
                self.appendEvent(
                    display: target,
                    action: "verifyProbe",
                    result: "0xD6 unsupported，停止轮询该显示器",
                    succeeded: false
                )
                self.deactivatePollingTarget(target.stableID)
                completion()
            case .supported:
                let current = result.reading?.current
                if current == DDCPowerMode.on.rawValue {
                    self.appendEvent(
                        display: target,
                        action: "verifyProbe",
                        result: "检测到电源状态回到 On(0x01)，准备补发关屏",
                        succeeded: true
                    )
                    self.probeInputThenResend(
                        target,
                        generation: generation,
                        offMode: offMode,
                        completion: completion
                    )
                } else {
                    let label = current.flatMap { DDCPowerMode(rawValue: $0)?.displayName } ?? "未知"
                    self.appendEvent(
                        display: target,
                        action: "verifyProbe",
                        result: "仍为关屏状态（\(label)）",
                        succeeded: true
                    )
                    completion()
                }
            }
        }
    }

    private func probeInputThenResend(
        _ target: DisplayDescriptor,
        generation: Int,
        offMode: DDCPowerMode,
        completion: @escaping () -> Void
    ) {
        hardware.probeInputSource(of: target) { [weak self] inputResult in
            guard let self,
                  self.isPolling,
                  self.state == .sleepVerifyPolling,
                  self.sessionGeneration == generation
            else {
                completion()
                return
            }
            let detailSuffix = inputResult.detail.map { "：\($0)" } ?? ""
            self.appendEvent(
                display: target,
                action: "probeInputSource(0x60)",
                result: "\(inputResult.state.rawValue)\(detailSuffix)",
                succeeded: inputResult.state != .blocked
            )
            self.resendPowerOff(
                target,
                generation: generation,
                offMode: offMode,
                completion: completion
            )
        }
    }

    private func resendPowerOff(
        _ target: DisplayDescriptor,
        generation: Int,
        offMode: DDCPowerMode,
        completion: @escaping () -> Void
    ) {
        let stableID = target.stableID
        let count = resendCounts[stableID, default: 0]
        guard count < maxResendCount else {
            appendEvent(
                display: target,
                action: "resendPowerOff",
                result: "已达最大补发次数 \(maxResendCount)，停止轮询",
                succeeded: false
            )
            deactivatePollingTarget(stableID)
            completion()
            return
        }

        resendCounts[stableID] = count + 1
        hardware.writePowerMode(offMode, to: target) { [weak self] success in
            guard let self,
                  self.state == .sleepVerifyPolling,
                  self.sessionGeneration == generation
            else {
                completion()
                return
            }
            self.appendEvent(
                display: target,
                action: String(format: "resendPowerOff(0x%02X)", offMode.rawValue),
                result: success ? "成功（第 \(count + 1) 次）" : "失败",
                succeeded: success
            )
            if !success {
                self.deactivatePollingTarget(stableID)
            } else if count + 1 >= self.maxResendCount {
                self.appendEvent(
                    display: target,
                    action: "pollingLimitReached",
                    result: "已达最大补发次数 \(self.maxResendCount)，停止轮询",
                    succeeded: true
                )
                self.deactivatePollingTarget(stableID)
            }
            completion()
        }
    }

    private func deactivatePollingTarget(_ stableID: String) {
        activePollingIDs.remove(stableID)
    }

    private func stopPolling(reason: String, generation: Int? = nil) {
        if let generation, sessionGeneration != generation { return }
        pollTimer?.cancel()
        pollTimer = nil
        let wasPolling = isPolling || state == .sleepVerifyPolling
        isPolling = false
        pollInFlight = false
        activePollingIDs.removeAll()
        if state == .sleepVerifyPolling {
            transition(to: .sleeping)
        }
        if wasPolling {
            appendEvent(action: "pollingStopped", result: reason)
        }
    }

    // MARK: - Wake recovery sequence

    private func sendWakeWrites(to targets: [DisplayDescriptor], index: Int, generation: Int) {
        guard sessionGeneration == generation, state == .waking else { return }
        guard index < targets.count else {
            waitForWakeSettle(targets: targets, generation: generation)
            return
        }
        let target = targets[index]
        hardware.writePowerMode(.on, to: target) { [weak self] success in
            guard let self, self.sessionGeneration == generation, self.state == .waking else { return }
            self.appendEvent(
                display: target,
                action: "wakePowerOn(0x01)",
                result: success ? "成功" : "失败",
                succeeded: success
            )
            self.sendWakeWrites(to: targets, index: index + 1, generation: generation)
        }
    }

    private func waitForWakeSettle(targets: [DisplayDescriptor], generation: Int) {
        guard sessionGeneration == generation, state == .waking else { return }
        wakeTimer?.cancel()
        wakeTimer = scheduler.schedule(after: wakeSettleDelay) { [weak self] in
            guard let self, self.sessionGeneration == generation, self.state == .waking else { return }
            self.wakeTimer = nil
            self.appendEvent(
                action: "wakeSettle",
                result: String(format: "等待 %.2fs 让显示器稳定", self.wakeSettleDelay)
            )
            self.reprobeTargets(targets, index: 0, generation: generation)
        }
    }

    private func reprobeTargets(_ targets: [DisplayDescriptor], index: Int, generation: Int) {
        guard sessionGeneration == generation, state == .waking else { return }
        guard index < targets.count else {
            restoreTargets(targets, index: 0, generation: generation)
            return
        }
        let target = targets[index]
        hardware.reprobeDisplay(target) { [weak self] in
            guard let self, self.sessionGeneration == generation, self.state == .waking else { return }
            self.appendEvent(
                display: target,
                action: "reprobeDisplay",
                result: "重新探测显示器与 DDC 能力完成",
                succeeded: true
            )
            self.reprobeTargets(targets, index: index + 1, generation: generation)
        }
    }

    private func restoreTargets(_ targets: [DisplayDescriptor], index: Int, generation: Int) {
        guard sessionGeneration == generation, state == .waking else { return }
        guard index < targets.count else {
            poweredOffDisplays = []
            resendCounts = [:]
            activePollingIDs.removeAll()
            transition(to: .awake)
            appendEvent(action: "awake", result: "唤醒恢复完成")
            return
        }
        let target = targets[index]
        hardware.restoreDisplayState(target) { [weak self] in
            guard let self, self.sessionGeneration == generation, self.state == .waking else { return }
            self.appendEvent(
                display: target,
                action: "restoreDisplayState",
                result: "恢复保存的亮度/对比度或 Gamma",
                succeeded: true
            )
            self.restoreTargets(targets, index: index + 1, generation: generation)
        }
    }

    // MARK: - Helpers

    private func nextSessionGeneration() -> Int {
        sessionGeneration += 1
        return sessionGeneration
    }

    private func cancelTimers() {
        pollTimer?.cancel()
        pollTimer = nil
        wakeTimer?.cancel()
        wakeTimer = nil
    }

    private func transition(to newState: DisplayPowerState) {
        guard state != newState else { return }
        state = newState
        onStateChange?(newState)
    }

    private func appendEvent(
        display: DisplayDescriptor? = nil,
        action: String,
        result: String,
        succeeded: Bool = true
    ) {
        let event = DisplayPowerEvent(
            timestamp: now(),
            displayStableID: display?.stableID,
            displayName: display?.name,
            action: action,
            result: result,
            succeeded: succeeded
        )
        events.append(event)
        if events.count > eventLogLimit {
            events.removeFirst(events.count - eventLogLimit)
        }
        onEventsChange?(events)
    }
}
