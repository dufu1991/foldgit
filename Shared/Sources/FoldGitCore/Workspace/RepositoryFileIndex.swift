import Foundation
#if canImport(os)
import os
#endif

/// Cached paths are a preview only. Each activation revalidates against Git,
/// including changes made while the repository was not being watched.
public actor RepositoryFileIndex {
    public static let shared = RepositoryFileIndex()

    public final class Files: Sendable {
        public let paths: [String]
        public let pathSet: Set<String>
        public let directories: Set<String>
        public let children: [String: [String]]
        public let subdirectories: [String: [String]]

        public init(_ paths: [String]) {
            self.paths = paths
            pathSet = Set(paths)
            var directories = Set<String>()
            var children = [String: [String]]()
            var subdirectories = [String: [String]]()
            for path in paths {
                var child = path
                while true {
                    let parent = child.lastIndex(of: "/").map { String(child[..<$0]) } ?? ""
                    if child == path { children[parent, default: []].append(child) }
                    else { subdirectories[parent, default: []].append(child) }
                    guard !parent.isEmpty, directories.insert(parent).inserted else { break }
                    child = parent
                }
            }
            self.directories = directories
            self.children = children
            self.subdirectories = subdirectories
        }
    }

    public struct Snapshot: Sendable {
        public let files: Files
        public let head: String?
    }

    private var cached: [String: Snapshot] = [:]
    private var recent: [String] = []
    private var pending: [String: (UUID, Task<Snapshot, Error>)] = [:]

    public init() {}

    public func preview(in directory: URL) -> Snapshot? {
        cached[RepositoryLocation.key(for: directory)]
    }

    public func read(in directory: URL, afterChange: Bool = false) async throws -> Snapshot {
        try Task.checkCancellation()
        let key = RepositoryLocation.key(for: directory)
        if !afterChange, let existing = pending[key] { return try await existing.1.value }
        let id = UUID()
        let previous = cached[key]?.files
        let task = Task.detached(priority: Task.currentPriority) {
            let start = ContinuousClock.now
            let (paths, head) = try await GitRuntime.fileListing(in: directory)
            let listed = ContinuousClock.now
            let files = if let previous, previous.paths == paths { previous } else { Files(paths) }
            #if canImport(os)
            Logger(subsystem: "com.dufu.foldgit", category: "Performance").debug(
                "Files \(paths.count), listing \(String(describing: start.duration(to: listed))), indexing \(String(describing: listed.duration(to: .now)))"
            )
            #endif
            return Snapshot(files: files, head: head.isEmpty ? nil : head)
        }
        pending[key] = (id, task)
        defer { if pending[key]?.0 == id { pending[key] = nil } }
        let result = try await task.value
        guard pending[key]?.0 == id else { return result }
        cached[key] = result
        recent.removeAll { $0 == key }
        recent.append(key)
        while recent.count > 4 || (recent.count > 1 && cached.values.reduce(0, { $0 + $1.files.paths.count }) > 150_000) {
            cached[recent.removeFirst()] = nil
        }
        return result
    }
}
