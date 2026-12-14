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
    var onPrepared: ((DiffLoading.Prepared) -> Void)?
    @State private var commits: [Commit] = []
    @State private var loadingCommits = true
    @State private var loadingFiles = true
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
            .overlay(alignment: .bottom) {
                if tab == 0 ? loadingCommits : loadingFiles { DelayedProgressView() }
            }
            .task(id: mergeCommit.hash) {
                loadingCommits = true
                defer { if !Task.isCancelled { loadingCommits = false } }
                do {
                    let log = try await GitRuntime.run(GitLog(directory: directoryURL, revisionRange: ["\(mergeCommit.parentHashes[0])..\(mergeCommit.hash)"]))
                    try Task.checkCancellation()
                    commits = Array(log.dropFirst())
                } catch {
                    guard !Task.isCancelled else { return }
                    self.error = error
                }
            }
            .task(id: LoadKey(commit: mergeCommit, ignoreWhitespace: ignoreWhitespace)) {
                loadingFiles = true
                defer { if !Task.isCancelled { loadingFiles = false } }
                filesChanged = []
                do {
                    let raw = try await GitRuntime.run(
                        GitDiff(directory: directoryURL, noRenames: false, ignoreWhitespace: ignoreWhitespace,
                                commitRange: mergeCommit.parentHashes[0] + ".." + mergeCommit.hash)
                    )
                    let prepared = try await DiffLoading.prepare(raw: raw, expanded: fileExpansion.isExpanded)
                    try Task.checkCancellation()
                    filesChanged = prepared.files
                    onPrepared?(prepared)
                } catch {
                    guard !Task.isCancelled else { return }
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
