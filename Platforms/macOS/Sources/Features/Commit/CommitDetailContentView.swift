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
    @State private var isFilteringDiff = false
    @State private var diffFilterQuery = ""
    @State private var filterFocusRequest = UUID()

    private struct CommitLoadKey: Hashable {
        let commit: Commit
        let ignoreWhitespace: Bool
    }

    private var reviewScope: String {
        "\(folder.identity.path)#\(commit.hash)"
    }

    private var trimmedFilterQuery: String {
        diffFilterQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        ScrollView {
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
                    if isFilteringDiff || !trimmedFilterQuery.isEmpty {
                        diffFilterBar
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
        .environment(\.diffReviewScope, reviewScope)
        .textSelection(.enabled)
        .scrollEdgeEffectStyle(.hard, for: .vertical)
        .safeAreaBar(edge: .bottom, spacing: 0, content: {
            let activeFiles = bottomBarFileDiff()
            let reviewFiles = activeFiles.wrappedValue
            CommitDetailBottomBar(
                fileDiffs: activeFiles,
                shortstat: shortstat,
                changeFileLayout: $changeFileLayout,
                ignoreWhitespace: $ignoreWhitespace,
                reviewedCount: DiffReviewStore.shared.viewedCount(for: reviewFiles.map(\.model.changeTreePath), scope: reviewScope),
                totalFiles: reviewFiles.count,
                onClearViewed: { DiffReviewStore.shared.clear(scope: reviewScope) },
                isFiltering: isFilteringDiff || !trimmedFilterQuery.isEmpty,
                onToggleFilter: toggleDiffFilter,
                onExpandDirectories: { collapsedDirectories = [] },
                onCollapseDirectories: { collapsedDirectories = fileTree.directoryPaths }
            )
        })
        .focusedSceneValue(\.diffMenu, menuActions)
        .task(id: reviewScope) {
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
            fileDiffs = prepared.files.map { entry in
                DiffReviewStore.shared.isViewed(entry.model.changeTreePath, scope: reviewScope)
                    ? ExpandableModel(isExpanded: false, model: entry.model) : entry
            }
            applySummary(prepared)
        } catch {
            guard !Task.isCancelled else { return }
            fileDiffs = []
            shortstat = ""
            self.error = error
        }
    }

    private var diffFilterBar: some View {
        let allFiles = bottomBarFileDiff().wrappedValue
        let matchedCount = trimmedFilterQuery.isEmpty
            ? allFiles.count
            : allFiles.count { $0.model.matchesFilter(trimmedFilterQuery) }
        return HStack(spacing: 8) {
            NativeSearchField(text: $diffFilterQuery,
                              placeholder: String(localized: "Filter Files or Diff Content"),
                              accessibilityIdentifier: "diffFilterField",
                              focusRequest: filterFocusRequest) { query, composing in
                if !composing { diffFilterQuery = query }
            }
            .frame(maxWidth: 320, minHeight: 26, maxHeight: 26)
            if !trimmedFilterQuery.isEmpty {
                Text(verbatim: "\(matchedCount) / \(allFiles.count)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("Close", systemImage: "xmark.circle.fill") {
                diffFilterQuery = ""
                isFilteringDiff = false
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Close Filter")
            .accessibilityLabel(Text("Close Filter"))
        }
        .padding(.vertical, 8)
    }

    private func toggleDiffFilter() {
        if isFilteringDiff && trimmedFilterQuery.isEmpty {
            isFilteringDiff = false
        } else {
            isFilteringDiff = true
            filterFocusRequest = UUID()
        }
    }
    
    private func bottomBarFileDiff() -> Binding<[ExpandableModel<FileDiff>]> {
        if commit.parentHashes.count == 2 {
            return mergeCommitViewTab == 0 ? .constant([]) : $mergeCommitFilesChanged
        
        } else {
            return $fileDiffs
        }
    }

    private var menuActions: MenuActions {
        var actions = MenuActions()
        let files = bottomBarFileDiff()
        guard !files.wrappedValue.isEmpty else { return actions }
        actions[.filterDiff] = toggleDiffFilter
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
