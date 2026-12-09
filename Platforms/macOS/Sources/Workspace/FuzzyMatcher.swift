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

        let q = Array(normalizedQuery.lowercased())
        let fullScore = scoreSubsequence(queryChars: q, candidate: candidate, isFilename: false)

        if let slash = candidate.lastIndex(of: "/") {
            let filename = String(candidate[candidate.index(after: slash)...])
            if let fileScore = scoreSubsequence(queryChars: q, candidate: filename, isFilename: true) {
                let boostedFileScore = fileScore + 30 - candidate.count / 4
                return fullScore.map { max($0, boostedFileScore) } ?? boostedFileScore
            }
        }
        return fullScore
    }

    private static func scoreSubsequence(queryChars q: [Character], candidate: String, isFilename: Bool) -> Int? {
        let original = Array(candidate)
        let lowered = Array(candidate.lowercased())
        let m = q.count
        let n = lowered.count
        guard m > 0, m <= n else { return nil }

        let filenameStart = isFilename ? 0 : (candidate.lastIndex(of: "/").map { candidate.distance(from: candidate.startIndex, to: $0) + 1 } ?? 0)
        var posScores = [Int](repeating: 0, count: n)
        for ci in 0..<n {
            var bonus = 10
            if !isFilename && ci >= filenameStart { bonus += 10 }
            if ci == 0 || ci == filenameStart {
                bonus += isFilename ? 60 : 35
            } else {
                let prev = original[ci - 1]
                let curr = original[ci]
                if prev == "/" || prev == "_" || prev == "-" || prev == "." || prev == " "
                    || (prev.isLowercase && curr.isUppercase) {
                    bonus += 28
                }
            }
            posScores[ci] = bonus
        }

        // DP over query indices so directory matches do not shadow filename camelCase alignments.
        var dp = Array(repeating: Array(repeating: Int.min / 4, count: n), count: m)
        for ci in 0..<n {
            if lowered[ci] == q[0] {
                dp[0][ci] = posScores[ci]
            }
        }
        for qi in 1..<m {
            var bestPrev = Int.min / 4
            for ci in qi..<n {
                bestPrev = max(bestPrev, dp[qi - 1][ci - 1])
                if lowered[ci] == q[qi], bestPrev > Int.min / 8 {
                    let consecutive = dp[qi - 1][ci - 1] > Int.min / 8 ? dp[qi - 1][ci - 1] + 18 : Int.min / 4
                    let candidateScore = max(bestPrev, consecutive) + posScores[ci]
                    dp[qi][ci] = candidateScore
                }
            }
        }

        let best = dp[m - 1].max() ?? (Int.min / 4)
        guard best > Int.min / 8 else { return nil }
        return best - n
    }

    static func rank(_ candidates: [String], query: String, limit: Int = 50) -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Array(candidates.prefix(limit)) }
        return candidates
            .compactMap { candidate -> (String, Int)? in
                guard let score = score(query: trimmed, candidate: candidate) else { return nil }
                return (candidate, score)
            }
            .sorted { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                return lhs.0.localizedStandardCompare(rhs.0) == .orderedAscending
            }
            .prefix(limit)
            .map(\.0)
    }
}
