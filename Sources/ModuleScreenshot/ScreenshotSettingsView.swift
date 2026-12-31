import AppKit
import MacSaberCore
import MacSaberShared
import SwiftUI

private enum ScreenshotSettingsTab: String, CaseIterable {
    case history = "截图记录"
    case general = "通用设置"
}

private enum HistoryKindFilter: String, CaseIterable {
    case all = "全部"
    case region = "截图"
    case scrolling = "长截图"
    case pinned = "贴图"

    func matches(_ kind: ScreenshotHistoryKind) -> Bool {
        switch self {
        case .all: return true
        case .region: return kind == .region
        case .scrolling: return kind == .scrolling
        case .pinned: return kind == .pinned
        }
    }
}

public struct ScreenshotSettingsView: View {
    @ObservedObject private var configStore = ConfigStore.shared
    @ObservedObject private var historyStore = ScreenshotHistoryStore.shared
    private let module: ScreenshotModule

    @State private var selectedTab: ScreenshotSettingsTab = .history
    @State private var kindFilter: HistoryKindFilter = .all
    @State private var hasScreenPermission = ScreenCaptureEngine.hasScreenRecordingPermission
    @State private var hasAccessibilityPermission = AXIsProcessTrusted()
    @State private var feedbackMessage: String?
    @State private var showClearConfirmation = false

    public init(module: ScreenshotModule) {
        self.module = module
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Top bar with title, tab switcher & quick actions
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("截图与录屏")
                        .font(.title2.bold())
                    Text("区域截图、批注、贴图 Pin、OCR、长截图与录屏 / GIF。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Picker("", selection: $selectedTab) {
                    ForEach(ScreenshotSettingsTab.allCases, id: \.self) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 180)

                Button("立即截图") {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 180_000_000)
                        module.triggerCapture()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!configStore.config.screenshot.enabled)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    permissionStatusCard

                    if let msg = feedbackMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            Text(msg)
                                .font(.caption)
                            Spacer()
                            Button("关闭") {
                                feedbackMessage = nil
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.green.opacity(0.1))
                        )
                    }

                    if selectedTab == .history {
                        historyTabContent
                    } else {
                        generalTabContent
                    }
                }
                .padding(20)
            }
        }
        .onAppear {
            hasScreenPermission = ScreenCaptureEngine.hasScreenRecordingPermission
            hasAccessibilityPermission = AXIsProcessTrusted()
            historyStore.pruneIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            hasScreenPermission = ScreenCaptureEngine.hasScreenRecordingPermission
            hasAccessibilityPermission = AXIsProcessTrusted()
        }
        .alert("清空全部截图记录？", isPresented: $showClearConfirmation) {
            Button("取消", role: .cancel) {}
            Button("全部清空", role: .destructive) {
                historyStore.clearAll()
                showFeedback("已清空全部截图历史记录")
            }
        } message: {
            Text("这将删除历史记录列表及其缓存图片文件（不会删除您手动保存到桌面或下载目录的文件）。")
        }
    }

    // MARK: - Tab 1: History Gallery

    private var filteredHistoryItems: [ScreenshotHistoryItem] {
        historyStore.items.filter { kindFilter.matches($0.kind) }
    }

    private var historyTabContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Toolbar: Filter + Retention summary + Actions
            HStack(spacing: 10) {
                Picker("", selection: $kindFilter) {
                    ForEach(HistoryKindFilter.allCases, id: \.self) { filter in
                        Text(filter.rawValue).tag(filter)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 230)

                Text("共 \(historyStore.items.count) 张 · \(historyStore.totalDiskSizeText)")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    module.pinClipboardImage()
                } label: {
                    Label("剪贴板贴图", systemImage: "pin")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    NSWorkspace.shared.open(MacSaberConstants.screenshotsDirectory)
                } label: {
                    Label("历史目录", systemImage: "folder")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if !historyStore.items.isEmpty {
                    Button(role: .destructive) {
                        showClearConfirmation = true
                    } label: {
                        Label("清空", systemImage: "trash")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            // Active retention policy bar
            HStack(spacing: 10) {
                Image(systemName: "clock.arrow.circlepath")
                    .foregroundStyle(.secondary)
                    .font(.caption)
                let cfg = configStore.config.screenshot
                let countDesc = cfg.maxHistoryCount == 0 ? "不限数量" : "最多保留 \(cfg.maxHistoryCount) 张"
                let daysDesc = cfg.maxRetentionDays == 0 ? "永久保留" : "最多保留 \(cfg.maxRetentionDays) 天"
                Text(cfg.enableHistory ? "自动清理策略：\(countDesc) · \(daysDesc)（超出自动删除）" : "已关闭自动记录历史截图")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("调整策略") {
                    selectedTab = .general
                }
                .buttonStyle(.link)
                .font(.caption)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.75))
            )

            if filteredHistoryItems.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 36))
                        .foregroundStyle(.tertiary)
                    Text(historyStore.items.isEmpty ? "暂无截图记录" : "当前分类下暂无截图记录")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    Text("按下 \(configStore.config.screenshot.hotkey.displayString) 截图、贴图或长截图后，记录会自动保存在这里。")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, minHeight: 220)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor).opacity(0.5))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(Color.secondary.opacity(0.18), lineWidth: 1)
                        )
                )
            } else {
                let columns = [GridItem(.adaptive(minimum: 185, maximum: 240), spacing: 14)]
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(filteredHistoryItems) { item in
                        historyCard(item)
                    }
                }
            }
        }
    }

    private func historyCard(_ item: ScreenshotHistoryItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.black.opacity(0.08))
                    .frame(height: 122)

                if let thumb = historyStore.thumbnail(for: item) {
                    Image(nsImage: thumb)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: 122)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    Image(systemName: "photo")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: 122)
                }

                // Kind pill badge
                Text(item.kind.displayName)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule().fill(badgeColor(for: item.kind).opacity(0.88))
                    )
                    .padding(6)
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                NSWorkspace.shared.open(item.fileURL)
            }
            .help("双击使用预览打开")

            HStack {
                Text(item.dimensionText)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Text(item.sizeText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 4) {
                Text(formatTimestamp(item.createdAt))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Button {
                    copyHistoryItem(item)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("复制图片")

                Button {
                    pinHistoryItem(item)
                } label: {
                    Image(systemName: "pin.fill")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("贴图 Pin 到桌面")

                Button {
                    ocrHistoryItem(item)
                } label: {
                    Image(systemName: "text.viewfinder")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("OCR 识别文字")

                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([item.fileURL])
                } label: {
                    Image(systemName: "folder")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("在访达中显示")

                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        historyStore.delete(item)
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                        .foregroundStyle(.red.opacity(0.85))
                }
                .buttonStyle(.borderless)
                .help("删除此记录")
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.85))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
        )
    }

    private func badgeColor(for kind: ScreenshotHistoryKind) -> Color {
        switch kind {
        case .region: return .blue
        case .scrolling: return .purple
        case .pinned: return .orange
        }
    }

    private func formatTimestamp(_ date: Date) -> String {
        let cal = Calendar.current
        let df = DateFormatter()
        if cal.isDateInToday(date) {
            df.dateFormat = "今天 HH:mm"
        } else if cal.isDateInYesterday(date) {
            df.dateFormat = "昨天 HH:mm"
        } else {
            df.dateFormat = "MM-dd HH:mm"
        }
        return df.string(from: date)
    }

    private func copyHistoryItem(_ item: ScreenshotHistoryItem) {
        guard let cg = historyStore.loadCGImage(for: item) else { return }
        ScreenCaptureEngine.copyImageToPasteboard(
            cg,
            pointSize: NSSize(width: item.pointWidth, height: item.pointHeight)
        )
        showFeedback("已复制截图到剪贴板")
    }

    private func pinHistoryItem(_ item: ScreenshotHistoryItem) {
        guard let cg = historyStore.loadCGImage(for: item) else { return }
        PinnedWindowManager.shared.pin(
            cgImage: cg,
            pointSize: NSSize(width: item.pointWidth, height: item.pointHeight),
            originAppKit: nil
        )
    }

    private func ocrHistoryItem(_ item: ScreenshotHistoryItem) {
        guard let cg = historyStore.loadCGImage(for: item) else { return }
        showFeedback("正在识别图片中的文字...")
        Task { @MainActor in
            let text = await ScreenCaptureEngine.performOCR(on: cg)
            if text.isEmpty {
                showFeedback("未识别到文字")
            } else {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
                showFeedback("已复制 OCR 识别文字到剪贴板")
            }
        }
    }

    private func showFeedback(_ text: String) {
        feedbackMessage = text
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if feedbackMessage == text {
                feedbackMessage = nil
            }
        }
    }

    // MARK: - Tab 2: General & Retention Settings

    private var generalTabContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Shortcut & Behavior
            GroupBox("快捷键与截图交互") {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("启用截图与录屏模块", isOn: $configStore.config.screenshot.enabled)
                        .onChange(of: configStore.config.screenshot.enabled) { enabled in
                            if enabled { module.start() } else { module.stop() }
                        }

                    Divider()

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("全局截图快捷键")
                            Text("默认 ⌃⌘A，按下后即可框选、批注、贴图、长截图或录屏。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        HotkeyRecorderView(hotkey: $configStore.config.screenshot.hotkey)
                    }

                    Divider()

                    Toggle("自动识别并吸附窗口（悬停单击即选中窗口）", isOn: $configStore.config.screenshot.autoDetectWindows)
                    Toggle("选区时显示放大镜与色值（按 C 复制 HEX）", isOn: $configStore.config.screenshot.showMagnifier)
                    Toggle("保存图片时同时复制到剪贴板", isOn: $configStore.config.screenshot.copyToClipboardOnSave)
                    Toggle("截图完成播放提示音", isOn: $configStore.config.screenshot.playCaptureSound)
                }
                .padding(8)
            }

            // History Retention & Auto-Cleanup
            GroupBox("截图记录与自动清理") {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("自动记录截图历史（可在「截图记录」标签页回看、复制与贴图）", isOn: $configStore.config.screenshot.enableHistory)

                    Divider()

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("最大保存数量")
                            Text("超过设定数量时自动删除最早的截图记录（0 为不限制）。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        HStack(spacing: 8) {
                            Menu(configStore.config.screenshot.maxHistoryCount == 0
                                ? "不限制"
                                : "\(configStore.config.screenshot.maxHistoryCount) 张"
                            ) {
                                ForEach([20, 50, 100, 200, 500, 0], id: \.self) { count in
                                    Button(count == 0 ? "不限制" : "\(count) 张") {
                                        configStore.config.screenshot.maxHistoryCount = count
                                    }
                                }
                            }
                            .frame(width: 96)

                            Stepper(
                                "",
                                value: $configStore.config.screenshot.maxHistoryCount,
                                in: 0...1000,
                                step: 10
                            )
                            .labelsHidden()
                        }
                    }

                    Divider()

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("最大保存天数")
                            Text("超过设定天数的历史截图将自动过期删除（0 为永久保留）。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        HStack(spacing: 8) {
                            Menu(configStore.config.screenshot.maxRetentionDays == 0
                                ? "永久保留"
                                : "\(configStore.config.screenshot.maxRetentionDays) 天"
                            ) {
                                ForEach([3, 7, 15, 30, 90, 180, 0], id: \.self) { days in
                                    Button(days == 0 ? "永久保留" : "\(days) 天") {
                                        configStore.config.screenshot.maxRetentionDays = days
                                    }
                                }
                            }
                            .frame(width: 96)

                            Stepper(
                                "",
                                value: $configStore.config.screenshot.maxRetentionDays,
                                in: 0...365,
                                step: 1
                            )
                            .labelsHidden()
                        }
                    }

                    Divider()

                    HStack {
                        Text("当前已存 \(historyStore.items.count) 张历史截图，共占用 \(historyStore.totalDiskSizeText)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("立即清理过期") {
                            let removed = historyStore.pruneIfNeeded()
                            showFeedback(removed > 0 ? "已清理 \(removed) 条超出限制的截图记录" : "当前无超出限制的历史记录")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(8)
            }

            // Save Locations
            GroupBox("保存目录") {
                VStack(alignment: .leading, spacing: 12) {
                    directoryRow(
                        title: "截图手动保存目录",
                        path: configStore.config.screenshot.saveDirectory,
                        onChoose: { chooseDirectory { configStore.config.screenshot.saveDirectory = $0 } }
                    )

                    Divider()

                    directoryRow(
                        title: "录屏 / GIF 默认保存目录",
                        path: configStore.config.screenshot.recordingSaveDirectory,
                        onChoose: { chooseDirectory { configStore.config.screenshot.recordingSaveDirectory = $0 } }
                    )
                }
                .padding(8)
            }

            // Screen Recording Settings
            GroupBox("区域录屏设置") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("默认录屏格式")
                            Text("截图工具栏上还提供独立的「GIF」快捷按钮，可随时一键录动图。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("", selection: $configStore.config.screenshot.recordingFormat) {
                            ForEach(ScreenshotRecordingFormat.allCases, id: \.self) { fmt in
                                Text(fmt.displayName).tag(fmt)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 240)
                    }

                    Divider()

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("录制帧率")
                            Text("GIF 模式下会自动上限为 15 FPS 以控制体积。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("", selection: $configStore.config.screenshot.recordingFPS) {
                            Text("15 FPS").tag(15)
                            Text("30 FPS").tag(30)
                            Text("60 FPS").tag(60)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 210)
                    }

                    Divider()

                    Toggle("录屏时同时录制系统音频（MP4 / MOV）", isOn: $configStore.config.screenshot.recordSystemAudio)
                        .disabled(configStore.config.screenshot.recordingFormat == .gif)
                }
                .padding(8)
            }

            // Tips Card
            GroupBox("快捷操作提示") {
                VStack(alignment: .leading, spacing: 6) {
                    tipRow(key: "⌃⌘A", desc: "呼出截图选区；悬停窗口单击自动选中，拖动自由框选")
                    tipRow(key: "回车 / 双击", desc: "复制带批注的截图到剪贴板并自动归档至截图记录")
                    tipRow(key: "⌘P / 右上角图钉", desc: "将截图 Pin 贴图置顶到桌面；按住拖动，滚轮缩放，⌥+滚轮调透明度，双击关闭")
                    tipRow(key: "工具栏 卷轴图标", desc: "进入长截图模式，手动滚轮或自动滚屏无缝拼接")
                    tipRow(key: "工具栏 录屏 / GIF", desc: "直接录制选区为 MP4 / MOV 视频或 GIF 动图（默认保存到「下载」目录）")
                    tipRow(key: "⌘Z / ⌘⇧Z / Esc", desc: "撤销批注 / 重做 / 取消")
                }
                .padding(8)
            }
        }
    }

    private func directoryRow(title: String, path: String, onChoose: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                Text(path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Button("打开") {
                let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
                NSWorkspace.shared.open(url)
            }
            .buttonStyle(.link)

            Button("更改...") {
                onChoose()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private var permissionStatusCard: some View {
        let allGranted = hasScreenPermission && hasAccessibilityPermission
        return GroupBox("权限状态") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: hasScreenPermission ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(hasScreenPermission ? .green : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(hasScreenPermission ? "录屏与系统录音权限：已授权" : "录屏与系统录音权限：未授权")
                            .font(.callout.weight(.medium))
                        Text(
                            hasScreenPermission
                                ? "已具备区域截图、贴图、长截图与录屏所需的屏幕录制权限。"
                                : "需要「录屏与系统录音」权限才能截图和录屏，授权后如未立即生效可重启 Sabeeer。"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !hasScreenPermission {
                        Button("授权权限") {
                            ScreenCaptureEngine.requestScreenRecordingPermission(openSystemSettings: true)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }

                Divider()

                HStack(spacing: 10) {
                    Image(systemName: hasAccessibilityPermission ? "checkmark.circle.fill" : "info.circle.fill")
                        .foregroundStyle(hasAccessibilityPermission ? .green : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(hasAccessibilityPermission ? "辅助功能权限（长截图自动滚屏）：已授权" : "辅助功能权限（长截图自动滚屏）：未授权")
                            .font(.callout.weight(.medium))
                        Text(
                            hasAccessibilityPermission
                                ? "长截图支持自动滚动页面拼接。"
                                : "可选权限：未授权时仍可正常截图与手动滚轮拼接长截图。"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !hasAccessibilityPermission {
                        Button("授权权限") {
                            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                            _ = AXIsProcessTrustedWithOptions(opts)
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    Button("刷新状态") {
                        hasScreenPermission = ScreenCaptureEngine.hasScreenRecordingPermission
                        hasAccessibilityPermission = AXIsProcessTrusted()
                    }
                    .buttonStyle(.link)
                    .controlSize(.small)
                }
            }
            .padding(6)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(allGranted ? Color.clear : Color.orange.opacity(0.3), lineWidth: 1)
        )
    }

    private func tipRow(key: String, desc: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(key)
                .font(.caption.monospaced().weight(.semibold))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.14)))
                .frame(minWidth: 112, alignment: .leading)
            Text(desc)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func chooseDirectory(onSelected: @escaping (String) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择保存目录"
        if panel.runModal() == .OK, let url = panel.url {
            onSelected(url.path)
        }
    }
}
