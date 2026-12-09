import Foundation

public struct GitGrepMatch: Identifiable, Hashable, Sendable {
    public var id: String { "\(path):\(lineNumber):\(text)" }
    public let path: String
    public let lineNumber: Int
    public let text: String

    public init(path: String, lineNumber: Int, text: String) {
        self.path = path
        self.lineNumber = lineNumber
        self.text = text
    }
}

public struct GitGrep: RepositoryCommand {
    public var directory: URL
    public var query: String
    public var caseSensitive: Bool
    public var useRegex: Bool
    public var maxMatches: Int

    public init(directory: URL, query: String, caseSensitive: Bool = false,
                useRegex: Bool = false, maxMatches: Int = 500) {
        self.directory = directory
        self.query = query
        self.caseSensitive = caseSensitive
        self.useRegex = useRegex
        self.maxMatches = max(1, maxMatches)
    }

    public var isReadOnly: Bool { true }
    // Exit status 1 indicates no lines matched in `git grep`.
    public var acceptedExitCodes: Set<Int> { [0, 1] }

    public var arguments: [String] {
        var args = ["git", "grep", "-n", "-I", "--no-color", "--max-count=50", useRegex ? "-E" : "-F"]
        if !caseSensitive { args.append("-i") }
        args += ["-e", query, "--"]
        return args
    }

    public func parse(for output: String) throws -> [GitGrepMatch] {
        guard !query.isEmpty else { return [] }
        var matches: [GitGrepMatch] = []
        matches.reserveCapacity(min(128, maxMatches))
        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let parts = rawLine.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, let lineNumber = Int(parts[1]) else { continue }
            matches.append(GitGrepMatch(
                path: GitPath.decode(String(parts[0])),
                lineNumber: lineNumber,
                text: String(parts[2]).trimmingCharacters(in: .newlines)
            ))
            if matches.count >= maxMatches { break }
        }
        return matches
    }
}
