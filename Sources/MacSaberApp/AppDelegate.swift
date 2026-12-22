import AppKit
import Combine
import MacSaberCore
import MacSaberShared
import ModuleBattery
import ModuleClipboard
import ModuleLaunchpad
import ModuleMenuBar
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

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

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
            }
        ))
        registry.register(LaunchpadModule(
            onOpenSettings: { [weak self] in
                self?.openSettingsWindow(selectingModuleID: "launchpad")
            },
            onOpenBatterySettings: { [weak self] in
                self?.openSettingsWindow(selectingModuleID: "battery")
            }
        ))

        setupMenuBar()

        ConfigStore.shared.$config
            .map(\.showMenuBarIcon)
            .removeDuplicates()
            .sink { [weak self] visible in
                self?.statusItem?.isVisible = visible
            }
            .store(in: &cancellables)

        // Open Settings window on launch so user can configure folders & verify Finder extension
        openSettingsWindow()
    }

    func applicationWillTerminate(_ notification: Notification) {
        registry.stopAll()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            guard url.scheme == MacSaberConstants.urlScheme,
                  url.host == "action",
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

    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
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
            let toggleItem = NSMenuItem(
                title: module.displayName,
                action: #selector(toggleModule(_:)),
                keyEquivalent: ""
            )
            toggleItem.target = self
            toggleItem.state = module.isEnabled ? .on : .off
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
        Task { await UpdateService.shared.checkForUpdates() }
    }

    func openSettingsWindow(selectingModuleID moduleID: String? = nil) {
        if let moduleID {
            settingsNavigation.selection = .module(moduleID)
        }

        if let win = settingsWindow {
            NSApp.activate(ignoringOtherApps: true)
            win.makeKeyAndOrderFront(nil)
            return
        }

        let rootView = SettingsWindowView(registry: registry, navigation: settingsNavigation) { [weak self] in
            self?.rebuildMenu()
        }
        let hosting = NSHostingController(rootView: rootView)
        let window = NSWindow(contentViewController: hosting)
        window.title = "Sabeeer 设置"
        window.setContentSize(NSSize(width: 820, height: 580))
        window.minSize = NSSize(width: 720, height: 480)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.center()
        window.isReleasedWhenClosed = false
        window.delegate = self

        settingsWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
