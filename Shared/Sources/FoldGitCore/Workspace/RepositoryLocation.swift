import Foundation

public enum RepositoryAvailability: Equatable, Sendable {
    case available
    case directoryMissing
    case notAGitRepository
}

public enum RepositoryLocation: Sendable {
    public static func key(for directory: URL) -> String {
        canonical(directory).path
    }

    public static func availability(at directory: URL) -> RepositoryAvailability {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return .directoryMissing
        }
        let gitEntry = directory.appendingPathComponent(".git")
        var gitIsDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: gitEntry.path, isDirectory: &gitIsDirectory) else {
            return .notAGitRepository
        }
        if gitIsDirectory.boolValue {
            return .available
        }
        guard let content = try? String(contentsOf: gitEntry, encoding: .utf8) else {
            return .notAGitRepository
        }
        guard let rawGitDir = content
            .split(whereSeparator: \.isNewline)
            .lazy
            .compactMap({ line -> String? in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard trimmed.lowercased().hasPrefix("gitdir:") else { return nil }
                let value = trimmed.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
                return value.isEmpty ? nil : value
            })
            .first else {
            return .notAGitRepository
        }
        let resolvedGitDir = resolveGitDirectory(rawGitDir, relativeTo: directory)
        var targetIsDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolvedGitDir.path, isDirectory: &targetIsDirectory),
              targetIsDirectory.boolValue else {
            return .notAGitRepository
        }
        return .available
    }

    public static func unavailableReason(at directory: URL, after error: any Error) -> RepositoryAvailability? {
        let current = availability(at: directory)
        if current != .available { return current }
        let message = error.localizedDescription.lowercased()
        if message.contains("not a git repository") { return .notAGitRepository }
        if message.contains("failed to set working directory") { return .directoryMissing }
        return nil
    }

    private static func resolveGitDirectory(_ rawPath: String, relativeTo directory: URL) -> URL {
        if rawPath.hasPrefix("/") || rawPath.hasPrefix("\\\\") || isWindowsDrivePath(rawPath) {
            return URL(fileURLWithPath: rawPath).standardizedFileURL
        }
        return directory.appendingPathComponent(rawPath).standardizedFileURL
    }

    private static func isWindowsDrivePath(_ path: String) -> Bool {
        guard path.count >= 3 else { return false }
        let chars = Array(path.prefix(3))
        return chars[0].isLetter && chars[1] == ":" && (chars[2] == "\\" || chars[2] == "/")
    }

    /// Symlink resolution reads every path component, and views compare identities on each update.
    /// Only existing paths are cached, so a later folder at a missing path still resolves correctly.
    public static func canonical(_ url: URL) -> URL {
        let standardized = url.standardizedFileURL
        if let cached = cache.value(for: standardized.path) { return cached }
        let resolved = standardized.resolvingSymlinksInPath()
        if FileManager.default.fileExists(atPath: resolved.path) { cache.store(resolved, for: standardized.path) }
        return resolved
    }

    private static let cache = CanonicalPathCache()
}

private final class CanonicalPathCache: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String: URL] = [:]

    func value(for path: String) -> URL? {
        lock.lock()
        defer { lock.unlock() }
        return paths[path]
    }

    func store(_ url: URL, for path: String) {
        lock.lock()
        defer { lock.unlock() }
        if paths.count >= 4_096 { paths.removeAll(keepingCapacity: true) }
        paths[path] = url
    }
}
