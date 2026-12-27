import AppKit
import MacSaberCore
import MacSaberShared
import SwiftUI

public struct DisplaySettingsView: View {
    @ObservedObject private var configStore = ConfigStore.shared
    @ObservedObject public var controller: DisplayControlController
    public let onMenuStateChanged: () -> Void
    /// 关闭态下由外部（模块注册表）重新开启「显示器管理」模块。
    public let onEnableModule: (() -> Void)?
    @State private var selectedTab = 0

    public init(
        controller: DisplayControlController,
        onMenuStateChanged: @escaping () -> Void = {},
        onEnableModule: (() -> Void)? = nil
    ) {
        self.controller = controller
        self.onMenuStateChanged = onMenuStateChanged
        self.onEnableModule = onEnableModule
    }

    private var cfg: DisplayControlConfig { configStore.config.displayControl }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("显示器管理")
                        .font(.title2.bold())
                    Text("独立调节每台显示器的亮度与对比度：内置屏优先原生亮度，外置屏优先 DDC/CI，失败时自动降级为软件 Gamma 调光。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Picker("", selection: $selectedTab) {
                    Text("控制").tag(0)
                    Text("DDC 诊断").tag(1)
                }
                .pickerStyle(.segmented)
                .frame(width: 170)
                .labelsHidden()

                if cfg.enabled {
                    Button("重新扫描显示器") {
                        controller.rescan()
                        onMenuStateChanged()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("全部重置") {
                        controller.resetAllDisplays()
                        onMenuStateChanged()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else if let onEnableModule {
                    Button("开启显示器管理") {
                        onEnableModule()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                statusBadge
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if selectedTab == 0 {
                        sectionHeader(title: "显示器亮度与对比度", symbol: "display.2", badgeColor: .blue)
                        displaysCard

                        sectionHeader(title: "模块与菜单栏", symbol: "menubar.rectangle", badgeColor: .pink)
                        generalCard

                        sectionHeader(title: "控制模式说明", symbol: "info.circle.fill", badgeColor: .teal)
                        infoCard
                    } else {
                        DisplayDiagnosticsView(controller: controller)
                    }
                }
                .padding(20)
            }
        }
        .onAppear {
            if cfg.enabled {
                controller.rescan()
            }
        }
    }

    // MARK: - Displays Card

    private var displaysCard: some View {
        cardContainer {
            if !cfg.enabled {
                HStack(spacing: 12) {
                    Image(systemName: "power")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("模块已关闭")
                            .font(.headline)
                        Text("开启「显示器管理」后即可独立调节每台显示器的亮度与对比度；关闭期间不会修改任何软件 Gamma 表。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.vertical, 6)
            } else if controller.displays.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: "display.trianglebadge.exclamationmark")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("未检测到在线显示器")
                            .font(.headline)
                        Text("请确认显示器连接正常后点击「重新扫描显示器」。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("重新扫描") {
                        controller.rescan()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.vertical, 6)
            } else {
                VStack(spacing: 12) {
                    ForEach(controller.displays) { state in
                        DisplayAdjustmentCard(
                            state: state,
                            allowSoftwareFallback: cfg.effectiveAllowSoftwareFallback(for: state.stableID),
                            showFallbackToggle: true,
                            compact: false,
                            onBrightnessChange: { newValue in
                                controller.setBrightness(newValue, for: state.descriptor.displayID)
                            },
                            onContrastChange: { newValue in
                                controller.setContrast(newValue, for: state.descriptor.displayID)
                            },
                            onReset: {
                                controller.resetDisplay(state.descriptor.displayID)
                                onMenuStateChanged()
                            },
                            onFallbackChange: { enabled in
                                controller.setSoftwareFallback(enabled, for: state.descriptor.displayID)
                            }
                        )
                    }
                }
            }
        }
    }

    // MARK: - General Card

    private var generalCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("启用显示器管理模块", isOn: Binding(
                    get: { configStore.config.displayControl.enabled },
                    set: { newValue in
                        if newValue {
                            if let onEnableModule {
                                onEnableModule()
                            } else {
                                configStore.config.displayControl.enabled = true
                            }
                        } else {
                            configStore.config.displayControl.enabled = false
                        }
                        onMenuStateChanged()
                    }
                ))
                .toggleStyle(.switch)

                Toggle("在菜单栏显示显示器图标", isOn: Binding(
                    get: { configStore.config.displayControl.showInMenuBar },
                    set: { newValue in
                        configStore.config.displayControl.showInMenuBar = newValue
                        onMenuStateChanged()
                    }
                ))
                .toggleStyle(.checkbox)
                .disabled(!cfg.enabled)

                Toggle("允许软件 Gamma 兜底调光（全局默认）", isOn: Binding(
                    get: { configStore.config.displayControl.allowSoftwareFallback },
                    set: { newValue in
                        configStore.config.displayControl.allowSoftwareFallback = newValue
                        controller.refreshSoftwareFallbackPolicy()
                        onMenuStateChanged()
                    }
                ))
                .toggleStyle(.checkbox)
                .disabled(!cfg.enabled)

                Divider()

                HStack(spacing: 12) {
                    Button("重新扫描显示器") {
                        controller.rescan()
                        onMenuStateChanged()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!cfg.enabled)

                    Text(displaySummaryText)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Spacer()
                }
            }
        }
    }

    private var displaySummaryText: String {
        let builtinCount = controller.builtinDisplays.count
        let externalCount = controller.externalDisplays.count
        if controller.displays.isEmpty {
            return "当前未检测到在线显示器"
        }
        return "已检测到 \(controller.displays.count) 台显示器（内置 \(builtinCount) 台，外置 \(externalCount) 台）"
    }

    // MARK: - Info Card

    private var infoCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 8) {
                infoRow(
                    icon: "laptopcomputer",
                    color: .blue,
                    title: "原生亮度",
                    detail: "内置屏与 Apple 原生屏优先通过 DisplayServices 调节系统亮度，失败时降级为软件 Gamma。"
                )
                infoRow(
                    icon: "cable.connector",
                    color: .green,
                    title: "DDC/CI 硬件控制",
                    detail: "外置屏在 Apple Silicon 上通过 IOAVService、Intel 上通过 IOKit I2C 读写 VCP 0x10（亮度）与 0x12（对比度）。"
                )
                infoRow(
                    icon: "slider.horizontal.below.rectangle",
                    color: .orange,
                    title: "软件 Gamma 统一合成",
                    detail: "不支持 DDC 或通信失败时，亮度与对比度在同一张 Gamma 表中合成后一次写入，避免互相覆盖；关闭模块时自动恢复 Gamma。"
                )
                Text("所有 DDC/CI 通信均在独立后台串行队列执行，滑块拖动经过 60ms 防抖，不会阻塞主线程或打爆显示器 DDC 通道。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            }
        }
    }

    private func infoRow(icon: String, color: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout.weight(.medium))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Reusable UI Components

    private var statusBadge: some View {
        let enabled = cfg.enabled
        let dotColor: Color = enabled ? .green : .gray
        let label = enabled ? "\(controller.displays.count) 台显示器" : "已关闭"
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
}
