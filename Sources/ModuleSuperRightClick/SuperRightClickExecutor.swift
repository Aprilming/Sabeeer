import AppKit
import Foundation
import MacSaberCore
import MacSaberShared

@MainActor
public final class SuperRightClickExecutor {
    public static let shared = SuperRightClickExecutor()

    private var cutFilePaths: [String] = []
    private var observer: NSObjectProtocol?

    private init() {}

    public func startListening() {
        stopListening()
        observer = DistributedNotificationCenter.default().addObserver(
            forName: MacSaberConstants.executeActionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let json = (notification.object as? String) ?? (notification.userInfo?["payload"] as? String)
            guard let json,
                  let data = json.data(using: .utf8),
                  let payload = try? JSONDecoder().decode(FinderActionPayload.self, from: data)
            else { return }
            Task { @MainActor in
                self?.execute(payload)
            }
        }
        broadcastCutState()
    }

    public func stopListening() {
        if let observer {
            DistributedNotificationCenter.default().removeObserver(observer)
            self.observer = nil
        }
    }

    public func execute(_ payload: FinderActionPayload) {
        let cfg = ConfigStore.shared.config.superRightClick
        guard cfg.enabled else { return }

        switch payload.kind {
        case .copyPath:
            handleCopyPath(payload, escapeSpaces: cfg.escapeSpacesInPath)
        case .newFile:
            handleNewFile(payload, templates: cfg.newFileTemplates)
        case .openInTerminal:
            handleOpenInTerminal(payload)
        case .airDrop:
            handleAirDrop(payload)
        case .toggleGlobalHiddenFiles:
            handleToggleGlobalHiddenFiles()
        case .toggleFileVisibility:
            handleToggleFileVisibility(payload)
        case .directDelete:
            handleDirectDelete(payload, confirm: cfg.confirmBeforeDirectDelete)
        case .cutFiles:
            handleCutFiles(payload)
        case .pasteCutFiles:
            handlePasteCutFiles(payload)
        case .openWithApp:
            handleOpenWithApp(payload)
        }
    }

    private func handleCopyPath(_ payload: FinderActionPayload, escapeSpaces: Bool) {
        let paths = payload.selectedPaths.isEmpty ? [payload.targetDirectory] : payload.selectedPaths
        let formatted = paths.map { path -> String in
            escapeSpaces ? path.replacingOccurrences(of: " ", with: "\\ ") : path
        }.joined(separator: "\n")

        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(formatted, forType: .string)
    }

    private func handleNewFile(_ payload: FinderActionPayload, templates: [NewFileTemplate]) {
        let dirURL = URL(fileURLWithPath: payload.targetDirectory)
        let ext = payload.argument ?? "txt"
        let template = templates.first(where: { $0.fileExtension.lowercased() == ext.lowercased() })

        let baseName = "未命名"
        let fm = FileManager.default
        var candidate = dirURL.appendingPathComponent("\(baseName).\(ext)")
        var index = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = dirURL.appendingPathComponent("\(baseName) \(index).\(ext)")
            index += 1
        }

        // Check if user placed a custom template file in Templates directory
        let customTemplateURL = MacSaberConstants.templatesDirectory.appendingPathComponent("template.\(ext)")
        do {
            if fm.fileExists(atPath: customTemplateURL.path) {
                try fm.copyItem(at: customTemplateURL, to: candidate)
            } else {
                let content = template?.defaultContent ?? ""
                try content.write(to: candidate, atomically: true, encoding: .utf8)
                if ext.lowercased() == "sh" {
                    try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: candidate.path)
                }
            }
            NSWorkspace.shared.activateFileViewerSelecting([candidate])
        } catch {
            showErrorAlert(title: "新建文件失败", message: error.localizedDescription)
        }
    }

    private func handleOpenInTerminal(_ payload: FinderActionPayload) {
        let appPath = payload.argument ?? "/System/Applications/Utilities/Terminal.app"
        let appURL = URL(fileURLWithPath: appPath)

        var targetDir = payload.targetDirectory
        if let firstSelected = payload.selectedPaths.first {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: firstSelected, isDirectory: &isDir) {
                if isDir.boolValue {
                    targetDir = firstSelected
                } else {
                    targetDir = URL(fileURLWithPath: firstSelected).deletingLastPathComponent().path
                }
            }
        }
        let dirURL = URL(fileURLWithPath: targetDir)

        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open([dirURL], withApplicationAt: appURL, configuration: config) { _, error in
            if error != nil {
                // Fallback to /usr/bin/open -a
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                proc.arguments = ["-a", appPath, targetDir]
                try? proc.run()
            }
        }
    }

    private func handleAirDrop(_ payload: FinderActionPayload) {
        let paths = payload.selectedPaths.isEmpty ? [payload.targetDirectory] : payload.selectedPaths
        let urls = paths.map { URL(fileURLWithPath: $0) }
        guard let service = NSSharingService(named: .sendViaAirDrop) else {
            showErrorAlert(title: "隔空投送不可用", message: "无法初始化系统 AirDrop 服务。")
            return
        }
        if service.canPerform(withItems: urls) {
            service.perform(withItems: urls)
        } else {
            showErrorAlert(title: "无法隔空投送", message: "所选项目不支持通过隔空投送分享。")
        }
    }

    private func handleToggleGlobalHiddenFiles() {
        let current = readFinderShowAllFiles()
        let nextVal = current ? "FALSE" : "TRUE"
        runProcess("/usr/bin/defaults", arguments: ["write", "com.apple.finder", "AppleShowAllFiles", "-bool", nextVal])
        runProcess("/usr/bin/killall", arguments: ["Finder"])
    }

    private func readFinderShowAllFiles() -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        proc.arguments = ["read", "com.apple.finder", "AppleShowAllFiles"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        try? proc.run()
        proc.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        return out == "1" || out == "true" || out == "yes"
    }

    private func handleToggleFileVisibility(_ payload: FinderActionPayload) {
        guard !payload.selectedPaths.isEmpty else { return }
        for path in payload.selectedPaths {
            let url = URL(fileURLWithPath: path)
            let isHidden = (try? url.resourceValues(forKeys: [.isHiddenKey]).isHidden) ?? false
            runProcess("/usr/bin/chflags", arguments: [isHidden ? "nohidden" : "hidden", path])
        }
    }

    private func handleDirectDelete(_ payload: FinderActionPayload, confirm: Bool) {
        guard !payload.selectedPaths.isEmpty else { return }
        if confirm {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "确定要直接彻底删除吗？"
            if payload.selectedPaths.count == 1 {
                let name = URL(fileURLWithPath: payload.selectedPaths[0]).lastPathComponent
                alert.informativeText = "「\(name)」将被永久删除，不会进入废纸篓且无法撤销。"
            } else {
                alert.informativeText = "共 \(payload.selectedPaths.count) 个项目将被永久删除，不会进入废纸篓且无法撤销。"
            }
            alert.addButton(withTitle: "彻底删除")
            alert.addButton(withTitle: "取消")
            if alert.runModal() != .alertFirstButtonReturn {
                return
            }
        }

        let fm = FileManager.default
        var errors: [String] = []
        for path in payload.selectedPaths {
            do {
                try fm.removeItem(atPath: path)
            } catch {
                errors.append("\(URL(fileURLWithPath: path).lastPathComponent): \(error.localizedDescription)")
            }
        }
        if !errors.isEmpty {
            showErrorAlert(title: "部分项目删除失败", message: errors.joined(separator: "\n"))
        }
    }

    private func handleCutFiles(_ payload: FinderActionPayload) {
        guard !payload.selectedPaths.isEmpty else { return }
        cutFilePaths = payload.selectedPaths
        broadcastCutState()
    }

    private func handlePasteCutFiles(_ payload: FinderActionPayload) {
        guard !cutFilePaths.isEmpty else { return }
        let destDir = URL(fileURLWithPath: payload.targetDirectory)
        let fm = FileManager.default
        var errors: [String] = []

        for srcPath in cutFilePaths {
            let srcURL = URL(fileURLWithPath: srcPath)
            guard fm.fileExists(atPath: srcPath) else { continue }
            var destURL = destDir.appendingPathComponent(srcURL.lastPathComponent)
            if srcURL.standardizedFileURL == destURL.standardizedFileURL {
                continue
            }
            // Avoid overwriting existing file by appending suffix
            if fm.fileExists(atPath: destURL.path) {
                let stem = srcURL.deletingPathExtension().lastPathComponent
                let ext = srcURL.pathExtension
                var idx = 2
                while fm.fileExists(atPath: destURL.path) {
                    let name = ext.isEmpty ? "\(stem) \(idx)" : "\(stem) \(idx).\(ext)"
                    destURL = destDir.appendingPathComponent(name)
                    idx += 1
                }
            }
            do {
                try fm.moveItem(at: srcURL, to: destURL)
            } catch {
                errors.append("\(srcURL.lastPathComponent): \(error.localizedDescription)")
            }
        }

        cutFilePaths = []
        broadcastCutState()

        if !errors.isEmpty {
            showErrorAlert(title: "移动部分文件失败", message: errors.joined(separator: "\n"))
        }
    }

    private func handleOpenWithApp(_ payload: FinderActionPayload) {
        guard let appPath = payload.argument else { return }
        let appURL = URL(fileURLWithPath: appPath)
        let paths = payload.selectedPaths.isEmpty ? [payload.targetDirectory] : payload.selectedPaths
        let urls = paths.map { URL(fileURLWithPath: $0) }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open(urls, withApplicationAt: appURL, configuration: config) { _, error in
            if let error {
                Task { @MainActor in
                    self.showErrorAlert(title: "打开应用失败", message: error.localizedDescription)
                }
            }
        }
    }

    private func broadcastCutState() {
        DistributedNotificationCenter.default().postNotificationName(
            MacSaberConstants.clipboardStateDidChangeNotification,
            object: "\(cutFilePaths.count)",
            userInfo: nil,
            deliverImmediately: true
        )
    }

    private func runProcess(_ path: String, arguments: [String]) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = arguments
        try? proc.run()
        proc.waitUntilExit()
    }

    private func showErrorAlert(title: String, message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        alert.runModal()
    }
}
