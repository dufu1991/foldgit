import Foundation

public struct GitBlameLine: Identifiable, Hashable, Sendable {
    public var id: Int { lineNumber }
    public let lineNumber: Int
    public let commitHash: String
    public let shortHash: String
    public let author: String
    public let authorTime: Date
    public let summary: String
    public let isUncommitted: Bool

    public init(lineNumber: Int, commitHash: String, shortHash: String, author: String,
                authorTime: Date, summary: String, isUncommitted: Bool) {
        self.lineNumber = lineNumber
        self.commitHash = commitHash
        self.shortHash = shortHash
        self.author = author
        self.authorTime = authorTime
        self.summary = summary
        self.isUncommitted = isUncommitted
    }
}

public struct GitBlame: RepositoryCommand {
    public var directory: URL
    public var path: String

    public init(directory: URL, path: String) {
        self.directory = directory
        self.path = path
    }

    public var isReadOnly: Bool { true }
    public var arguments: [String] { ["git", "blame", "--porcelain", "-w", "--", path] }

    public func parse(for output: String) throws -> [Int: GitBlameLine] {
        Self.parsePorcelain(output)
    }

    static func parsePorcelain(_ output: String) -> [Int: GitBlameLine] {
        struct CommitMeta {
            var author = ""
            var authorTime = Date(timeIntervalSince1970: 0)
            var summary = ""
        }

        var commits: [String: CommitMeta] = [:]
        var result: [Int: GitBlameLine] = [:]
        var currentHash: String?
        var currentLineNumber = 0
        var currentMeta = CommitMeta()

        for line in output.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("\t") {
                if let hash = currentHash, currentLineNumber > 0 {
                    commits[hash] = currentMeta
                    let isUncommitted = !hash.isEmpty && hash.allSatisfy { $0 == "0" }
                    result[currentLineNumber] = GitBlameLine(
                        lineNumber: currentLineNumber,
                        commitHash: hash,
                        shortHash: isUncommitted ? "" : String(hash.prefix(7)),
                        author: currentMeta.author,
                        authorTime: currentMeta.authorTime,
                        summary: currentMeta.summary,
                        isUncommitted: isUncommitted
                    )
                }
                currentHash = nil
                continue
            }

            if currentHash == nil {
                let parts = line.split(separator: " ", omittingEmptySubsequences: true)
                guard parts.count >= 3, parts[0].count >= 40,
                      let finalLine = Int(parts[2]) else { continue }
                let hash = String(parts[0])
                currentHash = hash
                currentLineNumber = finalLine
                currentMeta = commits[hash] ?? CommitMeta()
                continue
            }

            if line.hasPrefix("author ") {
                currentMeta.author = String(line.dropFirst("author ".count))
            } else if line.hasPrefix("author-time "),
                      let seconds = TimeInterval(line.dropFirst("author-time ".count)) {
                currentMeta.authorTime = Date(timeIntervalSince1970: seconds)
            } else if line.hasPrefix("summary ") {
                currentMeta.summary = String(line.dropFirst("summary ".count))
            }
        }
        return result
    }
}
