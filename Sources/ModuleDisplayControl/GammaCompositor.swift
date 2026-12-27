import CoreGraphics
import Foundation

/// Captured calibration Gamma table for one display, read back via
/// `CGGetDisplayTransferByTable` before the first software Gamma write.
public struct GammaTableSnapshot: Equatable {
    public let red: [CGGammaValue]
    public let green: [CGGammaValue]
    public let blue: [CGGammaValue]

    public init(red: [CGGammaValue], green: [CGGammaValue], blue: [CGGammaValue]) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public var sampleCount: Int { red.count }

    public var isValid: Bool {
        sampleCount >= 2 && green.count == sampleCount && blue.count == sampleCount
    }
}

/// Tracks which displays have had their Gamma tables modified and stores their
/// original calibration snapshots so only touched displays are restored.
public struct GammaCalibrationTracker: Equatable {
    private var originals: [CGDirectDisplayID: GammaTableSnapshot] = [:]

    public init() {}

    public var modifiedDisplayIDs: Set<CGDirectDisplayID> {
        Set(originals.keys)
    }

    public func original(for displayID: CGDirectDisplayID) -> GammaTableSnapshot? {
        originals[displayID]
    }

    /// Records the calibration snapshot the first time a display is modified.
    /// Later calls keep the earliest original snapshot.
    public mutating func recordIfNeeded(_ snapshot: GammaTableSnapshot, for displayID: CGDirectDisplayID) {
        if originals[displayID] == nil {
            originals[displayID] = snapshot
        }
    }

    public mutating func takeOriginal(for displayID: CGDirectDisplayID) -> GammaTableSnapshot? {
        originals.removeValue(forKey: displayID)
    }

    public mutating func takeAll() -> [CGDirectDisplayID: GammaTableSnapshot] {
        let all = originals
        originals.removeAll()
        return all
    }
}

/// Composes software brightness and contrast into a single CoreGraphics Gamma table.
/// Both controls are evaluated in one pass so brightness and contrast never overwrite
/// each other when written through `CGSetDisplayTransferByTable`.
public enum GammaCompositor {
    public static let defaultTableSize = 256
    /// Safety floor for software brightness so 0% never produces a completely black screen.
    public static let minimumBrightnessFactor: Double = 0.15
    /// Safety floor for software contrast so 0% never flattens the image to unreadable gray.
    public static let minimumContrastFactor: Double = 0.15

    public static func clampPercent(_ value: Double) -> Double {
        guard value.isFinite else { return 100 }
        return min(max(value, 0), 100)
    }

    public static func brightnessFactor(for percent: Double) -> Double {
        max(clampPercent(percent) / 100.0, minimumBrightnessFactor)
    }

    public static func contrastFactor(for percent: Double) -> Double {
        max(clampPercent(percent) / 100.0, minimumContrastFactor)
    }

    public static func isNeutral(brightnessPercent: Double, contrastPercent: Double) -> Bool {
        abs(clampPercent(brightnessPercent) - 100) < 0.001
            && abs(clampPercent(contrastPercent) - 100) < 0.001
    }

    /// Returns a 16-bit lookup table for the requested brightness/contrast percentages.
    /// - Brightness scales the output linearly (100% = neutral), clamped to
    ///   `minimumBrightnessFactor` so software dimming can never lock the screen black.
    /// - Contrast scales around the 0.5 midpoint (100% = neutral), clamped to
    ///   `minimumContrastFactor` so software contrast can never flatten the screen to gray.
    public static func makeTable(
        size: Int = defaultTableSize,
        brightnessPercent: Double,
        contrastPercent: Double
    ) -> [UInt16] {
        let count = max(size, 2)
        let brightness = brightnessFactor(for: brightnessPercent)
        let contrast = contrastFactor(for: contrastPercent)
        let denominator = Double(count - 1)

        var table = [UInt16](repeating: 0, count: count)
        for index in 0..<count {
            let input = Double(index) / denominator
            let contrasted = (input - 0.5) * contrast + 0.5
            let output = min(max(contrasted * brightness, 0.0), 1.0)
            table[index] = UInt16((output * 65535.0).rounded())
        }
        return table
    }

    public static func linearTable(size: Int = defaultTableSize) -> [UInt16] {
        makeTable(size: size, brightnessPercent: 100, contrastPercent: 100)
    }

    public static func gammaValues(from table: [UInt16]) -> [CGGammaValue] {
        table.map { CGGammaValue($0) / 65535.0 }
    }

    // MARK: - Calibration capture / restore

    /// Reads the display's current (calibrated) Gamma tables so they can be restored exactly.
    public static func capture(displayID: CGDirectDisplayID) -> GammaTableSnapshot? {
        var count: UInt32 = 0
        let probeError = CGGetDisplayTransferByTable(displayID, 0, nil, nil, nil, &count)
        if probeError == .success, count >= 2, count <= 65_536 {
            if let snapshot = capture(displayID: displayID, capacity: Int(count)) {
                return snapshot
            }
        }
        return capture(displayID: displayID, capacity: defaultTableSize)
    }

    private static func capture(displayID: CGDirectDisplayID, capacity: Int) -> GammaTableSnapshot? {
        guard capacity >= 2 else { return nil }
        var red = [CGGammaValue](repeating: 0, count: capacity)
        var green = [CGGammaValue](repeating: 0, count: capacity)
        var blue = [CGGammaValue](repeating: 0, count: capacity)
        var sampleCount: UInt32 = 0

        let error = red.withUnsafeMutableBufferPointer { redPointer in
            green.withUnsafeMutableBufferPointer { greenPointer in
                blue.withUnsafeMutableBufferPointer { bluePointer in
                    CGGetDisplayTransferByTable(
                        displayID,
                        UInt32(capacity),
                        redPointer.baseAddress,
                        greenPointer.baseAddress,
                        bluePointer.baseAddress,
                        &sampleCount
                    )
                }
            }
        }
        guard error == .success, sampleCount >= 2, sampleCount <= UInt32(capacity) else {
            return nil
        }
        let count = Int(sampleCount)
        return GammaTableSnapshot(
            red: Array(red.prefix(count)),
            green: Array(green.prefix(count)),
            blue: Array(blue.prefix(count))
        )
    }

    /// Writes a previously captured calibration table back to the display.
    @discardableResult
    public static func restore(displayID: CGDirectDisplayID, snapshot: GammaTableSnapshot) -> Bool {
        guard snapshot.isValid else { return false }
        let count = UInt32(snapshot.sampleCount)
        let error = snapshot.red.withUnsafeBufferPointer { redPointer in
            snapshot.green.withUnsafeBufferPointer { greenPointer in
                snapshot.blue.withUnsafeBufferPointer { bluePointer in
                    CGSetDisplayTransferByTable(
                        displayID,
                        count,
                        redPointer.baseAddress,
                        greenPointer.baseAddress,
                        bluePointer.baseAddress
                    )
                }
            }
        }
        return error == .success
    }

    @discardableResult
    public static func apply(
        displayID: CGDirectDisplayID,
        brightnessPercent: Double,
        contrastPercent: Double,
        tableSize: Int = defaultTableSize
    ) -> Bool {
        let values = gammaValues(
            from: makeTable(
                size: tableSize,
                brightnessPercent: brightnessPercent,
                contrastPercent: contrastPercent
            )
        )
        return setGamma(displayID: displayID, values: values)
    }

    private static func setGamma(displayID: CGDirectDisplayID, values: [CGGammaValue]) -> Bool {
        guard values.count >= 2 else { return false }
        let error = values.withUnsafeBufferPointer { buffer -> CGError in
            CGSetDisplayTransferByTable(
                displayID,
                UInt32(values.count),
                buffer.baseAddress,
                buffer.baseAddress,
                buffer.baseAddress
            )
        }
        return error == .success
    }
}
