import AppKit
import MacSaberCore
import MacSaberShared
import SwiftUI

enum SettingsSelection: Hashable {
    case general
    case module(String)
}

@MainActor
final class SettingsNavigationState: ObservableObject {
    @Published var selection: SettingsSelection? = .general
}

struct SettingsWindowView: View {
    @ObservedObject var registry: ModuleRegistry
    @ObservedObject var navigation: SettingsNavigationState
    let onModulesChanged: () -> Void

    var body: some View {
        NavigationSplitView {
            List(selection: $navigation.selection) {
                Section("Sabeeer") {
                    Label("通用与概览", systemImage: "gearshape")
                        .tag(SettingsSelection.general)
                }

                Section("已安装工具模块") {
                    ForEach(registry.modules, id: \.id) { module in
                        HStack(spacing: 8) {
                            Image(systemName: module.symbolName)
                                .foregroundStyle(module.isEnabled ? Color.accentColor : Color.secondary)
                                .frame(width: 18)
                            Text(module.displayName)
                            Spacer()
                            Circle()
                                .fill(module.isEnabled ? Color.green : Color.secondary.opacity(0.35))
                                .frame(width: 7, height: 7)
                        }
                        .tag(SettingsSelection.module(module.id))
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 250)
        } detail: {
            switch navigation.selection {
            case .general, .none:
                GeneralSettingsView(registry: registry, onModulesChanged: onModulesChanged) { moduleID in
                    navigation.selection = .module(moduleID)
                }
            case .module(let id):
                if let module = registry.modules.first(where: { $0.id == id }) {
                    module.makeSettingsView()
                } else {
                    Text("未找到对应模块")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct GeneralSettingsView: View {
    @ObservedObject private var store = ConfigStore.shared
    @ObservedObject var registry: ModuleRegistry
    let onModulesChanged: () -> Void
    let onSelectModule: (String) -> Void

    @State private var loginError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Sabeeer")
                            .font(.title.bold())
                        Text("原生 macOS 瑞士军刀 · 模块化效率工具箱")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                Divider()

                // Launch at Login
                GroupBox("系统集成") {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("开机自动启动 Sabeeer", isOn: Binding(
                            get: { LaunchAtLoginService.shared.isEnabled || store.config.launchAtLogin },
                            set: { newValue in
                                store.config.launchAtLogin = newValue
                                switch LaunchAtLoginService.shared.setEnabled(newValue) {
                                case .success:
                                    loginError = nil
                                case .failure(let err):
                                    loginError = "设置开机自启失败（请确保 Sabeeer.app 位于 /Applications）：\(err.localizedDescription)"
                                }
                            }
                        ))

                        Toggle("在菜单栏显示 Sabeeer 图标", isOn: $store.config.showMenuBarIcon)

                        Toggle("退出前二次确认（⌘Q）", isOn: $store.config.confirmBeforeQuit)

                        if !store.config.showMenuBarIcon {
                            Text("图标已隐藏。之后重新启动 Sabeeer 会打开本窗口，可在此重新开启。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        if let loginError {
                            Text(loginError)
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }

                        HStack {
                            Text("配置文件目录：\(MacSaberConstants.appSupportDirectory.path)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button("在访达中显示") {
                                NSWorkspace.shared.open(MacSaberConstants.appSupportDirectory)
                            }
                            .buttonStyle(.link)
                        }
                    }
                    .padding(6)
                }

                // Software Update
                GroupBox("软件更新") {
                    UpdateSettingsSection()
                        .padding(6)
                }

                // Project Info
                GroupBox("关于项目") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Text("项目地址：")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(MacSaberConstants.githubRepoDisplayURL)
                                .font(.system(size: 13, weight: .medium))
                                .textSelection(.enabled)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button("复制") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(MacSaberConstants.githubRepoDisplayURL, forType: .string)
                            }
                            .buttonStyle(.link)
                            Button("打开") {
                                NSWorkspace.shared.open(MacSaberConstants.githubRepoURL)
                            }
                            .buttonStyle(.link)
                        }
                    }
                    .padding(6)
                }

                // Module Dashboard
                GroupBox("工具模块总览") {
                    VStack(spacing: 10) {
                        ForEach(registry.modules, id: \.id) { module in
                            HStack(spacing: 12) {
                                Image(systemName: module.symbolName)
                                    .font(.title2)
                                    .foregroundStyle(module.isEnabled ? Color.accentColor : Color.secondary)
                                    .frame(width: 32)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(module.displayName)
                                        .font(.headline)
                                    Text(module.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                Button("配置") {
                                    onSelectModule(module.id)
                                }
                                .buttonStyle(.bordered)

                                Toggle("", isOn: Binding(
                                    get: { module.isEnabled },
                                    set: { newValue in
                                        registry.setEnabled(newValue, for: module.id)
                                        onModulesChanged()
                                    }
                                ))
                                .labelsHidden()
                                .toggleStyle(.switch)
                            }
                            .padding(.vertical, 4)

                            if module.id != registry.modules.last?.id {
                                Divider()
                            }
                        }
                    }
                    .padding(6)
                }
            }
            .padding(20)
        }
    }
}

struct UpdateSettingsSection: View {
    @ObservedObject private var updater = UpdateService.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("当前版本 \(updater.currentVersion)（\(updater.currentArch)）")
                        .font(.system(size: 13, weight: .medium))
                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(statusColor)
                }
                Spacer()
                Button("检查更新") {
                    Task { await updater.checkForUpdates() }
                }
                .disabled(updater.isBusy)
            }

            switch updater.phase {
            case .available(let release):
                Divider()
                Text("发现新版本 \(release.version)")
                    .font(.system(size: 13, weight: .semibold))
                if !release.notes.isEmpty {
                    ScrollView {
                        Text(release.notes)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 90)
                }
                HStack(spacing: 12) {
                    Button("下载并更新") {
                        Task { await updater.downloadAndInstall() }
                    }
                    .buttonStyle(.borderedProminent)

                    Button("查看发布页") {
                        NSWorkspace.shared.open(release.pageURL)
                    }
                    .buttonStyle(.link)
                }

            case .downloading(let progress):
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                Text("正在下载更新… \(Int((progress * 100).rounded()))%")
                    .font(.caption)
                    .foregroundStyle(.secondary)

            case .installing:
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在安装更新，完成后会自动重启 Sabeeer…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

            case .failed(let message):
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)

            case .idle, .checking, .upToDate:
                EmptyView()
            }
        }
        .onAppear {
            Task { await updater.checkIfNeeded() }
        }
    }

    private var statusText: String {
        switch updater.phase {
        case .idle:
            return "从 GitHub Releases 检查并安装新版本"
        case .checking:
            return "正在检查更新…"
        case .upToDate(let latest):
            return "已是最新版本（最新：v\(latest)）"
        case .available(let release):
            return "有可用更新：v\(release.version)"
        case .downloading:
            return "正在下载更新…"
        case .installing:
            return "正在安装…"
        case .failed:
            return "更新未完成"
        }
    }

    private var statusColor: Color {
        switch updater.phase {
        case .available:
            return Color.accentColor
        case .failed:
            return .orange
        default:
            return .secondary
        }
    }
}
