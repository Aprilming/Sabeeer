import AppKit
import Combine
import MacSaberCore
import MacSaberShared
import SwiftUI

@MainActor
public final class QuickShelfModule: ToolModule {
    public let id = "quick_shelf"
    public let displayName = "快捷文件小窗"
    public let subtitle = "快捷键呼出跟随鼠标的分栏窗口，支持多选拖拽与筛选"
    public let symbolName = "folder.badge.gearshape"

    private let panelController = QuickShelfPanelController()
    private var cancellable: AnyCancellable?
    private let hotkeyRegistrationName = "quick_shelf_toggle"

    public var isEnabled: Bool {
        get { ConfigStore.shared.config.quickShelf.enabled }
        set { ConfigStore.shared.config.quickShelf.enabled = newValue }
    }

    public init() {}

    public func start() {
        registerHotkey()
        cancellable = ConfigStore.shared.$config
            .map(\.quickShelf.hotkey)
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.registerHotkey()
            }
    }

    public func stop() {
        cancellable?.cancel()
        cancellable = nil
        HotkeyManager.shared.unregister(name: hotkeyRegistrationName)
        panelController.hide()
    }

    private func registerHotkey() {
        guard isEnabled else { return }
        let hotkey = ConfigStore.shared.config.quickShelf.hotkey
        HotkeyManager.shared.register(name: hotkeyRegistrationName, hotkey: hotkey) { [weak self] in
            self?.panelController.toggleAtMouseLocation()
        }
    }

    public func showPreview() {
        panelController.showAtMouseLocation()
    }

    public func openWorkspaceEditor(editing workspaceID: UUID? = nil) {
        panelController.openWorkspaceEditor(editing: workspaceID)
    }

    public func makeSettingsView() -> AnyView {
        AnyView(QuickShelfSettingsView(module: self))
    }

    public func makeMenuBarItems() -> [NSMenuItem] {
        let item = NSMenuItem(
            title: "打开快捷文件小窗 (\(ConfigStore.shared.config.quickShelf.hotkey.displayString))",
            action: #selector(handleMenuBarTrigger),
            keyEquivalent: ""
        )
        item.target = self
        return [item]
    }

    @objc private func handleMenuBarTrigger() {
        panelController.toggleAtMouseLocation()
    }
}

public struct QuickShelfSettingsView: View {
    @ObservedObject private var store = ConfigStore.shared
    private let module: QuickShelfModule

    public init(module: QuickShelfModule) {
        self.module = module
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Header
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("快捷文件小窗")
                            .font(.title2.bold())
                        Text("使用全局快捷键在鼠标位置弹出多级分栏浮窗，支持多选并直接拖入 SSH 工具、浏览器或任意应用。")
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

                // Hotkey & Enable
                GroupBox("基础设置") {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle("启用快捷文件小窗", isOn: $store.config.quickShelf.enabled)
                            .onChange(of: store.config.quickShelf.enabled) { enabled in
                                if enabled { module.start() } else { module.stop() }
                            }

                        HStack {
                            Text("全局呼出快捷键")
                            Spacer()
                            HotkeyRecorderView(hotkey: $store.config.quickShelf.hotkey)
                            Button("恢复默认") {
                                store.config.quickShelf.hotkey = .defaultQuickShelf
                            }
                            .buttonStyle(.link)
                        }
                    }
                    .padding(6)
                }

                // Workspaces list
                GroupBox("工作空间（显示在小窗顶部，支持多组切换）") {
                    VStack(alignment: .leading, spacing: 8) {
                        if store.config.quickShelf.workspaces.isEmpty {
                            Text("暂无工作空间，点击下方按钮添加。")
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 8)
                        } else {
                            ForEach(store.config.quickShelf.workspaces) { ws in
                                HStack(spacing: 10) {
                                    Image(systemName: ws.symbolName)
                                        .font(.system(size: 14))
                                        .frame(width: 24, height: 24)
                                        .background(
                                            RoundedRectangle(cornerRadius: 6)
                                                .fill(Color.accentColor.opacity(store.config.quickShelf.currentWorkspace.id == ws.id ? 0.16 : 0.06))
                                        )
                                        .foregroundStyle(store.config.quickShelf.currentWorkspace.id == ws.id ? Color.accentColor : Color.primary)

                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(ws.name)
                                                .font(.body.weight(.medium))
                                            Text(ws.mode.displayName)
                                                .font(.caption2)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1)
                                                .background(Capsule().fill(Color.secondary.opacity(0.14)))
                                                .foregroundStyle(.secondary)
                                        }
                                        Text(workspaceSubtitle(ws))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }

                                    Spacer()

                                    Button("编辑") {
                                        module.openWorkspaceEditor(editing: ws.id)
                                    }
                                    .buttonStyle(.borderless)

                                    if store.config.quickShelf.workspaces.count > 1 {
                                        Button(role: .destructive) {
                                            deleteWorkspace(ws.id)
                                        } label: {
                                            Image(systemName: "trash")
                                                .foregroundStyle(.red)
                                        }
                                        .buttonStyle(.borderless)
                                    }
                                }
                                .padding(.vertical, 3)
                            }
                        }

                        Divider()

                        HStack {
                            Button {
                                module.openWorkspaceEditor(editing: nil)
                            } label: {
                                Label("新建工作空间...", systemImage: "plus.circle")
                            }
                            Spacer()
                        }
                    }
                    .padding(6)
                }

                // Behavior
                GroupBox("交互与显示") {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle("鼠标悬停自动展开子文件夹", isOn: $store.config.quickShelf.expandOnHover)

                        if store.config.quickShelf.expandOnHover {
                            HStack {
                                Text("悬停展开延迟：\(store.config.quickShelf.hoverDelayMs) ms")
                                Spacer()
                                Slider(
                                    value: Binding(
                                        get: { Double(store.config.quickShelf.hoverDelayMs) },
                                        set: { store.config.quickShelf.hoverDelayMs = Int($0) }
                                    ),
                                    in: 50...500,
                                    step: 25
                                )
                                .frame(width: 200)
                            }
                        }

                        Toggle("拖拽完成后自动隐藏小窗", isOn: $store.config.quickShelf.hideAfterDrag)
                        Toggle("显示隐藏文件（以 . 开头）", isOn: $store.config.quickShelf.showHiddenFiles)

                        Stepper(
                            "同屏最大展开列数：\(max(3, store.config.quickShelf.maxVisibleColumns)) 列",
                            value: $store.config.quickShelf.maxVisibleColumns,
                            in: 3...5
                        )
                    }
                    .padding(6)
                }
            }
            .padding(20)
        }
    }

    private func workspaceSubtitle(_ ws: ShelfWorkspace) -> String {
        switch ws.mode {
        case .customFolders:
            let names = ws.folders.map(\.displayName)
            return names.isEmpty ? "空列表" : "\(names.count) 项：\(names.joined(separator: "、"))"
        case .subfolders:
            return ws.rootFolderPath.isEmpty ? "未选择目录" : ws.rootFolderPath
        }
    }

    private func deleteWorkspace(_ id: UUID) {
        guard store.config.quickShelf.workspaces.count > 1 else { return }
        store.config.quickShelf.workspaces.removeAll { $0.id == id }
        if store.config.quickShelf.activeWorkspaceID == id {
            store.config.quickShelf.activeWorkspaceID = store.config.quickShelf.workspaces.first?.id
        }
    }
}
