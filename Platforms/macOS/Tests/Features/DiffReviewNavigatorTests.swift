import FoldGitCore
import Foundation
import Testing
@testable import FoldGit

@MainActor
struct DiffReviewNavigatorTests {
    private let items = [
        DiffReviewNavigator.Item(id: "a", isExpanded: true, chunkIDs: ["@@ 1", "@@ 2"]),
        DiffReviewNavigator.Item(id: "b", isExpanded: false, chunkIDs: ["@@ 3"]),
        DiffReviewNavigator.Item(id: "c", isExpanded: true, chunkIDs: []),
        DiffReviewNavigator.Item(id: "d", isExpanded: true, chunkIDs: ["@@ 4"]),
    ]

    @Test func movesBetweenFiles() {
        #expect(DiffReviewNavigator.file(after: nil, in: items, forward: true) == .file("a"))
        #expect(DiffReviewNavigator.file(after: .file("a"), in: items, forward: true) == .file("b"))
        #expect(DiffReviewNavigator.file(after: .chunk("a", "@@ 2"), in: items, forward: true) == .file("b"))
        #expect(DiffReviewNavigator.file(after: .file("d"), in: items, forward: true) == nil)
        #expect(DiffReviewNavigator.file(after: .file("b"), in: items, forward: false) == .file("a"))
        // Going back from inside a file first returns to that file's header.
        #expect(DiffReviewNavigator.file(after: .chunk("d", "@@ 4"), in: items, forward: false) == .file("d"))
    }

    @Test func movesBetweenHunksOfExpandedFiles() {
        #expect(DiffReviewNavigator.change(after: nil, in: items, forward: true) == .chunk("a", "@@ 1"))
        #expect(DiffReviewNavigator.change(after: .chunk("a", "@@ 1"), in: items, forward: true) == .chunk("a", "@@ 2"))
        // Collapsed files are skipped; files without hunks count as one stop.
        #expect(DiffReviewNavigator.change(after: .chunk("a", "@@ 2"), in: items, forward: true) == .file("c"))
        #expect(DiffReviewNavigator.change(after: .file("c"), in: items, forward: true) == .chunk("d", "@@ 4"))
        #expect(DiffReviewNavigator.change(after: .chunk("d", "@@ 4"), in: items, forward: true) == nil)
        #expect(DiffReviewNavigator.change(after: .file("b"), in: items, forward: true) == .file("c"))
        #expect(DiffReviewNavigator.change(after: .file("b"), in: items, forward: false) == .chunk("a", "@@ 2"))
        #expect(DiffReviewNavigator.change(after: .file("a"), in: items, forward: true) == .chunk("a", "@@ 1"))
    }

    @Test func ordersFilesLikeTheTreeLayout() throws {
        let raw = ["z.txt", "src/b.swift", "src/a.swift"].map { path in
            "diff --git a/\(path) b/\(path)\nnew file mode 100644\n--- /dev/null\n+++ b/\(path)\n@@ -0,0 +1 @@\n+x"
        }.joined(separator: "\n")
        let files = try Diff(raw: raw).fileDiffs.map { ExpandableModel(isExpanded: true, model: $0) }
        let tree = ChangeFileTree(fileDiffs: files.map(\.model))
        let ordered = DiffReviewNavigator.orderedFiles(files, layout: .tree, tree: tree, filterQuery: "")
        #expect(ordered.map(\.model.changeTreePath) == ["src/a.swift", "src/b.swift", "z.txt"])
        let listed = DiffReviewNavigator.orderedFiles(files, layout: .list, tree: tree, filterQuery: "src/")
        #expect(listed.map(\.model.changeTreePath) == ["src/b.swift", "src/a.swift"])
    }
}
