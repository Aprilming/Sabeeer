import Foundation
import MacSaberShared
import ObjectiveC

/// Wraps macOS 27's `MenuBarClientCore.framework` (`MBAssessmentModeAssertion` +
/// `MBAssessmentModeConfiguration`) to natively control which third-party apps'
/// menu bar icons are visible — with zero spacer tricks and zero Liquid Glass pills.
@MainActor
public final class MenuBarVisibilityAssertion {
    public static let shared = MenuBarVisibilityAssertion()

    private let frameworkPath = "/System/Library/PrivateFrameworks/MenuBarClientCore.framework/MenuBarClientCore"
    private var isLoaded = false
    private var configClass: AnyClass?
    private var assertionClass: AnyClass?
    private var activeAssertion: AnyObject?
    private var lastAppliedBundleIDs: Set<String>?
    private var applyGeneration: UInt64 = 0

    private typealias AllocIMP = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>
    private typealias InitCfgIMP = @convention(c) (Unmanaged<AnyObject>, Selector, NSArray, NSArray) -> Unmanaged<AnyObject>
    private typealias ActivateIMP = @convention(c) (AnyObject, Selector, AnyObject, @escaping @convention(block) (NSError?) -> Void) -> Void
    private typealias InvalidateIMP = @convention(c) (AnyObject, Selector) -> Void

    private init() {
        loadIfAvailable()
    }

    public var isSupported: Bool {
        configClass != nil && assertionClass != nil
    }

    public var isActive: Bool {
        activeAssertion != nil
    }

    public var currentAllowedBundleIDs: Set<String>? {
        lastAppliedBundleIDs
    }

    private func loadIfAvailable() {
        guard !isLoaded else { return }
        isLoaded = true
        guard dlopen(frameworkPath, RTLD_NOW) != nil else { return }
        configClass = NSClassFromString("MBAssessmentModeConfiguration")
        assertionClass = NSClassFromString("MBAssessmentModeAssertion")
    }

    /// Hides all third-party menu bar icons except those in `allowedBundleIdentifiers`
    /// (plus Sabeeer itself and all standard macOS system menu bar items).
    public func apply(
        allowedBundleIdentifiers: [String],
        completion: ((Bool) -> Void)? = nil
    ) {
        guard let cfgCls = configClass, let assertCls = assertionClass else {
            completion?(false)
            return
        }

        var allowed = Set(allowedBundleIdentifiers.filter { !$0.isEmpty })
        allowed.insert(MacSaberConstants.appBundleID)

        if activeAssertion != nil && lastAppliedBundleIDs == allowed {
            completion?(true)
            return
        }

        let allocSel = NSSelectorFromString("alloc")
        let initCfgSel = NSSelectorFromString("initWithAllowedSystemItems:allowedBundleIdentifiers:")
        let activateSel = NSSelectorFromString("activateWithConfiguration:completionHandler:")

        guard let allocMethod = class_getClassMethod(cfgCls, allocSel),
              let initCfgMethod = class_getInstanceMethod(cfgCls, initCfgSel),
              let activateMethod = class_getInstanceMethod(assertCls, activateSel)
        else {
            completion?(false)
            return
        }

        let allocImp = unsafeBitCast(method_getImplementation(allocMethod), to: AllocIMP.self)
        let initCfgImp = unsafeBitCast(method_getImplementation(initCfgMethod), to: InitCfgIMP.self)
        let activateImp = unsafeBitCast(method_getImplementation(activateMethod), to: ActivateIMP.self)

        // Allow all standard macOS system menu bar items (Clock, Control Center, Wi-Fi, Bluetooth, etc.)
        let allSystemItems: NSArray = (0..<32).map { NSNumber(value: $0) } as NSArray
        let bundleIDsArray: NSArray = Array(allowed).sorted() as NSArray

        let rawAlloc = allocImp(cfgCls, allocSel)
        let cfg = initCfgImp(rawAlloc, initCfgSel, allSystemItems, bundleIDsArray).takeRetainedValue()

        // IMPORTANT: Invalidate any existing assertion BEFORE activating the replacement assertion.
        // On macOS 27, activating a new MBAssessmentModeAssertion while an older assertion is still
        // active causes MenuBarAgent to keep suppressing newly added bundle identifiers.
        if let prev = activeAssertion {
            invalidateObject(prev)
            activeAssertion = nil
        }

        applyGeneration &+= 1
        let generation = applyGeneration
        let newAssertion = (assertCls as! NSObject.Type).init()
        activeAssertion = newAssertion
        lastAppliedBundleIDs = allowed

        activateImp(newAssertion, activateSel, cfg) { [weak self] error in
            Task { @MainActor in
                guard let self else {
                    completion?(false)
                    return
                }
                if error != nil {
                    if self.applyGeneration == generation && self.activeAssertion === newAssertion {
                        self.activeAssertion = nil
                        self.lastAppliedBundleIDs = nil
                    }
                    completion?(false)
                    return
                }
                completion?(true)
            }
        }
    }

    @discardableResult
    public func applyAsync(allowedBundleIdentifiers: [String]) async -> Bool {
        await withCheckedContinuation { continuation in
            apply(allowedBundleIdentifiers: allowedBundleIdentifiers) { ok in
                continuation.resume(returning: ok)
            }
        }
    }

    /// Releases the visibility assertion so all menu bar icons return to normal.
    public func restoreAll() {
        applyGeneration &+= 1
        if let prev = activeAssertion {
            invalidateObject(prev)
            activeAssertion = nil
        }
        lastAppliedBundleIDs = nil
    }

    private func invalidateObject(_ obj: AnyObject) {
        guard let assertCls = assertionClass else { return }
        let invSel = NSSelectorFromString("invalidate")
        guard let invMethod = class_getInstanceMethod(assertCls, invSel) else { return }
        let invImp = unsafeBitCast(method_getImplementation(invMethod), to: InvalidateIMP.self)
        invImp(obj, invSel)
    }
}
