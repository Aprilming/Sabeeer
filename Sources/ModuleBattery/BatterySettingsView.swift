import AppKit
import MacSaberCore
import MacSaberShared
import SwiftUI

public struct BatterySettingsView: View {
    @ObservedObject private var configStore = ConfigStore.shared
    @ObservedObject public var controller: BatteryChargeController
    public let onMenuStateChanged: () -> Void

    @State private var showThermalHelp = false
    @State private var showSleepHelp = false
    @State private var showOverLimitHelp = false
    @State private var showSliderHelp = false
    @State private var showMagSafeHelp = false
    @State private var showUninstallConfirm = false

    public init(controller: BatteryChargeController, onMenuStateChanged: @escaping () -> Void = {}) {
        self.controller = controller
        self.onMenuStateChanged = onMenuStateChanged
    }

    private var cfg: BatteryConfig { configStore.config.battery }
    private var snap: BatterySnapshot { controller.snapshot }

    public var body: some View {
        VStack(spacing: 0) {
            // Top bar matching Sabeeer module settings
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("充电限制与电量")
                        .font(.title2.bold())
                    Text("设置充电上下限保护电池健康，支持热保护、主动放电与菜单栏实时电量显示。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if snap.hasBattery && cfg.chargingControlEnabled && snap.isExternalConnected {
                    Button(controller.isToppingUp ? "取消临时充满" : "临时充满至 100%") {
                        controller.toggleTopUpToFull()
                        onMenuStateChanged()
                    }
                    .buttonStyle(.bordered)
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

                    if !snap.hasBattery {
                        HStack(spacing: 10) {
                            Image(systemName: "powerplug.fill")
                                .font(.title3)
                                .foregroundStyle(.orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("未检测到内置电池，已禁止开启充电限制")
                                    .font(.callout.weight(.semibold))
                                Text("当前设备为台式 Mac（如 Mac mini / Mac Studio / iMac）或未安装电池，充电限制与电量控制仅适用于带电池的 MacBook。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("重新检测") {
                                controller.recheckBatteryAvailability {
                                    onMenuStateChanged()
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.orange.opacity(0.10))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(Color.orange.opacity(0.30), lineWidth: 1)
                        )
                    }

                    // Card 1: 控制插件与引擎状态（管理员权限）
                    sectionHeader(title: "控制插件与引擎（权限状态）", symbol: "lock.shield", badgeColor: .blue)
                    helperManagementCard
                        .disabled(!snap.hasBattery)
                        .opacity(snap.hasBattery ? 1.0 : 0.55)

                    // Card 2: 启动与显示 / 菜单栏显示
                    sectionHeader(title: "菜单栏与显示", symbol: "menubar.rectangle", badgeColor: .pink)
                    menuBarDisplayCard
                        .disabled(!snap.hasBattery)
                        .opacity(snap.hasBattery ? 1.0 : 0.55)

                    // Card 3: 自定义控制
                    sectionHeader(title: "自定义控制", symbol: "command", badgeColor: .orange)
                    customControlCard
                        .disabled(!snap.hasBattery)
                        .opacity(snap.hasBattery ? 1.0 : 0.55)

                    // Card 4: 电池与控制
                    sectionHeader(title: "电池与控制", symbol: "slider.horizontal.3", badgeColor: .purple)
                    batteryAndControlCard
                }
                .padding(20)
            }
        }
        .onAppear {
            controller.refreshSnapshot()
            controller.refreshHelperStatusAndEvaluate()
        }
        .alert("确认卸载充电控制插件？", isPresented: $showUninstallConfirm) {
            Button("取消", role: .cancel) {}
            Button("卸载并恢复默认充电", role: .destructive) {
                controller.uninstallHelper()
            }
        } message: {
            Text("卸载前将自动恢复系统正常充电与电源适配器供电状态，卸载需要输入管理员密码。")
        }
    }

    // MARK: - Section 1: Menu Bar Display

    private var menuBarDisplayCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 24) {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle("在菜单栏显示当前电量", isOn: Binding(
                            get: { configStore.config.battery.showInMenuBar },
                            set: { newValue in
                                configStore.config.battery.showInMenuBar = newValue
                                onMenuStateChanged()
                            }
                        ))
                        .toggleStyle(.switch)

                        Toggle("彩色状态栏", isOn: $configStore.config.battery.coloredMenuBarIcon)
                            .toggleStyle(.checkbox)
                            .disabled(!cfg.showInMenuBar)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Text("状态栏样式")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Picker("", selection: $configStore.config.battery.menuBarStyle) {
                                ForEach(BatteryMenuBarStyle.allCases, id: \.self) { style in
                                    Text(style.displayName).tag(style)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 150)
                            .disabled(!cfg.showInMenuBar)
                        }

                        // Live icon preview
                        if snap.hasBattery {
                            HStack(spacing: 8) {
                                Text("实时预览")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                let previewNSImage = BatteryStatusBarController.renderStatusBarImage(
                                    snapshot: snap,
                                    style: cfg.menuBarStyle,
                                    colored: cfg.coloredMenuBarIcon,
                                    mode: controller.activeMode
                                )
                                Image(nsImage: previewNSImage)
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
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    // MARK: - Section 2: Custom Control

    private var customControlCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 14) {
                // Row 1: Thermal protection
                HStack(spacing: 12) {
                    Toggle("热保护", isOn: $configStore.config.battery.thermalProtectionEnabled)
                        .toggleStyle(.checkbox)
                        .frame(width: 130, alignment: .leading)

                    Text("最高温度")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    TextField(
                        "",
                        value: Binding(
                            get: { min(max(configStore.config.battery.maxTemperatureCelsius, 30), 55) },
                            set: { newValue in
                                configStore.config.battery.maxTemperatureCelsius = min(max(newValue, 30), 55)
                            }
                        ),
                        format: .number
                    )
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.center)
                    .frame(width: 54)
                    .disabled(!cfg.thermalProtectionEnabled)

                    Stepper(
                        "",
                        value: Binding(
                            get: { min(max(configStore.config.battery.maxTemperatureCelsius, 30), 55) },
                            set: { newValue in
                                configStore.config.battery.maxTemperatureCelsius = min(max(newValue, 30), 55)
                            }
                        ),
                        in: 30...55
                    )
                    .labelsHidden()
                    .disabled(!cfg.thermalProtectionEnabled)

                    Text("°C (30–55)")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    helpButton(isPresented: $showThermalHelp) {
                        Text("当电池温度达到或超过设定最高温度时，自动暂停充电保护电芯健康；待电池温度回落 3°C 以下后自动恢复充电。")
                    }

                    Spacer()
                }

                // Row 2: Sleep behavior
                HStack(spacing: 12) {
                    Text("系统休眠时")
                        .frame(width: 130, alignment: .leading)

                    Picker("", selection: $configStore.config.battery.sleepBehavior) {
                        ForEach(BatterySleepBehavior.allCases, id: \.self) { behavior in
                            Text(behavior.displayName).tag(behavior)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 170)

                    helpButton(isPresented: $showSleepHelp) {
                        Text("配置 Mac 进入睡眠时的充电策略：\n• 保持现状：保持休眠前的充电限制状态。\n• 允许充电：休眠期间临时允许正常充电，唤醒后重新接管限制。\n• 禁止充电：休眠期间强制暂停充电（需安装控制插件）。")
                    }

                    Spacer()
                }

                // Row 3: Over-limit behavior
                HStack(spacing: 12) {
                    Text("电量超过上限时")
                        .frame(width: 130, alignment: .leading)

                    Picker("", selection: $configStore.config.battery.overLimitBehavior) {
                        ForEach(BatteryOverLimitBehavior.allCases, id: \.self) { behavior in
                            Text(behavior.displayName).tag(behavior)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 170)

                    helpButton(isPresented: $showOverLimitHelp) {
                        Text("当当前电量高于设定的充电上限且已接通电源时：\n• 保持不变：停止继续充电，改由电源适配器直接供电，保持当前电量。\n• 放电至上限：暂时切换为电池供电，直至电量回落至设定上限后再恢复适配器供电（需安装控制插件）。")
                    }

                    Spacer()
                }

                // Row 4: MagSafe LED synchronization
                HStack(spacing: 12) {
                    Toggle("同步 MagSafe 指示灯状态", isOn: $configStore.config.battery.controlMagSafeLED)
                        .toggleStyle(.checkbox)
                        .disabled(!controller.canControlMagSafeLED && !cfg.controlMagSafeLED)

                    helpButton(isPresented: $showMagSafeHelp) {
                        Text("在支持 MagSafe 3 指示灯控制的 MacBook 上（需安装控制插件）：达到充电上限停止充电时亮绿灯，充电中亮橙灯，关闭控制时恢复系统默认。")
                    }

                    if !controller.canControlMagSafeLED {
                        Text("（需安装插件且硬件支持）")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }

                    Spacer()
                }
            }
        }
    }

    // MARK: - Section 3: Battery & Control

    private var batteryAndControlCard: some View {
        cardContainer {
            if !snap.hasBattery {
                HStack(spacing: 12) {
                    Image(systemName: "powerplug.fill")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("未检测到内置电池")
                            .font(.headline)
                        Text("当前设备未安装内置电池，充电限制功能仅适用于 MacBook。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.vertical, 8)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    // Range Slider + Help button
                    HStack(alignment: .center, spacing: 12) {
                        BatteryRangeSlider(
                            lowerLimit: $configStore.config.battery.lowerLimit,
                            upperLimit: $configStore.config.battery.upperLimit,
                            currentPercentage: snap.percentage,
                            isInteractive: true
                        )

                        helpButton(isPresented: $showSliderHelp) {
                            Text("拖动两个滑块设置理想的充电区间：\n• 上方滑块（上限）：充至该电量即停止充电，使用电源适配器直供。\n• 下方滑块（下限 / 航行模式）：停止充电后不会因电量略微下降就反复微充，直到低于下限时才重新启动充电。")
                        }
                    }

                    if controller.isUsingNativeMCLOnlyForLimit && controller.effectiveUpperLimit != cfg.upperLimit {
                        HStack(spacing: 6) {
                            Image(systemName: "info.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.blue)
                            Text("当前由 macOS 原生充电上限接管，已自动吸附至最近支持档位：实际生效上限 \(controller.effectiveUpperLimit)%（设定 \(cfg.upperLimit)%）。安装 SMC 控制插件可精确按 1% 控制。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.blue.opacity(0.08))
                        )
                    }

                    // Active status bar
                    HStack(spacing: 8) {
                        Circle()
                            .fill(controller.activeMode.isLimitingActive ? Color.green : Color.accentColor)
                            .frame(width: 7, height: 7)
                        Text(controller.activeMode.displayTitle)
                            .font(.caption.bold())
                        if !controller.statusDetail.isEmpty {
                            Text("· \(controller.statusDetail)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.secondary.opacity(0.08))
                    )

                    // 2-column telemetry grid matching reference layout
                    HStack(alignment: .top, spacing: 32) {
                        VStack(spacing: 10) {
                            HStack {
                                Text("充电控制")
                                    .font(.callout)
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
                            gridRow("当前容量", snap.currentCapacityText)
                            gridRow("设计容量", snap.designCapacityText)
                            gridRow("电池健康", snap.healthText)
                            gridRow("充电功率", snap.powerText)
                            gridRow("电源", snap.adapterDetailText)
                        }
                        .frame(maxWidth: .infinity)

                        VStack(spacing: 10) {
                            gridRow("电池电量", snap.percentageText)
                            gridRow("全负荷容量", snap.fullChargeCapacityText)
                            gridRow("循环次数", snap.cycleCountText)
                            gridRow("电池温度", snap.temperatureText)
                            gridRow("充满时间", snap.timeToFullText)
                            gridRow("剩余使用时间", snap.timeRemainingText)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .padding(.top, 2)
                }
            }
        }
    }

    // MARK: - Section 4: Helper Plugin Management

    private var helperManagementCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(controller.helperRunning ? "SMC 充电控制插件正在运行" : (controller.helperInstalled ? "SMC 控制插件已安装（未连接）" : "尚未安装 SMC 充电控制插件"))
                            .font(.headline)
                        Text("检测到的控制引擎：\(controller.backendSummary)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button("刷新") {
                        controller.refreshSnapshot()
                        controller.refreshHelperStatusAndEvaluate()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if controller.isBusyWithHelper {
                        ProgressView()
                            .controlSize(.small)
                    } else if controller.helperInstalled {
                        Button("重新安装") {
                            controller.installHelper()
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
                            controller.installHelper()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    Text("说明：修改 macOS 底层 SMC 充电与放电寄存器（如 CHTE / CH0B / CHIE / BCLM / ACLC）需要管理员权限后台守护进程。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if controller.nativeMCLSupported && !(controller.helperRunning && controller.helperCapabilities.canInhibitChargingDirectly) {
                        Text("当前 macOS 支持系统原生充电上限（80% / 85% / 90% / 95% 适配器直供）；安装 SMC 控制插件后可进一步支持「放电至上限」、热保护断充、低于 80% 上限控制及 MagSafe 指示灯同步。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: - Reusable UI Components

    private var helperStatusBadge: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(controller.helperRunning ? Color.green : (controller.nativeMCLSupported ? Color.blue : Color.orange))
                .frame(width: 7, height: 7)
            Text(controller.helperRunning ? "控制插件已运行" : (controller.nativeMCLSupported ? "原生充电上限就绪" : "未安装插件"))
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

    private func gridRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(.callout)
                .foregroundStyle(.primary.opacity(0.88))
            Spacer()
            Text(value)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
    }

    private func helpButton<Content: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) -> some View {
        Button {
            isPresented.wrappedValue.toggle()
        } label: {
            Image(systemName: "questionmark.circle.fill")
                .font(.system(size: 14))
                .foregroundStyle(.secondary.opacity(0.75))
        }
        .buttonStyle(.plain)
        .popover(isPresented: isPresented, arrowEdge: .trailing) {
            content()
                .font(.caption)
                .padding(12)
                .frame(width: 260, alignment: .leading)
                .sabeeerDisableFocusRing()
        }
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
