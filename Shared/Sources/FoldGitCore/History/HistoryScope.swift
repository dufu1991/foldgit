import Foundation

public enum HistoryScope: String, CaseIterable, Sendable {
    case currentBranch, allCommits
}

public struct GitRevisionHashes: RepositoryCommand {
    public var directory: URL
    public let revisions: [String]

    public init(directory: URL, revisions: [String]) {
        self.directory = directory
        self.revisions = revisions
    }

    public var isReadOnly: Bool { true }
    public var arguments: [String] { ["git", "rev-list", "--topo-order"] + revisions + ["--"] }
    public func parse(for output: String) -> [String] { output.split(separator: "\n").map(String.init) }
}

private struct GitHistoryReferences: RepositoryCommand {
    var directory: URL
    var isReadOnly: Bool { true }
    var arguments: [String] {
        [
            "git", "for-each-ref",
            "--format=%(refname)%00%(objectname)%00%(upstream)%00%(upstream:remotename)%00%(upstream:remoteref)",
            "refs/heads", "refs/remotes", "refs/tags",
        ]
    }
    func parse(for output: String) -> String { output }
}

/// Pin each history query to the same fetched ref tips, including detached HEAD.
public struct HistorySnapshot: Sendable {
    public let headHash: String?
    public let branchName: String?
    public let scope: HistoryScope
    public let references: String
    public let tips: [String]
    public let outsideCurrentBranch: Set<String>
    public let incoming: [String]
    public let incomingHashes: Set<String>
    public let outgoing: Set<String>
    public let tracking: TrackingBranch?

    public func revisions(for scope: HistoryScope) -> [String] {
        scope == .currentBranch ? headHash.map { [$0] } ?? [] : tips
    }

    public static func refDigest(in directory: URL) async throws -> String {
        let output = try await GitRuntime.run(arguments: [
            "git", "for-each-ref", "--format=%(refname)%00%(objectname)",
            "refs/heads", "refs/remotes", "refs/tags",
        ], currentDirectoryURL: directory, readOnly: true)
        return output.standardOutput
    }

    public static func read(
        in directory: URL,
        scope: HistoryScope = .allCommits,
        branch providedBranch: String?? = nil,
        previous: HistorySnapshot? = nil
    ) async throws -> Self {
        try await GitRuntime.read(at: directory, readOnly: true) { session in
            async let headResult = session.run(GitHeadRevision(directory: directory))
            async let refsResult = session.run(GitHistoryReferences(directory: directory))
            let queriedBranch: String?
            if providedBranch == nil {
                queriedBranch = try await session.run(GitCurrentBranch(directory: directory))
            } else {
                queriedBranch = nil
            }
            let (headOutput, refsOutput) = try await (headResult, refsResult)
            let headHash = headOutput.isEmpty ? nil : headOutput
            let branch = providedBranch ?? queriedBranch
            if let previous,
               previous.scope == scope,
               previous.headHash == headHash,
               previous.branchName == branch,
               previous.references == refsOutput {
                return previous
            }
            var refs: [String: String] = [:]
            var upstream: String?
            var upstreamRemote: String?
            var upstreamRemoteRef: String?
            for line in refsOutput.split(separator: "\n") {
                let fields = line.components(separatedBy: "\0")
                guard fields.count == 5 else {
                    throw GitExecutionError(description: "Invalid history references from Git.")
                }
                refs[fields[0]] = fields[1]
                if let branch, fields[0] == "refs/heads/\(branch)", !fields[2].isEmpty {
                    upstream = fields[2]
                    upstreamRemote = fields[3]
                    upstreamRemoteRef = fields[4]
                }
            }
            let tips = Array(Set(refs.values).union(headHash.map { [$0] } ?? [])).sorted()
            let upstreamHash = upstream.flatMap { refs[$0] }
            let incomingRevisions = upstreamHash.map { [$0] + (headHash.map { ["^\($0)"] } ?? []) } ?? []
            let outgoingRevisions = headHash.flatMap { head in upstreamHash.map { [head, "^\($0)"] } } ?? []
            let hasOtherTips = !tips.isEmpty && !(headHash != nil && tips == [headHash!])
            let outsideRevisions: [String] = (scope == .allCommits && hasOtherTips)
                ? ["--branches", "--remotes", "--tags"] + (headHash.map { ["^\($0)"] } ?? [])
                : []
            async let outside = hashes(using: session, revisions: outsideRevisions)
            async let incoming = hashes(using: session, revisions: incomingRevisions)
            async let outgoing = hashes(using: session, revisions: outgoingRevisions)
            let (outsideHashes, incomingHashes, outgoingHashes) = try await (outside, incoming, outgoing)
            let tracking: TrackingBranch?
            if headHash != nil,
               let upstream,
               let upstreamRemote, !upstreamRemote.isEmpty,
               let upstreamRemoteRef,
               upstreamHash != nil {
                let prefix = "refs/heads/"
                let remoteBranch = upstreamRemoteRef.hasPrefix(prefix)
                    ? String(upstreamRemoteRef.dropFirst(prefix.count))
                    : upstreamRemoteRef
                tracking = TrackingBranch(remote: upstreamRemote, remoteBranch: remoteBranch,
                                          upstream: upstream, ahead: outgoingHashes.count, behind: incomingHashes.count)
            } else {
                tracking = nil
            }
            return Self(headHash: headHash, branchName: branch, scope: scope, references: refsOutput,
                        tips: tips, outsideCurrentBranch: Set(outsideHashes),
                        incoming: incomingHashes, incomingHashes: Set(incomingHashes),
                        outgoing: Set(outgoingHashes), tracking: tracking)
        }
    }

    private static func hashes(using session: GitRuntime.Session, revisions: [String]) async throws -> [String] {
        guard !revisions.isEmpty else { return [] }
        return try await session.run(GitRevisionHashes(directory: session.directory, revisions: revisions))
    }
}
