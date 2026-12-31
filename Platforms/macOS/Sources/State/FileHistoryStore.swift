import FoldGitCore
import Foundation
import Observation

enum RepositoryBrowseMode: String, CaseIterable, Codable {
    case commits, files

    var titleResource: LocalizedStringResource {
        switch self {
        case .commits: "Git View"
        case .files: "Source View"
        }
    }

    var title: String { String(localized: titleResource) }

    var toolbarIdentifier: String {
        switch self {
        case .commits: "repositoryGitView"
        case .files: "repositorySourceView"
        }
    }
}

enum RepositoryFileDetailMode: String {
    case history, content
}

/// Window-local, demand-loaded state. File content changes do not invalidate committed history.
@MainActor
@Observable final class FileHistoryStore {
    private(set) var detailMode = RepositoryFileDetailMode.content
    let content = FileContentStore()
    private(set) var directory: URL?
    private(set) var isActive = false
    private(set) var selectedPath: String?
    var pendingLineJump: FileLineJumpRequest?
    private(set) var revealRequest: UUID?
    private(set) var selectedEntry: FileHistoryEntry?
    private(set) var entries: [FileHistoryEntry] = []
    private struct RowIndex: Sendable {
        let revision = UUID()
        let rows: [ChangeFileTree.Row]
        let byID: [ChangeFileTree.Row.ID: Int]

        init(_ rows: [ChangeFileTree.Row] = []) {
            self.rows = rows
            byID = Dictionary(uniqueKeysWithValues: rows.indices.lazy.map { (rows[$0].id, $0) })
        }
    }
    private var visible = RowIndex()
    var rows: [ChangeFileTree.Row] { visible.rows }
    var rowsRevision: UUID { visible.revision }
    func offset(for id: ChangeFileTree.Row.ID) -> Int? { visible.byID[id] }
    func row(for id: ChangeFileTree.Row.ID) -> ChangeFileTree.Row? { visible.byID[id].map { rows[$0] } }
    func rowID(forFilePath path: String) -> ChangeFileTree.Row.ID? { visible.byID[.file(path)] == nil ? nil : .file(path) }
    func containsFile(path: String) -> Bool { files.pathSet.contains(path) }
    private(set) var fileCount = 0
    private(set) var collapsedDirectories: Set<String> = []
    private(set) var searchText = ""
    private(set) var canLoadMore = false
    private(set) var isLoadingFiles = false
    private(set) var isPreparingRows = false
    private(set) var displayedSearch = ""
    private(set) var isLoadingHistory = false
    private(set) var isLoadingDiff = false
    private(set) var diff: Diff?
    var error: (any Error)?
    var backgroundError: (any Error)?
    let pageSize: Int
    typealias HistoryReader = @Sendable (URL, String, String, Int) async throws -> [FileHistoryEntry]
    typealias DiffReader = @Sendable (URL, FileHistoryEntry) async throws -> Diff
    @ObservationIgnored private let readHistory: HistoryReader
    @ObservationIgnored private let readDiff: DiffReader

    @ObservationIgnored private(set) var refreshTask: Task<Void, Never>?
    @ObservationIgnored private(set) var historyTask: Task<Void, Never>?
    @ObservationIgnored private(set) var diffTask: Task<Void, Never>?
    @ObservationIgnored private(set) var treeTask: Task<Void, Never>?
    private var files = RepositoryFileIndex.Files([])
    private var savedExpansion: Set<String>?
    private(set) var head: String?
    private var hasSnapshot = false
    private var hasHistory = false
    private var historyGeneration = 0
    private var diffGeneration = 0
    private var refreshGeneration = 0
    private var treeGeneration = 0
    private var searchCollapsedDirectories: Set<String> = []
    private var pendingRevealPath: String?

    private struct Page {
        let entries: [FileHistoryEntry]
        let canLoadMore: Bool
        let textBytes: Int
    }
    // Cache only small histories; the currently displayed history can grow through explicit pagination.
    @ObservationIgnored private var histories: [String: Page] = [:]
    @ObservationIgnored private var recentPaths: [String] = []
    @ObservationIgnored private var diffs: [FileHistoryEntry: Diff] = [:]
    @ObservationIgnored private var recentDiffs: [FileHistoryEntry] = []

    init(pageSize: Int = 50,
         readHistory: @escaping HistoryReader = { directory, path, revision, limit in
             try await GitRuntime.run(GitFileHistory(directory: directory, path: path, revision: revision, limit: limit))
         },
         readDiff: @escaping DiffReader = { directory, entry in
             try await GitRuntime.run(GitFileHistoryDiff(directory: directory, entry: entry))
         }) {
        precondition(pageSize > 0)
        self.pageSize = pageSize
        self.readHistory = readHistory
        self.readDiff = readDiff
    }

    func activate(in directory: URL) {
        if self.directory != directory {
            suspendQueries()
            detailMode = .content
            self.directory = directory
            selectedPath = nil
            revealRequest = nil
            selectedEntry = nil
            entries = []
            diff = nil
            files = RepositoryFileIndex.Files([])
            visible = RowIndex()
            savedExpansion = nil
            fileCount = 0
            collapsedDirectories = []
            searchText = ""
            displayedSearch = ""
            searchCollapsedDirectories = []
            pendingRevealPath = nil
            head = nil
            hasSnapshot = false
            hasHistory = false
            histories = [:]
            recentPaths = []
            diffs = [:]
            recentDiffs = []
            error = nil
            backgroundError = nil
        }
        isActive = true
        backgroundError = nil
        refresh(activating: true)
    }

    func deactivate() {
        isActive = false
        suspendQueries()
        // Do not pin an entire large index in each inactive repository tab.
        if files.paths.count >= 10_000 {
            savedExpansion = files.directories.subtracting(collapsedDirectories)
            files = RepositoryFileIndex.Files([])
            collapsedDirectories = []
            visible = RowIndex()
        }
    }

    /// Called before repository writes too, so long-running readers can release the command queue.
    func suspendQueries() {
        content.hide()
        refreshGeneration += 1
        historyGeneration += 1
        diffGeneration += 1
        treeGeneration += 1
        refreshTask?.cancel()
        historyTask?.cancel()
        diffTask?.cancel()
        treeTask?.cancel()
        isPreparingRows = false
        isLoadingFiles = false
        isLoadingHistory = false
        isLoadingDiff = false
    }

    func refresh(activating: Bool = false) {
        guard isActive, let directory else { return }
        if detailMode == .content {
            content.show(directory: directory, path: selectedPath)
            content.refresh()
        }
        refreshTask?.cancel()
        refreshGeneration += 1
        let request = refreshGeneration
        isLoadingFiles = true
        refreshTask = Task {
            do {
                let index = RepositoryFileIndex.shared
                if activating, !hasSnapshot || savedExpansion != nil, let preview = await index.preview(in: directory) {
                    try Task.checkCancellation()
                    showFiles(preview.files)
                } else if !activating && hasSnapshot {
                    try await Task.sleep(for: .milliseconds(150))
                }
                let snapshot = try await index.read(in: directory, afterChange: !activating)
                try Task.checkCancellation()
                guard request == refreshGeneration else { return }
                let changedHistory = !hasSnapshot || head != snapshot.head
                showFiles(snapshot.files)
                head = snapshot.head
                hasSnapshot = true
                if changedHistory {
                    histories = [:]
                    recentPaths = []
                    hasHistory = false
                }
                if let selectedPath, !files.pathSet.contains(selectedPath), detailMode == .history { selectFile(nil) }
                else if selectedPath != nil && (changedHistory || (!hasHistory && !isLoadingHistory)) { loadHistory() }
                else if diff == nil && !isLoadingDiff, let selectedEntry { selectCommit(selectedEntry) }
                isLoadingFiles = false
                error = nil
                backgroundError = nil
            } catch {
                guard !Task.isCancelled, request == refreshGeneration else { return }
                isLoadingFiles = false
                self.backgroundError = error
            }
        }
    }

    private func showFiles(_ next: RepositoryFileIndex.Files) {
        let changed = files !== next
        if changed {
            if let savedExpansion {
                collapsedDirectories = next.directories.subtracting(savedExpansion)
                self.savedExpansion = nil
            } else if files.directories.isEmpty {
                collapsedDirectories = next.directories
            } else {
                collapsedDirectories.formIntersection(next.directories)
                collapsedDirectories.formUnion(next.directories.subtracting(files.directories))
            }
            files = next
            fileCount = next.paths.count
        }
        let reveal = pendingRevealPath
        if let reveal {
            expandParents(of: reveal)
            if next.pathSet.contains(reveal) { pendingRevealPath = nil }
        }
        if changed || reveal != nil || treeTask?.isCancelled == true { updateRows() }
    }

    func openFile(_ path: String, line: Int? = nil, revealInTree: Bool = true) {
        if let line {
            pendingLineJump = FileLineJumpRequest(path: path, line: max(1, line))
        } else if pendingLineJump?.path != path {
            pendingLineJump = nil
        }
        if detailMode == .history, selectedPath != path { selectFile(nil) }
        selectDetailMode(.content)
        guard revealInTree else {
            selectFile(path)
            return
        }
        if rowID(forFilePath: path) != nil {
            selectFile(path)
            revealRequest = UUID()
        } else {
            revealFile(path)
        }
    }

    /// A context menu can request history for a tab other than the one currently displayed.
    func openHistory(for path: String) {
        if selectedPath != path { selectFile(nil) }
        selectDetailMode(.history)
        if selectedPath != path { revealFile(path) }
    }

    func revealFile(_ path: String) {
        pendingRevealPath = path
        expandParents(of: path)
        searchText = ""
        searchCollapsedDirectories = []
        updateRows()
        selectFile(path)
        revealRequest = UUID()
    }

    private func expandParents(of path: String) {
        var parent = (path as NSString).deletingLastPathComponent
        while !parent.isEmpty && parent != "." {
            collapsedDirectories.remove(parent)
            parent = (parent as NSString).deletingLastPathComponent
        }
    }

    func selectFile(_ path: String?) {
        guard selectedPath != path else { return }
        if pendingLineJump?.path != path { pendingLineJump = nil }
        historyTask?.cancel()
        diffTask?.cancel()
        historyGeneration += 1
        diffGeneration += 1
        selectedPath = path
        entries = []
        selectedEntry = nil
        diff = nil
        canLoadMore = false
        isLoadingHistory = false
        isLoadingDiff = false
        hasHistory = false
        error = nil
        if detailMode == .content, let directory {
            content.show(directory: directory, path: path)
            return
        }
        guard let path else { return }
        if let page = histories[path] {
            entries = page.entries
            canLoadMore = page.canLoadMore
            hasHistory = true
            touchHistory(path)
            if let first = entries.first { selectCommit(first) }
        } else { loadHistory() }
    }

    func loadMore() {
        guard canLoadMore, !isLoadingHistory else { return }
        loadHistory(append: true)
    }

    private func loadHistory(append: Bool = false) {
        guard isActive, detailMode == .history, let directory, let path = selectedPath, hasSnapshot else { return }
        historyTask?.cancel()
        historyGeneration += 1
        let request = historyGeneration
        let skip = append ? entries.count : 0
        let previousSelection = selectedEntry?.id
        if !append {
            entries = []
            selectedEntry = nil
            diffTask?.cancel()
            diffGeneration += 1
            diff = nil
            isLoadingDiff = false
        }
        guard let head else {
            isLoadingHistory = false
            entries = []
            canLoadMore = false
            hasHistory = true
            return
        }
        isLoadingHistory = true
        historyTask = Task {
            do {
                let page = try await readHistory(directory, path, head, skip + pageSize + 1)
                try Task.checkCancellation()
                guard request == historyGeneration else { return }
                entries = Array(page.prefix(skip + pageSize))
                canLoadMore = page.count > skip + pageSize
                hasHistory = true
                isLoadingHistory = false
                cacheHistory(path)
                if !append, let selection = entries.first(where: { $0.id == previousSelection }) ?? entries.first {
                    selectCommit(selection)
                }
                error = nil
            } catch {
                guard !Task.isCancelled, request == historyGeneration else { return }
                isLoadingHistory = false
                self.error = error
            }
        }
    }

    func selectCommit(_ entry: FileHistoryEntry) {
        guard isActive, detailMode == .history, let directory else { return }
        diffTask?.cancel()
        diffGeneration += 1
        let request = diffGeneration
        selectedEntry = entry
        diff = nil
        error = nil
        if let cached = diffs[entry] {
            diff = cached
            recentDiffs.removeAll { $0 == entry }
            recentDiffs.append(entry)
            isLoadingDiff = false
            return
        }
        isLoadingDiff = true
        diffTask = Task {
            do {
                let patch = try await readDiff(directory, entry)
                try Task.checkCancellation()
                guard request == diffGeneration else { return }
                diff = patch
                isLoadingDiff = false
                if patch.raw.utf8.count <= 2 * 1_024 * 1_024 {
                    diffs[entry] = patch
                    recentDiffs.append(entry)
                    while recentDiffs.count > 6 || diffs.values.reduce(0, { $0 + $1.raw.utf8.count }) > 8 * 1_024 * 1_024 {
                        diffs[recentDiffs.removeFirst()] = nil
                    }
                }
            } catch {
                guard !Task.isCancelled, request == diffGeneration else { return }
                isLoadingDiff = false
                self.error = error
            }
        }
    }

    func selectDetailMode(_ mode: RepositoryFileDetailMode) {
        guard detailMode != mode else { return }
        detailMode = mode
        if mode == .content {
            historyGeneration += 1
            diffGeneration += 1
            historyTask?.cancel()
            diffTask?.cancel()
            isLoadingHistory = false
            isLoadingDiff = false
            if isActive, let directory { content.show(directory: directory, path: selectedPath) }
        } else {
            content.hide()
            if !hasHistory { loadHistory() }
            else if diff == nil, let selectedEntry { selectCommit(selectedEntry) }
        }
    }

    func search(_ text: String) {
        searchText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        searchCollapsedDirectories = []
        updateRows(debounce: !searchText.isEmpty && files.paths.count > 2_000)
    }

    func isDirectoryCollapsed(_ path: String) -> Bool {
        (searchText.isEmpty ? collapsedDirectories : searchCollapsedDirectories).contains(path)
    }

    func toggleDirectory(_ path: String) {
        if searchText.isEmpty {
            if !collapsedDirectories.insert(path).inserted { collapsedDirectories.remove(path) }
        } else {
            if !searchCollapsedDirectories.insert(path).inserted { searchCollapsedDirectories.remove(path) }
        }
        updateRows()
    }

    func collapseDirectories() {
        if searchText.isEmpty { collapsedDirectories = files.directories }
        else { searchCollapsedDirectories = files.directories }
        updateRows()
    }

    private func updateRows(debounce: Bool = false) {
        treeTask?.cancel()
        treeGeneration += 1
        let request = treeGeneration
        let files = files
        let collapsed = searchText.isEmpty ? collapsedDirectories : searchCollapsedDirectories
        let text = searchText
        isPreparingRows = true
        treeTask = Task {
            defer { if request == treeGeneration { isPreparingRows = false } }
            do {
                if debounce { try await Task.sleep(for: .milliseconds(80)) }
                let calculation = Task.detached(priority: .userInitiated) {
                    if text.isEmpty { return RowIndex(files.visibleRows(collapsed: collapsed)) }
                    let matches = files.paths.filter { !Task.isCancelled && $0.localizedStandardContains(text) }
                    guard !Task.isCancelled else { return RowIndex() }
                    return RowIndex(ChangeFileTree(untrackedFiles: matches).visibleRows(collapsedDirectories: collapsed))
                }
                let result = await withTaskCancellationHandler { await calculation.value } onCancel: { calculation.cancel() }
                try Task.checkCancellation()
                guard request == treeGeneration else { return }
                displayedSearch = text
                visible = result
            } catch { /* A newer search or directory expansion owns the result. */ }
        }
    }

    private func touchHistory(_ path: String) {
        recentPaths.removeAll { $0 == path }
        recentPaths.append(path)
    }

    private func cacheHistory(_ path: String) {
        let textBytes = entries.reduce(0) { total, entry in
            let commit = entry.commit
            let fields = [commit.hash, commit.author, commit.authorEmail, commit.authorDate, commit.title, commit.body]
                + commit.parentHashes + [entry.oldPath, entry.newPath].compactMap { $0 }
            return total + fields.reduce(0) { $0 + $1.utf8.count }
        }
        if entries.count <= 1_000 && textBytes <= 1_024 * 1_024 {
            histories[path] = Page(entries: entries, canLoadMore: canLoadMore, textBytes: textBytes)
            touchHistory(path)
        } else {
            histories[path] = nil
            recentPaths.removeAll { $0 == path }
        }
        while recentPaths.count > 8 || histories.values.reduce(0, { $0 + $1.entries.count }) > 1_000
            || histories.values.reduce(0, { $0 + $1.textBytes }) > 4 * 1_024 * 1_024 {
            histories[recentPaths.removeFirst()] = nil
        }
    }
}

extension RepositoryFileIndex.Files {
    /// Only materialize and sort the children of expanded directories.
    func visibleRows(collapsed: Set<String>) -> [ChangeFileTree.Row] {
        typealias Row = ChangeFileTree.Row
        var result: [Row] = []
        func append(_ parent: String, depth: Int) {
            guard !Task.isCancelled else { return }
            for folders in [true, false] {
                let paths = folders ? subdirectories[parent] : children[parent]
                guard let paths else { continue }
                let rows = paths.map { path in
                    let name = path.lastIndex(of: "/").map { String(path[path.index(after: $0)...]) } ?? path
                    return Row(id: folders ? .directory(path) : .file(path), path: path, name: name, depth: depth)
                }.sorted {
                    let order = $0.name.localizedStandardCompare($1.name)
                    return order == .orderedSame ? $0.path < $1.path : order == .orderedAscending
                }
                for row in rows {
                    result.append(row)
                    if folders && !collapsed.contains(row.path) { append(row.path, depth: depth + 1) }
                }
            }
        }
        append("", depth: 0)
        return result
    }
}
