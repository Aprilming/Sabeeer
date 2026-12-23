import Combine
import Foundation
import MacSaberCore
import MacSaberShared

@MainActor
public final class AIQuotaStore: ObservableObject {
    public static let shared = AIQuotaStore()

    @Published public private(set) var snapshots: [String: AIQuotaSnapshot] = [:]
    @Published public private(set) var loadingIDs: Set<String> = []
    @Published public private(set) var errors: [String: String] = [:]

    @Published public private(set) var agyInstalled: Bool = false
    @Published public private(set) var agyNonCLIDetected: Bool = false
    @Published public private(set) var codexInstalled: Bool = false
    @Published public private(set) var claudeInstalled: Bool = false
    @Published public private(set) var nodeInstalled: Bool = false
    @Published public private(set) var isCheckingCLIs: Bool = false

    private var tasks: [String: Task<Void, Never>] = [:]
    private var lastAutoAttempt: [String: Date] = [:]
    private var pollTimer: Timer?
    private var configCancellable: AnyCancellable?
    private var isRunning = false

    private init() {
        // Pure static, zero-subprocess check at init so we never launch an IDE/App binary on startup
        let staticAgy = AIQuotaCLILocator.hasQuickStaticAgyCLI()
        self.agyInstalled = staticAgy.hasLikelyCLI
        self.agyNonCLIDetected = staticAgy.foundNonCLI
        self.codexInstalled = AIQuotaCLILocator.hasQuickCodexAvailable()
        self.claudeInstalled = AIQuotaCLILocator.hasQuickClaudeAvailable()
        self.nodeInstalled = AIQuotaCLILocator.hasQuickLocalBinary(named: "node")
        loadCache()
    }

    // MARK: - Lifecycle

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        refreshCLIAvailability(allowLoginShell: false)
        // If the user enabled a built-in CLI provider that wasn't found in static paths (e.g. PATH only in ~/.zshrc),
        // run a one-shot background shell lookup on startup so auto-refresh still works without manual re-detect.
        let cfg = ConfigStore.shared.config.aiQuota
        let needsStartupShellProbe =
            (cfg.agyEnabled && !agyInstalled && !agyNonCLIDetected)
            || (cfg.codexEnabled && !codexInstalled)
            || (cfg.claudeEnabled && !claudeInstalled)
        if needsStartupShellProbe {
            refreshCLIAvailability(allowLoginShell: true, allowInteractiveShell: true, forceRefresh: false)
        }
        refreshAllIfStale()

        if pollTimer == nil {
            let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshAllIfStale()
                }
            }
            RunLoop.main.add(t, forMode: .common)
            pollTimer = t
        }

        configCancellable = ConfigStore.shared.$config
            .map(\.aiQuota)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                self?.ensureValidDefaultProvider()
                self?.refreshAllIfStale()
            }
    }

    public func ensureValidDefaultProvider() {
        let enabled = enabledProviders
        guard !enabled.isEmpty else { return }
        let current = ConfigStore.shared.config.aiQuota.defaultProviderID
        if !enabled.contains(where: { $0.id == current }), let first = enabled.first {
            ConfigStore.shared.config.aiQuota.defaultProviderID = first.id
        }
    }

    public func stop() {
        isRunning = false
        pollTimer?.invalidate()
        pollTimer = nil
        configCancellable?.cancel()
        configCancellable = nil
        for (_, task) in tasks {
            task.cancel()
        }
        tasks.removeAll()
        loadingIDs.removeAll()
    }

    // MARK: - Providers & Default Selection

    public var allProviders: [AIQuotaProviderDescriptor] {
        let cfg = ConfigStore.shared.config.aiQuota
        var list: [AIQuotaProviderDescriptor] = [
            AIQuotaProviderDescriptor(
                id: "agy",
                name: "Agy 额度",
                shortName: "Agy",
                symbolName: "sparkles",
                isBuiltIn: true,
                isEnabled: cfg.agyEnabled && agyInstalled,
                isCLIInstalled: agyInstalled,
                refreshInterval: cfg.agyRefreshInterval,
                customScript: nil
            ),
            AIQuotaProviderDescriptor(
                id: "codex",
                name: "Codex / ChatGPT",
                shortName: "Codex",
                symbolName: "bolt.circle.fill",
                isBuiltIn: true,
                isEnabled: cfg.codexEnabled && codexInstalled,
                isCLIInstalled: codexInstalled,
                refreshInterval: cfg.codexRefreshInterval,
                customScript: nil
            ),
            AIQuotaProviderDescriptor(
                id: "claude",
                name: "Claude Code",
                shortName: "Claude",
                symbolName: "sun.max.fill",
                isBuiltIn: true,
                isEnabled: cfg.claudeEnabled && claudeInstalled,
                isCLIInstalled: claudeInstalled,
                refreshInterval: cfg.claudeRefreshInterval,
                customScript: nil
            ),
        ]

        for script in cfg.customScripts {
            list.append(AIQuotaProviderDescriptor(
                id: script.providerID,
                name: script.name.isEmpty ? "自定义 JS" : script.name,
                shortName: String((script.name.isEmpty ? "JS" : script.name).prefix(8)),
                symbolName: "chevron.left.forwardslash.chevron.right",
                isBuiltIn: false,
                isEnabled: script.enabled,
                isCLIInstalled: true,
                refreshInterval: script.refreshInterval,
                customScript: script
            ))
        }
        return list
    }

    public var enabledProviders: [AIQuotaProviderDescriptor] {
        allProviders.filter(\.isEnabled)
    }

    public var defaultProvider: AIQuotaProviderDescriptor? {
        let enabled = enabledProviders
        let preferredID = ConfigStore.shared.config.aiQuota.defaultProviderID
        if let hit = enabled.first(where: { $0.id == preferredID }) {
            return hit
        }
        return enabled.first
    }

    public func isCLIInstalled(for providerID: String) -> Bool {
        switch providerID {
        case "agy": return agyInstalled
        case "codex": return codexInstalled
        case "claude": return claudeInstalled
        default: return true
        }
    }

    // MARK: - CLI Availability Detection (Never Mutates User Config)

    public func refreshCLIAvailability(
        allowLoginShell: Bool = false,
        allowInteractiveShell: Bool = false,
        forceRefresh: Bool = false
    ) {
        if forceRefresh {
            AIQuotaCLILocator.invalidateCache()
        }
        if !allowLoginShell {
            let staticAgy = AIQuotaCLILocator.hasQuickStaticAgyCLI()
            self.agyInstalled = staticAgy.hasLikelyCLI
            self.agyNonCLIDetected = staticAgy.foundNonCLI
            self.codexInstalled = AIQuotaCLILocator.hasQuickCodexAvailable()
            self.claudeInstalled = AIQuotaCLILocator.hasQuickClaudeAvailable()
            self.nodeInstalled = AIQuotaCLILocator.hasCachedLocalOrShellBinary(named: "node")
            if self.isRunning {
                self.refreshAllIfStale()
            }
            return
        }

        guard !isCheckingCLIs else { return }
        isCheckingCLIs = true

        Task { [weak self] in
            async let agyCheck: (path: String?, foundNonCLIBinary: Bool) = withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(returning: AIQuotaCLILocator.resolveValidAgyCLIPath(
                        allowLoginShell: true,
                        allowInteractiveShell: allowInteractiveShell,
                        forceRefresh: forceRefresh
                    ))
                }
            }
            async let codex = AIQuotaCLILocator.isCodexAvailable(
                allowLoginShell: true,
                allowInteractiveShell: allowInteractiveShell,
                forceRefresh: forceRefresh
            )
            async let claude = AIQuotaCLILocator.isClaudeAvailable(
                allowLoginShell: true,
                allowInteractiveShell: allowInteractiveShell,
                forceRefresh: forceRefresh
            )
            async let node = AIQuotaCLILocator.isInstalled(
                named: "node",
                allowLoginShell: true,
                allowInteractiveShell: allowInteractiveShell,
                forceRefresh: forceRefresh
            )
            let (agyRes, hasCodex, hasClaude, hasNode) = await (agyCheck, codex, claude, node)

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isCheckingCLIs = false
                // Only update CLI detection flags; never overwrite user's saved config toggles
                self.agyInstalled = (agyRes.path != nil)
                self.agyNonCLIDetected = agyRes.foundNonCLIBinary
                self.codexInstalled = hasCodex
                self.claudeInstalled = hasClaude
                self.nodeInstalled = hasNode
                self.ensureValidDefaultProvider()
                if self.isRunning {
                    self.refreshAllIfStale()
                }
            }
        }
    }

    // MARK: - Refresh Scheduling

    public func refreshAllIfStale() {
        let cfg = ConfigStore.shared.config.aiQuota
        guard cfg.enabled else { return }
        for provider in enabledProviders {
            refreshIfStale(providerID: provider.id, interval: provider.refreshInterval)
        }
    }

    public func refreshAllEnabledNow() {
        for provider in enabledProviders {
            refresh(providerID: provider.id, force: true)
        }
    }

    public func refreshIfStale(providerID: String, interval: LaunchpadAgyQuotaRefreshInterval) {
        guard isCLIInstalled(for: providerID) else { return }
        guard let seconds = interval.intervalSeconds else { return }
        if loadingIDs.contains(providerID) { return }
        let now = Date()
        if let cached = snapshots[providerID], now.timeIntervalSince(cached.updatedAt) < seconds {
            return
        }
        if let lastAttempt = lastAutoAttempt[providerID], now.timeIntervalSince(lastAttempt) < 60 {
            return
        }
        lastAutoAttempt[providerID] = now
        refresh(providerID: providerID, force: false)
    }

    public func refresh(providerID: String, force: Bool = true) {
        if !force && loadingIDs.contains(providerID) { return }
        guard let provider = allProviders.first(where: { $0.id == providerID }) else { return }

        // Cancelling the previous task propagates into AIQuotaProcessRunner and terminates the subprocess
        tasks[providerID]?.cancel()
        loadingIDs.insert(providerID)
        if force {
            errors.removeValue(forKey: providerID)
        }

        tasks[providerID] = Task { [weak self] in
            let result: Result<AIQuotaSnapshot, Error>
            switch providerID {
            case "agy":
                result = await AIQuotaAgyFetcher.fetch()
            case "codex":
                result = await AIQuotaCodexFetcher.fetch()
            case "claude":
                result = await AIQuotaClaudeFetcher.fetch()
            default:
                if let custom = provider.customScript {
                    result = await AIQuotaJSScriptRunner.run(script: custom.script, defaultLabel: provider.name)
                } else {
                    result = .failure(NSError(domain: "AIQuota", code: -1, userInfo: [NSLocalizedDescriptionKey: "未知的查询源"]))
                }
            }

            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.loadingIDs.remove(providerID)
                self.tasks.removeValue(forKey: providerID)
                switch result {
                case .success(let snap):
                    self.snapshots[providerID] = snap
                    self.errors.removeValue(forKey: providerID)
                    self.saveCache()
                case .failure(let err):
                    self.errors[providerID] = err.localizedDescription
                }
            }
        }
    }

    // MARK: - Persistence

    private func loadCache() {
        let url = MacSaberConstants.aiQuotaCacheFileURL
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: AIQuotaSnapshot].self, from: data)
        else { return }
        self.snapshots = decoded
    }

    private func saveCache() {
        try? FileManager.default.createDirectory(
            at: MacSaberConstants.aiQuotaDirectory,
            withIntermediateDirectories: true
        )
        if let data = try? JSONEncoder().encode(snapshots) {
            try? data.write(to: MacSaberConstants.aiQuotaCacheFileURL, options: .atomic)
        }
    }
}
