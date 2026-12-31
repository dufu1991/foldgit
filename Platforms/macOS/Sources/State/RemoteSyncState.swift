import FoldGitCore
import Foundation
import Observation

@MainActor
@Observable final class RemoteSyncState {
    var folderURL: URL?
    var branch: Branch?
    private(set) var tracking: TrackingBranch?
    var shouldPull = false
    var shouldPush = false
    var syncError: String?
    private var generation = 0

    @discardableResult
    func sync(fetchRemote: Bool = true, snapshot: HistorySnapshot? = nil) async -> Bool {
        generation += 1
        let request = generation
        guard let folderURL, let branch, !branch.isDetached else {
            tracking = nil
            shouldPull = false
            shouldPush = false
            return false
        }
        if !fetchRemote, let snapshot, snapshot.branchName == branch.name, let derived = snapshot.tracking {
            self.tracking = derived
            syncError = nil
            shouldPull = derived.behind > 0
            shouldPush = derived.ahead > 0
            return false
        }
        do {
            var refsChanged = false
            if fetchRemote {
                let beforeRefs = try? await HistorySnapshot.refDigest(in: folderURL)
                try await RemoteUpdateService.shared.execute(GitFetch(directory: folderURL))
                let afterRefs = try? await HistorySnapshot.refDigest(in: folderURL)
                refsChanged = beforeRefs == nil || afterRefs == nil || beforeRefs != afterRefs
            }
            let tracking = try await TrackingBranch.inspect(in: folderURL, branch: branch.name)
            guard request == generation, !Task.isCancelled else { return false }
            self.tracking = tracking
            syncError = nil
            shouldPull = (tracking?.behind ?? 0) > 0
            shouldPush = tracking.map { $0.upstream == nil || $0.ahead > 0 } ?? false
            return refsChanged
        } catch {
            guard request == generation, !Task.isCancelled else { return false }
            tracking = nil
            syncError = error.localizedDescription
            shouldPull = false
            shouldPush = false
            return false
        }
    }
}
