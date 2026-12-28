import MacSaberCore
import MacSaberShared
import SwiftUI

struct DisplayTransportBadge: View {
    let title: String
    let transport: DisplayControlTransport

    var body: some View {
        HStack(spacing: 3) {
            Circle()
                .fill(color)
                .frame(width: 5, height: 5)
            Text("\(title) \(transport.displayName)")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 1.5)
        .background(
            Capsule().fill(color.opacity(0.12))
        )
    }

    private var color: Color {
        switch transport {
        case .native: return .blue
        case .ddc: return .green
        case .software: return .orange
        case .unavailable: return .red
        }
    }
}

struct DisplayAdjustmentCard: View {
    let state: DisplayControlState
    let allowSoftwareFallback: Bool
    var showFallbackToggle: Bool = false
    var compact: Bool = false
    let onBrightnessChange: (Double) -> Void
    let onContrastChange: (Double) -> Void
    let onReset: () -> Void
    let onFallbackChange: ((Bool) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 7 : 10) {
            HStack(alignment: .center, spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill((state.isBuiltin ? Color.blue : Color.purple).opacity(0.14))
                        .frame(width: compact ? 28 : 34, height: compact ? 28 : 34)
                    Image(systemName: state.descriptor.symbolName)
                        .font(.system(size: compact ? 13 : 15, weight: .semibold))
                        .foregroundStyle(state.isBuiltin ? Color.blue : Color.purple)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(state.descriptor.name)
                            .font(compact ? .callout.weight(.semibold) : .headline)
                            .lineLimit(1)
                        Text(state.descriptor.locationLabel)
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                Capsule().fill((state.isBuiltin ? Color.blue : Color.purple).opacity(0.14))
                            )
                            .foregroundStyle(state.isBuiltin ? Color.blue : Color.purple)
                        if state.descriptor.isMain {
                            Text("主屏")
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.green.opacity(0.14)))
                                .foregroundStyle(.green)
                        }
                    }
                    if state.isProbingPlaceholder {
                        HStack(spacing: 5) {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.65)
                            Text("正在探测 DDC 能力...")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        HStack(spacing: 4) {
                            DisplayTransportBadge(
                                title: state.usesGammaBrightnessFallback && !state.isBuiltin
                                    ? "亮度·Gamma兜底"
                                    : "亮度",
                                transport: state.brightnessTransport
                            )
                            if state.showsContrastSlider {
                                DisplayTransportBadge(
                                    title: state.contrastTransport == .software && !state.isBuiltin
                                        ? "对比度·Gamma兜底"
                                        : "对比度",
                                    transport: state.contrastTransport
                                )
                            } else if !state.isBuiltin {
                                Text("对比度 不可用")
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(Capsule().fill(Color.secondary.opacity(0.12)))
                            }
                            if !state.isBuiltin {
                                Text(state.supportsPowerControl ? "电源 可用" : "电源 不可用")
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(state.supportsPowerControl ? .green : .secondary)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(
                                        Capsule().fill(
                                            (state.supportsPowerControl ? Color.green : Color.secondary).opacity(0.12)
                                        )
                                    )
                            }
                        }
                    }
                }

                Spacer(minLength: 4)

                Button("重置") {
                    onReset()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if state.isProbingPlaceholder {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在探测 DDC 能力...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.vertical, 6)
            } else {
                if state.showsBrightnessSlider {
                    sliderRow(
                        title: "亮度",
                        icon: "sun.max.fill",
                        value: state.brightness,
                        range: DisplayControlState.minimumBrightnessPercent...100,
                        tint: .orange,
                        onChange: onBrightnessChange
                    )
                    if state.usesGammaBrightnessFallback && !state.isBuiltin {
                        HStack(spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.orange)
                            Text("DDC 亮度不可用，当前使用软件 Gamma 兜底（保留 10% 安全下限）")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Text("亮度控制不可用")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if state.showsContrastSlider {
                    sliderRow(
                        title: "对比度",
                        icon: "circle.lefthalf.filled",
                        value: state.contrast,
                        range: DisplayControlState.minimumContrastPercent...100,
                        tint: .blue,
                        onChange: onContrastChange
                    )
                } else if let reason = state.contrastUnavailableReason {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if showFallbackToggle {
                    Toggle(
                        "允许软件 Gamma 兜底调光",
                        isOn: Binding(
                            get: { allowSoftwareFallback },
                            set: { onFallbackChange?($0) }
                        )
                    )
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                }
            }

            if let error = state.lastError {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
        .padding(compact ? 10 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.75))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.secondary.opacity(0.14), lineWidth: 1)
                )
        )
    }

    private func sliderRow(
        title: String,
        icon: String,
        value: Double,
        range: ClosedRange<Double>,
        tint: Color,
        onChange: @escaping (Double) -> Void
    ) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(tint)
                .frame(width: 14)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .leading)
            Slider(
                value: Binding(
                    get: { value },
                    set: { onChange($0) }
                ),
                in: range,
                step: 1
            )
            .tint(tint)
            Text("\(Int(value.rounded()))%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 36, alignment: .trailing)
        }
    }
}

public struct DisplayPopoverView: View {
    @ObservedObject private var configStore = ConfigStore.shared
    @ObservedObject public var controller: DisplayControlController
    public let onOpenSettings: () -> Void
    public let onHideMenuBar: () -> Void

    public init(
        controller: DisplayControlController,
        onOpenSettings: @escaping () -> Void,
        onHideMenuBar: @escaping () -> Void
    ) {
        self.controller = controller
        self.onOpenSettings = onOpenSettings
        self.onHideMenuBar = onHideMenuBar
    }

    private var cfg: DisplayControlConfig { configStore.config.displayControl }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "display.2")
                    .foregroundStyle(Color.accentColor)
                Text("显示器管理")
                    .font(.headline)
                Spacer()
                Text("\(controller.displays.count) 台显示器")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if controller.displays.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "display.trianglebadge.exclamationmark")
                        .foregroundStyle(.secondary)
                    Text("未检测到在线显示器")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("扫描") {
                        controller.rescan()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.vertical, 8)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if !controller.builtinDisplays.isEmpty {
                            groupHeader(title: "内置显示器", symbol: "laptopcomputer")
                            ForEach(controller.builtinDisplays) { state in
                                card(for: state)
                            }
                        }
                        if !controller.externalDisplays.isEmpty {
                            groupHeader(title: "外置显示器", symbol: "display")
                            ForEach(controller.externalDisplays) { state in
                                card(for: state)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxHeight: 430)
            }

            Divider()

            HStack {
                Button("隐藏菜单栏") {
                    onHideMenuBar()
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.secondary)

                Button {
                    controller.rescan()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("重新扫描显示器")

                Spacer()

                Button("显示器管理设置...") {
                    onOpenSettings()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 340)
    }

    private func groupHeader(title: String, symbol: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
        }
    }

    private func card(for state: DisplayControlState) -> some View {
        DisplayAdjustmentCard(
            state: state,
            allowSoftwareFallback: cfg.effectiveAllowSoftwareFallback(for: state.stableID),
            compact: true,
            onBrightnessChange: { newValue in
                controller.setBrightness(newValue, for: state.descriptor.displayID)
            },
            onContrastChange: { newValue in
                controller.setContrast(newValue, for: state.descriptor.displayID)
            },
            onReset: {
                controller.resetDisplay(state.descriptor.displayID)
            },
            onFallbackChange: nil
        )
    }
}
