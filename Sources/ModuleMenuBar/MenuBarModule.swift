import AppKit
import Combine
import MacSaberCore
import MacSaberShared
import SwiftUI

@MainActor
public final class MenuBarModule: ToolModule {
    public let id = "menu_bar"
    public let displayName = "菜单栏收纳"
    public let subtitle = "收纳隐藏菜单栏图标，支持本行展开与下方面板、分组管理与快捷键呼出"
    public let symbolName = "menubar.rectangle"

    public let controller = MenuBarOrganizerController()
    private var hotkeyCancellable: AnyCancellable?
    private let hotkeyRegistrationName = "menu_bar_toggle"
    private let onOpenSettings: (() -> Void)?

    public var isEnabled: Bool {
        get { ConfigStore.shared.config.menuBar.enabled }
        set { ConfigStore.shared.config.menuBar.enabled = newValue }
    }

    public init(onOpenSettings: (() -> Void)? = nil) {
        self.onOpenSettings = onOpenSettings
        controller.onOpenSettings = onOpenSettings
    }

    public func start() {
        controller.start()
        registerHotkey()
        hotkeyCancellable = ConfigStore.shared.$config
            .map(\.menuBar.hotkey)
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.registerHotkey()
            }
    }

    public func stop() {
        hotkeyCancellable?.cancel()
        hotkeyCancellable = nil
        HotkeyManager.shared.unregister(name: hotkeyRegistrationName)
        controller.stop()
    }

    private func registerHotkey() {
        HotkeyManager.shared.unregister(name: hotkeyRegistrationName)
        guard isEnabled, let hotkey = ConfigStore.shared.config.menuBar.hotkey else { return }
        HotkeyManager.shared.register(name: hotkeyRegistrationName, hotkey: hotkey) { [weak self] in
            self?.controller.toggleExpand()
        }
    }

    public func makeSettingsView() -> AnyView {
        AnyView(MenuBarSettingsView(module: self, controller: controller))
    }

    public func makeMenuBarItems() -> [NSMenuItem] {
        let suffix: String
        if let hotkey = ConfigStore.shared.config.menuBar.hotkey {
            suffix = " (\(hotkey.displayString))"
        } else {
            suffix = ""
        }
        let item = NSMenuItem(
            title: "展开 / 收起隐藏图标\(suffix)",
            action: #selector(handleMenuBarTrigger),
            keyEquivalent: ""
        )
        item.target = self
        return [item]
    }

    @objc private func handleMenuBarTrigger() {
        controller.toggleExpand()
    }
}
