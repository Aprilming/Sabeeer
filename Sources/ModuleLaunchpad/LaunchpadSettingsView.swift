import AppKit
import Carbon
import MacSaberCore
import MacSaberShared
import SwiftUI
import UniformTypeIdentifiers

public enum LaunchpadSettingsTab: String, CaseIterable, Identifiable {
    case general
    case appearance
    case layout
    case widgets
    case locations
    case hiddenApps

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: return "通用"
        case .appearance: return "外观"
        case .layout: return "布局"
        case .widgets: return "小组件"
        case .locations: return "应用位置"
        case .hiddenApps: return "已隐藏 App"
        }
    }

    public var symbolName: String {
        switch self {
        case .general: return "gearshape"
        case .appearance: return "paintbrush"
        case .layout: return "square.grid.3x3"
        case .widgets: return "rectangle.3.group"
        case .locations: return "folder"
        case .hiddenApps: return "eye.slash"
        }
    }

    public var subtitle: String {
        switch self {
        case .general: return "启动方式、快捷键与触发方式"
        case .appearance: return "背景、文字与显示效果"
        case .layout: return "场景、网格布局与备份恢复"
        case .widgets: return "在启动台中显示的小组件"
        case .locations: return "扫描应用的文件夹位置"
        case .hiddenApps: return "恢复已隐藏的应用"
        }
    }
}

// MARK: - Main Settings View (Inside Sabeeer Settings Window)

public struct LaunchpadSettingsView: View {
    @ObservedObject private var configStore = ConfigStore.shared
    private let module: LaunchpadModule

    @State private var selectedTab: LaunchpadSettingsTab = .general

    public init(module: LaunchpadModule) {
        self.module = module
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("经典启动台")
                        .font(.title2.bold())
                    Text("复刻经典 macOS 启动台，支持文件夹分组、多场景布局、触控板捏合与导入旧版启动台布局。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button("立即打开启动台") {
                    module.openLaunchpad()
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            // Top segmented tab switcher
            Picker("", selection: $selectedTab) {
                ForEach(LaunchpadSettingsTab.allCases) { tab in
                    Text(tab.title).tag(tab)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)

            Divider()

            LaunchpadSettingsTabContent(
                selectedTab: selectedTab,
                module: module,
                isInOverlayModal: false
            )
        }
    }
}

// MARK: - Floating In-Overlay Settings Modal (BuhoLaunchpad-Style Live Preview)

public struct LaunchpadSettingsModalView: View {
    private let module: LaunchpadModule
    private let onDone: () -> Void

    @State private var selectedTab: LaunchpadSettingsTab

    public init(
        module: LaunchpadModule,
        initialTab: LaunchpadSettingsTab = .general,
        onDone: @escaping () -> Void
    ) {
        self.module = module
        self._selectedTab = State(initialValue: initialTab)
        self.onDone = onDone
    }

    public var body: some View {
        HStack(spacing: 0) {
            sidebar

            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(width: 1)

            detailPane
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // Native-looking sidebar: full-row hit targets via List(.sidebar)
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "square.grid.3x3.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                            .fill(LinearGradient(
                                colors: [Color.accentColor, Color.accentColor.opacity(0.78)],
                                startPoint: .top,
                                endPoint: .bottom
                            ))
                    )
                VStack(alignment: .leading, spacing: 0) {
                    Text("经典启动台")
                        .font(.system(size: 13, weight: .semibold))
                    Text("设置")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.top, 16)
            .padding(.bottom, 10)

            List(selection: Binding<LaunchpadSettingsTab?>(
                get: { selectedTab },
                set: { if let tab = $0 { selectedTab = tab } }
            )) {
                ForEach(LaunchpadSettingsTab.allCases) { tab in
                    Label(tab.title, systemImage: tab.symbolName)
                        .font(.system(size: 13))
                        .tag(tab)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 28)
        }
        .frame(width: 172)
        .background(
            LaunchpadSettingsSidebarMaterial()
                .ignoresSafeArea()
        )
    }

    private var detailPane: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(selectedTab.title)
                        .font(.system(size: 17, weight: .bold))
                    Text(selectedTab.subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 12)
                Button("完成") {
                    onDone()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 12)

            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 1)

            VStack(spacing: 0) {
                LaunchpadSettingsTabContent(
                    selectedTab: selectedTab,
                    module: module,
                    isInOverlayModal: true
                )
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct LaunchpadSettingsSidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .withinWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = .sidebar
        nsView.blendingMode = .withinWindow
        nsView.state = .active
    }
}

// MARK: - Shared Tab Content Views

private struct LaunchpadSettingsTabContent: View {
    let selectedTab: LaunchpadSettingsTab
    @ObservedObject private var module: LaunchpadModule
    let isInOverlayModal: Bool

    @ObservedObject private var configStore = ConfigStore.shared
    @ObservedObject private var store = LaunchpadStore.shared
    @ObservedObject private var widgetStore = LaunchpadWidgetStore.shared

    init(
        selectedTab: LaunchpadSettingsTab,
        module: LaunchpadModule,
        isInOverlayModal: Bool
    ) {
        self.selectedTab = selectedTab
        self._module = ObservedObject(wrappedValue: module)
        self.isInOverlayModal = isInOverlayModal
    }

    @State private var feedbackMessage: String?
    @State private var errorMessage: String?
    @State private var showGestureInfo = false
    @State private var showResetConfirm = false
    @State private var showLegacyImportConfirm = false
    @State private var showNewSceneSheet = false
    @State private var newSceneName = ""
    @State private var renamingSceneID: UUID?
    @State private var renameSceneText = ""
    @State private var selectedCustomLocation: String?

    private var cfg: LaunchpadConfig { configStore.config.launchpad }

    private var systemPinchTakeoverStatusText: String {
        guard cfg.enabled else { return "系统捏合手势接管：经典启动台未启用" }
        guard cfg.trackpadGesture != .none else { return "系统捏合手势接管：未选择捏合手势" }
        guard cfg.autoDisableSystemPinch else { return "系统捏合手势接管：已关闭自动接管" }
        if module.triggerService.isSystemPinchTakeoverActive {
            return "已临时关闭系统四/五指捏合手势，退出 Sabeeer 或关闭此选项时恢复"
        }
        if !module.triggerService.isSystemPinchTakeoverAvailable {
            return "当前系统不支持自动接管系统捏合手势"
        }
        return "系统捏合手势接管：等待生效"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let msg = feedbackMessage {
                    statusBanner(text: msg, icon: "checkmark.circle.fill", color: .green) {
                        feedbackMessage = nil
                    }
                }
                if let err = errorMessage {
                    statusBanner(text: err, icon: "exclamationmark.triangle.fill", color: .orange) {
                        errorMessage = nil
                    }
                }
                if let dockError = module.dockIconErrorMessage {
                    statusBanner(text: dockError, icon: "exclamationmark.triangle.fill", color: .orange) {
                        module.dockIconErrorMessage = nil
                    }
                }

                switch selectedTab {
                case .general:
                    generalTab
                case .appearance:
                    appearanceTab
                case .layout:
                    layoutTab
                case .widgets:
                    widgetsTab
                case .locations:
                    locationsTab
                case .hiddenApps:
                    hiddenAppsTab
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .alert("确认重置当前场景布局？", isPresented: $showResetConfirm) {
            Button("取消", role: .cancel) {}
            Button("重置", role: .destructive) {
                store.resetCurrentSceneLayout()
                showFeedback("已将当前场景的应用顺序和分组恢复默认。")
            }
        } message: {
            Text("当前场景「\(store.activeScene.name)」的自定义分组和排序将被重置为默认排列。")
        }
        .alert("导入旧版 macOS 启动台布局", isPresented: $showLegacyImportConfirm) {
            Button("取消", role: .cancel) {}
            Button("手动选择 db 文件...") {
                chooseAndImportLegacyDB()
            }
            if LegacyLaunchpadImporter.defaultLegacyDatabaseURL() != nil {
                Button("自动导入系统旧版布局") {
                    importDefaultLegacyDB()
                }
            }
        } message: {
            if let defaultURL = LegacyLaunchpadImporter.defaultLegacyDatabaseURL() {
                Text("已检测到系统旧版启动台数据库（\(defaultURL.lastPathComponent)）。导入将把旧版页面顺序与文件夹分组应用到当前场景「\(store.activeScene.name)」。")
            } else {
                Text("未在系统默认位置找到旧版启动台数据库，您可以手动选择备份的 com.apple.dock.launchpad/db/db 文件。")
            }
        }
        .sheet(isPresented: $showNewSceneSheet) {
            VStack(alignment: .leading, spacing: 12) {
                Text("新建场景")
                    .font(.headline)
                Text("每个场景保存一套独立的页面与分组布局，可随时通过右键菜单快速切换。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("场景名称（例如：工作、娱乐）", text: $newSceneName)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("取消") { showNewSceneSheet = false }
                    Button("创建") {
                        store.createScene(name: newSceneName, cloneCurrent: true)
                        newSceneName = ""
                        showNewSceneSheet = false
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(20)
            .frame(width: 340)
            .sabeeerDisableFocusRing()
        }
        .sheet(isPresented: Binding(
            get: { renamingSceneID != nil },
            set: { if !$0 { renamingSceneID = nil } }
        )) {
            VStack(alignment: .leading, spacing: 12) {
                Text("重命名场景")
                    .font(.headline)
                TextField("输入新名称", text: $renameSceneText)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("取消") { renamingSceneID = nil }
                    Button("保存") {
                        if let id = renamingSceneID {
                            store.renameScene(id: id, newName: renameSceneText)
                        }
                        renamingSceneID = nil
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(20)
            .frame(width: 320)
            .sabeeerDisableFocusRing()
        }
    }

    // MARK: - 1. General Tab (通用)

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            settingsCard {
                if !isInOverlayModal {
                    settingsRow(title: "启用经典启动台") {
                        Toggle("", isOn: $configStore.config.launchpad.enabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .onChange(of: configStore.config.launchpad.enabled) { enabled in
                                if enabled { module.start() } else { module.stop() }
                            }
                    }
                    Divider()
                }

                settingsRow(title: "在菜单栏显示图标") {
                    Toggle("", isOn: $configStore.config.launchpad.showInMenuBar)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }

                Divider()

                settingsRow(
                    title: "在程序坞（Dock）显示图标",
                    subtitle: "在 Dock 栏添加独立启动台图标，点击即可快速打开或关闭（切换时会短暂重启程序坞）"
                ) {
                    Toggle("", isOn: Binding(
                        get: { configStore.config.launchpad.showInDock },
                        set: { newValue in
                            module.setShowInDock(newValue)
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .disabled(!cfg.enabled)
                }

                Divider()

                settingsRow(title: "在以下位置显示启动台") {
                    Picker("", selection: $configStore.config.launchpad.displayLocation) {
                        ForEach(LaunchpadDisplayLocation.allCases, id: \.self) { loc in
                            Text(loc.displayName).tag(loc)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 150)
                }

                Divider()

                settingsRow(
                    title: "返回首页",
                    subtitle: "选择打开应用时返回首页，还是继续上次的浏览状态。"
                ) {
                    Picker("", selection: $configStore.config.launchpad.openBehavior) {
                        ForEach(LaunchpadOpenBehavior.allCases, id: \.self) { behavior in
                            Text(behavior.displayName).tag(behavior)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 150)
                }
            }

            settingsCard {
                settingsRow(title: "快捷键") {
                    HStack(spacing: 8) {
                        if cfg.hotkey != .defaultLaunchpad {
                            Button("恢复默认 (⌘↩)") {
                                configStore.config.launchpad.hotkey = .defaultLaunchpad
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                        }
                        LaunchpadOptionalHotkeyRecorder(
                            hotkey: $configStore.config.launchpad.hotkey,
                            allowSingleFunctionKey: true
                        )
                    }
                }

                Divider()

                settingsRow(title: "前一页") {
                    LaunchpadOptionalHotkeyRecorder(
                        hotkey: $configStore.config.launchpad.previousPageHotkey,
                        allowSingleFunctionKey: false
                    )
                }

                Divider()

                settingsRow(title: "后一页") {
                    LaunchpadOptionalHotkeyRecorder(
                        hotkey: $configStore.config.launchpad.nextPageHotkey,
                        allowSingleFunctionKey: false
                    )
                }

                Divider()

                settingsRow(
                    title: "使用 Option 键轻松分组 App",
                    subtitle: "按住 Option 键拖动 App 进行分组，避免自动排列干扰操作。"
                ) {
                    Toggle("", isOn: $configStore.config.launchpad.optionKeyGrouping)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            }

            settingsCard {
                settingsRow(title: "触发角") {
                    Picker("", selection: $configStore.config.launchpad.hotCorner) {
                        ForEach(LaunchpadHotCorner.allCases, id: \.self) { corner in
                            Text(corner.displayName).tag(corner)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 140)
                }
            }

            settingsCard {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("触控板手势")
                            .font(.system(size: 13))
                        Spacer()
                        Picker("", selection: $configStore.config.launchpad.trackpadGesture) {
                            ForEach(LaunchpadTrackpadGesture.allCases, id: \.self) { gesture in
                                Text(gesture.displayName).tag(gesture)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 150)

                        Button {
                            showGestureInfo.toggle()
                        } label: {
                            Image(systemName: "info.circle")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .popover(isPresented: $showGestureInfo, arrowEdge: .trailing) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("触控板多指捏合诊断")
                                    .font(.headline)
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(module.triggerService.isMultitouchFrameworkLoaded ? Color.green : Color.orange)
                                        .frame(width: 8, height: 8)
                                    Text(module.triggerService.isMultitouchFrameworkLoaded
                                        ? "多点触控驱动已就绪（检测到 \(module.triggerService.connectedTrackpadCount) 个触控板设备）"
                                        : "未加载到多点触控框架")
                                        .font(.caption)
                                }
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(module.triggerService.isSystemPinchTakeoverActive ? Color.green : Color.secondary)
                                        .frame(width: 8, height: 8)
                                    Text(systemPinchTakeoverStatusText)
                                        .font(.caption)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Text("提示：使用四指/五指在触控板上向内捏合可呼出经典启动台，向外张开可快速关闭。开启「自动关闭系统捏合手势」后，Sabeeer 会临时关闭系统自带的多指捏合，避免呼出系统启动台 / Apps。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(14)
                            .frame(width: 310)
                            .sabeeerDisableFocusRing()
                        }
                    }
                    Text("通过原生多点触控监听识别捏合手势（向内捏合打开、向外张开关闭），点击右侧 ⓘ 查看状态与排查建议。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Divider()
                        .padding(.top, 4)
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("自动关闭系统捏合手势")
                                .font(.system(size: 13))
                            Text("避免呼出系统自带的启动台 / Apps；macOS 26 起会一并关闭「显示桌面」的捏合手势。退出 Sabeeer 或关闭此项时恢复系统原设置。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Toggle("", isOn: $configStore.config.launchpad.autoDisableSystemPinch)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                }
            }
        }
        .onAppear {
            module.syncDockIconWithSystem()
        }
    }

    // MARK: - 2. Appearance Tab (外观)

    private var appearanceTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            settingsCard {
                settingsRow(title: "隐藏程序坞") {
                    Toggle("", isOn: $configStore.config.launchpad.hideDock)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            }

            settingsCard {
                settingsRow(title: "背景") {
                    Picker("", selection: $configStore.config.launchpad.backgroundStyle) {
                        ForEach(LaunchpadBackgroundStyle.allCases, id: \.self) { style in
                            Text(style.displayName).tag(style)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 150)
                }

                if cfg.backgroundStyle == .solidColor {
                    Divider()
                    settingsRow(title: "背景纯色") {
                        HStack(spacing: 8) {
                            ForEach(["#1C1C1E", "#1F2937", "#0F172A", "#2C2C2E", "#F2F2F7"], id: \.self) { hex in
                                Circle()
                                    .fill(Color(nsColor: NSColor(launchpadHex: hex) ?? .darkGray))
                                    .frame(width: 18, height: 18)
                                    .overlay(
                                        Circle().stroke(
                                            cfg.solidBackgroundHex.uppercased() == hex ? Color.accentColor : Color.secondary.opacity(0.4),
                                            lineWidth: cfg.solidBackgroundHex.uppercased() == hex ? 2 : 1
                                        )
                                    )
                                    .onTapGesture {
                                        configStore.config.launchpad.solidBackgroundHex = hex
                                    }
                            }
                            ColorPicker("", selection: Binding(
                                get: { Color(nsColor: NSColor(launchpadHex: cfg.solidBackgroundHex) ?? .darkGray) },
                                set: { newColor in
                                    configStore.config.launchpad.solidBackgroundHex = NSColor(newColor).launchpadHexString
                                }
                            ), supportsOpacity: false)
                            .labelsHidden()
                        }
                    }
                }

                if cfg.backgroundStyle == .customImage {
                    Divider()
                    settingsRow(
                        title: "自定义图片",
                        subtitle: cfg.customBackgroundImagePath.isEmpty
                            ? "尚未选择图片文件"
                            : URL(fileURLWithPath: cfg.customBackgroundImagePath).lastPathComponent
                    ) {
                        Button("选择图片...") {
                            chooseCustomBackgroundImage()
                        }
                        .buttonStyle(.bordered)
                    }
                }

                if cfg.backgroundStyle == .systemWallpaper || cfg.backgroundStyle == .customImage {
                    Divider()
                    HStack(alignment: .center, spacing: 16) {
                        Text("模糊")
                            .font(.system(size: 13))
                            .frame(width: 80, alignment: .leading)
                        Spacer()
                        VStack(spacing: 3) {
                            Slider(value: $configStore.config.launchpad.blurLevel, in: 0.0...1.0, step: 0.05)
                                .frame(width: 240)
                            HStack {
                                Text("关闭")
                                Spacer()
                                Text("轻度")
                                Spacer()
                                Spacer()
                                Text("默认")
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(width: 240)
                        }
                    }
                }
            }

            settingsCard {
                settingsRow(title: "文字颜色") {
                    Picker("", selection: $configStore.config.launchpad.textColorMode) {
                        ForEach(LaunchpadTextColorMode.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 140)
                }
            }

            settingsCard {
                settingsRow(
                    title: "显示图标名称",
                    subtitle: "关闭后启动台内的 App 与文件夹图标下方不再显示名称"
                ) {
                    Toggle("", isOn: $configStore.config.launchpad.showItemNames)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            }

            settingsCard {
                settingsRow(
                    title: "隐藏搜索栏中的菜单按钮",
                    subtitle: "可随时通过右键访问菜单"
                ) {
                    Toggle("", isOn: $configStore.config.launchpad.hideSearchMenuButton)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            }
        }
    }

    // MARK: - 3. Layout Tab (布局)

    private var layoutTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Scenes card
            VStack(alignment: .leading, spacing: 6) {
                Text("场景")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("场景用于管理不同的布局方案。你可以创建多个场景，并通过右键菜单快速切换。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                settingsCard {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) {
                            ForEach(store.scenes) { scene in
                                let isActive = scene.id == store.activeSceneID
                                VStack(spacing: 6) {
                                    sceneThumbnailCard(scene: scene, isActive: isActive)
                                        .onTapGesture {
                                            store.switchScene(to: scene.id)
                                        }
                                        .contextMenu {
                                            Button("切换到此场景") {
                                                store.switchScene(to: scene.id)
                                            }
                                            Button("重命名...") {
                                                renameSceneText = scene.name
                                                renamingSceneID = scene.id
                                            }
                                            if store.scenes.count > 1 {
                                                Divider()
                                                Button("删除场景", role: .destructive) {
                                                    store.deleteScene(id: scene.id)
                                                }
                                            }
                                        }

                                    HStack(spacing: 4) {
                                        Text(scene.name)
                                            .font(.caption)
                                            .fontWeight(isActive ? .semibold : .regular)
                                            .lineLimit(1)
                                        if store.scenes.count > 1 {
                                            Menu {
                                                Button("重命名...") {
                                                    renameSceneText = scene.name
                                                    renamingSceneID = scene.id
                                                }
                                                Button("删除场景", role: .destructive) {
                                                    store.deleteScene(id: scene.id)
                                                }
                                            } label: {
                                                Image(systemName: "ellipsis.circle")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                            }
                                            .menuStyle(.borderlessButton)
                                            .fixedSize()
                                        }
                                    }
                                }
                            }

                            // Add new scene card
                            VStack(spacing: 6) {
                                Button {
                                    newSceneName = ""
                                    showNewSceneSheet = true
                                } label: {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(Color(nsColor: .controlBackgroundColor))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .stroke(Color.secondary.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                                        )
                                        .overlay(
                                            Image(systemName: "plus")
                                                .font(.system(size: 26, weight: .light))
                                                .foregroundStyle(.secondary)
                                        )
                                        .frame(width: 112, height: 74)
                                }
                                .buttonStyle(.plain)

                                Text("新建场景")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }

            // Rows & Columns
            VStack(alignment: .leading, spacing: 6) {
                Text("布局")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("默认行列布局为 5×7")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                settingsCard {
                    HStack(spacing: 24) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("行数")
                                .font(.system(size: 13))
                            Slider(
                                value: Binding(
                                    get: { Double(configStore.config.launchpad.rows) },
                                    set: { configStore.config.launchpad.rows = Int($0.rounded()) }
                                ),
                                in: 3...8,
                                step: 1
                            )
                            Text("\(cfg.rows)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .center)
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text("列数")
                                .font(.system(size: 13))
                            Slider(
                                value: Binding(
                                    get: { Double(configStore.config.launchpad.columns) },
                                    set: { configStore.config.launchpad.columns = Int($0.rounded()) }
                                ),
                                in: 4...10,
                                step: 1
                            )
                            Text("\(cfg.columns)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .center)
                        }
                    }
                }
            }

            // Icon size, Grid margin, Free layout
            settingsCard {
                HStack(alignment: .center, spacing: 16) {
                    Text("图标大小")
                        .font(.system(size: 13))
                    Spacer()
                    VStack(spacing: 3) {
                        Slider(value: $configStore.config.launchpad.iconSizeScale, in: 0.7...1.3, step: 0.05)
                            .frame(width: 230)
                        HStack {
                            Text("小")
                            Spacer()
                            Text("默认")
                            Spacer()
                            Text("大")
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(width: 230)
                    }
                }

                Divider()

                HStack(alignment: .center, spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("App 区域边距")
                            .font(.system(size: 13))
                        Text("调整 App 区域与屏幕边缘之间的距离，并自动优化整体布局。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(spacing: 3) {
                        Slider(value: $configStore.config.launchpad.gridMarginScale, in: 0.6...1.4, step: 0.05)
                            .frame(width: 230)
                        HStack {
                            Text("小")
                            Spacer()
                            Text("默认")
                            Spacer()
                            Text("大")
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(width: 230)
                    }
                }

                Divider()

                HStack(alignment: .center, spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("文件夹宽度")
                            .font(.system(size: 13))
                        Text("调整展开后文件夹弹窗占屏幕的宽度比例（\(Int((cfg.folderWidthRatio * 100).rounded()))%），越宽每行显示越多应用。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(spacing: 3) {
                        Slider(value: $configStore.config.launchpad.folderWidthRatio, in: 0.40...0.90, step: 0.02)
                            .frame(width: 230)
                        HStack {
                            Text("窄 (40%)")
                            Spacer()
                            Text("默认 (60%)")
                            Spacer()
                            Text("宽 (90%)")
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(width: 230)
                    }
                }

                Divider()

                settingsRow(
                    title: "自由布局",
                    subtitle: "自由摆放 App 并保留空白位置。关闭后将恢复自动排列。"
                ) {
                    Toggle("", isOn: $configStore.config.launchpad.freeLayout)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            }

            // Compact & Reset
            settingsCard {
                settingsRow(
                    title: "紧凑页面",
                    subtitle: "重新排列 App 以填满页面并删除空白页面，从而减少页数。"
                ) {
                    Button("整理") {
                        store.compactPages()
                        showFeedback("已整理紧凑当前场景页面。")
                    }
                    .buttonStyle(.bordered)
                }

                Divider()

                settingsRow(
                    title: "重置布局",
                    subtitle: "将应用顺序和分组恢复默认"
                ) {
                    Button("重置...") {
                        showResetConfirm = true
                    }
                    .buttonStyle(.bordered)
                }
            }

            // Backup, Restore, Import Legacy Launchpad
            settingsCard {
                settingsRow(
                    title: "备份布局",
                    subtitle: "将当前布局保存到文件"
                ) {
                    Button("备份...") {
                        exportLayoutFile()
                    }
                    .buttonStyle(.bordered)
                }

                Divider()

                settingsRow(
                    title: "恢复布局",
                    subtitle: "从文件中恢复已保存的布局"
                ) {
                    Button("恢复...") {
                        importLayoutFile()
                    }
                    .buttonStyle(.bordered)
                }

                Divider()

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("导入旧版启动台布局")
                            .font(.system(size: 13))
                        Text("自动读取 macOS 旧版启动台数据库，还原原有分页与应用分组。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("导入旧版启动台布局...") {
                        showLegacyImportConfirm = true
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    private func sceneThumbnailCard(scene: LaunchpadScene, isActive: Bool) -> some View {
        let cols = min(max(cfg.columns, 4), 7)
        let rows = min(max(cfg.rows, 3), 5)

        return ZStack {
            LinearGradient(
                colors: [Color(red: 0.06, green: 0.09, blue: 0.16), Color(red: 0.08, green: 0.22, blue: 0.42)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            VStack(spacing: 4) {
                ForEach(0..<rows, id: \.self) { _ in
                    HStack(spacing: 5) {
                        ForEach(0..<cols, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(Color.white.opacity(0.86))
                                .frame(width: 8, height: 8)
                        }
                    }
                }
            }
            .padding(8)
        }
        .frame(width: 112, height: 74)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(isActive ? Color.accentColor : Color.secondary.opacity(0.28), lineWidth: isActive ? 2.5 : 1)
        )
    }

    // MARK: - 4. Widgets Tab (小组件)

    private var widgetsTab: some View {
        let orderedAllWidgets: [LaunchpadWidgetKind] = {
            let enabled = cfg.enabledWidgets
            let disabled = LaunchpadWidgetKind.allCases.filter { !enabled.contains($0) }
            return enabled + disabled
        }()
        let installedAppList: [LaunchpadAppInfo] = store.installedApps.values.sorted {
            $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
        let customPosCount = cfg.widgetPositions.count

        return VStack(alignment: .leading, spacing: 12) {
            settingsCard {
                settingsRow(
                    title: "在启动台中显示小组件",
                    subtitle: "在启动台界面中展示磁盘、电池、天气、时钟、CPU/内存与网速等毛玻璃小组件（仅在启动台打开时刷新，后台零消耗）。"
                ) {
                    Toggle("", isOn: Binding(
                        get: { configStore.config.launchpad.widgetsEnabled },
                        set: { newVal in
                            configStore.config.launchpad.widgetsEnabled = newVal
                            if newVal && module.windowController.isVisible {
                                widgetStore.startLiveUpdates()
                            } else if !newVal {
                                widgetStore.stopLiveUpdates()
                            }
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }

                Divider()

                settingsRow(
                    title: "默认布局方式",
                    subtitle: "所有模式下均可直接按住小组件随意拖动到启动台任意位置（自动磁吸对齐，按住 Option 精细微调）。"
                ) {
                    Picker("", selection: $configStore.config.launchpad.widgetPosition) {
                        ForEach(LaunchpadWidgetPosition.allCases, id: \.self) { pos in
                            Text(pos.displayName).tag(pos)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 215)
                    .disabled(!cfg.widgetsEnabled)
                }

                Divider()

                settingsRow(
                    title: "自由拖动位置",
                    subtitle: customPosCount > 0
                        ? "当前已有 \(customPosCount) 个小组件使用自定义拖动位置，可一键恢复默认排列。"
                        : "尚未手动拖动过小组件，在启动台中按住任意小组件即可随意拖动。"
                ) {
                    Button("重置全部位置") {
                        configStore.config.launchpad.resetAllWidgetPositions()
                        showFeedback("已将所有小组件恢复为默认排列位置。")
                    }
                    .buttonStyle(.bordered)
                    .disabled(!cfg.widgetsEnabled || customPosCount == 0)
                }

                Divider()

                settingsRow(title: "时钟显示农历日期") {
                    Toggle("", isOn: $configStore.config.launchpad.showLunarDate)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .disabled(!cfg.widgetsEnabled)
                }
            }

            settingsCard {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("天气城市")
                                .font(.system(size: 13))
                            Text("留空将自动按网络位置识别，也可直接输入中文或英文城市名（如 上海、北京、深圳、Tokyo）。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        TextField("自动识别", text: $configStore.config.launchpad.weatherCity)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 130)
                        Button {
                            widgetStore.refreshWeather(force: true)
                        } label: {
                            if widgetStore.isLoadingWeather {
                                ProgressView()
                                    .controlSize(.small)
                                    .frame(width: 48)
                            } else {
                                Text("刷新")
                                    .frame(width: 48)
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(widgetStore.isLoadingWeather)
                    }

                    if let w = widgetStore.weather {
                        HStack(spacing: 6) {
                            Image(systemName: w.symbolName)
                                .symbolRenderingMode(.multicolor)
                            Text("当前缓存：\(w.cityName) · \(w.conditionText) \(w.temperatureText) \(w.highLowText)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if let err = widgetStore.weatherErrorMessage {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }

            settingsCard {
                VStack(alignment: .leading, spacing: 10) {
                    aiQuotaSettingsSection(
                        kind: .agyQuota,
                        title: "Agy 额度查询",
                        installedSubtitle: "在启动台中显示 Antigravity 账号模型剩余额度与下一次重置时间。",
                        missingCommandName: "agy",
                        installHint: widgetStore.agyNonCLIDetected
                            ? "检测到非 CLI 版 agy（不支持 usage 额度查询），请安装 Antigravity CLI 后再开启。"
                            : "未检测到 agy 命令，请先安装 Antigravity CLI 后再开启。",
                        isInstalled: widgetStore.agyCLIInstalled,
                        isCheckingCLI: widgetStore.isCheckingAgyCLI,
                        refreshInterval: $configStore.config.launchpad.agyQuotaRefreshInterval,
                        quota: widgetStore.agyQuota,
                        isLoading: widgetStore.isLoadingAgyQuota,
                        errorMessage: widgetStore.agyQuotaErrorMessage,
                        onRecheckCLI: { widgetStore.refreshAllAICLIAvailability(allowLoginShell: true) },
                        onRefreshNow: { widgetStore.refreshAgyQuota(force: true) }
                    )

                    Divider()

                    aiQuotaSettingsSection(
                        kind: .codexQuota,
                        title: "Codex / ChatGPT 额度查询",
                        installedSubtitle: "通过 Codex（CLI 或桌面版）查询 ChatGPT 订阅共享额度与重置时间。",
                        missingCommandName: "codex",
                        installHint: "未检测到 Codex（CLI 或桌面版 Codex.app），请先安装后再开启。",
                        isInstalled: widgetStore.codexCLIInstalled,
                        isCheckingCLI: widgetStore.isCheckingCodexCLI,
                        refreshInterval: $configStore.config.launchpad.codexQuotaRefreshInterval,
                        quota: widgetStore.codexQuota,
                        isLoading: widgetStore.isLoadingCodexQuota,
                        errorMessage: widgetStore.codexQuotaErrorMessage,
                        onRecheckCLI: { widgetStore.refreshAllAICLIAvailability(allowLoginShell: true) },
                        onRefreshNow: { widgetStore.refreshCodexQuota(force: true) }
                    )

                    Divider()

                    aiQuotaSettingsSection(
                        kind: .claudeQuota,
                        title: "Claude Code 额度查询",
                        installedSubtitle: "支持 Claude Code（CLI 或桌面版 Claude.app）查询 5 小时与每周额度及重置时间。",
                        missingCommandName: "claude",
                        installHint: "未检测到 Claude Code（CLI 或桌面版 Claude.app），请先安装后再开启。",
                        isInstalled: widgetStore.claudeCLIInstalled,
                        isCheckingCLI: widgetStore.isCheckingClaudeCLI,
                        refreshInterval: $configStore.config.launchpad.claudeQuotaRefreshInterval,
                        quota: widgetStore.claudeQuota,
                        isLoading: widgetStore.isLoadingClaudeQuota,
                        errorMessage: widgetStore.claudeQuotaErrorMessage,
                        onRecheckCLI: { widgetStore.refreshAllAICLIAvailability(allowLoginShell: true) },
                        onRefreshNow: { widgetStore.refreshClaudeQuota(force: true) }
                    )
                }
            }
            .disabled(!cfg.widgetsEnabled)
            .opacity(cfg.widgetsEnabled ? 1.0 : 0.6)

            settingsCard {
                VStack(alignment: .leading, spacing: 4) {
                    Text("已启用小组件、顺序与点击动作")
                        .font(.system(size: 13, weight: .semibold))
                    Text("勾选需要展示的小组件，使用上下箭头调整默认顺序，并可为每个小组件单独设置点击后打开的 App（也可在启动台中右键小组件快捷设置）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Divider()

                VStack(spacing: 0) {
                    ForEach(Array(orderedAllWidgets.enumerated()), id: \.element.id) { idx, kind in
                        let enabledIdx = cfg.enabledWidgets.firstIndex(of: kind)
                        let isEnabled = enabledIdx != nil
                        let hasCustomPos = cfg.customWidgetPosition(for: kind) != nil
                        let clickConfig = cfg.widgetClickConfig(for: kind)

                        VStack(alignment: .leading, spacing: 7) {
                            HStack(spacing: 10) {
                                Image(systemName: kind.symbolName)
                                    .font(.system(size: 15))
                                    .foregroundStyle(isEnabled ? Color.accentColor : Color.secondary)
                                    .frame(width: 24)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(kind.displayName)
                                            .font(.system(size: 13, weight: .medium))

                                        if hasCustomPos {
                                            Text("已拖动定位")
                                                .font(.system(size: 10, weight: .medium))
                                                .foregroundStyle(Color.accentColor)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1.5)
                                                .background(
                                                    Capsule().fill(Color.accentColor.opacity(0.12))
                                                )
                                        }

                                        if !widgetStore.isAICLIInstalled(for: kind) {
                                            Text(missingCLIBadgeText(for: kind))
                                                .font(.system(size: 10, weight: .medium))
                                                .foregroundStyle(Color.orange)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1.5)
                                                .background(
                                                    Capsule().fill(Color.orange.opacity(0.14))
                                                )
                                        }
                                    }
                                    Text(kind.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                if hasCustomPos {
                                    Button {
                                        configStore.config.launchpad.setCustomWidgetPosition(nil, for: kind)
                                    } label: {
                                        Image(systemName: "arrow.uturn.backward.circle")
                                            .font(.system(size: 13))
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.borderless)
                                    .help("恢复此小组件默认位置")
                                }

                                if let pos = enabledIdx {
                                    HStack(spacing: 2) {
                                        Button {
                                            moveWidget(from: pos, offset: -1)
                                        } label: {
                                            Image(systemName: "chevron.up")
                                                .font(.caption)
                                                .frame(width: 22, height: 22)
                                        }
                                        .buttonStyle(.borderless)
                                        .disabled(pos == 0)

                                        Button {
                                            moveWidget(from: pos, offset: 1)
                                        } label: {
                                            Image(systemName: "chevron.down")
                                                .font(.caption)
                                                .frame(width: 22, height: 22)
                                        }
                                        .buttonStyle(.borderless)
                                        .disabled(pos >= cfg.enabledWidgets.count - 1)
                                    }
                                }

                                Toggle("", isOn: Binding(
                                    get: { isEnabled },
                                    set: { on in
                                        toggleWidget(kind, enabled: on)
                                    }
                                ))
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .disabled(!widgetStore.isAICLIInstalled(for: kind) && !isEnabled)
                            }

                            HStack(spacing: 8) {
                                Text("样式")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)

                                Picker("", selection: Binding(
                                    get: { cfg.widgetStyle(for: kind) },
                                    set: { newStyle in
                                        configStore.config.launchpad.setWidgetStyle(newStyle, for: kind)
                                    }
                                )) {
                                    ForEach(LaunchpadWidgetStyle.allCases) { style in
                                        Text(style.displayName).tag(style)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                                .controlSize(.small)
                                .frame(width: 96)

                                Text("点击打开")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.leading, 4)

                                LaunchpadWidgetClickActionPicker(
                                    kind: kind,
                                    clickConfig: clickConfig,
                                    installedApps: installedAppList,
                                    onUpdate: { updated in
                                        configStore.config.launchpad.setWidgetClickConfig(updated, for: kind)
                                    },
                                    onBrowseApp: {
                                        chooseWidgetClickApp(for: kind)
                                    }
                                )

                                if clickConfig.mode != .defaultAction {
                                    Button("恢复默认") {
                                        configStore.config.launchpad.setWidgetClickConfig(
                                            LaunchpadWidgetClickConfig(mode: .defaultAction, appPath: ""),
                                            for: kind
                                        )
                                    }
                                    .buttonStyle(.link)
                                    .font(.caption)
                                }

                                Spacer()
                            }
                            .padding(.leading, 34)
                        }
                        .padding(.vertical, 8)

                        if idx < orderedAllWidgets.count - 1 {
                            Divider()
                        }
                    }
                }
            }
            .disabled(!cfg.widgetsEnabled)
            .opacity(cfg.widgetsEnabled ? 1.0 : 0.6)
        }
        .onAppear {
            store.ensureStarted()
            widgetStore.refreshAllAICLIAvailability(allowLoginShell: false)
        }
    }

    @ViewBuilder
    private func aiQuotaSettingsSection(
        kind: LaunchpadWidgetKind,
        title: String,
        installedSubtitle: String,
        missingCommandName: String,
        installHint: String,
        isInstalled: Bool,
        isCheckingCLI: Bool,
        refreshInterval: Binding<LaunchpadAgyQuotaRefreshInterval>,
        quota: LaunchpadAgyQuotaSnapshot?,
        isLoading: Bool,
        errorMessage: String?,
        onRecheckCLI: @escaping () -> Void,
        onRefreshNow: @escaping () -> Void
    ) -> some View {
        let isEnabled = cfg.enabledWidgets.contains(kind)
        VStack(alignment: .leading, spacing: 8) {
            settingsRow(
                title: title,
                subtitle: isInstalled ? installedSubtitle : installHint
            ) {
                HStack(spacing: 8) {
                    if !isInstalled {
                        Button {
                            onRecheckCLI()
                        } label: {
                            if isCheckingCLI {
                                ProgressView()
                                    .controlSize(.small)
                                    .frame(width: 56)
                            } else {
                                Text("重新检测")
                                    .frame(width: 56)
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isCheckingCLI)
                    }
                    Toggle("", isOn: Binding(
                        get: { isEnabled },
                        set: { on in
                            toggleWidget(kind, enabled: on)
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .disabled(!cfg.widgetsEnabled || (!isInstalled && !isEnabled))
                }
            }

            if isEnabled && isInstalled {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("查询频率")
                            .font(.system(size: 12.5))
                        Text("可设为定时自动查询，或设为「仅手动点击」按需刷新。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("", selection: refreshInterval) {
                        ForEach(LaunchpadAgyQuotaRefreshInterval.allCases) { interval in
                            Text(interval.displayName).tag(interval)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 130)

                    Button {
                        onRefreshNow()
                    } label: {
                        if isLoading {
                            ProgressView()
                                .controlSize(.small)
                                .frame(width: 60)
                        } else {
                            Text("立即查询")
                                .frame(width: 60)
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(isLoading)
                }

                if let q = quota {
                    HStack(spacing: 6) {
                        Image(systemName: kind.symbolName)
                            .foregroundStyle(Color.accentColor)
                        Text("最近查询（\(q.updatedTimeText)）：\(q.summaryText)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                if let err = errorMessage {
                    Text(quota != nil ? "最近刷新失败：\(err)" : err)
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else if quota == nil {
                    Text("尚未查询，点击「立即查询」或在启动台中点击小组件即可获取当前额度。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func missingCLIBadgeText(for kind: LaunchpadWidgetKind) -> String {
        switch kind {
        case .agyQuota: return widgetStore.agyNonCLIDetected ? "非 CLI 版 agy" : "未安装 agy"
        case .codexQuota: return "未安装 codex"
        case .claudeQuota: return "未安装 claude"
        default: return "未安装"
        }
    }

    private func chooseWidgetClickApp(for kind: LaunchpadWidgetKind) {
        let panel = NSOpenPanel()
        panel.title = "选择点击「\(kind.displayName)」时打开的 App"
        panel.prompt = "选择应用"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.level = elevatedPanelLevel()
        if panel.runModal() == .OK, let url = panel.url {
            configStore.config.launchpad.setWidgetClickConfig(
                LaunchpadWidgetClickConfig(mode: .openApp, appPath: url.path),
                for: kind
            )
        }
    }

    private func toggleWidget(_ kind: LaunchpadWidgetKind, enabled: Bool) {
        if enabled && !widgetStore.isAICLIInstalled(for: kind) {
            showError("\(missingCLIBadgeText(for: kind))，请先安装对应 CLI 后再开启。")
            return
        }
        var list = configStore.config.launchpad.enabledWidgets
        if enabled {
            if !list.contains(kind) {
                list.append(kind)
            }
        } else {
            list.removeAll { $0 == kind }
        }
        configStore.config.launchpad.enabledWidgets = list
        if enabled && module.windowController.isVisible {
            widgetStore.refreshLocalMetricsNow()
            switch kind {
            case .weather:
                widgetStore.refreshWeatherIfStale()
            case .agyQuota:
                widgetStore.refreshAgyQuotaIfStale()
            case .codexQuota:
                widgetStore.refreshCodexQuotaIfStale()
            case .claudeQuota:
                widgetStore.refreshClaudeQuotaIfStale()
            default:
                break
            }
        } else if enabled {
            switch kind {
            case .agyQuota:
                widgetStore.refreshAgyQuotaIfStale()
            case .codexQuota:
                widgetStore.refreshCodexQuotaIfStale()
            case .claudeQuota:
                widgetStore.refreshClaudeQuotaIfStale()
            default:
                break
            }
        }
    }

    private func moveWidget(from index: Int, offset: Int) {
        var list = configStore.config.launchpad.enabledWidgets
        let target = index + offset
        guard list.indices.contains(index), list.indices.contains(target) else { return }
        let item = list.remove(at: index)
        list.insert(item, at: target)
        configStore.config.launchpad.enabledWidgets = list
    }

    // MARK: - 5. App Locations Tab (应用位置)

    private var locationsTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            settingsCard {
                VStack(alignment: .leading, spacing: 4) {
                    Text("默认应用位置")
                        .font(.system(size: 13, weight: .semibold))
                    Text("macOS 安装应用的默认文件夹。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Divider()

                VStack(spacing: 0) {
                    ForEach(Array(LaunchpadAppScanner.defaultDisplayLocations.enumerated()), id: \.offset) { idx, path in
                        HStack {
                            Text(path)
                                .font(.system(size: 13, design: .monospaced))
                            Spacer()
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 7)
                        .background(idx % 2 == 1 ? Color.secondary.opacity(0.06) : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                    }
                }
            }

            settingsCard {
                VStack(alignment: .leading, spacing: 4) {
                    Text("其他应用位置")
                        .font(.system(size: 13, weight: .semibold))
                    Text("添加自定义文件夹，以包含安装在其他位置的应用，例如外置硬盘或自定义目录。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Divider()

                VStack(spacing: 0) {
                    if cfg.customAppLocations.isEmpty {
                        Text("暂无文件夹")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 18)
                    } else {
                        ForEach(cfg.customAppLocations, id: \.self) { folder in
                            let selected = selectedCustomLocation == folder
                            HStack {
                                Image(systemName: "folder.fill")
                                    .foregroundStyle(selected ? .white : .accentColor)
                                Text(folder)
                                    .font(.system(size: 12.5, design: .monospaced))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                            }
                            .foregroundStyle(selected ? .white : .primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(selected ? Color.accentColor : Color.clear)
                            )
                            .contentShape(Rectangle())
                            .onTapGesture {
                                selectedCustomLocation = folder
                            }
                        }
                    }

                    Divider()

                    HStack(spacing: 2) {
                        Button {
                            chooseCustomAppLocation()
                        } label: {
                            Image(systemName: "plus")
                                .frame(width: 24, height: 22)
                        }
                        .buttonStyle(.borderless)
                        .help("添加自定义应用文件夹")

                        Divider().frame(height: 14)

                        Button {
                            if let sel = selectedCustomLocation {
                                configStore.config.launchpad.customAppLocations.removeAll { $0 == sel }
                                selectedCustomLocation = nil
                            }
                        } label: {
                            Image(systemName: "minus")
                                .frame(width: 24, height: 22)
                        }
                        .buttonStyle(.borderless)
                        .disabled(selectedCustomLocation == nil)
                        .help("移除所选文件夹")

                        Spacer()

                        Button("立即重新扫描") {
                            store.refreshInstalledApps {
                                showFeedback("已完成应用扫描，共发现 \(store.installedApps.count) 个应用。")
                            }
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                    }
                    .padding(.top, 6)
                }
            }
        }
    }

    // MARK: - 5. Hidden Apps Tab (已隐藏 App)

    private var hiddenAppsTab: some View {
        settingsCard {
            if cfg.hiddenApps.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "eye.slash")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.secondary)
                    Text("暂无已隐藏的应用")
                        .font(.headline)
                    Text("在启动台中右键点击任意应用，选择「隐藏此 App」即可将其隐藏，隐藏后可在此处随时恢复显示。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 340)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(cfg.hiddenApps.enumerated()), id: \.element.id) { idx, item in
                        HStack(spacing: 12) {
                            Image(nsImage: LaunchpadIconCache.shared.icon(forPath: item.bundlePath))
                                .resizable()
                                .interpolation(.high)
                                .frame(width: 30, height: 30)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.displayName)
                                    .font(.system(size: 13, weight: .medium))
                                Text(item.bundlePath)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }

                            Spacer()

                            Button {
                                store.unhideApp(path: item.bundlePath)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .font(.system(size: 16))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("恢复显示此 App")
                        }
                        .padding(.vertical, 8)

                        if idx < cfg.hiddenApps.count - 1 {
                            Divider()
                        }
                    }
                }
            }
        }
    }

    // MARK: - File Panel & Import Helpers

    private func elevatedPanelLevel() -> NSWindow.Level {
        NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 20)
    }

    private func chooseCustomBackgroundImage() {
        let panel = NSOpenPanel()
        panel.title = "选择启动台背景图片"
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.level = elevatedPanelLevel()
        if panel.runModal() == .OK, let url = panel.url {
            configStore.config.launchpad.customBackgroundImagePath = url.path
            LaunchpadWallpaperProvider.shared.clearCache()
        }
    }

    private func chooseCustomAppLocation() {
        let panel = NSOpenPanel()
        panel.title = "选择自定义应用文件夹"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.level = elevatedPanelLevel()
        if panel.runModal() == .OK, let url = panel.url {
            let path = url.path
            if !configStore.config.launchpad.customAppLocations.contains(path) {
                configStore.config.launchpad.customAppLocations.append(path)
            }
        }
    }

    private func exportLayoutFile() {
        let panel = NSSavePanel()
        panel.title = "备份经典启动台布局"
        panel.nameFieldStringValue = "Sabeeer-Launchpad-Layout.json"
        panel.allowedContentTypes = [.json]
        panel.level = elevatedPanelLevel()
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try store.exportLayoutDocument(to: url)
                showFeedback("已将所有场景布局备份至 \(url.lastPathComponent)。")
            } catch {
                showError("备份布局失败：\(error.localizedDescription)")
            }
        }
    }

    private func importLayoutFile() {
        let panel = NSOpenPanel()
        panel.title = "恢复经典启动台布局"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.level = elevatedPanelLevel()
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try store.importLayoutDocument(from: url)
                showFeedback("已成功从 \(url.lastPathComponent) 恢复启动台布局。")
            } catch {
                showError("恢复布局失败：\(error.localizedDescription)")
            }
        }
    }

    private func importDefaultLegacyDB() {
        guard let dbURL = LegacyLaunchpadImporter.defaultLegacyDatabaseURL() else {
            showError("未在系统中找到旧版启动台数据库文件。")
            return
        }
        do {
            let summary = try store.importLegacyLaunchpadLayout(from: dbURL)
            showFeedback(summary.descriptionText)
        } catch {
            showError(error.localizedDescription)
        }
    }

    private func chooseAndImportLegacyDB() {
        let panel = NSOpenPanel()
        panel.title = "选择旧版启动台数据库文件 (db)"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.level = elevatedPanelLevel()
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let summary = try store.importLegacyLaunchpadLayout(from: url)
                showFeedback(summary.descriptionText)
            } catch {
                showError(error.localizedDescription)
            }
        }
    }

    private func showFeedback(_ text: String) {
        errorMessage = nil
        feedbackMessage = text
    }

    private func showError(_ text: String) {
        feedbackMessage = nil
        errorMessage = text
    }

    // MARK: - Card & Row Primitives

    private func settingsCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            content()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
                .shadow(color: .black.opacity(0.05), radius: 1, y: 0.5)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
        )
    }

    private func settingsRow<Trailing: View>(
        title: String,
        subtitle: String? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            trailing()
        }
    }

    private func statusBanner(text: String, icon: String, color: Color, onDismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(color)
            Text(text)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(color.opacity(0.12))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(color.opacity(0.32), lineWidth: 1)
                )
        )
    }
}

// MARK: - Clearable Optional Hotkey Recorder (Matches Screenshot Pill Style)

private struct LaunchpadOptionalHotkeyRecorder: View {
    @Binding var hotkey: HotkeyConfig?
    let allowSingleFunctionKey: Bool

    @State private var isRecording = false
    @State private var monitor: Any?

    private static let functionKeyCodes: Set<UInt16> = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]

    var body: some View {
        HStack(spacing: 6) {
            Button {
                if isRecording { stopRecording() } else { startRecording() }
            } label: {
                Text(isRecording ? "按下快捷键..." : (hotkey?.displayString ?? "未设置"))
                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(hotkey == nil && !isRecording ? .secondary : .primary)
                    .frame(minWidth: 100)
            }
            .buttonStyle(.plain)

            if isRecording {
                Button {
                    stopRecording()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            } else if hotkey != nil {
                Button {
                    hotkey = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("清除快捷键")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isRecording ? Color.accentColor.opacity(0.18) : Color(nsColor: .textBackgroundColor).opacity(0.8))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(isRecording ? Color.accentColor : Color.secondary.opacity(0.28), lineWidth: 1)
        )
        .onDisappear {
            stopRecording()
        }
    }

    private func startRecording() {
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { // Escape cancels
                stopRecording()
                return nil
            }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            var carbonMods: UInt32 = 0
            if flags.contains(.command) { carbonMods |= UInt32(cmdKey) }
            if flags.contains(.option) { carbonMods |= UInt32(optionKey) }
            if flags.contains(.shift) { carbonMods |= UInt32(shiftKey) }
            if flags.contains(.control) { carbonMods |= UInt32(controlKey) }

            let isFunctionKey = Self.functionKeyCodes.contains(event.keyCode)
            guard carbonMods != 0 || (allowSingleFunctionKey && isFunctionKey) else {
                return nil
            }
            hotkey = HotkeyConfig(keyCode: UInt32(event.keyCode), modifiers: carbonMods)
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        isRecording = false
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}

// MARK: - Searchable Widget Click-Action App Picker

private struct LaunchpadWidgetClickActionPicker: View {
    let kind: LaunchpadWidgetKind
    let clickConfig: LaunchpadWidgetClickConfig
    let installedApps: [LaunchpadAppInfo]
    let onUpdate: (LaunchpadWidgetClickConfig) -> Void
    let onBrowseApp: () -> Void

    @State private var isPopoverPresented = false
    @State private var searchText = ""

    private var customAppExists: Bool {
        let trimmed = clickConfig.appPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return FileManager.default.fileExists(atPath: trimmed)
    }

    private var filteredApps: [LaunchpadAppInfo] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return installedApps }
        return installedApps
            .compactMap { app -> (LaunchpadAppInfo, Int)? in
                guard let score = app.searchScore(for: q) else { return nil }
                return (app, score)
            }
            .sorted { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                return lhs.0.displayName.localizedStandardCompare(rhs.0.displayName) == .orderedAscending
            }
            .map(\.0)
    }

    var body: some View {
        Button {
            searchText = ""
            isPopoverPresented = true
        } label: {
            HStack(spacing: 6) {
                switch clickConfig.mode {
                case .defaultAction:
                    Image(systemName: "sparkles")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text("默认（\(kind.defaultClickDescription)）")
                        .font(.system(size: 12))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                case .none:
                    Image(systemName: "nosign")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text("无动作")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                case .openApp:
                    if !clickConfig.appPath.isEmpty {
                        Image(nsImage: LaunchpadIconCache.shared.miniIcon(forPath: clickConfig.appPath))
                            .resizable()
                            .interpolation(.medium)
                            .frame(width: 15, height: 15)
                        Text(LaunchpadWidgetHelpers.appDisplayName(for: clickConfig.appPath))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if !customAppExists {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.orange)
                                .help("未找到路径：\(clickConfig.appPath)")
                        }
                    } else {
                        Text("请选择 App...")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }

                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor).opacity(0.85))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(Color.secondary.opacity(0.24), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .popover(isPresented: $isPopoverPresented, arrowEdge: .bottom) {
            popoverContent
                .frame(width: 310, height: 370)
                .sabeeerDisableFocusRing()
        }
    }

    private var popoverContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 2) {
                popoverOptionRow(
                    title: "默认行为（\(kind.defaultClickDescription)）",
                    symbol: "sparkles",
                    isSelected: clickConfig.mode == .defaultAction
                ) {
                    onUpdate(LaunchpadWidgetClickConfig(mode: .defaultAction, appPath: ""))
                    isPopoverPresented = false
                }

                popoverOptionRow(
                    title: "无动作",
                    symbol: "nosign",
                    isSelected: clickConfig.mode == .none
                ) {
                    onUpdate(LaunchpadWidgetClickConfig(mode: .none, appPath: ""))
                    isPopoverPresented = false
                }

                popoverOptionRow(
                    title: "浏览选择 .app 文件...",
                    symbol: "folder.badge.plus",
                    isSelected: false
                ) {
                    isPopoverPresented = false
                    DispatchQueue.main.async {
                        onBrowseApp()
                    }
                }
            }
            .padding(8)

            Divider()

            // Live search bar (supports Chinese, English & Pinyin!)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                TextField("搜索已安装 App（支持拼音）...", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color(nsColor: .textBackgroundColor).opacity(0.65))

            Divider()

            if filteredApps.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "app.dashed")
                        .font(.system(size: 22))
                        .foregroundStyle(.secondary)
                    Text(installedApps.isEmpty ? "正在扫描已安装应用..." : "未找到匹配的 App")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(filteredApps, id: \.id) { app in
                            let isSelected = (clickConfig.mode == .openApp && clickConfig.appPath == app.bundlePath)
                            Button {
                                onUpdate(LaunchpadWidgetClickConfig(mode: .openApp, appPath: app.bundlePath))
                                isPopoverPresented = false
                            } label: {
                                HStack(spacing: 8) {
                                    Image(nsImage: LaunchpadIconCache.shared.miniIcon(forPath: app.bundlePath))
                                        .resizable()
                                        .interpolation(.medium)
                                        .frame(width: 20, height: 20)

                                    Text(app.displayName)
                                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)

                                    Spacer()

                                    if isSelected {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(6)
                }
            }
        }
    }

    private func popoverOptionRow(
        title: String,
        symbol: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 12))
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
