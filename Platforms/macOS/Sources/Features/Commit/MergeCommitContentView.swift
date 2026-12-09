import FoldGitCore
import SwiftUI

struct MergeCommitContentView: View {
    @AppStorage(PreferenceKey.diffFileExpansion.rawValue) private var fileExpansion = AppPreferences.defaultDiffFileExpansion
    @AppStorage(PreferenceKey.diffIgnoreWhitespace.rawValue) private var ignoreWhitespace = false
    var mergeCommit: Commit
    var directoryURL: URL
    @Binding var tab: Int
    @Binding var filesChanged: [ExpandableModel<FileDiff>]
    var layout = ChangeFileLayout.list
    var tree = ChangeFileTree()
    var collapsedDirectories: Binding<Set<String>> = .constant([])
    var filterQuery = ""
    @State private var commits: [Commit] = []
    @State private var error: Error?

    private struct LoadKey: Hashable {
        let commit: Commit
        let ignoreWhitespace: Bool
    }

    var body: some View {
        DiffView(
            commits: $commits,
            filesChanged: $filesChanged,
            tab: $tab,
            layout: layout,
            tree: tree,
            collapsedDirectories: collapsedDirectories,
            filterQuery: filterQuery
        )
            .environment(\.folder, directoryURL)
            .environment(\.diffFileContext, DiffFileContext(
                old: .revision(mergeCommit.parentHashes[0]), new: .revision(mergeCommit.hash)))
            .task(id: LoadKey(commit: mergeCommit, ignoreWhitespace: ignoreWhitespace)) {
                do {
                    async let logTask = GitRuntime.run(GitLog(directory: directoryURL, revisionRange: ["\(mergeCommit.parentHashes[0])..\(mergeCommit.hash)"]))
                    async let diffTask = GitRuntime.run(
                        GitDiff(directory: directoryURL, noRenames: false, ignoreWhitespace: ignoreWhitespace,
                                commitRange: mergeCommit.parentHashes[0] + ".." + mergeCommit.hash)
                    )
                    let (logCommits, diffRaw) = try await (logTask, diffTask)
                    let updatedCommits = Array(logCommits.dropFirst())
                    let changes = try await DiffLoading.expandableFileDiffs(raw: diffRaw, preference: fileExpansion)
                    try Task.checkCancellation()
                    commits = updatedCommits
                    filesChanged = changes
                } catch {
                    guard !Task.isCancelled, !(error is CancellationError) else { return }
                    self.error = error
                }
            }
            .errorSheet($error, operation: "Load Differences")
    }
}

#Preview {
    ScrollView {
        MergeCommitContentView(
            mergeCommit: .init(
                hash: "11fff",
                parentHashes: ["21fff", "31fff"],
                author: "FoldGit Developer",
                authorEmail: "developer@example.com",
                authorDate: "2014-10-10T13:50:40+09:00",
                title: "Hello world!",
                body: "body",
                branches: [],
                tags: []
            ),
            directoryURL: URL(string: "file:///tmp/FoldGit/")!,
            tab: .constant(0),
            filesChanged: .constant([])
        )
    }
}
