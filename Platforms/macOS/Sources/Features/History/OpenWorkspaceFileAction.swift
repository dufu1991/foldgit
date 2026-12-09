import SwiftUI

enum WorkspaceFileOpenIntent: Sendable {
    case preview, keepOpen
}

struct OpenWorkspaceFileAction: Sendable {
    var directory: URL
    var perform: @MainActor @Sendable (String, Int?, WorkspaceFileOpenIntent) -> Void

    init(directory: URL, perform: @escaping @MainActor @Sendable (String, Int?, WorkspaceFileOpenIntent) -> Void) {
        self.directory = directory
        self.perform = perform
    }

    init(directory: URL, perform: @escaping @MainActor @Sendable (String, WorkspaceFileOpenIntent) -> Void) {
        self.directory = directory
        self.perform = { path, _, intent in perform(path, intent) }
    }

    @MainActor func callAsFunction(_ path: String, line: Int? = nil, intent: WorkspaceFileOpenIntent = .keepOpen) -> Bool {
        guard FileManager.default.fileExists(atPath: directory.appendingPathComponent(path).path) else { return false }
        perform(path, line, intent)
        return true
    }
}

struct OpenCommitInHistoryAction: Sendable {
    var perform: @MainActor @Sendable (String) -> Void

    @MainActor func callAsFunction(_ commitHash: String) {
        perform(commitHash)
    }
}

private struct OpenWorkspaceFileKey: EnvironmentKey {
    static let defaultValue: OpenWorkspaceFileAction? = nil
}

private struct OpenCommitInHistoryKey: EnvironmentKey {
    static let defaultValue: OpenCommitInHistoryAction? = nil
}

extension EnvironmentValues {
    var openWorkspaceFile: OpenWorkspaceFileAction? {
        get { self[OpenWorkspaceFileKey.self] }
        set { self[OpenWorkspaceFileKey.self] = newValue }
    }

    var openCommitInHistory: OpenCommitInHistoryAction? {
        get { self[OpenCommitInHistoryKey.self] }
        set { self[OpenCommitInHistoryKey.self] = newValue }
    }
}
