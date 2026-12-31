import AppKit
import Carbon
import MacSaberCore
import MacSaberShared
import SwiftUI

private enum CalendarSettingsTab: String, CaseIterable {
    case general = "通用"
    case events = "事件"
    case appearance = "外观"
}

public struct CalendarSettingsView: View {
    @ObservedObject private var configStore = ConfigStore.shared
    @ObservedObject private var service: CalendarEventService
    private let module: CalendarModule

    @State private var selectedTab: CalendarSettingsTab = .general
    @State private var showFormatHelp = false

    public init(module: CalendarModule) {
        self.module = module
        self._service = ObservedObject(wrappedValue: module.controller.service)
    }

    private var cfg: CalendarConfig {
        configStore.config.menuBarCalendar
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerView
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    sectionHeader(title: "权限状态", symbol: "lock.shield", badgeColor: .orange)
                    permissionCard

                    switch selectedTab {
                    case .general:
                        generalTab
                    case .events:
                        eventsTab
                    case .appearance:
                        appearanceTab
                    }
                }
                .padding(20)
            }
        }
        .onAppear {
            refreshEventKitState()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            service.refreshAuthorizationAndReloadIfChanged()
        }
    }

    private func refreshEventKitState() {
        service.refreshAll()
    }

    // MARK: - Header

    private var headerView: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("菜单栏日历")
                    .font(.title2.bold())
                Text("在菜单栏显示日期，点击展开月历弹窗，接入系统日历与提醒事项。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Picker("", selection: $selectedTab) {
                ForEach(CalendarSettingsTab.allCases, id: \.self) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 210)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    // MARK: - General Tab

    @ViewBuilder
    private var generalTab: some View {
        sectionHeader(title: "常规", symbol: "gearshape", badgeColor: .gray)

        cardContainer {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("整点报时（整点播放提示音）", isOn: $configStore.config.menuBarCalendar.hourlyChimeEnabled)
                    .toggleStyle(.switch)

                Text("开启后，模块运行期间每逢整点会播放系统提示音。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }

        sectionHeader(title: "全局快捷键", symbol: "command", badgeColor: .blue)
        cardContainer {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("呼出 / 收起日历弹窗")
                            .font(.system(size: 13, weight: .medium))
                        Text("点击后按下快捷键进行记录，点击 ✕ 可清除。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    CalendarOptionalHotkeyRecorder(
                        hotkey: $configStore.config.menuBarCalendar.hotkey,
                        allowSingleFunctionKey: true
                    )

                    Button("恢复默认 (⌥⌘C)") {
                        configStore.config.menuBarCalendar.hotkey = .defaultMenuBarCalendar
                    }
                    .buttonStyle(.link)
                }
            }
        }

        sectionHeader(title: "快捷键速查", symbol: "keyboard", badgeColor: .purple)
        cardContainer {
            VStack(alignment: .leading, spacing: 8) {
                shortcutRow("双击日期", "快速新建该日历事件")
                shortcutRow("← / →", "切换选中日期（跨月自动翻页）")
                shortcutRow("↑ / ↓", "向前 / 向后跳一周")
                shortcutRow("⌥← / ⌥→ 或 PageUp / PageDown", "切换到上个月 / 下个月")
                shortcutRow("⌘T", "回到今天")
                shortcutRow("⌘O", "打开系统「日历」App")
                shortcutRow("Esc", "关闭日历弹窗")
            }
        }
    }

    // MARK: - Events Tab

    @ViewBuilder
    private var eventsTab: some View {
        sectionHeader(title: "日历与提醒事项", symbol: "calendar", badgeColor: .red)
        calendarListCard

        sectionHeader(title: "事件列表", symbol: "list.bullet", badgeColor: .blue)
        eventListCard
    }

    private var permissionCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 12) {
                permissionRow(
                    title: "日历访问权限",
                    state: service.eventsAccess,
                    isReminder: false
                )
                Divider()
                permissionRow(
                    title: "提醒事项访问权限",
                    state: service.remindersAccess,
                    isReminder: true
                )

                if !service.hasAnyAccess {
                    Text("macOS 仅允许在系统设置中重新开启已拒绝的权限。授权后 Sabeeer 才能读取日历、提醒事项并新建事件。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack {
                    Button("刷新权限状态") {
                        refreshEventKitState()
                    }
                    .buttonStyle(.link)
                    .controlSize(.small)
                    Spacer()
                }
            }
        }
    }

    private func permissionRow(
        title: String,
        state: CalendarAccessState,
        isReminder: Bool
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: state.isAuthorized ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(state.isAuthorized ? Color.green : (state == .notDetermined ? Color.secondary : Color.orange))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                Text(state.displayName)
                    .font(.caption)
                    .foregroundStyle(state.isAuthorized ? Color.green : Color.secondary)
            }

            Spacer()

            if state == .notDetermined {
                Button("授权访问") {
                    Task {
                        await service.requestAccess()
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            } else if !state.isAuthorized {
                Button("打开系统设置") {
                    service.openSystemSettings(reminders: isReminder)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private var calendarListCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("勾选要在日历弹窗中显示的日历与提醒事项列表")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        refreshEventKitState()
                    } label: {
                        Label("刷新列表", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if service.calendarGroups.isEmpty {
                    VStack(spacing: 6) {
                        Text(calendarListEmptyHint)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 120)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color(nsColor: .textBackgroundColor).opacity(0.5))
                    )
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(service.calendarGroups) { group in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(group.title)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(.primary)

                                    ForEach(group.entries) { entry in
                                        calendarEntryRow(entry)
                                    }
                                }
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 210)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color(nsColor: .textBackgroundColor).opacity(0.5))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(Color.secondary.opacity(0.18), lineWidth: 1)
                            )
                    )
                }

                Text("取消勾选后，该日历或提醒事项列表中的内容不会出现在月历圆点和事件列表中。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var calendarListEmptyHint: String {
        if !module.isEnabled {
            return "菜单栏日历模块当前已关闭，启用后才会加载日历与提醒事项列表"
        }
        if !service.hasAnyAccess {
            return "授权访问日历与提醒事项后，这里会列出所有日历分组"
        }
        return "未读取到可用的日历或提醒事项列表"
    }

    private func calendarEntryRow(_ entry: CalendarListEntry) -> some View {
        let visible = cfg.isCalendarVisible(entryID: entry.id)
        let entryColor = Color(nsColor: NSColor(calendarHex: entry.colorHex) ?? .systemBlue)
        return HStack(spacing: 8) {
            Toggle("", isOn: Binding(
                get: { cfg.isCalendarVisible(entryID: entry.id) },
                set: { newValue in
                    configStore.config.menuBarCalendar.setCalendarVisible(newValue, entryID: entry.id)
                }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)

            Circle()
                .fill(entryColor)
                .frame(width: 7, height: 7)

            Text(entry.title)
                .font(.system(size: 13))
                .foregroundStyle(visible ? entryColor : Color.secondary)
                .lineLimit(1)

            Spacer()
        }
        .padding(.vertical, 1)
    }

    private var eventListCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("在弹窗中显示事件列表", isOn: $configStore.config.menuBarCalendar.showEventList)
                    .toggleStyle(.checkbox)

                HStack(spacing: 10) {
                    Text("显示：")
                        .font(.system(size: 13))
                    Picker("", selection: Binding(
                        get: { cfg.eventListDays },
                        set: { configStore.config.menuBarCalendar.eventListDays = CalendarConfig.normalizedEventListDays($0) }
                    )) {
                        ForEach(CalendarConfig.allowedEventListDays, id: \.self) { days in
                            Text(days == 0 ? "不显示" : "\(days) 天").tag(days)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 120)
                    .disabled(!cfg.showEventList)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Toggle("显示没有活动的日子", isOn: $configStore.config.menuBarCalendar.showDaysWithoutEvents)
                        .toggleStyle(.checkbox)
                    Toggle("显示事件位置", isOn: $configStore.config.menuBarCalendar.showEventLocation)
                        .toggleStyle(.checkbox)
                    Toggle("显示已完成的提醒事项", isOn: $configStore.config.menuBarCalendar.showCompletedReminders)
                        .toggleStyle(.checkbox)
                    Toggle("在顶部显示已过期的提醒事项", isOn: $configStore.config.menuBarCalendar.showOverdueRemindersAtTop)
                        .toggleStyle(.checkbox)
                }
                .disabled(!cfg.showEventList)

                Text("事件列表从弹窗中选中的日期开始，向后展示设定天数内的日历事件与提醒事项。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Appearance Tab

    @ViewBuilder
    private var appearanceTab: some View {
        themeCard

        sectionHeader(title: "菜单栏", symbol: "menubar.rectangle", badgeColor: .pink)
        menuBarCard

        sectionHeader(title: "日历", symbol: "calendar.day.timeline.left", badgeColor: .accentColor)
        calendarCard
    }

    private var themeCard: some View {
        cardContainer {
            HStack(spacing: 14) {
                Picker("", selection: $configStore.config.menuBarCalendar.theme) {
                    ForEach(CalendarThemeMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .labelsHidden()
                .frame(width: 140)

                Spacer()

                Picker("", selection: $configStore.config.menuBarCalendar.fontSize) {
                    ForEach(CalendarFontSize.allCases, id: \.self) { size in
                        Text("Aa \(size.displayName)").tag(size)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 190)
            }
        }
    }

    private var menuBarCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 12) {
                iconStylePicker

                Toggle("在图标中显示月份", isOn: $configStore.config.menuBarCalendar.showMonthInIcon)
                    .toggleStyle(.checkbox)
                    .disabled(!supportsIconTextOptions)
                Toggle("在图标中显示星期几", isOn: $configStore.config.menuBarCalendar.showWeekdayInIcon)
                    .toggleStyle(.checkbox)
                    .disabled(!supportsIconTextOptions)

                HStack(spacing: 8) {
                    TextField("M/d E", text: $configStore.config.menuBarCalendar.menuBarDateFormat)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 170)

                    Button {
                        showFormatHelp.toggle()
                    } label: {
                        Image(systemName: "questionmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary.opacity(0.8))
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $showFormatHelp, arrowEdge: .trailing) {
                        formatHelpPopover
                            .sabeeerDisableFocusRing()
                    }

                    Spacer()
                }

                Text("日期格式用于菜单栏文本，默认 M/d E → 12/23 周三。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle("隐藏图标（仅显示文本）", isOn: $configStore.config.menuBarCalendar.hideMenuBarIcon)
                    .toggleStyle(.checkbox)

                Divider()

                menuBarPreview
            }
        }
    }

    private var supportsIconTextOptions: Bool {
        guard !cfg.hideMenuBarIcon else { return false }
        return cfg.menuBarIconStyle == .filledDate || cfg.menuBarIconStyle == .outlinedDate
    }

    private var iconStylePicker: some View {
        HStack(spacing: 10) {
            ForEach(CalendarMenuBarIconStyle.allCases, id: \.self) { style in
                let selected = cfg.menuBarIconStyle == style
                Button {
                    configStore.config.menuBarCalendar.menuBarIconStyle = style
                } label: {
                    VStack(spacing: 4) {
                        Image(nsImage: previewIcon(for: style))
                            .frame(width: 30, height: 26)
                        Text(style.displayName)
                            .font(.system(size: 10))
                            .foregroundStyle(selected ? Color.white : Color.secondary)
                    }
                    .frame(width: 64, height: 54)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(selected ? Color.accentColor : Color.secondary.opacity(0.1))
                    )
                }
                .buttonStyle(.plain)
                .help(style.displayName)
            }
            Spacer()
        }
    }

    private func previewIcon(for style: CalendarMenuBarIconStyle) -> NSImage {
        var preview = cfg
        preview.menuBarIconStyle = style
        preview.hideMenuBarIcon = false
        return CalendarMenuBarRenderer.renderIcon(date: Date(), config: preview, calendar: module.controller.workingCalendar)
    }

    private var menuBarPreview: some View {
        let appearance = CalendarMenuBarRenderer.appearance(
            for: Date(),
            config: cfg,
            calendar: module.controller.workingCalendar
        )
        return HStack(spacing: 8) {
            Text("菜单栏预览")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 4) {
                if let image = appearance.image {
                    Image(nsImage: image)
                }
                if !appearance.title.string.isEmpty {
                    Text(appearance.title.string)
                        .font(.system(size: cfg.fontSize.menuBarFontSize))
                        .foregroundStyle(.primary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(nsColor: .windowBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(Color.secondary.opacity(0.22), lineWidth: 1)
                    )
            )
            Spacer()
        }
    }

    private var formatHelpPopover: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("日期格式说明")
                .font(.headline)
            ForEach(CalendarDateFormatter.formatTokenHints, id: \.token) { hint in
                HStack(alignment: .top, spacing: 8) {
                    Text(hint.token)
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .frame(width: 44, alignment: .leading)
                    Text(hint.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Divider()
            Text("示例：M/d E → 12/23 周三；M月d日 EEEE → 12月23日 星期三")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(width: 280, alignment: .leading)
    }

    private var calendarCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Text("星期开始于：")
                        .font(.system(size: 13))
                    Picker("", selection: $configStore.config.menuBarCalendar.weekStart) {
                        ForEach(CalendarWeekStart.allCases, id: \.self) { start in
                            Text(start.displayName).tag(start)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 130)
                    Spacer()
                }

                HStack(spacing: 8) {
                    Text("高亮：")
                        .font(.system(size: 13))
                    ForEach(CalendarWeekday.allCases, id: \.self) { weekday in
                        weekdayHighlightButton(weekday)
                    }
                    Spacer()
                }

                Divider()

                VStack(alignment: .leading, spacing: 9) {
                    Toggle("为当前月份显示轮廓", isOn: $configStore.config.menuBarCalendar.showMonthOutline)
                        .toggleStyle(.checkbox)
                    Toggle("显示事件圆点", isOn: $configStore.config.menuBarCalendar.showEventDots)
                        .toggleStyle(.checkbox)
                    Toggle("使用彩色圆点", isOn: $configStore.config.menuBarCalendar.coloredEventDots)
                        .toggleStyle(.checkbox)
                        .padding(.leading, 18)
                        .disabled(!cfg.showEventDots)
                    Toggle("显示日历周", isOn: $configStore.config.menuBarCalendar.showWeekNumbers)
                        .toggleStyle(.checkbox)
                }

                Text("高亮会在月历中为选中的星期整列渲染淡灰背景；「为当前月份显示轮廓」会围绕当月所有日期绘制连续圆角轮廓。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func weekdayHighlightButton(_ weekday: CalendarWeekday) -> some View {
        let selected = cfg.highlightedWeekdays.contains(weekday)
        return Button {
            configStore.config.menuBarCalendar.toggleWeekdayHighlight(weekday)
        } label: {
            Text(weekday.shortName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(selected ? Color.white : Color.primary)
                .frame(width: 24, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(selected ? Color.accentColor : Color.secondary.opacity(0.12))
                )
        }
        .buttonStyle(.plain)
        .help("高亮星期\(weekday.shortName)")
    }

    // MARK: - Shared UI Components

    private func sectionHeader(title: String, symbol: String, badgeColor: Color) -> some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(badgeColor)
                    .frame(width: 22, height: 22)
                Image(systemName: symbol)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
            }
            Text(title)
                .font(.headline)
        }
    }

    private func cardContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.75))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color.secondary.opacity(0.14), lineWidth: 1)
                    )
            )
    }

    private func shortcutRow(_ keys: String, _ description: String) -> some View {
        HStack(alignment: .top) {
            Text(keys)
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .frame(width: 190, alignment: .leading)
            Text(description)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
    }
}

// MARK: - Clearable Optional Hotkey Recorder

private struct CalendarOptionalHotkeyRecorder: View {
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
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            if let closedWindow = note.object as? NSWindow,
               closedWindow === NSApp.keyWindow || closedWindow.title == "Sabeeer 设置" {
                stopRecording()
            }
        }
    }

    private func startRecording() {
        isRecording = true
        let targetWindow = NSApp.keyWindow
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Only intercept key presses belonging to the settings window where recording started
            if let targetWindow, let eventWindow = event.window, eventWindow !== targetWindow {
                return event
            }
            if event.keyCode == 53 {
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
