import AppKit
import MacSaberCore
import MacSaberShared
import SwiftUI

@MainActor
public final class DisplayControlModule: ToolModule {
    public let id = "display_control"
    public let displayName = "显示器管理"
    public let subtitle = "多显示器独立亮度与对比度控制，支持原生、DDC/CI 与软件 Gamma 兜底"
    public let symbolName = "display.2"

    public let controller = DisplayControlController()
    public let statusBarController: DisplayStatusBarController
    private let onOpenSettings: (() -> Void)?
    private let onMenuChanged: (() -> Void)?
    private let onEnableRequested: (() -> Void)?

    public var isEnabled: Bool {
        get { ConfigStore.shared.config.displayControl.enabled }
        set { ConfigStore.shared.config.displayControl.enabled = newValue }
    }

    public init(
        onOpenSettings: (() -> Void)? = nil,
        onMenuChanged: (() -> Void)? = nil,
        onEnableRequested: (() -> Void)? = nil
    ) {
        self.onOpenSettings = onOpenSettings
        self.onMenuChanged = onMenuChanged
        self.onEnableRequested = onEnableRequested
        self.statusBarController = DisplayStatusBarController(controller: controller)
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
        controller.stop()
    }

    public func makeSettingsView() -> AnyView {
        AnyView(DisplaySettingsView(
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
        let cfg = ConfigStore.shared.config.displayControl
        var items: [NSMenuItem] = []

        let showMenuItem = NSMenuItem(
            title: "菜单栏显示显示器管理图标（\(controller.displays.count) 台显示器）",
            action: #selector(handleToggleShowInMenuBar),
            keyEquivalent: ""
        )
        showMenuItem.target = self
        showMenuItem.state = cfg.showInMenuBar ? .on : .off
        items.append(showMenuItem)

        let rescanItem = NSMenuItem(
            title: "重新扫描显示器",
            action: #selector(handleRescan),
            keyEquivalent: ""
        )
        rescanItem.target = self
        items.append(rescanItem)

        return items
    }

    @objc private func handleToggleShowInMenuBar() {
        ConfigStore.shared.config.displayControl.showInMenuBar.toggle()
        statusBarController.syncStatusItem()
        onMenuChanged?()
    }

    @objc private func handleRescan() {
        controller.rescan()
        onMenuChanged?()
    }
}
