import Foundation

/// A compact, ordered index of the selected reachable history.
public struct CommitSearchIndex: Sendable {
    public struct Entry: Sendable {
        public let hash: String
        public let author: String
        public let email: String
        public let message: String
    }

    public let entries: [Entry]

    public func hashes(matching text: String) throws -> [String] {
        let hashPrefix = Self.normalizedHexPrefix(for: text)
        var matches: [String] = []
        for (offset, entry) in entries.enumerated() {
            if offset.isMultiple(of: 256) { try Task.checkCancellation() }
            if (hashPrefix.map { Self.matchesHash(entry.hash, prefix: $0) } ?? false)
                || [entry.author, entry.email, entry.message].contains(where: {
                    $0.range(of: text, options: [.caseInsensitive]) != nil
                }) {
                matches.append(entry.hash)
            }
        }
        return matches
    }

    private static func normalizedHexPrefix(for text: String) -> [UInt8]? {
        let bytes = text.utf8
        guard !bytes.isEmpty, bytes.count <= 64 else { return nil }
        var prefix: [UInt8] = []
        prefix.reserveCapacity(bytes.count)
        for byte in bytes {
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "a")...UInt8(ascii: "f"):
                prefix.append(byte)
            case UInt8(ascii: "A")...UInt8(ascii: "F"):
                prefix.append(byte + 32)
            default:
                return nil
            }
        }
        return prefix
    }

    private static func matchesHash(_ hash: String, prefix: [UInt8]) -> Bool {
        let bytes = hash.utf8
        guard bytes.count >= prefix.count else { return false }
        for (hashByte, prefixByte) in zip(bytes, prefix) {
            let normalized = (UInt8(ascii: "A")...UInt8(ascii: "F")).contains(hashByte) ? hashByte + 32 : hashByte
            if normalized != prefixByte { return false }
        }
        return true
    }
}

public struct GitCommitSearchIndex: RepositoryCommand {
    public var directory: URL
    public var revisions: [String]
    public init(directory: URL, revisions: [String] = ["HEAD"]) { self.directory = directory; self.revisions = revisions }
    public var isReadOnly: Bool { true }
    public var arguments: [String] {
        ["git", "log", "--topo-order", "--pretty=format:%H%x00%an%x00%ae%x00%B%x00"] + revisions + ["--"]
    }

    public func parse(for output: String) throws -> CommitSearchIndex {
        guard !output.isEmpty else { return CommitSearchIndex(entries: []) }
        var fields = output.components(separatedBy: "\0")
        guard fields.removeLast().isEmpty, fields.count.isMultiple(of: 4) else {
            throw GitExecutionError(description: "Invalid commit records from Git.")
        }
        return CommitSearchIndex(entries: stride(from: 0, to: fields.count, by: 4).map { offset in
            CommitSearchIndex.Entry(hash: fields[offset].trimmingCharacters(in: .newlines),
                                    author: fields[offset + 1], email: fields[offset + 2], message: fields[offset + 3])
        })
    }
}

/// Only materialize the requested page, preserving the index's topological order.
public struct GitCommitSearchPage: InteractiveRepositoryCommand {
    public var directory: URL
    public let hashes: [String]
    public init(directory: URL, hashes: [String]) { self.directory = directory; self.hashes = hashes }
    public var isReadOnly: Bool { true }
    public var arguments: [String] { GitLog(directory: directory, noWalk: true).arguments + ["--stdin"] }
    public var inputs: [String] { hashes }

    public func parse(for output: String) throws -> [Commit] {
        let records = try GitLog(directory: directory).parse(for: output)
        let byHash = Dictionary(uniqueKeysWithValues: records.map { ($0.hash, $0) })
        return hashes.compactMap { byHash[$0] }
    }
}
