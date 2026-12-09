import FoldGitCore
import Foundation
import Testing
@testable import FoldGit

struct SourceReferenceFormatterTests {
    @Test func formatsSingleAndMultiLineReferences() {
        #expect(SourceReferenceFormatter.format(path: "Sources/App.swift", line: 42) == "Sources/App.swift:L42")
        #expect(SourceReferenceFormatter.format(path: "Sources/App.swift", line: 0) == "Sources/App.swift:L1")
        #expect(SourceReferenceFormatter.format(path: "Sources/App.swift", lineRange: 10...10) == "Sources/App.swift:L10")
        #expect(SourceReferenceFormatter.format(path: "Sources/App.swift", lineRange: 10...25) == "Sources/App.swift:L10-L25")
    }

    @Test func computesLineRangeAcrossTrailingNewlineAndEmptySelection() {
        // Line 1: 0..<4 ("abc\n")
        // Line 2: 4..<8 ("def\n")
        // Line 3: 8..<11 ("ghi")
        let starts = [0, 4, 8]
        let length = 11

        #expect(SourceReferenceFormatter.lineRange(for: NSRange(location: 0, length: 0), lineStarts: starts, textLength: length) == 1...1)
        // Selecting exact first line ("abc\n") should keep line 1 only, not spill to line 2.
        #expect(SourceReferenceFormatter.lineRange(for: NSRange(location: 0, length: 4), lineStarts: starts, textLength: length) == 1...1)
        // Selecting across lines 1..2 with trailing newline stays 1...2.
        #expect(SourceReferenceFormatter.lineRange(for: NSRange(location: 1, length: 7), lineStarts: starts, textLength: length) == 1...2)
        // Extending into line 3 returns 2...3.
        #expect(SourceReferenceFormatter.lineRange(for: NSRange(location: 4, length: 6), lineStarts: starts, textLength: length) == 2...3)
    }

    @Test func extractsChangedNewLinesFromFileDiffAndChunk() throws {
        let raw = """
        diff --git a/Sources/Sample.swift b/Sources/Sample.swift
        index 1111111..2222222 100644
        --- a/Sources/Sample.swift
        +++ b/Sources/Sample.swift
        @@ -10,4 +10,6 @@ struct Sample {
             let a = 1
        -    let b = 2
        +    let b = 20
        +    let c = 30
             let d = 4
        """
        let diff = try Diff(raw: raw)
        let fileDiff = try #require(diff.fileDiffs.first)
        let chunk = try #require(fileDiff.chunks.first)

        #expect(SourceReferenceFormatter.firstChangedNewLine(in: fileDiff) == 11)
        #expect(SourceReferenceFormatter.firstNewLine(in: chunk) == 11)
        #expect(SourceReferenceFormatter.newLineRange(in: chunk) == 11...12)
    }
}
