import FoldGitCore
import Foundation
import Observation

@MainActor
@Observable final class HistoryStore {
    struct ScrollRequest: Equatable {
        let id = UUID()
        let target: String
    }

    private let defaults: UserDefaults
    private let readWorkingTree: @Sendable (URL) async throws -> WorktreeSnapshot
    private(set) var scope = HistoryScope.currentBranch
    private(set) var snapshot: HistorySnapshot? {
        didSet {
            cachedSquashSelectionError = nil
            if oldValue?.headHash != snapshot?.headHash { graphRevision &+= 1 }
        }
    }
    private(set) var graphRevision = 0
    private(set) var scrollRequest: ScrollRequest?
    private(set) var isRevealingIncoming = false
    var selectedHashes = Set<String>() {
        didSet { cachedSquashSelectionError = nil }
    }
    var selectionAnchor: String?
    var number = 100

    /// Views read this on every render, so the chain walk only runs after its inputs change.
    @ObservationIgnored private var cachedSquashSelectionError: String??
    var squashSelectionError: String? {
        if let cachedSquashSelectionError {
            // Keep observation tracking even when the cached value is returned.
            access(keyPath: \.selectedHashes); access(keyPath: \.commits)
            access(keyPath: \.snapshot); access(keyPath: \.searchText)
            return cachedSquashSelectionError
        }
        let error =
            searchText.isEmpty
            ? GitSquash.selectionError(selectedHashes, commits: commits, head: snapshot?.headHash)
            : "Clear the commit search before squashing commits."
        cachedSquashSelectionError = .some(error)
        return error
    }

    func select(_ hash: String, extending: Bool, comparing: Bool) {
        if extending, let anchor = selectionAnchor, searchText.isEmpty {
            let chain = commits.firstParentChain(from: snapshot?.headHash).map(\.hash)
            if let start = chain.firstIndex(of: anchor), let end = chain.firstIndex(of: hash) {
                selectedHashes = Set(chain[min(start, end)...max(start, end)])
            } else if let start = commits.firstIndex(where: { $0.hash == anchor }),
                let end = commits.firstIndex(where: { $0.hash == hash })
            {
                // Outside the first-parent chain, fall back to the rows between them as displayed.
                selectedHashes = Set(commits[min(start, end)...max(start, end)].map(\.hash))
            } else {
                selectedHashes = [hash]; selectionAnchor = hash
            }
        } else if comparing, let anchor = selectionAnchor {
            selectedHashes = selectedHashes.contains(hash) ? selectedHashes.subtracting([hash]) : [anchor, hash]
            if !selectedHashes.contains(anchor) { selectionAnchor = selectedHashes.first }
        } else {
            selectedHashes = [hash]; selectionAnchor = hash
        }
    }

    init(defaults: UserDefaults = .standard,
         readWorkingTree: @escaping @Sendable (URL) async throws -> WorktreeSnapshot = { try await WorktreeSnapshotCache.sharedRead(in: $0) }) {
        self.defaults = defaults
        self.readWorkingTree = readWorkingTree
    }

    private var preferencePath: String? { directory.map(RepositoryLocation.key(for:)) }

    private func savedScope() -> HistoryScope {
        guard let preferencePath,
              let values = defaults.dictionary(forKey: PreferenceKey.repositoryHistoryScopes.rawValue) as? [String: String],
              let value = values[preferencePath], let scope = HistoryScope(rawValue: value) else { return .currentBranch }
        return scope
    }

    private func saveScope() {
        guard let preferencePath else { return }
        var values = defaults.dictionary(forKey: PreferenceKey.repositoryHistoryScopes.rawValue) as? [String: String] ?? [:]
        values[preferencePath] = scope.rawValue
        defaults.set(values, forKey: PreferenceKey.repositoryHistoryScopes.rawValue)
    }

    func setScope(_ scope: HistoryScope) async {
        guard changeScope(to: scope) else { return }
        saveScope()
        await reload(limit: number)
    }

    @discardableResult
    func synchronizeScopeWithPreferences() -> Bool {
        guard directory != nil else { return false }
        return changeScope(to: savedScope())
    }

    func reloadSavedScope() async {
        guard synchronizeScopeWithPreferences() else { return }
        await reload(limit: number)
    }

    private func changeScope(to scope: HistoryScope) -> Bool {
        guard self.scope != scope else { return false }
        cancelSearch()
        self.scope = scope
        invalidateSearchIndex()
        return true
    }

    func scroll(to id: String?) {
        guard let id, logs().contains(where: { $0.id == id }) else { return }
        scrollRequest = ScrollRequest(target: id)
    }

    func isOutsideCurrentBranch(_ hash: String) -> Bool { snapshot?.outsideCurrentBranch.contains(hash) == true }
    func isIncoming(_ hash: String) -> Bool { snapshot?.incomingHashes.contains(hash) == true }
    func isOutgoing(_ hash: String) -> Bool { snapshot?.outgoing.contains(hash) == true }

    /// Load through the target even when unrelated branches fill the first page.
    func revealIncoming() async -> String? {
        guard !isRevealingIncoming else { return nil }
        isRevealingIncoming = true
        defer { isRevealingIncoming = false }
        cancelSearch()
        scope = .allCommits
        saveScope()
        searchText = ""
        invalidateSearchIndex()
        var request = generation + 1
        await reload(limit: number)
        guard request == generation, error == nil, let snapshot, let directory,
              let target = snapshot.incoming.first else { return nil }
        if !commits.contains(where: { $0.id == target }) {
            do {
                let hashes = try await GitRuntime.run(GitRevisionHashes(directory: directory, revisions: snapshot.revisions(for: .allCommits)))
                guard request == generation, let index = hashes.firstIndex(of: target) else { return nil }
                request += 1
                await reload(limit: max(number, index + 1))
            } catch {
                if request == generation { self.error = error }
                return nil
            }
        }
        guard request == generation, commits.contains(where: { $0.id == target }) else { return nil }
        scrollRequest = ScrollRequest(target: target)
        return target
    }
    var directory: URL? {
        didSet {
            if oldValue != directory {
                cancelSearch()
                invalidateSearchIndex()
                snapshot = nil
                scope = savedScope()
                selectedHashes = []; selectionAnchor = nil
                commits = []
                notCommitted = nil
                totalCommitsCount = nil
                error = nil
            }
        }
    }
    private(set) var searchText = "" {
        didSet {
            cachedSquashSelectionError = nil
            if oldValue != searchText { graphRevision &+= 1 }
        }
    }
    private(set) var isSearching = false
    @ObservationIgnored private(set) var searchTask: Task<Void, Never>?
    private var snapshotIsStale = true
    private var reloadRequest: Int?
    private(set) var isLoadingWorkingTree = false
    private var searchIndex: CommitSearchIndex?
    private var matchingHashes: [String] = []
    var commits: [Commit] = [] {
        didSet {
            cachedSquashSelectionError = nil
            graphRevision &+= 1
        }
    }
    var notCommitted: NotCommitted? {
        didSet {
            if oldValue != notCommitted { graphRevision &+= 1 }
        }
    }
    var totalCommitsCount: Int?
    var error: (any Error)?
    private var generation = 0
    private(set) var isLoadingMore = false
    var canLoadMore: Bool { !isSearching && (totalCommitsCount.map { $0 > commits.count } ?? false) }

    func logs() -> [Log] {
        let history = commits.map(Log.committed)
        guard searchText.isEmpty else { return history }
        return notCommitted.map { $0.isEmpty ? history : [.notCommitted] + history } ?? history
    }

    /// Composition events cancel pending work but never submit the marked text.
    func search(_ text: String, isComposing: Bool = false) {
        cancelSearch()
        guard !isComposing else { return }
        searchText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        isSearching = true
        searchTask = Task {
            do {
                if !searchText.isEmpty { try await Task.sleep(for: .milliseconds(300)) }
                try Task.checkCancellation()
                await reload(limit: number, includeWorkingTree: false)
            } catch is CancellationError {
                // A newer input owns the loading state and the result.
            } catch { self.error = error }
        }
    }

    func cancelSearch() {
        searchTask?.cancel()
        searchTask = nil
        generation += 1
        isSearching = false
    }

    func refresh() async {
        if !synchronizeScopeWithPreferences() { invalidateSearchIndex() }
        await reload(limit: max(number, commits.count))
    }

    func update() async { await refresh() }

    func revealWorkingTree() async {
        cancelSearch()
        searchText = ""
        await refresh()
        guard error == nil else { return }
        scrollRequest = ScrollRequest(target: Log.notCommitted.id)
    }

    func revealHead() async -> String? {
        cancelSearch()
        searchText = ""
        await refresh()
        guard error == nil, let snapshot, let target = snapshot.headHash, let directory else { return nil }
        if !commits.contains(where: { $0.hash == target }) {
            let request = generation
            do {
                let hashes = try await GitRuntime.run(GitRevisionHashes(directory: directory, revisions: snapshot.revisions(for: scope)))
                guard request == generation, let index = hashes.firstIndex(of: target) else { return nil }
                await reload(limit: max(number, index + 1))
            } catch { self.error = error; return nil }
        }
        guard commits.contains(where: { $0.hash == target }) else { return nil }
        scrollRequest = ScrollRequest(target: target)
        return target
    }

    private func invalidateSearchIndex() { searchIndex = nil; snapshotIsStale = true; matchingHashes = []; generation += 1 }

    private func searchResults(in directory: URL, revisions: [String], text: String, request: Int) async throws -> [String] {
        let index: CommitSearchIndex
        if let searchIndex { index = searchIndex }
        else {
            index = try await GitRuntime.run(GitCommitSearchIndex(directory: directory, revisions: revisions))
            guard request == generation else { throw CancellationError() }
            searchIndex = index
        }
        let matching = Task.detached(priority: .userInitiated) { try index.hashes(matching: text) }
        return try await withTaskCancellationHandler { try await matching.value } onCancel: { matching.cancel() }
    }

    private func reload(limit: Int, includeWorkingTree: Bool = true) async {
        generation += 1
        let request = generation
        guard let directory else { removeAll(); return }
        let text = searchText
        reloadRequest = request
        isLoadingWorkingTree = includeWorkingTree
        defer {
            if reloadRequest == request {
                reloadRequest = nil
                isLoadingWorkingTree = false
            }
            if request == generation { isSearching = false }
        }
        do {
            let currentSnapshot: HistorySnapshot
            if let snapshot, !snapshotIsStale { currentSnapshot = snapshot }
            else { currentSnapshot = try await HistorySnapshot.read(in: directory, scope: scope) }
            guard request == generation, !Task.isCancelled else { return }
            let revisions = currentSnapshot.revisions(for: scope)
            // Let the first page appear while Git counts commits and scans working files.
            async let worktree = includeWorkingTree ? readWorkingTree(directory) : nil
            async let revisionCount = text.isEmpty && !revisions.isEmpty
                ? GitRuntime.run(GitRevListCount(directory: directory, revisions: revisions)) : 0
            let history: [Commit]
            let hashes: [String]
            if revisions.isEmpty {
                history = []
                hashes = []
            } else if text.isEmpty {
                hashes = []
                history = try await GitRuntime.run(GitLog(directory: directory, number: limit, revisionRange: revisions))
            } else {
                hashes = try await searchResults(in: directory, revisions: revisions, text: text, request: request)
                try Task.checkCancellation()
                guard request == generation else { return }
                history = hashes.isEmpty ? [] : try await GitRuntime.run(GitCommitSearchPage(directory: directory, hashes: Array(hashes.prefix(limit))))
            }
            guard request == generation, !Task.isCancelled else { return }
            snapshot = currentSnapshot
            snapshotIsStale = false
            if commits != history { commits = history }
            matchingHashes = hashes

            let count = text.isEmpty ? try await revisionCount : hashes.count
            guard request == generation, !Task.isCancelled else { return }
            totalCommitsCount = count
            let worktreeSnapshot = try await worktree
            guard request == generation, !Task.isCancelled else { return }
            if let worktreeSnapshot {
                WorktreeSnapshotCache.store(worktreeSnapshot, in: directory)
                if notCommitted != worktreeSnapshot.changes { notCommitted = worktreeSnapshot.changes }
            }
            error = nil
        } catch {
            guard request == generation, !Task.isCancelled, !(error is CancellationError) else { return }
            self.error = error
        }
    }

    func removeAll() {
        cancelSearch()
        invalidateSearchIndex()
        commits = []
        notCommitted = nil
        totalCommitsCount = nil
        error = nil
    }

    func logViewTask(_ log: Log) async {
        if case .committed(let commit) = log, commit == commits.last { await loadMore() }
    }

    /// Keyboard navigation pages in early, so moving down never waits at the last loaded row.
    func loadMoreIfApproaching(_ id: String, within distance: Int = 20) async {
        guard let index = commits.firstIndex(where: { $0.id == id }), commits.count - index <= distance else { return }
        await loadMore()
    }

    func loadMore() async {
        guard let directory, canLoadMore, !isLoadingMore, reloadRequest == nil else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let request = generation
        do {
            let additional: [Commit]
            if searchText.isEmpty {
                guard let snapshot else { return }
                additional = try await GitRuntime.run(GitLog(directory: directory, number: number, skip: commits.count,
                                                            revisionRange: snapshot.revisions(for: scope)))
            } else {
                let page = Array(matchingHashes.dropFirst(commits.count).prefix(number))
                guard !page.isEmpty else { return }
                additional = try await GitRuntime.run(GitCommitSearchPage(directory: directory, hashes: page))
            }
            guard request == generation, !Task.isCancelled else { return }
            let existing = Set(commits.map(\.id))
            commits.append(contentsOf: additional.filter { !existing.contains($0.id) })
        } catch {
            guard request == generation, !Task.isCancelled else { return }
            self.error = error
        }
    }

    func nextLogID(logID: String) -> String? {
        if logID == Log.notCommitted.id { return commits.first?.id }
        guard let index = commits.firstIndex(where: { $0.id == logID }), index + 1 < commits.count else { return nil }
        return commits[index + 1].id
    }

    func previousLogID(logID: String) -> String? {
        guard logID != Log.notCommitted.id, let index = commits.firstIndex(where: { $0.id == logID }) else { return nil }
        if index == 0 { return searchText.isEmpty && notCommitted?.isEmpty == false ? Log.notCommitted.id : nil }
        return commits[index - 1].id
    }
}

/// The latest working tree read for each recent repository. The changes view shows it at once while its own
/// read waits in the repository queue, which a fetch started on opening can hold for seconds.
@MainActor enum WorktreeSnapshotCache {
    private static let capacity = 8
    private static var snapshots: [String: WorktreeSnapshot] = [:]
    private static var recentKeys: [String] = []
    private static var inFlightReads: [String: Task<WorktreeSnapshot, Error>] = [:]

    static func sharedRead(in directory: URL) async throws -> WorktreeSnapshot {
        try Task.checkCancellation()
        let key = RepositoryLocation.key(for: directory)
        let task: Task<WorktreeSnapshot, Error>
        if let existing = inFlightReads[key] {
            task = existing
        } else {
            let created = Task<WorktreeSnapshot, Error> { @MainActor in
                defer { inFlightReads[key] = nil }
                let snapshot = try await WorktreeSnapshot.read(in: directory)
                store(snapshot, in: directory)
                return snapshot
            }
            inFlightReads[key] = created
            task = created
        }
        let snapshot = try await task.value
        try Task.checkCancellation()
        return snapshot
    }

    static func snapshot(in directory: URL) -> WorktreeSnapshot? {
        snapshots[RepositoryLocation.key(for: directory)]
    }

    static func store(_ snapshot: WorktreeSnapshot, in directory: URL) {
        let key = RepositoryLocation.key(for: directory)
        snapshots[key] = snapshot
        recentKeys.removeAll { $0 == key }
        recentKeys.append(key)
        if recentKeys.count > capacity { snapshots[recentKeys.removeFirst()] = nil }
    }
}
