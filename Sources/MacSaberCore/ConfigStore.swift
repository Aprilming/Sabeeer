import Combine
import Foundation
import MacSaberShared

@MainActor
public final class ConfigStore: ObservableObject {
    public static let shared = ConfigStore()

    @Published public var config: AppConfig {
        didSet {
            guard !isLoading else { return }
            save()
            broadcastConfig()
        }
    }

    private var isLoading = false

    private init() {
        self.isLoading = true
        self.config = Self.loadFromDisk()
        self.isLoading = false
        ensureDirectories()
        save()
        observeConfigRequests()
    }

    private func ensureDirectories() {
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
        ensureDirectories()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(config) {
            try? data.write(to: MacSaberConstants.configFileURL, options: .atomic)
        }
    }

    public func broadcastConfig() {
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(config.superRightClick),
              let json = String(data: data, encoding: .utf8)
        else { return }
        DistributedNotificationCenter.default().postNotificationName(
            MacSaberConstants.configDidChangeNotification,
            object: json,
            userInfo: nil,
            deliverImmediately: true
        )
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
