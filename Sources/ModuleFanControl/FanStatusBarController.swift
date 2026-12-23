import AppKit
import Combine
import MacSaberCore
import MacSaberShared
import SwiftUI

@MainActor
public final class FanStatusBarController: NSObject, NSPopoverDelegate {
    private let controller: FanControlController
    public var onOpenSettings: (() -> Void)?
    public var onMenuStateChanged: (() -> Void)?

    private struct DisplayKey: Equatable {
        let hasFan: Bool
        let rpmText: String
        let tempText: String
        let tempColorBucket: Int
        let style: FanMenuBarDisplayStyle
        let colored: Bool
    }

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var cancellables: Set<AnyCancellable> = []
    private var isStarted = false
    private var lastDisplayKey: DisplayKey?
    private var lastToolTip: String?

    private static let autosaveName = "com.ming.sabeeer.fan.statusitem"

    public init(controller: FanControlController) {
        self.controller = controller
        super.init()
    }

    public func start() {
        guard !isStarted, ConfigStore.shared.config.fanControl.enabled else { return }
        isStarted = true

        ConfigStore.shared.$config
            .map(\.fanControl)
            .removeDuplicates()
            .sink { [weak self] newCfg in
                self?.syncStatusItem(configOverride: newCfg)
            }
            .store(in: &cancellables)

        controller.$snapshot
            .removeDuplicates()
            .sink { [weak self] newSnap in
                self?.syncStatusItem(snapshotOverride: newSnap)
            }
            .store(in: &cancellables)

        syncStatusItem()
    }

    public func stop() {
        guard isStarted else { return }
        isStarted = false
        cancellables.removeAll()
        closePopover()
        removeStatusItem()
    }

    public func syncStatusItem(
        configOverride: FanControlConfig? = nil,
        snapshotOverride: FanTelemetrySnapshot? = nil
    ) {
        guard isStarted else { return }
        let cfg = configOverride ?? ConfigStore.shared.config.fanControl
        let snap = snapshotOverride ?? controller.snapshot
        let shouldShow = cfg.enabled && cfg.showInMenuBar

        if shouldShow {
            if statusItem == nil {
                createStatusItem()
            }
            updateStatusItemAppearance(cfg: cfg, snap: snap)
        } else {
            closePopover()
            removeStatusItem()
        }
    }

    private func createStatusItem() {
        let prefKey = "NSStatusItem Preferred Position \(Self.autosaveName)"
        if UserDefaults.standard.object(forKey: prefKey) == nil {
            UserDefaults.standard.set(175.0, forKey: prefKey)
        }
        let savedPos = UserDefaults.standard.object(forKey: prefKey)

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = Self.autosaveName
        if let savedPos {
            UserDefaults.standard.set(savedPos, forKey: prefKey)
        }
        if let button = item.button {
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityLabel("Sabeeer 风扇与温控")
        }
        statusItem = item
    }

    private func removeStatusItem() {
        if let item = statusItem {
            let prefKey = "NSStatusItem Preferred Position \(Self.autosaveName)"
            let savedPos = UserDefaults.standard.object(forKey: prefKey)
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
            lastDisplayKey = nil
            lastToolTip = nil
            if let savedPos {
                UserDefaults.standard.set(savedPos, forKey: prefKey)
            }
        }
    }

    private func updateStatusItemAppearance(cfg: FanControlConfig, snap: FanTelemetrySnapshot) {
        guard let button = statusItem?.button else { return }

        let fan = Self.selectedFan(in: snap, config: cfg)
        let sensor = Self.selectedSensor(in: snap, config: cfg)
        let rpmStr = fan.map { "\($0.roundedRPM)rpm" } ?? "--rpm"
        let tempStr = sensor.map { cfg.temperatureUnit.format($0.celsius) } ?? "--\(cfg.temperatureUnit.symbol)"
        let tempCelsius = sensor?.celsius ?? 45.0
        let displayKey = DisplayKey(
            hasFan: fan != nil,
            rpmText: rpmStr,
            tempText: tempStr,
            tempColorBucket: cfg.coloredMenuBarIcon ? Self.temperatureColorBucket(tempCelsius) : 0,
            style: cfg.menuBarStyle,
            colored: cfg.coloredMenuBarIcon
        )

        if displayKey != lastDisplayKey {
            lastDisplayKey = displayKey
            let image = Self.renderStatusBarImage(snapshot: snap, config: cfg)
            button.image = image
            button.title = ""
        }

        var parts: [String] = []
        if let fan {
            parts.append("\(fan.name) \(fan.rpmText)")
        }
        if let sensor {
            parts.append("\(sensor.name) \(cfg.temperatureUnit.format(sensor.celsius))")
        }
        parts.append("预设：\(controller.activePresetDisplayName)")
        let tip = parts.joined(separator: " · ") + "（左键展开面板，右键快速切换预设）"
        if tip != lastToolTip {
            lastToolTip = tip
            button.toolTip = tip
        }
    }

    /// Buckets temperature by the actual color thresholds used by `FanColorPalette.temperatureNSColor`
    /// (55/70/85) plus the 75°C icon-only threshold, so boundary crossings always re-render.
    private static func temperatureColorBucket(_ celsius: Double) -> Int {
        if celsius >= 85 { return 4 }
        if celsius >= 75 { return 3 }
        if celsius >= 70 { return 2 }
        if celsius >= 55 { return 1 }
        return 0
    }

    @objc private func handleStatusItemClick(_ sender: NSButton) {
        if let event = NSApp.currentEvent, event.type == .rightMouseUp {
            closePopover()
            showContextMenu(from: sender)
            return
        }
        togglePopover(from: sender)
    }

    public func togglePopover(from button: NSButton? = nil) {
        guard isStarted, ConfigStore.shared.config.fanControl.enabled else { return }
        if let pop = popover, pop.isShown {
            pop.performClose(nil)
            return
        }
        guard let anchor = button ?? statusItem?.button else { return }

        controller.pollOnce(forceApply: false)
        let contentView = FanPopoverView(
            controller: controller,
            onOpenSettings: { [weak self] in
                self?.closePopover()
                self?.onOpenSettings?()
            },
            onHideMenuBar: { [weak self] in
                self?.closePopover()
                ConfigStore.shared.config.fanControl.showInMenuBar = false
                self?.onMenuStateChanged?()
            }
        )

        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.delegate = self
        pop.contentViewController = NSHostingController(rootView: contentView.sabeeerDisableFocusRing())
        popover = pop

        pop.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        pop.contentViewController?.view.window?.makeKey()
        pop.sabeeerClearInitialFocus()
    }

    public func closePopover() {
        popover?.performClose(nil)
        popover = nil
    }

    public func popoverDidShow(_ notification: Notification) {
        popover?.sabeeerClearInitialFocus()
    }

    public func popoverDidClose(_ notification: Notification) {
        popover = nil
    }

    // MARK: - Right-Click Context Menu

    private func showContextMenu(from button: NSButton) {
        let cfg = ConfigStore.shared.config.fanControl
        let snap = controller.snapshot
        let menu = NSMenu()

        var headerParts: [String] = []
        if let fan = Self.selectedFan(in: snap, config: cfg) {
            headerParts.append(fan.rpmText)
        }
        if let sensor = Self.selectedSensor(in: snap, config: cfg) {
            headerParts.append(cfg.temperatureUnit.format(sensor.celsius))
        }
        let headerTitle = headerParts.isEmpty ? "风扇与温控" : headerParts.joined(separator: " · ")
        let headerItem = NSMenuItem(title: headerTitle, action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        menu.addItem(headerItem)
        menu.addItem(.separator())

        let autoItem = NSMenuItem(title: "自动（系统控制）", action: #selector(menuSelectAuto), keyEquivalent: "")
        autoItem.target = self
        autoItem.state = cfg.activePresetID == FanPreset.builtinAutoID ? .on : .off
        menu.addItem(autoItem)

        let fullItem = NSMenuItem(title: "全速散热", action: #selector(menuSelectFullBlast), keyEquivalent: "")
        fullItem.target = self
        fullItem.state = cfg.activePresetID == FanPreset.builtinFullBlastID ? .on : .off
        menu.addItem(fullItem)

        if !cfg.presets.isEmpty {
            menu.addItem(.separator())
            for preset in cfg.presets {
                let item = NSMenuItem(title: preset.name, action: #selector(menuSelectCustomPreset(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = preset.id
                item.state = cfg.activePresetID == preset.id.uuidString ? .on : .off
                menu.addItem(item)
            }
        }

        menu.addItem(.separator())

        let hideItem = NSMenuItem(title: "隐藏菜单栏转速/温度显示", action: #selector(menuHideFromMenuBar), keyEquivalent: "")
        hideItem.target = self
        menu.addItem(hideItem)

        let settingsItem = NSMenuItem(title: "风扇与温控设置...", action: #selector(menuOpenSettings), keyEquivalent: "")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    @objc private func menuSelectAuto() {
        controller.applyAutoPreset()
        onMenuStateChanged?()
    }

    @objc private func menuSelectFullBlast() {
        controller.applyFullBlastPreset()
        onMenuStateChanged?()
    }

    @objc private func menuSelectCustomPreset(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let preset = ConfigStore.shared.config.fanControl.presets.first(where: { $0.id == id })
        else { return }
        controller.applyPreset(preset)
        onMenuStateChanged?()
    }

    @objc private func menuHideFromMenuBar() {
        ConfigStore.shared.config.fanControl.showInMenuBar = false
        onMenuStateChanged?()
    }

    @objc private func menuOpenSettings() {
        onOpenSettings?()
    }

    // MARK: - Selection Helpers

    public static func selectedFan(in snapshot: FanTelemetrySnapshot, config: FanControlConfig) -> FanHardwareInfo? {
        if let exact = snapshot.fans.first(where: { $0.index == config.menuBarFanIndex }) {
            return exact
        }
        return snapshot.fans.first
    }

    public static func selectedSensor(in snapshot: FanTelemetrySnapshot, config: FanControlConfig) -> ThermalSensorInfo? {
        if let exact = snapshot.sensor(for: config.menuBarSensorID) {
            return exact
        }
        return snapshot.sensor(for: FanRuleConfig.defaultSensorID) ?? snapshot.sensors.first
    }

    // MARK: - Crisp Retina Menu Bar Renderer

    public static func renderStatusBarImage(
        snapshot: FanTelemetrySnapshot,
        config: FanControlConfig
    ) -> NSImage {
        let fan = selectedFan(in: snapshot, config: config)
        let sensor = selectedSensor(in: snapshot, config: config)
        let rpmStr = fan.map { "\($0.roundedRPM)rpm" } ?? "--rpm"
        let tempStr = sensor.map { config.temperatureUnit.format($0.celsius) } ?? "--\(config.temperatureUnit.symbol)"
        let tempCelsius = sensor?.celsius ?? 45.0
        let colored = config.coloredMenuBarIcon

        let tempColor: NSColor = colored
            ? FanColorPalette.temperatureNSColor(celsius: tempCelsius)
            : .labelColor
        let iconColor: NSColor = colored && tempCelsius >= 75
            ? FanColorPalette.temperatureNSColor(celsius: tempCelsius)
            : .labelColor

        let font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        let fanSymbol = makeFanSymbol(pointSize: 12.5, color: iconColor, colored: colored)

        switch config.menuBarStyle {
        case .iconOnly:
            let size = NSSize(width: 22, height: 22)
            let img = NSImage(size: size, flipped: false) { _ in
                drawSymbolCentered(fanSymbol, in: NSRect(x: 3.5, y: 3.5, width: 15, height: 15))
                return true
            }
            img.isTemplate = !colored
            return img

        case .rpmAndTemp:
            // Classic Macs Fan Control style: "1313rpm / 56°C"
            let attrStr = NSMutableAttributedString()
            if fan != nil {
                attrStr.append(NSAttributedString(string: rpmStr, attributes: [.font: font, .foregroundColor: NSColor.labelColor]))
                attrStr.append(NSAttributedString(string: " / ", attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor]))
            }
            attrStr.append(NSAttributedString(string: tempStr, attributes: [.font: font, .foregroundColor: tempColor]))
            return renderSingleLine(symbol: nil, iconColor: iconColor, text: attrStr, colored: colored)

        case .iconRPMAndTemp:
            let attrStr = NSMutableAttributedString()
            if fan != nil {
                attrStr.append(NSAttributedString(string: rpmStr, attributes: [.font: font, .foregroundColor: NSColor.labelColor]))
                attrStr.append(NSAttributedString(string: " · ", attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor]))
            }
            attrStr.append(NSAttributedString(string: tempStr, attributes: [.font: font, .foregroundColor: tempColor]))
            return renderSingleLine(symbol: fanSymbol, iconColor: iconColor, text: attrStr, colored: colored)

        case .iconAndRPM:
            let attrStr = NSAttributedString(
                string: fan != nil ? rpmStr : tempStr,
                attributes: [.font: font, .foregroundColor: NSColor.labelColor]
            )
            return renderSingleLine(symbol: fanSymbol, iconColor: iconColor, text: attrStr, colored: colored)

        case .iconAndTemp:
            let attrStr = NSAttributedString(
                string: tempStr,
                attributes: [.font: font, .foregroundColor: tempColor]
            )
            return renderSingleLine(symbol: fanSymbol, iconColor: iconColor, text: attrStr, colored: colored)

        case .stackedRPMAndTemp:
            let topFont = NSFont.monospacedDigitSystemFont(ofSize: 9.0, weight: .semibold)
            let botFont = NSFont.monospacedDigitSystemFont(ofSize: 9.0, weight: .semibold)
            let topText = (fan != nil ? rpmStr : "无风扇") as NSString
            let botText = tempStr as NSString
            let topAttrs: [NSAttributedString.Key: Any] = [.font: topFont, .foregroundColor: NSColor.labelColor]
            let botAttrs: [NSAttributedString.Key: Any] = [.font: botFont, .foregroundColor: tempColor]
            let topSize = topText.size(withAttributes: topAttrs)
            let botSize = botText.size(withAttributes: botAttrs)
            let textW = max(topSize.width, botSize.width)
            let iconW: CGFloat = 14
            let gap: CGFloat = 4
            let totalW = ceil(2 + iconW + gap + textW + 2)
            let totalH: CGFloat = 22

            let img = NSImage(size: NSSize(width: totalW, height: totalH), flipped: false) { rect in
                drawSymbolCentered(fanSymbol, in: NSRect(x: 2, y: (rect.height - iconW) / 2, width: iconW, height: iconW))
                let textX = 2 + iconW + gap
                topText.draw(at: NSPoint(x: textX, y: rect.midY - 0.5), withAttributes: topAttrs)
                botText.draw(at: NSPoint(x: textX, y: 1.0), withAttributes: botAttrs)
                return true
            }
            img.isTemplate = !colored
            return img
        }
    }

    private static func renderSingleLine(
        symbol: NSImage?,
        iconColor: NSColor,
        text: NSAttributedString,
        colored: Bool
    ) -> NSImage {
        let textSize = text.size()
        let iconW: CGFloat = symbol != nil ? 14 : 0
        let gap: CGFloat = symbol != nil ? 4 : 0
        let totalW = ceil(2 + iconW + gap + textSize.width + 2)
        let totalH: CGFloat = 22

        let img = NSImage(size: NSSize(width: totalW, height: totalH), flipped: false) { rect in
            var x: CGFloat = 2
            if let sym = symbol {
                drawSymbolCentered(sym, in: NSRect(x: x, y: (rect.height - 14) / 2, width: 14, height: 14))
                x += iconW + gap
            }
            text.draw(at: NSPoint(x: x, y: (rect.height - textSize.height) / 2 - 0.4))
            return true
        }
        img.isTemplate = !colored
        return img
    }

    private static func makeFanSymbol(pointSize: CGFloat, color: NSColor, colored: Bool) -> NSImage? {
        guard let base = NSImage(systemSymbolName: "fanblades.fill", accessibilityDescription: "Fan") else {
            return nil
        }
        var cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
        if colored {
            cfg = cfg.applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        }
        let configured = base.withSymbolConfiguration(cfg) ?? base
        configured.isTemplate = !colored
        return configured
    }

    private static func drawSymbolCentered(_ symbol: NSImage?, in rect: NSRect) {
        guard let symbol else { return }
        let symSize = symbol.size
        guard symSize.width > 0 && symSize.height > 0 else {
            symbol.draw(in: rect)
            return
        }
        let scale = min(rect.width / symSize.width, rect.height / symSize.height)
        let drawW = symSize.width * scale
        let drawH = symSize.height * scale
        let drawRect = NSRect(
            x: rect.midX - drawW / 2,
            y: rect.midY - drawH / 2,
            width: drawW,
            height: drawH
        )
        symbol.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
    }
}

// MARK: - Menu Bar Popover View

struct FanPopoverView: View {
    @ObservedObject private var configStore = ConfigStore.shared
    @ObservedObject var controller: FanControlController
    let onOpenSettings: () -> Void
    let onHideMenuBar: () -> Void

    private var cfg: FanControlConfig { configStore.config.fanControl }
    private var snap: FanTelemetrySnapshot { controller.snapshot }
    private var unit: FanTemperatureUnit { cfg.temperatureUnit }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "fanblades.fill")
                        .foregroundStyle(Color.accentColor)
                    Text("风扇与温控")
                        .font(.headline)
                }
                Spacer()
                Text(controller.activePresetDisplayName)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule()
                            .fill(cfg.activePresetID == FanPreset.builtinAutoID ? Color.green.opacity(0.16) : Color.accentColor.opacity(0.16))
                    )
                    .foregroundStyle(cfg.activePresetID == FanPreset.builtinAutoID ? .green : Color.accentColor)
            }

            // Quick preset buttons
            VStack(alignment: .leading, spacing: 6) {
                Text("快捷预设")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 6)], spacing: 6) {
                    presetChip(
                        title: "自动",
                        icon: "sparkles",
                        isActive: cfg.activePresetID == FanPreset.builtinAutoID
                    ) {
                        controller.applyAutoPreset()
                    }

                    presetChip(
                        title: "全速散热",
                        icon: "wind",
                        isActive: cfg.activePresetID == FanPreset.builtinFullBlastID
                    ) {
                        controller.applyFullBlastPreset()
                    }

                    ForEach(cfg.presets) { preset in
                        presetChip(
                            title: preset.name,
                            icon: "slider.horizontal.3",
                            isActive: cfg.activePresetID == preset.id.uuidString
                        ) {
                            controller.applyPreset(preset)
                        }
                    }
                }
            }

            if !controller.canWriteFanControl && !snap.fans.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text(controller.helperNeedsUpgrade ? "需升级 SMC 插件以控制转速" : "只读模式 · 安装 SMC 插件后可调速")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(controller.helperNeedsUpgrade ? "升级" : "安装") {
                        onOpenSettings()
                    }
                    .buttonStyle(.link)
                    .font(.caption2)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.orange.opacity(0.10)))
            }

            Divider()

            // Fans live telemetry
            if snap.fans.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "leaf.fill")
                        .foregroundStyle(.green)
                    Text("无硬件风扇（静音被动散热机型）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(snap.fans) { fan in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(fan.name)
                                    .font(.callout.weight(.medium))
                                Spacer()
                                Text(fan.rpmText)
                                    .font(.callout.bold().monospacedDigit())
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(Color.secondary.opacity(0.16))
                                    Capsule()
                                        .fill(FanColorPalette.speedColor(ratio: fan.speedRatio))
                                        .frame(width: max(6, geo.size.width * fan.speedRatio))
                                }
                            }
                            .frame(height: 5)
                            HStack {
                                Text(controller.ruleSummaryText(for: fan))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer()
                                Text("\(fan.roundedMinRPM)–\(fan.roundedMaxRPM)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            }

            // Core summary temperatures
            if !snap.summarySensors.isEmpty {
                Divider()
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                    ForEach(snap.summarySensors.prefix(6)) { sensor in
                        HStack(spacing: 6) {
                            Image(systemName: sensor.category.symbolName)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(shortSummaryTitle(sensor))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer()
                            Text(unit.format(sensor.celsius))
                                .font(.caption.bold().monospacedDigit())
                                .foregroundStyle(FanColorPalette.temperatureColor(celsius: sensor.celsius))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.secondary.opacity(0.08))
                        )
                    }
                }
            }

            Divider()

            HStack {
                Button("隐藏菜单栏") {
                    onHideMenuBar()
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.secondary)

                Spacer()

                Button("风扇与温控设置...") {
                    onOpenSettings()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 310)
    }

    private func presetChip(title: String, icon: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10))
                Text(title)
                    .font(.caption)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isActive ? Color.accentColor : Color.secondary.opacity(0.12))
            )
            .foregroundStyle(isActive ? .white : .primary)
        }
        .buttonStyle(.plain)
    }

    private func shortSummaryTitle(_ sensor: ThermalSensorInfo) -> String {
        switch sensor.id {
        case "virtual:cpu_avg": return "CPU 平均"
        case "virtual:cpu_max": return "CPU 峰值"
        case "virtual:gpu_avg": return "GPU 平均"
        case "virtual:ssd_max": return "SSD 硬盘"
        case "virtual:soc_avg": return "SoC 平均"
        case "virtual:battery": return "内置电池"
        default: return sensor.name
        }
    }
}
