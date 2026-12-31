import AppKit
import MacSaberCore
import MacSaberShared
import SwiftUI

public enum BatteryPopoverTab: String, CaseIterable, Identifiable {
    case appEnergy
    case batteryControl

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .appEnergy: return "耗电统计"
        case .batteryControl: return "电池状态"
        }
    }
}

public struct BatteryPopoverView: View {
    @ObservedObject private var configStore = ConfigStore.shared
    @ObservedObject public var controller: BatteryChargeController
    @ObservedObject private var energyMonitor: BatteryAppEnergyMonitor
    public let onOpenSettings: () -> Void
    public let onMenuStateChanged: () -> Void

    @State private var selectedTab: BatteryPopoverTab = .appEnergy
    @State private var energyWindow: BatteryAppEnergyWindow = .realtime
    @State private var hoveredAppID: String?
    @State private var showControlInfo = false
    @State private var showUninstallConfirm = false

    public init(
        controller: BatteryChargeController,
        onOpenSettings: @escaping () -> Void,
        onMenuStateChanged: @escaping () -> Void = {}
    ) {
        self.controller = controller
        self._energyMonitor = ObservedObject(wrappedValue: controller.appEnergyMonitor)
        self.onOpenSettings = onOpenSettings
        self.onMenuStateChanged = onMenuStateChanged
    }

    private var snap: BatterySnapshot { controller.snapshot }

    public var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            if !snap.hasBattery {
                noBatteryView
            } else {
                Picker("", selection: $selectedTab) {
                    ForEach(BatteryPopoverTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)

                switch selectedTab {
                case .appEnergy:
                    appEnergyTabView
                case .batteryControl:
                    batteryControlTabView
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(width: 296)
        .alert("确认卸载充电控制插件？", isPresented: $showUninstallConfirm) {
            Button("取消", role: .cancel) {}
            Button("卸载并恢复默认充电", role: .destructive) {
                controller.uninstallHelper()
            }
        } message: {
            Text("卸载前会自动恢复 Mac 正常充电与电源适配器供电状态，卸载过程需要输入管理员密码。")
        }
    }

    // MARK: - Tab 1: Power-Consuming Apps Statistics

    private var activeEnergyItems: [AppEnergyUsage] {
        switch energyWindow {
        case .realtime:
            return energyMonitor.realtimeItems
        case .cumulative:
            return energyMonitor.cumulativeItems
        }
    }

    private var energySummaryText: String {
        switch energyWindow {
        case .realtime:
            if energyMonitor.isHardwareEnergyAvailable {
                return "应用合计 \(AppEnergyUsage.formatPower(watts: energyMonitor.totalRealtimeWatts))"
            }
            return "按 CPU 与唤醒估算"
        case .cumulative:
            if energyMonitor.isHardwareEnergyAvailable {
                return "累计 \(AppEnergyUsage.formatEnergy(milliwattHours: energyMonitor.totalCumulativeMWh))"
            }
            return "本次运行累计"
        }
    }

    private var appEnergyTabView: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Compact battery + system power summary strip
            HStack(spacing: 8) {
                Circle()
                    .fill(progressBarColor)
                    .frame(width: 7, height: 7)

                Text(snap.percentageText)
                    .font(.system(size: 13.5, weight: .semibold).monospacedDigit())

                Text("·")
                    .foregroundStyle(.secondary)

                Text(snap.isExternalConnected ? (snap.isCharging ? "充电中" : "适配器供电") : "电池供电")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text(snap.powerText)
                    .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.primary.opacity(0.85))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.secondary.opacity(0.10))
            )

            // Time-window switcher + total metric
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    ForEach(BatteryAppEnergyWindow.allCases) { window in
                        let isSelected = energyWindow == window
                        Button {
                            energyWindow = window
                        } label: {
                            Text(window.title)
                                .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3.5)
                                .background(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(isSelected ? Color.secondary.opacity(0.22) : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.secondary.opacity(0.10))
                )

                Spacer(minLength: 4)

                Text(energySummaryText)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            // Ranked app energy list
            Group {
                if energyWindow == .realtime && energyMonitor.isWarmingUp && activeEnergyItems.isEmpty {
                    VStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在采集应用耗电数据...")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if activeEnergyItems.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "leaf.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(.green.opacity(0.8))
                        Text("当前暂无明显耗电应用")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    let maxShare = max(activeEnergyItems.first?.sharePercent ?? 1, 1)
                    ScrollView(.vertical, showsIndicators: true) {
                        LazyVStack(spacing: 6) {
                            ForEach(activeEnergyItems) { item in
                                appEnergyRow(item: item, maxShare: maxShare)
                            }
                        }
                        .padding(.trailing, 2)
                    }
                }
            }
            .frame(height: 316)

            Divider()
                .padding(.vertical, 1)

            // Footer: Refresh + hint + Settings gear
            HStack(spacing: 8) {
                Button {
                    energyMonitor.refreshNow()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help("立即刷新耗电统计")

                Spacer()

                Text(energyWindow == .realtime ? "实时统计（近 18 秒）" : "运行中应用累计能耗")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    onOpenSettings()
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help("打开电池与充电设置")
            }
        }
    }

    private func appEnergyRow(item: AppEnergyUsage, maxShare: Double) -> some View {
        let ratio = min(max(item.sharePercent / maxShare, 0.04), 1.0)
        let valueText = energyWindow == .realtime ? item.realtimeValueText : item.cumulativeValueText
        let barColor = energyBarColor(for: item.sharePercent)

        return HStack(spacing: 8) {
            Image(nsImage: energyMonitor.icon(for: item))
                .resizable()
                .interpolation(.high)
                .frame(width: 20, height: 20)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))

            VStack(alignment: .leading, spacing: 3.5) {
                HStack(spacing: 4) {
                    Text(item.displayName)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.92))
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if item.processCount > 1 {
                        Text("×\(item.processCount)")
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 4)

                    Text(valueText)
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.primary.opacity(0.88))

                    Text(item.shareText)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 30, alignment: .trailing)
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.secondary.opacity(0.18))
                        Capsule()
                            .fill(barColor)
                            .frame(width: max(3, geo.size.width * ratio))
                    }
                }
                .frame(height: 3.5)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(hoveredAppID == item.id ? Color.secondary.opacity(0.12) : Color.clear)
        )
        .onHover { hovering in
            hoveredAppID = hovering ? item.id : (hoveredAppID == item.id ? nil : hoveredAppID)
        }
        .help(appTooltip(for: item))
        .contextMenu {
            if let pid = item.primaryPID, let app = NSRunningApplication(processIdentifier: pid) {
                Button("切换到 \(item.displayName)") {
                    app.activate(options: [.activateIgnoringOtherApps])
                }
            }
            if let bundlePath = item.bundlePath {
                Button("在访达中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: bundlePath)])
                }
            }
        }
    }

    private func energyBarColor(for sharePercent: Double) -> Color {
        if sharePercent >= 45 {
            return .orange
        }
        if sharePercent >= 25 {
            return Color(red: 0.92, green: 0.62, blue: 0.16)
        }
        return Color(red: 0.30, green: 0.67, blue: 0.24)
    }

    private func appTooltip(for item: AppEnergyUsage) -> String {
        var parts: [String] = [item.displayName]
        if energyWindow == .realtime {
            parts.append("功耗: \(item.realtimeValueText)")
            if item.cpuPercent >= 0.1 {
                parts.append(String(format: "CPU: %.1f%%", item.cpuPercent))
            }
        } else {
            parts.append("累计能耗: \(item.cumulativeValueText)")
        }
        parts.append("占比: \(item.shareText)")
        if item.processCount > 1 {
            parts.append("含 \(item.processCount) 个进程")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Tab 2: Battery Status & Charging Control (Original View)

    private var batteryControlTabView: some View {
        VStack(alignment: .leading, spacing: 11) {
            // Top dual-thumb charge limit range slider
            BatteryRangeSlider(
                lowerLimit: $configStore.config.battery.lowerLimit,
                upperLimit: $configStore.config.battery.upperLimit,
                currentPercentage: snap.percentage,
                isInteractive: true
            )
            .padding(.top, 2)

            // Charging control master switch + info icon
            HStack(spacing: 6) {
                Text("充电控制")
                    .font(.system(size: 13.5, weight: .medium))

                Button {
                    showControlInfo.toggle()
                } label: {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Color(nsColor: .systemBlue).opacity(0.85))
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showControlInfo, arrowEdge: .trailing) {
                    controlInfoPopover
                        .sabeeerDisableFocusRing()
                }

                Spacer()

                Toggle("", isOn: Binding(
                    get: { configStore.config.battery.chargingControlEnabled },
                    set: { newValue in
                        controller.setChargingControlEnabled(newValue, onStateChanged: onMenuStateChanged)
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            // Battery percentage + thin green progress bar
            VStack(spacing: 7) {
                HStack {
                    Text("电池电量")
                        .font(.system(size: 13.5))
                    Spacer()
                    Text(snap.percentageText)
                        .font(.system(size: 13.5, weight: .medium).monospacedDigit())
                }

                GeometryReader { geo in
                    let pct = CGFloat(min(max(snap.percentage, 0), 100)) / 100.0
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.secondary.opacity(0.24))
                        Capsule()
                            .fill(progressBarColor)
                            .frame(width: max(4, geo.size.width * pct))
                    }
                }
                .frame(height: 5)
            }

            // Compact live status / warning banner when relevant
            if configStore.config.battery.chargingControlEnabled || controller.errorMessage != nil {
                statusPillRow
            }

            // 10 battery telemetry rows matching clean macOS layout
            VStack(spacing: 7) {
                metricRow("当前容量", snap.currentCapacityText)
                metricRow("全负荷容量", snap.fullChargeCapacityText)
                metricRow("设计容量", snap.designCapacityText)
                metricRow("循环次数", snap.cycleCountText)
                metricRow("电池健康", snap.healthText)
                metricRow("电池温度", snap.temperatureText)
                metricRow("充电功率", snap.powerText)
                metricRow("充满时间", snap.timeToFullText)
                metricRow("电源", snap.powerSourceText)
                metricRow("剩余使用时间", snap.timeRemainingText)
            }
            .padding(.top, 2)

            Divider()
                .padding(.vertical, 1)

            // Footer: Quick Top-up + Install/Uninstall Helper + Settings Gear
            HStack(spacing: 8) {
                if configStore.config.battery.chargingControlEnabled && snap.isExternalConnected {
                    Button {
                        controller.toggleTopUpToFull()
                        onMenuStateChanged()
                    } label: {
                        Image(systemName: controller.isToppingUp ? "bolt.slash.fill" : "bolt.fill")
                            .font(.system(size: 12.5))
                            .foregroundStyle(controller.isToppingUp ? Color.orange : Color.secondary)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help(controller.isToppingUp ? "取消临时充满" : "临时充满至 100%")
                } else {
                    Color.clear.frame(width: 24, height: 24)
                }

                Spacer()

                if controller.isBusyWithHelper {
                    ProgressView()
                        .controlSize(.small)
                        .padding(.horizontal, 14)
                } else if controller.helperInstalled {
                    Button("卸载插件") {
                        showUninstallConfirm = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                } else {
                    Button("安装插件") {
                        controller.installHelper()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                }

                Spacer()

                Button {
                    onOpenSettings()
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help("打开电池与充电设置")
            }
        }
    }

    private var progressBarColor: Color {
        if controller.activeMode == .thermalPaused {
            return .orange
        }
        if snap.percentage <= 15 {
            return .red
        }
        if snap.percentage <= 25 {
            return .orange
        }
        return Color(red: 0.30, green: 0.67, blue: 0.24)
    }

    private var statusPillRow: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(statusDotColor)
                .frame(width: 6, height: 6)

            if let err = controller.errorMessage, !err.isEmpty {
                Text(err)
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            } else {
                Text(statusPillText)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.secondary.opacity(0.10))
        )
    }

    private var statusPillText: String {
        if controller.activeMode == .charging && snap.isExternalConnected && !snap.isCharging && !snap.isFullyCharged {
            // Never claim "charging" when the hardware says otherwise.
            return "已接通电源 · 系统未在充电"
        }
        let effective = controller.effectiveUpperLimit
        let configured = configStore.config.battery.upperLimit
        if controller.isUsingNativeMCLOnlyForLimit && effective != configured {
            return "\(controller.activeMode.displayTitle) · 实际 \(effective)%"
        }
        return controller.activeMode.displayTitle
    }

    private var statusDotColor: Color {
        if controller.activeMode == .charging && snap.isExternalConnected && !snap.isCharging && !snap.isFullyCharged {
            return .orange
        }
        switch controller.activeMode {
        case .holdingAtLimit, .sailingWait: return .green
        case .charging, .toppingUp: return .blue
        case .forceDischarging: return .teal
        case .thermalPaused, .needsHelper: return .orange
        default: return .secondary
        }
    }

    private func metricRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 13))
                .foregroundStyle(.primary.opacity(0.9))
            Spacer()
            Text(value)
                .font(.system(size: 13).monospacedDigit())
                .foregroundStyle(.primary.opacity(0.9))
        }
    }

    private var controlInfoPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("充电区间控制说明")
                .font(.headline)
            Text("• 上限（上方滑块）：电量充至上限后停止继续充电，改由电源适配器直接供电。")
                .font(.caption)
            Text("• 下限（下方滑块）：停止充电后进入航行区间，电量低于下限时才重新启动充电，避免反复微充。")
                .font(.caption)
            Divider()
            Text("当前引擎：\(controller.backendSummary)")
                .font(.caption)
                .foregroundStyle(.secondary)
            if !controller.statusDetail.isEmpty {
                Text("当前状态：\(controller.statusDetail)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(width: 260)
    }

    private var noBatteryView: some View {
        VStack(spacing: 10) {
            Image(systemName: "powerplug.fill")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
            Text("未检测到内置电池")
                .font(.headline)
            Text("当前 Mac 为台式设备或无内置电池，充电限制功能仅适用于 MacBook。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("打开设置") {
                onOpenSettings()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
    }
}
