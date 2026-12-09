import Testing
@testable import FoldGit

struct FuzzyMatcherTests {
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
