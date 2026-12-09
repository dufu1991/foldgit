import Foundation

public enum ConflictSegment: Identifiable, Hashable, Sendable {
    case common(id: Int, text: String)
    case conflict(id: Int, oursLabel: String, ours: String, base: String?, theirsLabel: String, theirs: String)

    public var id: Int {
        switch self {
        case let .common(id, _): id
        case let .conflict(id, _, _, _, _, _): id
        }
    }
}

public enum ConflictChoice: Hashable, Sendable {
    case ours, theirs, both
}

public enum ConflictMarkerParser {
    public static func hasConflicts(_ text: String) -> Bool {
        parse(text).contains {
            if case .conflict = $0 { return true }
            return false
        }
    }

    public static func parse(_ text: String) -> [ConflictSegment] {
        let rawLines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var segments: [ConflictSegment] = []
        var commonLines: [String] = []
        var nextID = 0

        func flushCommon() {
            guard !commonLines.isEmpty else { return }
            segments.append(.common(id: nextID, text: commonLines.joined(separator: "\n")))
            nextID += 1
            commonLines.removeAll(keepingCapacity: true)
        }

        var index = 0
        while index < rawLines.count {
            let line = rawLines[index]
            guard line.hasPrefix("<<<<<<<") else {
                commonLines.append(line)
                index += 1
                continue
            }

            let oursLabel = line.dropFirst(7).trimmingCharacters(in: .whitespaces)
            var scan = index + 1
            var oursLines: [String] = []
            var baseLines: [String] = []
            var theirsLines: [String] = []
            enum Section { case ours, base, theirs }
            var section: Section = .ours
            var closed = false
            var theirsLabel = ""

            while scan < rawLines.count {
                let candidate = rawLines[scan]
                if section == .ours && candidate.hasPrefix("|||||||") {
                    section = .base
                    scan += 1
                    continue
                }
                if (section == .ours || section == .base) && candidate.hasPrefix("=======") {
                    section = .theirs
                    scan += 1
                    continue
                }
                if section == .theirs && candidate.hasPrefix(">>>>>>>") {
                    theirsLabel = candidate.dropFirst(7).trimmingCharacters(in: .whitespaces)
                    closed = true
                    break
                }
                switch section {
                case .ours: oursLines.append(candidate)
                case .base: baseLines.append(candidate)
                case .theirs: theirsLines.append(candidate)
                }
                scan += 1
            }

            guard closed else {
                commonLines.append(line)
                index += 1
                continue
            }

            flushCommon()
            segments.append(.conflict(
                id: nextID,
                oursLabel: oursLabel,
                ours: oursLines.joined(separator: "\n"),
                base: section == .theirs && !baseLines.isEmpty ? baseLines.joined(separator: "\n") : nil,
                theirsLabel: theirsLabel,
                theirs: theirsLines.joined(separator: "\n")
            ))
            nextID += 1
            index = scan + 1
        }

        flushCommon()
        return segments
    }

    public static func resolve(_ segments: [ConflictSegment], choices: [Int: ConflictChoice]) -> String {
        var parts: [String] = []
        parts.reserveCapacity(segments.count)

        for segment in segments {
            switch segment {
            case let .common(_, text):
                parts.append(text)
            case let .conflict(id, oursLabel, ours, base, theirsLabel, theirs):
                switch choices[id] {
                case .ours:
                    parts.append(ours)
                case .theirs:
                    parts.append(theirs)
                case .both:
                    if ours.isEmpty {
                        parts.append(theirs)
                    } else if theirs.isEmpty {
                        parts.append(ours)
                    } else {
                        parts.append(ours + "\n" + theirs)
                    }
                case nil:
                    var block = [oursLabel.isEmpty ? "<<<<<<<" : "<<<<<<< \(oursLabel)", ours]
                    if let base {
                        block.append("|||||||")
                        block.append(base)
                    }
                    block.append("=======")
                    block.append(theirs)
                    block.append(theirsLabel.isEmpty ? ">>>>>>>" : ">>>>>>> \(theirsLabel)")
                    parts.append(block.joined(separator: "\n"))
                }
            }
        }

        return parts.joined(separator: "\n")
    }
}
