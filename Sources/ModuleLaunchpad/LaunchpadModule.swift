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
public final class LaunchpadModule: ToolModule, ObservableObject {
    public let id = "launchpad"
    public let displayName = "经典启动台"
    public let subtitle = "复刻经典 macOS 启动台，支持文件夹分组、多场景布局、触控板捏合与导入旧版布局"
    public let symbolName = "square.grid.3x3.fill"

    public let windowController = LaunchpadWindowController()
    public let triggerService = LaunchpadTriggerService()
    private let dockIconService: LaunchpadDockIconService
    private let statusBarController = LaunchpadStatusBarController()

    /// Latest Dock icon error message (shown in the settings page banner).
    @Published public var dockIconErrorMessage: String?

    private var cancellables = Set<AnyCancellable>()
    private var dockNotificationObservers: [NSObjectProtocol] = []
    private let hotkeyRegistrationName = "launchpad_toggle"
    private let onOpenSettings: (() -> Void)?
    private let onOpenBatterySettings: (() -> Void)?

    public var isEnabled: Bool {
        get { ConfigStore.shared.config.launchpad.enabled }
        set { ConfigStore.shared.config.launchpad.enabled = newValue }
    }

    public init(
        onOpenSettings: (() -> Void)? = nil,
        onOpenBatterySettings: (() -> Void)? = nil,
        dockIconService: LaunchpadDockIconService = .shared
    ) {
        self.onOpenSettings = onOpenSettings
        self.onOpenBatterySettings = onOpenBatterySettings
        self.dockIconService = dockIconService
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
        unregisterDockNotifications()
        registerDockNotifications()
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
        startDockIconSync()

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
        unregisterDockNotifications()
        HotkeyManager.shared.unregister(name: hotkeyRegistrationName)
        triggerService.stop()
        statusBarController.setVisible(false)
        windowController.hide(animated: false)
        LaunchpadStore.shared.stopWatcher()

        // Exiting Sabeeer keeps launchpad.enabled == true, so the Dock icon stays in place
        // (clicking it later cold-launches the app straight into Launchpad). Only an explicit
        // user disable of the whole Launchpad module removes the Dock icon.
        if !ConfigStore.shared.config.launchpad.enabled {
            let result = dockIconService.setInstalled(false)
            if ConfigStore.shared.config.launchpad.showInDock {
                ConfigStore.shared.config.launchpad.showInDock = false
            }
            switch result {
            case .success:
                dockIconErrorMessage = nil
            case .failure(let error):
                dockIconErrorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Dock Icon

    /// User-initiated Dock icon toggle from the settings page.
    @discardableResult
    public func setShowInDock(_ show: Bool) -> Bool {
        let result = dockIconService.setInstalled(show)
        switch result {
        case .success:
            dockIconErrorMessage = nil
            if ConfigStore.shared.config.launchpad.showInDock != show {
                ConfigStore.shared.config.launchpad.showInDock = show
            }
            return true
        case .failure(let error):
            dockIconErrorMessage = error.localizedDescription
            let actual = dockIconService.isInstalledInDock()
            if ConfigStore.shared.config.launchpad.showInDock != actual {
                ConfigStore.shared.config.launchpad.showInDock = actual
            }
            return false
        }
    }

    /// Syncs `showInDock` with the real Dock state (called when the settings page appears).
    /// If the user manually dragged the icon out of the Dock, silently turns the option off.
    public func syncDockIconWithSystem() {
        guard ConfigStore.shared.config.launchpad.enabled,
              dockIconService.isHelperAvailable
        else { return }
        let installed = dockIconService.isInstalledInDock()
        let configured = ConfigStore.shared.config.launchpad.showInDock
        if configured && !installed {
            ConfigStore.shared.config.launchpad.showInDock = false
            dockIconErrorMessage = nil
        } else if !configured && installed {
            ConfigStore.shared.config.launchpad.showInDock = true
        }
    }

    private func startDockIconSync() {
        let cfg = ConfigStore.shared.config.launchpad
        // Outside a packaged .app bundle (e.g. `swift run`) the embedded helper cannot be
        // resolved, so avoid mutating the real Dock preferences at all.
        if cfg.enabled && dockIconService.isHelperAvailable {
            if cfg.showInDock {
                let kept = dockIconService.reconcileOnLaunch(desired: true)
                if !kept && ConfigStore.shared.config.launchpad.showInDock {
                    // User removed the icon from the Dock; respect that and turn the option off.
                    ConfigStore.shared.config.launchpad.showInDock = false
                }
            } else if dockIconService.isInstalledInDock() {
                // Clean up a residual tile left behind by an earlier session.
                _ = dockIconService.setInstalled(false)
            }
        }

        ConfigStore.shared.$config
            .map(\.launchpad.showInDock)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] show in
                self?.applyDockIconSettingFromConfig(show)
            }
            .store(in: &cancellables)
    }

    private func applyDockIconSettingFromConfig(_ show: Bool) {
        guard isEnabled else {
            if !show { _ = dockIconService.setInstalled(false) }
            return
        }
        let result = dockIconService.setInstalled(show)
        switch result {
        case .success:
            dockIconErrorMessage = nil
        case .failure(let error):
            dockIconErrorMessage = error.localizedDescription
            let actual = dockIconService.isInstalledInDock()
            if actual != show {
                // Revert after the current @Published emission finishes.
                DispatchQueue.main.async {
                    if ConfigStore.shared.config.launchpad.showInDock != actual {
                        ConfigStore.shared.config.launchpad.showInDock = actual
                    }
                }
            }
        }
    }

    private func registerDockNotifications() {
        let center = DistributedNotificationCenter.default()
        let toggleObserver = center.addObserver(
            forName: MacSaberConstants.launchpadToggleNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isEnabled else { return }
                self.windowController.toggle()
            }
        }
        let openObserver = center.addObserver(
            forName: MacSaberConstants.launchpadOpenNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isEnabled else { return }
                self.windowController.show(animated: true)
            }
        }
        dockNotificationObservers = [toggleObserver, openObserver]
    }

    private func unregisterDockNotifications() {
        let center = DistributedNotificationCenter.default()
        for observer in dockNotificationObservers {
            center.removeObserver(observer)
        }
        dockNotificationObservers.removeAll()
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
