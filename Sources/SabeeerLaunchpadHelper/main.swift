import AppKit
import Foundation
import MacSaberShared

// SabeeerLaunchpadHelper
//
// This tiny helper is the executable embedded inside the standalone Dock icon
// (`Sabeeer.app/Contents/Helpers/SabeeerLaunchpad.app`). Its Info.plist sets
// `LSBackgroundOnly = true` and it intentionally never touches `NSApplication`,
// so clicking the Dock icon never steals focus from the main app (which would
// otherwise hide the open Launchpad overlay via `didResignActiveNotification`).
//
// Behavior:
// - If Sabeeer is already running: post the distributed toggle notification and exit immediately.
// - If Sabeeer is not running: locate the host `Sabeeer.app` and cold-launch it with `--open-launchpad`.

private let hostBundleID = MacSaberConstants.appBundleID
private let toggleNotification = MacSaberConstants.launchpadToggleNotification
private let openNotification = MacSaberConstants.launchpadOpenNotification

@inline(__always)
private func hostIsRunning() -> Bool {
    !NSRunningApplication
        .runningApplications(withBundleIdentifier: hostBundleID)
        .filter { !$0.isTerminated }
        .isEmpty
}

@inline(__always)
private func postDistributed(_ name: Notification.Name) {
    DistributedNotificationCenter.default().postNotificationName(
        name,
        object: nil,
        userInfo: nil,
        deliverImmediately: true
    )
    // `deliverImmediately` enqueues synchronously with the distributed notification
    // center, but give launchd a brief moment before this process exits.
    usleep(20_000)
}

/// Locates the host `Sabeeer.app` from the embedded helper layout:
/// `Sabeeer.app/Contents/Helpers/SabeeerLaunchpad.app` -> climb 3 levels.
private func locateHostApplication() -> URL? {
    var candidate = Bundle.main.bundleURL
    for _ in 0..<3 {
        candidate = candidate.deletingLastPathComponent()
    }
    if candidate.pathExtension.lowercased() == "app" {
        if let bundle = Bundle(url: candidate), bundle.bundleIdentifier == hostBundleID {
            return candidate
        }
        let infoPlist = candidate.appendingPathComponent("Contents/Info.plist")
        if FileManager.default.fileExists(atPath: infoPlist.path) {
            return candidate
        }
    }
    // Fallback: ask Launch Services for the registered host app (e.g. a relocated copy).
    return NSWorkspace.shared.urlForApplication(withBundleIdentifier: hostBundleID)
}

private func coldLaunchHost(at appURL: URL) -> Never {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.arguments = ["--open-launchpad"]
    configuration.activates = true
    configuration.addsToRecentItems = false

    final class LaunchState: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false
        private var error: Error?

        func complete(_ error: Error?) {
            lock.lock()
            self.error = error
            finished = true
            lock.unlock()
        }

        var isFinished: Bool {
            lock.lock()
            defer { lock.unlock() }
            return finished
        }

        var launchError: Error? {
            lock.lock()
            defer { lock.unlock() }
            return error
        }
    }

    let state = LaunchState()
    NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { _, error in
        state.complete(error)
    }

    let deadline = Date().addingTimeInterval(5)
    while !state.isFinished && Date() < deadline {
        RunLoop.current.run(mode: .common, before: Date().addingTimeInterval(0.02))
    }

    if let error = state.launchError {
        fputs("SabeeerLaunchpadHelper: failed to open host app: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
    exit(0)
}

// MARK: - Entry Point

let arguments = CommandLine.arguments
let notification: Notification.Name = arguments.contains("--open") ? openNotification : toggleNotification

if hostIsRunning() {
    postDistributed(notification)
    exit(0)
}

guard let hostURL = locateHostApplication() else {
    fputs("SabeeerLaunchpadHelper: unable to locate host Sabeeer.app\n", stderr)
    exit(1)
}

coldLaunchHost(at: hostURL)
