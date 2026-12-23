import AppKit
import Combine
import Foundation
import MacSaberCore
import MacSaberShared

@MainActor
public final class LaunchpadStore: ObservableObject {
    public static let shared = LaunchpadStore()

    @Published public private(set) var installedApps: [String: LaunchpadAppInfo] = [:]
    @Published public private(set) var scenes: [LaunchpadScene] = []
    @Published public var activeSceneID: UUID = UUID()
    @Published public var currentPageIndex: Int = 0
    @Published public var openFolderID: UUID? = nil
    @Published public var searchQuery: String = "" {
        didSet {
            selectedSearchIndex = 0
            invalidateFilteredAppsCache()
        }
    }
    @Published public var selectedSearchIndex: Int = 0
    @Published public private(set) var isScanning: Bool = false

    private var watcher: LaunchpadDirectoryWatcher?
    private var configCancellables = Set<AnyCancellable>()
    private var hasInitialized = false
    private var cachedFilteredApps: [LaunchpadAppInfo]?
    private var cachedFilteredQuery: String = ""
    private nonisolated static let persistenceQueue = DispatchQueue(
        label: "com.ming.sabeeer.launchpad.persistence",
        qos: .utility
    )
    private var pendingLayoutSaveWorkItem: DispatchWorkItem?

    private init() {
        loadLayoutsFromDisk()
        observeConfigChanges()
    }

    public var config: LaunchpadConfig {
        ConfigStore.shared.config.launchpad
    }

    public var pageCapacity: Int {
        max(1, config.rows * config.columns)
    }

    public var hiddenAppPathSet: Set<String> {
        Set(config.hiddenApps.map(\.bundlePath))
    }

    public var activeSceneIndex: Int {
        if let idx = scenes.firstIndex(where: { $0.id == activeSceneID }) {
            return idx
        }
        return 0
    }

    public var activeScene: LaunchpadScene {
        if scenes.indices.contains(activeSceneIndex) {
            return scenes[activeSceneIndex]
        }
        let fallback = LaunchpadScene(name: "默认", pages: [LaunchpadPage()])
        return fallback
    }

    public var currentPages: [LaunchpadPage] {
        activeScene.pages.isEmpty ? [LaunchpadPage()] : activeScene.pages
    }

    public var openFolder: LaunchpadFolder? {
        guard let folderID = openFolderID else { return nil }
        for page in currentPages {
            for item in page.items {
                if case .folder(let folder) = item, folder.id == folderID {
                    return folder
                }
            }
        }
        return nil
    }

    private func invalidateFilteredAppsCache() {
        cachedFilteredApps = nil
        cachedFilteredQuery = ""
    }

    public var filteredApps: [LaunchpadAppInfo] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return [] }
        if let cached = cachedFilteredApps, cachedFilteredQuery == query {
            return cached
        }
        let hidden = hiddenAppPathSet
        let scored: [(LaunchpadAppInfo, Int)] = installedApps.values.compactMap { app in
            guard !hidden.contains(app.id) else { return nil }
            guard let score = app.searchScore(for: query) else { return nil }
            return (app, score)
        }
        let result = scored
            .sorted { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                return lhs.0.displayName.localizedStandardCompare(rhs.0.displayName) == .orderedAscending
            }
            .map(\.0)
        cachedFilteredQuery = query
        cachedFilteredApps = result
        return result
    }

    // MARK: - Lifecycle & App Scanning

    public func ensureStarted() {
        if !hasInitialized {
            hasInitialized = true
            startWatcher()
            refreshInstalledApps()
        }
    }

    public func stopWatcher() {
        watcher?.stop()
        watcher = nil
    }

    public func startWatcher(customLocationsOverride: [String]? = nil) {
        if watcher == nil {
            watcher = LaunchpadDirectoryWatcher { [weak self] in
                self?.refreshInstalledApps()
            }
        }
        let dirs = LaunchpadAppScanner.defaultSearchDirectories + (customLocationsOverride ?? config.customAppLocations)
        watcher?.watch(directories: dirs)
    }

    private var scanGeneration: UInt64 = 0
    private var scanTask: Task<Void, Never>?
    private var prewarmTask: Task<Void, Never>?

    public func refreshInstalledApps(customLocationsOverride: [String]? = nil, completion: (() -> Void)? = nil) {
        let customLocations = customLocationsOverride ?? config.customAppLocations
        scanGeneration &+= 1
        let generation = scanGeneration
        scanTask?.cancel()
        prewarmTask?.cancel()
        isScanning = true

        scanTask = Task.detached(priority: .userInitiated) { [weak self] in
            let apps = LaunchpadAppScanner.scanInstalledApps(customLocations: customLocations)
            guard !Task.isCancelled else { return }
            let pathsToPrewarm = apps.map(\.bundlePath)
            await MainActor.run { [weak self] in
                guard let self, self.scanGeneration == generation else { return }
                var dict: [String: LaunchpadAppInfo] = [:]
                dict.reserveCapacity(apps.count)
                for app in apps {
                    dict[app.id] = app
                }
                self.installedApps = dict
                self.invalidateFilteredAppsCache()
                self.reconcileAllScenes()
                self.isScanning = false
                completion?()

                // Prewarm icon bitmaps asynchronously after publishing results so UI refresh is never blocked.
                self.prewarmTask?.cancel()
                self.prewarmTask = Task.detached(priority: .utility) {
                    LaunchpadIconCache.shared.prewarm(paths: pathsToPrewarm) {
                        !Task.isCancelled
                    }
                }
            }
        }
    }

    private func observeConfigChanges() {
        ConfigStore.shared.$config
            .map(\.launchpad.customAppLocations)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] newLocations in
                self?.startWatcher(customLocationsOverride: newLocations)
                self?.refreshInstalledApps(customLocationsOverride: newLocations)
            }
            .store(in: &configCancellables)

        ConfigStore.shared.$config
            .map { ($0.launchpad.rows, $0.launchpad.columns, $0.launchpad.freeLayout) }
            .removeDuplicates { $0 == $1 }
            .dropFirst()
            .sink { [weak self] rows, cols, freeLayout in
                let cap = max(1, rows * cols)
                self?.reflowAllScenesForGridCapacity(capacityOverride: cap, freeLayoutOverride: freeLayout)
            }
            .store(in: &configCancellables)

        ConfigStore.shared.$config
            .map(\.launchpad.freeLayout)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] freeLayout in
                self?.handleFreeLayoutToggle(freeLayout)
            }
            .store(in: &configCancellables)

        ConfigStore.shared.$config
            .map(\.launchpad.hiddenApps)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] newHiddenApps in
                self?.invalidateFilteredAppsCache()
                self?.reconcileAllScenes(hiddenPathsOverride: Set(newHiddenApps.map(\.bundlePath)))
            }
            .store(in: &configCancellables)
    }

    // MARK: - Persistence

    private func ensureDirectory() {
        try? FileManager.default.createDirectory(
            at: MacSaberConstants.launchpadDirectory,
            withIntermediateDirectories: true
        )
    }

    private func loadLayoutsFromDisk() {
        let url = MacSaberConstants.launchpadLayoutsFileURL
        if let data = try? Data(contentsOf: url),
           let doc = try? JSONDecoder().decode(LaunchpadLayoutDocument.self, from: data),
           !doc.scenes.isEmpty {
            self.scenes = doc.scenes
            if doc.scenes.contains(where: { $0.id == doc.activeSceneID }) {
                self.activeSceneID = doc.activeSceneID
            } else {
                self.activeSceneID = doc.scenes[0].id
            }
        } else {
            let defaultScene = LaunchpadScene(name: "默认", pages: [LaunchpadPage()])
            self.scenes = [defaultScene]
            self.activeSceneID = defaultScene.id
        }
    }

    public func saveLayoutsToDisk() {
        let doc = LaunchpadLayoutDocument(
            version: 1,
            activeSceneID: activeSceneID,
            scenes: scenes
        )
        let dir = MacSaberConstants.launchpadDirectory
        let targetURL = MacSaberConstants.launchpadLayoutsFileURL
        pendingLayoutSaveWorkItem?.cancel()
        let work = DispatchWorkItem {
            Self.writeLayoutDocumentSync(doc, directory: dir, url: targetURL)
        }
        pendingLayoutSaveWorkItem = work
        Self.persistenceQueue.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    /// Flushes any pending debounced layout save synchronously (called on app termination).
    public func flushLayoutSaveSync() {
        guard pendingLayoutSaveWorkItem != nil else { return }
        pendingLayoutSaveWorkItem?.cancel()
        pendingLayoutSaveWorkItem = nil
        let doc = LaunchpadLayoutDocument(
            version: 1,
            activeSceneID: activeSceneID,
            scenes: scenes
        )
        let dir = MacSaberConstants.launchpadDirectory
        let targetURL = MacSaberConstants.launchpadLayoutsFileURL
        Self.persistenceQueue.sync {
            Self.writeLayoutDocumentSync(doc, directory: dir, url: targetURL)
        }
    }

    private nonisolated static func writeLayoutDocumentSync(
        _ doc: LaunchpadLayoutDocument,
        directory: URL,
        url: URL
    ) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(doc) {
            try? data.write(to: url, options: .atomic)
        }
    }

    // MARK: - Default Layout Generation & Reconciliation

    private func buildDefaultPages(hiddenOverride: Set<String>? = nil) -> [LaunchpadPage] {
        let hidden = hiddenOverride ?? hiddenAppPathSet
        let visibleApps = installedApps.values.filter { !hidden.contains($0.id) }

        let applePriorityOrder: [String] = [
            "com.apple.AppStore",
            "com.apple.systempreferences",
            "com.apple.Safari",
            "com.apple.mail",
            "com.apple.AddressBook",
            "com.apple.iCal",
            "com.apple.reminders",
            "com.apple.Notes",
            "com.apple.TV",
            "com.apple.Music",
            "com.apple.podcasts",
            "com.apple.Photos",
            "com.apple.MobileSMS",
            "com.apple.FaceTime",
            "com.apple.Maps",
            "com.apple.weather",
            "com.apple.clock",
            "com.apple.calculator",
            "com.apple.freeform",
            "com.apple.ScreenContinuity",
        ]
        let priorityMap = Dictionary(uniqueKeysWithValues: applePriorityOrder.enumerated().map { ($0.element.lowercased(), $0.offset) })

        var utilityApps: [LaunchpadAppInfo] = []
        var systemApps: [LaunchpadAppInfo] = []
        var thirdPartyApps: [LaunchpadAppInfo] = []

        for app in visibleApps {
            if app.isSystemUtility {
                utilityApps.append(app)
            } else if app.bundlePath.hasPrefix("/System/") || priorityMap[app.bundleID.lowercased()] != nil {
                systemApps.append(app)
            } else {
                thirdPartyApps.append(app)
            }
        }

        systemApps.sort { lhs, rhs in
            let lp = priorityMap[lhs.bundleID.lowercased()] ?? Int.max
            let rp = priorityMap[rhs.bundleID.lowercased()] ?? Int.max
            if lp != rp { return lp < rp }
            return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
        }
        utilityApps.sort { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        thirdPartyApps.sort { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }

        var allItems: [LaunchpadGridItem] = systemApps.map { .app($0.id) }
        if utilityApps.count >= 2 {
            allItems.append(.folder(LaunchpadFolder(name: "其他", apps: utilityApps.map(\.id))))
        } else {
            allItems.append(contentsOf: utilityApps.map { .app($0.id) })
        }
        allItems.append(contentsOf: thirdPartyApps.map { .app($0.id) })

        return paginateItems(allItems, capacity: pageCapacity)
    }

    private func paginateItems(_ items: [LaunchpadGridItem], capacity: Int) -> [LaunchpadPage] {
        let cap = max(capacity, 1)
        if items.isEmpty {
            return [LaunchpadPage()]
        }
        var pages: [LaunchpadPage] = []
        var idx = 0
        while idx < items.count {
            let end = min(idx + cap, items.count)
            pages.append(LaunchpadPage(items: Array(items[idx..<end])))
            idx = end
        }
        return pages
    }

    private func reconcileAllScenes(
        hiddenPathsOverride: Set<String>? = nil,
        freeLayoutOverride: Bool? = nil,
        capacityOverride: Int? = nil
    ) {
        guard !installedApps.isEmpty else { return }
        if scenes.isEmpty {
            let scene = LaunchpadScene(name: "默认", pages: buildDefaultPages(hiddenOverride: hiddenPathsOverride))
            scenes = [scene]
            activeSceneID = scene.id
            saveLayoutsToDisk()
            return
        }

        let hidden = hiddenPathsOverride ?? hiddenAppPathSet
        let freeLayout = freeLayoutOverride ?? config.freeLayout
        let cap = capacityOverride ?? pageCapacity

        for sIdx in scenes.indices {
            // If scene has never been populated yet (brand new default empty page), seed with classic default layout!
            let totalNonEmpty = scenes[sIdx].pages.reduce(0) { $0 + $1.nonEmptyCount }
            if totalNonEmpty == 0 {
                scenes[sIdx].pages = buildDefaultPages(hiddenOverride: hidden)
                continue
            }

            var seenAppKeys = Set<String>()
            var updatedPages: [LaunchpadPage] = []

            for page in scenes[sIdx].pages {
                var newItems: [LaunchpadGridItem] = []
                for item in page.items {
                    switch item {
                    case .app(let path):
                        if installedApps[path] != nil && !hidden.contains(path) && !seenAppKeys.contains(path) {
                            seenAppKeys.insert(path)
                            newItems.append(.app(path))
                        } else if freeLayout {
                            newItems.append(.empty(UUID()))
                        }
                    case .folder(var folder):
                        var validApps: [String] = []
                        for path in folder.apps {
                            if installedApps[path] != nil && !hidden.contains(path) && !seenAppKeys.contains(path) {
                                seenAppKeys.insert(path)
                                validApps.append(path)
                            }
                        }
                        if validApps.count >= 2 {
                            folder.apps = validApps
                            newItems.append(.folder(folder))
                        } else if let sole = validApps.first {
                            newItems.append(.app(sole))
                        } else if freeLayout {
                            newItems.append(.empty(UUID()))
                        }
                    case .empty(let id):
                        if freeLayout {
                            newItems.append(.empty(id))
                        }
                    }
                }

                if freeLayout {
                    trimTrailingEmpties(&newItems)
                }
                if !newItems.isEmpty {
                    updatedPages.append(LaunchpadPage(id: page.id, items: newItems))
                }
            }

            // Append newly installed (or newly unhidden) apps not yet placed in this scene
            let missingApps = installedApps.values
                .filter { !hidden.contains($0.id) && !seenAppKeys.contains($0.id) }
                .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }

            for app in missingApps {
                appendItem(.app(app.id), to: &updatedPages, capacity: cap, freeLayout: freeLayout)
            }

            if updatedPages.isEmpty {
                updatedPages = [LaunchpadPage()]
            }
            scenes[sIdx].pages = reflowPages(updatedPages, capacity: cap, freeLayout: freeLayout)
        }

        clampCurrentPageIndex()
        validateOpenFolder()
        saveLayoutsToDisk()
    }

    private func appendItem(
        _ item: LaunchpadGridItem,
        to pages: inout [LaunchpadPage],
        capacity: Int,
        freeLayout: Bool
    ) {
        if pages.isEmpty {
            pages.append(LaunchpadPage(items: [item]))
            return
        }
        let lastIdx = pages.count - 1
        if freeLayout {
            if let emptyIdx = pages[lastIdx].items.firstIndex(where: { $0.isEmpty }) {
                pages[lastIdx].items[emptyIdx] = item
                return
            }
        }
        if pages[lastIdx].items.count < capacity {
            pages[lastIdx].items.append(item)
        } else {
            pages.append(LaunchpadPage(items: [item]))
        }
    }

    private func reflowAllScenesForGridCapacity(capacityOverride: Int? = nil, freeLayoutOverride: Bool? = nil) {
        let cap = capacityOverride ?? pageCapacity
        let freeLayout = freeLayoutOverride ?? config.freeLayout
        for sIdx in scenes.indices {
            scenes[sIdx].pages = reflowPages(scenes[sIdx].pages, capacity: cap, freeLayout: freeLayout)
        }
        clampCurrentPageIndex()
        saveLayoutsToDisk()
    }

    private func reflowPages(_ pages: [LaunchpadPage], capacity: Int, freeLayout: Bool) -> [LaunchpadPage] {
        let cap = max(capacity, 1)
        var result: [LaunchpadPage] = []
        var overflow: [LaunchpadGridItem] = []

        for page in pages {
            var items = overflow + page.items
            overflow.removeAll()
            if !freeLayout {
                items.removeAll { $0.isEmpty }
            } else {
                trimTrailingEmpties(&items)
            }
            while items.count > cap {
                if freeLayout, let emptyIdx = items.lastIndex(where: { $0.isEmpty }) {
                    items.remove(at: emptyIdx)
                } else {
                    let spilled = Array(items[cap...]).filter { !$0.isEmpty }
                    items = Array(items[..<cap])
                    overflow = spilled + overflow
                    break
                }
            }
            if !items.isEmpty {
                result.append(LaunchpadPage(id: page.id, items: items))
            }
        }

        while !overflow.isEmpty {
            let take = min(cap, overflow.count)
            let chunk = Array(overflow[..<take])
            overflow.removeFirst(take)
            result.append(LaunchpadPage(items: chunk))
        }

        if result.isEmpty {
            result = [LaunchpadPage()]
        }
        return result
    }

    private func handleFreeLayoutToggle(_ enabled: Bool) {
        if !enabled {
            // Turning off Free Layout removes empty placeholders and compacts within each page.
            for sIdx in scenes.indices {
                var newPages: [LaunchpadPage] = []
                for page in scenes[sIdx].pages {
                    let compacted = page.items.filter { !$0.isEmpty }
                    if !compacted.isEmpty {
                        newPages.append(LaunchpadPage(id: page.id, items: compacted))
                    }
                }
                if newPages.isEmpty {
                    newPages = [LaunchpadPage()]
                }
                scenes[sIdx].pages = newPages
            }
            clampCurrentPageIndex()
            saveLayoutsToDisk()
        }
    }

    private func trimTrailingEmpties(_ items: inout [LaunchpadGridItem]) {
        while let last = items.last, last.isEmpty {
            items.removeLast()
        }
    }

    private func clampCurrentPageIndex() {
        let maxPage = max(0, currentPages.count - 1)
        if currentPageIndex > maxPage {
            currentPageIndex = maxPage
        }
        if currentPageIndex < 0 {
            currentPageIndex = 0
        }
    }

    private func validateOpenFolder() {
        if let openID = openFolderID {
            let stillExists = currentPages.contains { page in
                page.items.contains { item in
                    if case .folder(let f) = item, f.id == openID { return true }
                    return false
                }
            }
            if !stillExists {
                openFolderID = nil
            }
        }
    }

    private func mutateActiveScene(_ block: (inout LaunchpadScene) -> Void) {
        guard !scenes.isEmpty else { return }
        let idx = activeSceneIndex
        var updated = scenes[idx]
        block(&updated)
        scenes[idx] = updated
        clampCurrentPageIndex()
        validateOpenFolder()
        saveLayoutsToDisk()
    }

    // MARK: - Navigation & Launching

    public func goToPreviousPage() {
        guard openFolderID == nil else { return }
        if currentPageIndex > 0 {
            currentPageIndex -= 1
        }
    }

    public func goToNextPage() {
        guard openFolderID == nil else { return }
        if currentPageIndex < currentPages.count - 1 {
            currentPageIndex += 1
        }
    }

    public func goToPage(_ index: Int) {
        let clamped = min(max(index, 0), max(0, currentPages.count - 1))
        currentPageIndex = clamped
    }

    public func ensureTrailingPageForDrag() -> Int {
        var newIndex = currentPages.count - 1
        mutateActiveScene { scene in
            if let last = scene.pages.last, last.nonEmptyCount > 0 {
                scene.pages.append(LaunchpadPage())
            }
            newIndex = max(0, scene.pages.count - 1)
        }
        return newIndex
    }

    public func removeTrailingEmptyPages() {
        mutateActiveScene { scene in
            while scene.pages.count > 1, let last = scene.pages.last, last.nonEmptyCount == 0 {
                scene.pages.removeLast()
            }
        }
    }

    public func launchApp(path: String) {
        let url = URL(fileURLWithPath: path)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in }
    }

    public func revealAppInFinder(path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    // MARK: - Drag & Drop Grid Mutations

    /// Moves a top-level item from `(sourcePage, sourceIndex)` to `(targetPage, targetIndex)`.
    /// Supports both auto-layout shifting and free-layout exact slot placement.
    public func moveItem(
        fromPage sourcePage: Int,
        sourceIndex: Int,
        toPage targetPage: Int,
        targetIndex: Int
    ) {
        let freeLayout = config.freeLayout
        let cap = pageCapacity

        mutateActiveScene { scene in
            guard scene.pages.indices.contains(sourcePage),
                  scene.pages[sourcePage].items.indices.contains(sourceIndex)
            else { return }

            let movingItem = scene.pages[sourcePage].items[sourceIndex]
            guard !movingItem.isEmpty else { return }

            while scene.pages.count <= targetPage {
                scene.pages.append(LaunchpadPage())
            }

            if freeLayout {
                // Free layout: leave an empty slot at source; place at exact target slot (swap or fill empty).
                if sourcePage == targetPage && sourceIndex == targetIndex { return }
                let clampedTarget = min(max(targetIndex, 0), cap - 1)
                while scene.pages[targetPage].items.count <= clampedTarget {
                    scene.pages[targetPage].items.append(.empty(UUID()))
                }
                let displaced = scene.pages[targetPage].items[clampedTarget]
                scene.pages[targetPage].items[clampedTarget] = movingItem
                scene.pages[sourcePage].items[sourceIndex] = displaced.isEmpty ? .empty(UUID()) : displaced

                trimTrailingEmpties(&scene.pages[sourcePage].items)
                trimTrailingEmpties(&scene.pages[targetPage].items)
            } else {
                // Auto layout: remove from source and insert at target, cascading overflow if page exceeds capacity.
                scene.pages[sourcePage].items.remove(at: sourceIndex)
                var destIdx = targetIndex
                if sourcePage == targetPage && sourceIndex < targetIndex {
                    destIdx = max(0, targetIndex - 1)
                }
                destIdx = min(max(destIdx, 0), scene.pages[targetPage].items.count)
                scene.pages[targetPage].items.insert(movingItem, at: destIdx)

                // Cascade overflow forward if targetPage exceeds capacity
                var p = targetPage
                while p < scene.pages.count && scene.pages[p].items.count > cap {
                    let spilled = scene.pages[p].items.removeLast()
                    if p + 1 >= scene.pages.count {
                        scene.pages.append(LaunchpadPage(items: [spilled]))
                    } else {
                        scene.pages[p + 1].items.insert(spilled, at: 0)
                    }
                    p += 1
                }

                // Clean up empty intermediate/trailing pages
                scene.pages.removeAll { $0.nonEmptyCount == 0 }
                if scene.pages.isEmpty {
                    scene.pages = [LaunchpadPage()]
                }
            }
        }
    }

    /// Creates a new folder by dropping one app onto another app.
    @discardableResult
    public func createFolder(
        sourcePage: Int,
        sourceIndex: Int,
        targetPage: Int,
        targetIndex: Int
    ) -> UUID? {
        let freeLayout = config.freeLayout
        var createdID: UUID?

        mutateActiveScene { scene in
            guard scene.pages.indices.contains(sourcePage),
                  scene.pages[sourcePage].items.indices.contains(sourceIndex),
                  scene.pages.indices.contains(targetPage),
                  scene.pages[targetPage].items.indices.contains(targetIndex)
            else { return }
            if sourcePage == targetPage && sourceIndex == targetIndex { return }

            guard case .app(let draggedPath) = scene.pages[sourcePage].items[sourceIndex],
                  case .app(let targetPath) = scene.pages[targetPage].items[targetIndex]
            else { return }

            let folder = LaunchpadFolder(name: "新文件夹", apps: [targetPath, draggedPath])
            createdID = folder.id

            // Replace target with folder first, then remove source cleanly
            scene.pages[targetPage].items[targetIndex] = .folder(folder)

            if freeLayout {
                scene.pages[sourcePage].items[sourceIndex] = .empty(UUID())
                trimTrailingEmpties(&scene.pages[sourcePage].items)
            } else {
                scene.pages[sourcePage].items.remove(at: sourceIndex)
                scene.pages.removeAll { $0.nonEmptyCount == 0 }
                if scene.pages.isEmpty {
                    scene.pages = [LaunchpadPage()]
                }
            }
        }
        return createdID
    }

    /// Drops an app from a root page into an existing folder.
    public func addAppToFolder(
        sourcePage: Int,
        sourceIndex: Int,
        targetFolderID: UUID
    ) {
        let freeLayout = config.freeLayout

        mutateActiveScene { scene in
            guard scene.pages.indices.contains(sourcePage),
                  scene.pages[sourcePage].items.indices.contains(sourceIndex),
                  case .app(let draggedPath) = scene.pages[sourcePage].items[sourceIndex]
            else { return }

            // Find target folder
            var foundFolderLoc: (Int, Int)?
            for (pIdx, page) in scene.pages.enumerated() {
                for (iIdx, item) in page.items.enumerated() {
                    if case .folder(let f) = item, f.id == targetFolderID {
                        foundFolderLoc = (pIdx, iIdx)
                        break
                    }
                }
            }
            guard let (fPage, fIdx) = foundFolderLoc,
                  case .folder(var folder) = scene.pages[fPage].items[fIdx]
            else { return }

            if !folder.apps.contains(draggedPath) {
                folder.apps.append(draggedPath)
            }
            scene.pages[fPage].items[fIdx] = .folder(folder)

            if freeLayout {
                scene.pages[sourcePage].items[sourceIndex] = .empty(UUID())
                trimTrailingEmpties(&scene.pages[sourcePage].items)
            } else {
                scene.pages[sourcePage].items.remove(at: sourceIndex)
                scene.pages.removeAll { $0.nonEmptyCount == 0 }
                if scene.pages.isEmpty {
                    scene.pages = [LaunchpadPage()]
                }
            }
        }
    }

    /// Reorders an app inside a folder.
    public func reorderAppInFolder(folderID: UUID, fromIndex: Int, toIndex: Int) {
        mutateActiveScene { scene in
            for pIdx in scene.pages.indices {
                for iIdx in scene.pages[pIdx].items.indices {
                    if case .folder(var folder) = scene.pages[pIdx].items[iIdx], folder.id == folderID {
                        guard folder.apps.indices.contains(fromIndex) else { return }
                        let app = folder.apps.remove(at: fromIndex)
                        let clamped = min(max(toIndex, 0), folder.apps.count)
                        folder.apps.insert(app, at: clamped)
                        scene.pages[pIdx].items[iIdx] = .folder(folder)
                        return
                    }
                }
            }
        }
    }

    /// Extracts an app out of a folder back onto the specified page (and optional slot index).
    public func extractAppFromFolder(
        appPath: String,
        folderID: UUID,
        toPage targetPage: Int? = nil,
        targetIndex: Int? = nil
    ) {
        let freeLayout = config.freeLayout
        let cap = pageCapacity

        mutateActiveScene { scene in
            var folderLoc: (Int, Int)?
            for (pIdx, page) in scene.pages.enumerated() {
                for (iIdx, item) in page.items.enumerated() {
                    if case .folder(let f) = item, f.id == folderID {
                        folderLoc = (pIdx, iIdx)
                        break
                    }
                }
            }
            guard let (fPage, fIdx) = folderLoc,
                  case .folder(var folder) = scene.pages[fPage].items[fIdx],
                  let removeIdx = folder.apps.firstIndex(of: appPath)
            else { return }

            folder.apps.remove(at: removeIdx)

            // Update or unwrap folder if <= 1 app remains
            if folder.apps.count >= 2 {
                scene.pages[fPage].items[fIdx] = .folder(folder)
            } else if let sole = folder.apps.first {
                scene.pages[fPage].items[fIdx] = .app(sole)
                if openFolderID == folderID {
                    openFolderID = nil
                }
            } else {
                if freeLayout {
                    scene.pages[fPage].items[fIdx] = .empty(UUID())
                    trimTrailingEmpties(&scene.pages[fPage].items)
                } else {
                    scene.pages[fPage].items.remove(at: fIdx)
                }
                if openFolderID == folderID {
                    openFolderID = nil
                }
            }

            let destPage = min(max(targetPage ?? fPage, 0), max(0, scene.pages.count - 1))
            if let destIdx = targetIndex {
                if freeLayout {
                    let clamped = min(max(destIdx, 0), cap - 1)
                    while scene.pages[destPage].items.count <= clamped {
                        scene.pages[destPage].items.append(.empty(UUID()))
                    }
                    if scene.pages[destPage].items[clamped].isEmpty {
                        scene.pages[destPage].items[clamped] = .app(appPath)
                    } else {
                        appendItem(.app(appPath), to: &scene.pages, capacity: cap, freeLayout: freeLayout)
                    }
                } else {
                    let clamped = min(max(destIdx, 0), scene.pages[destPage].items.count)
                    scene.pages[destPage].items.insert(.app(appPath), at: clamped)
                    scene.pages = reflowPages(scene.pages, capacity: cap, freeLayout: false)
                }
            } else {
                // Insert right after folder on same page or append
                if !freeLayout && scene.pages[destPage].items.count < cap {
                    scene.pages[destPage].items.append(.app(appPath))
                } else {
                    appendItem(.app(appPath), to: &scene.pages, capacity: cap, freeLayout: freeLayout)
                }
            }
        }
    }

    public func renameFolder(folderID: UUID, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        mutateActiveScene { scene in
            for pIdx in scene.pages.indices {
                for iIdx in scene.pages[pIdx].items.indices {
                    if case .folder(var folder) = scene.pages[pIdx].items[iIdx], folder.id == folderID {
                        folder.name = trimmed
                        scene.pages[pIdx].items[iIdx] = .folder(folder)
                        return
                    }
                }
            }
        }
    }

    public func dissolveFolder(folderID: UUID) {
        let cap = pageCapacity
        let freeLayout = config.freeLayout
        mutateActiveScene { scene in
            for pIdx in scene.pages.indices {
                for iIdx in scene.pages[pIdx].items.indices {
                    if case .folder(let folder) = scene.pages[pIdx].items[iIdx], folder.id == folderID {
                        let unwrapped: [LaunchpadGridItem] = folder.apps.map { .app($0) }
                        scene.pages[pIdx].items.remove(at: iIdx)
                        scene.pages[pIdx].items.insert(contentsOf: unwrapped, at: iIdx)
                        scene.pages = reflowPages(scene.pages, capacity: cap, freeLayout: freeLayout)
                        if openFolderID == folderID {
                            openFolderID = nil
                        }
                        return
                    }
                }
            }
        }
    }

    /// Moves a root item directly to another page (used by right-click menu).
    public func moveItemToPage(sourcePage: Int, sourceIndex: Int, destinationPage: Int) {
        let cap = pageCapacity
        let freeLayout = config.freeLayout
        mutateActiveScene { scene in
            guard scene.pages.indices.contains(sourcePage),
                  scene.pages[sourcePage].items.indices.contains(sourceIndex)
            else { return }
            let item = scene.pages[sourcePage].items[sourceIndex]
            guard !item.isEmpty else { return }

            if freeLayout {
                scene.pages[sourcePage].items[sourceIndex] = .empty(UUID())
                trimTrailingEmpties(&scene.pages[sourcePage].items)
            } else {
                scene.pages[sourcePage].items.remove(at: sourceIndex)
            }

            while scene.pages.count <= destinationPage {
                scene.pages.append(LaunchpadPage())
            }
            if freeLayout, let emptyIdx = scene.pages[destinationPage].items.firstIndex(where: { $0.isEmpty }) {
                scene.pages[destinationPage].items[emptyIdx] = item
            } else {
                scene.pages[destinationPage].items.append(item)
            }
            scene.pages = reflowPages(scene.pages, capacity: cap, freeLayout: freeLayout)
        }
    }

    // MARK: - Hidden Apps

    public func hideApp(path: String) {
        let info = installedApps[path]
        let name = info?.displayName ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        let bid = info?.bundleID ?? ""
        var hidden = ConfigStore.shared.config.launchpad.hiddenApps
        guard !hidden.contains(where: { $0.bundlePath == path }) else { return }
        hidden.append(LaunchpadHiddenApp(bundlePath: path, bundleID: bid, displayName: name))
        ConfigStore.shared.config.launchpad.hiddenApps = hidden
    }

    public func unhideApp(path: String) {
        var hidden = ConfigStore.shared.config.launchpad.hiddenApps
        hidden.removeAll { $0.bundlePath == path }
        ConfigStore.shared.config.launchpad.hiddenApps = hidden
    }

    // MARK: - Layout Actions (Compact / Reset / Backup / Restore / Legacy Import)

    public func compactPages() {
        let cap = pageCapacity
        mutateActiveScene { scene in
            let flatItems = scene.pages.flatMap(\.items).filter { !$0.isEmpty }
            scene.pages = paginateItems(flatItems, capacity: cap)
        }
        currentPageIndex = min(currentPageIndex, max(0, currentPages.count - 1))
    }

    public func resetCurrentSceneLayout() {
        openFolderID = nil
        mutateActiveScene { scene in
            scene.pages = buildDefaultPages()
        }
        currentPageIndex = 0
    }

    public func exportLayoutDocument(to url: URL) throws {
        let doc = LaunchpadLayoutDocument(
            version: 1,
            activeSceneID: activeSceneID,
            scenes: scenes
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(doc)
        try data.write(to: url, options: .atomic)
    }

    public func importLayoutDocument(from url: URL) throws {
        let data = try Data(contentsOf: url)
        let doc = try JSONDecoder().decode(LaunchpadLayoutDocument.self, from: data)
        guard !doc.scenes.isEmpty else {
            throw NSError(domain: "LaunchpadStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "布局文件不包含任何有效场景"])
        }
        self.scenes = doc.scenes
        if doc.scenes.contains(where: { $0.id == doc.activeSceneID }) {
            self.activeSceneID = doc.activeSceneID
        } else {
            self.activeSceneID = doc.scenes[0].id
        }
        self.openFolderID = nil
        self.currentPageIndex = 0
        reconcileAllScenes()
    }

    public func importLegacyLaunchpadLayout(from databaseURL: URL) throws -> LegacyImportSummary {
        let (pages, summary) = try LegacyLaunchpadImporter.importLayout(
            from: databaseURL,
            installedApps: installedApps,
            hiddenAppPaths: hiddenAppPathSet,
            pageCapacity: pageCapacity
        )
        openFolderID = nil
        mutateActiveScene { scene in
            scene.pages = pages
        }
        currentPageIndex = 0
        return summary
    }

    // MARK: - Scene Management

    public func switchScene(to sceneID: UUID) {
        guard scenes.contains(where: { $0.id == sceneID }) else { return }
        activeSceneID = sceneID
        openFolderID = nil
        currentPageIndex = 0
        saveLayoutsToDisk()
    }

    @discardableResult
    public func createScene(name: String, cloneCurrent: Bool = true) -> LaunchpadScene {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? "场景 \(scenes.count + 1)" : trimmed
        let pages: [LaunchpadPage] = cloneCurrent
            ? activeScene.pages.map { LaunchpadPage(items: $0.items) }
            : buildDefaultPages()
        let newScene = LaunchpadScene(name: finalName, pages: pages)
        scenes.append(newScene)
        activeSceneID = newScene.id
        openFolderID = nil
        currentPageIndex = 0
        saveLayoutsToDisk()
        return newScene
    }

    public func renameScene(id: UUID, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = scenes.firstIndex(where: { $0.id == id }) else { return }
        scenes[idx].name = trimmed
        saveLayoutsToDisk()
    }

    public func deleteScene(id: UUID) {
        guard scenes.count > 1, let idx = scenes.firstIndex(where: { $0.id == id }) else { return }
        scenes.remove(at: idx)
        if activeSceneID == id {
            activeSceneID = scenes[0].id
            openFolderID = nil
            currentPageIndex = 0
        }
        saveLayoutsToDisk()
    }

    /// Returns all existing folders in the active scene (used for "移动到文件夹" context submenu).
    public var allFoldersInActiveScene: [LaunchpadFolder] {
        var result: [LaunchpadFolder] = []
        for page in currentPages {
            for item in page.items {
                if case .folder(let folder) = item {
                    result.append(folder)
                }
            }
        }
        return result
    }
}
