import AppKit
import Carbon
import MacSaberCore
import MacSaberShared
import SwiftUI
import UniformTypeIdentifiers

private enum MenuBarSettingsTab: String, CaseIterable {
    case icons = "图标"
    case general = "通用设置"
}

private struct SectionFramePreferenceKey: PreferenceKey {
    static var defaultValue: [MenuBarItemSection: CGRect] = [:]
    static func reduce(value: inout [MenuBarItemSection: CGRect], nextValue: () -> [MenuBarItemSection: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct TileFramePreferenceKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct MenuBarDropTarget: Equatable {
    let section: MenuBarItemSection
    let insertionIndex: Int
    let indicatorRect: CGRect?
}

public struct MenuBarSettingsView: View {
    @ObservedObject private var configStore = ConfigStore.shared
    @ObservedObject private var controller: MenuBarOrganizerController
    private let module: MenuBarModule

    @State private var selectedTab: MenuBarSettingsTab = .icons
    @State private var isAccessibilityTrusted = MenuBarWindowService.isAccessibilityTrusted
    @State private var targetedSection: MenuBarItemSection?
    @State private var sectionFrames: [MenuBarItemSection: CGRect] = [:]
    @State private var tileFrames: [String: CGRect] = [:]
    @State private var draggingItem: MenuBarStatusItemInfo?
    @State private var dragLocation: CGPoint = .zero
    @State private var currentDropTarget: MenuBarDropTarget?

    public init(module: MenuBarModule, controller: MenuBarOrganizerController) {
        self.module = module
        self.controller = controller
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Top bar with title and segmented tab switcher
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("菜单栏收纳")
                        .font(.title2.bold())
                    Text("按分组管理菜单栏图标，支持本行展开或下方面板收纳。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Picker("", selection: $selectedTab) {
                    ForEach(MenuBarSettingsTab.allCases, id: \.self) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 180)

                if controller.isReorganizing {
                    ProgressView()
                        .controlSize(.small)
                }

                if controller.usesNativeVisibilityControl {
                    Button {
                        controller.refreshItems(
                            captureSnapshots: selectedTab == .icons,
                            force: true,
                            userInitiated: true
                        )
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .help("刷新菜单栏图标列表")
                    .disabled(controller.isReorganizing)
                }

                Button(controller.isExpanded ? "收起图标" : "展开预览") {
                    controller.toggleExpand()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!configStore.config.menuBar.enabled || controller.isReorganizing)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    accessibilityBanner

                    if let msg = controller.lastStatusMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "info.circle.fill")
                                .foregroundStyle(.blue)
                            Text(msg)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.blue.opacity(0.08))
                        )
                    }

                    if selectedTab == .icons {
                        iconsTabContent
                    } else {
                        generalTabContent
                    }
                }
                .padding(20)
            }
        }
        .onAppear {
            isAccessibilityTrusted = MenuBarWindowService.isAccessibilityTrusted
            controller.refreshItems(captureSnapshots: selectedTab == .icons, userInitiated: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Settings window stays alive when closed (isReleasedWhenClosed = false);
            // inspect the actual window visibility instead of fragile SwiftUI onAppear/onDisappear state.
            guard Self.isSettingsWindowActuallyVisible() else { return }
            isAccessibilityTrusted = MenuBarWindowService.isAccessibilityTrusted
            if selectedTab == .icons && !controller.isReorganizing {
                controller.refreshItems(captureSnapshots: false, userInitiated: true)
            }
        }
    }

    /// True only while the Sabeeer settings window is on screen (not closed/hidden/miniaturized).
    private static func isSettingsWindowActuallyVisible() -> Bool {
        NSApp.windows.contains { window in
            window.isVisible
                && !window.isMiniaturized
                && window.title == "Sabeeer 设置"
                && window.occlusionState.contains(.visible)
        }
    }

    // MARK: - Accessibility Banner

    private var accessibilityBanner: some View {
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
                            ? (controller.usesNativeVisibilityControl
                                ? "已支持从下方面板直接点击隐藏菜单栏图标。"
                                : "已支持在设置中拖动图标并从下方面板直接点击隐藏图标。")
                            : (controller.usesNativeVisibilityControl
                                ? "需要「辅助功能」权限以从下方面板点击隐藏图标（未授权时仍可正常隐藏与本行展开）。"
                                : "需要「辅助功能」权限以在设置中拖动图标并从下方面板点击（未授权时可展开分隔线后按住 ⌘ 手动拖动）。")
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                if !isAccessibilityTrusted {
                    Button("授权权限") {
                        MenuBarWindowService.requestAccessibilityPermission(openSystemSettings: true)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                Button("刷新状态") {
                    isAccessibilityTrusted = MenuBarWindowService.isAccessibilityTrusted
                    controller.refreshItems(userInitiated: true)
                }
                .buttonStyle(.link)
                .controlSize(.small)
            }
            .padding(6)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(isAccessibilityTrusted ? Color.clear : Color.orange.opacity(0.3), lineWidth: 1)
        )
    }

    private var spacerModeGuideBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "menubar.arrow.up.rectangle")
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text("支持直接拖动图标分组，或在菜单栏按住 ⌘ 调整")
                    .font(.subheadline.weight(.medium))
                Text("拖动下方图标或右键切换分组会自动同步菜单栏位置；若收纳图标不可见，可点击「重置位置」。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(controller.isInlineExpanded ? "收起分隔线" : "展开分隔线") {
                controller.toggleInlineExpand()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(!configStore.config.menuBar.enabled || controller.isReorganizing)

            Button("重置位置") {
                controller.resetOrganizerPositions()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!configStore.config.menuBar.enabled || controller.isReorganizing)

            Button("刷新列表") {
                controller.refreshItems(userInitiated: true)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(controller.isReorganizing)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.accentColor.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.accentColor.opacity(0.25), lineWidth: 1)
        )
    }

    private var visibleSections: [MenuBarItemSection] {
        MenuBarItemSection.allCases
    }

    // MARK: - Tab 1: Icons (Matching Image 1)

    private var iconsTabContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            if !controller.usesNativeVisibilityControl {
                spacerModeGuideBanner
            }

            // Section Buckets
            ZStack(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 20) {
                    ForEach(visibleSections, id: \.self) { section in
                        sectionCard(for: section)
                    }
                }

                if let barRect = currentDropTarget?.indicatorRect {
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: barRect.width, height: barRect.height)
                        .position(x: barRect.midX, y: barRect.midY)
                        .shadow(color: Color.accentColor.opacity(0.45), radius: 3)
                        .allowsHitTesting(false)
                        .zIndex(90)
                }

                if let draggingItem {
                    VStack(spacing: 4) {
                        Image(nsImage: draggingItem.appIcon)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 40, height: 40)
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .shadow(color: .black.opacity(0.28), radius: 8, y: 4)

                        Text(draggingItem.displayName)
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                    .position(dragLocation)
                    .allowsHitTesting(false)
                    .zIndex(100)
                }
            }
            .coordinateSpace(name: "menuBarBuckets")
            .onPreferenceChange(SectionFramePreferenceKey.self) { frames in
                sectionFrames = frames
            }
            .onPreferenceChange(TileFramePreferenceKey.self) { frames in
                tileFrames = frames
            }

            // System Icons Footer Note
            HStack(spacing: 4) {
                Text("时钟、控制中心、时间机器等未列出的系统图标，请在系统设置里开关。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("打开「菜单栏」设置") {
                    MenuBarWindowService.openMenuBarSystemSettings()
                }
                .buttonStyle(.link)
                .font(.caption)
            }
            .padding(.top, 2)
        }
    }

    private func sectionCard(for section: MenuBarItemSection) -> some View {
        let items = controller.managedItems.filter { $0.section == section }
        let isTargeted = targetedSection == section

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(section.displayName)
                    .font(.headline)
                Text("\(items.count)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(section.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.75))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(
                                isTargeted ? Color.accentColor : Color.secondary.opacity(0.22),
                                lineWidth: isTargeted ? 2 : 1
                            )
                    )

                if items.isEmpty {
                    Text("将图标拖到此处，或右键图标移入「\(section.displayName)」")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, minHeight: 74)
                } else {
                    let columns = [GridItem(.adaptive(minimum: 74, maximum: 92), spacing: 10)]
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                        ForEach(items) { item in
                            iconTile(item: item)
                        }
                    }
                    .padding(14)
                }
            }
        }
        .background(
            GeometryReader { geo in
                Color.clear.preference(
                    key: SectionFramePreferenceKey.self,
                    value: [section: geo.frame(in: .named("menuBarBuckets"))]
                )
            }
        )
    }

    private func section(at point: CGPoint) -> MenuBarItemSection? {
        for (sec, rect) in sectionFrames {
            if rect.insetBy(dx: -8, dy: -8).contains(point) {
                return sec
            }
        }
        return nil
    }

    private func computeDropTarget(at point: CGPoint, dragging dragged: MenuBarStatusItemInfo) -> MenuBarDropTarget? {
        guard let targetSection = section(at: point) else { return nil }

        let siblings = controller.managedItems.filter { $0.section == targetSection && $0.id != dragged.id }
        guard !siblings.isEmpty else {
            return MenuBarDropTarget(section: targetSection, insertionIndex: 0, indicatorRect: nil)
        }

        let siblingRects: [(index: Int, rect: CGRect)] = siblings.enumerated().compactMap { idx, sibling in
            guard let rect = tileFrames[sibling.id] else { return nil }
            return (idx, rect)
        }
        guard !siblingRects.isEmpty else {
            return MenuBarDropTarget(section: targetSection, insertionIndex: siblings.count, indicatorRect: nil)
        }

        // Find the visual row closest vertically to the cursor
        let minRowDist = siblingRects.map { abs($0.rect.midY - point.y) }.min() ?? 0
        let rowItems = siblingRects
            .filter { abs($0.rect.midY - point.y) <= minRowDist + 24 }
            .sorted { $0.rect.minX < $1.rect.minX }

        guard let lastOnRow = rowItems.last else {
            return MenuBarDropTarget(section: targetSection, insertionIndex: siblings.count, indicatorRect: nil)
        }

        for entry in rowItems {
            if point.x < entry.rect.midX {
                let bar = CGRect(
                    x: entry.rect.minX - 6,
                    y: entry.rect.minY + 6,
                    width: 3,
                    height: max(28, entry.rect.height - 12)
                )
                return MenuBarDropTarget(section: targetSection, insertionIndex: entry.index, indicatorRect: bar)
            }
        }

        let bar = CGRect(
            x: lastOnRow.rect.maxX + 3,
            y: lastOnRow.rect.minY + 6,
            width: 3,
            height: max(28, lastOnRow.rect.height - 12)
        )
        return MenuBarDropTarget(section: targetSection, insertionIndex: lastOnRow.index + 1, indicatorRect: bar)
    }

    @ViewBuilder
    private func iconTile(item: MenuBarStatusItemInfo) -> some View {
        let isDraggingThis = draggingItem?.id == item.id
        let tile = VStack(spacing: 6) {
            Image(nsImage: item.appIcon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 38, height: 38)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            Text(item.displayName)
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(width: 74)
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
        .opacity(isDraggingThis ? 0.3 : 1.0)
        .background(
            GeometryReader { geo in
                Color.clear.preference(
                    key: TileFramePreferenceKey.self,
                    value: [item.id: geo.frame(in: .named("menuBarBuckets"))]
                )
            }
        )
        .contentShape(Rectangle())

        tile
            .gesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .named("menuBarBuckets"))
                    .onChanged { value in
                        if draggingItem == nil {
                            draggingItem = item
                        }
                        let dragged = draggingItem ?? item
                        dragLocation = value.location
                        let target = computeDropTarget(at: value.location, dragging: dragged)
                        currentDropTarget = target
                        targetedSection = target?.section
                    }
                    .onEnded { value in
                        let dragged = draggingItem ?? item
                        let target = computeDropTarget(at: value.location, dragging: dragged)
                        draggingItem = nil
                        targetedSection = nil
                        currentDropTarget = nil
                        if let target {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                controller.moveItem(dragged, to: target.section, at: target.insertionIndex)
                            }
                        }
                    }
            )
            .contextMenu {
                ForEach(MenuBarItemSection.allCases, id: \.self) { target in
                    Button {
                        controller.moveItem(item, to: target)
                    } label: {
                        if item.section == target {
                            Label("移至「\(target.displayName)」", systemImage: "checkmark")
                        } else {
                            Text("移至「\(target.displayName)」")
                        }
                    }
                    .disabled(item.section == target)
                }
            }
            .help("\(item.displayName) — 拖动或右键切换分组")
    }

    // MARK: - Tab 2: General Settings (Matching Image 2)

    private var generalTabContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            GroupBox("启动与呼出") {
                VStack(alignment: .leading, spacing: 14) {
                    Toggle("启用菜单栏收纳", isOn: $configStore.config.menuBar.enabled)
                        .onChange(of: configStore.config.menuBar.enabled) { enabled in
                            if enabled { module.start() } else { module.stop() }
                        }

                    Divider()

                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("全局快捷键")
                                .font(.body)
                            Text("等同于点击收纳图标。点击录制，Esc 取消，Delete 清空。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        OptionalHotkeyRecorderView(hotkey: $configStore.config.menuBar.hotkey)
                    }

                    Divider()

                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("鼠标悬停展开")
                                .font(.body)
                            Text("光标停在收纳图标上片刻即自动展开。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("", isOn: $configStore.config.menuBar.expandOnHover)
                            .labelsHidden()
                    }
                }
                .padding(8)
            }

            GroupBox("图标与展开形态") {
                VStack(alignment: .leading, spacing: 14) {
                    // Icon Style Selector (4 icons matching Image 2)
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("收纳图标样式")
                                .font(.body)
                            Text("只换样子，用法不变。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        iconStyleSelector
                    }

                    if controller.usesNativeVisibilityControl {
                        Divider()

                        // Default Section for New Icons
                        HStack(alignment: .center) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("新出现的图标归入")
                                    .font(.body)
                                Text("以后新出现的图标默认进这一组。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Picker("", selection: $configStore.config.menuBar.defaultSectionForNewIcons) {
                                ForEach(MenuBarItemSection.allCases, id: \.self) { sec in
                                    Text(sec.displayName).tag(sec)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(width: 230)
                        }
                    }

                    Divider()

                    // Expand Mode: Inline vs Below Panel
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("展开形态")
                                .font(.body)
                            Text(
                                configStore.config.menuBar.expandMode == .belowPanel
                                    ? "图标落在菜单栏下方的面板里。"
                                    : "图标直接在菜单栏本行展开显示。"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("", selection: $configStore.config.menuBar.expandMode) {
                            ForEach(MenuBarExpandMode.allCases, id: \.self) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 190)
                    }

                    Divider()

                    // Panel Icon Size
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("面板图标大小")
                                .font(.body)
                            Text("标准和菜单栏上一样大。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("", selection: $configStore.config.menuBar.panelIconSize) {
                            ForEach(MenuBarPanelIconSize.allCases, id: \.self) { size in
                                Text(size.displayName).tag(size)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 280)
                    }

                    Divider()

                    // Wait Click Seconds
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("等你点击的时间")
                                .font(.body)
                            Text("到时间没点就自动收起；点过的图标会在你点完其他位置后收回。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        HStack(spacing: 6) {
                            Text("\(configStore.config.menuBar.waitClickSeconds) 秒")
                                .monospacedDigit()
                                .frame(minWidth: 36, alignment: .trailing)
                            Stepper(
                                "",
                                value: $configStore.config.menuBar.waitClickSeconds,
                                in: 1...15
                            )
                            .labelsHidden()
                        }
                    }
                }
                .padding(8)
            }
        }
    }

    private var iconStyleSelector: some View {
        HStack(spacing: 2) {
            ForEach(MenuBarIconStyle.allCases, id: \.self) { style in
                let isSelected = configStore.config.menuBar.iconStyle == style
                Button {
                    configStore.config.menuBar.iconStyle = style
                } label: {
                    Image(nsImage: MenuBarOrganizerController.makeControlIcon(style: style, isExpanded: false))
                        .renderingMode(.template)
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                        .frame(width: 38, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(isSelected ? Color.accentColor : Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .help(style.displayName)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.secondary.opacity(0.14))
        )
    }
}

private struct OptionalHotkeyRecorderView: View {
    @Binding var hotkey: HotkeyConfig?
    @State private var isRecording = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 8) {
            Button {
                if isRecording { stopRecording() } else { startRecording() }
            } label: {
                Text(labelText)
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(hotkey == nil && !isRecording ? .secondary : .primary)
                    .frame(minWidth: 118)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(isRecording ? Color.accentColor.opacity(0.2) : Color(nsColor: .controlBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(isRecording ? Color.accentColor : Color.secondary.opacity(0.35), lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)

            if isRecording {
                Button("取消") {
                    stopRecording()
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            } else if hotkey != nil {
                Button {
                    hotkey = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("清空快捷键")
            }
        }
        .onDisappear {
            stopRecording()
        }
    }

    private var labelText: String {
        if isRecording { return "请按下快捷键..." }
        return hotkey?.displayString ?? "未设置"
    }

    private func startRecording() {
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { // Esc cancels
                stopRecording()
                return nil
            }
            if event.keyCode == 51 || event.keyCode == 117 { // Delete / Forward Delete clears
                hotkey = nil
                stopRecording()
                return nil
            }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            var carbonMods: UInt32 = 0
            if flags.contains(.command) { carbonMods |= UInt32(cmdKey) }
            if flags.contains(.option) { carbonMods |= UInt32(optionKey) }
            if flags.contains(.shift) { carbonMods |= UInt32(shiftKey) }
            if flags.contains(.control) { carbonMods |= UInt32(controlKey) }

            guard carbonMods != 0 else { return nil }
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
