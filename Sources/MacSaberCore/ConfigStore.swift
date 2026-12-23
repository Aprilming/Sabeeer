import Combine
import Foundation
@preconcurrency import MacSaberShared

/// Scoped observable slice of `ConfigStore.shared.config` so SwiftUI views only re-render
/// when their own module's config changes (instead of on every edit across all 8 modules).
@MainActor
public final class ConfigSlice<Value: Equatable>: ObservableObject {
    @Published public private(set) var value: Value
    private var cancellable: AnyCancellable?

    public init(_ keyPath: KeyPath<AppConfig, Value>) {
        self.value = ConfigStore.shared.config[keyPath: keyPath]
        self.cancellable = ConfigStore.shared.$config
            .map(keyPath)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] newValue in
                self?.value = newValue
            }
    }
}

@MainActor
public final class ConfigStore: ObservableObject {
    public static let shared = ConfigStore()

    @Published public var config: AppConfig {
        didSet {
            guard !isLoading else { return }
            scheduleSave()
            if oldValue.superRightClick != config.superRightClick {
                broadcastConfig()
            }
        }
    }

    private var isLoading = false
    private nonisolated static let persistenceQueue = DispatchQueue(
        label: "com.ming.sabeeer.config.persistence",
        qos: .utility
    )
    private var pendingSaveWorkItem: DispatchWorkItem?
    private var didEnsureDirectories = false

    private init() {
        self.isLoading = true
        self.config = Self.loadFromDisk()
        self.isLoading = false
        ensureDirectoriesIfNeeded()
        scheduleSave(delay: 0.05)
        observeConfigRequests()
    }

    private func ensureDirectoriesIfNeeded() {
        guard !didEnsureDirectories else { return }
        didEnsureDirectories = true
        Self.ensureDirectoriesSync()
    }

    private nonisolated static func ensureDirectoriesSync() {
        try? FileManager.default.createDirectory(
            at: MacSaberConstants.appSupportDirectory,
            withIntermediateDirectories: true
        )
        try? FileManager.default.createDirectory(
            at: MacSaberConstants.templatesDirectory,
            withIntermediateDirectories: true
        )
    }

    private static func loadFromDisk() -> AppConfig {
        let url = MacSaberConstants.configFileURL
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(AppConfig.self, from: data)
        else {
            return AppConfig()
        }
        return decoded
    }

    public func save() {
        scheduleSave()
    }

    private func scheduleSave(delay: TimeInterval = 0.2) {
        let snapshot = config
        let targetURL = MacSaberConstants.configFileURL
        pendingSaveWorkItem?.cancel()
        let work = DispatchWorkItem {
            Self.writeConfigToDisk(snapshot, url: targetURL)
        }
        pendingSaveWorkItem = work
        Self.persistenceQueue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Flushes any pending debounced config save synchronously (called on app termination).
    public func flushSaveSync() {
        guard pendingSaveWorkItem != nil else { return }
        pendingSaveWorkItem?.cancel()
        pendingSaveWorkItem = nil
        let snapshot = config
        let targetURL = MacSaberConstants.configFileURL
        Self.persistenceQueue.sync {
            Self.writeConfigToDisk(snapshot, url: targetURL)
        }
    }

    private nonisolated static func writeConfigToDisk(_ snapshot: AppConfig, url: URL) {
        ensureDirectoriesSync()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(snapshot) {
            try? data.write(to: url, options: .atomic)
        }
    }

    public func broadcastConfig() {
        let superRightClick = config.superRightClick
        Self.persistenceQueue.async {
            let encoder = JSONEncoder()
            guard let data = try? encoder.encode(superRightClick),
                  let json = String(data: data, encoding: .utf8)
            else { return }
            DistributedNotificationCenter.default().postNotificationName(
                MacSaberConstants.configDidChangeNotification,
                object: json,
                userInfo: nil,
                deliverImmediately: true
            )
        }
    }

    private func observeConfigRequests() {
        DistributedNotificationCenter.default().addObserver(
            forName: MacSaberConstants.requestConfigNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.broadcastConfig()
            }
        }
    }
}
