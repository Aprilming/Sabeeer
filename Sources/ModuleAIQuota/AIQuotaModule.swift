import AppKit
import MacSaberCore
import MacSaberShared
import SwiftUI

@MainActor
public final class AIQuotaModule: ToolModule {
    public let id = "ai_quota"
    public let displayName = "AI 额度查询"
    public let subtitle = "菜单栏显示默认 AI 额度，点击查看 Agy / Codex / Claude 及自定义 JS 脚本额度"
    public let symbolName = "sparkles"

    private let statusBarController = AIQuotaStatusBarController()
    private let onOpenSettings: (() -> Void)?
    private let onMenuChanged: (() -> Void)?
    private var isStarted = false

    public var isEnabled: Bool {
        get { ConfigStore.shared.config.aiQuota.enabled }
        set { ConfigStore.shared.config.aiQuota.enabled = newValue }
    }

    public init(onOpenSettings: (() -> Void)? = nil, onMenuChanged: (() -> Void)? = nil) {
        self.onOpenSettings = onOpenSettings
        self.onMenuChanged = onMenuChanged
        self.statusBarController.onOpenSettings = onOpenSettings
    }

    public func start() {
        guard isEnabled, !isStarted else { return }
        isStarted = true
        AIQuotaStore.shared.start()
        statusBarController.start()
        onMenuChanged?()
    }

    public func stop() {
        guard isStarted else { return }
        isStarted = false
        statusBarController.stop()
        AIQuotaStore.shared.stop()
        onMenuChanged?()
    }

    public func makeSettingsView() -> AnyView {
        AnyView(AIQuotaSettingsView(module: self))
    }

    public func makeMenuBarItems() -> [NSMenuItem] {
        guard isEnabled else { return [] }
        let item = NSMenuItem(
            title: "查看全部 AI 额度",
            action: #selector(handleTogglePopover),
            keyEquivalent: ""
        )
        item.target = self
        return [item]
    }

    @objc private func handleTogglePopover() {
        statusBarController.togglePopover()
    }
}
