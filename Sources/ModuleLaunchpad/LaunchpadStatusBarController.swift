import AppKit
import Foundation

@MainActor
public final class LaunchpadStatusBarController: NSObject {
    private var statusItem: NSStatusItem?

    public var onToggleLaunchpad: (() -> Void)?
    public var onOpenSettings: (() -> Void)?
    public var onRefreshApps: (() -> Void)?

    public func setVisible(_ visible: Bool) {
        if visible {
            installIfNeeded()
        } else {
            removeIfNeeded()
        }
    }

    private func installIfNeeded() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = "com.ming.sabeeer.launchpad.statusitem"
        if let button = item.button {
            let img = NSImage(systemSymbolName: "square.grid.3x3.fill", accessibilityDescription: "经典启动台")
            img?.isTemplate = true
            button.image = img
            button.toolTip = "经典启动台（左键呼出，右键菜单）"
            button.target = self
            button.action = #selector(handleButtonClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
    }

    private func removeIfNeeded() {
        guard let item = statusItem else { return }
        NSStatusBar.system.removeStatusItem(item)
        statusItem = nil
    }

    @objc private func handleButtonClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            onToggleLaunchpad?()
            return
        }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showContextMenu(from: sender)
        } else {
            onToggleLaunchpad?()
        }
    }

    private func showContextMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()

        let openItem = NSMenuItem(title: "打开经典启动台", action: #selector(handleOpenLaunchpad), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        menu.addItem(.separator())

        let store = LaunchpadStore.shared
        let sceneSubmenu = NSMenu()
        for scene in store.scenes {
            let sItem = NSMenuItem(title: scene.name, action: #selector(handleSelectScene(_:)), keyEquivalent: "")
            sItem.target = self
            sItem.representedObject = scene.id
            sItem.state = (scene.id == store.activeSceneID) ? .on : .off
            sceneSubmenu.addItem(sItem)
        }
        let sceneMenuItem = NSMenuItem(title: "切换场景", action: nil, keyEquivalent: "")
        sceneMenuItem.submenu = sceneSubmenu
        menu.addItem(sceneMenuItem)

        let refreshItem = NSMenuItem(title: "刷新应用列表", action: #selector(handleRefreshApps), keyEquivalent: "")
        refreshItem.target = self
        menu.addItem(refreshItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "启动台设置...", action: #selector(handleOpenSettings), keyEquivalent: "")
        settingsItem.target = self
        menu.addItem(settingsItem)

        statusItem?.menu = menu
        button.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func handleOpenLaunchpad() {
        onToggleLaunchpad?()
    }

    @objc private func handleSelectScene(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        LaunchpadStore.shared.switchScene(to: id)
    }

    @objc private func handleRefreshApps() {
        onRefreshApps?()
    }

    @objc private func handleOpenSettings() {
        onOpenSettings?()
    }
}
