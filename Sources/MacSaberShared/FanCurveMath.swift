import Foundation

/// A single control point on a temperature-to-fan-speed curve.
public struct FanCurvePoint: Codable, Equatable, Hashable, Sendable {
    public var temperatureCelsius: Double
    /// Normalized speed ratio in [0.0, 1.0], mapped onto [fan.minRPM, fan.maxRPM].
    public var speedRatio: Double

    public init(temperatureCelsius: Double, speedRatio: Double) {
        let finiteTemp = temperatureCelsius.isFinite ? temperatureCelsius : 50.0
        let finiteRatio = speedRatio.isFinite ? speedRatio : 0.0
        self.temperatureCelsius = min(
            max(finiteTemp, FanCurveMath.minTemperatureCelsius),
            FanCurveMath.maxTemperatureCelsius
        )
        self.speedRatio = min(max(finiteRatio, 0.0), 1.0)
    }
}

/// Interpolation style used both when drawing the curve and when computing target RPM.
public enum FanCurveStyle: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
    case smooth
    case linear

    public var displayName: String {
        switch self {
        case .smooth: return "平滑曲线"
        case .linear: return "直线折线"
        }
    }
}

/// Temperature snap / grid interval in degrees Celsius.
public enum FanCurveTempStep: Int, Codable, Equatable, Hashable, CaseIterable, Sendable {
    case five = 5
    case ten = 10

    public var displayName: String {
        "\(rawValue)°C"
    }

    public var celsiusValue: Double {
        Double(rawValue)
    }
}

/// Built-in curve shape templates for quick setup inside the curve editor.
public enum FanCurveTemplate: String, CaseIterable, Identifiable, Sendable {
    case quiet
    case balanced
    case performance

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .quiet: return "静音曲线"
        case .balanced: return "均衡曲线"
        case .performance: return "强效散热"
        }
    }

    public var symbolName: String {
        switch self {
        case .quiet: return "moon.fill"
        case .balanced: return "dial.medium"
        case .performance: return "flame.fill"
        }
    }

    /// Curved base anchor points (non-linear S/concave profiles) for the template.
    public var anchorPoints: [FanCurvePoint] {
        switch self {
        case .quiet:
            return [
                FanCurvePoint(temperatureCelsius: 50, speedRatio: 0.00),
                FanCurvePoint(temperatureCelsius: 60, speedRatio: 0.06),
                FanCurvePoint(temperatureCelsius: 70, speedRatio: 0.22),
                FanCurvePoint(temperatureCelsius: 80, speedRatio: 0.56),
                FanCurvePoint(temperatureCelsius: 90, speedRatio: 0.92),
                FanCurvePoint(temperatureCelsius: 95, speedRatio: 1.00),
            ]
        case .balanced:
            return [
                FanCurvePoint(temperatureCelsius: 40, speedRatio: 0.00),
                FanCurvePoint(temperatureCelsius: 50, speedRatio: 0.08),
                FanCurvePoint(temperatureCelsius: 60, speedRatio: 0.25),
                FanCurvePoint(temperatureCelsius: 70, speedRatio: 0.55),
                FanCurvePoint(temperatureCelsius: 80, speedRatio: 0.85),
                FanCurvePoint(temperatureCelsius: 90, speedRatio: 1.00),
            ]
        case .performance:
            return [
                FanCurvePoint(temperatureCelsius: 35, speedRatio: 0.00),
                FanCurvePoint(temperatureCelsius: 45, speedRatio: 0.20),
                FanCurvePoint(temperatureCelsius: 55, speedRatio: 0.48),
                FanCurvePoint(temperatureCelsius: 65, speedRatio: 0.78),
                FanCurvePoint(temperatureCelsius: 75, speedRatio: 1.00),
            ]
        }
    }

    /// Generates template points snapped cleanly to the requested temperature step.
    public func points(for step: FanCurveTempStep) -> [FanCurvePoint] {
        switch step {
        case .five:
            return anchorPoints
        case .ten:
            switch self {
            case .quiet:
                return [
                    FanCurvePoint(temperatureCelsius: 50, speedRatio: 0.00),
                    FanCurvePoint(temperatureCelsius: 60, speedRatio: 0.06),
                    FanCurvePoint(temperatureCelsius: 70, speedRatio: 0.22),
                    FanCurvePoint(temperatureCelsius: 80, speedRatio: 0.56),
                    FanCurvePoint(temperatureCelsius: 90, speedRatio: 0.92),
                    FanCurvePoint(temperatureCelsius: 100, speedRatio: 1.00),
                ]
            case .balanced:
                return anchorPoints
            case .performance:
                return [
                    FanCurvePoint(temperatureCelsius: 30, speedRatio: 0.00),
                    FanCurvePoint(temperatureCelsius: 40, speedRatio: 0.10),
                    FanCurvePoint(temperatureCelsius: 50, speedRatio: 0.34),
                    FanCurvePoint(temperatureCelsius: 60, speedRatio: 0.64),
                    FanCurvePoint(temperatureCelsius: 70, speedRatio: 0.90),
                    FanCurvePoint(temperatureCelsius: 80, speedRatio: 1.00),
                ]
            }
        }
    }
}

/// Cubic Bezier segment in (temperatureCelsius, speedRatio) data coordinates.
public struct FanCurveBezierSegment: Equatable, Sendable {
    public let start: FanCurvePoint
    public let control1Temp: Double
    public let control1Ratio: Double
    public let control2Temp: Double
    public let control2Ratio: Double
    public let end: FanCurvePoint

    public init(
        start: FanCurvePoint,
        control1Temp: Double,
        control1Ratio: Double,
        control2Temp: Double,
        control2Ratio: Double,
        end: FanCurvePoint
    ) {
        self.start = start
        self.control1Temp = control1Temp
        self.control1Ratio = control1Ratio
        self.control2Temp = control2Temp
        self.control2Ratio = control2Ratio
        self.end = end
    }
}

/// Pure mathematical helpers for monotone cubic Hermite (PCHIP) fan curves,
/// snapping, grid resampling, and interactive dragging.
public enum FanCurveMath {
    public static let minTemperatureCelsius: Double = 20.0
    public static let maxTemperatureCelsius: Double = 100.0
    public static let defaultGridMinCelsius: Double = 30.0
    public static let defaultGridMaxCelsius: Double = 100.0
    public static let minimumPointSpacingCelsius: Double = 5.0

    /// Sorts, clamps, deduplicates near-identical temperatures, and enforces non-decreasing monotonicity.
    public static func normalize(_ rawPoints: [FanCurvePoint]) -> [FanCurvePoint] {
        guard !rawPoints.isEmpty else { return [] }
        let sorted = rawPoints
            .map { FanCurvePoint(temperatureCelsius: $0.temperatureCelsius, speedRatio: $0.speedRatio) }
            .sorted { lhs, rhs in
                if abs(lhs.temperatureCelsius - rhs.temperatureCelsius) < 0.001 {
                    return lhs.speedRatio < rhs.speedRatio
                }
                return lhs.temperatureCelsius < rhs.temperatureCelsius
            }

        var merged: [FanCurvePoint] = []
        merged.reserveCapacity(sorted.count)
        for pt in sorted {
            if let last = merged.last, abs(pt.temperatureCelsius - last.temperatureCelsius) < 0.5 {
                // Keep the higher fan speed when two points collapse to the same temperature
                merged[merged.count - 1].speedRatio = max(last.speedRatio, pt.speedRatio)
            } else {
                merged.append(pt)
            }
        }

        // Enforce non-decreasing fan speed with rising temperature (hardware safety + clean PCHIP)
        var runningMax = 0.0
        for i in merged.indices {
            runningMax = max(runningMax, merged[i].speedRatio)
            merged[i].speedRatio = min(max(runningMax, 0.0), 1.0)
        }
        return merged
    }

    /// Generates a smooth S-curve set of control points from legacy (startTemp, maxTemp) thresholds.
    public static func derivePoints(
        startTempCelsius: Double,
        maxTempCelsius: Double,
        step: FanCurveTempStep = .ten
    ) -> [FanCurvePoint] {
        let start = min(max(startTempCelsius, minTemperatureCelsius), maxTemperatureCelsius - minimumPointSpacingCelsius)
        let end = min(max(maxTempCelsius, start + minimumPointSpacingCelsius), maxTemperatureCelsius)
        let span = max(end - start, 1.0)

        var temps: [Double] = [start]
        let stepVal = step.celsiusValue
        var cursor = (floor(start / stepVal) + 1.0) * stepVal
        while cursor < end {
            if cursor - start >= minimumPointSpacingCelsius && end - cursor >= minimumPointSpacingCelsius {
                temps.append(cursor)
            }
            cursor += stepVal
        }
        temps.append(end)

        let points = temps.map { temp -> FanCurvePoint in
            let t = min(max((temp - start) / span, 0.0), 1.0)
            // Gentle smoothstep S-curve so upgraded rules already curve naturally
            let eased = t * t * (3.0 - 2.0 * t)
            let rounded = (eased * 100.0).rounded() / 100.0
            return FanCurvePoint(temperatureCelsius: temp, speedRatio: rounded)
        }
        return normalize(points)
    }

    /// Computes Fritsch-Carlson / Fritsch-Butland PCHIP tangents with zero endpoint slopes
    /// so the curve smoothly joins the horizontal low-temp and high-temp plateaus with zero overshoot.
    public static func pchipTangents(for points: [FanCurvePoint]) -> [Double] {
        let n = points.count
        guard n >= 2 else { return Array(repeating: 0.0, count: n) }

        var h = [Double](repeating: 0.0, count: n - 1)
        var delta = [Double](repeating: 0.0, count: n - 1)
        for k in 0..<(n - 1) {
            h[k] = max(points[k + 1].temperatureCelsius - points[k].temperatureCelsius, 0.0001)
            delta[k] = (points[k + 1].speedRatio - points[k].speedRatio) / h[k]
        }

        var tangents = [Double](repeating: 0.0, count: n)
        // Endpoint tangents are 0.0 to match the constant flat plateaus outside [x_0, x_{n-1}]
        tangents[0] = 0.0
        tangents[n - 1] = 0.0

        if n > 2 {
            for k in 1..<(n - 1) {
                let dPrev = delta[k - 1]
                let dNext = delta[k]
                if dPrev <= 0.0 || dNext <= 0.0 {
                    tangents[k] = 0.0
                } else {
                    let w1 = 2.0 * h[k] + h[k - 1]
                    let w2 = h[k] + 2.0 * h[k - 1]
                    tangents[k] = (w1 + w2) / (w1 / dPrev + w2 / dNext)
                }
            }
        }

        return tangents
    }

    /// Returns exact cubic Bezier segments equivalent to the PCHIP spline for crisp vector rendering.
    public static func smoothBezierSegments(for rawPoints: [FanCurvePoint]) -> [FanCurveBezierSegment] {
        let points = normalize(rawPoints)
        guard points.count >= 2 else { return [] }
        let m = pchipTangents(for: points)

        var segments: [FanCurveBezierSegment] = []
        segments.reserveCapacity(points.count - 1)
        for k in 0..<(points.count - 1) {
            let p0 = points[k]
            let p1 = points[k + 1]
            let h = p1.temperatureCelsius - p0.temperatureCelsius
            let third = h / 3.0
            let c1Ratio = min(max(p0.speedRatio + m[k] * third, 0.0), 1.0)
            let c2Ratio = min(max(p1.speedRatio - m[k + 1] * third, 0.0), 1.0)
            segments.append(FanCurveBezierSegment(
                start: p0,
                control1Temp: p0.temperatureCelsius + third,
                control1Ratio: c1Ratio,
                control2Temp: p1.temperatureCelsius - third,
                control2Ratio: c2Ratio,
                end: p1
            ))
        }
        return segments
    }

    /// Evaluates normalized speed ratio in [0.0, 1.0] at `temperatureCelsius`.
    public static func evaluateSpeedRatio(
        at temperatureCelsius: Double,
        points rawPoints: [FanCurvePoint],
        style: FanCurveStyle = .smooth
    ) -> Double {
        let points = normalize(rawPoints)
        guard let first = points.first else { return 0.0 }
        guard let last = points.last, points.count >= 2 else { return first.speedRatio }

        if temperatureCelsius <= first.temperatureCelsius {
            return first.speedRatio
        }
        if temperatureCelsius >= last.temperatureCelsius {
            return last.speedRatio
        }

        // Locate segment k with points[k].temp <= temperatureCelsius <= points[k+1].temp
        var segIndex = points.count - 2
        for k in 0..<(points.count - 1) {
            if temperatureCelsius <= points[k + 1].temperatureCelsius {
                segIndex = k
                break
            }
        }

        let p0 = points[segIndex]
        let p1 = points[segIndex + 1]
        let h = max(p1.temperatureCelsius - p0.temperatureCelsius, 0.0001)
        let t = min(max((temperatureCelsius - p0.temperatureCelsius) / h, 0.0), 1.0)

        switch style {
        case .linear:
            let y = p0.speedRatio + t * (p1.speedRatio - p0.speedRatio)
            return min(max(y, 0.0), 1.0)

        case .smooth:
            let tangents = pchipTangents(for: points)
            let m0 = tangents[segIndex]
            let m1 = tangents[segIndex + 1]
            let t2 = t * t
            let t3 = t2 * t
            let h00 = 2.0 * t3 - 3.0 * t2 + 1.0
            let h10 = t3 - 2.0 * t2 + t
            let h01 = -2.0 * t3 + 3.0 * t2
            let h11 = t3 - t2
            let y = h00 * p0.speedRatio + h10 * h * m0 + h01 * p1.speedRatio + h11 * h * m1
            let lo = min(p0.speedRatio, p1.speedRatio)
            let hi = max(p0.speedRatio, p1.speedRatio)
            return min(max(y, lo), hi)
        }
    }

    /// Evaluates target RPM (quantized to clean 25 RPM steps and clamped to hardware min/max).
    public static func evaluateRPM(
        temperatureCelsius: Double,
        points: [FanCurvePoint],
        style: FanCurveStyle = .smooth,
        minRPM: Double,
        maxRPM: Double
    ) -> Double {
        let ratio = evaluateSpeedRatio(at: temperatureCelsius, points: points, style: style)
        let span = max(maxRPM - minRPM, 0.0)
        if ratio <= 0.0001 { return minRPM }
        if ratio >= 0.9999 { return maxRPM }
        let raw = minRPM + ratio * span
        let stepped = (raw / 25.0).rounded() * 25.0
        return min(max(stepped, minRPM), maxRPM)
    }

    /// Resamples the current curve onto an evenly spaced 5°C or 10°C grid so every temperature tick has a draggable handle.
    public static func resampleOnGrid(
        points rawPoints: [FanCurvePoint],
        style: FanCurveStyle = .smooth,
        step: FanCurveTempStep,
        minTemp: Double = defaultGridMinCelsius,
        maxTemp: Double = defaultGridMaxCelsius
    ) -> [FanCurvePoint] {
        let normalized = normalize(rawPoints)
        let stepVal = step.celsiusValue
        let start = max(minTemperatureCelsius, (minTemp / stepVal).rounded() * stepVal)
        let end = min(maxTemperatureCelsius, (maxTemp / stepVal).rounded() * stepVal)

        var result: [FanCurvePoint] = []
        var temp = start
        while temp <= end + 0.001 {
            let ratio = evaluateSpeedRatio(at: temp, points: normalized, style: style)
            let quantized = (ratio * 100.0).rounded() / 100.0
            result.append(FanCurvePoint(temperatureCelsius: temp, speedRatio: quantized))
            temp += stepVal
        }
        return normalize(result)
    }

    /// Snaps a dragged control point's temperature to `step` without crossing neighbors,
    /// snaps ratio to 1% with magnetic 0%/100% edges, and softly pushes neighbors to maintain monotonicity.
    public static func applyDrag(
        to originalPoints: [FanCurvePoint],
        index: Int,
        targetTempCelsius: Double,
        targetSpeedRatio: Double,
        step: FanCurveTempStep
    ) -> [FanCurvePoint] {
        guard originalPoints.indices.contains(index) else { return originalPoints }
        var updated = originalPoints
        let stepVal = step.celsiusValue

        // Horizontal snap constrained between adjacent nodes (minimum 5°C spacing)
        let lowerBound = index > 0
            ? originalPoints[index - 1].temperatureCelsius + minimumPointSpacingCelsius
            : minTemperatureCelsius
        let upperBound = index < originalPoints.count - 1
            ? originalPoints[index + 1].temperatureCelsius - minimumPointSpacingCelsius
            : maxTemperatureCelsius

        let snappedTemp: Double
        if lowerBound <= upperBound + 0.001 {
            let minValid = ceil((lowerBound - 0.001) / stepVal) * stepVal
            let maxValid = floor((upperBound + 0.001) / stepVal) * stepVal
            if minValid <= maxValid + 0.001 {
                let rawSnapped = (targetTempCelsius / stepVal).rounded() * stepVal
                snappedTemp = min(max(rawSnapped, minValid), maxValid)
            } else {
                snappedTemp = originalPoints[index].temperatureCelsius
            }
        } else {
            snappedTemp = originalPoints[index].temperatureCelsius
        }

        // Vertical snap to 1% with magnetic 0% and 100% endpoints
        let clampedRatio = snapSpeedRatio(targetSpeedRatio)

        updated[index] = FanCurvePoint(temperatureCelsius: snappedTemp, speedRatio: clampedRatio)
        enforceSoftMonotonicity(on: &updated, pivotIndex: index)
        return updated
    }

    /// Updates ONLY the vertical speed ratio of `originalPoints[index]` without ever snapping or altering its temperature.
    public static func updateSpeedRatio(
        in originalPoints: [FanCurvePoint],
        index: Int,
        targetSpeedRatio: Double
    ) -> [FanCurvePoint] {
        guard originalPoints.indices.contains(index) else { return originalPoints }
        var updated = originalPoints
        let clampedRatio = snapSpeedRatio(targetSpeedRatio)
        updated[index].speedRatio = clampedRatio
        enforceSoftMonotonicity(on: &updated, pivotIndex: index)
        return updated
    }

    /// Updates ONLY the horizontal temperature of `originalPoints[index]` (snapped to `step` without crossing neighbors)
    /// without altering any point's speed ratio.
    public static func updateTemperature(
        in originalPoints: [FanCurvePoint],
        index: Int,
        targetTempCelsius: Double,
        step: FanCurveTempStep
    ) -> [FanCurvePoint] {
        guard originalPoints.indices.contains(index) else { return originalPoints }
        var updated = originalPoints
        let stepVal = step.celsiusValue
        let lowerBound = index > 0
            ? originalPoints[index - 1].temperatureCelsius + minimumPointSpacingCelsius
            : minTemperatureCelsius
        let upperBound = index < originalPoints.count - 1
            ? originalPoints[index + 1].temperatureCelsius - minimumPointSpacingCelsius
            : maxTemperatureCelsius

        guard lowerBound <= upperBound + 0.001 else { return originalPoints }
        let minValid = ceil((lowerBound - 0.001) / stepVal) * stepVal
        let maxValid = floor((upperBound + 0.001) / stepVal) * stepVal
        guard minValid <= maxValid + 0.001 else { return originalPoints }

        let rawSnapped = (targetTempCelsius / stepVal).rounded() * stepVal
        let snappedTemp = min(max(rawSnapped, minValid), maxValid)
        updated[index].temperatureCelsius = snappedTemp
        return updated
    }

    /// Inserts a new control point snapped to `step` (or selects an existing point within <5°C),
    /// returning the updated monotonic points, the active index, and the clean pre-push base points
    /// so continuing to drag in the same gesture preserves neighbor spring-back.
    public static func prepareInsertionOrSelection(
        in points: [FanCurvePoint],
        atTempCelsius rawTemp: Double,
        speedRatio rawRatio: Double,
        step: FanCurveTempStep
    ) -> (points: [FanCurvePoint], dragBasePoints: [FanCurvePoint], selectedIndex: Int) {
        let stepVal = step.celsiusValue
        let snappedTemp = min(
            max((rawTemp / stepVal).rounded() * stepVal, minTemperatureCelsius),
            maxTemperatureCelsius
        )
        let ratio = snapSpeedRatio(rawRatio)

        // If a point already exists within < 5°C of snappedTemp, select and update its speed without moving its X
        if let existingIdx = points.firstIndex(where: { abs($0.temperatureCelsius - snappedTemp) < minimumPointSpacingCelsius - 0.01 }) {
            let next = updateSpeedRatio(in: points, index: existingIdx, targetSpeedRatio: ratio)
            return (next, points, existingIdx)
        }

        var baseWithInserted = points
        let insertIdx = baseWithInserted.firstIndex(where: { $0.temperatureCelsius > snappedTemp }) ?? baseWithInserted.count
        baseWithInserted.insert(FanCurvePoint(temperatureCelsius: snappedTemp, speedRatio: ratio), at: insertIdx)

        var pushed = baseWithInserted
        enforceSoftMonotonicity(on: &pushed, pivotIndex: insertIdx)
        return (pushed, baseWithInserted, insertIdx)
    }

    /// Convenience wrapper returning only the updated points and selected index.
    public static func insertOrSelectPoint(
        in points: [FanCurvePoint],
        atTempCelsius rawTemp: Double,
        speedRatio rawRatio: Double,
        step: FanCurveTempStep
    ) -> (points: [FanCurvePoint], selectedIndex: Int) {
        let res = prepareInsertionOrSelection(in: points, atTempCelsius: rawTemp, speedRatio: rawRatio, step: step)
        return (res.points, res.selectedIndex)
    }

    private static func snapSpeedRatio(_ rawRatio: Double) -> Double {
        let finite = rawRatio.isFinite ? rawRatio : 0.0
        let clamped = min(max(finite, 0.0), 1.0)
        if clamped < 0.015 { return 0.0 }
        if clamped > 0.985 { return 1.0 }
        return (clamped * 100.0).rounded() / 100.0
    }

    private static func enforceSoftMonotonicity(on points: inout [FanCurvePoint], pivotIndex: Int) {
        guard points.indices.contains(pivotIndex) else { return }
        let pivotRatio = points[pivotIndex].speedRatio
        if pivotIndex > 0 {
            for j in stride(from: pivotIndex - 1, through: 0, by: -1) {
                if points[j].speedRatio > pivotRatio {
                    points[j].speedRatio = pivotRatio
                }
            }
        }
        if pivotIndex < points.count - 1 {
            for j in (pivotIndex + 1)..<points.count {
                if points[j].speedRatio < pivotRatio {
                    points[j].speedRatio = pivotRatio
                }
            }
        }
    }

    /// Derives representative (startTemp, maxTemp) summary bounds from a set of curve points.
    public static func summaryTempBounds(for rawPoints: [FanCurvePoint]) -> (startTemp: Double, maxTemp: Double) {
        let points = normalize(rawPoints)
        guard let first = points.first, let last = points.last else {
            return (50.0, 80.0)
        }
        // Start temp: last point still at 0% (or first point if all > 0%)
        let lastZeroIndex = points.lastIndex(where: { $0.speedRatio <= 0.005 })
        let startTemp = lastZeroIndex.map { points[$0].temperatureCelsius } ?? first.temperatureCelsius
        // Max temp: first point reaching 100% (or last point if all < 100%)
        let firstFullIndex = points.firstIndex(where: { $0.speedRatio >= 0.995 })
        let rawMax = firstFullIndex.map { points[$0].temperatureCelsius } ?? last.temperatureCelsius
        let maxTemp = max(rawMax, min(startTemp + minimumPointSpacingCelsius, maxTemperatureCelsius))
        return (startTemp, maxTemp)
    }
}
