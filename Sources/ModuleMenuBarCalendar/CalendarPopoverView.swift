import AppKit
import MacSaberCore
import MacSaberShared
import SwiftUI

public struct CalendarPopoverView: View {
    @ObservedObject private var configStore = ConfigStore.shared
    @ObservedObject public var controller: CalendarController
    @ObservedObject public var service: CalendarEventService
    public let onOpenSettings: () -> Void
    public let onOpenCalendar: () -> Void

    private let contentWidth: CGFloat = 258
    private let calendarHorizontalPadding: CGFloat = 10
    private let agendaTimeColumnWidth: CGFloat = 58
    private let maxAgendaHeight: CGFloat = 200
    private let maxNotesHeight: CGFloat = 72

    @State private var agendaContentHeight: CGFloat = 0
    @State private var notesContentHeight: CGFloat = 0

    public init(
        controller: CalendarController,
        service: CalendarEventService,
        onOpenSettings: @escaping () -> Void,
        onOpenCalendar: @escaping () -> Void
    ) {
        self.controller = controller
        self.service = service
        self.onOpenSettings = onOpenSettings
        self.onOpenCalendar = onOpenCalendar
    }

    private var cfg: CalendarConfig {
        configStore.config.menuBarCalendar
    }

    private var weekColumnWidth: CGFloat {
        cfg.showWeekNumbers ? 18 : 0
    }

    private var cellWidth: CGFloat {
        (contentWidth - calendarHorizontalPadding * 2 - weekColumnWidth) / 7
    }

    private var cellHeight: CGFloat {
        cfg.fontSize.cellHeight
    }

    public var body: some View {
        let grid = controller.makeGrid()
        VStack(spacing: 0) {
            headerView(grid: grid)
            calendarSection(grid: grid)
            if cfg.showEventList {
                Divider()
                    .padding(.horizontal, 10)
                eventListArea
            }
            Divider()
                .padding(.horizontal, 10)
            footerView
        }
        .frame(width: contentWidth)
        .preferredColorScheme(cfg.theme.colorScheme)
        .sheet(isPresented: $controller.isPresentingEventEditor) {
            CalendarNewEventSheet(
                service: service,
                controller: controller,
                defaultDate: controller.selectedDate
            )
            .sabeeerDisableFocusRing()
        }
    }

    // MARK: - Header

    private func headerView(grid: CalendarMonthGrid) -> some View {
        HStack(spacing: 8) {
            Text(CalendarDateFormatter.monthTitle(year: grid.year, month: grid.month))
                .font(.system(size: cfg.fontSize.headerFontSize, weight: .bold))

            Spacer()

            HStack(spacing: 10) {
                Button {
                    controller.goToMonth(offsetBy: -1)
                } label: {
                    Image(systemName: "arrowtriangle.left.fill")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("上个月 (⌥←)")

                Button {
                    controller.goToToday()
                } label: {
                    Circle()
                        .fill(Color.secondary)
                        .frame(width: 7, height: 7)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("回到今天 (⌘T)")

                Button {
                    controller.goToMonth(offsetBy: 1)
                } label: {
                    Image(systemName: "arrowtriangle.right.fill")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("下个月 (⌥→)")
            }
        }
        .padding(.horizontal, 11)
        .padding(.top, 10)
        .padding(.bottom, 5)
    }

    // MARK: - Calendar

    private func calendarSection(grid: CalendarMonthGrid) -> some View {
        VStack(spacing: 0) {
            weekdayHeaderView(grid: grid)
            monthGridView(grid: grid)
        }
        .padding(.horizontal, calendarHorizontalPadding)
        .padding(.bottom, 6)
    }

    private func weekdayHeaderView(grid: CalendarMonthGrid) -> some View {
        HStack(spacing: 0) {
            if cfg.showWeekNumbers {
                Color.clear
                    .frame(width: weekColumnWidth, height: 20)
            }
            ForEach(Array(grid.weekdaySymbols.enumerated()), id: \.offset) { _, symbol in
                Text(symbol)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: cellWidth, height: 20)
            }
        }
    }

    private func monthGridView(grid: CalendarMonthGrid) -> some View {
        let totalWidth = cellWidth * 7 + weekColumnWidth
        let totalHeight = cellHeight * 6
        let dotsByDay = cfg.showEventDots ? controller.dotItemsByDay(for: grid) : [:]
        return ZStack(alignment: .topLeading) {
            ForEach(cfg.highlightedWeekdays, id: \.self) { weekday in
                let column = grid.column(for: weekday)
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.secondary.opacity(0.13))
                    .frame(width: cellWidth, height: totalHeight)
                    .offset(x: weekColumnWidth + CGFloat(column) * cellWidth)
            }

            VStack(spacing: 0) {
                ForEach(0..<CalendarGridBuilder.weekRowCount, id: \.self) { row in
                    HStack(spacing: 0) {
                        if cfg.showWeekNumbers {
                            Text("\(grid.weeks[row].first?.weekNumber ?? 0)")
                                .font(.system(size: 10, weight: .regular).monospacedDigit())
                                .foregroundStyle(.secondary.opacity(0.7))
                                .frame(width: weekColumnWidth, height: cellHeight)
                        }
                        ForEach(0..<CalendarGridBuilder.dayColumnCount, id: \.self) { column in
                            let day = grid.weeks[row][column]
                            dayCell(
                                day,
                                dots: dotsByDay[day.date] ?? [],
                                isToday: isToday(day),
                                isSelected: isSelected(day)
                            )
                            .frame(width: cellWidth, height: cellHeight)
                        }
                    }
                }
            }

            if cfg.showMonthOutline && !grid.outlinePolygon.isEmpty {
                CalendarOutlineShape(
                    polygon: grid.outlinePolygon,
                    cellWidth: cellWidth,
                    cellHeight: cellHeight,
                    cornerRadius: 8
                )
                .stroke(Color(nsColor: .labelColor), lineWidth: 1.6)
                .frame(width: cellWidth * 7, height: totalHeight)
                .offset(x: weekColumnWidth)
                .allowsHitTesting(false)
            }
        }
        .frame(width: totalWidth, height: totalHeight, alignment: .topLeading)
    }

    private func isToday(_ day: CalendarDay) -> Bool {
        controller.workingCalendar.isDate(day.date, inSameDayAs: controller.now)
    }

    private func isSelected(_ day: CalendarDay) -> Bool {
        controller.workingCalendar.isDate(day.date, inSameDayAs: controller.selectedDate)
    }

    private func dayCell(_ day: CalendarDay, dots: [CalendarEventItem], isToday: Bool, isSelected: Bool) -> some View {
        CalendarDayCellView(
            day: day,
            dotColors: dots.prefix(3).map { dotColor(for: $0) },
            isToday: isToday,
            isSelected: isSelected,
            cellWidth: cellWidth,
            cellHeight: cellHeight,
            dayNumberFontSize: cfg.fontSize.dayNumberFontSize,
            helpText: service.eventsAccess.isAuthorized ? "单击选中，双击新建事件" : "单击选中日期",
            onSingleClick: {
                controller.select(day)
            },
            onDoubleClick: {
                handleDayDoubleTap(day)
            }
        )
    }

    private func handleDayDoubleTap(_ day: CalendarDay) {
        if service.eventsAccess.isAuthorized {
            controller.presentNewEventEditor(for: day)
            return
        }
        controller.select(day)
        if service.needsAuthorizationRequest {
            Task { [service, controller] in
                await service.requestAccess()
                if service.eventsAccess.isAuthorized {
                    controller.presentNewEventEditor(for: day)
                }
            }
        }
    }

    private func dotColor(for item: CalendarEventItem) -> Color {
        guard cfg.coloredEventDots else { return Color.secondary.opacity(0.75) }
        return Color(nsColor: NSColor(calendarHex: item.colorHex) ?? .systemBlue)
    }

    // MARK: - Event List

    private var eventListArea: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    controller.isEventListCollapsed.toggle()
                }
            } label: {
                Capsule()
                    .fill(Color.secondary.opacity(0.3))
                    .frame(width: 34, height: 4)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(controller.isEventListCollapsed ? "展开日程列表" : "收起日程列表")

            if !controller.isEventListCollapsed {
                if let errorMessage = service.lastErrorMessage {
                    errorBannerView(errorMessage)
                }
                if let selected = controller.selectedEvent {
                    eventDetailView(selected)
                } else if !service.hasAnyAccess {
                    permissionPromptView
                } else {
                    agendaView
                }
            }
        }
    }

    private func errorBannerView(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
                .padding(.top, 1)
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("关闭") {
                service.clearLastErrorMessage()
            }
            .buttonStyle(.link)
            .font(.system(size: 11))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.orange.opacity(0.12))
        )
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }

    private var agendaView: some View {
        let sections = controller.agendaSections()
        let estimatedHeight = estimatedAgendaHeight(for: sections)
        let targetHeight = min(max(agendaContentHeight > 1 ? agendaContentHeight : estimatedHeight, 44), maxAgendaHeight)

        return Group {
            if sections.isEmpty {
                Text(cfg.eventListDays == 0 ? "事件列表已关闭，可在设置中调整显示天数" : "暂无日程")
                    .font(.system(size: cfg.fontSize.agendaFontSize))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(sections) { section in
                            agendaSectionView(section)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 11)
                    .padding(.top, 2)
                    .padding(.bottom, 8)
                    .background(
                        GeometryReader { proxy in
                            Color.clear.preference(
                                key: CalendarAgendaHeightPreferenceKey.self,
                                value: proxy.size.height
                            )
                        }
                    )
                }
                .frame(height: targetHeight)
                .onPreferenceChange(CalendarAgendaHeightPreferenceKey.self) { height in
                    guard height > 1, abs(height - agendaContentHeight) > 0.5 else { return }
                    agendaContentHeight = height
                }
            }
        }
    }

    private func estimatedAgendaHeight(for sections: [CalendarDaySection]) -> CGFloat {
        var total: CGFloat = 12
        for (idx, section) in sections.enumerated() {
            if idx > 0 { total += 10 }
            total += 18
            total += CGFloat(max(section.items.count, 1)) * 28
        }
        return min(max(total, 44), maxAgendaHeight)
    }

    private func agendaSectionView(_ section: CalendarDaySection) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if section.isOverdueSection {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                    Text("已过期提醒事项")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.orange)
                }
            } else if let date = section.date {
                Text(CalendarDateFormatter.agendaDayTitle(
                    for: date,
                    today: controller.now,
                    calendar: controller.workingCalendar
                ))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            }

            if section.items.isEmpty {
                Text("无日程")
                    .font(.system(size: cfg.fontSize.agendaFontSize))
                    .foregroundStyle(.secondary.opacity(0.7))
                    .padding(.vertical, 2)
            } else {
                ForEach(section.items) { item in
                    agendaRow(item)
                }
            }
        }
    }

    @ViewBuilder
    private func agendaRow(_ item: CalendarEventItem) -> some View {
        if item.isReminder {
            reminderRow(item)
        } else {
            eventRow(item)
        }
    }

    private func eventRow(_ item: CalendarEventItem) -> some View {
        Button {
            controller.showEventDetail(item)
        } label: {
            HStack(alignment: .top, spacing: 7) {
                Circle()
                    .fill(Color(nsColor: NSColor(calendarHex: item.colorHex) ?? .systemBlue))
                    .frame(width: 6, height: 6)
                    .padding(.top, 4)

                if item.isAllDay {
                    Text(timeText(for: item))
                        .font(.system(size: max(cfg.fontSize.agendaFontSize - 1, 9.5), weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 0.5)
                        .background(
                            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                .fill(Color.secondary.opacity(0.12))
                        )
                        .fixedSize()
                } else {
                    Text(timeText(for: item))
                        .font(.system(size: cfg.fontSize.agendaFontSize).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(width: agendaTimeColumnWidth, alignment: .leading)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title)
                        .font(.system(size: cfg.fontSize.agendaFontSize, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if cfg.showEventLocation, let location = item.location {
                        HStack(spacing: 3) {
                            Image(systemName: "mappin.and.ellipse")
                                .font(.system(size: 8.5))
                            Text(location)
                                .font(.system(size: cfg.fontSize.agendaFontSize - 1.5))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("查看事件详情")
    }

    private func reminderRow(_ item: CalendarEventItem) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Button {
                toggleReminderCompletion(item)
            } label: {
                Image(systemName: item.isCompleted ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: cfg.fontSize.agendaFontSize + 1))
                    .foregroundStyle(item.isCompleted ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .padding(.top, 1)
            .help(item.isCompleted ? "标记为未完成" : "标记为已完成")

            Button {
                controller.showEventDetail(item)
            } label: {
                HStack(alignment: .top, spacing: 7) {
                    if !item.isAllDay {
                        Text(timeText(for: item))
                            .font(.system(size: cfg.fontSize.agendaFontSize).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .frame(width: agendaTimeColumnWidth, alignment: .leading)
                    }

                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title)
                            .font(.system(size: cfg.fontSize.agendaFontSize, weight: .medium))
                            .foregroundStyle(item.isCompleted ? Color.secondary : Color.primary)
                            .strikethrough(item.isCompleted)
                            .lineLimit(1)

                        if cfg.showEventLocation, let location = item.location {
                            HStack(spacing: 3) {
                                Image(systemName: "mappin.and.ellipse")
                                    .font(.system(size: 8.5))
                                Text(location)
                                    .font(.system(size: cfg.fontSize.agendaFontSize - 1.5))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(.secondary)
                        }
                    }

                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("查看提醒事项详情")
        }
        .padding(.vertical, 2)
    }

    private func timeText(for item: CalendarEventItem) -> String {
        CalendarDateFormatter.eventTimeText(
            start: item.startDate,
            end: item.endDate,
            isAllDay: item.isAllDay,
            isReminder: item.isReminder,
            calendar: controller.workingCalendar
        )
    }

    // MARK: - Detail & Permission

    private func eventDetailView(_ item: CalendarEventItem) -> some View {
        let calendar = controller.workingCalendar
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Button {
                    controller.closeEventDetail()
                } label: {
                    Label("返回", systemImage: "chevron.left")
                        .font(.system(size: 11.5))
                }
                .buttonStyle(.link)

                Spacer()

                if item.isReminder {
                    Button {
                        toggleReminderCompletion(item)
                    } label: {
                        Label(
                            item.isCompleted ? "标记为未完成" : "标记为已完成",
                            systemImage: item.isCompleted ? "arrow.uturn.backward.circle" : "checkmark.circle"
                        )
                        .font(.system(size: 11.5))
                    }
                    .buttonStyle(.link)
                }
            }

            Text(item.title)
                .font(.system(size: 14, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                Circle()
                    .fill(Color(nsColor: NSColor(calendarHex: item.colorHex) ?? .systemBlue))
                    .frame(width: 8, height: 8)
                Text(item.calendarTitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Label(detailTimeText(for: item, calendar: calendar), systemImage: "clock")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

            if let location = item.location, !location.isEmpty {
                Label(location, systemImage: "mappin.and.ellipse")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            if let url = item.url {
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    Label(url.absoluteString, systemImage: "link")
                        .font(.system(size: 11.5))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .buttonStyle(.link)
            }

            if let notes = item.notes, !notes.isEmpty {
                let targetNotesHeight = min(max(notesContentHeight > 1 ? notesContentHeight : 32, 22), maxNotesHeight)
                ScrollView(.vertical, showsIndicators: true) {
                    Text(notes)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .background(
                            GeometryReader { proxy in
                                Color.clear.preference(
                                    key: CalendarNotesHeightPreferenceKey.self,
                                    value: proxy.size.height
                                )
                            }
                        )
                }
                .frame(height: targetNotesHeight)
                .onPreferenceChange(CalendarNotesHeightPreferenceKey.self) { height in
                    guard height > 1, abs(height - notesContentHeight) > 0.5 else { return }
                    notesContentHeight = height
                }
            }

            HStack {
                Button("在日历中打开") {
                    onOpenCalendar()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Spacer()
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 11)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func detailTimeText(for item: CalendarEventItem, calendar: Calendar) -> String {
        let day = CalendarDateFormatter.monthDayText(for: item.startDate, calendar: calendar)
        let weekday = CalendarDateFormatter.weekdayLabel(for: item.startDate, calendar: calendar)
        let time = CalendarDateFormatter.eventTimeText(
            start: item.startDate,
            end: item.endDate,
            isAllDay: item.isAllDay,
            isReminder: item.isReminder,
            calendar: calendar
        )
        if item.isAllDay {
            return "\(day) \(weekday) · \(time)"
        }
        return "\(day) \(weekday) · \(time)"
    }

    private func toggleReminderCompletion(_ item: CalendarEventItem) {
        let target = !item.isCompleted
        Task { [service] in
            if await service.setReminderCompleted(itemID: item.id, completed: target) {
                if target, !cfg.showCompletedReminders, controller.selectedEvent?.id == item.id {
                    controller.closeEventDetail()
                } else {
                    controller.updateSelectedEventCompletion(itemID: item.id, completed: target)
                }
            }
        }
    }

    private var permissionPromptView: some View {
        VStack(spacing: 9) {
            Image(systemName: "calendar.badge.exclamationmark")
                .font(.system(size: 22))
                .foregroundStyle(.orange)

            Text("需要访问系统日历与提醒事项")
                .font(.system(size: 12.5, weight: .semibold))

            Text("授权后即可查看日程与提醒事项、勾选完成提醒事项，并直接新建日历事件。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Text("日历：\(service.eventsAccess.displayName)")
                Text("·")
                Text("提醒事项：\(service.remindersAccess.displayName)")
            }
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)

            HStack(spacing: 6) {
                if service.needsAuthorizationRequest {
                    Button("授权访问") {
                        Task { [service] in
                            await service.requestAccess()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                } else {
                    Button("日历权限") {
                        service.openSystemSettings(reminders: false)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    Button("提醒权限") {
                        service.openSystemSettings(reminders: true)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Button("刷新") {
                    service.refreshAll()
                }
                .buttonStyle(.link)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
    }

    // MARK: - Footer

    private var footerView: some View {
        HStack(spacing: 10) {
            Button {
                controller.presentNewEventEditor()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(service.eventsAccess.isAuthorized ? Color.primary : Color.secondary.opacity(0.5))
                    .frame(width: 28, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!service.eventsAccess.isAuthorized)
            .help(service.eventsAccess.isAuthorized ? "新建日历事件" : "授权访问日历后即可新建事件")

            Spacer()

            Button {
                controller.isPinned.toggle()
            } label: {
                Image(systemName: controller.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 14))
                    .foregroundStyle(controller.isPinned ? Color.accentColor : Color.secondary)
                    .frame(width: 28, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(controller.isPinned ? "取消固定弹窗" : "固定弹窗")

            Button {
                onOpenCalendar()
            } label: {
                Image(systemName: "calendar")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("打开日历 ⌘O")

            Button {
                onOpenSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("菜单栏日历设置")
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
    }
}

// MARK: - Instant Single & Double Click Handler

private struct DayCellClickHandler: NSViewRepresentable {
    let onSingleClick: () -> Void
    let onDoubleClick: () -> Void

    func makeNSView(context: Context) -> ClickableNSView {
        let view = ClickableNSView()
        view.onSingleClick = onSingleClick
        view.onDoubleClick = onDoubleClick
        return view
    }

    func updateNSView(_ nsView: ClickableNSView, context: Context) {
        nsView.onSingleClick = onSingleClick
        nsView.onDoubleClick = onDoubleClick
    }

    final class ClickableNSView: NSView {
        var onSingleClick: (() -> Void)?
        var onDoubleClick: (() -> Void)?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            true
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                onDoubleClick?()
            } else if event.clickCount == 1 {
                onSingleClick?()
            }
        }
    }
}

// MARK: - Month Outline Shape

struct CalendarOutlineShape: Shape {
    let polygon: [CalendarGridPoint]
    let cellWidth: CGFloat
    let cellHeight: CGFloat
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let cgPath = CalendarMonthOutline.roundedPath(
            polygon: polygon,
            cellWidth: cellWidth,
            cellHeight: cellHeight,
            cornerRadius: cornerRadius,
            origin: rect.origin
        )
        return Path(cgPath)
    }
}

// MARK: - New Event Sheet

struct CalendarNewEventSheet: View {
    @ObservedObject var service: CalendarEventService
    @ObservedObject var controller: CalendarController
    let defaultDate: Date

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isTitleFocused: Bool

    @State private var title = ""
    @State private var location = ""
    @State private var isAllDay = false
    @State private var startDate: Date
    @State private var lastStartDate: Date
    @State private var endDate: Date
    @State private var recurrence: CalendarEventRecurrenceOption = .none
    @State private var alert: CalendarEventAlertOption = .none
    @State private var notes = ""
    @State private var urlString = ""
    @State private var calendarID = ""
    @State private var errorMessage: String?

    private let labelColumnWidth: CGFloat = 62

    init(service: CalendarEventService, controller: CalendarController, defaultDate: Date) {
        self.service = service
        self.controller = controller
        self.defaultDate = defaultDate

        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: defaultDate)
        let initialStart: Date
        if calendar.isDate(dayStart, inSameDayAs: Date()) {
            var comps = calendar.dateComponents([.year, .month, .day, .hour], from: Date())
            comps.hour = (comps.hour ?? 0) + 1
            comps.minute = 0
            initialStart = calendar.date(from: comps) ?? Date()
        } else {
            initialStart = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: dayStart) ?? dayStart
        }
        _startDate = State(initialValue: initialStart)
        _lastStartDate = State(initialValue: initialStart)
        _endDate = State(initialValue: initialStart.addingTimeInterval(3600))
    }

    private var pickerComponents: DatePickerComponents {
        isAllDay ? DatePickerComponents.date : [DatePickerComponents.date, DatePickerComponents.hourAndMinute]
    }

    private var selectedCalendar: CalendarListEntry? {
        service.writableEventCalendars.first { $0.id == calendarID }
            ?? service.writableEventCalendars.first
    }

    private var selectedCalendarColor: Color {
        guard let hex = selectedCalendar?.colorHex else { return .accentColor }
        return Color(nsColor: NSColor(calendarHex: hex) ?? .systemBlue)
    }

    private var canSave: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !calendarID.isEmpty
            && !service.writableEventCalendars.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            // Header: Title + Calendar color picker capsule
            HStack(alignment: .center, spacing: 8) {
                TextField("新事件", text: $title)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16, weight: .semibold))
                    .focused($isTitleFocused)

                calendarColorPicker
            }

            // Location
            TextField("添加位置或视频通话", text: $location)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))

            // Form fields
            VStack(alignment: .leading, spacing: 8) {
                formRow("全天：") {
                    Toggle("", isOn: $isAllDay)
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                }

                formRow("开始：") {
                    DatePicker("", selection: $startDate, displayedComponents: pickerComponents)
                        .labelsHidden()
                        .datePickerStyle(.compact)
                        .controlSize(.small)
                }

                formRow("结束时间：") {
                    DatePicker("", selection: $endDate, in: startDate..., displayedComponents: pickerComponents)
                        .labelsHidden()
                        .datePickerStyle(.compact)
                        .controlSize(.small)
                }

                formRow("重复：") {
                    Picker("", selection: $recurrence) {
                        ForEach(CalendarEventRecurrenceOption.allCases) { option in
                            Text(option.displayName).tag(option)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.top, 2)

                formRow("警告：") {
                    Picker("", selection: $alert) {
                        ForEach(CalendarEventAlertOption.allCases) { option in
                            Text(option.displayName).tag(option)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.top, 2)

            // Notes
            ZStack(alignment: .topLeading) {
                if notes.isEmpty {
                    Text("添加注释")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary.opacity(0.65))
                        .padding(.top, 3)
                        .padding(.leading, 4)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $notes)
                    .font(.system(size: 12.5))
                    .scrollContentBackground(.hidden)
                    .frame(height: 44)
            }
            .padding(.top, 4)

            // URL
            TextField("添加 URL", text: $urlString)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Spacer()
                Button("取消") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .controlSize(.regular)

                Button("保存事件") {
                    save()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(!canSave)
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(width: 286)
        .onChange(of: startDate) { newValue in
            let previousDuration = max(endDate.timeIntervalSince(lastStartDate), 0)
            let targetDuration = previousDuration > 0 ? previousDuration : 3600
            endDate = newValue.addingTimeInterval(targetDuration)
            lastStartDate = newValue
        }
        .onAppear {
            service.refreshCalendars()
            if calendarID.isEmpty || !service.writableEventCalendars.contains(where: { $0.id == calendarID }) {
                calendarID = service.defaultEventCalendarID
                    ?? service.writableEventCalendars.first?.id
                    ?? ""
            }
            DispatchQueue.main.async {
                isTitleFocused = true
            }
        }
    }

    private func formRow<Content: View>(
        _ label: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .center, spacing: 6) {
            Text(label)
                .font(.system(size: 12.5))
                .foregroundStyle(.primary)
                .frame(width: labelColumnWidth, alignment: .trailing)
            content()
            Spacer(minLength: 0)
        }
    }

    private var calendarColorPicker: some View {
        CalendarPickerCapsuleButton(
            calendars: service.writableEventCalendars,
            selectedID: $calendarID,
            selectedTitle: selectedCalendar?.title ?? "无日历",
            selectedColor: selectedCalendarColor
        )
        .help(selectedCalendar.map { "\($0.title)\($0.sourceTitle.isEmpty ? "" : " (\($0.sourceTitle))")" } ?? "选择日历")
    }

    private func save() {
        let result = service.createEvent(
            title: title,
            isAllDay: isAllDay,
            startDate: startDate,
            endDate: endDate,
            location: location,
            notes: notes,
            calendarEntryID: calendarID,
            recurrence: recurrence,
            alert: alert,
            urlString: urlString
        )
        switch result {
        case .success:
            dismiss()
        case .failure(let error):
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Calendar Picker Capsule Button

private struct CalendarPickerCapsuleButton: View {
    let calendars: [CalendarListEntry]
    @Binding var selectedID: String
    let selectedTitle: String
    let selectedColor: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(selectedColor)
                .frame(width: 8, height: 8)
            Text(selectedTitle)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4.5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.secondary.opacity(0.14))
        )
        .overlay(
            CalendarMenuAnchorView(
                calendars: calendars,
                selectedID: selectedID,
                onSelect: { selectedID = $0 }
            )
        )
        .fixedSize()
    }
}

private struct CalendarMenuAnchorView: NSViewRepresentable {
    let calendars: [CalendarListEntry]
    let selectedID: String
    let onSelect: (String) -> Void

    func makeNSView(context: Context) -> AnchorNSView {
        let view = AnchorNSView()
        view.calendars = calendars
        view.selectedID = selectedID
        view.onSelect = onSelect
        return view
    }

    func updateNSView(_ nsView: AnchorNSView, context: Context) {
        nsView.calendars = calendars
        nsView.selectedID = selectedID
        nsView.onSelect = onSelect
    }

    final class AnchorNSView: NSView {
        var calendars: [CalendarListEntry] = []
        var selectedID: String = ""
        var onSelect: ((String) -> Void)?

        override func mouseDown(with event: NSEvent) {
            guard !calendars.isEmpty else { return }
            let menu = NSMenu()
            for entry in calendars {
                let title = entry.sourceTitle.isEmpty ? entry.title : "\(entry.title) (\(entry.sourceTitle))"
                let item = NSMenuItem(title: title, action: #selector(handleSelect(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = entry.id
                item.state = entry.id == selectedID ? .on : .off
                item.image = Self.makeColorDotImage(hex: entry.colorHex)
                menu.addItem(item)
            }
            menu.popUp(positioning: menu.items.first { ($0.representedObject as? String) == selectedID }, at: NSPoint(x: 0, y: bounds.height + 4), in: self)
        }

        @objc private func handleSelect(_ sender: NSMenuItem) {
            guard let id = sender.representedObject as? String else { return }
            onSelect?(id)
        }

        private static func makeColorDotImage(hex: String) -> NSImage {
            let color = NSColor(calendarHex: hex) ?? .systemBlue
            let size = NSSize(width: 10, height: 10)
            let image = NSImage(size: size, flipped: false) { rect in
                color.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
                return true
            }
            image.isTemplate = false
            return image
        }
    }
}

extension NSColor {
    convenience init?(calendarHex: String) {
        var hex = calendarHex.trimmingCharacters(in: .whitespacesAndNewlines)
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6 || hex.count == 8, let value = UInt64(hex, radix: 16) else {
            return nil
        }
        if hex.count == 6 {
            let r = CGFloat((value & 0xFF0000) >> 16) / 255.0
            let g = CGFloat((value & 0x00FF00) >> 8) / 255.0
            let b = CGFloat(value & 0x0000FF) / 255.0
            self.init(srgbRed: r, green: g, blue: b, alpha: 1.0)
        } else {
            let r = CGFloat((value & 0xFF000000) >> 24) / 255.0
            let g = CGFloat((value & 0x00FF0000) >> 16) / 255.0
            let b = CGFloat((value & 0x0000FF00) >> 8) / 255.0
            let a = CGFloat(value & 0x000000FF) / 255.0
            self.init(srgbRed: r, green: g, blue: b, alpha: a)
        }
    }
}

// MARK: - Isolated Day Cell (Local Hover State Prevents Full Popover Rebuild)

private struct CalendarDayCellView: View {
    let day: CalendarDay
    let dotColors: [Color]
    let isToday: Bool
    let isSelected: Bool
    let cellWidth: CGFloat
    let cellHeight: CGFloat
    let dayNumberFontSize: CGFloat
    let helpText: String
    let onSingleClick: () -> Void
    let onDoubleClick: () -> Void

    @State private var isHovered = false

    var body: some View {
        let numberColor: Color = day.isInCurrentMonth ? Color.primary : Color.secondary.opacity(0.45)
        let borderColor: Color = isToday
            ? Color.accentColor
            : (isSelected ? Color.secondary.opacity(0.55) : Color.clear)
        let borderWidth: CGFloat = isToday ? 1.8 : (isSelected ? 1.5 : 0)
        let boxWidth = min(cellWidth - 4, 27)
        let boxHeight = max(cellHeight - 9, 20)

        VStack(spacing: 1.5) {
            Text("\(day.dayNumber)")
                .font(
                    .system(
                        size: dayNumberFontSize,
                        weight: isToday ? .semibold : .regular
                    )
                    .monospacedDigit()
                )
                .foregroundStyle(numberColor)
                .frame(width: boxWidth, height: boxHeight)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovered && !isSelected && !isToday ? Color.secondary.opacity(0.12) : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(borderColor, lineWidth: borderWidth)
                )

            HStack(spacing: 2.5) {
                ForEach(Array(dotColors.enumerated()), id: \.offset) { _, color in
                    Circle()
                        .fill(color)
                        .frame(width: 4, height: 4)
                }
            }
            .frame(height: 4.5)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
        }
        .overlay(
            DayCellClickHandler(
                onSingleClick: onSingleClick,
                onDoubleClick: onDoubleClick
            )
        )
        .help(helpText)
    }
}

private struct CalendarAgendaHeightPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct CalendarNotesHeightPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
