import Foundation
import MacSaberShared
import Testing
@testable import ModuleLaunchpad

// MARK: - Test doubles (never touch the real com.apple.dock preferences)

private final class FakeDockPreferences: DockPreferencesAccessing {
    var tiles: [[String: Any]]
    var writeCount = 0
    var reloadCount = 0
    var writeSucceeds = true

    init(tiles: [[String: Any]] = []) {
        self.tiles = tiles
    }

    func readPersistentAppTiles() -> [[String: Any]] {
        tiles
    }

    func writePersistentAppTiles(_ tiles: [[String: Any]]) -> Bool {
        guard writeSucceeds else { return false }
        self.tiles = tiles
        writeCount += 1
        return true
    }

    func reloadDock() {
        reloadCount += 1
    }
}

private let helperAppPath = "/Applications/Sabeeer.app/Contents/Helpers/SabeeerLaunchpad.app"
private let legacyHelperPath = "/Users/tester/Downloads/Sabeeer.app/Contents/Helpers/SabeeerLaunchpad.app"

private func makeHelperURL(_ path: String = helperAppPath) -> URL {
    URL(fileURLWithPath: path, isDirectory: true)
}

private func makeService(
    preferences: FakeDockPreferences,
    helperURL: URL? = makeHelperURL()
) -> LaunchpadDockIconService {
    LaunchpadDockIconService(
        preferences: preferences,
        helperBundleID: MacSaberConstants.launchpadHelperBundleID,
        helperAppURLProvider: { helperURL }
    )
}

private func fileURLString(_ path: String) -> String {
    LaunchpadDockIconService.fileURLString(for: URL(fileURLWithPath: path, isDirectory: true))
}

private func makeTile(
    bundleID: String,
    path: String,
    label: String,
    guid: Int,
    book: Data? = nil
) -> [String: Any] {
    var tileData: [String: Any] = [
        "bundle-identifier": bundleID,
        "dock-extra": NSNumber(value: 0),
        "file-data": [
            "_CFURLString": fileURLString(path),
            "_CFURLStringType": NSNumber(value: 15),
        ] as [String: Any],
        "file-label": label,
        "file-type": NSNumber(value: 41),
        "is-beta": NSNumber(value: 0),
    ]
    if let book {
        tileData["book"] = book
    }
    return [
        "GUID": NSNumber(value: guid),
        "tile-data": tileData,
        "tile-type": "file-tile",
    ]
}

private func makeLaunchpadTile(
    path: String = helperAppPath,
    label: String = "经典启动台",
    guid: Int,
    book: Data? = nil
) -> [String: Any] {
    makeTile(
        bundleID: MacSaberConstants.launchpadHelperBundleID,
        path: path,
        label: label,
        guid: guid,
        book: book
    )
}

private func makeOtherAppTile(name: String, guid: Int) -> [String: Any] {
    makeTile(
        bundleID: "com.example.\(name.lowercased())",
        path: "/Applications/\(name).app",
        label: name,
        guid: guid
    )
}

private func guids(in tiles: [[String: Any]]) -> [Int] {
    tiles.compactMap { ($0["GUID"] as? NSNumber)?.intValue }
}

private func tilePaths(in tiles: [[String: Any]]) -> [String] {
    tiles.compactMap { tile in
        LaunchpadDockIconService.tileFileURL(tile).map { LaunchpadDockIconService.normalizedPath($0) }
    }
}

private func expectSuccess(_ result: Result<Void, LaunchpadDockIconError>, sourceLocation: SourceLocation = #_sourceLocation) {
    switch result {
    case .success:
        break
    case .failure(let error):
        Issue.record("Expected success but got failure: \(error)", sourceLocation: sourceLocation)
    }
}

// MARK: - Tests

struct LaunchpadDockIconServiceTests {
    @Test func installAddsSingleStandardFileTileAndReloadsOnce() {
        let prefs = FakeDockPreferences()
        let service = makeService(preferences: prefs)

        #expect(service.isInstalledInDock() == false)
        #expect(service.isHelperAvailable == true)

        expectSuccess(service.setInstalled(true))

        #expect(prefs.tiles.count == 1)
        #expect(prefs.writeCount == 1)
        #expect(prefs.reloadCount == 1)
        #expect(service.isInstalledInDock() == true)

        let tile = prefs.tiles[0]
        #expect(tile["tile-type"] as? String == "file-tile")
        #expect(LaunchpadDockIconService.tileBundleIdentifier(tile) == MacSaberConstants.launchpadHelperBundleID)
        #expect(LaunchpadDockIconService.tileFileURL(tile).map(LaunchpadDockIconService.normalizedPath) == helperAppPath)
        #expect((tile["tile-data"] as? [String: Any])?["file-label"] as? String == "经典启动台")
        #expect((tile["tile-data"] as? [String: Any])?["file-type"] as? NSNumber == NSNumber(value: 41))
        #expect(LaunchpadDockIconService.tileFileURLString(tile)?.hasSuffix("/") == true)

        // Installing again is a no-op: no write, no Dock restart.
        expectSuccess(service.setInstalled(true))
        #expect(prefs.tiles.count == 1)
        #expect(prefs.writeCount == 1)
        #expect(prefs.reloadCount == 1)
    }

    @Test func uninstallRemovesAllLaunchpadTilesAndReleasesDockOnlyWhenChanged() {
        let prefs = FakeDockPreferences(tiles: [
            makeOtherAppTile(name: "Notes", guid: 11),
            makeLaunchpadTile(guid: 12),
            makeOtherAppTile(name: "Music", guid: 13),
            makeTile(
                bundleID: "com.example.someotherid",
                path: legacyHelperPath,
                label: "Classic Launchpad",
                guid: 14
            ),
        ])
        let service = makeService(preferences: prefs)

        #expect(service.isInstalledInDock() == true)
        expectSuccess(service.setInstalled(false))

        #expect(guids(in: prefs.tiles) == [11, 13])
        #expect(prefs.writeCount == 1)
        #expect(prefs.reloadCount == 1)
        #expect(service.isInstalledInDock() == false)

        // Uninstalling when nothing is installed is a no-op.
        expectSuccess(service.setInstalled(false))
        #expect(prefs.writeCount == 1)
        #expect(prefs.reloadCount == 1)
    }

    @Test func installAppendsAfterExistingAppsWithoutReordering() {
        let prefs = FakeDockPreferences(tiles: [
            makeOtherAppTile(name: "Safari", guid: 1),
            makeOtherAppTile(name: "Notes", guid: 2),
        ])
        let service = makeService(preferences: prefs)

        expectSuccess(service.setInstalled(true))

        #expect(prefs.tiles.count == 3)
        #expect(Array(guids(in: prefs.tiles).prefix(2)) == [1, 2])
        #expect(LaunchpadDockIconService.isLaunchpadTile(prefs.tiles[2], helperBundleID: MacSaberConstants.launchpadHelperBundleID))
        #expect(prefs.writeCount == 1)
        #expect(prefs.reloadCount == 1)
    }

    @Test func installDeduplicatesByBundleIDAndPathWhilePreservingFirstPosition() {
        let staleBook = Data([0x62, 0x6F, 0x6F, 0x6B])
        let prefs = FakeDockPreferences(tiles: [
            makeOtherAppTile(name: "Safari", guid: 21),
            makeLaunchpadTile(path: legacyHelperPath, label: "我的启动台", guid: 22, book: staleBook),
            makeOtherAppTile(name: "Notes", guid: 23),
            makeTile(
                bundleID: "com.example.another",
                path: helperAppPath,
                label: "Duplicate By Path",
                guid: 24
            ),
            makeLaunchpadTile(path: legacyHelperPath, guid: 25),
            makeOtherAppTile(name: "Music", guid: 26),
        ])
        let service = makeService(preferences: prefs)

        expectSuccess(service.setInstalled(true))

        #expect(guids(in: prefs.tiles) == [21, 22, 23, 26])

        let updatedTile = prefs.tiles[1]
        let tileData = updatedTile["tile-data"] as? [String: Any]
        #expect(LaunchpadDockIconService.tileBundleIdentifier(updatedTile) == MacSaberConstants.launchpadHelperBundleID)
        #expect(LaunchpadDockIconService.tileFileURL(updatedTile).map(LaunchpadDockIconService.normalizedPath) == helperAppPath)
        #expect(tileData?["book"] == nil)
        #expect(tileData?["file-label"] as? String == "我的启动台")
        #expect(prefs.writeCount == 1)
        #expect(prefs.reloadCount == 1)
    }

    @Test func reconcileUpdatesStalePathInPlaceAndDropsBookmark() {
        let staleBook = Data([0x62, 0x6F, 0x6F, 0x6B, 0x01])
        let prefs = FakeDockPreferences(tiles: [
            makeOtherAppTile(name: "Safari", guid: 31),
            makeLaunchpadTile(path: legacyHelperPath, guid: 32, book: staleBook),
            makeOtherAppTile(name: "Notes", guid: 33),
        ])
        let service = makeService(preferences: prefs)

        let kept = service.reconcileOnLaunch(desired: true)

        #expect(kept == true)
        #expect(guids(in: prefs.tiles) == [31, 32, 33])
        #expect(tilePaths(in: prefs.tiles) == ["/Applications/Safari.app", helperAppPath, "/Applications/Notes.app"])
        let updatedData = prefs.tiles[1]["tile-data"] as? [String: Any]
        #expect(updatedData?["book"] == nil)
        #expect(prefs.writeCount == 1)
        #expect(prefs.reloadCount == 1)
        #expect(service.isInstalledInDock() == true)
    }

    @Test func reconcileReturnsTrueWithoutReloadWhenPathIsAlreadyCurrent() {
        let prefs = FakeDockPreferences(tiles: [
            makeOtherAppTile(name: "Safari", guid: 41),
            makeLaunchpadTile(guid: 42),
        ])
        let service = makeService(preferences: prefs)

        let kept = service.reconcileOnLaunch(desired: true)

        #expect(kept == true)
        #expect(prefs.writeCount == 0)
        #expect(prefs.reloadCount == 0)
        #expect(guids(in: prefs.tiles) == [41, 42])
    }

    @Test func reconcileRespectsUserDraggingIconOutOfDock() {
        let prefs = FakeDockPreferences(tiles: [
            makeOtherAppTile(name: "Safari", guid: 51),
            makeOtherAppTile(name: "Notes", guid: 52),
        ])
        let service = makeService(preferences: prefs)

        let kept = service.reconcileOnLaunch(desired: true)

        #expect(kept == false)
        #expect(prefs.writeCount == 0)
        #expect(prefs.reloadCount == 0)
        #expect(guids(in: prefs.tiles) == [51, 52])
        #expect(service.isInstalledInDock() == false)
    }

    @Test func reconcileWithDesiredFalseRemovesResidualTile() {
        let prefs = FakeDockPreferences(tiles: [
            makeOtherAppTile(name: "Safari", guid: 61),
            makeLaunchpadTile(guid: 62),
        ])
        let service = makeService(preferences: prefs)

        let kept = service.reconcileOnLaunch(desired: false)

        #expect(kept == false)
        #expect(guids(in: prefs.tiles) == [61])
        #expect(prefs.writeCount == 1)
        #expect(prefs.reloadCount == 1)

        // Already absent: no write, no reload.
        let keptAgain = service.reconcileOnLaunch(desired: false)
        #expect(keptAgain == false)
        #expect(prefs.writeCount == 1)
        #expect(prefs.reloadCount == 1)
    }

    @Test func missingHelperFailsGracefullyInDevelopmentMode() {
        let prefs = FakeDockPreferences(tiles: [makeOtherAppTile(name: "Safari", guid: 71)])
        let service = makeService(preferences: prefs, helperURL: nil)

        #expect(service.isHelperAvailable == false)

        let result = service.setInstalled(true)
        switch result {
        case .success:
            Issue.record("Expected helperAppNotFound failure")
        case .failure(let error):
            #expect(error == .helperAppNotFound)
            #expect(error.errorDescription?.isEmpty == false)
        }

        #expect(prefs.writeCount == 0)
        #expect(prefs.reloadCount == 0)
        #expect(guids(in: prefs.tiles) == [71])

        // Removing a residual icon still works without the helper.
        prefs.tiles = [makeOtherAppTile(name: "Safari", guid: 72), makeLaunchpadTile(guid: 73)]
        expectSuccess(service.setInstalled(false))
        #expect(guids(in: prefs.tiles) == [72])
        #expect(prefs.reloadCount == 1)
    }

    @Test func writeFailureReturnsErrorAndDoesNotRestartDock() {
        let prefs = FakeDockPreferences()
        prefs.writeSucceeds = false
        let service = makeService(preferences: prefs)

        let result = service.setInstalled(true)
        switch result {
        case .success:
            Issue.record("Expected dockPreferencesWriteFailed failure")
        case .failure(let error):
            #expect(error == .dockPreferencesWriteFailed)
            #expect(error.errorDescription?.isEmpty == false)
        }

        #expect(prefs.tiles.isEmpty)
        #expect(prefs.writeCount == 0)
        #expect(prefs.reloadCount == 0)
        #expect(service.isInstalledInDock() == false)
    }

    @Test func tileMatchingUsesBundleIdentifierOrPathSuffix() {
        let bundleID = MacSaberConstants.launchpadHelperBundleID

        let byBundleID = makeLaunchpadTile(path: "/tmp/SomewhereElse/SabeeerLaunchpad.app", guid: 81)
        #expect(LaunchpadDockIconService.isLaunchpadTile(byBundleID, helperBundleID: bundleID))

        let byPath = makeTile(
            bundleID: "com.example.unknown",
            path: "/Applications/Sabeeer.app/Contents/Helpers/SabeeerLaunchpad.app",
            label: "经典启动台",
            guid: 82
        )
        #expect(LaunchpadDockIconService.isLaunchpadTile(byPath, helperBundleID: bundleID))

        let otherApp = makeOtherAppTile(name: "Safari", guid: 83)
        #expect(LaunchpadDockIconService.isLaunchpadTile(otherApp, helperBundleID: bundleID) == false)

        // A tile with a broken/missing URL does not crash matching.
        let malformed: [String: Any] = ["GUID": NSNumber(value: 84), "tile-type": "file-tile", "tile-data": [String: Any]()]
        #expect(LaunchpadDockIconService.isLaunchpadTile(malformed, helperBundleID: bundleID) == false)
    }

    @Test func makeFileTileGeneratesUniqueGUIDAndEncodesSpaces() {
        let pathWithSpaces = "/Applications/My Apps/Sabeeer.app/Contents/Helpers/SabeeerLaunchpad.app"
        let helperURL = URL(fileURLWithPath: pathWithSpaces, isDirectory: true)
        let existing = [["GUID": NSNumber(value: 100_000_000)], ["GUID": NSNumber(value: 100_000_001)]]

        let tile = LaunchpadDockIconService.makeFileTile(
            helperURL: helperURL,
            bundleID: MacSaberConstants.launchpadHelperBundleID,
            label: "经典启动台",
            existingTiles: existing
        )

        let guid = (tile["GUID"] as? NSNumber)?.intValue ?? -1
        #expect(guid >= 100_000_000)
        #expect(guid != 100_000_000 && guid != 100_000_001)
        let rawURLString = LaunchpadDockIconService.tileFileURLString(tile) ?? ""
        #expect(rawURLString.contains("My%20Apps"))
        #expect(LaunchpadDockIconService.tileFileURL(tile).map(LaunchpadDockIconService.normalizedPath) == pathWithSpaces)
    }

    @Test func helperAppURLResolutionForBundledAndUnbundledHosts() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("SabeeerLaunchpadHelperTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let hostApp = tempRoot.appendingPathComponent("Sabeeer.app", isDirectory: true)
        let helperDir = hostApp
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Helpers", isDirectory: true)
            .appendingPathComponent("SabeeerLaunchpad.app", isDirectory: true)
        try FileManager.default.createDirectory(at: helperDir, withIntermediateDirectories: true)

        let resolved = LaunchpadDockIconService.helperAppURL(inHostBundle: hostApp)
        #expect(resolved?.standardizedFileURL.path == helperDir.standardizedFileURL.path)

        // Non-.app host (e.g. `swift run` from .build/debug) degrades gracefully to nil.
        let nonBundle = tempRoot.appendingPathComponent("debug", isDirectory: true)
        try FileManager.default.createDirectory(at: nonBundle, withIntermediateDirectories: true)
        #expect(LaunchpadDockIconService.helperAppURL(inHostBundle: nonBundle) == nil)

        // Missing helper inside an app bundle also returns nil.
        let hostWithoutHelper = tempRoot.appendingPathComponent("Other.app", isDirectory: true)
        try FileManager.default.createDirectory(at: hostWithoutHelper, withIntermediateDirectories: true)
        #expect(LaunchpadDockIconService.helperAppURL(inHostBundle: hostWithoutHelper) == nil)
    }
}
