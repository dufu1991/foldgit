import Foundation

enum FuzzyMatcher {
    static func parseFileQuery(_ input: String) -> (query: String, line: Int?) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colon = trimmed.lastIndex(of: ":") else {
            return (trimmed, nil)
        }
        let suffix = trimmed[trimmed.index(after: colon)...]
        let digits = suffix.first == "L" || suffix.first == "l" ? suffix.dropFirst() : suffix
        guard !digits.isEmpty, let line = Int(digits), line > 0 else {
            return (trimmed, nil)
        }
        let pathQuery = String(trimmed[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (pathQuery, line)
    }

    static func score(query: String, candidate: String) -> Int? {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedQuery.isEmpty else { return 0 }

        return score(Array(normalizedQuery.lowercased()), candidate: candidate)
    }

    private static func score(_ q: [Character], candidate: String) -> Int? {
        let original = Array(candidate)
        let lowered = Array(candidate.lowercased())
        return score(q, lowered: lowered, slash: "/") { i in
            guard i < original.count else { return false }
            let prev = original[i - 1]
            return prev == "/" || prev == "_" || prev == "-" || prev == "." || prev == " "
                || (prev.isLowercase && original[i].isUppercase)
        }
    }

    private static func score<T: Equatable>(_ q: [T], lowered: [T], slash: T, boundary: (Int) -> Bool) -> Int? {
        let start = lowered.lastIndex(of: slash).map { $0 + 1 } ?? 0
        let full = scoreSubsequence(q, lowered: lowered, offset: 0, filenameStart: start, boundary: boundary)
        guard start > 0,
              let file = scoreSubsequence(q, lowered: lowered, offset: start, filenameStart: 0, boundary: boundary)
        else { return full }
        return max(full ?? Int.min, file + 30 - lowered.count / 4)
    }

    private static func scoreSubsequence<T: Equatable>(_ q: [T], lowered: [T], offset: Int,
                                                       filenameStart: Int, boundary: (Int) -> Bool) -> Int? {
        let isFilename = offset > 0
        let m = q.count
        let n = lowered.count - offset
        guard m > 0, m <= n else { return nil }

        var posScores = [Int](repeating: 0, count: n)
        for ci in 0..<n {
            var bonus = 10
            if !isFilename && ci >= filenameStart { bonus += 10 }
            if ci == 0 || ci == filenameStart {
                bonus += isFilename ? 60 : 35
            } else if boundary(offset + ci) {
                bonus += 28
            }
            posScores[ci] = bonus
        }

        // DP over query indices so directory matches do not shadow filename camelCase alignments.
        let missing = Int.min / 4
        var scores = [Int](repeating: missing, count: n)
        for ci in 0..<n where lowered[offset + ci] == q[0] { scores[ci] = posScores[ci] }
        for qi in 1..<m {
            var bestPrev = missing
            var diagonal = scores[qi - 1]
            scores[qi - 1] = missing
            for ci in qi..<n {
                bestPrev = max(bestPrev, diagonal)
                let previous = scores[ci]
                scores[ci] = lowered[offset + ci] == q[qi] && bestPrev != missing
                    ? max(bestPrev, diagonal + 18) + posScores[ci] : missing
                diagonal = previous
            }
        }

        let best = scores.max() ?? missing
        guard best > Int.min / 8 else { return nil }
        return best - n
    }

    static func rank(_ candidates: [String], query: String, limit: Int = 50) -> [String] {
        guard limit > 0 else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Array(candidates.prefix(limit)) }
        let queryChars = Array(trimmed.lowercased())
        let ascii = queryChars.compactMap(\.asciiValue)
        var best: [(String, Int)] = []
        var hasTrimmed = false
        func trim() {
            hasTrimmed = true
            best.sort {
                if $0.1 != $1.1 { return $0.1 > $1.1 }
                return $0.0.localizedStandardCompare($1.0) == .orderedAscending
            }
            if best.count > limit { best.removeLast(best.count - limit) }
        }
        for candidate in candidates {
            if Task.isCancelled { return [] }
            let scoreValue: Int?
            // ASCII paths need no grapheme segmentation or locale conversion.
            if ascii.count == queryChars.count && candidate.utf8.allSatisfy({ $0 < 128 && $0 != 13 }) {
                let original = Array(candidate.utf8)
                let lowered = original.map { (65...90).contains($0) ? $0 + 32 : $0 }
                var matched = 0
                for byte in lowered where byte == ascii[matched] {
                    matched += 1
                    if matched == ascii.count { break }
                }
                guard matched == ascii.count else { continue }
                scoreValue = score(ascii, lowered: lowered, slash: UInt8(ascii: "/")) { i in
                    switch original[i - 1] {
                    case 47, 95, 45, 46, 32: true // slash, underscore, hyphen, period, space
                    case 97...122: (65...90).contains(original[i])
                    default: false
                    }
                }
            } else {
                scoreValue = score(queryChars, candidate: candidate)
            }
            guard let value = scoreValue else { continue }
            if hasTrimmed && value < best[limit - 1].1 { continue }
            best.append((candidate, value))
            if best.count / 2 >= limit { trim() }
        }
        trim()
        return best.map(\.0)
    }
}
