import AppKit
import FoldGitCore
import Foundation
import SwiftUI

struct ChunkReferenceMenuItems: View {
    @Environment(\.openWorkspaceFile) private var openWorkspaceFile
    let filePath: String
    let chunk: Chunk

    var body: some View {
        if let line = SourceReferenceFormatter.firstNewLine(in: chunk),
           let openWorkspaceFile {
            Button("Jump to Line in Source View", systemImage: "arrow.forward.doc") {
                _ = openWorkspaceFile(filePath, line: line)
            }
        }
        Button("Copy Path & Line Reference", systemImage: "doc.on.doc") {
            let text = SourceReferenceFormatter.newLineRange(in: chunk).map {
                SourceReferenceFormatter.format(path: filePath, lineRange: $0)
            } ?? filePath
            SourceReferenceFormatter.copyToPasteboard(text)
        }
    }
}

struct FileLineJumpRequest: Equatable, Sendable {
    let id = UUID()
    let path: String
    let line: Int
}

enum SourceReferenceFormatter {
    static func format(path: String, line: Int) -> String {
        "\(path):L\(max(1, line))"
    }

    static func format(path: String, lineRange: ClosedRange<Int>) -> String {
        let lower = max(1, lineRange.lowerBound)
        let upper = max(lower, lineRange.upperBound)
        return lower == upper ? "\(path):L\(lower)" : "\(path):L\(lower)-L\(upper)"
    }

    static func lineNumber(forUTF16Offset offset: Int, lineStarts: [Int]) -> Int {
        guard !lineStarts.isEmpty else { return 1 }
        var lower = 0
        var upper = lineStarts.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if lineStarts[middle] <= offset {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return max(1, lower)
    }

    static func lineRange(for selection: NSRange, lineStarts: [Int], textLength: Int) -> ClosedRange<Int>? {
        guard !lineStarts.isEmpty, textLength >= 0 else { return nil }
        let clampedStart = min(max(0, selection.location), textLength)
        let startLine = lineNumber(forUTF16Offset: clampedStart, lineStarts: lineStarts)
        guard selection.length > 0 else { return startLine...startLine }

        var clampedEnd = min(textLength, clampedStart + selection.length)
        // Step back past a trailing newline so selecting one whole line keeps a single line number.
        if clampedEnd > clampedStart && isLineStart(clampedEnd, in: lineStarts) {
            clampedEnd -= 1
        }
        let endLine = lineNumber(forUTF16Offset: clampedEnd, lineStarts: lineStarts)
        return startLine...max(startLine, endLine)
    }

    static func firstChangedNewLine(in fileDiff: FileDiff) -> Int? {
        for chunk in fileDiff.chunks {
            if let line = firstNewLine(in: chunk) { return line }
        }
        return nil
    }

    static func firstNewLine(in chunk: Chunk) -> Int? {
        let cells = chunk.presentation.unifiedCells
        if let added = cells.first(where: { $0.kind == .added && $0.lineNumber != nil })?.lineNumber {
            return added
        }
        if let context = cells.first(where: { $0.lineNumber != nil })?.lineNumber {
            return context
        }
        if let rowLine = chunk.presentation.rows.compactMap({ $0.new?.lineNumber }).first {
            return rowLine
        }
        return nil
    }

    static func newLineRange(in chunk: Chunk) -> ClosedRange<Int>? {
        let cells = chunk.presentation.unifiedCells
        let addedLines = cells.compactMap { $0.kind == .added ? $0.lineNumber : nil }
        let lines = addedLines.isEmpty ? cells.compactMap(\.lineNumber) : addedLines
        guard let first = lines.min(), let last = lines.max() else { return nil }
        return first...last
    }

    @MainActor
    static func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private static func isLineStart(_ offset: Int, in lineStarts: [Int]) -> Bool {
        var lower = 0
        var upper = lineStarts.count
        while lower < upper {
            let middle = (lower + upper) / 2
            let candidate = lineStarts[middle]
            if candidate == offset { return true }
            if candidate < offset { lower = middle + 1 } else { upper = middle }
        }
        return false
    }
}
