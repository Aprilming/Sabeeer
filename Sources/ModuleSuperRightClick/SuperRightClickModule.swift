import AppKit
import MacSaberCore
import MacSaberShared
import SwiftUI
import UniformTypeIdentifiers

@MainActor
public final class SuperRightClickModule: ToolModule {
    public let id = "super_right_click"
    public let displayName = "超级右键"
    public let subtitle = "增强 Finder 右键菜单：复制路径、新建文件、终端、剪切、直删等"
    public let symbolName = "cursorarrow.click.2"

    public var isEnabled: Bool {
        get { ConfigStore.shared.config.superRightClick.enabled }
        set { ConfigStore.shared.config.superRightClick.enabled = newValue }
    }

    public init() {}

    public func start() {
        SuperRightClickExecutor.shared.startListening()
        ConfigStore.shared.broadcastConfig()
    }

    public func stop() {
        SuperRightClickExecutor.shared.stopListening()
    }

    public func makeSettingsView() -> AnyView {
        AnyView(SuperRightClickSettingsView(module: self))
    }
}

public struct SuperRightClickSettingsView: View {
    @ObservedObject private var store = ConfigStore.shared
    private let module: SuperRightClickModule

    @State private var extensionStatusText: String = "检测中..."
    @State private var isExtensionEnabled: Bool = false
    @State private var newTemplateName: String = ""
    @State private var newTemplateExt: String = ""
    @State private var draggingMenuKind: SuperRightClickMenuItemKind?

    public init(module: SuperRightClickModule) {
        self.module = module
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Header
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("超级右键")
                            .font(.title2.bold())
                        Text("通过原生 Finder Sync 扩展增强访达右键菜单，所有选项修改后实时生效。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: $store.config.superRightClick.enabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .onChange(of: store.config.superRightClick.enabled) { enabled in
                            if enabled { module.start() } else { module.stop() }
                        }
                }

                Divider()

                // Extension Status Card
                GroupBox("Finder 扩展状态") {
                    HStack(spacing: 12) {
                        Image(systemName: isExtensionEnabled ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(isExtensionEnabled ? .green : .orange)
                            .font(.title3)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(extensionStatusText)
                                .font(.callout.weight(.medium))
                            Text("如右键未出现菜单，请点击「启用扩展」或在「系统设置 → 通用 → 登录项与扩展」中勾选 Sabeeer。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Button("启用扩展") {
                            enableExtension()
                        }
                        .buttonStyle(.borderedProminent)

                        Button("重启 Finder") {
                            restartFinder()
                        }

                        Button("刷新状态") {
                            refreshExtensionStatus()
                        }
                    }
                    .padding(6)
                }

                // Feature Toggles & Ordering
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("拖拽行或点击右侧箭头即可调整访达右键菜单的显示顺序")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("恢复默认顺序") {
                                store.config.superRightClick.menuOrder = SuperRightClickMenuItemKind.defaultOrder
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                        }

                        Divider()

                        let ordered = store.config.superRightClick.menuOrder
                        ForEach(Array(ordered.enumerated()), id: \.element) { idx, kind in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 10) {
                                    Image(systemName: "line.3.horizontal")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                        .frame(width: 14)

                                    Toggle("", isOn: bindingForMenuKind(kind))
                                        .labelsHidden()

                                    Image(systemName: kind.symbolName)
                                        .frame(width: 18)
                                        .foregroundStyle(.secondary)

                                    Text(kind.displayName)

                                    Spacer()

                                    Button {
                                        moveMenuKind(at: idx, direction: -1)
                                    } label: {
                                        Image(systemName: "arrow.up")
                                    }
                                    .buttonStyle(.borderless)
                                    .disabled(idx == 0)

                                    Button {
                                        moveMenuKind(at: idx, direction: 1)
                                    } label: {
                                        Image(systemName: "arrow.down")
                                    }
                                    .buttonStyle(.borderless)
                                    .disabled(idx == ordered.count - 1)
                                }
                                .padding(.vertical, 2)
                                .contentShape(Rectangle())
                                .onDrag {
                                    draggingMenuKind = kind
                                    return NSItemProvider(object: kind.rawValue as NSString)
                                }
                                .onDrop(
                                    of: [UTType.text],
                                    delegate: MenuKindDropDelegate(
                                        targetKind: kind,
                                        draggingKind: $draggingMenuKind,
                                        menuOrder: $store.config.superRightClick.menuOrder
                                    )
                                )

                                if kind == .copyPath && store.config.superRightClick.showCopyPath {
                                    Toggle("复制路径时自动转义空格（\\ ）", isOn: $store.config.superRightClick.escapeSpacesInPath)
                                        .padding(.leading, 44)
                                        .font(.callout)
                                }

                                if kind == .directDelete && store.config.superRightClick.showDirectDelete {
                                    Toggle("直接删除前弹出二次确认框（推荐）", isOn: $store.config.superRightClick.confirmBeforeDirectDelete)
                                        .padding(.leading, 44)
                                        .font(.callout)
                                }
                            }
                        }
                    }
                    .padding(6)
                } label: {
                    Text("右键菜单项开关与排序")
                }

                // Terminals
                GroupBox("终端工具列表（在终端中打开）") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array($store.config.superRightClick.terminalApps.enumerated()), id: \.element.id) { idx, $app in
                            HStack(spacing: 10) {
                                Toggle("", isOn: $app.isEnabled).labelsHidden()
                                Image(nsImage: NSWorkspace.shared.icon(forFile: app.bundlePath))
                                    .resizable()
                                    .frame(width: 20, height: 20)
                                Text(app.name)
                                    .frame(width: 140, alignment: .leading)
                                Text(app.bundlePath)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Button {
                                    moveItem(&store.config.superRightClick.terminalApps, at: idx, direction: -1)
                                } label: {
                                    Image(systemName: "arrow.up")
                                }
                                .buttonStyle(.borderless)
                                .disabled(idx == 0)

                                Button {
                                    moveItem(&store.config.superRightClick.terminalApps, at: idx, direction: 1)
                                } label: {
                                    Image(systemName: "arrow.down")
                                }
                                .buttonStyle(.borderless)
                                .disabled(idx == store.config.superRightClick.terminalApps.count - 1)

                                Button(role: .destructive) {
                                    store.config.superRightClick.terminalApps.removeAll { $0.id == app.id }
                                } label: {
                                    Image(systemName: "trash").foregroundStyle(.red)
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                        Divider()
                        Button {
                            pickApp { entry in
                                store.config.superRightClick.terminalApps.append(entry)
                            }
                        } label: {
                            Label("添加终端应用...", systemImage: "plus.app")
                        }
                    }
                    .padding(6)
                }

                // Open With Apps
                GroupBox("常用打开方式（其他应用打开）") {
                    VStack(alignment: .leading, spacing: 8) {
                        if store.config.superRightClick.openWithApps.isEmpty {
                            Text("暂未配置常用应用，点击下方按钮选择任意 .app。")
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 4)
                        } else {
                            ForEach(Array($store.config.superRightClick.openWithApps.enumerated()), id: \.element.id) { idx, $app in
                                HStack(spacing: 10) {
                                    Toggle("", isOn: $app.isEnabled).labelsHidden()
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: app.bundlePath))
                                        .resizable()
                                        .frame(width: 20, height: 20)
                                    Text(app.name)
                                        .frame(width: 140, alignment: .leading)
                                    Text(app.bundlePath)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer()
                                    Button {
                                        moveItem(&store.config.superRightClick.openWithApps, at: idx, direction: -1)
                                    } label: {
                                        Image(systemName: "arrow.up")
                                    }
                                    .buttonStyle(.borderless)
                                    .disabled(idx == 0)

                                    Button {
                                        moveItem(&store.config.superRightClick.openWithApps, at: idx, direction: 1)
                                    } label: {
                                        Image(systemName: "arrow.down")
                                    }
                                    .buttonStyle(.borderless)
                                    .disabled(idx == store.config.superRightClick.openWithApps.count - 1)

                                    Button(role: .destructive) {
                                        store.config.superRightClick.openWithApps.removeAll { $0.id == app.id }
                                    } label: {
                                        Image(systemName: "trash").foregroundStyle(.red)
                                    }
                                    .buttonStyle(.borderless)
                                }
                            }
                        }
                        Divider()
                        Button {
                            pickApp { entry in
                                store.config.superRightClick.openWithApps.append(entry)
                            }
                        } label: {
                            Label("添加应用...", systemImage: "plus.app")
                        }
                    }
                    .padding(6)
                }

                // New File Templates
                GroupBox("新建文件类型模板") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array($store.config.superRightClick.newFileTemplates.enumerated()), id: \.element.id) { idx, $tpl in
                            HStack(spacing: 10) {
                                Toggle("", isOn: $tpl.isEnabled).labelsHidden()
                                Text(tpl.name)
                                    .frame(width: 160, alignment: .leading)
                                Text(".\(tpl.fileExtension)")
                                    .font(.system(.caption, design: .monospaced))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.secondary.opacity(0.15))
                                    .cornerRadius(4)
                                Spacer()
                                Button {
                                    moveItem(&store.config.superRightClick.newFileTemplates, at: idx, direction: -1)
                                } label: {
                                    Image(systemName: "arrow.up")
                                }
                                .buttonStyle(.borderless)
                                .disabled(idx == 0)

                                Button {
                                    moveItem(&store.config.superRightClick.newFileTemplates, at: idx, direction: 1)
                                } label: {
                                    Image(systemName: "arrow.down")
                                }
                                .buttonStyle(.borderless)
                                .disabled(idx == store.config.superRightClick.newFileTemplates.count - 1)

                                Button(role: .destructive) {
                                    store.config.superRightClick.newFileTemplates.removeAll { $0.id == tpl.id }
                                } label: {
                                    Image(systemName: "trash").foregroundStyle(.red)
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                        Divider()
                        HStack(spacing: 8) {
                            TextField("显示名称（如 Go 源码）", text: $newTemplateName)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 170)
                            TextField("后缀（如 go）", text: $newTemplateExt)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 100)
                            Button("添加类型") {
                                addCustomTemplate()
                            }
                            .disabled(newTemplateExt.trimmingCharacters(in: .whitespaces).isEmpty)
                            Spacer()
                            Button("打开模板目录") {
                                NSWorkspace.shared.open(MacSaberConstants.templatesDirectory)
                            }
                            .buttonStyle(.link)
                        }
                    }
                    .padding(6)
                }
            }
            .padding(20)
        }
        .onAppear {
            refreshExtensionStatus()
        }
    }

    private func bindingForMenuKind(_ kind: SuperRightClickMenuItemKind) -> Binding<Bool> {
        switch kind {
        case .newFile: return $store.config.superRightClick.showNewFile
        case .openInTerminal: return $store.config.superRightClick.showOpenInTerminal
        case .copyPath: return $store.config.superRightClick.showCopyPath
        case .openWithApps: return $store.config.superRightClick.showOpenWithApps
        case .cutAndPaste: return $store.config.superRightClick.showCutAndPaste
        case .airDrop: return $store.config.superRightClick.showAirDrop
        case .toggleFileVisibility: return $store.config.superRightClick.showToggleFileVisibility
        case .toggleHidden: return $store.config.superRightClick.showToggleHidden
        case .directDelete: return $store.config.superRightClick.showDirectDelete
        }
    }

    private func moveMenuKind(at index: Int, direction: Int) {
        let target = index + direction
        guard target >= 0 && target < store.config.superRightClick.menuOrder.count else { return }
        store.config.superRightClick.menuOrder.swapAt(index, target)
    }

    private func moveItem<T>(_ list: inout [T], at index: Int, direction: Int) {
        let target = index + direction
        guard target >= 0 && target < list.count else { return }
        list.swapAt(index, target)
    }

    private func addCustomTemplate() {
        let ext = newTemplateExt
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !ext.isEmpty else { return }
        let name = newTemplateName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "\(ext.uppercased()) 文件 (.\(ext))"
            : newTemplateName.trimmingCharacters(in: .whitespacesAndNewlines)
        store.config.superRightClick.newFileTemplates.append(
            NewFileTemplate(name: name, fileExtension: ext)
        )
        newTemplateName = ""
        newTemplateExt = ""
    }

    private func pickApp(completion: @escaping (AppEntry) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "选择应用"
        if panel.runModal() == .OK, let url = panel.url {
            let name = url.deletingPathExtension().lastPathComponent
            completion(AppEntry(name: name, bundlePath: url.path, isEnabled: true))
        }
    }

    private func refreshExtensionStatus() {
        let output = runShell("/usr/bin/pluginkit", args: ["-m", "-v", "-i", MacSaberConstants.finderSyncBundleID])
        if output.contains("+") && output.contains(MacSaberConstants.finderSyncBundleID) {
            isExtensionEnabled = true
            extensionStatusText = "Finder 扩展已启用 (\(MacSaberConstants.finderSyncBundleID))"
        } else if output.contains(MacSaberConstants.finderSyncBundleID) {
            isExtensionEnabled = false
            extensionStatusText = "Finder 扩展已注册，但尚未在系统设置中勾选启用"
        } else {
            isExtensionEnabled = false
            extensionStatusText = "未检测到已注册的 Finder 扩展（请通过 Sabeeer.app 运行）"
        }
    }

    private func enableExtension() {
        let appexURL = Bundle.main.bundleURL
            .appendingPathComponent("Contents/PlugIns/MacSaberFinderSync.appex")
        if FileManager.default.fileExists(atPath: appexURL.path) {
            _ = runShell("/usr/bin/pluginkit", args: ["-a", appexURL.path])
        }
        _ = runShell("/usr/bin/pluginkit", args: ["-e", "use", "-i", MacSaberConstants.finderSyncBundleID])
        refreshExtensionStatus()
    }

    private func restartFinder() {
        _ = runShell("/usr/bin/killall", args: ["Finder"])
    }

    @discardableResult
    private func runShell(_ path: String, args: [String]) -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        try? proc.run()
        proc.waitUntilExit()
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }
}

private struct MenuKindDropDelegate: DropDelegate {
    let targetKind: SuperRightClickMenuItemKind
    @Binding var draggingKind: SuperRightClickMenuItemKind?
    @Binding var menuOrder: [SuperRightClickMenuItemKind]

    func dropEntered(info: DropInfo) {
        guard let dragging = draggingKind,
              dragging != targetKind,
              let fromIndex = menuOrder.firstIndex(of: dragging),
              let toIndex = menuOrder.firstIndex(of: targetKind)
        else { return }
        withAnimation(.easeInOut(duration: 0.15)) {
            menuOrder.move(fromOffsets: IndexSet(integer: fromIndex), toOffset: toIndex > fromIndex ? toIndex + 1 : toIndex)
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingKind = nil
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
}
