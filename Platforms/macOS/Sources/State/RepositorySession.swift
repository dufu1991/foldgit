import FoldGitCore
import Foundation
import Observation

/// Window-local presentation state. Stale refreshes cannot overwrite a newer repository request.
@MainActor
@Observable final class RepositorySession {
    var history = HistoryStore()
    var remote = RemoteSyncState()
    private(set) var mergeState: GitMergeState?
    private(set) var branch: Branch?
    private(set) var unavailableReason: RepositoryAvailability?
    private(set) var error: (any Error)?
    private var generation = 0

    func recordUnavailableIfNeeded(in directory: URL, error: any Error) -> Bool {
        guard let reason = RepositoryLocation.unavailableReason(at: directory, after: error) else { return false }
        markUnavailable(reason, in: directory)
        return true
    }

    private func markUnavailable(_ reason: RepositoryAvailability, in directory: URL) {
        unavailableReason = reason
        branch = nil
        mergeState = nil
        error = nil
        remote.folderURL = directory
        remote.branch = nil
        remote.syncError = nil
        history.directory = directory
        history.removeAll()
    }

    func refresh(in directory: URL, fetchRemote: Bool, loadHistory: Bool = true) async {
        generation += 1
        let request = generation
        let availability = RepositoryLocation.availability(at: directory)
        guard availability == .available else {
            markUnavailable(availability, in: directory)
            return
        }
        do {
            async let merge = GitMergeState.read(in: directory)
            // Only a detached HEAD needs the full listing, which names the detached commit.
            var branch = try await GitRuntime.run(GitCurrentBranch(directory: directory)).map { Branch(name: $0, isCurrent: true) }
            if branch == nil { branch = try await GitRuntime.run(GitBranch(directory: directory)).current }
            guard request == generation, !Task.isCancelled else { return }
            unavailableReason = nil
            self.branch = branch
            history.directory = directory
            remote.folderURL = directory
            remote.branch = branch
            // Show cached local history immediately, then incorporate any fetched ref updates.
            let branchName: String? = branch?.isDetached == true ? nil : branch?.name
            if loadHistory { await history.refresh(branch: .some(branchName)) }
            else { history.synchronizeScopeWithPreferences() }
            guard request == generation, !Task.isCancelled else { return }
            if loadHistory, let historyError = history.error,
               let reason = RepositoryLocation.unavailableReason(at: directory, after: historyError) {
                markUnavailable(reason, in: directory)
                return
            }
            let mergeState = try await merge
            guard request == generation, !Task.isCancelled else { return }
            self.mergeState = mergeState
            let refsChanged = await remote.sync(fetchRemote: fetchRemote, snapshot: loadHistory ? history.snapshot : nil)
            guard request == generation, !Task.isCancelled else { return }
            if fetchRemote && loadHistory && refsChanged { await history.refresh(branch: .some(branchName)) }
            guard request == generation, !Task.isCancelled else { return }
            unavailableReason = nil
            error = loadHistory ? history.error : nil
        } catch {
            guard request == generation, !Task.isCancelled else { return }
            if !recordUnavailableIfNeeded(in: directory, error: error) {
                unavailableReason = nil
                self.error = error
            }
        }
    }
}
