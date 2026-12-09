import Foundation

public struct GitReflogEntry: Identifiable, Hashable, Sendable {
    public var id: String { "\(selector)#\(hash)" }
    public let hash: String
    public let shortHash: String
    public let selector: String
    public let action: String
    public let subject: String
    public let date: Date

    public init(hash: String, shortHash: String, selector: String, action: String, subject: String, date: Date) {
        self.hash = hash
        self.shortHash = shortHash
        self.selector = selector
        self.action = action
        self.subject = subject
        self.date = date
    }
}

public struct GitReflog: RepositoryCommand {
    public var directory: URL
    public var limit: Int

    public init(directory: URL, limit: Int = 100) {
        self.directory = directory
        self.limit = max(1, limit)
    }

    public var isReadOnly: Bool { true }
    public var arguments: [String] {
        ["git", "reflog", "--format=%H%x00%h%x00%gd%x00%gs%x00%ct", "-n", "\(limit)"]
    }

    public func parse(for output: String) throws -> [GitReflogEntry] {
        output.split(separator: "\n", omittingEmptySubsequences: true).compactMap { line in
            let fields = line.split(separator: "\0", maxSplits: 4, omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 5, !fields[0].isEmpty else { return nil }
            let rawSummary = fields[3]
            let action: String
            let subject: String
            if let split = rawSummary.range(of: ": ") {
                action = String(rawSummary[..<split.lowerBound])
                subject = String(rawSummary[split.upperBound...])
            } else {
                action = rawSummary
                subject = ""
            }
            let timestamp = TimeInterval(fields[4].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
            return GitReflogEntry(
                hash: fields[0],
                shortHash: fields[1],
                selector: fields[2],
                action: action,
                subject: subject,
                date: Date(timeIntervalSince1970: timestamp)
            )
        }
    }
}
