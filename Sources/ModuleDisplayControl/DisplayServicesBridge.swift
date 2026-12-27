import CoreGraphics
import Foundation

/// Dynamically loads Apple's private `DisplayServices` brightness symbols so the
/// module compiles without private headers or an Xcode project.
public final class DisplayServicesBridge {
    public static let shared = DisplayServicesBridge()

    private typealias CanChangeBrightnessFn = @convention(c) (CGDirectDisplayID) -> Bool
    private typealias GetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Void
    private typealias SetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Void

    private let handle: UnsafeMutableRawPointer?
    private let canChangeFn: CanChangeBrightnessFn?
    private let getFn: GetBrightnessFn?
    private let setFn: SetBrightnessFn?

    public var isAvailable: Bool {
        canChangeFn != nil && getFn != nil && setFn != nil
    }

    private init() {
        let path = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
        let loaded = dlopen(path, RTLD_LAZY)
        self.handle = loaded
        if let loaded {
            self.canChangeFn = Self.load(loaded, "DisplayServicesCanChangeBrightness")
            self.getFn = Self.load(loaded, "DisplayServicesGetBrightness")
            self.setFn = Self.load(loaded, "DisplayServicesSetBrightness")
        } else {
            self.canChangeFn = nil
            self.getFn = nil
            self.setFn = nil
        }
    }

    deinit {
        if let handle {
            dlclose(handle)
        }
    }

    private static func load<T>(_ handle: UnsafeMutableRawPointer, _ name: String) -> T? {
        guard let symbol = dlsym(handle, name) else { return nil }
        return unsafeBitCast(symbol, to: T.self)
    }

    public func canChangeBrightness(_ displayID: CGDirectDisplayID) -> Bool {
        guard let canChangeFn else { return false }
        return canChangeFn(displayID)
    }

    public func getBrightness(_ displayID: CGDirectDisplayID) -> Float? {
        guard let getFn else { return nil }
        var value: Float = -1
        getFn(displayID, &value)
        guard value.isFinite, value >= 0, value <= 1.001 else { return nil }
        return min(max(value, 0), 1)
    }

    @discardableResult
    public func setBrightness(_ displayID: CGDirectDisplayID, value: Float) -> Bool {
        guard let setFn else { return false }
        let clamped = min(max(value, 0), 1)
        setFn(displayID, clamped)
        // Verify with a read-back when possible; some panels quantize to coarse steps.
        if let readBack = getBrightness(displayID) {
            return abs(readBack - clamped) <= 0.12
        }
        return true
    }
}
