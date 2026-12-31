import FoldGitCore
import Foundation
import Observation

/// Pauses background monitoring without tearing down FSEvents streams while a window is inactive.
@MainActor final class MonitorGate {
    private(set) var isActive: Bool
    private var waiters: [UUID: CheckedContinuation<Void, any Error>] = [:]

    init(isActive: Bool = false) {
        self.isActive = isActive
    }

    func setActive(_ active: Bool) {
        guard isActive != active else { return }
        isActive = active
        if active {
            let pending = waiters.values
            waiters.removeAll()
            for continuation in pending {
                continuation.resume()
            }
        }
    }

    func waitUntilActive() async throws {
        try Task.checkCancellation()
        if isActive { return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if isActive {
                    continuation.resume()
                } else {
                    waiters[id] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelWaiter(id)
            }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }
}

@MainActor
@Observable final class WorktreeStore {
    private(set) var families: [URL: [GitWorktree]] = [:]
    private(set) var errors: [URL: String] = [:]
    /// Status lives beside the worktree list, so every view that has the list can read it.
    let statuses = WorktreeStatusStore()

    func list(for url: URL) -> [GitWorktree] { families[key(url)] ?? [] }
    func worktree(at url: URL) -> GitWorktree? { list(for: url).first { $0.id == key(url) } }
    func contains(_ url: URL) -> Bool { worktree(at: url) != nil }

    func sidebarBranch(for url: URL, showInformation: Bool, showRepositoryBranch: Bool) -> String? {
        guard showInformation ? list(for: url).count > 1 : showRepositoryBranch,
              let tree = worktree(at: url), !tree.isBare else { return nil }
        return tree.branch ?? String(localized: "Detached HEAD")
    }

    func repositoryIdentity(for url: URL) -> URL { list(for: url).first?.id ?? key(url) }

    func showsInformation(for url: URL?, global: Bool, preferences: RepositoryWorktreePreferences) -> Bool {
        guard let url else { return false }
        return preferences.isEnabled(for: repositoryIdentity(for: url), global: global)
    }

    func visibility(for url: URL?, showInformation: Bool, currentBranch: String? = nil) -> WorktreeVisibility {
        guard let url else { return WorktreeVisibility(showInformation: showInformation) }
        return WorktreeVisibility(showInformation: showInformation,
            linkedBranches: Set(list(for: url).filter { !$0.isMain && !$0.isBare }.compactMap(\.branch)),
            currentBranch: currentBranch ?? worktree(at: url)?.branch)
    }

    /// Explicit sidebar entries keep their groups. Only one anchor displays unsaved related directories.
    func sidebarChildren(for url: URL, savedOrder: [URL: Int]) -> [GitWorktree] {
        let identity = key(url)
        guard let trees = families[identity], trees.count > 1 else { return [] }
        let savedMain = trees.first { $0.isMain && savedOrder[$0.id] != nil }?.id
        let anchor = savedMain ?? trees.compactMap { tree in savedOrder[tree.id].map { (tree.id, $0) } }
            .min { $0.1 < $1.1 }?.0
        guard anchor == identity else { return [] }
        return trees.filter { !$0.isBare && $0.id != identity && savedOrder[$0.id] == nil }
    }

    func replacementAnchor(removing url: URL, saved: [WorkspaceEntry], family: URL) -> URL? {
        guard saved.contains(where: { $0.identity == key(url) }) else { return nil }
        let remaining = list(for: family).filter { !$0.isBare && !$0.isPrunable }
        let remainingIDs = Set(remaining.map(\.id))
        guard !saved.contains(where: { $0.identity != key(url) && remainingIDs.contains($0.identity) }) else { return nil }
        return remaining.first?.url
    }

    func destination(for branch: String, in directory: URL) -> GitWorktree? {
        list(for: directory).first { $0.branch == branch && $0.id != key(directory) }
    }

    func source(for url: URL) -> URL {
        let trees = list(for: url)
        return trees.first { !$0.isPrunable && FileManager.default.fileExists(atPath: $0.url.path) }?.url ?? url
    }

    func refresh(_ url: URL) async throws {
        let trees = try await GitRuntime.run(GitWorktreeList(directory: source(for: url)))
        apply(trees, for: url)
    }

    private func apply(_ trees: [GitWorktree], for url: URL) {
        // Polling repeats this every few seconds; unchanged results must not invalidate the sidebar.
        var updatedFamilies = families
        var updatedErrors = errors
        for identity in list(for: url).map(\.id) { updatedFamilies[identity] = nil; updatedErrors[identity] = nil }
        for tree in trees { updatedFamilies[tree.id] = trees }
        updatedFamilies[key(url)] = trees
        updatedErrors[key(url)] = nil
        if updatedFamilies != families { families = updatedFamilies }
        if updatedErrors != errors { errors = updatedErrors }
    }

    private func clearRepository(at url: URL) {
        let rootKey = key(url)
        var updatedFamilies = families
        var updatedErrors = errors
        for identity in list(for: url).map(\.id) {
            updatedFamilies[identity] = nil
            updatedErrors[identity] = nil
        }
        updatedFamilies[rootKey] = nil
        updatedErrors[rootKey] = nil
        if updatedFamilies != families { families = updatedFamilies }
        if updatedErrors != errors { errors = updatedErrors }
    }

    func refreshRepositories(_ urls: [URL]) async {
        var uniqueKeys: Set<URL> = []
        var roots: [URL] = []
        for url in urls {
            let rootKey = key(url)
            guard uniqueKeys.insert(rootKey).inserted else { continue }
            guard RepositoryLocation.availability(at: source(for: url)) == .available else {
                clearRepository(at: url)
                continue
            }
            roots.append(url)
        }
        var start = roots.startIndex
        while start < roots.endIndex {
            guard !Task.isCancelled else { return }
            let batch = roots[start..<min(start + 4, roots.endIndex)]
            start = batch.endIndex
            let inputs = batch.map { ($0, source(for: $0)) }
            let results = await withTaskGroup(of: (URL, Result<[GitWorktree], Error>).self) { group in
                for (url, sourceURL) in inputs {
                    group.addTask {
                        do {
                            return (url, .success(try await GitRuntime.run(GitWorktreeList(directory: sourceURL))))
                        } catch {
                            return (url, .failure(error))
                        }
                    }
                }
                var collected: [(URL, Result<[GitWorktree], Error>)] = []
                for await entry in group { collected.append(entry) }
                return collected
            }
            guard !Task.isCancelled else { return }
            for (url, result) in results {
                switch result {
                case .success(let trees):
                    apply(trees, for: url)
                case .failure(let error):
                    let rootKey = key(url)
                    if errors[rootKey] != error.localizedDescription {
                        errors[rootKey] = error.localizedDescription
                    }
                }
            }
        }
    }

    func execute(_ operation: WorktreeOperation, in directory: URL) async throws {
        let source = source(for: directory)
        try await GitRuntime.run(GitWorktreeCommand(directory: source, operation: operation))
        try await refresh(source)
    }

    /// Branch subtitles need HEAD changes, without scanning working files or loading status counts.
    func monitorBranches(_ families: [[GitWorktree]], minimumInterval: Duration = .seconds(2), gate: MonitorGate? = nil) async {
        guard !families.isEmpty else { return }
        do { try await gate?.waitUntilActive() } catch { return }
        guard let statusPlan = try? await RepositoryChangeMonitor.statusWatchPlan(for: families), !Task.isCancelled else { return }
        let plan = RepositoryChangeMonitor.StatusWatchPlan(roots: statusPlan.roots.filter { $0.kind != .files },
                                                          families: statusPlan.families)
        let feed = RepositoryChangeMonitor.statusChanges(in: plan)
        await refreshRepositories(families.compactMap { $0.first?.url })
        for await _ in feed.ticks {
            do {
                try await gate?.waitUntilActive()
                try await Task.sleep(for: minimumInterval)
                try await gate?.waitUntilActive()
            } catch { return }
            guard !Task.isCancelled else { return }
            let listPaths = feed.take().listPaths
            guard !listPaths.isEmpty else { continue }
            await refreshRepositories(listPaths.map { URL(fileURLWithPath: $0) })
        }
    }

    /// Keeps the statuses of `families` current until cancelled: one full read, then reads limited to the worktrees
    /// that file events or app mutations touched. During builds or installs events never stop, so reads start at
    /// most once per `minimumInterval` and each one covers everything that changed while the previous one ran.
    func monitorStatuses(_ families: [[GitWorktree]], minimumInterval: Duration = .seconds(2), gate: MonitorGate? = nil) async {
        guard !families.isEmpty else { return }
        do { try await gate?.waitUntilActive() } catch { return }
        guard let plan = try? await RepositoryChangeMonitor.statusWatchPlan(for: families), !Task.isCancelled else { return }
        let feed = RepositoryChangeMonitor.statusChanges(in: plan)
        await statuses.refresh(families)
        let clock = ContinuousClock()
        var last = clock.now
        for await _ in feed.ticks {
            do {
                try await gate?.waitUntilActive()
                try await clock.sleep(until: last.advanced(by: minimumInterval))
                try await gate?.waitUntilActive()
            } catch { return }
            let change = feed.take()
            guard !change.isEmpty else { continue }
            last = clock.now
            await refreshAffected(change)
        }
    }

    func refreshAffected(_ change: RepositoryChangeMonitor.StatusChange) async {
        var visited: Set<URL> = []
        for path in change.paths.union(change.listPaths) {
            let url = URL(fileURLWithPath: path)
            let family = list(for: url)
            guard let anchor = family.first(where: { !$0.isBare && !$0.isPrunable && FileManager.default.fileExists(atPath: $0.url.path) }),
                  visited.insert(anchor.id).inserted else { continue }
            // Plain edits and staging leave the worktree list as it is; only HEAD and worktree changes reload it.
            if family.contains(where: { change.listPaths.contains($0.id.path) }) {
                do {
                    try await refresh(anchor.url)
                } catch {
                    guard !Task.isCancelled else { return }
                    errors[anchor.id] = error.localizedDescription
                    continue
                }
            }
            await statuses.refresh([list(for: anchor.url)], onlyPaths: change.paths)
        }
    }

    private func key(_ url: URL) -> URL { RepositoryLocation.canonical(url) }
}

/// Display filtering never changes repository data or branch occupancy checks.
struct WorktreeVisibility: Equatable {
    var showInformation = true
    var linkedBranches: Set<String> = []
    var currentBranch: String?

    func showsBranch(_ name: String) -> Bool {
        guard !showInformation, !name.hasPrefix("HEAD -> ") else { return true }
        let branch = name.hasPrefix("refs/heads/") ? String(name.dropFirst(11)) : name
        return branch == currentBranch || !linkedBranches.contains(branch)
    }

    func branches(_ branches: [Branch]) -> [Branch] {
        branches.filter { $0.isCurrent || showsBranch($0.name) }
    }

    func decorations(_ names: [String]) -> [String] { names.filter(showsBranch) }
}
