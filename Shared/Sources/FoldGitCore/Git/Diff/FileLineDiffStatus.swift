import Foundation

public enum GutterChangeKind: Hashable, Sendable {
    case added, modified, deletedBelow
}

public enum FileLineDiffStatus {
    public static func read(in directory: URL, path: String) async -> [Int: GutterChangeKind] {
        guard !path.isEmpty else { return [:] }
        do {
            let output = try await GitRuntime.run(RevisionDiffQuery(
                directory: directory,
                arguments: ["diff", "-U0", "--no-ext-diff", "--no-textconv", "HEAD", "--", path]
            ))
            return parse(unifiedZeroDiff: output)
        } catch {
            return [:]
        }
    }

    public static func parse(unifiedZeroDiff: String) -> [Int: GutterChangeKind] {
        var marks: [Int: GutterChangeKind] = [:]
        for line in unifiedZeroDiff.split(separator: "\n", omittingEmptySubsequences: true) {
            guard line.hasPrefix("@@ ") else { continue }
            let parts = line.split(separator: " ")
            guard parts.count >= 4, parts[1].hasPrefix("-"), parts[2].hasPrefix("+") else { continue }
            let oldCount = parseCount(parts[1].dropFirst())
            let (newStart, newCount) = parseRange(parts[2].dropFirst())

            if newCount == 0 {
                // Lines were deleted after `newStart` (or at line 1 if deleted from start of file).
                marks[max(1, newStart)] = .deletedBelow
            } else {
                let kind: GutterChangeKind = oldCount == 0 ? .added : .modified
                let upper = newStart + newCount - 1
                if newStart >= 1, upper >= newStart {
                    for lineNumber in newStart...upper {
                        marks[lineNumber] = kind
                    }
                }
            }
        }
        return marks
    }

    /// Use the same pairing as the main diff for the preview and the jump to the earlier version.
    static func change(of line: Int, unifiedZeroDiff: String) -> (row: SideBySideDiff.Row?, previousLine: Int, wasAdded: Bool) {
        let lines = unifiedZeroDiff.utf8.split(separator: 10)
        var offset = 0
        for (index, bytes) in lines.enumerated() where bytes.starts(with: "@@ ".utf8) {
            let fields = String(decoding: bytes, as: UTF8.self).split(separator: " ")
            guard fields.count >= 4 else { continue }
            let old = parseRange(fields[1].dropFirst())
            let new = parseRange(fields[2].dropFirst())
            if line < new.start || (line == new.start && new.count == 0) { break }
            if line < new.start + new.count {
                // Only align the selected hunk. Normalize CRLF without stripping code indentation.
                let hunk = lines[index...].prefix { $0.startIndex == bytes.startIndex || !$0.starts(with: "@@ ".utf8) }
                let raw = hunk.map { String(decoding: $0.last == 13 ? $0.dropLast() : $0, as: UTF8.self) }
                    .joined(separator: "\n")
                let rows = Chunk(raw: raw).presentation.rows
                var boundary = old.start
                for row in rows {
                    if row.new?.lineNumber == line {
                        if let number = row.old?.lineNumber { return (row, number, false) }
                        return (row, old.count == 0 ? old.start + 1 : boundary, true)
                    }
                    if let number = row.old?.lineNumber { boundary = number + 1 }
                }
                break
            }
            offset += old.count - new.count
        }
        return (nil, max(1, line + offset), false)
    }

    private static func parseCount(_ spec: Substring) -> Int {
        let parts = spec.split(separator: ",", maxSplits: 1)
        if parts.count == 2 { return Int(parts[1]) ?? 1 }
        return 1
    }

    private static func parseRange(_ spec: Substring) -> (start: Int, count: Int) {
        let parts = spec.split(separator: ",", maxSplits: 1)
        let start = parts.first.flatMap { Int($0) } ?? 1
        let count = parts.count == 2 ? (Int(parts[1]) ?? 1) : 1
        return (start, count)
    }
}
