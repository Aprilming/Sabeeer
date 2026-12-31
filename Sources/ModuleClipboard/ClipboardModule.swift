import AppKit
import Combine
import MacSaberCore
import MacSaberShared
import SwiftUI

@MainActor
public final class ClipboardModule: ToolModule {
    public let id = "clipboard"
    public let displayName = "粘贴板历史"
    public let subtitle = "Paste 风格贴边卡片 / 跟随鼠标浮动长条，支持纯文本粘贴、右键扩展与 OCR"
    public let symbolName = "doc.on.clipboard"

    private let panelController = ClipboardPanelController()
    private var hotkeyCancellable: AnyCancellable?
    private let hotkeyRegistrationName = "clipboard_toggle"
    private let onOpenSettings: (() -> Void)?

    public var isEnabled: Bool {
        get { ConfigStore.shared.config.clipboard.enabled }
        set { ConfigStore.shared.config.clipboard.enabled = newValue }
    }

    public init(onOpenSettings: (() -> Void)? = nil) {
        self.onOpenSettings = onOpenSettings
        panelController.onOpenSettings = onOpenSettings
    }

    public func start() {
        ClipboardStore.shared.startMonitoring()
        registerHotkey()
        hotkeyCancellable = ConfigStore.shared.$config
            .map(\.clipboard.hotkey)
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.registerHotkey()
            }
    }

    public func stop() {
        hotkeyCancellable?.cancel()
        hotkeyCancellable = nil
        HotkeyManager.shared.unregister(name: hotkeyRegistrationName)
        ClipboardStore.shared.stopMonitoring()
        panelController.hide()
    }

    private func registerHotkey() {
        guard isEnabled else { return }
        let hotkey = ConfigStore.shared.config.clipboard.hotkey
        HotkeyManager.shared.register(name: hotkeyRegistrationName, hotkey: hotkey) { [weak self] in
            self?.panelController.toggle()
        }
    }

    public func showPreview() {
        panelController.show()
    }

    public func makeSettingsView() -> AnyView {
        AnyView(ClipboardSettingsView(module: self))
    }

    public func makeMenuBarItems() -> [NSMenuItem] {
        let item = NSMenuItem(
            title: "打开粘贴板 (\(ConfigStore.shared.config.clipboard.hotkey.displayString))",
            action: #selector(handleMenuBarTrigger),
            keyEquivalent: ""
        )
        item.target = self
        return [item]
    }

    @objc private func handleMenuBarTrigger() {
        panelController.toggle()
    }
}

public struct ClipboardSettingsView: View {
    @ObservedObject private var configStore = ConfigStore.shared
    @ObservedObject private var clipboardStore = ClipboardStore.shared
    private let module: ClipboardModule

    @State private var isAccessibilityTrusted = ClipboardStore.isAccessibilityTrusted
    @State private var newPinboardName = ""
    @State private var maxHistoryInput = ""
    @FocusState private var isMaxHistoryFieldFocused: Bool

    public init(module: ClipboardModule) {
        self.module = module
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Header
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("粘贴板历史")
                            .font(.title2.bold())
                        Text("自动记录复制的文字、图片、链接与文件。支持左右键及鼠标移动切换选词动效、右键更多操作与纯文本粘贴。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("立即呼出预览") {
                        module.showPreview()
                    }
                    .buttonStyle(.borderedProminent)
                }

                Divider()

                // Accessibility Permission (always visible at top)
                GroupBox("权限状态") {
                    HStack(spacing: 10) {
                        Image(systemName: isAccessibilityTrusted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(isAccessibilityTrusted ? .green : .orange)
                            .font(.title3)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(isAccessibilityTrusted ? "辅助功能权限：已授权" : "辅助功能权限：未授权")
                                .font(.callout.weight(.medium))
                            Text(
                                isAccessibilityTrusted
                                    ? "已授予辅助功能权限，可直接模拟 ⌘V 自动粘贴到当前活动应用。"
                                    : "需要授予「辅助功能」权限才能直接自动粘贴（未授权时仅复制到剪贴板）。"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if !isAccessibilityTrusted {
                            Button("授权权限") {
                                ClipboardStore.requestAccessibilityPermission(openSystemSettings: true)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        Button("刷新状态") {
                            isAccessibilityTrusted = ClipboardStore.isAccessibilityTrusted
                        }
                        .buttonStyle(.link)
                        .controlSize(.small)
                    }
                    .padding(6)
                }

                // Basic & Hotkey
                GroupBox("基础设置") {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle("启用粘贴板历史", isOn: $configStore.config.clipboard.enabled)
                            .onChange(of: configStore.config.clipboard.enabled) { enabled in
                                if enabled { module.start() } else { module.stop() }
                            }

                        HStack {
                            Text("全局呼出快捷键")
                            Spacer()
                            HotkeyRecorderView(hotkey: $configStore.config.clipboard.hotkey)
                            Button("恢复默认 (⇧⌘V)") {
                                configStore.config.clipboard.hotkey = .defaultClipboard
                            }
                            .buttonStyle(.link)
                        }
                    }
                    .padding(6)
                }

                // Display Style & Position
                GroupBox("外观与位置") {
                    VStack(alignment: .leading, spacing: 14) {
                        Picker("展示样式", selection: $configStore.config.clipboard.displayStyle) {
                            ForEach(ClipboardDisplayStyle.allCases, id: \.self) { style in
                                Text(style.displayName).tag(style)
                            }
                        }
                        .pickerStyle(.segmented)

                        if configStore.config.clipboard.displayStyle == .edgeDock {
                            HStack {
                                Text("贴边停靠位置")
                                Spacer()
                                Picker("", selection: $configStore.config.clipboard.edgePosition) {
                                    ForEach(ClipboardEdgePosition.allCases, id: \.self) { pos in
                                        Text(pos.displayName).tag(pos)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                                .frame(width: 300)
                            }

                            Toggle("启用切换选词缩放动效（选中卡片自动放大凸起）", isOn: $configStore.config.clipboard.enableMagnificationEffect)
                        } else {
                            Text("浮动小长条会在呼出时自动定位到当前鼠标附近，并智能避开屏幕边缘。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Toggle("鼠标移动自动切换选词", isOn: $configStore.config.clipboard.enableHoverSelection)
                        Toggle("启用链接样式预览（关闭后按普通文本显示）", isOn: $configStore.config.clipboard.enableLinkPreview)
                    }
                    .padding(6)
                }

                // Paste Behavior
                GroupBox("粘贴行为") {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle("选中后直接粘贴到当前活动应用", isOn: $configStore.config.clipboard.pasteDirectly)
                        Toggle("默认粘贴为纯文本（关闭时按 ⇧↩ 或右键可粘贴为纯文本）", isOn: $configStore.config.clipboard.plainTextByDefault)
                    }
                    .padding(6)
                }

                // Pinboards management
                GroupBox("收藏夹管理") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(configStore.config.clipboard.pinboards) { board in
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(Color(nsColor: NSColor(clipboardHex: board.colorHex) ?? .systemOrange))
                                    .frame(width: 10, height: 10)
                                Text(board.name)
                                    .font(.body)
                                Spacer()
                                if configStore.config.clipboard.pinboards.count > 1 {
                                    Button(role: .destructive) {
                                        configStore.config.clipboard.pinboards.removeAll { $0.id == board.id }
                                    } label: {
                                        Image(systemName: "trash")
                                            .foregroundStyle(.red)
                                    }
                                    .buttonStyle(.borderless)
                                }
                            }
                            .padding(.vertical, 2)
                        }

                        Divider()

                        HStack {
                            TextField("输入新收藏夹名称...", text: $newPinboardName)
                                .textFieldStyle(.roundedBorder)
                            Button("添加") {
                                let trimmed = newPinboardName.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !trimmed.isEmpty else { return }
                                let palette = ["#0A84FF", "#30D158", "#FF9F0A", "#BF5AF2", "#FF375F", "#64D2FF"]
                                let color = palette[configStore.config.clipboard.pinboards.count % palette.count]
                                configStore.config.clipboard.pinboards.append(
                                    ClipboardPinboard(name: trimmed, colorHex: color)
                                )
                                newPinboardName = ""
                            }
                            .disabled(newPinboardName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    .padding(6)
                }

                // History & Storage
                GroupBox("历史记录与存储") {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(
                                    configStore.config.clipboard.maxHistoryCount == 0
                                        ? "保留历史条数上限：不限制"
                                        : "保留历史条数上限：\(configStore.config.clipboard.maxHistoryCount) 条"
                                )
                                Text("超出上限时自动清理最早的未收藏记录（输入 0 表示不限制，范围 0 ~ 10000）。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            HStack(spacing: 6) {
                                TextField("数量", text: $maxHistoryInput)
                                    .textFieldStyle(.roundedBorder)
                                    .multilineTextAlignment(.trailing)
                                    .frame(width: 72)
                                    .focused($isMaxHistoryFieldFocused)
                                    .onSubmit {
                                        commitMaxHistoryInput()
                                    }
                                    .onChange(of: isMaxHistoryFieldFocused) { focused in
                                        if !focused {
                                            commitMaxHistoryInput()
                                        }
                                    }
                                Text("条")
                                    .foregroundStyle(.secondary)

                                Stepper(
                                    "",
                                    value: $configStore.config.clipboard.maxHistoryCount,
                                    in: 0...10_000,
                                    step: 10
                                )
                                .labelsHidden()

                                Menu("预设") {
                                    ForEach([50, 100, 200, 500, 1000, 0], id: \.self) { count in
                                        Button(count == 0 ? "不限制" : "\(count) 条") {
                                            applyMaxHistoryCount(count)
                                        }
                                    }
                                }
                                .frame(width: 68)
                            }
                        }

                        HStack {
                            Text("当前已保存 \(clipboardStore.items.count) 条记录")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("清空未收藏历史") {
                                clipboardStore.clearHistory(keepPinned: true)
                            }
                            Button("清空全部", role: .destructive) {
                                clipboardStore.clearHistory(keepPinned: false)
                            }
                        }
                    }
                    .padding(6)
                }

                // Shortcuts reference
                GroupBox("快捷键速查") {
                    VStack(alignment: .leading, spacing: 6) {
                        shortcutRow("← / → / ↑ / ↓ 或 移动鼠标", "切换选中卡片（带缩放动效）")
                        shortcutRow("↩ (回车) / 单击卡片", "粘贴选中项目")
                        shortcutRow("⇧↩ (Shift + 回车)", "粘贴为纯文本")
                        shortcutRow("⌘1 ~ ⌘9", "快速粘贴第 1~9 项（加 ⇧ 为纯文本）")
                        shortcutRow("Space (空格)", "快速预览大图或完整文本")
                        shortcutRow("右键卡片", "粘贴 / 纯文本 / 预览 / 打开 / 重命名 / 编辑 / 旋转 / OCR 提取文字 / 收藏 / 删除")
                        shortcutRow("⌘F / Esc", "搜索 / 关闭粘贴板")
                    }
                    .padding(6)
                }
            }
            .padding(20)
        }
        .onAppear {
            isAccessibilityTrusted = ClipboardStore.isAccessibilityTrusted
            maxHistoryInput = "\(configStore.config.clipboard.maxHistoryCount)"
        }
        .onChange(of: configStore.config.clipboard.maxHistoryCount) { newValue in
            let text = "\(newValue)"
            if maxHistoryInput != text && !isMaxHistoryFieldFocused {
                maxHistoryInput = text
            }
            clipboardStore.enforceHistoryLimit()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            isAccessibilityTrusted = ClipboardStore.isAccessibilityTrusted
        }
    }

    private func commitMaxHistoryInput() {
        let trimmed = maxHistoryInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = Int(trimmed) {
            let clamped = min(max(0, parsed), 10_000)
            applyMaxHistoryCount(clamped)
        } else {
            maxHistoryInput = "\(configStore.config.clipboard.maxHistoryCount)"
        }
    }

    private func applyMaxHistoryCount(_ count: Int) {
        configStore.config.clipboard.maxHistoryCount = count
        maxHistoryInput = "\(count)"
        clipboardStore.enforceHistoryLimit()
    }

    private func shortcutRow(_ keys: String, _ desc: String) -> some View {
        HStack {
            Text(keys)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(.primary)
                .frame(width: 190, alignment: .leading)
            Text(desc)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
    }
}
