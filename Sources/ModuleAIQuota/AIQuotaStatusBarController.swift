import AppKit
import Combine
import MacSaberCore
import MacSaberShared
import SwiftUI

@MainActor
public final class AIQuotaStatusBarController: NSObject, NSPopoverDelegate {
    public var onOpenSettings: (() -> Void)?

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var cancellables = Set<AnyCancellable>()
    private var isStarted = false

    private static let autosaveName = "com.ming.sabeeer.aiquota.statusitem"
    private static let defaultPreferredPosition: Double = 165.0

    public override init() {
        super.init()
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        updateStatusItemVisibility()

        ConfigStore.shared.$config
            .map(\.aiQuota)
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.updateStatusItemVisibility()
                self?.refreshStatusButton()
            }
            .store(in: &cancellables)

        AIQuotaStore.shared.$snapshots
            .sink { [weak self] _ in self?.refreshStatusButton() }
            .store(in: &cancellables)

        AIQuotaStore.shared.$loadingIDs
            .sink { [weak self] _ in self?.refreshStatusButton() }
            .store(in: &cancellables)

        AIQuotaStore.shared.$errors
            .sink { [weak self] _ in self?.refreshStatusButton() }
            .store(in: &cancellables)

        Publishers.CombineLatest3(
            AIQuotaStore.shared.$agyInstalled,
            AIQuotaStore.shared.$codexInstalled,
            AIQuotaStore.shared.$claudeInstalled
        )
        .sink { [weak self] _ in self?.refreshStatusButton() }
        .store(in: &cancellables)

        refreshStatusButton()
    }

    public func stop() {
        guard isStarted else { return }
        isStarted = false
        cancellables.removeAll()
        closePopover()
        removeStatusItem()
    }

    public func togglePopover() {
        if let pop = popover, pop.isShown {
            closePopover()
            return
        }
        guard let button = statusItem?.button else {
            onOpenSettings?()
            return
        }

        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.delegate = self
        pop.contentSize = NSSize(width: 360, height: 420)
        pop.contentViewController = NSHostingController(
            rootView: AIQuotaPopoverView(onOpenSettings: { [weak self] in
                self?.closePopover()
                self?.onOpenSettings?()
            })
            .sabeeerDisableFocusRing()
        )
        self.popover = pop
        AIQuotaStore.shared.refreshAllIfStale()
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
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

    // MARK: - Status Item Lifecycle

    private func updateStatusItemVisibility() {
        let cfg = ConfigStore.shared.config.aiQuota
        if isStarted && cfg.enabled && cfg.showInMenuBar {
            if statusItem == nil {
                createStatusItem()
            }
        } else {
            closePopover()
            removeStatusItem()
        }
    }

    private func createStatusItem() {
        let prefKey = "NSStatusItem Preferred Position \(Self.autosaveName)"
        if UserDefaults.standard.object(forKey: prefKey) == nil {
            UserDefaults.standard.set(Self.defaultPreferredPosition, forKey: prefKey)
        }
        let savedPos = UserDefaults.standard.object(forKey: prefKey)

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = Self.autosaveName
        item.isVisible = true
        if let savedPos {
            UserDefaults.standard.set(savedPos, forKey: prefKey)
        }
        if let button = item.button {
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
            button.setAccessibilityLabel("AI 额度查询")
            button.setAccessibilityIdentifier("SabeeerAIQuota")
        }
        statusItem = item
        refreshStatusButton()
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

    private func refreshStatusButton() {
        guard let button = statusItem?.button else { return }
        let store = AIQuotaStore.shared
        let provider = store.defaultProvider

        let symbolName = provider?.symbolName ?? "sparkles"
        let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "AI 额度")
        img?.isTemplate = true
        button.image = img

        let titleText: String
        let tooltipText: String

        if let p = provider {
            if store.loadingIDs.contains(p.id) && store.snapshots[p.id] == nil {
                titleText = " \(p.shortName) …"
                tooltipText = "\(p.name)：查询中..."
            } else if let snap = store.snapshots[p.id] {
                let errSuffix = store.errors[p.id] != nil ? " !" : ""
                if let pct = snap.primaryPercent {
                    titleText = " \(p.shortName) \(pct)%\(errSuffix)"
                } else if let sub = snap.subtitle, !sub.isEmpty {
                    titleText = " \(p.shortName) \(String(sub.prefix(10)))\(errSuffix)"
                } else {
                    titleText = " \(p.shortName)\(errSuffix)"
                }
                if let err = store.errors[p.id] {
                    tooltipText = "\(p.name)（上次成功：\(snap.updatedTimeText)）\n⚠️ 最近刷新失败：\(err)\n\(snap.summaryText)"
                } else {
                    tooltipText = "\(p.name)（更新于 \(snap.updatedTimeText)）\n\(snap.summaryText)"
                }
            } else if let err = store.errors[p.id] {
                titleText = " \(p.shortName) !"
                tooltipText = "\(p.name)：\(err)"
            } else {
                titleText = " \(p.shortName) --"
                tooltipText = "\(p.name)：点击查看全部或手动刷新"
            }
        } else {
            titleText = " AI"
            tooltipText = "AI 额度查询：点击查看或前往设置启用查询源"
        }

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
        ]
        button.attributedTitle = NSAttributedString(string: titleText, attributes: attrs)
        button.toolTip = tooltipText
    }

    @objc private func handleStatusItemClick(_ sender: NSButton) {
        guard let event = NSApp.currentEvent else {
            togglePopover()
            return
        }
        if event.type == .rightMouseUp {
            showContextMenu(anchor: sender)
        } else {
            togglePopover()
        }
    }

    private func showContextMenu(anchor: NSButton) {
        let menu = NSMenu()
        let store = AIQuotaStore.shared

        let refreshAll = NSMenuItem(title: "立即刷新全部 AI 额度", action: #selector(handleRefreshAll), keyEquivalent: "r")
        refreshAll.target = self
        refreshAll.isEnabled = !store.enabledProviders.isEmpty
        menu.addItem(refreshAll)

        let enabled = store.enabledProviders
        if !enabled.isEmpty {
            let sub = NSMenu()
            let currentDefault = store.defaultProvider?.id
            for p in enabled {
                let item = NSMenuItem(title: p.name, action: #selector(handleSelectDefault(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = p.id
                item.state = (p.id == currentDefault) ? .on : .off
                sub.addItem(item)
            }
            let root = NSMenuItem(title: "菜单栏默认显示", action: nil, keyEquivalent: "")
            root.submenu = sub
            menu.addItem(root)
        }

        menu.addItem(.separator())

        let settings = NSMenuItem(title: "AI 额度设置...", action: #selector(handleOpenSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        statusItem?.menu = menu
        statusItem?.button?.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func handleRefreshAll() {
        AIQuotaStore.shared.refreshAllEnabledNow()
    }

    @objc private func handleSelectDefault(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        ConfigStore.shared.config.aiQuota.defaultProviderID = id
    }

    @objc private func handleOpenSettings() {
        closePopover()
        onOpenSettings?()
    }
}
