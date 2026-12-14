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

        let single = try await GitRuntime.run(GitBlame(directory: repository.url, path: "sample.swift", line: 4))
        #expect(single.count == 1)
        #expect(single[4] == blame[4])
        let local = try await GitRuntime.run(GitBlame(directory: repository.url, path: "sample.swift", line: 5))
        #expect(local[5]?.isUncommitted == true)
    }

    @Test func blameFollowsOriginalLinesAcrossRenamesAndStopsAtCreation() async throws {
        let repo = try await TestRepository.create(commits: 0)
        defer { repo.remove() }
        let old = "旧 名.txt", path = "new name.txt"
        let initial = "alpha\r\nbeta\r\noriginal\r\ndelta\r\nepsilon\r\nomega\r\n"
        try repo.write(old, initial)
        try await repo.commit("Create file")
        let root = try await repo.git(["rev-parse", "HEAD"])
        try await repo.git(["mv", old, path])
        let changed = "prefix\r\n" + initial.replacingOccurrences(of: "original", with: "changed")
        try repo.write(path, changed)
        try await repo.commit("Rename and edit")
        let renamed = try await repo.git(["rev-parse", "HEAD"])
        try repo.write(path, "later\r\n" + changed)
        try await repo.commit("Shift lines")
        try repo.write(path, "local\r\n" + changed)
        let lines = try await GitRuntime.run(GitBlame(directory: repo.url, path: path))
        let edited = try #require(lines[5])
        #expect(edited.commitHash == renamed)
        #expect(edited.originalLine == 4)
        #expect(edited.originalPath == path)
        #expect(edited.previous?.hash == root)
        #expect(edited.previous?.path == old)
        let mapped = try await edited.previousLocation(in: repo.url)
        #expect(mapped?.line == 3)
        #expect(mapped?.wasAdded == false)
        let change = try #require(try await edited.lineChange(in: repo.url))
        #expect(change.old?.text == "original")
        #expect(change.new?.text == "changed")
        #expect(change.old?.lineNumber == 3)
        #expect(change.new?.lineNumber == 4)
        let inserted = try #require(lines[2])
        #expect(try await inserted.previousLocation(in: repo.url)?.wasAdded == true)
        let snapshot = try await GitRuntime.run(GitBlame(directory: repo.url, path: path, revision: edited.previous))
        #expect(snapshot[3]?.commitHash == root)
        #expect(snapshot[3]?.previous == nil)
        let creation = try #require(try await snapshot[3]?.lineChange(in: repo.url))
        #expect(creation.old == nil)
        #expect(creation.new?.text == "original")
        let local = try #require(lines[1])
        #expect(local.isUncommitted)
        let draft = try #require(try await local.lineChange(in: repo.url))
        #expect(draft.old?.text == "later")
        #expect(draft.new?.text == "local")
        #expect(try await local.previousLocation(in: repo.url)?.line == 1)
        let head = try await GitRuntime.run(GitBlame(directory: repo.url, path: path, revision: local.previous))
        #expect(head[1]?.summary == "Shift lines")
    }

    @Test func lineChangeAlignsAdjacentEditsWithAnInsertion() async throws {
        let repo = try await TestRepository.create(commits: 0)
        defer { repo.remove() }
        let path = "multi.swift"
        try repo.write(path, "let alpha = 1\nlet beta = 2")
        try await repo.commit("First values")
        try repo.write(path, "let alpha = 3\n// 新增内容 😀\nlet beta = 4")
        try await repo.commit("Replace both values")
        let lines = try await GitRuntime.run(GitBlame(directory: repo.url, path: path))
        let added = try #require(try await lines[2]?.lineChange(in: repo.url))
        #expect(added.old == nil)
        #expect(added.new?.text == "// 新增内容 😀")
        let last = try #require(try await lines[3]?.lineChange(in: repo.url))
        #expect(last.old?.text == "let beta = 2")
        #expect(last.new?.text == "let beta = 4")
        #expect(last.new?.changedRanges.isEmpty == false)
        #expect(try await lines[3]?.previousLocation(in: repo.url)?.line == 2)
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
