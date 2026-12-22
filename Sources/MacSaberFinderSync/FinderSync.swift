import Cocoa
import FinderSync

@objc(MacSaberFinderSync)
class MacSaberFinderSync: FIFinderSync {
    private var config: SuperRightClickConfig = SuperRightClickConfig()
    private var cutCount: Int = 0
    private let configDefaultsKey = "Sabeeer.cachedSuperRightClickConfig"
    private var actionTags: [Int: ActionTag] = [:]
    private var nextTagID: Int = 1000

    override init() {
        super.init()
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath: "/")]
        loadConfig()
        observeHostUpdates()
        requestLatestConfigFromHost()
    }

    private func loadConfig() {
        // 1. Try direct config file first (if readable)
        if let data = try? Data(contentsOf: MacSaberConstants.configFileURL),
           let appConfig = try? JSONDecoder().decode(AppConfig.self, from: data) {
            self.config = appConfig.superRightClick
            return
        }
        // 2. Fallback to cached UserDefaults synced via DistributedNotificationCenter
        if let json = UserDefaults.standard.string(forKey: configDefaultsKey),
           let data = json.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(SuperRightClickConfig.self, from: data) {
            self.config = decoded
        }
    }

    private func observeHostUpdates() {
        DistributedNotificationCenter.default().addObserver(
            forName: MacSaberConstants.configDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let json = (notification.object as? String) ?? (notification.userInfo?["superRightClickConfig"] as? String),
                  let data = json.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode(SuperRightClickConfig.self, from: data)
            else { return }
            self?.config = decoded
            UserDefaults.standard.set(json, forKey: self?.configDefaultsKey ?? "")
        }

        DistributedNotificationCenter.default().addObserver(
            forName: MacSaberConstants.clipboardStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            if let str = notification.object as? String, let count = Int(str) {
                self?.cutCount = count
            } else if let count = notification.userInfo?["count"] as? Int {
                self?.cutCount = count
            }
        }
    }

    private func requestLatestConfigFromHost() {
        DistributedNotificationCenter.default().postNotificationName(
            MacSaberConstants.requestConfigNotification,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    private func registerAction(_ tag: ActionTag) -> Int {
        let id = nextTagID
        nextTagID += 1
        actionTags[id] = tag
        return id
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        guard config.enabled else { return nil }
        guard menuKind == .contextualMenuForItems || menuKind == .contextualMenuForContainer else {
            return nil
        }

        // Reset tag lookup table for this menu invocation
        actionTags.removeAll(keepingCapacity: true)
        nextTagID = 1000

        let menu = NSMenu(title: "Sabeeer")
        let selectedURLs = FIFinderSyncController.default().selectedItemURLs() ?? []
        let hasSelection = (menuKind == .contextualMenuForItems) && !selectedURLs.isEmpty

        for kind in SuperRightClickConfig.normalizedOrder(config.menuOrder) {
            switch kind {
            case .newFile:
                guard config.showNewFile else { continue }
                let enabledTemplates = config.newFileTemplates.filter(\.isEnabled)
                guard !enabledTemplates.isEmpty else { continue }
                let newFileItem = NSMenuItem(title: "新建文件", action: nil, keyEquivalent: "")
                newFileItem.image = NSImage(systemSymbolName: "doc.badge.plus", accessibilityDescription: nil)
                let sub = NSMenu(title: "新建文件")
                for tpl in enabledTemplates {
                    let item = NSMenuItem(title: tpl.name, action: #selector(handleAction(_:)), keyEquivalent: "")
                    item.target = self
                    item.tag = registerAction(ActionTag(kind: .newFile, argument: tpl.fileExtension))
                    sub.addItem(item)
                }
                newFileItem.submenu = sub
                menu.addItem(newFileItem)

            case .openInTerminal:
                guard config.showOpenInTerminal else { continue }
                let terminals = config.terminalApps.filter(\.isEnabled)
                if terminals.count == 1, let single = terminals.first {
                    let item = NSMenuItem(title: "在 \(single.name) 中打开", action: #selector(handleAction(_:)), keyEquivalent: "")
                    item.target = self
                    item.image = appIcon(at: single.bundlePath) ?? NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)
                    item.tag = registerAction(ActionTag(kind: .openInTerminal, argument: single.bundlePath))
                    menu.addItem(item)
                } else if terminals.count > 1 {
                    let termRoot = NSMenuItem(title: "在终端中打开", action: nil, keyEquivalent: "")
                    termRoot.image = NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)
                    let sub = NSMenu(title: "在终端中打开")
                    for term in terminals {
                        let item = NSMenuItem(title: term.name, action: #selector(handleAction(_:)), keyEquivalent: "")
                        item.target = self
                        item.image = appIcon(at: term.bundlePath)
                        item.tag = registerAction(ActionTag(kind: .openInTerminal, argument: term.bundlePath))
                        sub.addItem(item)
                    }
                    termRoot.submenu = sub
                    menu.addItem(termRoot)
                }

            case .copyPath:
                guard config.showCopyPath else { continue }
                let item = NSMenuItem(title: "复制路径", action: #selector(handleAction(_:)), keyEquivalent: "")
                item.target = self
                item.image = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: nil)
                item.tag = registerAction(ActionTag(kind: .copyPath, argument: nil))
                menu.addItem(item)

            case .openWithApps:
                guard config.showOpenWithApps else { continue }
                let apps = config.openWithApps.filter(\.isEnabled)
                guard !apps.isEmpty else { continue }
                let root = NSMenuItem(title: "其他应用打开", action: nil, keyEquivalent: "")
                root.image = NSImage(systemSymbolName: "arrow.up.forward.app", accessibilityDescription: nil)
                let sub = NSMenu(title: "其他应用打开")
                for app in apps {
                    let item = NSMenuItem(title: app.name, action: #selector(handleAction(_:)), keyEquivalent: "")
                    item.target = self
                    item.image = appIcon(at: app.bundlePath)
                    item.tag = registerAction(ActionTag(kind: .openWithApp, argument: app.bundlePath))
                    sub.addItem(item)
                }
                root.submenu = sub
                menu.addItem(root)

            case .cutAndPaste:
                guard config.showCutAndPaste else { continue }
                if hasSelection {
                    let cutItem = NSMenuItem(title: "剪切", action: #selector(handleAction(_:)), keyEquivalent: "")
                    cutItem.target = self
                    cutItem.image = NSImage(systemSymbolName: "scissors", accessibilityDescription: nil)
                    cutItem.tag = registerAction(ActionTag(kind: .cutFiles, argument: nil))
                    menu.addItem(cutItem)
                }
                if cutCount > 0 {
                    let pasteItem = NSMenuItem(title: "粘贴到此处（移动 \(cutCount) 项）", action: #selector(handleAction(_:)), keyEquivalent: "")
                    pasteItem.target = self
                    pasteItem.image = NSImage(systemSymbolName: "doc.on.clipboard.fill", accessibilityDescription: nil)
                    pasteItem.tag = registerAction(ActionTag(kind: .pasteCutFiles, argument: nil))
                    menu.addItem(pasteItem)
                }

            case .airDrop:
                guard config.showAirDrop && hasSelection else { continue }
                let item = NSMenuItem(title: "隔空投送", action: #selector(handleAction(_:)), keyEquivalent: "")
                item.target = self
                item.image = NSImage(systemSymbolName: "airplayaudio", accessibilityDescription: nil)
                item.tag = registerAction(ActionTag(kind: .airDrop, argument: nil))
                menu.addItem(item)

            case .toggleFileVisibility:
                guard config.showToggleFileVisibility && hasSelection else { continue }
                let item = NSMenuItem(title: "隐藏 / 显示选中文件", action: #selector(handleAction(_:)), keyEquivalent: "")
                item.target = self
                item.image = NSImage(systemSymbolName: "eye.slash", accessibilityDescription: nil)
                item.tag = registerAction(ActionTag(kind: .toggleFileVisibility, argument: nil))
                menu.addItem(item)

            case .toggleHidden:
                guard config.showToggleHidden else { continue }
                let item = NSMenuItem(title: "显示 / 隐藏所有隐藏文件", action: #selector(handleAction(_:)), keyEquivalent: "")
                item.target = self
                item.image = NSImage(systemSymbolName: "eye", accessibilityDescription: nil)
                item.tag = registerAction(ActionTag(kind: .toggleGlobalHiddenFiles, argument: nil))
                menu.addItem(item)

            case .directDelete:
                guard config.showDirectDelete && hasSelection else { continue }
                let item = NSMenuItem(title: "直接删除", action: #selector(handleAction(_:)), keyEquivalent: "")
                item.target = self
                item.image = NSImage(systemSymbolName: "trash.slash", accessibilityDescription: nil)
                item.tag = registerAction(ActionTag(kind: .directDelete, argument: nil))
                menu.addItem(item)
            }
        }

        return menu
    }

    @objc private func handleAction(_ sender: NSMenuItem) {
        guard let tag = actionTags[sender.tag] else { return }
        let selectedURLs = FIFinderSyncController.default().selectedItemURLs() ?? []
        let targetDir = FIFinderSyncController.default().targetedURL()?.path
            ?? selectedURLs.first?.deletingLastPathComponent().path
            ?? NSHomeDirectory()
        let selected = selectedURLs.map(\.path)

        let payload = FinderActionPayload(
            kind: tag.kind,
            targetDirectory: targetDir,
            selectedPaths: selected,
            argument: tag.argument
        )

        guard let data = try? JSONEncoder().encode(payload) else { return }

        // Primary sandbox-safe IPC: custom URL scheme (automatically wakes host app too)
        let base64url = data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")

        if let actionURL = URL(string: "\(MacSaberConstants.urlScheme)://action?p=\(base64url)") {
            NSWorkspace.shared.open(actionURL)
            return
        }

        // Fallback: DistributedNotification with `object` (nil userInfo for sandbox compatibility)
        if let json = String(data: data, encoding: .utf8) {
            ensureHostAppRunning()
            DistributedNotificationCenter.default().postNotificationName(
                MacSaberConstants.executeActionNotification,
                object: json,
                userInfo: nil,
                deliverImmediately: true
            )
        }
    }

    private func ensureHostAppRunning() {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: MacSaberConstants.appBundleID)
        guard running.isEmpty else { return }
        // Host app is 3 levels up from Contents/PlugIns/MacSaberFinderSync.appex
        let hostAppURL = Bundle.main.bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false
        NSWorkspace.shared.openApplication(at: hostAppURL, configuration: cfg, completionHandler: nil)
    }

    private func appIcon(at path: String) -> NSImage? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let img = NSWorkspace.shared.icon(forFile: path)
        img.size = NSSize(width: 16, height: 16)
        return img
    }
}

private final class ActionTag: NSObject {
    let kind: FinderActionKind
    let argument: String?

    init(kind: FinderActionKind, argument: String?) {
        self.kind = kind
        self.argument = argument
    }
}
