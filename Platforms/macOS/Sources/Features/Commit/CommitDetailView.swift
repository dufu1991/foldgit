import FoldGitCore
import SwiftUI

struct CommitDetailView: View {
    var commitHash: String
    var folder: WorkspaceEntry
    @State private var commit: Commit?
    @State private var error: Error?

    var body: some View {
        VStack {
            if let commit, commit.hash == commitHash {
                CommitDetailContentView(commit: commit, folder: folder)
                    .id(commit.hash)
            } else if error == nil {
                DelayedProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(NSColor.textBackgroundColor))
        .task(id: commitHash) {
            do {
                let commits = try await GitRuntime.run(GitLog(directory: folder.url, number: 1, noWalk: true, revisionRange: [commitHash]))
                try Task.checkCancellation()
                commit = commits.first
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error
            }
        }
        .errorSheet($error, operation: "Load Commit Details")
    }
}
