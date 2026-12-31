import FoldGitCore
import SwiftUI

struct CommitDetailContentView: View {
    @AppStorage(PreferenceKey.diffFileExpansion.rawValue) private var fileExpansion = AppPreferences.defaultDiffFileExpansion
    @AppStorage(PreferenceKey.changeFileLayout.rawValue) private var changeFileLayout = AppPreferences.defaultChangeFileLayout
    @AppStorage(PreferenceKey.diffIgnoreWhitespace.rawValue) private var ignoreWhitespace = false
    var commit: Commit
    var folder: WorkspaceEntry
    @State private var loadingDiff = false
    @State private var shortstat = ""
    @State private var fileDiffs: [ExpandableModel<FileDiff>] = []
    @State private var mergedIn: Commit?
    @State private var mergeCommitViewTab = 0
    @State private var mergeCommitFilesChanged: [ExpandableModel<FileDiff>] = []
    @State private var error: Error?
    @State private var collapsedDirectories: Set<String> = []
    @State private var fileTree = ChangeFileTree()
    @State private var filter = DiffFilterState()
    @State private var cursor = DiffReviewCursor()

    private struct CommitLoadKey: Hashable {
        let commit: Commit
        let ignoreWhitespace: Bool
    }

    private var commitScope: String {
        "\(folder.identity.path)#\(commit.hash)"
    }

    private var trimmedFilterQuery: String { filter.trimmedQuery }

    private var reviewContext: DiffReviewContext {
        let files = bottomBarFileDiff()
        return DiffReviewContext(
            files: files,
            ordered: DiffReviewNavigator.orderedFiles(files.wrappedValue, layout: changeFileLayout,
                                                      tree: fileTree, filterQuery: trimmedFilterQuery),
            cursor: cursor,
            reveal: revealInTree
        )
    }

    var body: some View {
        let context = reviewContext
        DiffReviewLayout(cursor: cursor) {
            CommitDetailHeaderView(commit: commit, mergedIn: $mergedIn)
            HStack {
                VStack (alignment: .leading, spacing: 0) {
                    Text(commit.title.trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(.title2)
                        .fontWeight(.bold)
                        .layoutPriority(1)
                        .padding(.top, 8)
                    if !commit.body.isEmpty {
                        Text(commit.body.trimmingCharacters(in: .whitespacesAndNewlines))
                            .font(.body)
                            .padding(.top, 4)
                    }
                    CommitMetadataView(commit: commit)
                        .font(.caption)
                        .padding(.top)
                        .padding(.top, 2)
                    Divider()
                        .padding(.top)
                    if filter.isVisible {
                        DiffFilterBar(query: $filter.query, matchedCount: context.ordered.count,
                                      totalCount: context.files.wrappedValue.count,
                                      focusRequest: filter.focusRequest) { filter.close() }
                    }
                    if commit.parentHashes.count == 2 {
                        MergeCommitContentView(
                            mergeCommit: commit,
                            directoryURL: folder.url,
                            tab: $mergeCommitViewTab,
                            filesChanged: $mergeCommitFilesChanged,
                            layout: changeFileLayout,
                            tree: fileTree,
                            collapsedDirectories: $collapsedDirectories,
                            filterQuery: trimmedFilterQuery,
                            onPrepared: applySummary
                        )
                    } else {
                        if loadingDiff && fileDiffs.isEmpty {
                            DelayedProgressView()
                                .accessibilityLabel(Text("Loading Differences"))
                                .frame(maxWidth: .infinity).padding(.vertical)
                        }
                        FileDiffsView(expandableFileDiffs: $fileDiffs, layout: changeFileLayout,
                                      tree: fileTree, collapsedDirectories: $collapsedDirectories,
                                      filterQuery: trimmedFilterQuery)
                            .environment(\.diffFileContext, DiffFileContext(
                                old: commit.parentHashes.first.map { .revision($0) } ?? .absent,
                                new: .revision(commit.hash)))
                            .environment(\.folder, folder.url)
                            .disabled(loadingDiff)
                            .opacity(loadingDiff ? 0.55 : 1)
                            .overlay { if loadingDiff && !fileDiffs.isEmpty { DelayedProgressView() } }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(NSColor.textBackgroundColor))
        .textSelection(.enabled)
        .scrollEdgeEffectStyle(.hard, for: .vertical)
        .safeAreaBar(edge: .bottom, spacing: 0, content: {
            let activeFiles = context.files
            CommitDetailBottomBar(
                fileDiffs: activeFiles,
                shortstat: shortstat,
                changeFileLayout: $changeFileLayout,
                ignoreWhitespace: $ignoreWhitespace,
                isFiltering: filter.isVisible,
                onToggleFilter: { filter.toggle() },
                onExpandDirectories: { collapsedDirectories = [] },
                onCollapseDirectories: { collapsedDirectories = fileTree.directoryPaths }
            )
        })
        .focusedSceneValue(\.diffMenu, menuActions(context))
        .task(id: commitScope) {
            cursor.reset()
            // Ancestry is supplementary. Never delay or clear the patch for this lookup.
            mergedIn = nil
            let merged = try? await Self.findMergedInCommit(for: commit.hash, in: folder.url)
            guard !Task.isCancelled else { return }
            mergedIn = merged
        }
        .task(id: CommitLoadKey(commit: commit, ignoreWhitespace: ignoreWhitespace)) {
            guard commit.parentHashes.count != 2 else { return }
            await loadDiff()
        }
        .errorSheet($error, operation: "Load Differences")
    }

    private func applySummary(_ prepared: DiffLoading.Prepared) {
        fileTree = prepared.tree
        collapsedDirectories.formIntersection(fileTree.directoryPaths)
        shortstat = GitSummary.describe(prepared.statistics)
    }

    private func loadDiff() async {
        loadingDiff = true
        defer { if !Task.isCancelled { loadingDiff = false } }
        do {
            let detail = try await GitRuntime.run(GitShow(directory: folder.url, object: commit.hash, ignoreWhitespace: ignoreWhitespace))
            let prepared = try await DiffLoading.prepare(detail.diff, expanded: fileExpansion.isExpanded)
            try Task.checkCancellation()
            fileDiffs = prepared.files
            applySummary(prepared)
        } catch {
            guard !Task.isCancelled else { return }
            fileDiffs = []
            shortstat = ""
            self.error = error
        }
    }

    private func bottomBarFileDiff() -> Binding<[ExpandableModel<FileDiff>]> {
        if commit.parentHashes.count == 2 {
            return mergeCommitViewTab == 0 ? .constant([]) : $mergeCommitFilesChanged
        } else {
            return $fileDiffs
        }
    }

    /// Opens collapsed directories above a file so the navigator can scroll to it.
    private func revealInTree(_ path: String) {
        guard changeFileLayout == .tree else { return }
        collapsedDirectories.subtract(ChangeFileTree.ancestorDirectories(of: path))
    }

    private func menuActions(_ context: DiffReviewContext) -> MenuActions {
        var actions = MenuActions()
        let files = context.files
        guard !files.wrappedValue.isEmpty else { return actions }
        actions[.filterDiff] = { filter.toggle() }
        actions[.expandAll] = {
            files.wrappedValue = files.wrappedValue.settingExpansion(true)
        }
        actions[.collapseAll] = {
            files.wrappedValue = files.wrappedValue.settingExpansion(false)
        }
        if changeFileLayout == .tree {
            actions[.expandDirectories] = { collapsedDirectories = [] }
            actions[.collapseDirectories] = { collapsedDirectories = fileTree.directoryPaths }
        }
        context.install(into: &actions)
        return actions
    }

    private static func findMergedInCommit(for hash: String, in directory: URL) async throws -> Commit? {
        let mergeHashes = try await GitRuntime.run(GitRevisionHashes(
            directory: directory,
            revisions: ["--merges", "--ancestry-path", "--reverse", "\(hash)..HEAD"]
        ))
        guard let mergeHash = mergeHashes.first,
              let mergeCommit = try await GitRuntime.run(GitLog(
                  directory: directory,
                  number: 1,
                  revisionRange: [mergeHash]
              )).first,
              let firstParent = mergeCommit.parentHashes.first else {
            return nil
        }
        let notOnFirstParent = try await GitRuntime.run(RevisionDiffQuery(
            directory: directory,
            arguments: ["rev-list", "--count", "--max-count=1", hash, "^" + firstParent, "--"]
        )).trimmingCharacters(in: .whitespacesAndNewlines)
        return Int(notOnFirstParent) == 1 ? mergeCommit : nil
    }
}
