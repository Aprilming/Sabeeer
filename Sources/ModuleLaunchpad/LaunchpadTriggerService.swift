import AppKit
import Darwin
import Foundation
import MacSaberShared
import os

// MARK: - MultitouchSupport C Structs (64-bit macOS layout, 96 bytes)

private struct MTPoint {
    var x: Float
    var y: Float
}

private struct MTVector {
    var pos: MTPoint
    var vel: MTPoint
}

private struct MTTouch {
    var frame: Int32
    var timestamp: Double
    var identifier: Int32
    var state: Int32
    var fingerID: Int32
    var handID: Int32
    var normalizedVector: MTVector
    var total: Float
    var field9: Float
    var angle: Float
    var majorAxis: Float
    var minorAxis: Float
    var absoluteVector: MTVector
    var field14: Int32
    var field15: Int32
    var density: Float
}

private typealias MTContactCallback = @convention(c) (
    UnsafeMutableRawPointer?,
    UnsafeMutableRawPointer?,
    Int32,
    Double,
    Int32
) -> Int32

private typealias MTDeviceCreateListFn = @convention(c) () -> Unmanaged<CFArray>?
private typealias MTRegisterCallbackFn = @convention(c) (UnsafeMutableRawPointer, MTContactCallback) -> Void
private typealias MTUnregisterCallbackFn = @convention(c) (UnsafeMutableRawPointer, MTContactCallback) -> Void
private typealias MTDeviceStartFn = @convention(c) (UnsafeMutableRawPointer, Int32) -> Void
private typealias MTDeviceStopFn = @convention(c) (UnsafeMutableRawPointer, Int32) -> Void

public enum LaunchpadPinchDirection: Sendable {
    case pinchIn
    case pinchOut
}

/// Thread-safe bridge receiving raw trackpad contact frames from Apple's MultitouchSupport.framework.
private final class MultitouchPinchBridge: @unchecked Sendable {
    static let shared = MultitouchPinchBridge()

    private var lock = os_unfair_lock()
    private var libHandle: UnsafeMutableRawPointer?
    private var createListFn: MTDeviceCreateListFn?
    private var registerFn: MTRegisterCallbackFn?
    private var unregisterFn: MTUnregisterCallbackFn?
    private var startFn: MTDeviceStartFn?
    private var stopFn: MTDeviceStopFn?

    private var activeDevices: [UnsafeMutableRawPointer] = []
    private var gestureMode: LaunchpadTrackpadGesture = .none
    private var onPinch: (@Sendable (LaunchpadPinchDirection) -> Void)?

    // Pinch stroke state
    private var strokeActive = false
    private var peakSpread: Float = 0
    private var minSpread: Float = 0
    private var firedInStroke = false
    private var lastTriggerTimestamp: Double = 0

    public private(set) var isFrameworkLoaded = false
    public private(set) var connectedDeviceCount = 0

    private init() {
        loadFrameworkIfNeeded()
    }

    private func loadFrameworkIfNeeded() {
        let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
        guard let handle = dlopen(path, RTLD_LAZY) else {
            isFrameworkLoaded = false
            return
        }
        libHandle = handle
        createListFn = dlsym(handle, "MTDeviceCreateList").map { unsafeBitCast($0, to: MTDeviceCreateListFn.self) }
        registerFn = dlsym(handle, "MTRegisterContactFrameCallback").map { unsafeBitCast($0, to: MTRegisterCallbackFn.self) }
        unregisterFn = dlsym(handle, "MTUnregisterContactFrameCallback").map { unsafeBitCast($0, to: MTUnregisterCallbackFn.self) }
        startFn = dlsym(handle, "MTDeviceStart").map { unsafeBitCast($0, to: MTDeviceStartFn.self) }
        stopFn = dlsym(handle, "MTDeviceStop").map { unsafeBitCast($0, to: MTDeviceStopFn.self) }

        isFrameworkLoaded = (createListFn != nil && registerFn != nil && unregisterFn != nil && startFn != nil && stopFn != nil)
    }

    func start(mode: LaunchpadTrackpadGesture, handler: @escaping @Sendable (LaunchpadPinchDirection) -> Void) {
        stop()
        guard mode != .none, isFrameworkLoaded, let createListFn, let registerFn, let startFn else {
            os_unfair_lock_lock(&lock)
            gestureMode = mode
            connectedDeviceCount = 0
            os_unfair_lock_unlock(&lock)
            return
        }

        os_unfair_lock_lock(&lock)
        gestureMode = mode
        onPinch = handler
        strokeActive = false
        firedInStroke = false
        os_unfair_lock_unlock(&lock)

        guard let cfList = createListFn()?.takeRetainedValue() else {
            os_unfair_lock_lock(&lock)
            connectedDeviceCount = 0
            os_unfair_lock_unlock(&lock)
            return
        }

        let count = CFArrayGetCount(cfList)
        var devices: [UnsafeMutableRawPointer] = []
        for idx in 0..<count {
            if let raw = CFArrayGetValueAtIndex(cfList, idx) {
                let dev = UnsafeMutableRawPointer(mutating: raw)
                // Retain the CFTypeRef device while registered
                _ = Unmanaged<AnyObject>.fromOpaque(dev).retain()
                registerFn(dev, multitouchContactCallback)
                startFn(dev, 0)
                devices.append(dev)
            }
        }

        os_unfair_lock_lock(&lock)
        activeDevices = devices
        connectedDeviceCount = devices.count
        os_unfair_lock_unlock(&lock)
    }

    func stop() {
        os_unfair_lock_lock(&lock)
        let devices = activeDevices
        activeDevices.removeAll()
        onPinch = nil
        strokeActive = false
        firedInStroke = false
        os_unfair_lock_unlock(&lock)

        guard let unregisterFn, let stopFn else { return }
        for dev in devices {
            unregisterFn(dev, multitouchContactCallback)
            stopFn(dev, 0)
            Unmanaged<AnyObject>.fromOpaque(dev).release()
        }
    }

    func handleFrame(rawTouches: UnsafeMutableRawPointer?, count: Int32, timestamp: Double) {
        guard let rawTouches, count > 0 else {
            os_unfair_lock_lock(&lock)
            strokeActive = false
            firedInStroke = false
            os_unfair_lock_unlock(&lock)
            return
        }
        let touches = rawTouches.assumingMemoryBound(to: MTTouch.self)

        // Collect active touching fingers (state == 4: Touching; also include state == 3 transitional hover-touch if needed)
        var xs: [Float] = []
        var ys: [Float] = []
        xs.reserveCapacity(Int(count))
        ys.reserveCapacity(Int(count))

        for i in 0..<Int(count) {
            let t = touches[i]
            if t.state == 4 {
                xs.append(t.normalizedVector.pos.x)
                ys.append(t.normalizedVector.pos.y)
            }
        }

        let activeCount = xs.count

        os_unfair_lock_lock(&lock)
        let mode = gestureMode
        let callback = onPinch

        let matchesFingerCount: Bool
        switch mode {
        case .none:
            matchesFingerCount = false
        case .fourFingerPinch:
            matchesFingerCount = (activeCount == 4)
        case .fiveFingerPinch:
            matchesFingerCount = (activeCount >= 5)
        case .fourOrFiveFingerPinch:
            matchesFingerCount = (activeCount >= 4)
        }

        guard matchesFingerCount else {
            if activeCount <= 2 {
                strokeActive = false
                firedInStroke = false
            }
            os_unfair_lock_unlock(&lock)
            return
        }

        // Compute mean Euclidean distance from finger centroid (normalized trackpad space 0...1)
        let n = Float(activeCount)
        var sumX: Float = 0
        var sumY: Float = 0
        for i in 0..<activeCount {
            sumX += xs[i]
            sumY += ys[i]
        }
        let cx = sumX / n
        let cy = sumY / n

        var distSum: Float = 0
        for i in 0..<activeCount {
            let dx = xs[i] - cx
            let dy = ys[i] - cy
            distSum += sqrtf(dx * dx + dy * dy)
        }
        let spread = distSum / n

        var triggeredDirection: LaunchpadPinchDirection?

        if !strokeActive {
            strokeActive = true
            peakSpread = spread
            minSpread = spread
            firedInStroke = false
        } else if !firedInStroke {
            if spread > peakSpread { peakSpread = spread }
            if spread < minSpread { minSpread = spread }

            let cooldownPassed = (timestamp - lastTriggerTimestamp) > 0.65 || (timestamp < lastTriggerTimestamp)
            if cooldownPassed {
                // Pinch-in: fingers move significantly closer together
                if peakSpread > 0.08 && spread < peakSpread * 0.72 && (peakSpread - spread) > 0.055 {
                    firedInStroke = true
                    lastTriggerTimestamp = timestamp
                    triggeredDirection = .pinchIn
                } else if minSpread > 0.04 && spread > minSpread * 1.35 && (spread - minSpread) > 0.055 {
                    // Pinch-out / spread: closes Launchpad when already open
                    firedInStroke = true
                    lastTriggerTimestamp = timestamp
                    triggeredDirection = .pinchOut
                }
            }
        }
        os_unfair_lock_unlock(&lock)

        if let dir = triggeredDirection, let callback {
            callback(dir)
        }
    }
}

private let multitouchContactCallback: MTContactCallback = { _, rawTouches, count, timestamp, _ in
    MultitouchPinchBridge.shared.handleFrame(rawTouches: rawTouches, count: count, timestamp: timestamp)
    return 0
}

// MARK: - LaunchpadTriggerService

@MainActor
public final class LaunchpadTriggerService {
    public var onPinchIn: (() -> Void)?
    public var onPinchOut: (() -> Void)?
    public var onHotCornerTrigger: (() -> Void)?

    private var currentHotCorner: LaunchpadHotCorner = .none
    private var currentGesture: LaunchpadTrackpadGesture = .none
    private var autoDisableSystemPinch = true
    private var isRunning = false

    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var wakeObserver: Any?
    private var screenParamsObserver: Any?
    private var cachedCornerPoints: [NSPoint] = []
    private var hotCornerDwellTimer: DispatchWorkItem?
    private var hotCornerArmed = true
    private var isInCorner = false

    public var isMultitouchFrameworkLoaded: Bool {
        MultitouchPinchBridge.shared.isFrameworkLoaded
    }

    public var connectedTrackpadCount: Int {
        MultitouchPinchBridge.shared.connectedDeviceCount
    }

    public var isSystemPinchTakeoverActive: Bool {
        SystemPinchGestureTakeover.shared.isActive
    }

    public var isSystemPinchTakeoverAvailable: Bool {
        SystemPinchGestureTakeover.shared.isAvailable
    }

    public init() {}

    public func start(
        hotCorner: LaunchpadHotCorner,
        gesture: LaunchpadTrackpadGesture,
        autoDisableSystemPinch: Bool = true
    ) {
        isRunning = true
        currentHotCorner = hotCorner
        currentGesture = gesture
        self.autoDisableSystemPinch = autoDisableSystemPinch
        configureHotCornerMonitor()
        configureMultitouchGesture()
        installWakeObserver()
    }

    public func update(
        hotCorner: LaunchpadHotCorner,
        gesture: LaunchpadTrackpadGesture,
        autoDisableSystemPinch: Bool
    ) {
        let cornerChanged = currentHotCorner != hotCorner
        let gestureChanged = currentGesture != gesture || self.autoDisableSystemPinch != autoDisableSystemPinch
        currentHotCorner = hotCorner
        currentGesture = gesture
        self.autoDisableSystemPinch = autoDisableSystemPinch
        guard isRunning else { return }
        if cornerChanged {
            configureHotCornerMonitor()
        }
        if gestureChanged {
            configureMultitouchGesture()
        }
    }

    public func stop() {
        isRunning = false
        teardownHotCornerMonitor()
        MultitouchPinchBridge.shared.stop()
        SystemPinchGestureTakeover.shared.setActive(false)
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }

    private func installWakeObserver() {
        guard wakeObserver == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.configureMultitouchGesture()
            }
        }
    }

    private func configureMultitouchGesture() {
        let shouldTakeOverSystemPinch = isRunning && currentGesture != .none && autoDisableSystemPinch
        SystemPinchGestureTakeover.shared.setActive(shouldTakeOverSystemPinch)

        guard isRunning, currentGesture != .none else {
            MultitouchPinchBridge.shared.stop()
            return
        }
        MultitouchPinchBridge.shared.start(mode: currentGesture) { [weak self] direction in
            DispatchQueue.main.async {
                guard let self else { return }
                switch direction {
                case .pinchIn:
                    self.onPinchIn?()
                case .pinchOut:
                    self.onPinchOut?()
                }
            }
        }
    }

    private func configureHotCornerMonitor() {
        teardownHotCornerMonitor()
        guard isRunning, currentHotCorner != .none else { return }

        rebuildCachedCornerPoints()
        screenParamsObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.rebuildCachedCornerPoints()
            }
        }

        // AppKit invokes global & local monitors on the main thread; avoid allocating a Swift Task per mouseMoved event.
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.evaluateHotCorner(at: NSEvent.mouseLocation)
            }
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] event in
            self?.evaluateHotCorner(at: NSEvent.mouseLocation)
            return event
        }
    }

    private func rebuildCachedCornerPoints() {
        guard currentHotCorner != .none else {
            cachedCornerPoints = []
            return
        }
        cachedCornerPoints = NSScreen.screens.map { cornerPoint(for: currentHotCorner, in: $0.frame) }
    }

    private func teardownHotCornerMonitor() {
        hotCornerDwellTimer?.cancel()
        hotCornerDwellTimer = nil
        isInCorner = false
        hotCornerArmed = true
        cachedCornerPoints = []
        if let screenParamsObserver {
            NotificationCenter.default.removeObserver(screenParamsObserver)
            self.screenParamsObserver = nil
        }
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
            self.localMouseMonitor = nil
        }
    }

    private func evaluateHotCorner(at point: NSPoint) {
        guard currentHotCorner != .none, !cachedCornerPoints.isEmpty else { return }

        let triggerThresholdSq: CGFloat = 25.0   // 5pt squared
        let rearmThresholdSq: CGFloat = 2304.0   // 48pt squared

        var matchedTrigger = false
        var nearAnyCorner = false

        for cornerPt in cachedCornerPoints {
            let dx = point.x - cornerPt.x
            let dy = point.y - cornerPt.y
            let distSq = dx * dx + dy * dy
            if distSq <= rearmThresholdSq {
                nearAnyCorner = true
                if distSq <= triggerThresholdSq {
                    matchedTrigger = true
                }
            }
        }

        if !nearAnyCorner {
            hotCornerArmed = true
        }

        if matchedTrigger {
            if !isInCorner && hotCornerArmed {
                isInCorner = true
                hotCornerDwellTimer?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.isInCorner, self.hotCornerArmed else { return }
                    self.hotCornerArmed = false
                    self.isInCorner = false
                    self.onHotCornerTrigger?()
                }
                hotCornerDwellTimer = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: work)
            }
        } else {
            isInCorner = false
            hotCornerDwellTimer?.cancel()
            hotCornerDwellTimer = nil
        }
    }

    private func cornerPoint(for corner: LaunchpadHotCorner, in rect: NSRect) -> NSPoint {
        switch corner {
        case .none:
            return .zero
        case .topLeft:
            return NSPoint(x: rect.minX, y: rect.maxY)
        case .topRight:
            return NSPoint(x: rect.maxX, y: rect.maxY)
        case .bottomLeft:
            return NSPoint(x: rect.minX, y: rect.minY)
        case .bottomRight:
            return NSPoint(x: rect.maxX, y: rect.minY)
        }
    }
}
