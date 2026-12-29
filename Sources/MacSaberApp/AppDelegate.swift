import AppKit
import Combine
import MacSaberCore
import MacSaberShared
import ModuleAIQuota
import ModuleBattery
import ModuleClipboard
import ModuleDisplayControl
import ModuleFanControl
import ModuleLaunchpad
import ModuleMenuBar
import ModuleMenuBarCalendar
import ModuleQuickShelf
import ModuleScreenshot
import ModuleSuperRightClick
import SwiftUI

@main
struct MacSaberMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private let registry = ModuleRegistry()
    private let settingsNavigation = SettingsNavigationState()
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var cancellables = Set<AnyCancellable>()
    private var launchpadModule: LaunchpadModule?
    private var pendingLaunchpadURLAction: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        setupMainMenu()
        setupMenuBar()

        // Register built-in Swiss Army Knife modules
        // Adding a new tool in the future only requires registering it here.
        registry.register(SuperRightClickModule())
        registry.register(QuickShelfModule())
        registry.register(ClipboardModule(onOpenSettings: { [weak self] in
            self?.openSettingsWindow(selectingModuleID: "clipboard")
        }))
        registry.register(MenuBarModule(onOpenSettings: { [weak self] in
            self?.openSettingsWindow(selectingModuleID: "menu_bar")
        }))
        registry.register(ScreenshotModule(onOpenSettings: { [weak self] in
            self?.openSettingsWindow(selectingModuleID: "screenshot")
        }))
        registry.register(BatteryModule(
            onOpenSettings: { [weak self] in
                self?.openSettingsWindow(selectingModuleID: "battery")
            },
            onMenuChanged: { [weak self] in
                self?.rebuildMenu()
            },
            onAvailabilityChanged: { [weak self] in
                self?.registry.syncAvailability(for: "battery")
                self?.rebuildMenu()
            }
        ))
        registry.register(FanControlModule(
            onOpenSettings: { [weak self] in
                self?.openSettingsWindow(selectingModuleID: "fan_control")
            },
            onMenuChanged: { [weak self] in
                self?.rebuildMenu()
            },
            onEnableRequested: { [weak self] in
                self?.registry.setEnabled(true, for: "fan_control")
                self?.rebuildMenu()
            }
        ))
        let launchpad = LaunchpadModule(
            onOpenSettings: { [weak self] in
                self?.openSettingsWindow(selectingModuleID: "launchpad")
            },
            onOpenBatterySettings: { [weak self] in
                self?.openSettingsWindow(selectingModuleID: "battery")
            }
        )
        launchpadModule = launchpad
        registry.register(launchpad)
        registry.register(CalendarModule(
            onOpenSettings: { [weak self] in
                self?.openSettingsWindow(selectingModuleID: "menu_bar_calendar")
            },
            onMenuChanged: { [weak self] in
                self?.rebuildMenu()
            }
        ))
        registry.register(AIQuotaModule(
            onOpenSettings: { [weak self] in
                self?.openSettingsWindow(selectingModuleID: "ai_quota")
            },
            onMenuChanged: { [weak self] in
                self?.rebuildMenu()
            }
        ))
        registry.register(DisplayControlModule(
            onOpenSettings: { [weak self] in
                self?.openSettingsWindow(selectingModuleID: "display_control")
            },
            onMenuChanged: { [weak self] in
                self?.rebuildMenu()
            },
            onEnableRequested: { [weak self] in
                self?.registry.setEnabled(true, for: "display_control")
                self?.rebuildMenu()
            }
        ))

        rebuildMenu()

        ConfigStore.shared.$config
            .map(\.showMenuBarIcon)
            .removeDuplicates()
            .sink { [weak self] visible in
                self?.statusItem?.isVisible = visible
            }
            .store(in: &cancellables)

        ConfigStore.shared.$config
            .map { cfg in
                [
                    cfg.superRightClick.enabled,
                    cfg.quickShelf.enabled,
                    cfg.clipboard.enabled,
                    cfg.menuBar.enabled,
                    cfg.screenshot.enabled,
                    cfg.battery.enabled,
                    cfg.fanControl.enabled,
                    cfg.launchpad.enabled,
                    cfg.menuBarCalendar.enabled,
                    cfg.aiQuota.enabled,
                    cfg.displayControl.enabled,
                ]
            }
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.registry.syncAvailability()
                self?.rebuildMenu()
            }
            .store(in: &cancellables)

        if CommandLine.arguments.contains("--open-launchpad") {
            // Cold-launched from the Dock Launchpad icon: skip the settings window and go
            // straight into the classic Launchpad.
            launchpadModule?.openLaunchpad()
        } else if let pendingAction = pendingLaunchpadURLAction {
            pendingLaunchpadURLAction = nil
            performLaunchpadURLAction(pendingAction)
        } else if ConfigStore.shared.config.openMainWindowOnLaunch {
            openSettingsWindow()
        }

        setupAutoUpdateScheduler()
    }

    func applicationWillTerminate(_ notification: Notification) {
        UpdateService.shared.stopAutoCheckScheduler()
        UpdateAutoInstallPromptController.shared.dismiss()
        registry.stopAll()
        ConfigStore.shared.flushSaveSync()
        LaunchpadStore.shared.flushLayoutSaveSync()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettingsWindow()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // 自动更新安装完成后由 UpdateService 主动重启，无需二次确认
        if UpdateService.shared.phase == .installing {
            return .terminateNow
        }
        guard ConfigStore.shared.config.confirmBeforeQuit else {
            return .terminateNow
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "确认退出 Sabeeer？"
        alert.informativeText = "退出后菜单栏图标、全局快捷键和后台模块都将停止运行。"
        alert.addButton(withTitle: "退出")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            guard url.scheme == MacSaberConstants.urlScheme else { continue }

            if url.host == "launchpad" {
                let action = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
                guard action == "toggle" || action == "open" else { continue }
                if launchpadModule != nil {
                    performLaunchpadURLAction(action)
                } else {
                    // URL delivered before module registration completes on cold launch.
                    pendingLaunchpadURLAction = action
                }
                continue
            }

            guard url.host == "action",
                  let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let encoded = components.queryItems?.first(where: { $0.name == "p" })?.value
            else { continue }

            // Restore standard base64 from base64url
            var b64 = encoded
                .replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/")
            let remainder = b64.count % 4
            if remainder > 0 {
                b64 += String(repeating: "=", count: 4 - remainder)
            }

            if let data = Data(base64Encoded: b64),
               let payload = try? JSONDecoder().decode(FinderActionPayload.self, from: data) {
                SuperRightClickExecutor.shared.execute(payload)
            }
        }
    }

    private func performLaunchpadURLAction(_ action: String) {
        switch action {
        case "toggle":
            launchpadModule?.windowController.toggle()
        case "open":
            launchpadModule?.openLaunchpad()
        default:
            break
        }
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "Sabeeer")
        appMenu.addItem(
            withTitle: "关于 Sabeeer",
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        )
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "隐藏 Sabeeer",
            action: #selector(NSApplication.hide(_:)),
            keyEquivalent: "h"
        )
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "退出 Sabeeer",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: "文件")
        fileMenu.addItem(
            withTitle: "关闭窗口",
            action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w"
        )
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    private func setupMenuBar() {
        let autosave = "com.ming.sabeeer.main"
        let prefKey = "NSStatusItem Preferred Position \(autosave)"
        if UserDefaults.standard.object(forKey: prefKey) == nil {
            UserDefaults.standard.set(145.0, forKey: prefKey)
        }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = autosave
        if let button = item.button {
            let img = NSImage(systemSymbolName: "wrench.and.screwdriver.fill", accessibilityDescription: "Sabeeer")
            img?.isTemplate = true
            button.image = img
            button.toolTip = "Sabeeer — macOS 瑞士军刀"
        }
        statusItem = item
        rebuildMenu()
        item.isVisible = ConfigStore.shared.config.showMenuBarIcon
    }

    private func rebuildMenu() {
        let menu = NSMenu()
        menu.delegate = self
        populateMenu(menu)
        statusItem?.menu = menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        populateMenu(menu)
    }

    private func populateMenu(_ menu: NSMenu) {
        menu.removeAllItems()

        let header = NSMenuItem(title: "Sabeeer 工具箱", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        // Dynamic module quick actions
        for module in registry.modules where module.isEnabled {
            let items = module.makeMenuBarItems()
            for item in items {
                menu.addItem(item)
            }
        }

        if menu.items.count > 2 {
            menu.addItem(.separator())
        }

        // Dynamic module toggles
        for module in registry.modules {
            let title = module.isAvailable ? module.displayName : "\(module.displayName)（不可用）"
            let toggleItem = NSMenuItem(
                title: title,
                action: #selector(toggleModule(_:)),
                keyEquivalent: ""
            )
            toggleItem.target = self
            toggleItem.state = (module.isAvailable && module.isEnabled) ? .on : .off
            toggleItem.isEnabled = module.isAvailable
            toggleItem.representedObject = module.id
            menu.addItem(toggleItem)
        }

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "偏好设置...", action: #selector(handleOpenSettingsMenuItem), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let updateItem = NSMenuItem(title: "检查更新...", action: #selector(handleCheckForUpdates), keyEquivalent: "")
        updateItem.target = self
        menu.addItem(updateItem)

        let projectItem = NSMenuItem(title: "项目地址", action: #selector(handleOpenProjectURL), keyEquivalent: "")
        projectItem.target = self
        menu.addItem(projectItem)

        let quitItem = NSMenuItem(title: "退出 Sabeeer", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func toggleModule(_ sender: NSMenuItem) {
        guard let moduleID = sender.representedObject as? String,
              let module = registry.modules.first(where: { $0.id == moduleID })
        else { return }
        registry.setEnabled(!module.isEnabled, for: moduleID)
        rebuildMenu()
    }

    @objc private func handleOpenSettingsMenuItem() {
        openSettingsWindow()
    }

    @objc private func handleCheckForUpdates() {
        settingsNavigation.selection = .general
        openSettingsWindow()
        Task { await UpdateService.shared.checkForUpdates(source: .manual) }
    }

    private func setupAutoUpdateScheduler() {
        let updater = UpdateService.shared
        updater.onAutoInstallPromptRequested = { release in
            UpdateAutoInstallPromptController.shared.present(
                release: release,
                currentVersion: updater.currentVersion,
                onConfirmInstall: {
                    Task { await updater.downloadAndInstall() }
                },
                onDecline: {
                    updater.markAutoInstallDismissed(for: release.version)
                }
            )
        }
        updater.onAutoInstallPromptDismissedExternally = {
            UpdateAutoInstallPromptController.shared.dismissIfStillCountingDown()
        }
        updater.startAutoCheckScheduler()
    }

    @objc private func handleOpenProjectURL() {
        NSWorkspace.shared.open(MacSaberConstants.githubRepoURL)
    }

    func openSettingsWindow(selectingModuleID moduleID: String? = nil) {
        if let moduleID {
            settingsNavigation.selection = .module(moduleID)
        }

        if let win = settingsWindow {
            presentSettingsWindow(win)
            return
        }

        let rootView = SettingsWindowView(registry: registry, navigation: settingsNavigation) { [weak self] in
            self?.rebuildMenu()
        }
        .sabeeerDisableFocusRing()
        let hosting = NSHostingController(rootView: rootView)
        let window = NSWindow(contentViewController: hosting)
        window.title = "Sabeeer 设置"
        window.setContentSize(NSSize(width: 820, height: 580))
        window.minSize = NSSize(width: 720, height: 480)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.center()
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.collectionBehavior.insert(.moveToActiveSpace)

        settingsWindow = window
        presentSettingsWindow(window)
    }

    private func presentSettingsWindow(_ window: NSWindow) {
        window.collectionBehavior.insert(.moveToActiveSpace)
        if !window.isOnActiveSpace {
            window.orderOut(nil)
        }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.sabeeerClearInitialFocus()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
