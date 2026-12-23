import MacSaberCore
import MacSaberShared
import SwiftUI

public struct AIQuotaSettingsView: View {
    @ObservedObject private var configStore = ConfigStore.shared
    @ObservedObject private var store = AIQuotaStore.shared
    private let module: AIQuotaModule

    @State private var editingScript: AIQuotaCustomScript?
    @State private var isCreatingNewScript = false

    public init(module: AIQuotaModule) {
        self.module = module
    }

    private var cfg: AIQuotaConfig { configStore.config.aiQuota }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Header
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("AI 额度查询")
                            .font(.title2.bold())
                        Text("汇总 Agy、Codex / ChatGPT、Claude Code 及自定义 JS 脚本额度，支持菜单栏显示默认 AI 并点击查看全部。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("立即刷新全部") {
                        store.refreshAllEnabledNow()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!cfg.enabled || store.enabledProviders.isEmpty)
                }

                // General card
                settingsCard {
                    settingsRow(
                        title: "启用 AI 额度查询",
                        subtitle: "在后台按设定间隔或手动查询已开启的 AI 账号额度。"
                    ) {
                        Toggle("", isOn: Binding(
                            get: { cfg.enabled },
                            set: { on in
                                configStore.config.aiQuota.enabled = on
                                if on { module.start() } else { module.stop() }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }

                    Divider()

                    settingsRow(
                        title: "在菜单栏显示默认 AI 额度",
                        subtitle: "在系统菜单栏展示当前默认 AI 的剩余额度，左键点击展开查看全部 AI 额度。"
                    ) {
                        Toggle("", isOn: $configStore.config.aiQuota.showInMenuBar)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .disabled(!cfg.enabled)
                    }

                    Divider()

                    settingsRow(
                        title: "菜单栏默认显示的 AI",
                        subtitle: "选择哪一个已启用的 AI 额度源直接展示在菜单栏图标旁。"
                    ) {
                        let enabled = store.enabledProviders
                        if enabled.isEmpty {
                            Text("请先启用至少一个查询源")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Picker("", selection: Binding(
                                get: { store.defaultProvider?.id ?? enabled.first?.id ?? "" },
                                set: { configStore.config.aiQuota.defaultProviderID = $0 }
                            )) {
                                ForEach(enabled) { p in
                                    Text(p.name).tag(p.id)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 170)
                        }
                    }
                }

                // Built-in providers card
                settingsCard {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("内置 CLI 额度源")
                                .font(.system(size: 13, weight: .semibold))
                            Spacer()
                            Button {
                                store.refreshCLIAvailability(allowLoginShell: true, allowInteractiveShell: true, forceRefresh: true)
                            } label: {
                                if store.isCheckingCLIs {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Label("重新检测命令", systemImage: "arrow.clockwise")
                                        .font(.caption)
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(store.isCheckingCLIs)
                        }
                        Text("自动检测本地命令，未安装对应 CLI 时开关将禁用无法开启。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 10) {
                        builtInRow(
                            id: "agy",
                            title: "Agy 额度查询",
                            installedSubtitle: "调用 agy usage --json 查询 Antigravity 账号 5 小时与每周额度。",
                            missingHint: store.agyNonCLIDetected
                                ? "检测到非 CLI 版 agy（不支持 usage 额度查询），请安装 Antigravity CLI 后再开启。"
                                : "未检测到 agy 命令，请先安装 Antigravity CLI 后再开启。",
                            isInstalled: store.agyInstalled,
                            isEnabled: $configStore.config.aiQuota.agyEnabled,
                            interval: $configStore.config.aiQuota.agyRefreshInterval
                        )

                        Divider()

                        builtInRow(
                            id: "codex",
                            title: "Codex / ChatGPT 额度查询",
                            installedSubtitle: "通过 Codex（CLI 或桌面版）查询 ChatGPT 订阅共享额度与下一次重置时间。",
                            missingHint: "未检测到 Codex（CLI 或桌面版 Codex.app），请先安装后再开启。",
                            isInstalled: store.codexInstalled,
                            isEnabled: $configStore.config.aiQuota.codexEnabled,
                            interval: $configStore.config.aiQuota.codexRefreshInterval
                        )

                        Divider()

                        builtInRow(
                            id: "claude",
                            title: "Claude Code 额度查询",
                            installedSubtitle: "支持 Claude Code（CLI 或桌面版 Claude.app）查询 5 小时与每周额度及重置时间。",
                            missingHint: "未检测到 Claude Code（CLI 或桌面版 Claude.app），请先安装后再开启。",
                            isInstalled: store.claudeInstalled,
                            isEnabled: $configStore.config.aiQuota.claudeEnabled,
                            interval: $configStore.config.aiQuota.claudeRefreshInterval
                        )
                    }
                    .disabled(!cfg.enabled)
                    .opacity(cfg.enabled ? 1.0 : 0.6)
                }

                // Custom JS Scripts card
                settingsCard {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("自定义 JS 代码查询")
                                    .font(.system(size: 13, weight: .semibold))
                                Text(store.nodeInstalled ? "运行时：Node.js" : "运行时：内置 JavaScriptCore")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(store.nodeInstalled ? Color.green : Color.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Capsule().fill((store.nodeInstalled ? Color.green : Color.secondary).opacity(0.14)))
                            }
                            Text("编写 JavaScript 代码查询任意 AI 平台或中转站接口，支持 async/await、fetch() 与自定义返回格式。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            isCreatingNewScript = true
                            editingScript = AIQuotaCustomScript(
                                script: store.nodeInstalled ? AIQuotaCustomScript.defaultTemplate : AIQuotaCustomScript.jscSyncTemplate
                            )
                        } label: {
                            Label("添加 JS 查询", systemImage: "plus")
                        }
                        .buttonStyle(.bordered)
                    }

                    if cfg.customScripts.isEmpty {
                        Divider()
                        Text("暂无自定义 JS 查询脚本，点击右上角「添加 JS 查询」即可创建。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 6)
                    } else {
                        ForEach(cfg.customScripts) { script in
                            Divider()
                            customScriptRow(script)
                        }
                    }
                }
                .disabled(!cfg.enabled)
                .opacity(cfg.enabled ? 1.0 : 0.6)
            }
            .padding(20)
        }
        .onAppear {
            store.refreshCLIAvailability(allowLoginShell: false)
            store.ensureValidDefaultProvider()
        }
        .sheet(item: $editingScript) { script in
            AIQuotaJSScriptEditorSheet(
                initialScript: script,
                isNew: isCreatingNewScript,
                nodeInstalled: store.nodeInstalled,
                onSave: { updated in
                    if let idx = configStore.config.aiQuota.customScripts.firstIndex(where: { $0.id == updated.id }) {
                        configStore.config.aiQuota.customScripts[idx] = updated
                    } else {
                        configStore.config.aiQuota.customScripts.append(updated)
                    }
                    editingScript = nil
                    if updated.enabled {
                        store.refresh(providerID: updated.providerID, force: true)
                    }
                },
                onCancel: {
                    editingScript = nil
                }
            )
            .sabeeerDisableFocusRing()
        }
    }

    // MARK: - Subviews

    @ViewBuilder
    private func builtInRow(
        id: String,
        title: String,
        installedSubtitle: String,
        missingHint: String,
        isInstalled: Bool,
        isEnabled: Binding<Bool>,
        interval: Binding<LaunchpadAgyQuotaRefreshInterval>
    ) -> some View {
        let active = isInstalled && isEnabled.wrappedValue
        let isLoading = store.loadingIDs.contains(id)
        let snapshot = store.snapshots[id]
        let errorMsg = store.errors[id]

        VStack(alignment: .leading, spacing: 8) {
            settingsRow(
                title: title,
                subtitle: isInstalled ? installedSubtitle : missingHint
            ) {
                Toggle("", isOn: Binding(
                    get: { active },
                    set: { on in
                        guard isInstalled else { return }
                        isEnabled.wrappedValue = on
                        if on {
                            store.refresh(providerID: id, force: true)
                        }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .disabled(!isInstalled)
            }

            if active {
                HStack(spacing: 10) {
                    Text("查询频率")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("", selection: interval) {
                        ForEach(LaunchpadAgyQuotaRefreshInterval.allCases) { item in
                            Text(item.displayName).tag(item)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 130)

                    Button {
                        store.refresh(providerID: id, force: true)
                    } label: {
                        if isLoading {
                            ProgressView().controlSize(.small).frame(width: 60)
                        } else {
                            Text("立即查询").frame(width: 60)
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(isLoading)
                }

                if let snap = snapshot {
                    Text("最近查询（\(snap.updatedTimeText)）：\(snap.summaryText)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if let err = errorMsg {
                    Text(snapshot != nil ? "最近刷新失败：\(err)" : err)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    private func customScriptRow(_ script: AIQuotaCustomScript) -> some View {
        let pid = script.providerID
        let isLoading = store.loadingIDs.contains(pid)
        let snap = store.snapshots[pid]
        let err = store.errors[pid]

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .foregroundStyle(script.enabled ? Color.purple : Color.secondary)
                    .frame(width: 20)

                VStack(alignment: .leading, spacing: 2) {
                    Text(script.name.isEmpty ? "未命名 JS 查询" : script.name)
                        .font(.system(size: 13, weight: .medium))
                    Text("刷新频率：\(script.refreshInterval.displayName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    store.refresh(providerID: pid, force: true)
                } label: {
                    if isLoading {
                        ProgressView().controlSize(.small).frame(width: 44)
                    } else {
                        Text("查询").frame(width: 44)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isLoading || !script.enabled)

                Button("编辑") {
                    isCreatingNewScript = false
                    editingScript = script
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(role: .destructive) {
                    configStore.config.aiQuota.customScripts.removeAll { $0.id == script.id }
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("删除此 JS 查询")

                Toggle("", isOn: Binding(
                    get: { script.enabled },
                    set: { on in
                        if let idx = configStore.config.aiQuota.customScripts.firstIndex(where: { $0.id == script.id }) {
                            configStore.config.aiQuota.customScripts[idx].enabled = on
                        }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }

            if let snap {
                Text("最近查询（\(snap.updatedTimeText)）：\(snap.summaryText)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 30)
            }
            if let err {
                Text(snap != nil ? "最近刷新失败：\(err)" : err)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(.leading, 30)
            }
        }
    }

    private func settingsCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func settingsRow<Control: View>(
        title: String,
        subtitle: String? = nil,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13))
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            control()
        }
    }
}

// MARK: - JS Script Editor Sheet

private struct AIQuotaJSScriptEditorSheet: View {
    @State private var draft: AIQuotaCustomScript
    let isNew: Bool
    let nodeInstalled: Bool
    let onSave: (AIQuotaCustomScript) -> Void
    let onCancel: () -> Void

    @State private var isTesting = false
    @State private var testOutput: String?
    @State private var testIsError = false

    init(
        initialScript: AIQuotaCustomScript,
        isNew: Bool,
        nodeInstalled: Bool,
        onSave: @escaping (AIQuotaCustomScript) -> Void,
        onCancel: @escaping () -> Void
    ) {
        _draft = State(initialValue: initialScript)
        self.isNew = isNew
        self.nodeInstalled = nodeInstalled
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(isNew ? "新增 JS 额度查询脚本" : "编辑 JS 额度查询脚本")
                    .font(.headline)
                Spacer()
                Text(nodeInstalled ? "Node.js（支持 async/fetch）" : "JavaScriptCore（同步短脚本；推荐安装 Node.js 支持完整超时强杀）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("名称")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("例如：DeepSeek / OpenRouter / 中转站", text: $draft.name)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("查询频率")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("", selection: $draft.refreshInterval) {
                        ForEach(LaunchpadAgyQuotaRefreshInterval.allCases) { item in
                            Text(item.displayName).tag(item)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 130)
                }
            }

            HStack(spacing: 8) {
                Text("JavaScript 代码")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("插入 HTTP 示例") {
                    draft.script = nodeInstalled ? AIQuotaCustomScript.defaultTemplate : AIQuotaCustomScript.jscSyncTemplate
                }
                .buttonStyle(.link)
                .font(.caption)

                Button("插入静态演示") {
                    draft.script = """
// 快速测试示例：直接返回模拟额度数据
return {
  groups: [
    {
      name: "Model A",
      fiveHourPercent: 86,
      weeklyPercent: 64,
      fiveHourResetTime: new Date(Date.now() + 2 * 3600 * 1000).toISOString()
    }
  ],
  subtitle: "余额 $18.50"
};
"""
                }
                .buttonStyle(.link)
                .font(.caption)
            }

            TextEditor(text: $draft.script)
                .font(.system(size: 12, design: .monospaced))
                .frame(minHeight: 220)
                .padding(6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                )

            if let output = testOutput {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: testIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(testIsError ? Color.orange : Color.green)
                    Text(output)
                        .font(.caption)
                        .foregroundStyle(testIsError ? Color.orange : Color.primary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill((testIsError ? Color.orange : Color.green).opacity(0.10))
                )
            }

            HStack {
                Button {
                    runTest()
                } label: {
                    if isTesting {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("测试中...")
                        }
                    } else {
                        Label("测试运行", systemImage: "play.fill")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(isTesting)

                Spacer()

                Button("取消") {
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)

                Button("保存") {
                    var toSave = draft
                    toSave.name = toSave.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if toSave.name.isEmpty { toSave.name = "自定义 JS" }
                    onSave(toSave)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 580, height: 480)
    }

    private func runTest() {
        isTesting = true
        testOutput = nil
        let scriptText = draft.script
        let label = draft.name.isEmpty ? "自定义 JS" : draft.name
        Task {
            let result = await AIQuotaJSScriptRunner.run(script: scriptText, defaultLabel: label)
            await MainActor.run {
                isTesting = false
                switch result {
                case .success(let snap):
                    testIsError = false
                    testOutput = "解析成功：\(snap.summaryText)"
                case .failure(let err):
                    testIsError = true
                    testOutput = err.localizedDescription
                }
            }
        }
    }
}
