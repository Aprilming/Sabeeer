import AppKit
import Combine
import MacSaberCore
import MacSaberShared
import SwiftUI

@MainActor
public final class BatteryModule: ToolModule {
    public let id = "battery"
    public let displayName = "充电限制"
    public let subtitle = "限制充电上限与航行区间、热保护及菜单栏实时电量显示"
    public let symbolName = "battery.75percent"

    public let controller = BatteryChargeController()
    public let statusBarController: BatteryStatusBarController
    private let onOpenSettings: (() -> Void)?
    private let onMenuChanged: (() -> Void)?
    private let onAvailabilityChanged: (() -> Void)?
    private var availabilityCancellable: AnyCancellable?
    private var isStarted = false

    public var isAvailable: Bool {
        controller.snapshot.hasBattery
    }

    public var unavailableReason: String? {
        isAvailable ? nil : "未检测到内置电池（如 Mac mini / Mac Studio / iMac），禁止开启充电限制"
    }

    public var isEnabled: Bool {
        get { isAvailable && ConfigStore.shared.config.battery.enabled }
        set {
            guard isAvailable else { return }
            ConfigStore.shared.config.battery.enabled = newValue
        }
    }

    public init(
        onOpenSettings: (() -> Void)? = nil,
        onMenuChanged: (() -> Void)? = nil,
        onAvailabilityChanged: (() -> Void)? = nil
    ) {
        self.onOpenSettings = onOpenSettings
        self.onMenuChanged = onMenuChanged
        self.onAvailabilityChanged = onAvailabilityChanged
        self.statusBarController = BatteryStatusBarController(controller: controller)
        self.statusBarController.onOpenSettings = onOpenSettings
        self.statusBarController.onMenuStateChanged = onMenuChanged

        self.availabilityCancellable = controller.$snapshot
            .map(\.hasBattery)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                self?.onAvailabilityChanged?()
                self?.onMenuChanged?()
            }
    }

    public func start() {
        guard isAvailable, !isStarted else { return }
        isStarted = true
        controller.start()
        statusBarController.start()
    }

    public func stop() {
        guard isStarted else { return }
        isStarted = false
        statusBarController.stop()
        controller.stop()
    }

    public func makeSettingsView() -> AnyView {
        AnyView(BatterySettingsView(controller: controller) { [weak self] in
            self?.onMenuChanged?()
        })
    }

    public func makeMenuBarItems() -> [NSMenuItem] {
        let cfg = ConfigStore.shared.config.battery
        let snap = controller.snapshot
        var items: [NSMenuItem] = []

        if snap.hasBattery {
            let showBatteryItem = NSMenuItem(
                title: "菜单栏显示当前电量 (\(snap.percentageText))",
                action: #selector(handleToggleShowInMenuBar),
                keyEquivalent: ""
            )
            showBatteryItem.target = self
            showBatteryItem.state = cfg.showInMenuBar ? .on : .off
            items.append(showBatteryItem)

            let effective = controller.effectiveUpperLimit
            let limitText = (controller.isUsingNativeMCLOnlyForLimit && effective != cfg.upperLimit)
                ? "实际 \(effective)% / 原生档位"
                : "上限 \(effective)%"
            let controlItem = NSMenuItem(
                title: "充电限制控制 (\(limitText))",
                action: #selector(handleToggleChargingControl),
                keyEquivalent: ""
            )
            controlItem.target = self
            controlItem.state = cfg.chargingControlEnabled ? .on : .off
            items.append(controlItem)

            if cfg.chargingControlEnabled && snap.isExternalConnected {
                let topUpItem = NSMenuItem(
                    title: controller.isToppingUp ? "取消临时充满至 100%" : "临时充满至 100%",
                    action: #selector(handleToggleTopUp),
                    keyEquivalent: ""
                )
                topUpItem.target = self
                items.append(topUpItem)
            }
        }

        return items
    }

    @objc private func handleToggleShowInMenuBar() {
        ConfigStore.shared.config.battery.showInMenuBar.toggle()
        statusBarController.syncStatusItem()
        onMenuChanged?()
    }

    @objc private func handleToggleChargingControl() {
        let next = !ConfigStore.shared.config.battery.chargingControlEnabled
        controller.setChargingControlEnabled(next) { [weak self] in
            self?.onMenuChanged?()
        }
    }

    @objc private func handleToggleTopUp() {
        controller.toggleTopUpToFull()
        onMenuChanged?()
    }
}
