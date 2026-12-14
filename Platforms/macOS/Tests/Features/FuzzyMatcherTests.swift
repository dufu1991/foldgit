import Foundation
import Testing
@testable import FoldGit

struct FuzzyMatcherTests {
    @Test func boundedRankingMatchesFullSort() {
        let paths = (0..<240).map { "Folder/Item_\($0).swift" } + ["中文/Item.swift", "other.txt"]
        for query in ["item", "IS", "中文", "1s"] {
            let scored = paths.compactMap { path in FuzzyMatcher.score(query: query, candidate: path).map { (path, $0) } }
            let expected = scored.sorted {
                if $0.1 != $1.1 { return $0.1 > $1.1 }
                return $0.0.localizedStandardCompare($1.0) == .orderedAscending
            }
            #expect(FuzzyMatcher.rank(paths, query: query, limit: 7) == expected.prefix(7).map(\.0))
        }
    }

    @Test func parsesLineSuffixesFromQuickOpenQueries() {
        #expect(FuzzyMatcher.parseFileQuery("App.swift:42").query == "App.swift")
        #expect(FuzzyMatcher.parseFileQuery("App.swift:42").line == 42)
        #expect(FuzzyMatcher.parseFileQuery("Sources/WorkspaceScreen.swift:L120").query == "Sources/WorkspaceScreen.swift")
        #expect(FuzzyMatcher.parseFileQuery("Sources/WorkspaceScreen.swift:L120").line == 120)
        #expect(FuzzyMatcher.parseFileQuery("README.md").line == nil)
    }

    @Test func ranksFilenameAndCamelCaseBoundaryMatchesHigher() {
        let files = [
            "Tests/Other/WorkspaceHelperTests.swift",
            "Sources/Workspace/WorkspaceScreen.swift",
            "Docs/notes-about-ws-layout.md",
        ]
        let ranked = FuzzyMatcher.rank(files, query: "WS")
        #expect(ranked.first == "Sources/Workspace/WorkspaceScreen.swift")

        let caseInsensitive = FuzzyMatcher.rank(files, query: "workscreen")
        #expect(caseInsensitive == ["Sources/Workspace/WorkspaceScreen.swift"])
    }
}
