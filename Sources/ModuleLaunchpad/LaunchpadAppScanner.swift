import AppKit
import Foundation

public final class LaunchpadIconCache: @unchecked Sendable {
    public static let shared = LaunchpadIconCache()

    private let largeCache = NSCache<NSString, NSImage>()
    private let miniCache = NSCache<NSString, NSImage>()
    private let lock = NSLock()

    private init() {
        largeCache.countLimit = 400
        miniCache.countLimit = 400
    }

    /// Returns a crisp, pre-downsampled 192px (2x Retina) bitmap icon for main grid tiles.
    public func icon(forPath path: String) -> NSImage {
        let key = path as NSString
        lock.lock()
        if let existing = largeCache.object(forKey: key) {
            lock.unlock()
            return existing
        }
        lock.unlock()

        let rendered = Self.renderDownsampledIcon(forPath: path, pixelSize: 192, pointSize: 96)

        lock.lock()
        largeCache.setObject(rendered, forKey: key)
        lock.unlock()
        return rendered
    }

    /// Returns a tiny 48px (2x Retina) bitmap icon for 3x3 folder thumbnail previews.
    public func miniIcon(forPath path: String) -> NSImage {
        let key = path as NSString
        lock.lock()
        if let existing = miniCache.object(forKey: key) {
            lock.unlock()
            return existing
        }
        lock.unlock()

        let rendered = Self.renderDownsampledIcon(forPath: path, pixelSize: 48, pointSize: 24)

        lock.lock()
        miniCache.setObject(rendered, forKey: key)
        lock.unlock()
        return rendered
    }

    /// Prewarms both large and mini bitmap caches off the main thread.
    public func prewarm(paths: [String], shouldContinue: () -> Bool = { true }) {
        for path in paths {
            guard shouldContinue() else { return }
            _ = icon(forPath: path)
            guard shouldContinue() else { return }
            _ = miniIcon(forPath: path)
        }
    }

    public func clear() {
        lock.lock()
        largeCache.removeAllObjects()
        miniCache.removeAllObjects()
        lock.unlock()
    }

    private static func renderDownsampledIcon(forPath path: String, pixelSize: Int, pointSize: CGFloat) -> NSImage {
        let raw = NSWorkspace.shared.icon(forFile: path)
        var proposedRect = CGRect(x: 0, y: 0, width: pointSize, height: pointSize)
        guard let srcCG = raw.cgImage(forProposedRect: &proposedRect, context: nil, hints: nil) else {
            raw.size = NSSize(width: pointSize, height: pointSize)
            return raw
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: pixelSize,
            height: pixelSize,
            bitsPerComponent: 8,
            bytesPerRow: pixelSize * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return NSImage(cgImage: srcCG, size: NSSize(width: pointSize, height: pointSize))
        }

        ctx.interpolationQuality = .high
        ctx.draw(srcCG, in: CGRect(x: 0, y: 0, width: pixelSize, height: pixelSize))
        guard let downsampledCG = ctx.makeImage() else {
            return NSImage(cgImage: srcCG, size: NSSize(width: pointSize, height: pointSize))
        }
        return NSImage(cgImage: downsampledCG, size: NSSize(width: pointSize, height: pointSize))
    }
}

public enum LaunchpadAppScanner {
    /// Display-friendly default macOS application locations shown in Settings.
    public static var defaultDisplayLocations: [String] {
        [
            "/Applications/",
            "~/Applications/",
            "/System/Applications/",
            "/Users/Shared/Applications/",
        ]
    }

    /// Expanded default filesystem directories scanned for `.app` bundles.
    public static var defaultSearchDirectories: [String] {
        let homeApps = (NSHomeDirectory() as NSString).appendingPathComponent("Applications")
        return [
            "/Applications",
            homeApps,
            "/System/Applications",
            "/System/Cryptexes/App/System/Applications",
            "/Users/Shared/Applications",
        ]
    }

    /// Scans all default + custom directories off the main thread and returns discovered apps.
    public static func scanInstalledApps(customLocations: [String]) -> [LaunchpadAppInfo] {
        let fm = FileManager.default
        var directories: [String] = defaultSearchDirectories
        for raw in customLocations {
            let expanded = (raw as NSString).expandingTildeInPath
            let standardized = URL(fileURLWithPath: expanded).standardizedFileURL.path
            if !standardized.isEmpty && !directories.contains(standardized) {
                directories.append(standardized)
            }
        }

        var results: [LaunchpadAppInfo] = []
        var seenResolvedPaths = Set<String>()
        var seenSystemCryptexBundleIDs = Set<String>()

        for dir in directories {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue else { continue }
            let isCryptexDir = dir.hasPrefix("/System/Cryptexes/")
            scanDirectory(
                URL(fileURLWithPath: dir),
                depth: 0,
                maxDepth: 2,
                isCryptexDir: isCryptexDir,
                fm: fm,
                seenResolvedPaths: &seenResolvedPaths,
                seenSystemCryptexBundleIDs: &seenSystemCryptexBundleIDs,
                results: &results
            )
        }

        results.sort { lhs, rhs in
            lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
        }
        return results
    }

    private static func scanDirectory(
        _ directoryURL: URL,
        depth: Int,
        maxDepth: Int,
        isCryptexDir: Bool,
        fm: FileManager,
        seenResolvedPaths: inout Set<String>,
        seenSystemCryptexBundleIDs: inout Set<String>,
        results: inout [LaunchpadAppInfo]
    ) {
        guard depth <= maxDepth else { return }
        guard let entries = try? fm.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        for entryURL in entries {
            let name = entryURL.lastPathComponent
            if name.hasPrefix(".") { continue }

            let standardizedPath = entryURL.standardizedFileURL.path
            let resolvedURL = entryURL.resolvingSymlinksInPath().standardizedFileURL
            let resolvedPath = resolvedURL.path

            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: resolvedPath, isDirectory: &isDir), isDir.boolValue else {
                continue
            }

            if name.lowercased().hasSuffix(".app") {
                // Avoid duplicate apps across symlinks (e.g., /Applications/Safari.app -> Cryptex Safari.app)
                if seenResolvedPaths.contains(resolvedPath) { continue }

                guard let info = makeAppInfo(
                    bundleURL: entryURL,
                    standardizedPath: standardizedPath,
                    resolvedPath: resolvedPath,
                    fm: fm
                ) else {
                    continue
                }

                if isCryptexDir && !info.bundleID.isEmpty && seenSystemCryptexBundleIDs.contains(info.bundleID) {
                    continue
                }

                seenResolvedPaths.insert(resolvedPath)
                if !info.bundleID.isEmpty {
                    seenSystemCryptexBundleIDs.insert(info.bundleID)
                }
                results.append(info)
            } else if depth < maxDepth {
                // Descend into normal subdirectories (e.g., /System/Applications/Utilities, /Applications/Utilities)
                // Do not descend into package bundles (.framework, .plugin, .pkg, etc.)
                let ext = entryURL.pathExtension.lowercased()
                if ext.isEmpty {
                    scanDirectory(
                        entryURL,
                        depth: depth + 1,
                        maxDepth: maxDepth,
                        isCryptexDir: isCryptexDir,
                        fm: fm,
                        seenResolvedPaths: &seenResolvedPaths,
                        seenSystemCryptexBundleIDs: &seenSystemCryptexBundleIDs,
                        results: &results
                    )
                }
            }
        }
    }

    private static func makeAppInfo(
        bundleURL: URL,
        standardizedPath: String,
        resolvedPath: String,
        fm: FileManager
    ) -> LaunchpadAppInfo? {
        // Must look like a valid application bundle (contains Contents/Info.plist or Info.plist for iOS-on-Mac wrappers)
        let macInfoPlist = bundleURL.appendingPathComponent("Contents/Info.plist")
        let wrappedInfoPlist = bundleURL.appendingPathComponent("WrappedBundle/Info.plist")
        guard fm.fileExists(atPath: macInfoPlist.path) || fm.fileExists(atPath: wrappedInfoPlist.path) else {
            return nil
        }

        let bundle = Bundle(url: bundleURL)
        let infoDict = bundle?.infoDictionary ?? [:]
        let bundleID = (infoDict["CFBundleIdentifier"] as? String) ?? bundle?.bundleIdentifier ?? ""

        let rawFileName = bundleURL.deletingPathExtension().lastPathComponent
        let englishName = (infoDict["CFBundleDisplayName"] as? String)
            ?? (infoDict["CFBundleName"] as? String)
            ?? rawFileName

        let displayName = resolveLocalizedDisplayName(
            bundleURL: bundleURL,
            bundle: bundle,
            standardizedPath: standardizedPath,
            fallback: rawFileName,
            fm: fm
        )

        let (pinyinFull, pinyinInitials) = makePinyinTokens(for: displayName)
        let isSystemUtility = standardizedPath.hasPrefix("/System/Applications/Utilities/")
            || resolvedPath.hasPrefix("/System/Applications/Utilities/")

        return LaunchpadAppInfo(
            bundlePath: standardizedPath,
            resolvedPath: resolvedPath,
            bundleID: bundleID,
            displayName: displayName,
            englishName: englishName,
            pinyinFull: pinyinFull,
            pinyinInitials: pinyinInitials,
            isSystemUtility: isSystemUtility
        )
    }

    private static func preferredLocalizationKeys() -> [String] {
        var keys: [String] = []
        for lang in Locale.preferredLanguages {
            let normalized = lang.replacingOccurrences(of: "-", with: "_")
            keys.append(lang)
            keys.append(normalized)
            if lang.hasPrefix("zh-Hans") {
                keys.append(contentsOf: ["zh_CN", "zh-Hans", "zh_Hans"])
            } else if lang.hasPrefix("zh-Hant-HK") || lang.hasPrefix("zh-HK") {
                keys.append(contentsOf: ["zh_HK", "zh_TW", "zh-Hant"])
            } else if lang.hasPrefix("zh-Hant") {
                keys.append(contentsOf: ["zh_TW", "zh-Hant", "zh_HK"])
            }
            if let base = lang.split(separator: "-").first {
                keys.append(String(base))
            }
        }
        var unique: [String] = []
        for k in keys where !unique.contains(k) {
            unique.append(k)
        }
        return unique
    }

    private static func stripAppSuffix(_ name: String) -> String {
        var trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasSuffix(".app") {
            trimmed = String(trimmed.dropLast(4))
        }
        return trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func resolveLocalizedDisplayName(
        bundleURL: URL,
        bundle: Bundle?,
        standardizedPath: String,
        fallback: String,
        fm: FileManager
    ) -> String {
        let preferredKeys = preferredLocalizationKeys()

        // 1. Modern macOS InfoPlist.loctable (used by System Settings, Notes, Calendar, etc.)
        let loctableURL = bundleURL.appendingPathComponent("Contents/Resources/InfoPlist.loctable")
        if fm.fileExists(atPath: loctableURL.path),
           let loctable = NSDictionary(contentsOf: loctableURL) as? [String: Any] {
            for key in preferredKeys {
                if let entry = loctable[key] as? [String: Any] {
                    if let name = (entry["CFBundleDisplayName"] as? String) ?? (entry["CFBundleName"] as? String) {
                        let cleaned = stripAppSuffix(name)
                        if !cleaned.isEmpty { return cleaned }
                    }
                }
            }
        }

        // 2. Classic <lang>.lproj/InfoPlist.strings
        if let bundle {
            for key in preferredKeys {
                if let path = bundle.path(forResource: "InfoPlist", ofType: "strings", inDirectory: nil, forLocalization: key),
                   let dict = NSDictionary(contentsOfFile: path) as? [String: Any],
                   let name = (dict["CFBundleDisplayName"] as? String) ?? (dict["CFBundleName"] as? String) {
                    let cleaned = stripAppSuffix(name)
                    if !cleaned.isEmpty { return cleaned }
                }
            }
        }

        // 3. Spotlight metadata display name (accurate localized Finder/Launchpad name)
        if let mdItem = NSMetadataItem(url: bundleURL),
           let mdName = mdItem.value(forAttribute: kMDItemDisplayName as String) as? String {
            let cleaned = stripAppSuffix(mdName)
            if !cleaned.isEmpty { return cleaned }
        }

        // 4. FileManager displayName
        let fmName = stripAppSuffix(fm.displayName(atPath: standardizedPath))
        if !fmName.isEmpty {
            return fmName
        }

        return fallback
    }

    public static func makePinyinTokens(for text: String) -> (full: String, initials: String) {
        let mutable = NSMutableString(string: text) as CFMutableString
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)
        let latin = (mutable as String).lowercased()

        let words = latin.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        let full = words.joined()
        let initials = words.compactMap { $0.first }.map(String.init).joined()
        return (full, initials)
    }
}

/// Lightweight directory monitor watching application directories for install/uninstall changes.
@MainActor
public final class LaunchpadDirectoryWatcher {
    private var sources: [DispatchSourceFileSystemObject] = []
    private var fileDescriptors: [Int32] = []
    private var debounceWorkItem: DispatchWorkItem?
    private let onChange: () -> Void

    public init(onChange: @escaping () -> Void) {
        self.onChange = onChange
    }

    public func watch(directories: [String]) {
        stop()

        let unique = Array(Set(directories.map { ($0 as NSString).expandingTildeInPath }))
        for dir in unique {
            let fd = open(dir, O_EVTONLY)
            guard fd >= 0 else { continue }
            fileDescriptors.append(fd)

            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .delete, .rename, .extend],
                queue: DispatchQueue.global(qos: .utility)
            )
            source.setEventHandler { [weak self] in
                Task { @MainActor [weak self] in
                    self?.scheduleChangeCallback()
                }
            }
            source.setCancelHandler {
                close(fd)
            }
            source.resume()
            sources.append(source)
        }
    }

    public func stop() {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        for source in sources {
            source.cancel()
        }
        sources.removeAll()
        fileDescriptors.removeAll()
    }

    private func scheduleChangeCallback() {
        debounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.onChange()
        }
        debounceWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }
}
