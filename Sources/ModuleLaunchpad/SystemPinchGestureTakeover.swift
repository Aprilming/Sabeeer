import Darwin
import Foundation

/// Temporarily disables macOS's system-wide multi-finger pinch gesture so it does not
/// compete with Sabeeer's own Launchpad pinch listener.
///
/// The live preference is backed by `MTTGestureBackEnd` inside Apple's private
/// `PreferencePanesSupport` framework (the same backend System Settings uses).
/// We load it dynamically so a missing class or framework simply degrades to a no-op.
/// The original value is persisted in UserDefaults and restored on stop/quit, including
/// recovery on the next launch after an unexpected termination.
@MainActor
final class SystemPinchGestureTakeover {
    static let shared = SystemPinchGestureTakeover()

    private enum Keys {
        static let active = "launchpad.systemPinchTakeover.active"
        static let originalValue = "launchpad.systemPinchTakeover.originalValue"
    }

    private static let frameworkPath = "/System/Library/PrivateFrameworks/PreferencePanesSupport.framework/Versions/A/PreferencePanesSupport"
    private static let backendClassName = "MTTGestureBackEnd"
    private static let pinchKey = "multiFingerPinch"
    private static let defaultOriginalValue = 2

    private let defaults = UserDefaults.standard
    private var frameworkHandle: UnsafeMutableRawPointer?
    private var didAttemptLoad = false

    var isAvailable: Bool {
        backendObject() != nil
    }

    var isActive: Bool {
        defaults.bool(forKey: Keys.active)
    }

    var originalValue: Int? {
        defaults.object(forKey: Keys.originalValue) as? Int
    }

    /// `true` disables the system pinch gesture and remembers its previous value;
    /// `false` restores the remembered value.
    func setActive(_ active: Bool) {
        guard active else {
            restoreIfNeeded()
            return
        }
        guard let backend = backendObject(),
              let current = readValue(from: backend) else { return }

        // Already disabled (including after recovering from a crash): keep the saved
        // original value instead of overwriting it with 0.
        if current == 0 {
            if originalValue == nil {
                defaults.set(Self.defaultOriginalValue, forKey: Keys.originalValue)
            }
            defaults.set(true, forKey: Keys.active)
            return
        }

        let wasActive = isActive
        defaults.set(current, forKey: Keys.originalValue)
        // Flush before touching the system preference so a crash cannot strand it disabled
        // without a remembered original value.
        defaults.synchronize()
        if writeValue(0, to: backend) {
            defaults.set(true, forKey: Keys.active)
        } else if !wasActive {
            defaults.removeObject(forKey: Keys.active)
            defaults.removeObject(forKey: Keys.originalValue)
        }
    }

    func restoreIfNeeded() {
        guard isActive, let backend = backendObject() else { return }
        let original = originalValue ?? Self.defaultOriginalValue
        if writeValue(original, to: backend) {
            defaults.removeObject(forKey: Keys.active)
            defaults.removeObject(forKey: Keys.originalValue)
        }
    }

    private func loadFrameworkIfNeeded() {
        guard !didAttemptLoad else { return }
        didAttemptLoad = true
        frameworkHandle = dlopen(Self.frameworkPath, RTLD_NOW)
    }

    private func backendObject() -> NSObject? {
        loadFrameworkIfNeeded()
        guard frameworkHandle != nil,
              let cls = NSClassFromString(Self.backendClassName) as AnyObject? else { return nil }
        guard let unmanaged = cls.perform(NSSelectorFromString("sharedInstance")) else { return nil }
        return unmanaged.takeUnretainedValue() as? NSObject
    }

    private func readValue(from backend: NSObject) -> Int? {
        guard backend.responds(to: NSSelectorFromString(Self.pinchKey)) else { return nil }
        return backend.value(forKey: Self.pinchKey) as? Int
    }

    @discardableResult
    private func writeValue(_ value: Int, to backend: NSObject) -> Bool {
        guard backend.responds(to: NSSelectorFromString("setMultiFingerPinch:")) else { return false }
        backend.setValue(value, forKey: Self.pinchKey)
        return readValue(from: backend) == value
    }
}
