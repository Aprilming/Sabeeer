import Foundation

public enum FinderActionKind: String, Codable {
    case copyPath
    case newFile
    case openInTerminal
    case airDrop
    case toggleGlobalHiddenFiles
    case toggleFileVisibility
    case directDelete
    case cutFiles
    case pasteCutFiles
    case openWithApp
}

public struct FinderActionPayload: Codable {
    public var kind: FinderActionKind
    public var targetDirectory: String
    public var selectedPaths: [String]
    public var argument: String?

    public init(
        kind: FinderActionKind,
        targetDirectory: String,
        selectedPaths: [String],
        argument: String? = nil
    ) {
        self.kind = kind
        self.targetDirectory = targetDirectory
        self.selectedPaths = selectedPaths
        self.argument = argument
    }
}

public struct CutClipboardState: Codable {
    public var paths: [String]
    public var timestamp: Date

    public init(paths: [String] = [], timestamp: Date = Date()) {
        self.paths = paths
        self.timestamp = timestamp
    }
}
