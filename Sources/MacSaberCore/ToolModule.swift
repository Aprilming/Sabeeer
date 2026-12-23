import AppKit
import SwiftUI

@MainActor
public protocol ToolModule: AnyObject, Identifiable {
    var id: String { get }
    var displayName: String { get }
    var subtitle: String { get }
    var symbolName: String { get }
    var isAvailable: Bool { get }
    var unavailableReason: String? { get }
    var isEnabled: Bool { get set }

    func start()
    func stop()
    func makeSettingsView() -> AnyView
    func makeMenuBarItems() -> [NSMenuItem]
}

public extension ToolModule {
    var isAvailable: Bool { true }
    var unavailableReason: String? { nil }
    func makeMenuBarItems() -> [NSMenuItem] { [] }
}

@MainActor
public final class ModuleRegistry: ObservableObject {
    @Published public private(set) var modules: [any ToolModule] = []
    private var startedModuleIDs: Set<String> = []

    public init() {}

    public func isModuleStarted(_ moduleID: String) -> Bool {
        startedModuleIDs.contains(moduleID)
    }

    public func register(_ module: any ToolModule) {
        guard !modules.contains(where: { $0.id == module.id }) else { return }
        modules.append(module)
        if module.isAvailable && module.isEnabled {
            startedModuleIDs.insert(module.id)
            module.start()
        }
    }

    public func syncAvailability(for moduleID: String? = nil) {
        let targets = moduleID.map { id in modules.filter { $0.id == id } } ?? modules
        for module in targets {
            if module.isAvailable && module.isEnabled {
                if startedModuleIDs.insert(module.id).inserted {
                    module.start()
                }
            } else if startedModuleIDs.remove(module.id) != nil {
                module.stop()
            }
        }
        objectWillChange.send()
    }

    public func setEnabled(_ enabled: Bool, for moduleID: String) {
        guard let module = modules.first(where: { $0.id == moduleID }) else { return }
        if enabled && !module.isAvailable { return }
        guard module.isEnabled != enabled else { return }
        module.isEnabled = enabled
        if enabled {
            if startedModuleIDs.insert(module.id).inserted {
                module.start()
            }
        } else {
            startedModuleIDs.remove(module.id)
            module.stop()
        }
        objectWillChange.send()
    }

    public func stopAll() {
        for module in modules where startedModuleIDs.contains(module.id) || module.isEnabled {
            module.stop()
        }
        startedModuleIDs.removeAll()
    }
}
