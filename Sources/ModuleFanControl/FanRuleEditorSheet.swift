import MacSaberCore
import MacSaberShared
import SwiftUI

public struct FanRuleEditorSheet: View {
    @ObservedObject private var configStore = ConfigStore.shared
    @ObservedObject var controller: FanControlController
    let fan: FanHardwareInfo
    let initialRule: FanRuleConfig
    let onApply: (FanRuleConfig) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var mode: FanControlMode
    @State private var constantRPM: Double
    @State private var selectedSensorID: String
    @State private var curvePoints: [FanCurvePoint]
    @State private var curveStyle: FanCurveStyle
    @State private var curveTempStep: FanCurveTempStep
    @State private var selectedPointIndex: Int?
    @State private var sliderBasePoints: [FanCurvePoint]? = nil
    @State private var sensorSearchText: String = ""
    @State private var showAllSensors: Bool = false

    public init(
        controller: FanControlController,
        fan: FanHardwareInfo,
        initialRule: FanRuleConfig,
        onApply: @escaping (FanRuleConfig) -> Void
    ) {
        self.controller = controller
        self.fan = fan
        self.initialRule = initialRule
        self.onApply = onApply

        let clampedConst = min(max(Double(initialRule.constantRPM), fan.minRPM), fan.maxRPM)
        let resolvedPoints = initialRule.resolvedCurvePoints
        _mode = State(initialValue: initialRule.mode)
        _constantRPM = State(initialValue: clampedConst)
        _selectedSensorID = State(initialValue: initialRule.sensorID)
        _curvePoints = State(initialValue: resolvedPoints)
        _curveStyle = State(initialValue: initialRule.curveStyle)
        _curveTempStep = State(initialValue: initialRule.curveTempStep)
        _selectedPointIndex = State(initialValue: resolvedPoints.isEmpty ? nil : min(1, resolvedPoints.count - 1))
    }

    private var unit: FanTemperatureUnit {
        configStore.config.fanControl.temperatureUnit
    }

    private var liveFan: FanHardwareInfo {
        controller.snapshot.fans.first(where: { $0.index == fan.index }) ?? fan
    }

    private var selectedSensor: ThermalSensorInfo? {
        controller.snapshot.sensor(for: selectedSensorID)
            ?? controller.snapshot.sensor(for: FanRuleConfig.defaultSensorID)
            ?? controller.snapshot.sensors.first
    }

    private var availableSensors: [ThermalSensorInfo] {
        let base = showAllSensors ? controller.snapshot.sensors : controller.snapshot.primarySensors
        let query = sensorSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return base }
        return base.filter {
            $0.name.lowercased().contains(query) || $0.rawKey.lowercased().contains(query)
        }
    }

    private var previewComputedRPM: Double {
        guard let sensor = selectedSensor else { return liveFan.minRPM }
        return FanCurveMath.evaluateRPM(
            temperatureCelsius: sensor.celsius,
            points: curvePoints,
            style: curveStyle,
            minRPM: liveFan.minRPM,
            maxRPM: liveFan.maxRPM
        )
    }

    private var previewComputedPercent: Int {
        guard let sensor = selectedSensor else { return 0 }
        let ratio = FanCurveMath.evaluateSpeedRatio(
            at: sensor.celsius,
            points: curvePoints,
            style: curveStyle
        )
        return Int((ratio * 100.0).rounded())
    }

    private func rpmForRatio(_ ratio: Double) -> Int {
        let clamped = min(max(ratio, 0.0), 1.0)
        if clamped <= 0.0001 { return liveFan.roundedMinRPM }
        if clamped >= 0.9999 { return liveFan.roundedMaxRPM }
        let raw = liveFan.minRPM + clamped * max(liveFan.maxRPM - liveFan.minRPM, 0.0)
        let stepped = (raw / 25.0).rounded() * 25.0
        return Int(min(max(stepped, liveFan.minRPM), liveFan.maxRPM).rounded())
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.accentColor.opacity(0.14))
                        .frame(width: 38, height: 38)
                    Image(systemName: "fanblades.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("自定义风扇控制 · \(liveFan.name)")
                        .font(.headline)
                    Text("当前 \(liveFan.roundedRPM) RPM · 硬件安全范围 \(liveFan.roundedMinRPM) – \(liveFan.roundedMaxRPM) RPM")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !controller.canWriteFanControl {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(controller.helperNeedsUpgrade
                                ? "需要升级 SMC 控制插件至 v\(FanHelperClient.minimumSupportedVersion) 后才能应用自定义转速。"
                                : "修改风扇转速需要先安装 SMC 控制插件；你仍可先预览并配置曲线。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.orange.opacity(0.10))
                        )
                    }

                    // Mode segmented control
                    VStack(alignment: .leading, spacing: 8) {
                        Text("控制模式")
                            .font(.subheadline.weight(.semibold))
                        Picker("", selection: $mode) {
                            ForEach(FanControlMode.allCases, id: \.self) { m in
                                Text(m.displayName).tag(m)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }

                    switch mode {
                    case .auto:
                        autoModePane
                    case .constantRPM:
                        constantRPMPane
                    case .sensorBased:
                        sensorBasedPane
                    }
                }
                .padding(20)
            }

            Divider()

            HStack {
                Button("恢复默认自动") {
                    mode = .auto
                    let rule = FanRuleConfig(fanIndex: fan.index, mode: .auto)
                    onApply(rule)
                    dismiss()
                }
                .buttonStyle(.bordered)

                Spacer()

                Button("取消") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("应用") {
                    let normalized = FanCurveMath.normalize(curvePoints)
                    let finalPoints = normalized.count >= 2 ? normalized : FanCurveTemplate.balanced.points(for: curveTempStep)
                    let bounds = FanCurveMath.summaryTempBounds(for: finalPoints)
                    let rule = FanRuleConfig(
                        fanIndex: fan.index,
                        mode: mode,
                        constantRPM: Int(constantRPM.rounded()),
                        sensorID: selectedSensorID,
                        startTempCelsius: bounds.startTemp,
                        maxTempCelsius: bounds.maxTemp,
                        curvePoints: finalPoints,
                        curveStyle: curveStyle,
                        curveTempStep: curveTempStep
                    )
                    onApply(rule)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(mode != .auto && !controller.canWriteFanControl)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 600, height: 680)
    }

    // MARK: - Mode Panes

    private var autoModePane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.title2)
                    .foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 3) {
                    Text("macOS 原生自动控制")
                        .font(.headline)
                    Text("将此风扇交还 AppleSMC 与系统温控调度管理，平衡静音与散热安全。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.green.opacity(0.08))
            )
        }
    }

    private var constantRPMPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("目标恒定转速")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(Int(constantRPM.rounded())) RPM")
                    .font(.title3.bold().monospacedDigit())
                    .foregroundStyle(Color.accentColor)
            }

            Slider(
                value: $constantRPM,
                in: liveFan.minRPM...liveFan.maxRPM,
                step: 50
            )

            HStack {
                Text("最低 \(liveFan.roundedMinRPM) RPM")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Text("最高 \(liveFan.roundedMaxRPM) RPM")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            HStack(spacing: 8) {
                Text("快速档位：")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach([0.0, 0.25, 0.5, 0.75, 1.0], id: \.self) { ratio in
                    let rpm = (liveFan.minRPM + (liveFan.maxRPM - liveFan.minRPM) * ratio).rounded()
                    let label = ratio == 0 ? "最低" : (ratio == 1 ? "全速" : "\(Int(ratio * 100))%")
                    Button(label) {
                        constantRPM = rpm
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            HStack(spacing: 8) {
                Image(systemName: "shield.lefthalf.filled")
                    .foregroundStyle(.blue)
                Text("内置过热保护：当芯片温度超过 \(unit.format(Double(configStore.config.fanControl.overheatFailsafeCelsius))) 时将自动接管提速，防止低转速导致硬件过热。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.blue.opacity(0.08))
            )
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
                )
        )
    }

    private var sensorBasedPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Interactive curve card
            curveChartCard

            // Selected node fine-tuning & quick node strip
            curveNodesInspectorCard

            // Sensor selection list
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("绑定温度传感器")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Toggle("全部原始传感器", isOn: $showAllSensors)
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                }

                TextField("搜索传感器名称或 Key...", text: $sensorSearchText)
                    .textFieldStyle(.roundedBorder)

                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(availableSensors) { sensor in
                            let isSelected = sensor.id == selectedSensorID
                            Button {
                                selectedSensorID = sensor.id
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                                    Image(systemName: sensor.category.symbolName)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 16)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(sensor.name)
                                            .font(.callout)
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text(sensor.rawKey)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(unit.format(sensor.celsius, decimals: 1))
                                        .font(.callout.monospacedDigit().weight(.medium))
                                        .foregroundStyle(FanColorPalette.temperatureColor(celsius: sensor.celsius))
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(4)
                }
                .frame(height: 148)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(Color.secondary.opacity(0.18), lineWidth: 1)
                        )
                )
            }
        }
    }

    private var curveChartCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Top title + live sensor readout
            HStack(spacing: 8) {
                Text("交互式温控曲线")
                    .font(.subheadline.weight(.semibold))
                Text("\(curvePoints.count) 个节点")
                    .font(.caption2.monospacedDigit())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.secondary.opacity(0.12)))
                    .foregroundStyle(.secondary)
                Spacer()
                if let sensor = selectedSensor {
                    Text("\(sensor.name) \(unit.format(sensor.celsius, decimals: 1)) → \(Int(previewComputedRPM.rounded())) RPM (\(previewComputedPercent)%)")
                        .font(.caption.bold().monospacedDigit())
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(1)
                }
            }

            // Toolbar: 5°C / 10°C step, smooth / linear style, grid distribution & templates
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Text("步进")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("", selection: $curveTempStep) {
                        ForEach(FanCurveTempStep.allCases, id: \.self) { step in
                            Text(step.displayName).tag(step)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 96)
                }

                HStack(spacing: 4) {
                    Text("形态")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("", selection: $curveStyle) {
                        ForEach(FanCurveStyle.allCases, id: \.self) { style in
                            Text(style.displayName).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 152)
                }

                Spacer(minLength: 4)

                Button {
                    sliderBasePoints = nil
                    let resampled = FanCurveMath.resampleOnGrid(
                        points: curvePoints,
                        style: curveStyle,
                        step: curveTempStep
                    )
                    curvePoints = resampled
                    selectedPointIndex = min(selectedPointIndex ?? 0, max(resampled.count - 1, 0))
                } label: {
                    Label("每 \(curveTempStep.displayName) 布点", systemImage: "point.3.connected.trianglepath.dotted")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("沿当前曲线在 30°C–100°C 每隔 \(curveTempStep.displayName) 生成可拖动控制点")

                Menu {
                    ForEach(FanCurveTemplate.allCases) { tpl in
                        Button {
                            sliderBasePoints = nil
                            let next = tpl.points(for: curveTempStep)
                            curvePoints = next
                            curveStyle = .smooth
                            selectedPointIndex = min(1, next.count - 1)
                        } label: {
                            Label(tpl.displayName, systemImage: tpl.symbolName)
                        }
                    }
                } label: {
                    Label("模板", systemImage: "wand.and.stars")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .controlSize(.small)
            }

            // Interactive 2D curve canvas
            FanCurveChartView(
                points: $curvePoints,
                selectedIndex: $selectedPointIndex,
                curveStyle: curveStyle,
                tempStep: curveTempStep,
                minRPM: liveFan.minRPM,
                maxRPM: liveFan.maxRPM,
                unit: unit,
                liveSensorTempCelsius: selectedSensor?.celsius
            )

            HStack(spacing: 6) {
                Image(systemName: "hand.draw")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text("直接拖动圆点按 \(curveTempStep.displayName) 吸附调节温度与转速；点击空白区域添加节点；双击节点删除。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
                )
        )
    }

    private var curveNodesInspectorCard: some View {
        let activeIdx: Int? = {
            if let idx = selectedPointIndex, curvePoints.indices.contains(idx) {
                return idx
            }
            return curvePoints.isEmpty ? nil : 0
        }()

        return VStack(alignment: .leading, spacing: 10) {
            // Clickable chips for all nodes
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(curvePoints.enumerated()), id: \.offset) { idx, pt in
                        let isSelected = idx == activeIdx
                        let pct = Int((pt.speedRatio * 100.0).rounded())
                        Button {
                            sliderBasePoints = nil
                            selectedPointIndex = idx
                        } label: {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(FanColorPalette.speedColor(ratio: pt.speedRatio))
                                    .frame(width: 6, height: 6)
                                Text("\(unit.format(pt.temperatureCelsius))")
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                Text("\(pct)%")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(isSelected ? Color.white.opacity(0.88) : .secondary)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                Capsule()
                                    .fill(isSelected ? Color.accentColor : Color.secondary.opacity(0.11))
                            )
                            .foregroundStyle(isSelected ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if let idx = activeIdx, curvePoints.indices.contains(idx) {
                let pt = curvePoints[idx]
                let stepVal = curveTempStep.celsiusValue
                let lowerBound = idx > 0
                    ? curvePoints[idx - 1].temperatureCelsius + FanCurveMath.minimumPointSpacingCelsius
                    : FanCurveMath.minTemperatureCelsius
                let upperBound = idx < curvePoints.count - 1
                    ? curvePoints[idx + 1].temperatureCelsius - FanCurveMath.minimumPointSpacingCelsius
                    : FanCurveMath.maxTemperatureCelsius
                let prevCandidate = floor((pt.temperatureCelsius - 0.01) / stepVal) * stepVal
                let nextCandidate = ceil((pt.temperatureCelsius + 0.01) / stepVal) * stepVal
                let canDecreaseTemp = prevCandidate >= lowerBound - 0.01
                let canIncreaseTemp = nextCandidate <= upperBound + 0.01

                Divider()

                HStack(spacing: 12) {
                    // Temperature stepper by active 5°C / 10°C step
                    HStack(spacing: 6) {
                        Text("节点温度")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button {
                            guard canDecreaseTemp else { return }
                            sliderBasePoints = nil
                            curvePoints = FanCurveMath.updateTemperature(
                                in: curvePoints,
                                index: idx,
                                targetTempCelsius: prevCandidate,
                                step: curveTempStep
                            )
                        } label: {
                            Image(systemName: "minus")
                                .font(.system(size: 10, weight: .bold))
                                .frame(width: 20, height: 20)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .disabled(!canDecreaseTemp)

                        Text(unit.format(pt.temperatureCelsius))
                            .font(.callout.bold().monospacedDigit())
                            .frame(minWidth: 46)

                        Button {
                            guard canIncreaseTemp else { return }
                            sliderBasePoints = nil
                            curvePoints = FanCurveMath.updateTemperature(
                                in: curvePoints,
                                index: idx,
                                targetTempCelsius: nextCandidate,
                                step: curveTempStep
                            )
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 10, weight: .bold))
                                .frame(width: 20, height: 20)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .disabled(!canIncreaseTemp)
                    }

                    // Speed fine slider
                    HStack(spacing: 6) {
                        Text("转速")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Slider(
                            value: Binding(
                                get: { pt.speedRatio },
                                set: { newRatio in
                                    let base = (sliderBasePoints?.count == curvePoints.count) ? sliderBasePoints! : curvePoints
                                    curvePoints = FanCurveMath.updateSpeedRatio(
                                        in: base,
                                        index: idx,
                                        targetSpeedRatio: newRatio
                                    )
                                }
                            ),
                            in: 0.0...1.0,
                            onEditingChanged: { editing in
                                sliderBasePoints = editing ? curvePoints : nil
                            }
                        )
                        .frame(minWidth: 110)

                        Text("\(rpmForRatio(pt.speedRatio)) RPM")
                            .font(.caption.bold().monospacedDigit())
                            .frame(width: 68, alignment: .trailing)
                    }

                    Button(role: .destructive) {
                        guard curvePoints.count > 2 else { return }
                        sliderBasePoints = nil
                        curvePoints.remove(at: idx)
                        selectedPointIndex = min(idx, curvePoints.count - 1)
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(curvePoints.count <= 2)
                    .help(curvePoints.count <= 2 ? "至少保留 2 个曲线节点" : "删除此节点")
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
                )
        )
    }
}

// MARK: - Shared Thermal Color Helpers

public enum FanColorPalette {
    public static func temperatureColor(celsius: Double) -> Color {
        if celsius >= 85 { return .red }
        if celsius >= 70 { return .orange }
        if celsius >= 55 { return Color(nsColor: NSColor(calibratedRed: 0.90, green: 0.65, blue: 0.08, alpha: 1.0)) }
        if celsius >= 40 { return .green }
        return .blue
    }

    public static func temperatureNSColor(celsius: Double) -> NSColor {
        if celsius >= 85 { return .systemRed }
        if celsius >= 70 { return .systemOrange }
        if celsius >= 55 { return NSColor(calibratedRed: 0.90, green: 0.65, blue: 0.08, alpha: 1.0) }
        return .labelColor
    }

    public static func speedColor(ratio: Double) -> Color {
        if ratio >= 0.80 { return .red }
        if ratio >= 0.55 { return .orange }
        if ratio >= 0.25 { return .blue }
        return .green
    }
}
