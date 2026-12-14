import Foundation

public struct GitBlameRevision: Hashable, Sendable {
    public let hash: String
    public let path: String
}

public struct GitBlameLine: Identifiable, Hashable, Sendable {
    public var id: Int { lineNumber }
    public let lineNumber: Int
    public let commitHash: String
    public let shortHash: String
    public let author: String
    public let authorTime: Date
    public let summary: String
    public let isUncommitted: Bool
    public let originalLine: Int
    public let originalPath: String
    public let previous: GitBlameRevision?

    public init(lineNumber: Int, commitHash: String, shortHash: String, author: String,
                authorTime: Date, summary: String, isUncommitted: Bool,
                originalLine: Int? = nil, originalPath: String = "", previous: GitBlameRevision? = nil) {
        self.lineNumber = lineNumber
        self.commitHash = commitHash
        self.shortHash = shortHash
        self.author = author
        self.authorTime = authorTime
        self.summary = summary
        self.isUncommitted = isUncommitted
        self.originalLine = originalLine ?? lineNumber
        self.originalPath = originalPath
        self.previous = previous
    }
}

public struct GitBlame: RepositoryCommand {
    public var directory: URL
    public var path: String

    private let line: Int?
    private let revision: GitBlameRevision?

    public init(directory: URL, path: String, line: Int? = nil, revision: GitBlameRevision? = nil) {
        self.directory = directory
        self.path = revision?.path ?? path
        self.line = line
        self.revision = revision
    }

    public var isReadOnly: Bool { true }
    public var arguments: [String] {
        var arguments = ["git", "blame", "--porcelain", "-w"]
        if let line { arguments += ["-L", "\(line),\(line)"] }
        if let revision { arguments.append(revision.hash) }
        return arguments + ["--", path]
    }

    public func parse(for output: String) throws -> [Int: GitBlameLine] {
        Self.parsePorcelain(output)
    }

    static func parsePorcelain(_ output: String) -> [Int: GitBlameLine] {
        struct CommitMeta {
            var author = ""
            var authorTime = Date(timeIntervalSince1970: 0)
            var summary = ""
            var path = ""
            var previous: GitBlameRevision?
        }

        var commits: [String: CommitMeta] = [:]
        var result: [Int: GitBlameLine] = [:]
        var currentHash: String?
        var currentLineNumber = 0
        var originalLine = 0
        var currentMeta = CommitMeta()

        // Split on LF bytes so CRLF source lines cannot swallow the next porcelain header.
        for bytes in output.utf8.split(separator: 10) {
            let line = String(decoding: bytes, as: UTF8.self)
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
                        isUncommitted: isUncommitted,
                        originalLine: originalLine,
                        originalPath: currentMeta.path,
                        previous: currentMeta.previous
                    )
                }
                currentHash = nil
                continue
            }

            if currentHash == nil {
                let parts = line.split(separator: " ", omittingEmptySubsequences: true)
                guard parts.count >= 3, parts[0].count >= 40, let sourceLine = Int(parts[1]),
                      let finalLine = Int(parts[2]) else { continue }
                let hash = String(parts[0])
                currentHash = hash
                currentLineNumber = finalLine
                originalLine = sourceLine
                currentMeta = commits[hash] ?? CommitMeta()
                continue
            }

            if line.hasPrefix("author ") {
                currentMeta.author = String(line.dropFirst("author ".count))
            } else if line.hasPrefix("author-time "),
                      let seconds = TimeInterval(line.dropFirst("author-time ".count)) {
                currentMeta.authorTime = Date(timeIntervalSince1970: seconds)
            } else if line.hasPrefix("filename ") {
                currentMeta.path = GitPath.decode(String(line.dropFirst("filename ".count)))
            } else if line.hasPrefix("previous ") {
                let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
                if fields.count == 3, fields[1].count >= 40, fields[1].allSatisfy({ $0.isHexDigit }) {
                    currentMeta.previous = GitBlameRevision(hash: String(fields[1]), path: GitPath.decode(String(fields[2])))
                }
            } else if line.hasPrefix("summary ") {
                currentMeta.summary = String(line.dropFirst("summary ".count))
            }
        }
        return result
    }
}

extension GitBlameLine {
    /// Compare the two actual blobs. The displayed line may have moved since the commit that last touched it.
    public func previousLocation(in directory: URL) async throws -> (line: Int, wasAdded: Bool)? {
        guard let previous else { return nil }
        let change = try await compare(with: previous, in: directory)
        return (change.previousLine, change.wasAdded)
    }

    public func lineChange(in directory: URL) async throws -> SideBySideDiff.Row? {
        if let previous { return try await compare(with: previous, in: directory).row }

        // A file's first revision has no preimage. Read its committed text, even if the line later moved.
        guard originalLine > 0, !isUncommitted,
              let data = try await GitFileContent.read(at: directory, path: originalPath, version: .revision(commitHash))
        else { return nil }
        let lines = data.split(separator: 10, maxSplits: originalLine, omittingEmptySubsequences: false)
        guard lines.count >= originalLine else { return nil }
        let bytes = lines[originalLine - 1]
        let text = String(decoding: bytes.last == 13 ? bytes.dropLast() : bytes, as: UTF8.self)
        return .init(new: .init(text: text, lineNumber: originalLine, kind: .added))
    }

    private func compare(with previous: GitBlameRevision, in directory: URL) async throws
        -> (row: SideBySideDiff.Row?, previousLine: Int, wasAdded: Bool) {
        var arguments = ["--literal-pathspecs", "diff", "-U0", "--inter-hunk-context=0", "-w",
                         "--no-ext-diff", "--no-textconv", "\(previous.hash):\(previous.path)"]
        arguments += isUncommitted ? ["--", originalPath] : ["\(commitHash):\(originalPath)", "--"]
        let patch = try await GitRuntime.run(RevisionDiffQuery(directory: directory, arguments: arguments))
        return FileLineDiffStatus.change(of: originalLine, unifiedZeroDiff: patch)
    }
}
