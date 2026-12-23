import MacSaberCore
import MacSaberShared
import SwiftUI

public struct BatteryPopoverView: View {
    @ObservedObject private var configStore = ConfigStore.shared
    @ObservedObject public var controller: BatteryChargeController
    public let onOpenSettings: () -> Void
    public let onMenuStateChanged: () -> Void

    @State private var showControlInfo = false
    @State private var showUninstallConfirm = false

    public init(
        controller: BatteryChargeController,
        onOpenSettings: @escaping () -> Void,
        onMenuStateChanged: @escaping () -> Void = {}
    ) {
        self.controller = controller
        self.onOpenSettings = onOpenSettings
        self.onMenuStateChanged = onMenuStateChanged
    }

    private var snap: BatterySnapshot { controller.snapshot }

    public var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            if !snap.hasBattery {
                noBatteryView
            } else {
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
