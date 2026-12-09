import FoldGitTestSupport
import Foundation
import Testing
@testable import FoldGitCore

struct Phase4CoreTests {
    @Test func gitBlameAttributesCommittedAndUncommittedLines() async throws {
        let repository = try await TestRepository.create()
        defer { repository.remove() }

        try repository.write("sample.swift", "let one = 1\nlet two = 2\n")
        try await repository.commit("First sample commit")
        try repository.write("sample.swift", "let one = 1\nlet two = 2\nlet three = 3\nlet four = 4\n")
        try await repository.commit("Second sample commit")
        try repository.write("sample.swift", "let one = 1\nlet two = 2\nlet three = 3\nlet four = 4\nlet draft = 5\n")

        let blame = try await GitRuntime.run(GitBlame(directory: repository.url, path: "sample.swift"))
        #expect(blame[1]?.summary == "First sample commit")
        #expect(blame[2]?.summary == "First sample commit")
        #expect(blame[1]?.isUncommitted == false)
        #expect(blame[3]?.summary == "Second sample commit")
        #expect(blame[4]?.summary == "Second sample commit")
        #expect(blame[3]?.commitHash == blame[4]?.commitHash)
        #expect(blame[5]?.isUncommitted == true)
    }

    @Test func gitGrepSupportsCaseRegexAndEmptyResultsWithoutError() async throws {
        let repository = try await TestRepository.create()
        defer { repository.remove() }

        try repository.write("Sources/Alpha.swift", "func HelloWorld() {}\nlet count = 42\n")
        try repository.write("Sources/Beta.swift", "let answer = 99\n")
        try await repository.commit("Add search fixtures")

        let insensitive = try await GitRuntime.run(GitGrep(directory: repository.url, query: "helloworld", caseSensitive: false))
        #expect(insensitive.count == 1)
        #expect(insensitive[0].path == "Sources/Alpha.swift")
        #expect(insensitive[0].lineNumber == 1)

        let sensitiveMiss = try await GitRuntime.run(GitGrep(directory: repository.url, query: "helloworld", caseSensitive: true))
        #expect(sensitiveMiss.isEmpty)

        let regexMatches = try await GitRuntime.run(GitGrep(directory: repository.url, query: "let [a-z]+ = [0-9]+", useRegex: true))
            .filter { $0.path.hasPrefix("Sources/") }
        #expect(regexMatches.count == 2)
    }

    @Test func gitReflogReadsRecentHeadEntries() async throws {
        let repository = try await TestRepository.create()
        defer { repository.remove() }

        try repository.write("a.txt", "v1\n")
        try await repository.commit("Initial commit")
        try repository.write("a.txt", "v2\n")
        try await repository.commit("Reflog second commit")

        let entries = try await GitRuntime.run(GitReflog(directory: repository.url, limit: 10))
        #expect(!entries.isEmpty)
        #expect(entries[0].selector == "HEAD@{0}")
        #expect(entries[0].subject.contains("Reflog second commit"))
    }

    @Test func linePatchBuilderStagesUnstagesAndDiscardsSelectedLines() async throws {
        let repository = try await TestRepository.create()
        defer { repository.remove() }

        try repository.write("lines.txt", "line1\nline2\nline3\nline4\n")
        try await repository.commit("Base lines")

        // Modify two separate lines inside one hunk, then stage only the first addition.
        try repository.write("lines.txt", "line1\nline2-edited\nline3\nline4-edited\n")
        let unstagedRaw = try await GitRuntime.run(GitDiff(directory: repository.url))
        let unstagedDiff = try Diff(raw: unstagedRaw)
        let fileDiff = try #require(unstagedDiff.fileDiffs.first)
        let chunk = try #require(fileDiff.chunks.first)

        let firstChangeIDs = Set(chunk.lines.filter {
            ($0.kind == .removed || $0.kind == .added) && $0.raw.contains("line2")
        }.map(\.id))
        let stagePatch = try #require(LinePatchBuilder.buildPatch(
            fileDiff: fileDiff, chunk: chunk, selectedLineIndices: firstChangeIDs, staging: true
        ))
        try await IndexStaging.apply(IndexSelection(paths: [], patch: stagePatch), staging: true, in: repository.url)

        let stagedContents = try await repository.git(["show", ":lines.txt"])
        #expect(stagedContents == "line1\nline2-edited\nline3\nline4")

        // Now discard the remaining unselected line4 modification from working tree.
        let remainingRaw = try await GitRuntime.run(GitDiff(directory: repository.url))
        let remainingDiff = try Diff(raw: remainingRaw)
        let remFile = try #require(remainingDiff.fileDiffs.first)
        let remChunk = try #require(remFile.chunks.first)
        let remIDs = Set(remChunk.lines.filter { $0.kind == .added || $0.kind == .removed }.map(\.id))
        let discardPatch = try #require(LinePatchBuilder.buildPatch(
            fileDiff: remFile, chunk: remChunk, selectedLineIndices: remIDs, staging: true
        ))
        try await WorktreeDiscarding.discard(IndexSelection(paths: [], patch: discardPatch), in: repository.url)

        let worktreeAfterDiscard = try String(contentsOf: repository.url.appendingPathComponent("lines.txt"), encoding: .utf8)
        #expect(worktreeAfterDiscard == "line1\nline2-edited\nline3\nline4\n")

        // Stage a brand-new commit with two lines changed, then unstage only line2.
        try repository.write("lines.txt", "line1\nline2-final\nline3\nline4-final\n")
        try await GitRuntime.run(GitAddPathspec(directory: repository.url, pathspec: "lines.txt"))
        let stagedRaw = try await GitRuntime.run(GitDiff(directory: repository.url, cached: true))
        let stagedDiff = try Diff(raw: stagedRaw)
        let sFile = try #require(stagedDiff.fileDiffs.first)
        let sChunk = try #require(sFile.chunks.first)
        let unstageLine4IDs = Set(sChunk.lines.filter {
            ($0.kind == .removed || $0.kind == .added) && $0.raw.contains("line4")
        }.map(\.id))
        let unstagePatch = try #require(LinePatchBuilder.buildPatch(
            fileDiff: sFile, chunk: sChunk, selectedLineIndices: unstageLine4IDs, staging: false
        ))
        try await IndexStaging.apply(IndexSelection(paths: [], patch: unstagePatch), staging: false, in: repository.url)

        let stagedAfterPartialUnstage = try await repository.git(["show", ":lines.txt"])
        #expect(stagedAfterPartialUnstage == "line1\nline2-final\nline3\nline4")
    }

    @Test func fileLineDiffStatusParsesAddedModifiedAndDeletedMarkers() {
        let unifiedZero = """
        @@ -2,0 +3,2 @@
        +new1
        +new2
        @@ -8,1 +10,1 @@
        -old
        +changed
        @@ -15,2 +16,0 @@
        -deleted1
        -deleted2
        """
        let marks = FileLineDiffStatus.parse(unifiedZeroDiff: unifiedZero)
        #expect(marks[3] == .added)
        #expect(marks[4] == .added)
        #expect(marks[10] == .modified)
        #expect(marks[16] == .deletedBelow)
    }

    @Test func conflictMarkerParserHandlesTwoWayAndDiff3Conflicts() {
        let text = """
        header
        <<<<<<< HEAD
        let a = 1
        ||||||| base
        let a = 0
        =======
        let a = 2
        >>>>>>> feature
        footer
        """
        #expect(ConflictMarkerParser.hasConflicts(text))
        let segments = ConflictMarkerParser.parse(text)
        #expect(segments.count == 3)
        if case let .conflict(id, oursLabel, ours, base, theirsLabel, theirs) = segments[1] {
            #expect(oursLabel == "HEAD")
            #expect(ours == "let a = 1")
            #expect(base == "let a = 0")
            #expect(theirsLabel == "feature")
            #expect(theirs == "let a = 2")
            let resolvedOurs = ConflictMarkerParser.resolve(segments, choices: [id: .ours])
            #expect(resolvedOurs == "header\nlet a = 1\nfooter")
            let resolvedBoth = ConflictMarkerParser.resolve(segments, choices: [id: .both])
            #expect(resolvedBoth == "header\nlet a = 1\nlet a = 2\nfooter")
            #expect(!ConflictMarkerParser.hasConflicts(resolvedBoth))
        } else {
            Issue.record("Expected conflict segment at index 1")
        }
    }
}
