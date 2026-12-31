import Foundation
import Testing
@testable import FoldGitCore
import FoldGitTestSupport

struct CommitSearchTests {
    @Test func matchesAuthorEmailMessageAndBodyAsLiteralUnicodeText() async throws {
        let repository = try await TestRepository.create(commits: 3)
        defer { repository.remove() }
        try await repository.git(["-c", "user.name=李明", "-c", "user.email=ming@example.com", "commit", "--allow-empty", "-m", "fix: 修复中文搜索", "-m", "日本語と한국어。literal [a].* --author=x"])
        let index = try await GitRuntime.run(GitCommitSearchIndex(directory: repository.url))
        let latest = try #require(index.entries.first?.hash)
        for text in ["李明", "MING@EXAMPLE.COM", "修复中文", "日本語", "한국어", "[a].*", "--author=x"] {
            #expect(try index.hashes(matching: text) == [latest])
        }
        #expect(try index.hashes(matching: "missing author") == [])
        #expect(try index.hashes(matching: "commit 0").count == 1)
        #expect(try index.hashes(matching: "example.com").count == 4)
    }

    @Test func indexUsesCurrentHistoryAndPagesPreserveItsOrder() async throws {
        let repository = try await TestRepository.create(commits: 5)
        defer { repository.remove() }
        try await repository.git(["switch", "-c", "unrelated"])
        try await repository.commit("feat: other branch only")
        try await repository.git(["switch", "main"])
        let index = try await GitRuntime.run(GitCommitSearchIndex(directory: repository.url))
        #expect(try index.hashes(matching: "other branch").isEmpty)
        let hashes = try index.hashes(matching: "commit")
        #expect(hashes.count == 5)
        let first = try await GitRuntime.run(GitCommitSearchPage(directory: repository.url, hashes: Array(hashes.prefix(2))))
        let next = try await GitRuntime.run(GitCommitSearchPage(directory: repository.url, hashes: Array(hashes.dropFirst(2).prefix(2))))
        #expect(first.map(\.hash) == Array(hashes.prefix(2)))
        #expect(next.map(\.hash) == Array(hashes.dropFirst(2).prefix(2)))
        #expect(first.map(\.title) == ["feat: commit 4", "feat: commit 3"])
    }

    @Test func matchesCommitHashByPrefixAndFullIdCaseInsensitively() async throws {
        let repository = try await TestRepository.create(commits: 3)
        defer { repository.remove() }
        let index = try await GitRuntime.run(GitCommitSearchIndex(directory: repository.url))
        #expect(index.entries.count == 3)
        for entry in index.entries {
            #expect(try index.hashes(matching: entry.hash) == [entry.hash])
            #expect(try index.hashes(matching: entry.hash.uppercased()) == [entry.hash])
            let shortLower = String(entry.hash.prefix(7))
            let expectedShort = index.entries.map(\.hash).filter { $0.lowercased().hasPrefix(shortLower.lowercased()) }
            #expect(try index.hashes(matching: shortLower) == expectedShort)
            #expect(try index.hashes(matching: shortLower.uppercased()) == expectedShort)
            let prefix4 = String(entry.hash.prefix(4))
            let expected4 = index.entries.map(\.hash).filter { $0.lowercased().hasPrefix(prefix4.lowercased()) }
            #expect(try index.hashes(matching: prefix4) == expected4)
        }

        let sha256Hash = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
        let sha1Hash = "fedcba9876543210fedcba9876543210fedcba98"
        let synthetic = CommitSearchIndex(entries: [
            .init(hash: sha256Hash, author: "Alice", email: "alice@example.com", message: "initial"),
            .init(hash: sha1Hash, author: "Bob", email: "bob@example.com", message: "second"),
        ])
        #expect(try synthetic.hashes(matching: "0123456") == [sha256Hash])
        #expect(try synthetic.hashes(matching: sha256Hash.uppercased()) == [sha256Hash])
        #expect(try synthetic.hashes(matching: "FEDC") == [sha1Hash])
        #expect(try synthetic.hashes(matching: sha1Hash.uppercased()) == [sha1Hash])
        #expect(try synthetic.hashes(matching: "89abcdef").isEmpty)
        #expect(try synthetic.hashes(matching: String(repeating: "a", count: 40)).isEmpty)
        #expect(try synthetic.hashes(matching: "").isEmpty)
    }
}
