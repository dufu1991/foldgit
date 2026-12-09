import SwiftUI

enum WorkspaceFileOpenIntent: Sendable {
    case preview, keepOpen
}

struct OpenWorkspaceFileAction: Sendable {
    var directory: URL
    var perform: @MainActor @Sendable (String, WorkspaceFileOpenIntent) -> Void

    @MainActor func callAsFunction(_ path: String, intent: WorkspaceFileOpenIntent = .keepOpen) -> Bool {
        guard FileManager.default.fileExists(atPath: directory.appendingPathComponent(path).path) else { return false }
        perform(path, intent)
        return true
    }
}

private struct OpenWorkspaceFileKey: EnvironmentKey {
    static let defaultValue: OpenWorkspaceFileAction? = nil
}

extension EnvironmentValues {
    var openWorkspaceFile: OpenWorkspaceFileAction? {
        get { self[OpenWorkspaceFileKey.self] }
        set { self[OpenWorkspaceFileKey.self] = newValue }
    }
}
