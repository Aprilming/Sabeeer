import Darwin
import Foundation
import SQLite3

public enum LegacyLaunchpadImportError: LocalizedError {
    case databaseNotFound
    case copyFailed(String)
    case openFailed(String)
    case emptyDatabase

    public var errorDescription: String? {
        switch self {
        case .databaseNotFound:
            return "未在系统中找到旧版启动台数据库文件（com.apple.dock.launchpad/db/db），您可以手动选择备份的 db 文件。"
        case .copyFailed(let msg):
            return "复制旧版启动台数据库副本失败：\(msg)"
        case .openFailed(let msg):
            return "读取旧版启动台 SQLite 数据库失败：\(msg)"
        case .emptyDatabase:
            return "旧版启动台数据库中未解析到可用的应用布局。"
        }
    }
}

public enum LegacyLaunchpadImporter {
    /// Locates Apple's legacy Dock Launchpad SQLite database if present on this Mac.
    public static func defaultLegacyDatabaseURL() -> URL? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let len = confstr(_CS_DARWIN_USER_DIR, &buffer, buffer.count)
        guard len > 0 else { return nil }
        let darwinUserDir = String(cString: buffer)
        let dbURL = URL(fileURLWithPath: darwinUserDir)
            .appendingPathComponent("com.apple.dock.launchpad/db/db")
        return FileManager.default.fileExists(atPath: dbURL.path) ? dbURL : nil
    }

    /// Reads the legacy macOS Launchpad SQLite database without modifying the original file,
    /// mapping pages, folders, and apps to the currently installed applications.
    public static func importLayout(
        from databaseURL: URL,
        installedApps: [String: LaunchpadAppInfo],
        hiddenAppPaths: Set<String>,
        pageCapacity: Int
    ) throws -> (pages: [LaunchpadPage], summary: LegacyImportSummary) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: databaseURL.path) else {
            throw LegacyLaunchpadImportError.databaseNotFound
        }

        // Copy db + optional WAL/SHM to a temporary directory so we never lock or mutate Apple's DB.
        let tempDir = fm.temporaryDirectory.appendingPathComponent("sabeeer-legacy-lp-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        } catch {
            throw LegacyLaunchpadImportError.copyFailed(error.localizedDescription)
        }
        defer {
            try? fm.removeItem(at: tempDir)
        }

        let tempDB = tempDir.appendingPathComponent("db")
        do {
            try fm.copyItem(at: databaseURL, to: tempDB)
            for suffix in ["-wal", "-shm"] {
                let sidecarSrc = URL(fileURLWithPath: databaseURL.path + suffix)
                if fm.fileExists(atPath: sidecarSrc.path) {
                    let sidecarDst = URL(fileURLWithPath: tempDB.path + suffix)
                    try? fm.copyItem(at: sidecarSrc, to: sidecarDst)
                }
            }
        } catch {
            throw LegacyLaunchpadImportError.copyFailed(error.localizedDescription)
        }

        var db: OpaquePointer?
        let openStatus = sqlite3_open_v2(tempDB.path, &db, SQLITE_OPEN_READONLY, nil)
        guard openStatus == SQLITE_OK, let db else {
            let errMsg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "code \(openStatus)"
            if let db { sqlite3_close(db) }
            throw LegacyLaunchpadImportError.openFailed(errMsg)
        }
        defer { sqlite3_close(db) }

        // Build lookup indexes for fast matching from legacy bundleID / title to installed apps.
        var byBundleID: [String: LaunchpadAppInfo] = [:]
        var byDisplayName: [String: LaunchpadAppInfo] = [:]
        var byEnglishName: [String: LaunchpadAppInfo] = [:]
        for app in installedApps.values where !hiddenAppPaths.contains(app.id) {
            if !app.bundleID.isEmpty {
                let key = app.bundleID.lowercased()
                if byBundleID[key] == nil || app.bundlePath.hasPrefix("/Applications/") {
                    byBundleID[key] = app
                }
            }
            byDisplayName[app.displayName.lowercased()] = app
            byEnglishName[app.englishName.lowercased()] = app
        }

        func matchApp(bundleID: String?, title: String?) -> LaunchpadAppInfo? {
            if let bid = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !bid.isEmpty,
               let match = byBundleID[bid] {
                return match
            }
            if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !title.isEmpty {
                if let match = byDisplayName[title] { return match }
                if let match = byEnglishName[title] { return match }
            }
            return nil
        }

        // 1. Find ROOTPAGE rowid
        guard let rootID = queryRootPageID(db: db) else {
            throw LegacyLaunchpadImportError.emptyDatabase
        }

        // 2. Find top-level pages (type = 3, parent_id = rootID, excluding HOLDINGPAGE)
        let topPageIDs = queryChildPageIDs(db: db, parentID: rootID, excludeHolding: true)
        guard !topPageIDs.isEmpty else {
            throw LegacyLaunchpadImportError.emptyDatabase
        }

        var placedAppKeys = Set<String>()
        var importedPages: [LaunchpadPage] = []
        var importedFolderCount = 0
        var matchedAppCount = 0

        for pageID in topPageIDs {
            let entries = queryPageEntries(db: db, pageID: pageID)
            var pageItems: [LaunchpadGridItem] = []

            for entry in entries {
                if entry.type == 4 {
                    // Direct app
                    if let matched = matchApp(bundleID: entry.bundleID, title: entry.appTitle),
                       !placedAppKeys.contains(matched.id) {
                        placedAppKeys.insert(matched.id)
                        pageItems.append(.app(matched.id))
                        matchedAppCount += 1
                    }
                } else if entry.type == 2 {
                    // Folder group
                    let folderPages = queryChildPageIDs(db: db, parentID: entry.rowid, excludeHolding: false)
                    var folderApps: [String] = []
                    for fPageID in folderPages {
                        let fEntries = queryPageEntries(db: db, pageID: fPageID)
                        for fEntry in fEntries where fEntry.type == 4 {
                            if let matched = matchApp(bundleID: fEntry.bundleID, title: fEntry.appTitle),
                               !placedAppKeys.contains(matched.id) {
                                placedAppKeys.insert(matched.id)
                                folderApps.append(matched.id)
                                matchedAppCount += 1
                            }
                        }
                    }

                    if folderApps.count >= 2 {
                        let folderName = (entry.groupTitle?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "文件夹"
                        pageItems.append(.folder(LaunchpadFolder(name: folderName, apps: folderApps)))
                        importedFolderCount += 1
                    } else if let onlyApp = folderApps.first {
                        pageItems.append(.app(onlyApp))
                    }
                }
            }

            if !pageItems.isEmpty {
                // Split into multiple pages if this legacy page exceeds current grid capacity
                let cap = max(pageCapacity, 1)
                var idx = 0
                while idx < pageItems.count {
                    let end = min(idx + cap, pageItems.count)
                    importedPages.append(LaunchpadPage(items: Array(pageItems[idx..<end])))
                    idx = end
                }
            }
        }

        guard !importedPages.isEmpty else {
            throw LegacyLaunchpadImportError.emptyDatabase
        }

        // 3. Append any remaining installed apps that were not in the legacy DB
        let remainingApps = installedApps.values
            .filter { !hiddenAppPaths.contains($0.id) && !placedAppKeys.contains($0.id) }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }

        let cap = max(pageCapacity, 1)
        for app in remainingApps {
            if let lastIdx = importedPages.indices.last, importedPages[lastIdx].items.count < cap {
                importedPages[lastIdx].items.append(.app(app.id))
            } else {
                importedPages.append(LaunchpadPage(items: [.app(app.id)]))
            }
        }

        let summary = LegacyImportSummary(
            pageCount: importedPages.count,
            folderCount: importedFolderCount,
            matchedAppCount: matchedAppCount,
            extraAppCount: remainingApps.count,
            sourcePath: databaseURL.path
        )
        return (importedPages, summary)
    }

    private struct RawEntry {
        let rowid: Int64
        let type: Int32
        let groupTitle: String?
        let appTitle: String?
        let bundleID: String?
    }

    private static func queryRootPageID(db: OpaquePointer) -> Int64? {
        let sql = """
            SELECT rowid FROM items
            WHERE type = 1
            ORDER BY CASE WHEN uuid = 'ROOTPAGE' THEN 0 ELSE 1 END, rowid ASC
            LIMIT 1;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        if sqlite3_step(stmt) == SQLITE_ROW {
            return sqlite3_column_int64(stmt, 0)
        }
        return nil
    }

    private static func queryChildPageIDs(db: OpaquePointer, parentID: Int64, excludeHolding: Bool) -> [Int64] {
        let sql: String
        if excludeHolding {
            sql = """
                SELECT rowid FROM items
                WHERE type = 3 AND parent_id = ? AND (uuid IS NULL OR uuid NOT LIKE 'HOLDINGPAGE%')
                ORDER BY ordering ASC, rowid ASC;
                """
        } else {
            sql = """
                SELECT rowid FROM items
                WHERE type = 3 AND parent_id = ?
                ORDER BY ordering ASC, rowid ASC;
                """
        }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, parentID)

        var result: [Int64] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            result.append(sqlite3_column_int64(stmt, 0))
        }
        return result
    }

    private static func queryPageEntries(db: OpaquePointer, pageID: Int64) -> [RawEntry] {
        let sql = """
            SELECT i.rowid, i.type, g.title, a.title, a.bundleid
            FROM items i
            LEFT JOIN groups g ON g.item_id = i.rowid
            LEFT JOIN apps a ON a.item_id = i.rowid
            WHERE i.parent_id = ?
            ORDER BY i.ordering ASC, i.rowid ASC;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, pageID)

        var result: [RawEntry] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let rowid = sqlite3_column_int64(stmt, 0)
            let type = sqlite3_column_int(stmt, 1)
            let groupTitle = columnString(stmt, index: 2)
            let appTitle = columnString(stmt, index: 3)
            let bundleID = columnString(stmt, index: 4)
            result.append(RawEntry(rowid: rowid, type: type, groupTitle: groupTitle, appTitle: appTitle, bundleID: bundleID))
        }
        return result
    }

    private static func columnString(_ stmt: OpaquePointer, index: Int32) -> String? {
        guard let cStr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: cStr)
    }
}
