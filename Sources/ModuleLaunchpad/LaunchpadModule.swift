import AppKit
import Combine
import MacSaberCore
import MacSaberShared
import SwiftUI

private struct LaunchpadTriggerConfig: Equatable {
    let hotCorner: LaunchpadHotCorner
    let gesture: LaunchpadTrackpadGesture
    let autoDisableSystemPinch: Bool
}

@MainActor
public final class LaunchpadModule: ToolModule {
    public let id = "launchpad"
    public let displayName = "经典启动台"
    public let subtitle = "复刻经典 macOS 启动台，支持文件夹分组、多场景布局、触控板捏合与导入旧版布局"
    public let symbolName = "square.grid.3x3.fill"

    public let windowController = LaunchpadWindowController()
    public let triggerService = LaunchpadTriggerService()
    private let statusBarController = LaunchpadStatusBarController()

    private var cancellables = Set<AnyCancellable>()
    private let hotkeyRegistrationName = "launchpad_toggle"
    private let onOpenSettings: (() -> Void)?
    private let onOpenBatterySettings: (() -> Void)?

    public var isEnabled: Bool {
        get { ConfigStore.shared.config.launchpad.enabled }
        set { ConfigStore.shared.config.launchpad.enabled = newValue }
    }

    public init(
        onOpenSettings: (() -> Void)? = nil,
        onOpenBatterySettings: (() -> Void)? = nil
    ) {
        self.onOpenSettings = onOpenSettings
        self.onOpenBatterySettings = onOpenBatterySettings
        wireControllers()
        if !ConfigStore.shared.config.launchpad.enabled {
            SystemPinchGestureTakeover.shared.restoreIfNeeded()
        }
    }

    private func wireControllers() {
        windowController.onOpenMainSettings = onOpenSettings
        windowController.onOpenBatterySettings = onOpenBatterySettings
        windowController.makeInlineSettingsView = { [weak self] initialTab in
            guard let self else { return AnyView(EmptyView()) }
            return AnyView(
                LaunchpadSettingsModalView(module: self, initialTab: initialTab) { [weak self] in
                    self?.windowController.dismissInlineSettings()
                }
            )
        }

        triggerService.onPinchIn = { [weak self] in
            guard let self, self.isEnabled else { return }
            if !self.windowController.isVisible {
                self.windowController.show(animated: true)
            }
        }
        triggerService.onPinchOut = { [weak self] in
            guard let self, self.isEnabled else { return }
            if self.windowController.isVisible {
                self.windowController.hide(animated: true)
            }
        }
        triggerService.onHotCornerTrigger = { [weak self] in
            guard let self, self.isEnabled else { return }
            self.windowController.toggle()
        }

        statusBarController.onToggleLaunchpad = { [weak self] in
            self?.windowController.toggle()
        }
        statusBarController.onOpenSettings = { [weak self] in
            self?.onOpenSettings?()
        }
        statusBarController.onRefreshApps = {
            LaunchpadStore.shared.refreshInstalledApps()
        }
    }

    public func start() {
        cancellables.removeAll()
        LaunchpadStore.shared.ensureStarted()

        let cfg = ConfigStore.shared.config.launchpad
        registerHotkey(cfg.hotkey)
        triggerService.start(
            hotCorner: cfg.hotCorner,
            gesture: cfg.trackpadGesture,
            autoDisableSystemPinch: cfg.autoDisableSystemPinch
        )
        statusBarController.setVisible(cfg.showInMenuBar)
        windowController.prewarmBackgroundAsync()

        ConfigStore.shared.$config
            .map(\.launchpad.hotkey)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] newHotkey in
                self?.registerHotkey(newHotkey)
            }
            .store(in: &cancellables)

        ConfigStore.shared.$config
            .map { config in
                LaunchpadTriggerConfig(
                    hotCorner: config.launchpad.hotCorner,
                    gesture: config.launchpad.trackpadGesture,
                    autoDisableSystemPinch: config.launchpad.autoDisableSystemPinch
                )
            }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] triggerConfig in
                self?.triggerService.update(
                    hotCorner: triggerConfig.hotCorner,
                    gesture: triggerConfig.gesture,
                    autoDisableSystemPinch: triggerConfig.autoDisableSystemPinch
                )
            }
            .store(in: &cancellables)

        ConfigStore.shared.$config
            .map(\.launchpad.showInMenuBar)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] show in
                self?.statusBarController.setVisible(show)
            }
            .store(in: &cancellables)
    }

    public func stop() {
        cancellables.removeAll()
        HotkeyManager.shared.unregister(name: hotkeyRegistrationName)
        triggerService.stop()
        statusBarController.setVisible(false)
        windowController.hide(animated: false)
        LaunchpadStore.shared.stopWatcher()
    }

    private func registerHotkey(_ hotkeyOverride: HotkeyConfig?? = nil) {
        HotkeyManager.shared.unregister(name: hotkeyRegistrationName)
        guard isEnabled else { return }
        let hotkey: HotkeyConfig?
        if let overrideVal = hotkeyOverride {
            hotkey = overrideVal
        } else {
            hotkey = ConfigStore.shared.config.launchpad.hotkey
        }
        guard let hotkey else { return }
        HotkeyManager.shared.register(name: hotkeyRegistrationName, hotkey: hotkey) { [weak self] in
            self?.windowController.toggle()
        }
    }

    public func openLaunchpad() {
        guard isEnabled else { return }
        windowController.show(animated: true)
    }

    public func makeSettingsView() -> AnyView {
        AnyView(LaunchpadSettingsView(module: self))
    }

    public func makeMenuBarItems() -> [NSMenuItem] {
        let suffix: String
        if let hk = ConfigStore.shared.config.launchpad.hotkey {
            suffix = " (\(hk.displayString))"
        } else {
            suffix = ""
        }
        let item = NSMenuItem(
            title: "打开经典启动台\(suffix)",
            action: #selector(handleMenuBarTrigger),
            keyEquivalent: ""
        )
        item.target = self
        return [item]
    }

    @objc private func handleMenuBarTrigger() {
        windowController.toggle()
    }
}
