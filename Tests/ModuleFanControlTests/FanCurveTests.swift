import Foundation
import MacSaberShared
import ModuleFanControl
import Testing

struct FanCurveTests {

    @Test func smoothPCHIPPassesExactlyThroughControlPointsAndIsMonotonic() {
        let points = FanCurveTemplate.balanced.anchorPoints

        // Exact interpolation at every control point
        for pt in points {
            let evaluated = FanCurveMath.evaluateSpeedRatio(
                at: pt.temperatureCelsius,
                points: points,
                style: .smooth
            )
            #expect(abs(evaluated - pt.speedRatio) < 1e-6)
        }

        // Dense sweep across 15°C..105°C must be monotonically non-decreasing with zero overshoot
        var prev = -1.0
        for step in 0...180 {
            let temp = 15.0 + Double(step) * 0.5
            let val = FanCurveMath.evaluateSpeedRatio(at: temp, points: points, style: .smooth)
            #expect(val >= 0.0)
            #expect(val <= 1.0)
            #expect(val + 1e-9 >= prev)
            prev = val
        }
    }

    @Test func smoothCurveIsNonLinearBetweenTwoEndpoints() {
        let twoPoints = [
            FanCurvePoint(temperatureCelsius: 50, speedRatio: 0.0),
            FanCurvePoint(temperatureCelsius: 80, speedRatio: 1.0),
        ]
        // At 1/4 of the span (57.5°C), linear = 0.25 while smoothstep S-curve = 3*(0.25)^2 - 2*(0.25)^3 = 0.15625
        let smoothQuarter = FanCurveMath.evaluateSpeedRatio(at: 57.5, points: twoPoints, style: .smooth)
        let linearQuarter = FanCurveMath.evaluateSpeedRatio(at: 57.5, points: twoPoints, style: .linear)

        #expect(abs(linearQuarter - 0.25) < 1e-6)
        #expect(abs(smoothQuarter - 0.15625) < 1e-6)
        #expect(abs(smoothQuarter - linearQuarter) > 0.05)
    }

    @Test func smoothBezierSegmentsMatchHermiteEvaluator() {
        let points = FanCurveTemplate.quiet.anchorPoints
        let segments = FanCurveMath.smoothBezierSegments(for: points)
        #expect(segments.count == points.count - 1)

        for seg in segments {
            for i in 0...10 {
                let t = Double(i) / 10.0
                let mt = 1.0 - t
                let bx = mt * mt * mt * seg.start.temperatureCelsius
                    + 3 * mt * mt * t * seg.control1Temp
                    + 3 * mt * t * t * seg.control2Temp
                    + t * t * t * seg.end.temperatureCelsius
                let by = mt * mt * mt * seg.start.speedRatio
                    + 3 * mt * mt * t * seg.control1Ratio
                    + 3 * mt * t * t * seg.control2Ratio
                    + t * t * t * seg.end.speedRatio

                let evaluated = FanCurveMath.evaluateSpeedRatio(at: bx, points: points, style: .smooth)
                #expect(abs(by - evaluated) < 1e-6)
            }
        }
    }

    @Test func applyDragSnapsToFiveAndTenDegreeStepsAndMaintainsMonotonicity() {
        let base = [
            FanCurvePoint(temperatureCelsius: 40, speedRatio: 0.0),
            FanCurvePoint(temperatureCelsius: 60, speedRatio: 0.3),
            FanCurvePoint(temperatureCelsius: 80, speedRatio: 0.8),
            FanCurvePoint(temperatureCelsius: 90, speedRatio: 1.0),
        ]

        // Drag index 1 to 64.2°C with 5°C step -> snaps to 65°C, lifting speed to 0.90 pushes index 2 up to 0.90
        let dragged5 = FanCurveMath.applyDrag(
            to: base,
            index: 1,
            targetTempCelsius: 64.2,
            targetSpeedRatio: 0.90,
            step: .five
        )
        #expect(abs(dragged5[1].temperatureCelsius - 65.0) < 1e-6)
        #expect(abs(dragged5[1].speedRatio - 0.90) < 1e-6)
        #expect(abs(dragged5[2].speedRatio - 0.90) < 1e-6)
        #expect(abs(dragged5[3].speedRatio - 1.00) < 1e-6)

        // Drag index 1 to 68°C with 10°C step -> snaps to 70°C (bounded strictly below 80 - 5 = 75)
        let dragged10 = FanCurveMath.applyDrag(
            to: base,
            index: 1,
            targetTempCelsius: 68.0,
            targetSpeedRatio: 0.45,
            step: .ten
        )
        #expect(abs(dragged10[1].temperatureCelsius - 70.0) < 1e-6)
        #expect(abs(dragged10[1].speedRatio - 0.45) < 1e-6)
    }

    @Test func resampleOnGridProducesExact5And10DegreePoints() {
        let base = FanCurveTemplate.balanced.anchorPoints

        let grid10 = FanCurveMath.resampleOnGrid(points: base, style: .smooth, step: .ten)
        #expect(grid10.map(\.temperatureCelsius) == [30, 40, 50, 60, 70, 80, 90, 100])

        let grid5 = FanCurveMath.resampleOnGrid(points: base, style: .smooth, step: .five)
        #expect(grid5.map(\.temperatureCelsius) == [30, 35, 40, 45, 50, 55, 60, 65, 70, 75, 80, 85, 90, 95, 100])
    }

    @Test func legacyFanRuleConfigJSONDecodesWithBackwardCompatibility() throws {
        let legacyJSON = """
        {
          "fanIndex": 0,
          "mode": "sensorBased",
          "constantRPM": 2200,
          "sensorID": "virtual:cpu_avg",
          "startTempCelsius": 50,
          "maxTempCelsius": 80
        }
        """
        let data = try #require(legacyJSON.data(using: .utf8))
        let decoded = try JSONDecoder().decode(FanRuleConfig.self, from: data)

        #expect(decoded.mode == .sensorBased)
        #expect(decoded.startTempCelsius == 50)
        #expect(decoded.maxTempCelsius == 80)
        #expect(decoded.curveStyle == .smooth)
        #expect(decoded.resolvedCurvePoints.count >= 2)
        #expect(decoded.resolvedCurvePoints.first?.temperatureCelsius == 50)
        #expect(decoded.resolvedCurvePoints.last?.temperatureCelsius == 80)

        let rpmLow = FanControlController.interpolateRPM(temperatureCelsius: 45, rule: decoded, minRPM: 1200, maxRPM: 5800)
        let rpmMid = FanControlController.interpolateRPM(temperatureCelsius: 65, rule: decoded, minRPM: 1200, maxRPM: 5800)
        let rpmHigh = FanControlController.interpolateRPM(temperatureCelsius: 85, rule: decoded, minRPM: 1200, maxRPM: 5800)
        #expect(rpmLow == 1200)
        #expect(rpmMid > 1200)
        #expect(rpmMid < 5800)
        #expect(rpmHigh == 5800)
    }

    @Test func customCurveRuleRoundTripsThroughCodable() throws {
        let rule = FanRuleConfig(
            fanIndex: 1,
            mode: .sensorBased,
            constantRPM: 2500,
            sensorID: "virtual:gpu_avg",
            curvePoints: FanCurveTemplate.performance.points(for: .ten),
            curveStyle: .smooth,
            curveTempStep: .ten
        )
        let encoded = try JSONEncoder().encode(rule)
        let decoded = try JSONDecoder().decode(FanRuleConfig.self, from: encoded)
        #expect(decoded == rule)
        #expect(decoded.curveTempStep == .ten)
        #expect(decoded.curveStyle == .smooth)
        #expect(decoded.curvePoints.count == 6)
    }

    @Test func insertOrSelectPointSnapsAndAvoidsCrowding() {
        let base = [
            FanCurvePoint(temperatureCelsius: 40, speedRatio: 0.0),
            FanCurvePoint(temperatureCelsius: 80, speedRatio: 1.0),
        ]

        // Insert at 62°C with 5°C step -> inserts at 60°C
        let inserted = FanCurveMath.insertOrSelectPoint(in: base, atTempCelsius: 62.0, speedRatio: 0.42, step: .five)
        #expect(inserted.points.count == 3)
        #expect(inserted.selectedIndex == 1)
        #expect(inserted.points[1].temperatureCelsius == 60.0)
        #expect(abs(inserted.points[1].speedRatio - 0.42) < 1e-6)

        // Clicking again near 61°C updates existing 60°C point rather than duplicating
        let updated = FanCurveMath.insertOrSelectPoint(in: inserted.points, atTempCelsius: 61.0, speedRatio: 0.55, step: .five)
        #expect(updated.points.count == 3)
        #expect(updated.selectedIndex == 1)
        #expect(abs(updated.points[1].speedRatio - 0.55) < 1e-6)
    }

    @Test func updateSpeedRatioNeverMutatesNodeTemperature() {
        // 55°C node between 45°C and 65°C must keep exact 55°C even when speed changes aggressively
        let base = [
            FanCurvePoint(temperatureCelsius: 45, speedRatio: 0.1),
            FanCurvePoint(temperatureCelsius: 55, speedRatio: 0.3),
            FanCurvePoint(temperatureCelsius: 65, speedRatio: 0.6),
        ]
        let updated = FanCurveMath.updateSpeedRatio(in: base, index: 1, targetSpeedRatio: 0.85)
        #expect(updated[1].temperatureCelsius == 55.0)
        #expect(abs(updated[1].speedRatio - 0.85) < 1e-6)
        #expect(abs(updated[2].speedRatio - 0.85) < 1e-6)
    }

    @Test func prepareInsertionPreservesPrePushBaseForSpringBack() {
        let base = [
            FanCurvePoint(temperatureCelsius: 40, speedRatio: 0.0),
            FanCurvePoint(temperatureCelsius: 60, speedRatio: 0.25),
            FanCurvePoint(temperatureCelsius: 70, speedRatio: 0.55),
            FanCurvePoint(temperatureCelsius: 80, speedRatio: 0.85),
        ]
        // Clicking at (60°C, 90%) pushes 70°C and 80°C up to 90%, but dragBasePoints retains original 55% and 85%
        let prepared = FanCurveMath.prepareInsertionOrSelection(in: base, atTempCelsius: 60.0, speedRatio: 0.90, step: .ten)
        #expect(prepared.selectedIndex == 1)
        #expect(abs(prepared.points[2].speedRatio - 0.90) < 1e-6)
        #expect(abs(prepared.dragBasePoints[2].speedRatio - 0.55) < 1e-6)

        // Dragging back down to 40% during same gesture springs 70°C and 80°C back to original values
        let sprungBack = FanCurveMath.applyDrag(
            to: prepared.dragBasePoints,
            index: prepared.selectedIndex,
            targetTempCelsius: 60.0,
            targetSpeedRatio: 0.40,
            step: .ten
        )
        #expect(abs(sprungBack[1].speedRatio - 0.40) < 1e-6)
        #expect(abs(sprungBack[2].speedRatio - 0.55) < 1e-6)
        #expect(abs(sprungBack[3].speedRatio - 0.85) < 1e-6)
    }

    @Test func degenerateDuplicatePointsAndNaNAreSafelyNormalized() {
        let nanPt = FanCurvePoint(temperatureCelsius: .nan, speedRatio: .nan)
        #expect(nanPt.temperatureCelsius.isFinite)
        #expect(nanPt.speedRatio.isFinite)

        let dupRule = FanRuleConfig(
            fanIndex: 0,
            mode: .sensorBased,
            startTempCelsius: 45,
            maxTempCelsius: 85,
            curvePoints: [
                FanCurvePoint(temperatureCelsius: 60, speedRatio: 0.2),
                FanCurvePoint(temperatureCelsius: 60, speedRatio: 0.8),
            ]
        )
        // Duplicate points collapse to 1 point -> rejected as curvePoints, falls back cleanly to >=2 derived points
        #expect(dupRule.curvePoints.isEmpty)
        #expect(dupRule.resolvedCurvePoints.count >= 2)
    }
}
