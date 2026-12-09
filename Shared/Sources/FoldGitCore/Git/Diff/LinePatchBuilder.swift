import Foundation

public enum LinePatchBuilder {
    /// Builds a valid unified patch containing only the selected changed lines (`Line.id`) from `chunk`.
    /// When `staging` is `true`, the patch applies forward (`-` -> `+`) against the base.
    /// When `staging` is `false`, the patch reverse-applies cleanly via `git apply --cached --reverse`
    /// to unstage only the selected lines while preserving unselected staged lines in the index.
    public static func buildPatch(
        fileDiff: FileDiff,
        chunk: Chunk,
        selectedLineIndices: Set<Int>,
        staging: Bool
    ) -> String? {
        guard !selectedLineIndices.isEmpty else { return nil }
        guard !fileDiff.header.hasPrefix("diff --cc "),
              !fileDiff.header.hasPrefix("diff --combined ") else { return nil }
        guard let headerLine = chunk.lines.first?.raw,
              let (oldStart, newStart) = parseHunkStarts(headerLine) else { return nil }

        let bodyLines = chunk.lines.dropFirst()
        let hasSelectedChange = bodyLines.contains { line in
            (line.kind == .added || line.kind == .removed) && selectedLineIndices.contains(line.id)
        }
        guard hasSelectedChange else { return nil }

        var rebuiltBody: [String] = []
        rebuiltBody.reserveCapacity(bodyLines.count)
        var oldCount = 0
        var newCount = 0
        var previousLineIncluded = false

        for line in bodyLines {
            switch line.kind {
            case .header:
                continue
            case .added:
                let isSelected = selectedLineIndices.contains(line.id)
                if staging {
                    if isSelected {
                        rebuiltBody.append(line.raw)
                        newCount += 1
                        previousLineIncluded = true
                    } else {
                        previousLineIncluded = false
                    }
                } else {
                    if isSelected {
                        rebuiltBody.append(line.raw)
                        newCount += 1
                        previousLineIncluded = true
                    } else {
                        rebuiltBody.append(" " + line.raw.dropFirst())
                        oldCount += 1
                        newCount += 1
                        previousLineIncluded = true
                    }
                }
            case .removed:
                let isSelected = selectedLineIndices.contains(line.id)
                if staging {
                    if isSelected {
                        rebuiltBody.append(line.raw)
                        oldCount += 1
                        previousLineIncluded = true
                    } else {
                        rebuiltBody.append(" " + line.raw.dropFirst())
                        oldCount += 1
                        newCount += 1
                        previousLineIncluded = true
                    }
                } else {
                    if isSelected {
                        rebuiltBody.append(line.raw)
                        oldCount += 1
                        previousLineIncluded = true
                    } else {
                        previousLineIncluded = false
                    }
                }
            case .unchanged:
                if line.raw.hasPrefix("\\") {
                    if previousLineIncluded { rebuiltBody.append(line.raw) }
                } else {
                    rebuiltBody.append(line.raw)
                    oldCount += 1
                    newCount += 1
                    previousLineIncluded = true
                }
            }
        }

        guard !rebuiltBody.isEmpty else { return nil }
        let hunkHeader = "@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@"
        let patchLines = [fileDiff.header]
            + fileDiff.extendedHeaderLines
            + fileDiff.fromFileToFileLines
            + [hunkHeader]
            + rebuiltBody
        return patchLines.joined(separator: "\n")
    }

    private static func parseHunkStarts(_ header: String) -> (old: Int, new: Int)? {
        let parts = header.split(separator: " ")
        guard parts.count >= 4, parts[0] == "@@", parts[3] == "@@",
              parts[1].hasPrefix("-"), parts[2].hasPrefix("+"),
              let oldPart = parts[1].dropFirst().split(separator: ",").first,
              let newPart = parts[2].dropFirst().split(separator: ",").first,
              let oldStart = Int(oldPart),
              let newStart = Int(newPart) else {
            return nil
        }
        return (oldStart, newStart)
    }
}
