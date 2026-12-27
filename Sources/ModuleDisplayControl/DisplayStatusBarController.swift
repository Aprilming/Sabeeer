import AppKit
import Combine
import MacSaberCore
import MacSaberShared
import SwiftUI

@MainActor
public final class DisplayStatusBarController: NSObject, NSPopoverDelegate {
    private let controller: DisplayControlController
    public var onOpenSettings: (() -> Void)?
    public var onMenuStateChanged: (() -> Void)?

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var cancellables: Set<AnyCancellable> = []
    private var isStarted = false

    private static let autosaveName = "com.ming.sabeeer.display.statusitem"

    public init(controller: DisplayControlController) {
        self.controller = controller
        super.init()
    }

    public func start() {
        guard !isStarted, ConfigStore.shared.config.displayControl.enabled else { return }
        isStarted = true

        ConfigStore.shared.$config
            .map(\.displayControl)
            .removeDuplicates()
            .sink { [weak self] newCfg in
                self?.syncStatusItem(configOverride: newCfg)
            }
            .store(in: &cancellables)

        controller.$displays
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.syncStatusItem()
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

    public func syncStatusItem(configOverride: DisplayControlConfig? = nil) {
        guard isStarted else { return }
        let cfg = configOverride ?? ConfigStore.shared.config.displayControl
        let shouldShow = cfg.enabled && cfg.showInMenuBar

        if shouldShow {
            if statusItem == nil {
                createStatusItem()
            }
            updateStatusItemAppearance()
        } else {
            closePopover()
            removeStatusItem()
        }
    }

    private func createStatusItem() {
        let prefKey = "NSStatusItem Preferred Position \(Self.autosaveName)"
        if UserDefaults.standard.object(forKey: prefKey) == nil {
            UserDefaults.standard.set(205.0, forKey: prefKey)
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
            button.setAccessibilityLabel("Sabeeer 显示器管理")
        }
        statusItem = item
    }

    private func removeStatusItem() {
        if let item = statusItem {
            let prefKey = "NSStatusItem Preferred Position \(Self.autosaveName)"
            let savedPos = UserDefaults.standard.object(forKey: prefKey)
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
            if let savedPos {
                UserDefaults.standard.set(savedPos, forKey: prefKey)
            }
        }
    }

    private func updateStatusItemAppearance() {
        guard let button = statusItem?.button else { return }
        let image = NSImage(systemSymbolName: "display.2", accessibilityDescription: "显示器管理")
        let configured = image?.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: 14.5, weight: .medium)
        ) ?? image
        configured?.isTemplate = true
        button.image = configured
        button.title = ""

        let displays = controller.displays
        if displays.isEmpty {
            button.toolTip = "显示器管理（未检测到显示器）"
        } else {
            let summary = displays.map { state in
                "\(state.descriptor.name) \(state.brightnessPercentText)/\(state.contrastPercentText)"
            }.joined(separator: " · ")
            button.toolTip = "\(summary)（左键展开面板，右键快捷菜单）"
        }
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
        guard isStarted, ConfigStore.shared.config.displayControl.enabled else { return }
        if let pop = popover, pop.isShown {
            pop.performClose(nil)
            return
        }
        guard let anchor = button ?? statusItem?.button else { return }

        let contentView = DisplayPopoverView(
            controller: controller,
            onOpenSettings: { [weak self] in
                self?.closePopover()
                self?.onOpenSettings?()
            },
            onHideMenuBar: { [weak self] in
                self?.closePopover()
                ConfigStore.shared.config.displayControl.showInMenuBar = false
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
        let menu = NSMenu()

        let headerItem = NSMenuItem(
            title: "显示器管理（\(controller.displays.count) 台）",
            action: nil,
            keyEquivalent: ""
        )
        headerItem.isEnabled = false
        menu.addItem(headerItem)
        menu.addItem(.separator())

        for state in controller.displays {
            let item = NSMenuItem(
                title: "\(state.descriptor.name) 亮度 \(state.brightnessPercentText) · 对比度 \(state.contrastPercentText)",
                action: nil,
                keyEquivalent: ""
            )
            item.isEnabled = false
            menu.addItem(item)
        }
        if !controller.displays.isEmpty {
            menu.addItem(.separator())
        }

        let rescanItem = NSMenuItem(title: "重新扫描显示器", action: #selector(menuRescan), keyEquivalent: "")
        rescanItem.target = self
        menu.addItem(rescanItem)

        let hideItem = NSMenuItem(title: "隐藏菜单栏显示器图标", action: #selector(menuHideFromMenuBar), keyEquivalent: "")
        hideItem.target = self
        menu.addItem(hideItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "显示器管理设置...", action: #selector(menuOpenSettings), keyEquivalent: "")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    @objc private func menuRescan() {
        controller.rescan()
        onMenuStateChanged?()
    }

    @objc private func menuHideFromMenuBar() {
        ConfigStore.shared.config.displayControl.showInMenuBar = false
        onMenuStateChanged?()
    }

    @objc private func menuOpenSettings() {
        onOpenSettings?()
    }
}
