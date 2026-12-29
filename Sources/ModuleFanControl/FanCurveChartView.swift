import MacSaberShared
import SwiftUI

/// Interactive 2D fan temperature curve editor supporting:
/// - Smooth monotone cubic Hermite (PCHIP) spline or piecewise linear curve
/// - Direct horizontal (5°C / 10°C snapped) & vertical (RPM / speed %) node dragging
/// - Soft monotonic neighbor push with spring-back during the same drag gesture
/// - Click anywhere to insert/drag a new node snapped to 5°C or 10°C
/// - Double-click a node to remove it (keeps at least 2 nodes)
/// - Live sensor temperature & target RPM tracking on the curve
public struct FanCurveChartView: View {
    @Binding public var points: [FanCurvePoint]
    @Binding public var selectedIndex: Int?
    public let curveStyle: FanCurveStyle
    public let tempStep: FanCurveTempStep
    public let minRPM: Double
    public let maxRPM: Double
    public let unit: FanTemperatureUnit
    public let liveSensorTempCelsius: Double?

    @State private var draggingIndex: Int? = nil
    @State private var dragStartPoints: [FanCurvePoint]? = nil
    @State private var dragCreatedNewPoint: Bool = false
    @State private var suppressCurrentDrag: Bool = false
    @State private var hoveredIndex: Int? = nil
    @State private var hoverLocation: CGPoint? = nil
    @State private var lastTapIndex: Int? = nil
    @State private var lastTapDate: Date = .distantPast

    private let padL: CGFloat = 46
    private let padR: CGFloat = 22
    private let padT: CGFloat = 26
    private let padB: CGFloat = 24

    public init(
        points: Binding<[FanCurvePoint]>,
        selectedIndex: Binding<Int?>,
        curveStyle: FanCurveStyle,
        tempStep: FanCurveTempStep,
        minRPM: Double,
        maxRPM: Double,
        unit: FanTemperatureUnit,
        liveSensorTempCelsius: Double?
    ) {
        self._points = points
        self._selectedIndex = selectedIndex
        self.curveStyle = curveStyle
        self.tempStep = tempStep
        self.minRPM = minRPM
        self.maxRPM = maxRPM
        self.unit = unit
        self.liveSensorTempCelsius = liveSensorTempCelsius
    }

    private var clampedMaxRPM: Double {
        max(maxRPM, minRPM)
    }

    private func rpm(for ratio: Double) -> Int {
        let clamped = min(max(ratio, 0.0), 1.0)
        if clamped <= 0.0001 { return Int(minRPM.rounded()) }
        if clamped >= 0.9999 { return Int(maxRPM.rounded()) }
        let raw = minRPM + clamped * max(maxRPM - minRPM, 0.0)
        let stepped = (raw / 25.0).rounded() * 25.0
        return Int(min(max(stepped, minRPM), maxRPM).rounded())
    }

    private func plotRect(for size: CGSize) -> CGRect {
        let w = max(size.width - padL - padR, 20)
        let h = max(size.height - padT - padB, 20)
        return CGRect(x: padL, y: padT, width: w, height: h)
    }

    private func canvasPoint(temp: Double, ratio: Double, in plot: CGRect) -> CGPoint {
        let minT = FanCurveMath.minTemperatureCelsius
        let maxT = FanCurveMath.maxTemperatureCelsius
        let tx = min(max((temp - minT) / (maxT - minT), 0.0), 1.0)
        let ty = min(max(ratio, 0.0), 1.0)
        return CGPoint(
            x: plot.minX + CGFloat(tx) * plot.width,
            y: plot.minY + (1.0 - CGFloat(ty)) * plot.height
        )
    }

    private func tempForX(_ x: CGFloat, in plot: CGRect) -> Double {
        let minT = FanCurveMath.minTemperatureCelsius
        let maxT = FanCurveMath.maxTemperatureCelsius
        let frac = Double(min(max((x - plot.minX) / plot.width, 0.0), 1.0))
        return minT + frac * (maxT - minT)
    }

    private func ratioForY(_ y: CGFloat, in plot: CGRect) -> Double {
        let frac = Double(min(max((y - plot.minY) / plot.height, 0.0), 1.0))
        return 1.0 - frac
    }

    public var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let plot = plotRect(for: size)
            let normalized = FanCurveMath.normalize(points)
            let isHoveringEmptyPlot: Bool = {
                guard draggingIndex == nil,
                      hoveredIndex == nil,
                      let hLoc = hoverLocation
                else { return false }
                return plot.insetBy(dx: -8, dy: -8).contains(hLoc)
            }()
            // Priority: dragged node > hovered node > empty-plot ghost hover > selected node
            let badgeNodeIdx: Int? = draggingIndex ?? hoveredIndex ?? (isHoveringEmptyPlot ? nil : selectedIndex)

            ZStack(alignment: .topLeading) {
                Canvas { ctx, canvasSize in
                    let pRect = plotRect(for: canvasSize)
                    drawGrid(ctx: &ctx, plot: pRect)
                    drawCurveAndArea(ctx: &ctx, plot: pRect, pts: normalized)
                    drawHoverGhost(ctx: &ctx, plot: pRect, pts: normalized)
                    drawLiveSensorMarker(ctx: &ctx, plot: pRect, pts: normalized)
                    drawActiveCrosshair(ctx: &ctx, plot: pRect, pts: normalized, activeIndex: badgeNodeIdx)
                    drawControlNodes(ctx: &ctx, plot: pRect, pts: normalized)
                    drawAxesLabels(ctx: &ctx, plot: pRect)
                }

                // Floating callout badge for dragged / hovered / selected node, or empty-plot hover ghost
                if let idx = badgeNodeIdx, normalized.indices.contains(idx) {
                    let node = normalized[idx]
                    let pos = canvasPoint(temp: node.temperatureCelsius, ratio: node.speedRatio, in: plot)
                    let pct = Int((node.speedRatio * 100.0).rounded())
                    let nodeRPM = rpm(for: node.speedRatio)
                    let label = "\(unit.format(node.temperatureCelsius)) · \(nodeRPM) RPM (\(pct)%)"
                    let showBelow = pos.y < plot.minY + 24
                    let badgeY = showBelow ? (pos.y + 22) : (pos.y - 22)
                    let badgeX = min(max(pos.x, 78), max(size.width - 78, 78))

                    Text(label)
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(
                            Capsule()
                                .fill(draggingIndex != nil ? Color.accentColor : Color.black.opacity(0.78))
                                .shadow(color: .black.opacity(0.18), radius: 3, x: 0, y: 1)
                        )
                        .fixedSize()
                        .position(x: badgeX, y: badgeY)
                        .allowsHitTesting(false)
                } else if isHoveringEmptyPlot, let hLoc = hoverLocation {
                    let rawT = tempForX(hLoc.x, in: plot)
                    let stepVal = tempStep.celsiusValue
                    let snappedT = min(
                        max((rawT / stepVal).rounded() * stepVal, FanCurveMath.minTemperatureCelsius),
                        FanCurveMath.maxTemperatureCelsius
                    )
                    let targetRatio = min(max(ratioForY(hLoc.y, in: plot), 0.0), 1.0)
                    let pos = canvasPoint(temp: snappedT, ratio: targetRatio, in: plot)
                    let showBelow = pos.y < plot.minY + 24
                    let badgeY = showBelow ? (pos.y + 20) : (pos.y - 20)
                    let badgeX = min(max(pos.x, 76), max(size.width - 76, 76))
                    let alreadyNear = normalized.contains { abs($0.temperatureCelsius - snappedT) < FanCurveMath.minimumPointSpacingCelsius - 0.01 }
                    let prefix = alreadyNear ? "调整" : "点击添加"

                    Text("\(prefix) \(unit.format(snappedT)) · \(rpm(for: targetRatio)) RPM")
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            Capsule()
                                .fill(Color(nsColor: .windowBackgroundColor).opacity(0.92))
                                .overlay(Capsule().stroke(Color.secondary.opacity(0.28), lineWidth: 0.75))
                                .shadow(color: .black.opacity(0.10), radius: 2, x: 0, y: 1)
                        )
                        .fixedSize()
                        .position(x: badgeX, y: badgeY)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onChange(of: points.count) { _ in
                lastTapIndex = nil
                hoveredIndex = nil
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let loc):
                    hoverLocation = loc
                    hoveredIndex = hitTestNode(at: loc, in: plot, pts: normalized, radius: 15)
                case .ended:
                    hoverLocation = nil
                    hoveredIndex = nil
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        handleDragChanged(value, in: plot)
                    }
                    .onEnded { _ in
                        draggingIndex = nil
                        dragStartPoints = nil
                        dragCreatedNewPoint = false
                        suppressCurrentDrag = false
                    }
            )
        }
        .frame(height: 208)
    }

    // MARK: - Gesture Handling

    private func hitTestNode(
        at location: CGPoint,
        in plot: CGRect,
        pts: [FanCurvePoint],
        radius: CGFloat
    ) -> Int? {
        var bestIdx: Int?
        var bestDist = radius
        for idx in pts.indices {
            let p = canvasPoint(temp: pts[idx].temperatureCelsius, ratio: pts[idx].speedRatio, in: plot)
            let d = hypot(location.x - p.x, location.y - p.y)
            if d <= bestDist {
                bestDist = d
                bestIdx = idx
            }
        }
        return bestIdx
    }

    private func handleDragChanged(_ value: DragGesture.Value, in plot: CGRect) {
        if suppressCurrentDrag { return }

        if draggingIndex == nil {
            let normalized = FanCurveMath.normalize(points)
            if let hitIdx = hitTestNode(at: value.startLocation, in: plot, pts: normalized, radius: 18) {
                let now = Date()
                if lastTapIndex == hitIdx,
                   now.timeIntervalSince(lastTapDate) < 0.32,
                   normalized.count > 2 {
                    // Double-click deletes the node (always retaining at least 2 points)
                    var next = normalized
                    next.remove(at: hitIdx)
                    points = next
                    selectedIndex = min(hitIdx, next.count - 1)
                    lastTapIndex = nil
                    lastTapDate = .distantPast
                    suppressCurrentDrag = true
                    return
                }
                lastTapIndex = hitIdx
                lastTapDate = now
                points = normalized
                draggingIndex = hitIdx
                selectedIndex = hitIdx
                dragStartPoints = normalized
                dragCreatedNewPoint = false
            } else {
                // Ignore clicks outside the interactive plot region (e.g. on axis labels)
                guard plot.insetBy(dx: -10, dy: -10).contains(value.startLocation) else {
                    suppressCurrentDrag = true
                    return
                }
                // Clicked empty chart area: insert (or snap-select) a point at the clicked 5°C / 10°C column
                let rawTemp = tempForX(value.startLocation.x, in: plot)
                let rawRatio = ratioForY(value.startLocation.y, in: plot)
                let prepared = FanCurveMath.prepareInsertionOrSelection(
                    in: normalized,
                    atTempCelsius: rawTemp,
                    speedRatio: rawRatio,
                    step: tempStep
                )
                points = prepared.points
                draggingIndex = prepared.selectedIndex
                selectedIndex = prepared.selectedIndex
                dragStartPoints = prepared.dragBasePoints
                dragCreatedNewPoint = true
                lastTapIndex = nil
                return
            }
        }

        guard let activeIdx = draggingIndex,
              let basePoints = dragStartPoints,
              basePoints.indices.contains(activeIdx)
        else { return }

        // Avoid accidental 1% nudge on a simple click to select an existing node
        let moveDist = hypot(value.translation.width, value.translation.height)
        if !dragCreatedNewPoint && moveDist < 2.5 {
            return
        }

        let targetTemp = tempForX(value.location.x, in: plot)
        let targetRatio = ratioForY(value.location.y, in: plot)
        let updated = FanCurveMath.applyDrag(
            to: basePoints,
            index: activeIdx,
            targetTempCelsius: targetTemp,
            targetSpeedRatio: targetRatio,
            step: tempStep
        )
        points = updated
        selectedIndex = activeIdx
    }

    // MARK: - Canvas Drawing

    private func drawGrid(ctx: inout GraphicsContext, plot: CGRect) {
        // Subtle plot frame background
        let bgRect = RoundedRectangle(cornerRadius: 6, style: .continuous).path(in: plot)
        ctx.fill(bgRect, with: .color(Color.secondary.opacity(0.04)))

        // Horizontal speed grid lines (0%, 25%, 50%, 75%, 100%)
        var hGrid = Path()
        for frac in [0.0, 0.25, 0.5, 0.75, 1.0] {
            let y = plot.minY + CGFloat(1.0 - frac) * plot.height
            hGrid.move(to: CGPoint(x: plot.minX, y: y))
            hGrid.addLine(to: CGPoint(x: plot.maxX, y: y))
        }
        ctx.stroke(hGrid, with: .color(.secondary.opacity(0.15)), style: StrokeStyle(lineWidth: 0.9, dash: [3, 3]))

        // Vertical temperature grid lines every 10°C (major) and 5°C (minor when 5°C step active)
        var majorVGrid = Path()
        var minorVGrid = Path()
        var temp = FanCurveMath.minTemperatureCelsius
        while temp <= FanCurveMath.maxTemperatureCelsius + 0.001 {
            let x = canvasPoint(temp: temp, ratio: 0, in: plot).x
            let isTenMultiple = Int(temp.rounded()) % 10 == 0
            if isTenMultiple {
                majorVGrid.move(to: CGPoint(x: x, y: plot.minY))
                majorVGrid.addLine(to: CGPoint(x: x, y: plot.maxY))
            } else if tempStep == .five {
                minorVGrid.move(to: CGPoint(x: x, y: plot.minY))
                minorVGrid.addLine(to: CGPoint(x: x, y: plot.maxY))
            }
            temp += 5.0
        }
        ctx.stroke(majorVGrid, with: .color(.secondary.opacity(0.16)), style: StrokeStyle(lineWidth: 0.9, dash: [3, 3]))
        if tempStep == .five {
            ctx.stroke(minorVGrid, with: .color(.secondary.opacity(0.08)), style: StrokeStyle(lineWidth: 0.75, dash: [2, 3]))
        }

        // Crisp bottom & left baseline border
        var border = Path()
        border.move(to: CGPoint(x: plot.minX, y: plot.minY))
        border.addLine(to: CGPoint(x: plot.minX, y: plot.maxY))
        border.addLine(to: CGPoint(x: plot.maxX, y: plot.maxY))
        ctx.stroke(border, with: .color(.secondary.opacity(0.28)), style: StrokeStyle(lineWidth: 1))
    }

    private func buildCurvePath(plot: CGRect, pts: [FanCurvePoint]) -> Path {
        var path = Path()
        guard let first = pts.first, let last = pts.last else { return path }

        let leftEdge = canvasPoint(temp: FanCurveMath.minTemperatureCelsius, ratio: first.speedRatio, in: plot)
        let firstPt = canvasPoint(temp: first.temperatureCelsius, ratio: first.speedRatio, in: plot)
        let rightEdge = canvasPoint(temp: FanCurveMath.maxTemperatureCelsius, ratio: last.speedRatio, in: plot)

        path.move(to: leftEdge)
        if abs(firstPt.x - leftEdge.x) > 0.5 {
            path.addLine(to: firstPt)
        }

        if pts.count >= 2 {
            switch curveStyle {
            case .linear:
                for i in 1..<pts.count {
                    path.addLine(to: canvasPoint(temp: pts[i].temperatureCelsius, ratio: pts[i].speedRatio, in: plot))
                }
            case .smooth:
                let segments = FanCurveMath.smoothBezierSegments(for: pts)
                for seg in segments {
                    let c1 = canvasPoint(temp: seg.control1Temp, ratio: seg.control1Ratio, in: plot)
                    let c2 = canvasPoint(temp: seg.control2Temp, ratio: seg.control2Ratio, in: plot)
                    let end = canvasPoint(temp: seg.end.temperatureCelsius, ratio: seg.end.speedRatio, in: plot)
                    path.addCurve(to: end, control1: c1, control2: c2)
                }
            }
        }

        if abs(rightEdge.x - canvasPoint(temp: last.temperatureCelsius, ratio: last.speedRatio, in: plot).x) > 0.5 {
            path.addLine(to: rightEdge)
        }

        return path
    }

    private func drawCurveAndArea(ctx: inout GraphicsContext, plot: CGRect, pts: [FanCurvePoint]) {
        guard !pts.isEmpty else { return }
        let curve = buildCurvePath(plot: plot, pts: pts)

        // Shaded gradient area beneath the curve
        var area = curve
        area.addLine(to: CGPoint(x: plot.maxX, y: plot.maxY))
        area.addLine(to: CGPoint(x: plot.minX, y: plot.maxY))
        area.closeSubpath()

        ctx.fill(
            area,
            with: .linearGradient(
                Gradient(colors: [
                    Color.orange.opacity(0.22),
                    Color.accentColor.opacity(0.22),
                    Color.accentColor.opacity(0.03),
                ]),
                startPoint: CGPoint(x: 0, y: plot.minY),
                endPoint: CGPoint(x: 0, y: plot.maxY)
            )
        )

        // Smooth speed-tinted gradient stroke
        ctx.stroke(
            curve,
            with: .linearGradient(
                Gradient(colors: [
                    Color.red,
                    Color.orange,
                    Color.accentColor,
                    Color.blue,
                ]),
                startPoint: CGPoint(x: 0, y: plot.minY),
                endPoint: CGPoint(x: 0, y: plot.maxY)
            ),
            style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round)
        )
    }

    private func drawHoverGhost(ctx: inout GraphicsContext, plot: CGRect, pts: [FanCurvePoint]) {
        guard draggingIndex == nil,
              hoveredIndex == nil,
              let hLoc = hoverLocation,
              plot.insetBy(dx: -8, dy: -8).contains(hLoc)
        else { return }

        let rawT = tempForX(hLoc.x, in: plot)
        let stepVal = tempStep.celsiusValue
        let snappedT = min(
            max((rawT / stepVal).rounded() * stepVal, FanCurveMath.minTemperatureCelsius),
            FanCurveMath.maxTemperatureCelsius
        )
        let targetRatio = min(max(ratioForY(hLoc.y, in: plot), 0.0), 1.0)
        let pos = canvasPoint(temp: snappedT, ratio: targetRatio, in: plot)

        var vGuide = Path()
        vGuide.move(to: CGPoint(x: pos.x, y: plot.minY))
        vGuide.addLine(to: CGPoint(x: pos.x, y: plot.maxY))
        ctx.stroke(vGuide, with: .color(Color.accentColor.opacity(0.24)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))

        let ghostRect = CGRect(x: pos.x - 4.5, y: pos.y - 4.5, width: 9, height: 9)
        ctx.fill(Path(ellipseIn: ghostRect), with: .color(Color.accentColor.opacity(0.24)))
        ctx.stroke(Path(ellipseIn: ghostRect), with: .color(Color.accentColor.opacity(0.75)), style: StrokeStyle(lineWidth: 1.25))
    }

    private func drawLiveSensorMarker(ctx: inout GraphicsContext, plot: CGRect, pts: [FanCurvePoint]) {
        guard let sensorTemp = liveSensorTempCelsius, sensorTemp.isFinite, !pts.isEmpty else { return }
        let ratio = FanCurveMath.evaluateSpeedRatio(at: sensorTemp, points: pts, style: curveStyle)
        let clampedTemp = min(max(sensorTemp, FanCurveMath.minTemperatureCelsius), FanCurveMath.maxTemperatureCelsius)
        let livePt = canvasPoint(temp: clampedTemp, ratio: ratio, in: plot)

        var vline = Path()
        vline.move(to: CGPoint(x: livePt.x, y: plot.minY))
        vline.addLine(to: CGPoint(x: livePt.x, y: plot.maxY))
        ctx.stroke(vline, with: .color(.orange.opacity(0.65)), style: StrokeStyle(lineWidth: 1.1, dash: [2.5, 2.5]))

        let halo = CGRect(x: livePt.x - 8.5, y: livePt.y - 8.5, width: 17, height: 17)
        ctx.fill(Path(ellipseIn: halo), with: .color(.orange.opacity(0.22)))
        let dot = CGRect(x: livePt.x - 4.2, y: livePt.y - 4.2, width: 8.4, height: 8.4)
        ctx.fill(Path(ellipseIn: dot), with: .color(.orange))
        ctx.stroke(Path(ellipseIn: dot), with: .color(.white.opacity(0.9)), style: StrokeStyle(lineWidth: 1.2))
    }

    private func drawActiveCrosshair(
        ctx: inout GraphicsContext,
        plot: CGRect,
        pts: [FanCurvePoint],
        activeIndex: Int?
    ) {
        guard let idx = activeIndex, pts.indices.contains(idx) else { return }
        let node = pts[idx]
        let pos = canvasPoint(temp: node.temperatureCelsius, ratio: node.speedRatio, in: plot)

        var cross = Path()
        cross.move(to: CGPoint(x: pos.x, y: pos.y))
        cross.addLine(to: CGPoint(x: pos.x, y: plot.maxY))
        cross.move(to: CGPoint(x: plot.minX, y: pos.y))
        cross.addLine(to: CGPoint(x: pos.x, y: pos.y))
        ctx.stroke(
            cross,
            with: .color(Color.accentColor.opacity(draggingIndex != nil ? 0.55 : 0.30)),
            style: StrokeStyle(lineWidth: 1, dash: [3, 2.5])
        )
    }

    private func drawControlNodes(ctx: inout GraphicsContext, plot: CGRect, pts: [FanCurvePoint]) {
        for idx in pts.indices {
            let node = pts[idx]
            let pos = canvasPoint(temp: node.temperatureCelsius, ratio: node.speedRatio, in: plot)
            let isDragged = draggingIndex == idx
            let isSelected = selectedIndex == idx
            let isHovered = hoveredIndex == idx
            let isHighlighted = isDragged || isSelected || isHovered

            let ringColor = isDragged ? Color.accentColor : FanColorPalette.speedColor(ratio: node.speedRatio)
            let radius: CGFloat = isDragged ? 6.8 : (isHighlighted ? 6.0 : 5.0)

            if isHighlighted {
                let haloR = radius + 4.5
                let haloRect = CGRect(x: pos.x - haloR, y: pos.y - haloR, width: haloR * 2, height: haloR * 2)
                ctx.fill(Path(ellipseIn: haloRect), with: .color(ringColor.opacity(isDragged ? 0.28 : 0.18)))
            }

            let dotRect = CGRect(x: pos.x - radius, y: pos.y - radius, width: radius * 2, height: radius * 2)
            ctx.fill(Path(ellipseIn: dotRect), with: .color(.white))
            ctx.stroke(
                Path(ellipseIn: dotRect),
                with: .color(ringColor),
                style: StrokeStyle(lineWidth: isHighlighted ? 2.6 : 2.1)
            )
        }
    }

    private func drawAxesLabels(ctx: inout GraphicsContext, plot: CGRect) {
        // Y axis RPM labels (Min / Mid / Max)
        let midRPM = Int(((minRPM + clampedMaxRPM) * 0.5).rounded())
        let yTicks: [(ratio: Double, label: String)] = [
            (1.0, "\(Int(clampedMaxRPM.rounded()))"),
            (0.5, "\(midRPM)"),
            (0.0, "\(Int(minRPM.rounded()))"),
        ]
        for tick in yTicks {
            let y = plot.minY + CGFloat(1.0 - tick.ratio) * plot.height
            let txt = Text(tick.label)
                .font(.system(size: 9.5).monospacedDigit())
                .foregroundColor(.secondary)
            ctx.draw(txt, at: CGPoint(x: plot.minX - 6, y: y), anchor: .trailing)
        }

        // X axis temperature labels every 10°C from 20°C to 100°C
        var t = FanCurveMath.minTemperatureCelsius
        while t <= FanCurveMath.maxTemperatureCelsius + 0.001 {
            let x = canvasPoint(temp: t, ratio: 0, in: plot).x
            let formatted = (t >= FanCurveMath.maxTemperatureCelsius - 0.1)
                ? unit.format(t)
                : "\(Int(unit.convert(t).rounded()))°"
            let txt = Text(formatted)
                .font(.system(size: 9.5).monospacedDigit())
                .foregroundColor(.secondary)
            ctx.draw(txt, at: CGPoint(x: x, y: plot.maxY + 12), anchor: .center)
            t += 10.0
        }
    }
}
