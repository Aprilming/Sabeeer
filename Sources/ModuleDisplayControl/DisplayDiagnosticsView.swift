import MacSaberCore
import MacSaberShared
import SwiftUI

// MARK: - Pure troubleshooting advisor

public enum DisplayTroubleshootingTopic: String, CaseIterable, Equatable {
    case osdDDCCI
    case directCable
    case avoidAdapters
    case appleSiliconHDMI
    case autoSource
    case dpDeepSleep
    case macDeepSleep
}

public struct DisplayTroubleshootingItem: Identifiable, Equatable {
    public let id: String
    public let topic: DisplayTroubleshootingTopic
    public let title: String
    public let detail: String
    public let isHighlighted: Bool

    public init(
        topic: DisplayTroubleshootingTopic,
        title: String,
        detail: String,
        isHighlighted: Bool
    ) {
        self.id = topic.rawValue
        self.topic = topic
        self.title = title
        self.detail = detail
        self.isHighlighted = isHighlighted
    }
}

/// Pure rule engine that dynamically highlights OSD / cable advice based on the latest
/// three-state diagnostics.
public enum DisplayTroubleshootingAdvisor {
    public static func recommendations(
        for diagnostics: [DisplayDDCDiagnostics],
        sleepPowerIssueObserved: Bool = false
    ) -> [DisplayTroubleshootingItem] {
        let externals = diagnostics.filter { !$0.isBuiltin }
        let hasBlocked = externals.contains { $0.hasBlockedFeature }
        let hasPowerUnsupported = externals.contains { $0.hasUnsupportedPowerMode }
        let highlightPowerOSD = hasPowerUnsupported || sleepPowerIssueObserved

        return [
            DisplayTroubleshootingItem(
                topic: .osdDDCCI,
                title: "在显示器 OSD 中开启 DDC/CI 并检查模式锁定",
                detail: "出现 blocked 时请打开 OSD 中的 DDC/CI；若诊断显示 supported 但拖动亮度/对比度无变化，通常是显示器开启了 Eco 节能、DCR 动态对比度、低蓝光或 sRGB 模式导致硬件锁定，切换为「标准/用户」模式即可解锁。",
                isHighlighted: hasBlocked
            ),
            DisplayTroubleshootingItem(
                topic: .directCable,
                title: "更换直连 USB-C / DisplayPort 线材",
                detail: "优先使用显示器附带的 USB-C 或 DP 直连线，避免经过转接芯片导致 DDC 通道被阻断。",
                isHighlighted: hasBlocked
            ),
            DisplayTroubleshootingItem(
                topic: .avoidAdapters,
                title: "避开廉价 HDMI 转接头与扩展坞",
                detail: "部分廉价 HDMI 转接头、USB-C 扩展坞和 KVM 不透传 I2C/DDC 信号，容易出现 blocked 或回包损坏。",
                isHighlighted: hasBlocked
            ),
            DisplayTroubleshootingItem(
                topic: .appleSiliconHDMI,
                title: "留意 Apple Silicon 原生 HDMI 口兼容性",
                detail: "Apple Silicon 机型的原生 HDMI 口对部分杂牌显示器的 DDC/CI 支持有限，可尝试改用 USB-C/雷电转 DP。",
                isHighlighted: hasBlocked
            ),
            DisplayTroubleshootingItem(
                topic: .autoSource,
                title: "在显示器 OSD 关闭「自动扫描输入源（Auto Source / Auto Input）」",
                detail: "出现 0xD6 unsupported 或休眠仍亮屏报「无输入源」时，关闭自动扫描输入源可避免显示器在息屏期间自行唤醒扫源。",
                isHighlighted: highlightPowerOSD
            ),
            DisplayTroubleshootingItem(
                topic: .dpDeepSleep,
                title: "开启「DP Deep Sleep / 节能」",
                detail: "在显示器 OSD 中开启 DP Deep Sleep / 深度睡眠节能选项，让显示器在收到待机/断电指令后保持休眠。",
                isHighlighted: highlightPowerOSD
            ),
            DisplayTroubleshootingItem(
                topic: .macDeepSleep,
                title: "Mac 整机深度休眠期间系统会冻结 App 进程",
                detail: "息屏轮询仅在屏幕熄灭但系统尚未深度休眠时生效；整机深度休眠后进程被冻结，需依靠休眠前抢发关屏指令与显示器 OSD 设置配合。",
                isHighlighted: highlightPowerOSD
            ),
        ]
    }
}

// MARK: - Diagnostics view

struct DisplayDiagnosticsView: View {
    @ObservedObject var controller: DisplayControlController
    @ObservedObject private var configStore = ConfigStore.shared

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private var cfg: DisplayControlConfig { configStore.config.displayControl }

    private var sleepPowerIssueObserved: Bool {
        controller.powerEvents.contains { event in
            event.result.contains("无输入源")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            sectionHeader(title: "DDC 能力诊断", symbol: "stethoscope", badgeColor: .purple)

            if controller.displays.isEmpty {
                cardContainer {
                    HStack(spacing: 10) {
                        Image(systemName: "display.trianglebadge.exclamationmark")
                            .foregroundStyle(.secondary)
                        Text("未检测到在线显示器，请先连接显示器并重新扫描。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                }
            } else {
                VStack(spacing: 12) {
                    ForEach(controller.displays) { state in
                        diagnosticsCard(for: state)
                    }
                }
            }

            sectionHeader(title: "休眠电源状态机", symbol: "moon.zzz.fill", badgeColor: .indigo)
            powerStateCard

            sectionHeader(title: "OSD 与线材排查引导", symbol: "wrench.and.screwdriver.fill", badgeColor: .orange)
            troubleshootingCard
        }
    }

    // MARK: - Per-display diagnostics

    private func diagnosticsCard(for state: DisplayControlState) -> some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: state.descriptor.symbolName)
                        .foregroundStyle(state.isBuiltin ? Color.blue : Color.purple)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(state.descriptor.name)
                                .font(.headline)
                            Text(state.descriptor.locationLabel)
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(
                                    Capsule().fill(
                                        (state.isBuiltin ? Color.blue : Color.purple).opacity(0.14)
                                    )
                                )
                                .foregroundStyle(state.isBuiltin ? Color.blue : Color.purple)
                        }
                        Text(
                            "分辨率 \(state.descriptor.pixelWidth)×\(state.descriptor.pixelHeight) · 稳定标识 \(state.descriptor.stableID)"
                        )
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    stateBadge(
                        text: overallStateText(for: state),
                        state: state.isBuiltin ? nil : (state.isProbing ? nil : state.diagnostics?.overallState)
                    )
                }

                if state.isProbingPlaceholder {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在探测 DDC 能力...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Divider()

                VStack(spacing: 4) {
                    HStack(spacing: 6) {
                        Text("VCP").frame(width: 48, alignment: .leading)
                        Text("功能").frame(width: 64, alignment: .leading)
                        Text("状态").frame(width: 82, alignment: .leading)
                        Text("当前值/最大值").frame(width: 96, alignment: .leading)
                        Text("底层说明").frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)

                    ForEach(DDCVCP.probeOrder, id: \.self) { vcp in
                        featureRow(for: state, vcp: vcp)
                        if vcp != DDCVCP.probeOrder.last {
                            Divider().opacity(0.5)
                        }
                    }
                }

                Divider()

                HStack(spacing: 10) {
                    Button("重新探测") {
                        controller.reprobeDisplay(state.descriptor.displayID)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(state.isBuiltin)

                    if !state.isBuiltin, !state.supportsPowerControl {
                        Label(
                            "电源/休眠控制不可用（0xD6 \(state.powerControlState.rawValue)）",
                            systemImage: "exclamationmark.triangle"
                        )
                        .font(.caption)
                        .foregroundStyle(.orange)
                    }
                    Spacer()
                }

                if !state.isBuiltin, state.supportsPowerControl {
                    sleepPolicyControls(for: state)
                }
            }
        }
    }

    private func overallStateText(for state: DisplayControlState) -> String {
        if state.isBuiltin { return "内置原生" }
        if state.isProbing { return "探测中" }
        return state.diagnostics?.overallState.rawValue ?? "blocked"
    }

    private func featureRow(for state: DisplayControlState, vcp: UInt8) -> some View {
        let result = state.diagnostics?.result(for: vcp)
        let stateText: String
        let readingText: String
        let detailText: String
        if state.isBuiltin {
            stateText = "内置原生"
            readingText = "不适用"
            detailText = "内置显示器使用原生亮度/Gamma，不走 DDC/CI"
        } else if let result {
            stateText = result.state.rawValue
            if let reading = result.reading {
                readingText = "\(reading.current) / \(reading.maximum)"
            } else {
                readingText = "—"
            }
            detailText = result.detail ?? "—"
        } else if state.isProbing {
            stateText = "探测中"
            readingText = "—"
            detailText = "正在探测 DDC 能力..."
        } else {
            stateText = "blocked"
            readingText = "—"
            detailText = "尚未获得探测结果"
        }

        return HStack(alignment: .top, spacing: 6) {
            Text(String(format: "0x%02X", vcp))
                .font(.caption2.monospaced())
                .frame(width: 48, alignment: .leading)
            Text(DDCVCP.displayName(for: vcp))
                .font(.caption2)
                .frame(width: 64, alignment: .leading)
            stateBadge(
                text: stateText,
                state: state.isBuiltin ? nil : result?.state,
                compact: true
            )
            .frame(width: 82, alignment: .leading)
            Text(readingText)
                .font(.caption2.monospacedDigit())
                .frame(width: 96, alignment: .leading)
            Text(detailText)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func sleepPolicyControls(for state: DisplayControlState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("休眠自动断电（DDC 0xD6）")
                        .font(.callout.weight(.medium))
                    Text("默认关闭。仅建议在锁屏后显示器反复亮屏报「无输入源」时开启；部分显示器断电后无法通过键鼠唤醒，需按实体电源键。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Toggle(
                    "启用休眠自动断电",
                    isOn: Binding(
                        get: { configStore.config.displayControl.sleepPowerOffEnabled },
                        set: { newValue in
                            configStore.config.displayControl.sleepPowerOffEnabled = newValue
                            if !newValue {
                                configStore.config.displayControl.sleepPollingEnabled = false
                            }
                        }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            if cfg.sleepPowerOffEnabled {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Picker("休眠断电模式", selection: Binding(
                            get: { configStore.config.displayControl.sleepPowerOffMode },
                            set: { configStore.config.displayControl.sleepPowerOffMode = $0 }
                        )) {
                            ForEach(DisplaySleepPowerMode.allCases, id: \.self) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .pickerStyle(.menu)
                        .controlSize(.small)
                        .frame(maxWidth: 220)

                        Button("测试待机/断电") {
                            controller.testPowerAction(for: state.descriptor.displayID)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Spacer()
                    }
                    Toggle("息屏期轮询补发关屏指令", isOn: Binding(
                        get: { configStore.config.displayControl.sleepPollingEnabled },
                        set: { configStore.config.displayControl.sleepPollingEnabled = $0 }
                    ))
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    Text("提示：开启后请先点击「测试待机/断电」，确认显示器可自动恢复亮屏后再长期使用。")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.secondary.opacity(0.06))
                )
            }
        }
    }

    // MARK: - Power state machine card

    private var powerStateCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("当前状态")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(controller.powerState.rawValue)
                        .font(.caption.monospaced().weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(powerStateColor(controller.powerState).opacity(0.14)))
                        .foregroundStyle(powerStateColor(controller.powerState))
                    Text(controller.powerState.displayName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("最近 \(controller.powerEvents.count) 条事件")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if controller.powerEvents.isEmpty {
                    Text("暂无电源状态机事件日志。息屏/休眠时会记录断电下发、轮询验证与唤醒恢复过程。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(controller.powerEvents.suffix(20).reversed())) { event in
                            HStack(alignment: .top, spacing: 8) {
                                Text(Self.timeFormatter.string(from: event.timestamp))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 58, alignment: .leading)
                                Text(event.displayLabel)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 120, alignment: .leading)
                                    .lineLimit(1)
                                Text(event.action)
                                    .font(.caption2.monospaced())
                                    .frame(width: 150, alignment: .leading)
                                    .lineLimit(1)
                                Text(event.result)
                                    .font(.caption2)
                                    .foregroundStyle(event.succeeded ? Color.secondary : Color.orange)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(8)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.secondary.opacity(0.06))
                    )
                }
            }
        }
    }

    private func powerStateColor(_ state: DisplayPowerState) -> Color {
        switch state {
        case .awake: return .green
        case .sleeping: return .gray
        case .sleepVerifyPolling: return .orange
        case .waking: return .blue
        }
    }

    // MARK: - Troubleshooting card

    private var troubleshootingCard: some View {
        let items = DisplayTroubleshootingAdvisor.recommendations(
            for: controller.displays.compactMap(\.diagnostics),
            sleepPowerIssueObserved: sleepPowerIssueObserved
        )
        return cardContainer {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(items) { item in
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: item.isHighlighted ? "exclamationmark.circle.fill" : "info.circle")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(item.isHighlighted ? Color.orange : Color.secondary)
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.callout.weight(item.isHighlighted ? .semibold : .regular))
                                .foregroundStyle(item.isHighlighted ? Color.primary : Color.secondary)
                            Text(item.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(8)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(item.isHighlighted ? Color.orange.opacity(0.10) : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(
                                item.isHighlighted ? Color.orange.opacity(0.45) : Color.secondary.opacity(0.10),
                                lineWidth: 1
                            )
                    )
                }
            }
        }
    }

    // MARK: - Shared UI helpers

    private func stateBadge(
        text: String,
        state: DDCFeatureSupportState?,
        compact: Bool = false
    ) -> some View {
        let color: Color
        if let state {
            switch state {
            case .supported: color = .green
            case .unsupported: color = .orange
            case .blocked: color = .red
            }
        } else {
            color = text == "内置原生" ? .blue : .secondary
        }
        return Text(text)
            .font((compact ? Font.caption2 : Font.caption).weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.13)))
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
}
