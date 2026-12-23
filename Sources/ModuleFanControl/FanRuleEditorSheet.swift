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
    @State private var startTempC: Double
    @State private var maxTempC: Double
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
        _mode = State(initialValue: initialRule.mode)
        _constantRPM = State(initialValue: clampedConst)
        _selectedSensorID = State(initialValue: initialRule.sensorID)
        _startTempC = State(initialValue: min(max(initialRule.startTempCelsius, 25), 90))
        _maxTempC = State(initialValue: min(max(initialRule.maxTempCelsius, max(initialRule.startTempCelsius + 5, 45)), 100))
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
        return FanControlController.interpolateRPM(
            temperatureCelsius: sensor.celsius,
            startTemp: startTempC,
            maxTemp: maxTempC,
            minRPM: liveFan.minRPM,
            maxRPM: liveFan.maxRPM
        )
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
                VStack(alignment: .leading, spacing: 16) {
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
                    let rule = FanRuleConfig(
                        fanIndex: fan.index,
                        mode: mode,
                        constantRPM: Int(constantRPM.rounded()),
                        sensorID: selectedSensorID,
                        startTempCelsius: startTempC,
                        maxTempCelsius: max(maxTempC, startTempC + 5.0)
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
        .frame(width: 540, height: 570)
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
            // Live curve preview chart
            curveChartCard

            // Temperature thresholds
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("起始提速温度")
                            .font(.callout.weight(.medium))
                        Text("低于此温度时维持最低转速 (\(liveFan.roundedMinRPM) RPM)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(unit.format(startTempC))
                        .font(.callout.bold().monospacedDigit())
                        .frame(width: 52, alignment: .trailing)
                    Stepper("", value: Binding(
                        get: { startTempC },
                        set: { newVal in
                            startTempC = min(max(newVal, 25), 90)
                            if maxTempC < startTempC + 5 {
                                maxTempC = min(startTempC + 5, 100)
                            }
                        }
                    ), in: 25...90, step: 1)
                    .labelsHidden()
                }

                Slider(
                    value: Binding(
                        get: { startTempC },
                        set: { newVal in
                            startTempC = min(max(newVal, 25), 90)
                            if maxTempC < startTempC + 5 {
                                maxTempC = min(startTempC + 5, 100)
                            }
                        }
                    ),
                    in: 25...90,
                    step: 1
                )

                Divider()

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("达到满速温度")
                            .font(.callout.weight(.medium))
                        Text("达到或超过此温度时全速运转 (\(liveFan.roundedMaxRPM) RPM)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(unit.format(maxTempC))
                        .font(.callout.bold().monospacedDigit())
                        .frame(width: 52, alignment: .trailing)
                    Stepper("", value: Binding(
                        get: { maxTempC },
                        set: { newVal in
                            maxTempC = min(max(newVal, startTempC + 5), 100)
                        }
                    ), in: (startTempC + 5)...100, step: 1)
                    .labelsHidden()
                }

                Slider(
                    value: Binding(
                        get: { maxTempC },
                        set: { newVal in
                            maxTempC = min(max(newVal, startTempC + 5), 100)
                        }
                    ),
                    in: (startTempC + 5)...100,
                    step: 1
                )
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
                .frame(height: 155)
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
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("实时温控曲线预览")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let sensor = selectedSensor {
                    Text("\(sensor.name) \(unit.format(sensor.celsius, decimals: 1)) → \(Int(previewComputedRPM.rounded())) RPM")
                        .font(.caption.bold().monospacedDigit())
                        .foregroundStyle(Color.accentColor)
                }
            }

            Canvas { ctx, size in
                let padL: CGFloat = 40
                let padR: CGFloat = 14
                let padT: CGFloat = 12
                let padB: CGFloat = 22
                let plotW = max(size.width - padL - padR, 10)
                let plotH = max(size.height - padT - padB, 10)

                let minTempAxis: Double = 20.0
                let maxTempAxis: Double = 105.0
                let minRPMAxis: Double = liveFan.minRPM
                let maxRPMAxis: Double = max(liveFan.maxRPM, liveFan.minRPM + 500)

                func pt(temp: Double, rpm: Double) -> CGPoint {
                    let tx = min(max((temp - minTempAxis) / (maxTempAxis - minTempAxis), 0), 1)
                    let ty = min(max((rpm - minRPMAxis) / (maxRPMAxis - minRPMAxis), 0), 1)
                    return CGPoint(
                        x: padL + CGFloat(tx) * plotW,
                        y: padT + (1.0 - CGFloat(ty)) * plotH
                    )
                }

                // Grid lines
                var grid = Path()
                for frac in [0.0, 0.5, 1.0] {
                    let y = padT + CGFloat(frac) * plotH
                    grid.move(to: CGPoint(x: padL, y: y))
                    grid.addLine(to: CGPoint(x: padL + plotW, y: y))
                }
                ctx.stroke(grid, with: .color(.secondary.opacity(0.18)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))

                // Curve points
                let p0 = pt(temp: minTempAxis, rpm: minRPMAxis)
                let p1 = pt(temp: startTempC, rpm: minRPMAxis)
                let p2 = pt(temp: maxTempC, rpm: maxRPMAxis)
                let p3 = pt(temp: maxTempAxis, rpm: maxRPMAxis)

                // Shaded area under curve
                var area = Path()
                area.move(to: CGPoint(x: p0.x, y: padT + plotH))
                area.addLine(to: p0)
                area.addLine(to: p1)
                area.addLine(to: p2)
                area.addLine(to: p3)
                area.addLine(to: CGPoint(x: p3.x, y: padT + plotH))
                area.closeSubpath()
                ctx.fill(
                    area,
                    with: .linearGradient(
                        Gradient(colors: [Color.accentColor.opacity(0.28), Color.accentColor.opacity(0.03)]),
                        startPoint: CGPoint(x: 0, y: padT),
                        endPoint: CGPoint(x: 0, y: padT + plotH)
                    )
                )

                // Curve stroke
                var curve = Path()
                curve.move(to: p0)
                curve.addLine(to: p1)
                curve.addLine(to: p2)
                curve.addLine(to: p3)
                ctx.stroke(curve, with: .color(.accentColor), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))

                // Start & Max anchor dots
                for anchor in [p1, p2] {
                    let dotRect = CGRect(x: anchor.x - 3.5, y: anchor.y - 3.5, width: 7, height: 7)
                    ctx.fill(Path(ellipseIn: dotRect), with: .color(.accentColor))
                }

                // Live temperature marker
                if let sensor = selectedSensor {
                    let livePt = pt(temp: sensor.celsius, rpm: previewComputedRPM)
                    var vline = Path()
                    vline.move(to: CGPoint(x: livePt.x, y: padT))
                    vline.addLine(to: CGPoint(x: livePt.x, y: padT + plotH))
                    ctx.stroke(vline, with: .color(.orange.opacity(0.6)), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))

                    let halo = CGRect(x: livePt.x - 7, y: livePt.y - 7, width: 14, height: 14)
                    ctx.fill(Path(ellipseIn: halo), with: .color(.orange.opacity(0.25)))
                    let dot = CGRect(x: livePt.x - 4, y: livePt.y - 4, width: 8, height: 8)
                    ctx.fill(Path(ellipseIn: dot), with: .color(.orange))
                }

                // Axis labels
                let maxLabel = Text("\(liveFan.roundedMaxRPM)").font(.system(size: 9).monospacedDigit()).foregroundColor(.secondary)
                let minLabel = Text("\(liveFan.roundedMinRPM)").font(.system(size: 9).monospacedDigit()).foregroundColor(.secondary)
                ctx.draw(maxLabel, at: CGPoint(x: padL - 4, y: padT + 2), anchor: .trailing)
                ctx.draw(minLabel, at: CGPoint(x: padL - 4, y: padT + plotH - 2), anchor: .trailing)

                for t in [30.0, 50.0, 70.0, 90.0] {
                    let xp = pt(temp: t, rpm: minRPMAxis).x
                    let lbl = Text(unit.format(t)).font(.system(size: 9).monospacedDigit()).foregroundColor(.secondary)
                    ctx.draw(lbl, at: CGPoint(x: xp, y: padT + plotH + 11), anchor: .center)
                }
            }
            .frame(height: 112)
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
