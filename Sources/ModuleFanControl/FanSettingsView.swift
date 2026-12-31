import AppKit
import MacSaberCore
import MacSaberShared
import SwiftUI

public struct FanSettingsView: View {
    @ObservedObject private var configStore = ConfigStore.shared
    @ObservedObject public var controller: FanControlController
    public let onMenuStateChanged: () -> Void
    /// 关闭态下由外部（模块注册表）重新开启「风扇与温控」模块。
    public let onEnableModule: (() -> Void)?

    @State private var editingFan: FanHardwareInfo?
    @State private var editingInitialRule: FanRuleConfig?
    @State private var selectedSensorCategory: ThermalSensorCategory? = nil
    @State private var sensorSearchText: String = ""
    @State private var showAllRawSensors: Bool = false

    @State private var showNewPresetSheet = false
    @State private var newPresetName = ""
    @State private var renamingPreset: FanPreset?
    @State private var renamePresetText = ""
    @State private var showUninstallConfirm = false

    public init(
        controller: FanControlController,
        onMenuStateChanged: @escaping () -> Void = {},
        onEnableModule: (() -> Void)? = nil
    ) {
        self.controller = controller
        self.onMenuStateChanged = onMenuStateChanged
        self.onEnableModule = onEnableModule
    }

    private var cfg: FanControlConfig { configStore.config.fanControl }
    private var snap: FanTelemetrySnapshot { controller.snapshot }
    private var unit: FanTemperatureUnit { cfg.temperatureUnit }

    private var menuBarSensorOptions: [ThermalSensorInfo] {
        var list = snap.primarySensors
        if let current = snap.sensor(for: cfg.menuBarSensorID),
           !list.contains(where: { $0.id == current.id }) {
            list.insert(current, at: 0)
        }
        return list
    }

    private var filteredSensors: [ThermalSensorInfo] {
        let base = showAllRawSensors ? snap.sensors : snap.primarySensors
        let byCategory: [ThermalSensorInfo]
        if let cat = selectedSensorCategory {
            byCategory = base.filter { $0.category == cat }
        } else {
            byCategory = base
        }
        let q = sensorSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return byCategory }
        return byCategory.filter {
            $0.name.lowercased().contains(q) || $0.rawKey.lowercased().contains(q)
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Top bar matching Sabeeer settings style
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("风扇与温控")
                        .font(.title2.bold())
                    Text("实时监测风扇转速与全机温度传感器，支持恒定转速、传感器曲线温控、预设切换与菜单栏显示。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if cfg.enabled {
                    if !snap.fans.isEmpty {
                        Button("全部自动") {
                            controller.applyAutoPreset()
                            onMenuStateChanged()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("全速散热") {
                            controller.applyFullBlastPreset()
                            onMenuStateChanged()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                } else if let onEnableModule {
                    Button("开启风扇与温控") {
                        onEnableModule()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                helperStatusBadge
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let msg = controller.feedbackMessage {
                        banner(text: msg, icon: "checkmark.circle.fill", color: .green) {
                            controller.feedbackMessage = nil
                        }
                    }

                    if let err = controller.errorMessage {
                        banner(text: err, icon: "exclamationmark.triangle.fill", color: .orange) {
                            controller.errorMessage = nil
                        }
                    }

                    if !controller.conflictingApps.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .foregroundStyle(.yellow)
                            Text("检测到 \(controller.conflictingApps.joined(separator: "、")) 正在运行：只读监控完全不受影响，但同时使用多个软件修改风扇转速会产生冲突，建议仅保留一个软件执行控速。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.yellow.opacity(0.12))
                        )
                    }

                    if controller.overheatProtectionActive {
                        HStack(spacing: 8) {
                            Image(systemName: "flame.fill")
                                .foregroundStyle(.red)
                            Text("已触发高温安全保护（≥ \(unit.format(Double(cfg.overheatFailsafeCelsius)))），风扇已自动移交系统全速散热。")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.red)
                            Spacer()
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.red.opacity(0.12))
                        )
                    }

                    // Section 1: SMC Helper Management (Privileged Helper Permission)
                    sectionHeader(title: "SMC 控制插件与安全保护（权限状态）", symbol: "lock.shield", badgeColor: .teal)
                    helperManagementCard

                    // Section 2: Fans
                    sectionHeader(title: "风扇转速与控制", symbol: "fanblades.fill", badgeColor: .blue)
                    fansCard

                    // Section 3: Presets
                    sectionHeader(title: "温控预设方案", symbol: "slider.horizontal.3", badgeColor: .purple)
                    presetsCard

                    // Section 4: Temperature Sensors
                    sectionHeader(title: "实时温度传感器", symbol: "thermometer.medium", badgeColor: .orange)
                    sensorsCard

                    // Section 5: Menu Bar & General
                    sectionHeader(title: "菜单栏显示与通用设置", symbol: "menubar.rectangle", badgeColor: .pink)
                    menuBarAndGeneralCard
                }
                .padding(20)
            }
        }
        .onAppear {
            guard cfg.enabled else { return }
            controller.pollOnce(forceApply: false)
            controller.refreshHelperStatus()
        }
        .sheet(item: $editingFan) { fan in
            let rule = editingInitialRule ?? cfg.rule(for: fan.index)
            FanRuleEditorSheet(controller: controller, fan: fan, initialRule: rule) { updated in
                controller.updateRule(updated)
                onMenuStateChanged()
            }
            .sabeeerDisableFocusRing()
        }
        .sheet(isPresented: $showNewPresetSheet) {
            savePresetSheet
                .sabeeerDisableFocusRing()
        }
        .sheet(item: $renamingPreset) { preset in
            renamePresetSheet(preset)
                .sabeeerDisableFocusRing()
        }
        .alert("确认卸载 SMC 控制插件？", isPresented: $showUninstallConfirm) {
            Button("取消", role: .cancel) {}
            Button("卸载并恢复默认", role: .destructive) {
                controller.uninstallHelper()
                onMenuStateChanged()
            }
        } message: {
            Text("卸载前将自动恢复所有风扇为系统自动控制，并恢复电池默认充电状态（两个模块共用此插件），卸载需要输入管理员密码。")
        }
    }

    // MARK: - Section 1: Fans Card

    private var fansCard: some View {
        cardContainer {
            if !cfg.enabled {
                HStack(spacing: 12) {
                    Image(systemName: "power")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("模块已关闭")
                            .font(.headline)
                        Text("在设置侧边栏重新开启「风扇与温控」后，将恢复实时风扇转速与温度传感器监控。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.vertical, 6)
            } else if snap.fans.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: "leaf.fill")
                        .font(.title2)
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("未检测到硬件风扇")
                            .font(.headline)
                        Text("当前机型（\(snap.hardwareModel.isEmpty ? "Mac" : snap.hardwareModel) · \(snap.cpuBrand)）可能为无风扇被动散热设计，您仍可使用下方的实时温度传感器监控和菜单栏温度显示。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.vertical, 6)
            } else {
                VStack(spacing: 12) {
                    ForEach(snap.fans) { fan in
                        fanRow(fan)
                        if fan.index != snap.fans.last?.index {
                            Divider()
                        }
                    }
                }
            }
        }
    }

    private func fanRow(_ fan: FanHardwareInfo) -> some View {
        let isAuto = cfg.activePresetID == FanPreset.builtinAutoID ||
            (cfg.activePresetID != FanPreset.builtinFullBlastID && cfg.rule(for: fan.index).mode == .auto)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(FanColorPalette.speedColor(ratio: fan.speedRatio).opacity(0.14))
                        .frame(width: 36, height: 36)
                    Image(systemName: "fanblades.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(FanColorPalette.speedColor(ratio: fan.speedRatio))
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(fan.name)
                            .font(.headline)
                        if fan.hardwareModeManual {
                            Text("SMC 手动")
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(Color.orange.opacity(0.15)))
                                .foregroundStyle(.orange)
                        } else {
                            Text("SMC 自动")
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(Color.green.opacity(0.15)))
                                .foregroundStyle(.green)
                        }
                    }
                    Text(controller.ruleSummaryText(for: fan))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Text(fan.rpmText)
                        .font(.title3.bold().monospacedDigit())
                    if let target = controller.computedTargetRPMs[fan.index] {
                        Text("目标 \(target) RPM")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else {
                        Text("范围 \(fan.roundedMinRPM) – \(fan.roundedMaxRPM)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 6) {
                    if !isAuto {
                        Button("自动") {
                            controller.setFanToAuto(fanIndex: fan.index)
                            onMenuStateChanged()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    Button("自定义...") {
                        editingInitialRule = cfg.rule(for: fan.index)
                        editingFan = fan
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

            // Visual RPM bar
            VStack(spacing: 4) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.secondary.opacity(0.15))
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [
                                        FanColorPalette.speedColor(ratio: max(0, fan.speedRatio - 0.15)),
                                        FanColorPalette.speedColor(ratio: fan.speedRatio),
                                    ],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: max(8, geo.size.width * fan.speedRatio))
                    }
                }
                .frame(height: 7)

                HStack {
                    Text("最低 \(fan.roundedMinRPM) RPM")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Text("\(Int((fan.speedRatio * 100).rounded()))%")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("最高 \(fan.roundedMaxRPM) RPM")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    // MARK: - Section 2: Presets Card

    private var presetsCard: some View {
        cardContainer {
            if !cfg.enabled {
                HStack(spacing: 12) {
                    Image(systemName: "power")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("模块已关闭")
                            .font(.headline)
                        Text("温控预设已停用，重新开启「风扇与温控」后可切换与管理预设方案。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.vertical, 6)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("当前生效：\(controller.activePresetDisplayName)")
                        .font(.callout.weight(.medium))
                    Spacer()
                    Button {
                        newPresetName = ""
                        showNewPresetSheet = true
                    } label: {
                        Label("保存当前方案为预设", systemImage: "plus")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 10)], spacing: 10) {
                    presetTile(
                        title: "自动",
                        subtitle: "macOS 原生温控",
                        icon: "sparkles",
                        isActive: cfg.activePresetID == FanPreset.builtinAutoID,
                        isDeletable: false,
                        onSelect: {
                            controller.applyAutoPreset()
                            onMenuStateChanged()
                        },
                        onDelete: {}
                    )

                    presetTile(
                        title: "全速散热",
                        subtitle: "全部风扇 100% 满速",
                        icon: "wind",
                        isActive: cfg.activePresetID == FanPreset.builtinFullBlastID,
                        isDeletable: false,
                        onSelect: {
                            controller.applyFullBlastPreset()
                            onMenuStateChanged()
                        },
                        onDelete: {}
                    )

                    ForEach(cfg.presets) { preset in
                        presetTile(
                            title: preset.name,
                            subtitle: presetSubtitle(preset),
                            icon: "slider.horizontal.3",
                            isActive: cfg.activePresetID == preset.id.uuidString,
                            isDeletable: true,
                            onSelect: {
                                controller.applyPreset(preset)
                                onMenuStateChanged()
                            },
                            onDelete: {
                                controller.deletePreset(id: preset.id)
                                onMenuStateChanged()
                            }
                        )
                        .contextMenu {
                            Button("应用预设") {
                                controller.applyPreset(preset)
                                onMenuStateChanged()
                            }
                            Button("用当前风扇规则更新此预设") {
                                controller.overwritePresetWithCurrent(id: preset.id)
                                onMenuStateChanged()
                            }
                            Button("重命名...") {
                                renamePresetText = preset.name
                                renamingPreset = preset
                            }
                            Divider()
                            Button("删除预设", role: .destructive) {
                                controller.deletePreset(id: preset.id)
                                onMenuStateChanged()
                            }
                        }
                    }
                }
                }
            }
        }
    }

    private func presetSubtitle(_ preset: FanPreset) -> String {
        guard let first = preset.rules.first else { return "自动" }
        switch first.mode {
        case .auto:
            return "自动"
        case .constantRPM:
            return "恒定 \(first.constantRPM) RPM"
        case .sensorBased:
            let bounds = FanCurveMath.summaryTempBounds(for: first.resolvedCurvePoints)
            let startStr = unit.format(bounds.startTemp)
            let maxStr = unit.format(bounds.maxTemp)
            let styleTag = first.curveStyle == .smooth ? "曲线" : "折线"
            return "\(styleTag) \(startStr)–\(maxStr)"
        }
    }

    private func presetTile(
        title: String,
        subtitle: String,
        icon: String,
        isActive: Bool,
        isDeletable: Bool,
        onSelect: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Button(action: onSelect) {
                HStack(spacing: 8) {
                    Image(systemName: isActive ? "checkmark.circle.fill" : icon)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(isActive ? Color.accentColor : .secondary)
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(.plain)

            if isDeletable {
                Button(action: onDelete) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary.opacity(0.65))
                }
                .buttonStyle(.plain)
                .help("删除此预设")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isActive ? Color.accentColor.opacity(0.12) : Color(nsColor: .windowBackgroundColor).opacity(0.7))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(isActive ? Color.accentColor.opacity(0.6) : Color.secondary.opacity(0.16), lineWidth: 1)
                )
        )
    }

    private var savePresetSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("保存当前风扇方案为预设")
                .font(.headline)
            Text("将当前所有风扇的控制规则保存为可一键切换的预设。")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("输入预设名称（例如：夜间静音、编译散热）", text: $newPresetName)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { showNewPresetSheet = false }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    controller.saveCurrentAsPreset(name: newPresetName)
                    onMenuStateChanged()
                    showNewPresetSheet = false
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
    }

    private func renamePresetSheet(_ preset: FanPreset) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("重命名预设")
                .font(.headline)
            TextField("输入新名称", text: $renamePresetText)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { renamingPreset = nil }
                    .keyboardShortcut(.cancelAction)
                Button("确定") {
                    controller.renamePreset(id: preset.id, newName: renamePresetText)
                    onMenuStateChanged()
                    renamingPreset = nil
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(renamePresetText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 340)
    }

    // MARK: - Section 3: Temperature Sensors Card

    private var sensorsCard: some View {
        cardContainer {
            if !cfg.enabled {
                HStack(spacing: 12) {
                    Image(systemName: "thermometer.medium")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("模块已关闭，已停止读取温度传感器")
                            .font(.headline)
                        Text("重新开启「风扇与温控」后将恢复实时温度传感器监控与菜单栏温度显示。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.vertical, 6)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                // Core Summary Tiles
                if !snap.summarySensors.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), spacing: 8)], spacing: 8) {
                        ForEach(snap.summarySensors) { sensor in
                            let isPinned = cfg.menuBarSensorID == sensor.id
                            Button {
                                configStore.config.fanControl.menuBarSensorID = sensor.id
                                onMenuStateChanged()
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 4) {
                                        Image(systemName: sensor.category.symbolName)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                        Text(sensor.name)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        Spacer()
                                        if isPinned {
                                            Image(systemName: "pin.fill")
                                                .font(.system(size: 9))
                                                .foregroundStyle(Color.accentColor)
                                        }
                                    }
                                    Text(unit.format(sensor.celsius, decimals: 1))
                                        .font(.title3.bold().monospacedDigit())
                                        .foregroundStyle(FanColorPalette.temperatureColor(celsius: sensor.celsius))
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(isPinned ? Color.accentColor.opacity(0.08) : Color(nsColor: .windowBackgroundColor).opacity(0.65))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .stroke(isPinned ? Color.accentColor.opacity(0.45) : Color.secondary.opacity(0.14), lineWidth: 1)
                                        )
                                )
                            }
                            .buttonStyle(.plain)
                            .help("点击将此传感器设为菜单栏显示温度")
                        }
                    }
                }

                // Filter & Search bar
                HStack(spacing: 8) {
                    TextField("搜索传感器名称或 SMC/HID Key...", text: $sensorSearchText)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 240)

                    Spacer()

                    Toggle("全部底层传感器 (\(snap.sensors.count))", isOn: $showAllRawSensors)
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                }

                // Category filter pills
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        categoryFilterPill(title: "全部", category: nil)
                        ForEach(ThermalSensorCategory.allCases) { cat in
                            categoryFilterPill(title: cat.displayName, category: cat)
                        }
                    }
                }

                // Sensor table
                if filteredSensors.isEmpty {
                    Text("未找到匹配的传感器")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 16)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(filteredSensors) { sensor in
                                sensorRow(sensor)
                            }
                        }
                    }
                    .frame(maxHeight: 260)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color(nsColor: .textBackgroundColor).opacity(0.6))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(Color.secondary.opacity(0.14), lineWidth: 1)
                            )
                    )
                }
                }
            }
        }
    }

    private func categoryFilterPill(title: String, category: ThermalSensorCategory?) -> some View {
        let isSelected = selectedSensorCategory == category
        return Button {
            selectedSensorCategory = category
        } label: {
            Text(title)
                .font(.caption.weight(isSelected ? .semibold : .regular))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    Capsule()
                        .fill(isSelected ? Color.accentColor : Color.secondary.opacity(0.12))
                )
                .foregroundStyle(isSelected ? .white : .primary)
        }
        .buttonStyle(.plain)
    }

    private func sensorRow(_ sensor: ThermalSensorInfo) -> some View {
        let isMenuBarSensor = cfg.menuBarSensorID == sensor.id
        return HStack(spacing: 10) {
            Image(systemName: sensor.category.symbolName)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 1) {
                Text(sensor.name)
                    .font(.callout)
                    .lineLimit(1)
                Text(sensor.rawKey)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Spacer()

            Text(unit.format(sensor.celsius, decimals: 1))
                .font(.callout.bold().monospacedDigit())
                .foregroundStyle(FanColorPalette.temperatureColor(celsius: sensor.celsius))
                .frame(width: 58, alignment: .trailing)

            Button {
                configStore.config.fanControl.menuBarSensorID = sensor.id
                onMenuStateChanged()
            } label: {
                Image(systemName: isMenuBarSensor ? "pin.fill" : "pin")
                    .font(.caption)
                    .foregroundStyle(isMenuBarSensor ? Color.accentColor : .secondary)
            }
            .buttonStyle(.plain)
            .help(isMenuBarSensor ? "当前已设为菜单栏显示" : "设为菜单栏显示传感器")

            if let primaryFan = snap.fans.first {
                Button {
                    var rule = cfg.rule(for: primaryFan.index)
                    rule.mode = .sensorBased
                    rule.sensorID = sensor.id
                    editingInitialRule = rule
                    editingFan = primaryFan
                } label: {
                    Image(systemName: "fanblades")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("使用此传感器控制风扇")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(isMenuBarSensor ? Color.accentColor.opacity(0.06) : Color.clear)
    }

    // MARK: - Section 4: Menu Bar & General Card

    private var menuBarAndGeneralCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 24) {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle("在菜单栏显示风扇转速与温度", isOn: Binding(
                            get: { configStore.config.fanControl.showInMenuBar },
                            set: { newVal in
                                configStore.config.fanControl.showInMenuBar = newVal
                                onMenuStateChanged()
                            }
                        ))
                        .toggleStyle(.switch)

                        Toggle("彩色温度指示", isOn: $configStore.config.fanControl.coloredMenuBarIcon)
                            .toggleStyle(.checkbox)
                            .disabled(!cfg.showInMenuBar)

                        Toggle("退出 Sabeeer 时自动恢复风扇为系统控制", isOn: $configStore.config.fanControl.restoreAutoOnQuit)
                            .toggleStyle(.checkbox)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Text("状态栏样式")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .frame(width: 72, alignment: .leading)
                            Picker("", selection: $configStore.config.fanControl.menuBarStyle) {
                                ForEach(FanMenuBarDisplayStyle.allCases, id: \.self) { style in
                                    Text(style.displayName).tag(style)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 170)
                            .disabled(!cfg.showInMenuBar)
                        }

                        // Live menu bar preview
                        HStack(spacing: 10) {
                            Text("实时预览")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(width: 72, alignment: .leading)
                            let previewImg = FanStatusBarController.renderStatusBarImage(snapshot: snap, config: cfg)
                            Image(nsImage: previewImg)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 3)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(Color(nsColor: .windowBackgroundColor))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
                                        )
                                )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                Divider()

                // Fan & Sensor pickers for menu bar + units + refresh interval + overheat failsafe
                VStack(alignment: .leading, spacing: 10) {
                    if snap.fans.count > 1 {
                        HStack(spacing: 12) {
                            Text("菜单栏显示风扇")
                                .font(.callout)
                                .frame(width: 120, alignment: .leading)
                            Picker("", selection: $configStore.config.fanControl.menuBarFanIndex) {
                                ForEach(snap.fans) { fan in
                                    Text("\(fan.name) (\(fan.rpmText))").tag(fan.index)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 220)
                            Spacer()
                        }
                    }

                    HStack(spacing: 12) {
                        Text("菜单栏显示传感器")
                            .font(.callout)
                            .frame(width: 120, alignment: .leading)
                        Picker("", selection: $configStore.config.fanControl.menuBarSensorID) {
                            ForEach(menuBarSensorOptions) { sensor in
                                Text("\(sensor.name) (\(unit.format(sensor.celsius)))").tag(sensor.id)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 260)
                        Spacer()
                    }

                    HStack(spacing: 12) {
                        Text("温度单位")
                            .font(.callout)
                            .frame(width: 120, alignment: .leading)
                        Picker("", selection: $configStore.config.fanControl.temperatureUnit) {
                            ForEach(FanTemperatureUnit.allCases, id: \.self) { u in
                                Text(u.displayName).tag(u)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 220)
                        Spacer()
                    }

                    HStack(spacing: 12) {
                        Text("刷新频率")
                            .font(.callout)
                            .frame(width: 120, alignment: .leading)
                        Picker("", selection: $configStore.config.fanControl.pollIntervalSeconds) {
                            Text("1 秒（实时）").tag(1.0)
                            Text("2 秒（推荐）").tag(2.0)
                            Text("3 秒").tag(3.0)
                            Text("5 秒（省电）").tag(5.0)
                        }
                        .labelsHidden()
                        .frame(width: 160)
                        Spacer()
                    }

                    HStack(spacing: 12) {
                        Text("高温安全兜底")
                            .font(.callout)
                            .frame(width: 120, alignment: .leading)
                        Stepper(
                            "\(unit.format(Double(cfg.overheatFailsafeCelsius)))",
                            value: $configStore.config.fanControl.overheatFailsafeCelsius,
                            in: 85...105,
                            step: 1
                        )
                        .monospacedDigit()
                        .frame(width: 110, alignment: .leading)
                        Text("手动控速时若芯片峰值达到此温度，自动交还系统散热保护硬件。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                }
            }
        }
    }

    // MARK: - Section 5: SMC Helper Management Card

    private var helperManagementCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(helperCardTitle)
                            .font(.headline)
                        Text(cfg.enabled
                            ? "当前引擎：\(controller.backendSummary)"
                            : "模块关闭期间不会探测或管理 SMC 控制插件，重新开启「风扇与温控」后恢复。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if cfg.enabled {
                        Button("刷新") {
                            controller.pollOnce(forceApply: false)
                            controller.refreshHelperStatus()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        if controller.isBusyWithHelper {
                            ProgressView()
                                .controlSize(.small)
                        } else if controller.helperNeedsUpgrade {
                            Button("升级控制插件") {
                                controller.installOrUpgradeHelper()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        } else if controller.helperInstalled {
                            Button("重新安装") {
                                controller.installOrUpgradeHelper()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button("卸载插件", role: .destructive) {
                                showUninstallConfirm = true
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        } else {
                            Button("安装控制插件") {
                                controller.installOrUpgradeHelper()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    Text("说明：实时查看风扇转速与温度传感器无需任何额外权限；修改底层 AppleSMC 风扇控制寄存器（F*Md / F*Tg / FS!）需要与「充电限制」共用的管理员后台守护进程（v\(FanHelperClient.minimumSupportedVersion)+）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("多重硬件安全保障：严格限制在硬件最小/最大转速范围内；休眠前自动交还系统管理；守护进程内置防崩溃看门狗与高温自动恢复机制。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var helperCardTitle: String {
        guard cfg.enabled else { return "SMC 控制插件已停用" }
        if controller.helperRunning && !controller.helperNeedsUpgrade {
            return "SMC 控制插件正在运行（v\(controller.helperVersion)）"
        }
        if controller.helperNeedsUpgrade {
            return "SMC 控制插件需要升级（当前 v\(controller.helperVersion)）"
        }
        if controller.helperInstalled {
            return "SMC 控制插件已安装（未连接）"
        }
        return "尚未安装 SMC 控制插件（当前为只读监控）"
    }

    // MARK: - Reusable UI Components

    private var helperStatusBadge: some View {
        let enabled = cfg.enabled
        let dotColor: Color = enabled
            ? (controller.canWriteFanControl ? Color.green : (controller.helperNeedsUpgrade ? Color.orange : Color.blue))
            : Color.gray
        let label: String = enabled
            ? (controller.canWriteFanControl ? "控速插件就绪" : (controller.helperNeedsUpgrade ? "需升级插件" : "只读监控"))
            : "已关闭"
        return HStack(spacing: 6) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Capsule()
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay(Capsule().stroke(Color.secondary.opacity(0.2), lineWidth: 1))
        )
    }

    private func sectionHeader(title: String, symbol: String, badgeColor: Color) -> some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(badgeColor)
                    .frame(width: 22, height: 22)
                Image(systemName: symbol)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
            }
            Text(title)
                .font(.headline)
        }
    }

    private func cardContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.75))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color.secondary.opacity(0.14), lineWidth: 1)
                    )
            )
    }

    private func banner(text: String, icon: String, color: Color, onDismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(color)
            Text(text)
                .font(.caption)
            Spacer()
            Button("关闭", action: onDismiss)
                .buttonStyle(.borderless)
                .font(.caption)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(color.opacity(0.12))
        )
    }
}
