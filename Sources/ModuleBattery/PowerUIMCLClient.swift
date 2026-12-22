import Foundation
import ObjectiveC

@objc private protocol PowerUISmartChargeClientObjC {
    func isMCLSupported() -> Bool
    func availableChargeLimitsWithError(_ error: NSErrorPointer) -> NSArray?
    func getMCLLimitWithError(_ error: NSErrorPointer) -> UInt8
    func setMCLLimit(_ limit: UInt8, error: NSErrorPointer) -> Bool
    func isMCLCurrentlyEnabled(_ error: NSErrorPointer) -> UInt64
    func enableMCL(_ error: NSErrorPointer) -> Bool
    func disableMCL(_ error: NSErrorPointer) -> Bool
    func temporarilyDisableMCL(_ error: NSErrorPointer) -> Bool
}

/// Safe, dynamic bridge to macOS 26.4+ / 27+ native Manual Charge Limit (PowerUI.framework).
/// Gracefully reports `isSupported == false` on older macOS releases where PowerUI MCL is unavailable.
public final class PowerUIMCLClient {
    public static let shared = PowerUIMCLClient()

    private let clientObject: AnyObject?
    public let isSupported: Bool
    public let availableLimits: [Int]

    private init() {
        guard dlopen("/System/Library/PrivateFrameworks/PowerUI.framework/PowerUI", RTLD_LAZY) != nil,
              let cls = NSClassFromString("PowerUISmartChargeClient") as? NSObject.Type
        else {
            self.clientObject = nil
            self.isSupported = false
            self.availableLimits = []
            return
        }

        let initSel = NSSelectorFromString("initWithClientName:")
        let allocSel = NSSelectorFromString("alloc")
        guard cls.responds(to: allocSel),
              cls.instancesRespond(to: initSel),
              class_getInstanceMethod(cls, initSel) != nil,
              let allocUnmanaged = cls.perform(allocSel),
              let imp = class_getMethodImplementation(cls, initSel)
        else {
            self.clientObject = nil
            self.isSupported = false
            self.availableLimits = []
            return
        }

        typealias InitFn = @convention(c) (Unmanaged<AnyObject>, Selector, NSString) -> Unmanaged<AnyObject>?
        let initFn = unsafeBitCast(imp, to: InitFn.self)
        guard let instance = initFn(allocUnmanaged, initSel, "com.ming.sabeeer.battery" as NSString)?.takeRetainedValue() else {
            self.clientObject = nil
            self.isSupported = false
            self.availableLimits = []
            return
        }

        self.clientObject = instance
        let proto = unsafeBitCast(instance, to: PowerUISmartChargeClientObjC.self)

        let supportsCheckSel = NSSelectorFromString("isMCLSupported")
        let supports = instance.responds(to: supportsCheckSel) && proto.isMCLSupported()
        self.isSupported = supports

        if supports && instance.responds(to: NSSelectorFromString("availableChargeLimitsWithError:")) {
            var err: NSError?
            if let arr = proto.availableChargeLimitsWithError(&err) as? [NSNumber] {
                self.availableLimits = arr.map(\.intValue).sorted()
            } else {
                self.availableLimits = [80, 85, 90, 95, 100]
            }
        } else {
            self.availableLimits = []
        }
    }

    private var proxy: PowerUISmartChargeClientObjC? {
        guard isSupported, let obj = clientObject else { return nil }
        return unsafeBitCast(obj, to: PowerUISmartChargeClientObjC.self)
    }

    public var minSupportedLimit: Int {
        availableLimits.filter { $0 < 100 }.min() ?? 80
    }

    /// Snaps a desired percentage (e.g. 82) to the closest supported native limit (e.g. 80/85/90/95/100).
    public func nearestSupportedLimit(for desired: Int) -> Int {
        guard !availableLimits.isEmpty else { return min(max(desired, 80), 100) }
        return availableLimits.min(by: { abs($0 - desired) < abs($1 - desired) }) ?? desired
    }

    public func currentMCLLimit() -> Int? {
        guard let obj = clientObject,
              let proxy,
              obj.responds(to: NSSelectorFromString("getMCLLimitWithError:"))
        else { return nil }
        var err: NSError?
        let val = Int(proxy.getMCLLimitWithError(&err))
        return err == nil ? val : nil
    }

    public func isMCLCurrentlyEnabled() -> Bool {
        guard let obj = clientObject,
              let proxy,
              obj.responds(to: NSSelectorFromString("isMCLCurrentlyEnabled:"))
        else { return false }
        var err: NSError?
        let state = proxy.isMCLCurrentlyEnabled(&err)
        return err == nil && state != 0
    }

    public func setMCLLimit(_ desiredPercent: Int) -> Result<Int, Error> {
        guard let obj = clientObject,
              let proxy,
              obj.responds(to: NSSelectorFromString("setMCLLimit:error:"))
        else {
            return .failure(NSError(domain: "PowerUIMCL", code: -1, userInfo: [NSLocalizedDescriptionKey: "当前系统不支持原生充电上限接口"]))
        }
        let target = nearestSupportedLimit(for: desiredPercent)
        let clamped = UInt8(min(max(target, 80), 100))

        // NOTE: setMCLLimit alone enables MCL and persists the requested limit.
        // Calling enableMCL() *after* setMCLLimit() resets the limit back to macOS's
        // default (80%), which leaves the Mac silently not charging at 80% while the
        // app believes the limit is e.g. 90%. Only enable first if needed, then set.
        func writeLimit() -> Error? {
            var err: NSError?
            let ok = proxy.setMCLLimit(clamped, error: &err)
            return ok ? nil : (err ?? NSError(domain: "PowerUIMCL", code: -2, userInfo: [NSLocalizedDescriptionKey: "设置系统充电上限失败"]))
        }

        if let error = writeLimit() {
            return .failure(error)
        }

        // Verify the OS actually kept the limit and that MCL is enabled; if not, try enable-then-set.
        let appliedLimit = currentMCLLimit()
        let appliedEnabled = isMCLCurrentlyEnabled()
        if appliedLimit != target || !appliedEnabled {
            if !appliedEnabled, obj.responds(to: NSSelectorFromString("enableMCL:")) {
                var enableErr: NSError?
                if !proxy.enableMCL(&enableErr) {
                    return .failure(enableErr ?? NSError(
                        domain: "PowerUIMCL",
                        code: -4,
                        userInfo: [NSLocalizedDescriptionKey: "已设置上限 \(target)%，但启用 macOS 原生充电限制失败"]
                    ))
                }
            }
            if let error = writeLimit() {
                return .failure(error)
            }
            let verifiedLimit = currentMCLLimit()
            let verifiedEnabled = isMCLCurrentlyEnabled()
            guard verifiedLimit == target, verifiedEnabled else {
                return .failure(NSError(
                    domain: "PowerUIMCL",
                    code: -5,
                    userInfo: [NSLocalizedDescriptionKey: "系统未接受充电上限 \(target)%（当前 \(verifiedLimit.map { "\($0)%" } ?? "未知")）"]
                ))
            }
        }
        return .success(target)
    }

    public func disableMCL() -> Result<Void, Error> {
        guard let obj = clientObject, let proxy else {
            return .failure(NSError(domain: "PowerUIMCL", code: -1, userInfo: [NSLocalizedDescriptionKey: "当前系统不支持原生充电上限接口"]))
        }
        if obj.responds(to: NSSelectorFromString("disableMCL:")) {
            var err: NSError?
            let ok = proxy.disableMCL(&err)
            if ok {
                return .success(())
            }
        }
        if obj.responds(to: NSSelectorFromString("setMCLLimit:error:")) {
            var err: NSError?
            let ok = proxy.setMCLLimit(100, error: &err)
            if ok {
                return .success(())
            }
            return .failure(err ?? NSError(domain: "PowerUIMCL", code: -3, userInfo: [NSLocalizedDescriptionKey: "关闭系统充电上限失败"]))
        }
        return .success(())
    }

    public func temporarilyDisableMCL() -> Result<Void, Error> {
        guard let obj = clientObject,
              let proxy,
              obj.responds(to: NSSelectorFromString("temporarilyDisableMCL:"))
        else {
            return disableMCL()
        }
        var err: NSError?
        let ok = proxy.temporarilyDisableMCL(&err)
        if ok {
            return .success(())
        }
        return disableMCL()
    }
}
