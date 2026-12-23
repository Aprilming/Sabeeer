import MacSaberCore
import MacSaberShared
import SwiftUI

public struct AIQuotaPopoverView: View {
    @ObservedObject private var store = AIQuotaStore.shared
    @ObservedObject private var configStore = ConfigStore.shared
    let onOpenSettings: () -> Void

    public init(onOpenSettings: @escaping () -> Void) {
        self.onOpenSettings = onOpenSettings
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text("AI 额度查询")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Button {
                    store.refreshAllEnabledNow()
                } label: {
                    if !store.loadingIDs.isEmpty {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.75)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .medium))
                    }
                }
                .buttonStyle(.borderless)
                .help("刷新全部已启用的 AI 额度")
                .disabled(store.enabledProviders.isEmpty || !store.loadingIDs.isEmpty)

                Button {
                    onOpenSettings()
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .buttonStyle(.borderless)
                .help("打开 AI 额度查询设置")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            let enabled = store.enabledProviders
            if enabled.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "sparkles.rectangle.stack")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.secondary)
                    Text("尚未启用任何 AI 额度查询源")
                        .font(.system(size: 13, weight: .medium))
                    Text("前往设置开启 Agy、Codex / ChatGPT、Claude Code，或添加自定义 JS 脚本查询。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 260)
                    Button("前往设置") {
                        onOpenSettings()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(20)
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(enabled) { provider in
                            providerCard(provider)
                        }
                    }
                    .padding(12)
                }
            }
        }
        .frame(width: 360, height: 420)
    }

    private func providerAccentColor(for id: String) -> Color {
        switch id {
        case "agy": return .cyan
        case "codex": return .mint
        case "claude": return .orange
        default: return .purple
        }
    }

    private func barColor(for fraction: Double) -> Color {
        if fraction <= 0.15 { return .red }
        if fraction <= 0.35 { return .orange }
        return .mint
    }

    private func providerCard(_ provider: AIQuotaProviderDescriptor) -> some View {
        let isDefault = (store.defaultProvider?.id == provider.id)
        let isLoading = store.loadingIDs.contains(provider.id)
        let snapshot = store.snapshots[provider.id]
        let errorMsg = store.errors[provider.id]
        let accent = providerAccentColor(for: provider.id)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: provider.symbolName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(accent.opacity(0.16)))

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(provider.name)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                        if isDefault {
                            Text("菜单栏默认")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                        }
                    }
                    Text(snapshot.map { "更新于 \($0.updatedTimeText) · \(provider.refreshInterval.displayName)" } ?? provider.refreshInterval.displayName)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if !isDefault {
                    Button {
                        configStore.config.aiQuota.defaultProviderID = provider.id
                    } label: {
                        Image(systemName: "star")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("设为菜单栏默认显示")
                }

                Button {
                    store.refresh(providerID: provider.id, force: true)
                } label: {
                    if isLoading {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.75)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11))
                    }
                }
                .buttonStyle(.borderless)
                .disabled(isLoading)
                .help("立即查询 \(provider.name)")
            }

            if let snap = snapshot, !snap.groups.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(snap.groups) { group in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(group.name)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .lineLimit(1)
                                Spacer()
                                if let p5 = group.fiveHourPercent {
                                    Text("5h \(p5)%")
                                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                                        .monospacedDigit()
                                }
                                if let pw = group.weeklyPercent {
                                    Text("周 \(pw)%")
                                        .font(.system(size: 11, weight: .medium, design: .rounded))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                            }

                            if let frac = group.primaryFraction {
                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule()
                                            .fill(Color.primary.opacity(0.10))
                                        Capsule()
                                            .fill(barColor(for: frac))
                                            .frame(width: max(4, geo.size.width * CGFloat(min(max(frac, 0), 1))))
                                    }
                                }
                                .frame(height: 5)
                            }

                            HStack(spacing: 8) {
                                if let r5 = group.fiveHourResetShortText {
                                    Label("5h 重置 \(r5)", systemImage: "clock.arrow.circlepath")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                }
                                if let rw = group.weeklyResetShortText {
                                    Label("周重置 \(rw)", systemImage: "calendar")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                        }
                    }

                    if let sub = snap.subtitle, !sub.isEmpty {
                        Text(sub)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    if let err = errorMsg {
                        HStack(alignment: .top, spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(.orange)
                                .padding(.top, 1)
                            Text("刷新失败（显示缓存）：\(err)")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.top, 2)
                    }
                }
            } else if isLoading {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在查询额度...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            } else if let err = errorMsg {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("尚未查询，点击右上角刷新按钮即可获取当前额度。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(isDefault ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: isDefault ? 1.2 : 0.8)
        )
    }
}
