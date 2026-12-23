import AppKit
import MacSaberCore
import MacSaberShared
import SwiftUI

@MainActor
public final class FanControlModule: ToolModule {
    public let id = "fan_control"
    public let displayName = "风扇与温控"
    public let subtitle = "实时监控风扇转速与温度传感器，支持自定义温控曲线、预设与菜单栏显示"
    public let symbolName = "fanblades.fill"

    public let controller = FanControlController()
    public let statusBarController: FanStatusBarController
    private let onOpenSettings: (() -> Void)?
    private let onMenuChanged: (() -> Void)?
    private let onEnableRequested: (() -> Void)?

    public var isEnabled: Bool {
        get { ConfigStore.shared.config.fanControl.enabled }
        set { ConfigStore.shared.config.fanControl.enabled = newValue }
    }

    public init(
        onOpenSettings: (() -> Void)? = nil,
        onMenuChanged: (() -> Void)? = nil,
        onEnableRequested: (() -> Void)? = nil
    ) {
        self.onOpenSettings = onOpenSettings
        self.onMenuChanged = onMenuChanged
        self.onEnableRequested = onEnableRequested
        self.statusBarController = FanStatusBarController(controller: controller)
        self.statusBarController.onOpenSettings = onOpenSettings
        self.statusBarController.onMenuStateChanged = onMenuChanged
    }

    public func start() {
        guard isEnabled else { return }
        controller.start()
        statusBarController.start()
    }

    public func stop() {
        statusBarController.stop()
        // 注册表在关闭模块时调用本方法，此时 isEnabled 已为 false，显式告知控制器需要恢复自动控速。
        controller.stop(deactivatingModule: !isEnabled)
    }

    public func makeSettingsView() -> AnyView {
        AnyView(FanSettingsView(
            controller: controller,
            onMenuStateChanged: { [weak self] in
                self?.onMenuChanged?()
            },
            onEnableModule: { [weak self] in
                guard let self else { return }
                if let onEnableRequested = self.onEnableRequested {
                    onEnableRequested()
                } else {
                    self.isEnabled = true
                    self.start()
                    self.onMenuChanged?()
                }
            }
        ))
    }

    public func makeMenuBarItems() -> [NSMenuItem] {
        guard isEnabled else { return [] }
        let cfg = ConfigStore.shared.config.fanControl
        let snap = controller.snapshot
        var items: [NSMenuItem] = []

        var statusParts: [String] = []
        if let fan = FanStatusBarController.selectedFan(in: snap, config: cfg) {
            statusParts.append(fan.shortRPMText)
        }
        if let sensor = FanStatusBarController.selectedSensor(in: snap, config: cfg) {
            statusParts.append(cfg.temperatureUnit.format(sensor.celsius))
        }
        let suffix = statusParts.isEmpty ? "" : " (\(statusParts.joined(separator: " / ")))"

        let showMenuItem = NSMenuItem(
            title: "菜单栏显示风扇与温度\(suffix)",
            action: #selector(handleToggleShowInMenuBar),
            keyEquivalent: ""
        )
        showMenuItem.target = self
        showMenuItem.state = cfg.showInMenuBar ? .on : .off
        items.append(showMenuItem)

        // Preset submenu
        if !snap.fans.isEmpty {
            let presetRoot = NSMenuItem(
                title: "风扇温控预设 (\(controller.activePresetDisplayName))",
                action: nil,
                keyEquivalent: ""
            )
            let sub = NSMenu()

            let autoItem = NSMenuItem(title: "自动（系统控制）", action: #selector(handlePresetAuto), keyEquivalent: "")
            autoItem.target = self
            autoItem.state = cfg.activePresetID == FanPreset.builtinAutoID ? .on : .off
            sub.addItem(autoItem)

            let fullItem = NSMenuItem(title: "全速散热", action: #selector(handlePresetFullBlast), keyEquivalent: "")
            fullItem.target = self
            fullItem.state = cfg.activePresetID == FanPreset.builtinFullBlastID ? .on : .off
            sub.addItem(fullItem)

            if !cfg.presets.isEmpty {
                sub.addItem(.separator())
                for preset in cfg.presets {
                    let item = NSMenuItem(title: preset.name, action: #selector(handlePresetCustom(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = preset.id
                    item.state = cfg.activePresetID == preset.id.uuidString ? .on : .off
                    sub.addItem(item)
                }
            }

            presetRoot.submenu = sub
            items.append(presetRoot)
        }

        return items
    }

    @objc private func handleToggleShowInMenuBar() {
        ConfigStore.shared.config.fanControl.showInMenuBar.toggle()
        statusBarController.syncStatusItem()
        onMenuChanged?()
    }

    @objc private func handlePresetAuto() {
        controller.applyAutoPreset()
        onMenuChanged?()
    }

    @objc private func handlePresetFullBlast() {
        controller.applyFullBlastPreset()
        onMenuChanged?()
    }

    @objc private func handlePresetCustom(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let preset = ConfigStore.shared.config.fanControl.presets.first(where: { $0.id == id })
        else { return }
        controller.applyPreset(preset)
        onMenuChanged?()
    }
}
