import AppKit
import Combine
import MacSaberCore
import MacSaberShared
import SwiftUI

@MainActor
public final class BatteryStatusBarController: NSObject, NSPopoverDelegate {
    private let controller: BatteryChargeController
    public var onOpenSettings: (() -> Void)?
    public var onMenuStateChanged: (() -> Void)?

    private struct StatusBarRenderKey: Equatable {
        let percentage: Int
        let isCharging: Bool
        let mode: BatteryControlMode
        let style: BatteryMenuBarStyle
        let colored: Bool
        let powerWattsRounded: Int?

        init(cfg: BatteryConfig, snap: BatterySnapshot, mode: BatteryControlMode) {
            self.percentage = min(max(snap.percentage, 0), 100)
            self.isCharging = snap.isCharging
            self.mode = mode
            self.style = cfg.menuBarStyle
            self.colored = cfg.coloredMenuBarIcon
            if cfg.menuBarStyle == .batteryAndPower && abs(snap.chargingPowerWatts) >= 0.1 {
                self.powerWattsRounded = Int(abs(snap.chargingPowerWatts).rounded())
            } else {
                self.powerWattsRounded = nil
            }
        }
    }

    private var statusItem: NSStatusItem?
    private var lastRenderKey: StatusBarRenderKey?
    private var popover: NSPopover?
    private let outsideClickMonitor = PopoverOutsideClickMonitor()
    private var cancellables: Set<AnyCancellable> = []
    private var isStarted = false

    public init(controller: BatteryChargeController) {
        self.controller = controller
        super.init()
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        // React to config changes (showInMenuBar, coloredMenuBarIcon, menuBarStyle, enabled)
        ConfigStore.shared.$config
            .map(\.battery)
            .removeDuplicates()
            .sink { [weak self] newCfg in
                self?.syncStatusItem(configOverride: newCfg)
            }
            .store(in: &cancellables)

        // React to live telemetry & mode changes
        controller.$snapshot
            .removeDuplicates()
            .sink { [weak self] newSnap in
                self?.syncStatusItem(snapshotOverride: newSnap)
            }
            .store(in: &cancellables)

        controller.$activeMode
            .removeDuplicates()
            .sink { [weak self] newMode in
                self?.syncStatusItem(modeOverride: newMode)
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
        configOverride: BatteryConfig? = nil,
        snapshotOverride: BatterySnapshot? = nil,
        modeOverride: BatteryControlMode? = nil
    ) {
        guard isStarted else { return }
        let cfg = configOverride ?? ConfigStore.shared.config.battery
        let snap = snapshotOverride ?? controller.snapshot
        let mode = modeOverride ?? controller.activeMode
        let shouldShow = cfg.enabled && cfg.showInMenuBar && snap.hasBattery

        if shouldShow {
            if statusItem == nil {
                createStatusItem()
            }
            updateStatusItemAppearance(cfg: cfg, snap: snap, mode: mode)
        } else {
            closePopover()
            removeStatusItem()
        }
    }

    private func createStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "com.ming.sabeeer.battery.statusitem"
        if let button = item.button {
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityLabel("Sabeeer 电池电量与充电控制")
        }
        statusItem = item
        lastRenderKey = nil
    }

    private func removeStatusItem() {
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
        lastRenderKey = nil
    }

    private func updateStatusItemAppearance(cfg: BatteryConfig, snap: BatterySnapshot, mode: BatteryControlMode) {
        guard let button = statusItem?.button else { return }

        let renderKey = StatusBarRenderKey(cfg: cfg, snap: snap, mode: mode)
        guard renderKey != lastRenderKey else { return }
        lastRenderKey = renderKey

        let image = Self.renderStatusBarImage(
            snapshot: snap,
            style: cfg.menuBarStyle,
            colored: cfg.coloredMenuBarIcon,
            mode: mode
        )
        button.image = image
        button.title = ""
        button.toolTip = nil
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
        if let pop = popover, pop.isShown {
            pop.performClose(nil)
            return
        }
        guard let anchor = button ?? statusItem?.button else { return }

        controller.refreshSnapshot()
        controller.appEnergyMonitor.setPopoverVisible(true)
        let contentView = BatteryPopoverView(
            controller: controller,
            onOpenSettings: { [weak self] in
                self?.closePopover()
                self?.onOpenSettings?()
            },
            onMenuStateChanged: { [weak self] in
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
        outsideClickMonitor.start(popover: pop, anchorView: anchor) { [weak self] in
            self?.closePopover()
        }
    }

    public func closePopover() {
        outsideClickMonitor.stop()
        controller.appEnergyMonitor.setPopoverVisible(false)
        popover?.performClose(nil)
        popover = nil
    }

    public func popoverDidShow(_ notification: Notification) {
        popover?.sabeeerClearInitialFocus()
    }

    public func popoverDidClose(_ notification: Notification) {
        outsideClickMonitor.stop()
        controller.appEnergyMonitor.setPopoverVisible(false)
        popover = nil
    }

    // MARK: - Right-Click Context Menu

    private func showContextMenu(from button: NSButton) {
        let cfg = ConfigStore.shared.config.battery
        let menu = NSMenu()

        let infoItem = NSMenuItem(
            title: "当前电量 \(controller.snapshot.percentageText) · \(controller.activeMode.displayTitle)",
            action: nil,
            keyEquivalent: ""
        )
        infoItem.isEnabled = false
        menu.addItem(infoItem)
        menu.addItem(.separator())

        let effective = controller.effectiveUpperLimit
        let limitSuffix = (controller.isUsingNativeMCLOnlyForLimit && effective != cfg.upperLimit)
            ? "实际 \(effective)%（原生档位）"
            : "上限 \(effective)%"
        let toggleControl = NSMenuItem(
            title: "开启充电限制（\(limitSuffix)）",
            action: #selector(menuToggleChargingControl),
            keyEquivalent: ""
        )
        toggleControl.target = self
        toggleControl.state = cfg.chargingControlEnabled ? .on : .off
        menu.addItem(toggleControl)

        if cfg.chargingControlEnabled && controller.snapshot.isExternalConnected {
            let topUpTitle = controller.isToppingUp ? "取消临时充满至 100%" : "临时充满至 100%"
            let topUpItem = NSMenuItem(title: topUpTitle, action: #selector(menuToggleTopUp), keyEquivalent: "")
            topUpItem.target = self
            menu.addItem(topUpItem)
        }

        menu.addItem(.separator())

        let hideMenuBar = NSMenuItem(
            title: "关闭菜单栏电量显示",
            action: #selector(menuHideFromMenuBar),
            keyEquivalent: ""
        )
        hideMenuBar.target = self
        menu.addItem(hideMenuBar)

        let settingsItem = NSMenuItem(
            title: "电池与充电设置...",
            action: #selector(menuOpenSettings),
            keyEquivalent: ""
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    @objc private func menuToggleChargingControl() {
        let next = !ConfigStore.shared.config.battery.chargingControlEnabled
        controller.setChargingControlEnabled(next) { [weak self] in
            self?.onMenuStateChanged?()
        }
    }

    @objc private func menuToggleTopUp() {
        controller.toggleTopUpToFull()
        onMenuStateChanged?()
    }

    @objc private func menuHideFromMenuBar() {
        ConfigStore.shared.config.battery.showInMenuBar = false
        onMenuStateChanged?()
    }

    @objc private func menuOpenSettings() {
        onOpenSettings?()
    }

    // MARK: - Crisp Retina Menu Bar Icon Renderer

    public static func renderStatusBarImage(
        snapshot: BatterySnapshot,
        style: BatteryMenuBarStyle,
        colored: Bool,
        mode: BatteryControlMode
    ) -> NSImage {
        let pct = min(max(snapshot.percentage, 0), 100)
        let isCharging = snapshot.isCharging
        let isHolding = mode == .holdingAtLimit || mode == .sailingWait
        let isThermal = mode == .thermalPaused

        switch style {
        case .battery:
            return renderBatteryInsidePercentImage(
                percentage: pct,
                isCharging: isCharging,
                isHolding: isHolding,
                isThermal: isThermal,
                colored: colored
            )

        case .batteryAndPercentage:
            return renderBatteryWithTextImage(
                percentage: pct,
                trailingText: "\(pct)%",
                isCharging: isCharging,
                isHolding: isHolding,
                isThermal: isThermal,
                colored: colored
            )

        case .percentageOnly:
            return renderPercentageOnlyImage(
                percentage: pct,
                isCharging: isCharging,
                isHolding: isHolding,
                isThermal: isThermal,
                colored: colored
            )

        case .batteryAndPower:
            let powerStr: String
            if abs(snapshot.chargingPowerWatts) < 0.1 {
                powerStr = "\(pct)%"
            } else {
                powerStr = String(format: "%d%% %.0fW", pct, abs(snapshot.chargingPowerWatts))
            }
            return renderBatteryWithTextImage(
                percentage: pct,
                trailingText: powerStr,
                isCharging: isCharging,
                isHolding: isHolding,
                isThermal: isThermal,
                colored: colored
            )
        }
    }

    private static func accentFillColor(
        percentage: Int,
        isCharging: Bool,
        isHolding: Bool,
        isThermal: Bool,
        colored: Bool
    ) -> NSColor {
        guard colored else { return .labelColor }
        if isThermal { return .systemOrange }
        if percentage <= 15 { return .systemRed }
        if percentage <= 25 { return .systemOrange }
        if isCharging { return NSColor(calibratedRed: 0.18, green: 0.78, blue: 0.34, alpha: 1.0) }
        if isHolding { return NSColor(calibratedRed: 0.15, green: 0.72, blue: 0.42, alpha: 1.0) }
        if percentage <= 45 { return NSColor(calibratedRed: 0.95, green: 0.74, blue: 0.12, alpha: 1.0) }
        return NSColor(calibratedRed: 0.20, green: 0.78, blue: 0.35, alpha: 1.0)
    }

    /// Style 1 (`电池`): Rounded battery silhouette with proportional fill and crisp percentage inside
    private static func renderBatteryInsidePercentImage(
        percentage: Int,
        isCharging: Bool,
        isHolding: Bool,
        isThermal: Bool,
        colored: Bool
    ) -> NSImage {
        let bodyWidth: CGFloat = 29
        let bodyHeight: CGFloat = 14
        let capWidth: CGFloat = 2.0
        let totalWidth: CGFloat = bodyWidth + capWidth + 4 + (isCharging ? 7 : 0)
        let totalHeight: CGFloat = 22

        let image = NSImage(size: NSSize(width: totalWidth, height: totalHeight), flipped: false) { rect in
            let bodyX: CGFloat = 1.5
            let bodyY: CGFloat = (rect.height - bodyHeight) / 2.0
            let bodyRect = NSRect(x: bodyX, y: bodyY, width: bodyWidth, height: bodyHeight)

            let strokeColor: NSColor = colored
                ? (isHolding ? NSColor.systemBlue.withAlphaComponent(0.75) : NSColor.labelColor.withAlphaComponent(0.72))
                : NSColor.labelColor
            let fillColor = accentFillColor(
                percentage: percentage,
                isCharging: isCharging,
                isHolding: isHolding,
                isThermal: isThermal,
                colored: colored
            )

            // Outer battery frame
            let outerPath = NSBezierPath(roundedRect: bodyRect, xRadius: 3.4, yRadius: 3.4)
            outerPath.lineWidth = 1.15
            strokeColor.setStroke()
            outerPath.stroke()

            // Right positive terminal cap
            let capRect = NSRect(x: bodyRect.maxX + 1.0, y: rect.midY - 2.3, width: capWidth, height: 4.6)
            let capPath = NSBezierPath(roundedRect: capRect, xRadius: 0.9, yRadius: 0.9)
            strokeColor.setFill()
            capPath.fill()

            // Inner charge fill
            let inset: CGFloat = 1.7
            let innerMaxWidth = bodyRect.width - inset * 2
            let fillWidth = max(2.5, innerMaxWidth * (CGFloat(percentage) / 100.0))
            let fillRect = NSRect(
                x: bodyRect.minX + inset,
                y: bodyRect.minY + inset,
                width: fillWidth,
                height: bodyRect.height - inset * 2
            )
            let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: 2.0, yRadius: 2.0)
            if colored {
                fillColor.setFill()
            } else {
                NSColor.labelColor.withAlphaComponent(0.28).setFill()
            }
            fillPath.fill()

            // Crisp centered percentage text inside battery
            let text = "\(percentage)" as NSString
            let fontSize: CGFloat = percentage >= 100 ? 8.5 : 9.5
            let textColor: NSColor = colored
                ? (percentage >= 45 ? NSColor.white : NSColor.labelColor)
                : NSColor.labelColor
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .bold),
                .foregroundColor: textColor,
            ]
            let textSize = text.size(withAttributes: attrs)
            let textPoint = NSPoint(
                x: bodyRect.midX - textSize.width / 2.0,
                y: bodyRect.midY - textSize.height / 2.0 + 0.3
            )
            text.draw(at: textPoint, withAttributes: attrs)

            // Small lightning indicator to the right when actively charging
            if isCharging {
                drawMiniBolt(
                    at: NSPoint(x: capRect.maxX + 4.0, y: rect.midY),
                    color: colored ? NSColor.systemGreen : NSColor.labelColor
                )
            }

            return true
        }
        image.isTemplate = !colored
        return image
    }

    /// Style 2 & 4 (`电池 + 百分比` / `电池 + 功率`): Compact icon + tabular text
    private static func renderBatteryWithTextImage(
        percentage: Int,
        trailingText: String,
        isCharging: Bool,
        isHolding: Bool,
        isThermal: Bool,
        colored: Bool
    ) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12.0, weight: .medium)
        let textAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.labelColor,
        ]
        let nsText = trailingText as NSString
        let textSize = nsText.size(withAttributes: textAttrs)

        let bodyWidth: CGFloat = 21
        let bodyHeight: CGFloat = 11.5
        let capWidth: CGFloat = 1.6
        let gap: CGFloat = 5
        let totalWidth = ceil(2 + bodyWidth + 1 + capWidth + gap + textSize.width + 2)
        let totalHeight: CGFloat = 22

        let image = NSImage(size: NSSize(width: totalWidth, height: totalHeight), flipped: false) { rect in
            let bodyRect = NSRect(x: 1.5, y: (rect.height - bodyHeight) / 2.0, width: bodyWidth, height: bodyHeight)
            let strokeColor: NSColor = colored
                ? (isHolding ? NSColor.systemBlue.withAlphaComponent(0.75) : NSColor.labelColor.withAlphaComponent(0.72))
                : NSColor.labelColor
            let fillColor = accentFillColor(
                percentage: percentage,
                isCharging: isCharging,
                isHolding: isHolding,
                isThermal: isThermal,
                colored: colored
            )

            let outerPath = NSBezierPath(roundedRect: bodyRect, xRadius: 2.8, yRadius: 2.8)
            outerPath.lineWidth = 1.1
            strokeColor.setStroke()
            outerPath.stroke()

            let capRect = NSRect(x: bodyRect.maxX + 0.9, y: rect.midY - 2.0, width: capWidth, height: 4.0)
            let capPath = NSBezierPath(roundedRect: capRect, xRadius: 0.7, yRadius: 0.7)
            strokeColor.setFill()
            capPath.fill()

            let inset: CGFloat = 1.6
            let innerMax = bodyRect.width - inset * 2
            let fillWidth = max(2.0, innerMax * (CGFloat(percentage) / 100.0))
            let fillRect = NSRect(
                x: bodyRect.minX + inset,
                y: bodyRect.minY + inset,
                width: fillWidth,
                height: bodyRect.height - inset * 2
            )
            let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: 1.5, yRadius: 1.5)
            fillColor.setFill()
            fillPath.fill()

            if isCharging {
                drawMiniBolt(
                    at: NSPoint(x: bodyRect.midX, y: bodyRect.midY),
                    color: colored ? NSColor.white : NSColor.controlBackgroundColor
                )
            }

            let textPoint = NSPoint(
                x: capRect.maxX + gap,
                y: (rect.height - textSize.height) / 2.0 - 0.3
            )
            nsText.draw(at: textPoint, withAttributes: textAttrs)
            return true
        }
        image.isTemplate = !colored
        return image
    }

    /// Style 3 (`仅百分比`): Clean tabular percentage with optional charging bolt
    private static func renderPercentageOnlyImage(
        percentage: Int,
        isCharging: Bool,
        isHolding: Bool,
        isThermal: Bool,
        colored: Bool
    ) -> NSImage {
        let label = "\(percentage)%"
        let color = colored
            ? accentFillColor(
                percentage: percentage,
                isCharging: isCharging,
                isHolding: isHolding,
                isThermal: isThermal,
                colored: true
            )
            : NSColor.labelColor
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
        ]
        let nsText = label as NSString
        let textSize = nsText.size(withAttributes: attrs)
        let boltSpace: CGFloat = isCharging ? 9 : 0
        let totalWidth = ceil(textSize.width + boltSpace + 4)
        let totalHeight: CGFloat = 22

        let image = NSImage(size: NSSize(width: totalWidth, height: totalHeight), flipped: false) { rect in
            var x: CGFloat = 2
            if isCharging {
                drawMiniBolt(at: NSPoint(x: x + 3.5, y: rect.midY), color: color)
                x += boltSpace
            }
            let textPoint = NSPoint(x: x, y: (rect.height - textSize.height) / 2.0 - 0.3)
            nsText.draw(at: textPoint, withAttributes: attrs)
            return true
        }
        image.isTemplate = !colored
        return image
    }

    private static func drawMiniBolt(at center: NSPoint, color: NSColor) {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: center.x + 1.0, y: center.y + 4.2))
        path.line(to: NSPoint(x: center.x - 2.6, y: center.y - 0.3))
        path.line(to: NSPoint(x: center.x - 0.1, y: center.y - 0.3))
        path.line(to: NSPoint(x: center.x - 1.1, y: center.y - 4.2))
        path.line(to: NSPoint(x: center.x + 2.6, y: center.y + 0.4))
        path.line(to: NSPoint(x: center.x + 0.1, y: center.y + 0.4))
        path.close()
        color.setFill()
        path.fill()
    }
}
