import AppKit
import FoldGitCore
import FoldGitTestSupport
import Foundation
import Testing
@testable import FoldGit

@MainActor
struct StagingStoreTests {
    @Test func loadsSnapshotAndComputesStagedAndUnstagedState() async throws {
        let repository = try await TestRepository.create(commits: 1)
        defer { repository.remove() }
        try repository.write("staged.txt", "staged line\n")
        try await repository.git(["add", "staged.txt"])
        try repository.write("tracked.txt", "initial\n")
        try await repository.commit("Add tracked")
        try repository.write("tracked.txt", "modified\n")
        try repository.write("untracked.txt", "new\n")

        let store = StagingStore()
        await store.updateChanges(in: repository.url, fileExpansion: .expanded)

        #expect(store.updateChangesError == nil)
        #expect(store.canStage)
        #expect(store.expandableFileDiffs.map(\.model.changeTreePath) == ["tracked.txt"])
        #expect(store.status?.untrackedFiles == ["untracked.txt"])
        #expect(!store.diffShortStat.isEmpty)
        #expect(store.cachedExpandableFileDiffs.isEmpty)

        try repository.write("staged2.txt", "hello\n")
        try await repository.git(["add", "staged2.txt"])
        await store.updateChanges(in: repository.url, fileExpansion: .collapsed)
        #expect(store.cachedExpandableFileDiffs.map(\.model.changeTreePath) == ["staged2.txt"])
        #expect(store.cachedExpandableFileDiffs.allSatisfy { !$0.isExpanded })
    }

    @Test func selectionAndDiscardConfirmationRespectTrackAndUntrackedFiles() async throws {
        let repository = try await TestRepository.create(commits: 0)
        defer { repository.remove() }
        try repository.write("a.swift", "let a = 1\n")
        try repository.write("b.swift", "let b = 1\n")
        try await repository.commit("Initial")
        try repository.write("a.swift", "let a = 2\n")
        try repository.write("b.swift", "let b = 2\n")
        try repository.write("c.swift", "let c = 3\n")

        let store = StagingStore()
        await store.updateChanges(in: repository.url, fileExpansion: .expanded)

        store.select("a.swift", staged: false, layout: .list, flags: [])
        #expect(store.selectedUnstaged == ["a.swift"])
        store.select("c.swift", staged: false, layout: .list, flags: [.shift])
        #expect(store.selectedUnstaged == ["a.swift", "b.swift", "c.swift"])

        store.requestDiscard(["a.swift", "c.swift"], disableCommitOperations: true)
        #expect(store.pendingDiscard == nil)

        store.requestDiscard(["a.swift", "c.swift"], disableCommitOperations: false)
        let discard = try #require(store.pendingDiscard)
        #expect(discard.tracked == ["a.swift"])
        #expect(discard.untracked == ["c.swift"])
    }

    @Test func staleSnapshotErrorDoesNotOverwriteNewerLoad() async throws {
        let repository = try await TestRepository.create(commits: 1)
        defer { repository.remove() }
        try repository.write("file.txt", "hello\n")

        let (gate, release) = AsyncStream<Void>.makeStream()
        let store = StagingStore { directory in
            for await _ in gate { break }
            return try await WorktreeSnapshot.read(in: directory)
        }
        let first = Task {
            await store.updateChanges(in: repository.url, fileExpansion: .expanded)
        }
        await Task.yield()

        let store2 = StagingStore()
        await store2.updateChanges(in: repository.url, fileExpansion: .expanded)
        #expect(store2.status?.untrackedFiles == ["file.txt"])

        release.finish()
        await first.value
        #expect(store.status?.untrackedFiles == ["file.txt"])
    }
}
