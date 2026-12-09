import AppKit
import FoldGitCore
import Foundation
import Observation
import SwiftUI

@MainActor
@Observable final class StagingStore {
    var cachedDiffRaw = ""
    var diffRaw = ""
    var cachedDiff: Diff?
    var cachedExpandableFileDiffs: [ExpandableModel<FileDiff>] = []
    var diff: Diff?
    var expandableFileDiffs: [ExpandableModel<FileDiff>] = []
    var status: Status?
    var cachedDiffStat: DiffStat?
    var cachedDiffShortStat = ""
    var diffShortStat = ""
    var updateChangesError: Error?
    var diffFileRefreshID = 0
    var error: Error?
    var isStagingChanges = false

    var stagedTree = ChangeFileTree()
    var unstagedTree = ChangeFileTree()
    var untrackedTree = ChangeFileTree()
    var collapsedStagedDirectories: Set<String> = []
    var collapsedUnstagedDirectories: Set<String> = []
    var collapsedUntrackedDirectories: Set<String> = []
    var isStagedExpanded = true
    var isUnstagedExpanded = true
    var isUntrackedExpanded = true

    var selectedUnstaged: Set<String> = []
    var selectedStaged: Set<String> = []
    var selectionAnchor: String?
    var pendingDiscard: PendingDiscard?
    var lineStagingTarget: LineStagingTarget?
    var expandedUntrackedFiles: Set<String> = []

    var stagedLanding: Set<String> = []
    var unstagedLanding: Set<String> = []
    var stagedScrollTarget: AnyHashable?
    var unstagedScrollTarget: AnyHashable?

    @ObservationIgnored private var updateGeneration = 0
    @ObservationIgnored private var landingGeneration = 0
    @ObservationIgnored private var landingTask: Task<Void, Never>?
    @ObservationIgnored private let readWorkingTree: @Sendable (URL) async throws -> WorktreeSnapshot

    init(readWorkingTree: @escaping @Sendable (URL) async throws -> WorktreeSnapshot = {
        try await WorktreeSnapshotCache.sharedRead(in: $0)
    }) {
        self.readWorkingTree = readWorkingTree
    }

    var notStagedHeaderCaption: String {
        if let untrackedStat = status?.untrackedFilesShortStat, !untrackedStat.isEmpty {
            if diffShortStat.isEmpty {
                return untrackedStat
            } else {
                return String(localized: "\(diffShortStat), \(untrackedStat)",
                              comment: "Joins tracked and untracked change summaries. Translators may change the separator.")
            }
        }
        return diffShortStat
    }

    var canStage: Bool {
        if !diffRaw.isEmpty { return true }
        if let untrackedFiles = status?.untrackedFiles, !untrackedFiles.isEmpty { return true }
        return false
    }

    func setAllDiffExpansion(_ expanded: Bool) {
        cachedExpandableFileDiffs = cachedExpandableFileDiffs.settingExpansion(expanded)
        expandableFileDiffs = expandableFileDiffs.settingExpansion(expanded)
        expandedUntrackedFiles = expanded ? Set(status?.untrackedFiles ?? []) : []
    }

    func setAllDirectoryExpansion(_ expanded: Bool) {
        collapsedStagedDirectories = expanded ? [] : stagedTree.directoryPaths
        collapsedUnstagedDirectories = expanded ? [] : unstagedTree.directoryPaths
        collapsedUntrackedDirectories = expanded ? [] : untrackedTree.directoryPaths
    }

    func stageAll(in directory: URL, fileExpansion: DiffFileExpansion, disableCommitOperations: Bool) {
        guard !disableCommitOperations else { return }
        updateIndex("Stage Changes", in: directory, fileExpansion: fileExpansion, staging: true) {
            try await GitRuntime.run(GitAdd(directory: directory))
        }
    }

    func unstageAll(in directory: URL, fileExpansion: DiffFileExpansion, disableCommitOperations: Bool) {
        guard !disableCommitOperations else { return }
        updateIndex("Unstage Changes", in: directory, fileExpansion: fileExpansion, staging: false) {
            try await GitRuntime.run(GitRestore(directory: directory))
        }
    }

    func stageDirectory(_ path: String, staging: Bool, in directory: URL, fileExpansion: DiffFileExpansion) {
        guard let diff = staging ? diff : cachedDiff else { return }
        let selection = ChangeDirectoryStaging.selection(in: path, diff: diff,
                                                        untrackedFiles: status?.untrackedFiles ?? [], staging: staging)
        guard !selection.isEmpty else { return }
        updateIndex(staging ? "Stage Changes" : "Unstage Changes", in: directory, fileExpansion: fileExpansion, staging: staging) {
            try await IndexStaging.apply(selection, staging: staging, in: directory)
        }
    }

    func stageFileDiff(_ fileDiff: FileDiff, in directory: URL, fileExpansion: DiffFileExpansion) {
        guard let newDiff = diff?.updateFileDiffStage(fileDiff, stage: true) else { return }
        updateIndex("Stage Changes", in: directory, fileExpansion: fileExpansion, staging: true, landing: [fileDiff.changeTreePath]) {
            try await IndexStaging.apply(newDiff.indexSelection(staging: true), staging: true, in: directory)
        }
    }

    func stageChunk(_ chunk: Chunk, in fileDiff: FileDiff, directory: URL, fileExpansion: DiffFileExpansion) {
        guard let newDiff = diff?.updateChunkStage(chunk, in: fileDiff, stage: true) else { return }
        updateIndex("Stage Changes", in: directory, fileExpansion: fileExpansion, staging: true, landing: [fileDiff.changeTreePath]) {
            try await IndexStaging.apply(newDiff.indexSelection(staging: true), staging: true, in: directory)
        }
    }

    func unstageFileDiff(_ fileDiff: FileDiff, in directory: URL, fileExpansion: DiffFileExpansion) {
        guard let newDiff = cachedDiff?.updateFileDiffStage(fileDiff, stage: false) else { return }
        updateIndex("Unstage Changes", in: directory, fileExpansion: fileExpansion, staging: false, landing: [fileDiff.changeTreePath]) {
            try await IndexStaging.apply(newDiff.indexSelection(staging: false), staging: false, in: directory)
        }
    }

    func unstageChunk(_ chunk: Chunk, in fileDiff: FileDiff, directory: URL, fileExpansion: DiffFileExpansion) {
        guard let newDiff = cachedDiff?.updateChunkStage(chunk, in: fileDiff, stage: false) else { return }
        updateIndex("Unstage Changes", in: directory, fileExpansion: fileExpansion, staging: false, landing: [fileDiff.changeTreePath]) {
            try await IndexStaging.apply(newDiff.indexSelection(staging: false), staging: false, in: directory)
        }
    }

    func applySelectedLines(_ indices: Set<Int>, in chunk: Chunk, fileDiff: FileDiff, staging: Bool,
                            in directory: URL, fileExpansion: DiffFileExpansion) {
        guard let patch = LinePatchBuilder.buildPatch(
            fileDiff: fileDiff, chunk: chunk, selectedLineIndices: indices, staging: staging
        ) else { return }
        updateIndex(staging ? "Stage Changes" : "Unstage Changes",
                    in: directory, fileExpansion: fileExpansion,
                    staging: staging, landing: [fileDiff.changeTreePath]) {
            try await IndexStaging.apply(IndexSelection(paths: [], patch: patch), staging: staging, in: directory)
        }
    }

    func discardSelectedLines(_ indices: Set<Int>, in chunk: Chunk, fileDiff: FileDiff,
                              in directory: URL, fileExpansion: DiffFileExpansion) {
        guard let patch = LinePatchBuilder.buildPatch(
            fileDiff: fileDiff, chunk: chunk, selectedLineIndices: indices, staging: true
        ) else { return }
        updateIndex("Discard Changes", in: directory, fileExpansion: fileExpansion) {
            try CommitOperations.requireEnabled()
            try await WorktreeDiscarding.discard(IndexSelection(paths: [], patch: patch), in: directory)
        }
    }

    func stageUntrackedFile(_ file: String, in directory: URL, fileExpansion: DiffFileExpansion) {
        updateIndex("Stage Changes", in: directory, fileExpansion: fileExpansion, staging: true, landing: [file]) {
            try await GitRuntime.run(GitAddPathspec(directory: directory, pathspec: file))
        }
    }

    func stashAll(message: String, in directory: URL, fileExpansion: DiffFileExpansion, onStash: @escaping @MainActor () -> Void) {
        updateIndex("Stash All Changes", in: directory, fileExpansion: fileExpansion) {
            try await GitRuntime.run(GitStash(directory: directory, message: message))
            onStash()
        }
    }

    // MARK: Selection

    func orderedPaths(staged: Bool, layout: ChangeFileLayout) -> [String] {
        let tracked: [String]
        if layout == .tree {
            tracked = (staged ? stagedTree : unstagedTree).rows.filter { !$0.isDirectory }.map(\.path)
        } else {
            tracked = (staged ? cachedExpandableFileDiffs : expandableFileDiffs).map(\.model.changeTreePath)
        }
        guard !staged else { return tracked }
        let untracked = layout == .tree
            ? untrackedTree.rows.filter { !$0.isDirectory }.map(\.path)
            : status?.untrackedFiles ?? []
        return tracked + untracked
    }

    /// Command toggles a row, Shift extends from the last clicked row, and a plain click selects one row.
    func select(_ path: String, staged: Bool, layout: ChangeFileLayout, flags: NSEvent.ModifierFlags = NSEvent.modifierFlags) {
        var selection = staged ? selectedStaged : selectedUnstaged
        if flags.contains(.command) {
            if selection.contains(path) { selection.remove(path) } else { selection.insert(path) }
            selectionAnchor = path
        } else if flags.contains(.shift), let anchor = selectionAnchor, selection.contains(anchor) {
            let order = orderedPaths(staged: staged, layout: layout)
            if let start = order.firstIndex(of: anchor), let end = order.firstIndex(of: path) {
                selection = Set(order[min(start, end)...max(start, end)])
            } else {
                selection = [path]
            }
        } else {
            selection = [path]
            selectionAnchor = path
        }
        if staged {
            selectedStaged = selection
            selectedUnstaged = []
        } else {
            selectedUnstaged = selection
            selectedStaged = []
        }
    }

    func rowContext(staged: Bool, directory: URL, layout: ChangeFileLayout,
                    fileExpansion: DiffFileExpansion, disableCommitOperations: Bool,
                    onSelect: @escaping @MainActor (String) -> Void) -> ChangeRowContext {
        let canChangeIndex = !isStagingChanges && !disableCommitOperations
        let hasConflicts = status?.unmergedFiles.isEmpty == false
        return ChangeRowContext(
            directory: directory,
            isStaged: staged,
            selection: staged ? selectedStaged : selectedUnstaged,
            select: onSelect,
            stage: canChangeIndex ? { [weak self] paths in
                self?.stagePaths(paths, staging: !staged, in: directory, fileExpansion: fileExpansion,
                                 layout: layout, disableCommitOperations: disableCommitOperations)
            } : nil,
            discard: canChangeIndex && !staged ? { [weak self] paths in
                self?.requestDiscard(paths, disableCommitOperations: disableCommitOperations)
            } : nil,
            discardChunk: canChangeIndex && !staged && !hasConflicts ? { [weak self] fileDiff, chunk in
                self?.requestDiscard(fileDiff, chunk: chunk, disableCommitOperations: disableCommitOperations)
            } : nil,
            selectLines: canChangeIndex && !hasConflicts ? { [weak self] fileDiff, chunk, isStaged in
                self?.lineStagingTarget = LineStagingTarget(fileDiff: fileDiff, chunk: chunk, isStaged: isStaged)
            } : nil
        )
    }

    func stageSelection(staged: Bool, in directory: URL, fileExpansion: DiffFileExpansion,
                        layout: ChangeFileLayout, disableCommitOperations: Bool) {
        let selection = staged ? selectedStaged : selectedUnstaged
        guard !isStagingChanges, !disableCommitOperations, !selection.isEmpty else { return }
        stagePaths(selection.sorted(), staging: !staged, in: directory, fileExpansion: fileExpansion,
                   layout: layout, disableCommitOperations: disableCommitOperations)
    }

    func dropFiles(_ items: [String], staged: Bool, in directory: URL, fileExpansion: DiffFileExpansion,
                   layout: ChangeFileLayout, disableCommitOperations: Bool) -> Bool {
        guard !isStagingChanges, !disableCommitOperations else { return false }
        let paths = items.compactMap { ChangeDragPayload.decode($0, droppingInto: staged, directory: directory) }.flatMap { $0 }
        guard !paths.isEmpty else { return false }
        stagePaths(paths, staging: staged, in: directory, fileExpansion: fileExpansion,
                   layout: layout, disableCommitOperations: disableCommitOperations)
        return true
    }

    /// Stages or unstages whole files, including untracked files and both sides of a rename.
    func stagePaths(_ paths: [String], staging: Bool, in directory: URL, fileExpansion: DiffFileExpansion,
                    layout: ChangeFileLayout, disableCommitOperations: Bool) {
        guard !isStagingChanges, !disableCommitOperations, let source = staging ? diff : cachedDiff else { return }
        let wanted = Set(paths)
        var selected = source
        selected.fileDiffs = source.fileDiffs.filter { wanted.contains($0.changeTreePath) }
        var selection = selected.updateAll(stage: staging).indexSelection(staging: staging)
        let renameSources = selected.fileDiffs.filter { $0.change.kind == .renamed }.map(\.fromFilePath)
        let untracked = staging ? (status?.untrackedFiles ?? []).filter(wanted.contains) : []
        selection.paths = Array(Set(selection.paths + renameSources + untracked)).sorted()
        guard !selection.isEmpty else { return }
        updateIndex(staging ? "Stage Changes" : "Unstage Changes", in: directory, fileExpansion: fileExpansion,
                    layout: layout, staging: staging, landing: wanted) {
            try await IndexStaging.apply(selection, staging: staging, in: directory)
        }
    }

    // MARK: Discarding

    func requestDiscard(_ paths: [String], disableCommitOperations: Bool) {
        guard !isStagingChanges, !disableCommitOperations else { return }
        let wanted = Set(paths)
        let tracked = (diff?.fileDiffs ?? []).map(\.changeTreePath).filter(wanted.contains)
        let untracked = (status?.untrackedFiles ?? []).filter(wanted.contains)
        guard !tracked.isEmpty || !untracked.isEmpty else { return }
        pendingDiscard = PendingDiscard(tracked: tracked, untracked: untracked)
    }

    func requestDiscard(_ fileDiff: FileDiff, chunk: Chunk, disableCommitOperations: Bool) {
        guard !isStagingChanges, !disableCommitOperations else { return }
        pendingDiscard = PendingDiscard(tracked: [fileDiff.changeTreePath], untracked: [], chunk: (fileDiff, chunk))
    }

    func performDiscard(_ discard: PendingDiscard, in directory: URL, fileExpansion: DiffFileExpansion,
                        layout: ChangeFileLayout, disableCommitOperations: Bool) {
        pendingDiscard = nil
        guard !isStagingChanges, !disableCommitOperations, let diff else { return }
        let selection: IndexSelection
        if let target = discard.chunk {
            selection = diff.updateChunkStage(target.1, in: target.0, stage: true).indexSelection(staging: true)
        } else {
            let wanted = Set(discard.tracked)
            var selected = diff
            selected.fileDiffs = diff.fileDiffs.filter { wanted.contains($0.changeTreePath) }
            selection = selected.updateAll(stage: true).indexSelection(staging: true)
        }
        updateIndex("Discard Changes", in: directory, fileExpansion: fileExpansion, layout: layout) {
            try CommitOperations.requireEnabled()
            if !selection.isEmpty { try await WorktreeDiscarding.discard(selection, in: directory) }
            if !discard.untracked.isEmpty { try WorktreeDiscarding.trashUntrackedFiles(discard.untracked, in: directory) }
        }
        selectedUnstaged.subtract(discard.untracked)
        if discard.chunk == nil { selectedUnstaged.subtract(discard.tracked) }
    }

    // MARK: Snapshot Loading & Landing Highlights

    func updateChanges(in directory: URL, fileExpansion: DiffFileExpansion,
                       layout: ChangeFileLayout = .tree,
                       commitMessage: Binding<String>? = nil) async {
        updateGeneration += 1
        let request = updateGeneration
        // The read below queues behind other Git work, such as the fetch that runs when a repository opens.
        async let fresh = readWorkingTree(directory)
        if diff == nil, let cached = WorktreeSnapshotCache.snapshot(in: directory) {
            _ = try? await show(cached, request: request, fileExpansion: fileExpansion)
        }
        do {
            let snapshot = try await fresh
            try Task.checkCancellation()
            guard request == updateGeneration else { return }
            WorktreeSnapshotCache.store(snapshot, in: directory)
            guard try await show(snapshot, request: request, fileExpansion: fileExpansion) else { return }
            updateChangesError = nil
            diffFileRefreshID = request
            if let commitMessage {
                Task {
                    if commitMessage.wrappedValue.isEmpty,
                       let message = try? await DefaultMergeCommitMessage(directory: directory).get() {
                        commitMessage.wrappedValue = message
                    }
                }
            }
        } catch {
            guard request == updateGeneration, !Task.isCancelled else { return }
            updateChangesError = OperationFailure("Load Changes", error)
        }
    }

    /// Parses off the main actor, and only when Git's output changed, so large diffs never stall the window.
    private func show(_ snapshot: WorktreeSnapshot, request: Int, fileExpansion: DiffFileExpansion) async throws -> Bool {
        if diff == nil || cachedDiff == nil || snapshot.unstaged != diffRaw || snapshot.staged != cachedDiffRaw {
            let changes = try await Task.detached(priority: .userInitiated) { try ParsedChanges(snapshot) }.value
            guard request == updateGeneration else { return false }
            diffShortStat = GitSummary.describe(changes.unstagedStatistics)
            cachedDiffShortStat = GitSummary.describe(changes.stagedStatistics)
            cachedDiffRaw = snapshot.staged
            diffRaw = snapshot.unstaged
            cachedDiff = changes.staged
            cachedExpandableFileDiffs = changes.staged.fileDiffs.withExpansionState(from: cachedExpandableFileDiffs, defaultIsExpanded: fileExpansion.isExpanded)
            diff = changes.unstaged
            expandableFileDiffs = changes.unstaged.fileDiffs.withExpansionState(from: expandableFileDiffs, defaultIsExpanded: fileExpansion.isExpanded)
            cachedDiffStat = changes.stagedStatistics
            stagedTree = changes.stagedTree
            unstagedTree = changes.unstagedTree
            collapsedStagedDirectories.formIntersection(stagedTree.directoryPaths)
            collapsedUnstagedDirectories.formIntersection(unstagedTree.directoryPaths)
        }
        if status?.untrackedFiles != snapshot.status.untrackedFiles {
            let files = snapshot.status.untrackedFiles
            let tree = await Task.detached(priority: .userInitiated) { ChangeFileTree(untrackedFiles: files) }.value
            guard request == updateGeneration else { return false }
            untrackedTree = tree
            collapsedUntrackedDirectories.formIntersection(tree.directoryPaths)
            expandedUntrackedFiles.formIntersection(files)
        }
        guard request == updateGeneration else { return false }
        status = snapshot.status
        // Keep the selection for files that are still in the same pane.
        let unstagedPaths = paneFiles(staged: false)
        let stagedPaths = paneFiles(staged: true)
        if !selectedUnstaged.isSubset(of: unstagedPaths) { selectedUnstaged.formIntersection(unstagedPaths) }
        if !selectedStaged.isSubset(of: stagedPaths) { selectedStaged.formIntersection(stagedPaths) }
        return true
    }

    private func updateIndex(_ name: LocalizedStringResource, in directory: URL, fileExpansion: DiffFileExpansion,
                             layout: ChangeFileLayout = .tree, refreshing: Bool = true, staging: Bool? = nil,
                             landing: Set<String> = [], _ operation: @escaping @MainActor () async throws -> Void) {
        guard !isStagingChanges else { return }
        isStagingChanges = true
        let before = staging.map { paneFiles(staged: $0) }
        Task {
            defer { isStagingChanges = false }
            do {
                try await operation()
                if refreshing { await updateChanges(in: directory, fileExpansion: fileExpansion, layout: layout) }
            } catch {
                self.error = OperationFailure(name, error)
                return
            }
            if let staging, let before {
                highlightLanding(paneFiles(staged: staging).subtracting(before).union(landing), staged: staging, layout: layout)
            }
        }
    }

    private func paneFiles(staged: Bool) -> Set<String> {
        if staged { return Set(cachedExpandableFileDiffs.map(\.model.changeTreePath)) }
        return Set(expandableFileDiffs.map(\.model.changeTreePath)).union(status?.untrackedFiles ?? [])
    }

    private func highlightLanding(_ paths: Set<String>, staged: Bool, layout: ChangeFileLayout) {
        guard !paths.isEmpty else { return }
        landingGeneration += 1
        let generation = landingGeneration
        let target = paths.sorted().lazy.compactMap { self.scrollTarget(for: $0, staged: staged, layout: layout) }.first
        if staged {
            stagedLanding = paths
            stagedScrollTarget = target
        } else {
            unstagedLanding = paths
            unstagedScrollTarget = target
        }
        landingTask?.cancel()
        landingTask = Task {
            try? await Task.sleep(for: .milliseconds(900))
            // A later update owns the highlight now; leave its rows lit.
            guard !Task.isCancelled, generation == landingGeneration else { return }
            stagedLanding = []
            unstagedLanding = []
            stagedScrollTarget = nil
            unstagedScrollTarget = nil
        }
    }

    private func scrollTarget(for path: String, staged: Bool, layout: ChangeFileLayout) -> AnyHashable? {
        if !staged, status?.untrackedFiles.contains(path) == true {
            guard isUntrackedExpanded else { return AnyHashable(StageLandingAnchor.untrackedFiles) }
            return layout == .tree
                ? treeRowID(path, fileID: path, collapsed: collapsedUntrackedDirectories)
                : AnyHashable(path)
        }
        let files = staged ? cachedExpandableFileDiffs : expandableFileDiffs
        guard let id = files.first(where: { $0.model.changeTreePath == path })?.model.id else { return nil }
        return layout == .tree
            ? treeRowID(path, fileID: id, collapsed: staged ? collapsedStagedDirectories : collapsedUnstagedDirectories)
            : AnyHashable(id)
    }

    private func treeRowID(_ path: String, fileID: String, collapsed: Set<String>) -> AnyHashable {
        var directory = ""
        for part in path.split(separator: "/").dropLast() {
            directory += directory.isEmpty ? String(part) : "/" + part
            if collapsed.contains(directory) { return AnyHashable(ChangeFileTree.Row.ID.directory(directory)) }
        }
        return AnyHashable(ChangeFileTree.Row.ID.file(fileID))
    }
}

/// Unstaged changes the user asked to discard, waiting for confirmation.
struct PendingDiscard {
    let tracked: [String]
    let untracked: [String]
    var chunk: (FileDiff, Chunk)?

    var count: Int { tracked.count + untracked.count }

    var title: String {
        if chunk != nil { return String(localized: "Discard This Hunk?") }
        return String(localized: "Discard Changes to \(count) Files?")
    }

    var message: String {
        var lines = [String(localized: "Unstaged changes will be lost. This can't be undone.")]
        if !untracked.isEmpty {
            lines.append(String(localized: "\(untracked.count) untracked files will be moved to the Trash."))
        }
        return lines.joined(separator: "\n\n")
    }
}

private struct ParsedChanges: Sendable {
    let staged: Diff
    let unstaged: Diff
    let stagedStatistics: DiffStat
    let unstagedStatistics: DiffStat
    let stagedTree: ChangeFileTree
    let unstagedTree: ChangeFileTree

    init(_ snapshot: WorktreeSnapshot) throws {
        staged = try Diff(raw: snapshot.staged)
        unstaged = try Diff(raw: snapshot.unstaged)
        stagedStatistics = DiffStat(diff: staged)
        unstagedStatistics = DiffStat(diff: unstaged)
        stagedTree = ChangeFileTree(fileDiffs: staged.fileDiffs)
        unstagedTree = ChangeFileTree(fileDiffs: unstaged.fileDiffs)
    }
}
