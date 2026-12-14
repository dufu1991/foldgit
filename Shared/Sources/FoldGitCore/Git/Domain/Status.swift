import Foundation

public struct Status: Hashable, Sendable {
    public init(untrackedFiles: [String], unmergedFiles: [String]) {
        self.untrackedFiles = untrackedFiles
        self.unmergedFiles = unmergedFiles
    }

    public var untrackedFiles: [String]
    public var unmergedFiles: [String]
    public var hasStagedChanges = false
    public var hasUnstagedChanges = false
    public var isEmpty: Bool {
        !hasStagedChanges && !hasUnstagedChanges && untrackedFiles.isEmpty && unmergedFiles.isEmpty
    }
}
