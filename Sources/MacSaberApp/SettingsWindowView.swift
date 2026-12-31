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

private struct SidebarModuleRow: View {
    @ObservedObject private var configStore = ConfigStore.shared
    @ObservedObject var registry: ModuleRegistry
    let moduleID: String
    let symbolName: String
    let displayName: String
    let onModulesChanged: () -> Void

    private var isAvailable: Bool {
        let _ = configStore.config
        return registry.modules.first(where: { $0.id == moduleID })?.isAvailable ?? false
    }

    private var isActive: Bool {
        let _ = configStore.config
        guard let module = registry.modules.first(where: { $0.id == moduleID }) else { return false }
        return module.isAvailable && module.isEnabled
    }

    private var unavailableReason: String? {
        let _ = configStore.config
        return registry.modules.first(where: { $0.id == moduleID })?.unavailableReason
    }

    var body: some View {
        let active = isActive
        let available = isAvailable
        HStack(spacing: 8) {
            Image(systemName: symbolName)
                .foregroundStyle(active ? Color.accentColor : Color.secondary)
                .frame(width: 18)
            Text(displayName)
                .foregroundStyle(active ? Color.primary : Color.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Toggle("", isOn: Binding(
                get: { isActive },
                set: { newValue in
                    withAnimation(.easeInOut(duration: 0.18)) {
                        registry.setEnabled(newValue, for: moduleID)
                    }
                    onModulesChanged()
                }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.mini)
            .disabled(!available)
        }
        .help(available ? (active ? "已启用 \(displayName)（可拖动排序）" : "已关闭 \(displayName)（可拖动排序）") : (unavailableReason ?? "当前设备不可用"))
    }
}

struct SettingsWindowView: View {
    @ObservedObject private var configStore = ConfigStore.shared
    @ObservedObject var registry: ModuleRegistry
    @ObservedObject var navigation: SettingsNavigationState
    let onModulesChanged: () -> Void

    private var orderedModules: [any ToolModule] {
        let byID = Dictionary(uniqueKeysWithValues: registry.modules.map { ($0.id, $0) })
        var seen = Set<String>()
        var result: [any ToolModule] = []
        result.reserveCapacity(registry.modules.count)

        for id in configStore.config.sidebarModuleOrder {
            if let module = byID[id], seen.insert(id).inserted {
                result.append(module)
            }
        }
        for module in registry.modules where seen.insert(module.id).inserted {
            result.append(module)
        }
        return result
    }

    private var enabledModules: [any ToolModule] {
        let _ = configStore.config
        return orderedModules.filter { $0.isAvailable && $0.isEnabled }
    }

    private var disabledModules: [any ToolModule] {
        let _ = configStore.config
        return orderedModules.filter { !($0.isAvailable && $0.isEnabled) }
    }

    private func moveModules(inEnabledSection: Bool, from source: IndexSet, to destination: Int) {
        var enabledIDs = enabledModules.map(\.id)
        var disabledIDs = disabledModules.map(\.id)
        if inEnabledSection {
            enabledIDs.move(fromOffsets: source, toOffset: destination)
        } else {
            disabledIDs.move(fromOffsets: source, toOffset: destination)
        }
        configStore.config.sidebarModuleOrder = enabledIDs + disabledIDs
    }

    var body: some View {
        let _ = configStore.config
        let activeModules = enabledModules
        let inactiveModules = disabledModules

        NavigationSplitView {
            List(selection: $navigation.selection) {
                Section("Sabeeer") {
                    Label("通用设置", systemImage: "gearshape")
                        .tag(SettingsSelection.general)
                }
                .collapsible(false)

                if !activeModules.isEmpty {
                    Section("已开启") {
                        ForEach(activeModules, id: \.id) { module in
                            SidebarModuleRow(
                                registry: registry,
                                moduleID: module.id,
                                symbolName: module.symbolName,
                                displayName: module.displayName,
                                onModulesChanged: onModulesChanged
                            )
                            .tag(SettingsSelection.module(module.id))
                        }
                        .onMove { source, destination in
                            moveModules(inEnabledSection: true, from: source, to: destination)
                        }
                    }
                    .collapsible(false)
                }

                if !inactiveModules.isEmpty {
                    Section("已关闭") {
                        ForEach(inactiveModules, id: \.id) { module in
                            SidebarModuleRow(
                                registry: registry,
                                moduleID: module.id,
                                symbolName: module.symbolName,
                                displayName: module.displayName,
                                onModulesChanged: onModulesChanged
                            )
                            .tag(SettingsSelection.module(module.id))
                        }
                        .onMove { source, destination in
                            moveModules(inEnabledSection: false, from: source, to: destination)
                        }
                    }
                    .collapsible(false)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 205, ideal: 220, max: 260)
        } detail: {
            switch navigation.selection {
            case .general, .none:
                GeneralSettingsView()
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

                        Toggle("启动时自动打开主面板", isOn: $store.config.openMainWindowOnLaunch)

                        Toggle("在菜单栏显示 Sabeeer 图标", isOn: $store.config.showMenuBarIcon)

                        Toggle("退出前二次确认（⌘Q）", isOn: $store.config.confirmBeforeQuit)

                        if !store.config.showMenuBarIcon {
                            Text("图标已隐藏。在访达或聚焦搜索中再次打开 Sabeeer 即可唤出主面板，可在此重新开启。")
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

                        Divider()

                        VStack(alignment: .leading, spacing: 6) {
                            Label("开发初衷", systemImage: "lightbulb")
                                .font(.headline)
                            Text("最初开发 Sabeeer，是因为日常使用的许多工具都需要开机自启，又得逐个安装更新，部分还涉及付费。于是把常用的工具功能整合进同一个 App：只需管理一个开机自启、更新一个 App 即可。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Text("作者：")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text("AprilMing")
                                    .font(.system(size: 13, weight: .medium))
                                    .textSelection(.enabled)
                            }
                            HStack(spacing: 6) {
                                Text("联系方式：")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Link("7w0v0w7@gmail.com", destination: URL(string: "mailto:7w0v0w7@gmail.com")!)
                                    .font(.system(size: 13))
                            }
                            HStack(spacing: 6) {
                                Text("主页：")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Link("https://www.91kfc.vip/", destination: URL(string: "https://www.91kfc.vip/")!)
                                    .font(.system(size: 13))
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text("其他开源项目：")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Link("maiknote — github.com/Aprilming/maiknote", destination: URL(string: "https://github.com/Aprilming/maiknote")!)
                                    .font(.system(size: 13))
                                Link("opencyvis-silly-girl — github.com/Aprilming/opencyvis-silly-girl", destination: URL(string: "https://github.com/Aprilming/opencyvis-silly-girl")!)
                                    .font(.system(size: 13))
                            }
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 6) {
                            Label("隐私说明", systemImage: "hand.raised")
                                .font(.headline)
                            Text("Sabeeer 完全开源：不收集任何隐私数据，不请求任何外部接口，不含任何隐藏功能，永久免费，永不商业化。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("任何人都可以自由获取、修改并使用本项目代码，但禁止将其用于任何商业用途。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(6)
                }

                // Storage Usage
                GroupBox("空间占用") {
                    StorageInfoSection()
                        .padding(6)
                }
            }
            .padding(20)
        }
    }
}

struct UpdateSettingsSection: View {
    @ObservedObject private var updater = UpdateService.shared
    @ObservedObject private var store = ConfigStore.shared

    private var customProxyTrimmed: String {
        store.config.update.customProxyURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var normalizedCustomProxy: URL? {
        GitHubProxy.normalizedProxyBase(customProxyTrimmed)
    }

    private var isCustomProxyInvalid: Bool {
        store.config.update.mode == .custom && normalizedCustomProxy == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("当前版本 \(updater.currentVersion)（\(updater.currentArch)）")
                        .font(.system(size: 13, weight: .medium))
                    HStack(spacing: 6) {
                        if updater.phase == .checking {
                            ProgressView()
                                .controlSize(.small)
                                .scaleEffect(0.72)
                                .frame(width: 12, height: 12)
                        }
                        Text(statusText)
                            .font(.caption)
                            .foregroundStyle(statusColor)
                    }
                    if let lastCheckText {
                        Text(lastCheckText)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                Spacer()
                Button {
                    Task { await updater.checkForUpdates(source: .manual) }
                } label: {
                    HStack(spacing: 6) {
                        if updater.phase == .checking {
                            ProgressView()
                                .controlSize(.small)
                                .scaleEffect(0.75)
                                .frame(width: 12, height: 12)
                            Text("检查中…")
                        } else {
                            Text("检查更新")
                        }
                    }
                }
                .disabled(updater.isBusy || isCustomProxyInvalid)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Text("自动检查频率")
                        .font(.system(size: 13))
                    Spacer()
                    Picker("自动检查频率", selection: $store.config.update.checkInterval) {
                        ForEach(UpdateCheckInterval.allCases) { interval in
                            Text(interval.displayName).tag(interval)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 240)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Toggle("检测到新版本时自动安装", isOn: $store.config.update.autoInstall)
                        .disabled(store.config.update.checkInterval == .manual)
                    Text("自动检查发现新版本时弹出提示，5 秒内未拒绝将自动下载并安装")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 10) {
                    Text("更新方式")
                        .font(.system(size: 13))
                    Spacer()
                    Picker("更新方式", selection: $store.config.update.mode) {
                        ForEach(UpdateChannelMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 240)
                    .disabled(updater.isBusy)
                }

                if store.config.update.mode == .custom {
                    VStack(alignment: .leading, spacing: 4) {
                        TextField(
                            "输入加速代理前缀，例如 https://gh-proxy.com/",
                            text: $store.config.update.customProxyURL
                        )
                        .textFieldStyle(.roundedBorder)
                        .disabled(updater.isBusy)

                        if customProxyTrimmed.isEmpty {
                            Text("请输入 GitHub 加速代理前缀（如 https://gh-proxy.com/）")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else if let normalized = normalizedCustomProxy {
                            Text("将通过 \(normalized.absoluteString)/https://github.com/... 检查并下载更新")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } else {
                            Text("代理地址格式无效，请填写合法的 http(s):// 代理前缀")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }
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
                    .disabled(isCustomProxyInvalid)

                    Button("查看发布页") {
                        NSWorkspace.shared.open(release.pageURL)
                    }
                    .buttonStyle(.link)
                }

            case .downloading(let progress):
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                }
                Text(progress > 0
                    ? "正在下载更新… \(Int((progress * 100).rounded()))%"
                    : "正在连接下载服务器…")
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
            guard !isCustomProxyInvalid else { return }
            Task { await updater.checkIfNeeded() }
        }
    }

    private var lastCheckText: String? {
        guard let date = updater.lastCheckAt else { return nil }
        let formatted = Self.lastCheckFormatter.string(from: date)
        return "上次检查：\(formatted)"
    }

    private static let lastCheckFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()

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

struct StorageInfoSection: View {
    @State private var appBundleSize: Int64?
    @State private var dataSize: Int64?
    @State private var isRefreshing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            sizeRow(title: "程序包", detail: "Sabeeer.app", value: appBundleSize)
            sizeRow(title: "用户数据", detail: "配置、截图、剪贴板等", value: dataSize)

            Divider()

            HStack {
                Text("合计占用")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if let appBundleSize, let dataSize {
                    Text(Self.format(appBundleSize + dataSize))
                        .font(.system(size: 13, weight: .semibold))
                        .monospacedDigit()
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            HStack {
                Button("在访达中显示数据目录") {
                    NSWorkspace.shared.open(MacSaberConstants.appSupportDirectory)
                }
                .buttonStyle(.link)
                Spacer()
                Button {
                    Task { await refresh() }
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isRefreshing)
            }
        }
        .task {
            await refresh()
        }
    }

    private func sizeRow(title: String, detail: String, value: Int64?) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let value {
                Text(Self.format(value))
                    .font(.system(size: 13))
                    .monospacedDigit()
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
    }

    private func refresh() async {
        isRefreshing = true
        let bundleURL = Bundle.main.bundleURL
        let dataURL = MacSaberConstants.appSupportDirectory
        let bundleSize = await Task.detached(priority: .utility) { directoryTotalSize(at: bundleURL) }.value
        let dataSizeValue = await Task.detached(priority: .utility) { directoryTotalSize(at: dataURL) }.value
        appBundleSize = bundleSize
        dataSize = dataSizeValue
        isRefreshing = false
    }

    private static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

private func directoryTotalSize(at url: URL) -> Int64 {
    let fm = FileManager.default
    guard let enumerator = fm.enumerator(
        at: url,
        includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
        options: []
    ) else { return 0 }

    var total: Int64 = 0
    for case let fileURL as URL in enumerator {
        guard let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true else { continue }
        total += Int64(values.fileSize ?? 0)
    }
    return total
}
