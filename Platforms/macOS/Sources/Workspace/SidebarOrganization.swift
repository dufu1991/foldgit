import FoldGitCore
import Foundation

enum SidebarSort: String, CaseIterable, Identifiable {
    case manual, name, recentlyOpened, recentlyModified, recentlyAdded
    var id: Self { self }
    var title: String {
        switch self {
        case .manual: String(localized: "Manual Order")
        case .name: String(localized: "Name")
        case .recentlyOpened: String(localized: "Recently Opened")
        case .recentlyModified: String(localized: "Recently Modified")
        case .recentlyAdded: String(localized: "Recently Added")
        }
    }
}

struct SidebarDates: Codable, Equatable {
    var added: [String: Date] = [:]
    var opened: [String: Date] = [:]

    mutating func register(_ entries: [WorkspaceEntry], now: Date = .now) {
        for entry in entries.flatMap(\.repositories) where added[entry.identity.path] == nil {
            added[entry.identity.path] = now
        }
    }

    static func decode(_ data: Data) -> Self {
        (try? JSONDecoder().decode(Self.self, from: data)) ?? Self()
    }
}

/// A projection keeps filtering and automatic sorting separate from the saved manual order.
struct SidebarOrganization {
    enum ReorderAction: CaseIterable, Hashable {
        case up, down, first, last

        var title: String {
            switch self {
            case .up: String(localized: "Move Up")
            case .down: String(localized: "Move Down")
            case .first: String(localized: "Move to First Position")
            case .last: String(localized: "Move to Last Position")
            }
        }

        var symbol: String {
            switch self {
            case .up: "arrow.up"
            case .down: "arrow.down"
            case .first: "arrow.up.to.line"
            case .last: "arrow.down.to.line"
            }
        }
    }

    struct Position {
        let groupIndex: Int?
        let indices: [Int]
        let offset: Int

        // The insertion index uses the sibling order before the current row is removed.
        func insertionIndex(for action: ReorderAction) -> Int? {
            switch action {
            case .up: offset > 0 ? offset - 1 : nil
            case .down: offset + 1 < indices.count ? offset + 2 : nil
            case .first: offset > 0 ? 0 : nil
            case .last: offset + 1 < indices.count ? indices.count : nil
            }
        }

        func reordering(_ entries: [WorkspaceEntry], to insertionIndex: Int) -> [WorkspaceEntry] {
            let siblings = indices.map { entries[$0] }
            let reordered = siblings.movingElements(at: [offset], to: insertionIndex)
            var updated = entries
            for (index, entry) in zip(indices, reordered) {
                updated[index] = entry
            }
            return updated
        }
    }

    let folders: [WorkspaceEntry]
    let names: RepositoryDisplayNames
    var query = ""
    var sort: SidebarSort = .manual
    var ascending = true
    var dates = SidebarDates()
    var modified: [String: Date] = [:]
    var worktrees: [URL: [GitWorktree]] = [:]

    var isSearching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var manualPositions: [URL: Position] {
        guard sort == .manual, !isSearching else { return [:] }
        var positions: [URL: Position] = [:]

        func record(_ indices: [Int], in entries: [WorkspaceEntry], groupIndex: Int? = nil) {
            guard indices.count > 1 else { return }
            for (offset, index) in indices.enumerated() {
                positions[entries[index].identity] = Position(groupIndex: groupIndex, indices: indices, offset: offset)
            }
        }

        record(Array(folders.indices), in: folders)
        for (groupIndex, group) in folders.enumerated() {
            guard let children = group.children, children.count > 1 else { continue }
            let (active, inactive) = Self.activityIndices(in: group, children: children)
            record(active, in: children, groupIndex: groupIndex)
            record(inactive, in: children, groupIndex: groupIndex)
        }
        return positions
    }

    func manualPosition(for identity: URL) -> Position? {
        guard sort == .manual, !isSearching else { return nil }
        if folders.count > 1, let offset = folders.firstIndex(where: { $0.identity == identity }) {
            return Position(groupIndex: nil, indices: Array(folders.indices), offset: offset)
        }
        for (groupIndex, group) in folders.enumerated() {
            guard let children = group.children, children.count > 1 else { continue }
            let (active, inactive) = Self.activityIndices(in: group, children: children)
            if active.count > 1, let offset = active.firstIndex(where: { children[$0].identity == identity }) {
                return Position(groupIndex: groupIndex, indices: active, offset: offset)
            }
            if inactive.count > 1, let offset = inactive.firstIndex(where: { children[$0].identity == identity }) {
                return Position(groupIndex: groupIndex, indices: inactive, offset: offset)
            }
        }
        return nil
    }

    func reorderingEntry(_ identity: URL, action: ReorderAction) -> [WorkspaceEntry]? {
        guard let position = manualPosition(for: identity), let insertionIndex = position.insertionIndex(for: action) else { return nil }
        guard let groupIndex = position.groupIndex else {
            return position.reordering(folders, to: insertionIndex)
        }
        guard let children = folders[groupIndex].children else { return nil }
        var updated = folders
        updated[groupIndex].children = position.reordering(children, to: insertionIndex)
        return updated
    }

    private static func activityIndices(in group: WorkspaceEntry, children: [WorkspaceEntry]) -> (active: [Int], inactive: [Int]) {
        guard let urls = group.infrequentRepositoryURLs, !urls.isEmpty else {
            return (Array(children.indices), [])
        }
        let inactiveIDs = Set(urls.map { WorkspaceEntry(url: $0).identity })
        var active: [Int] = []
        var inactive: [Int] = []
        active.reserveCapacity(children.count)
        for (index, child) in children.enumerated() {
            if inactiveIDs.contains(child.identity) {
                inactive.append(index)
            } else {
                active.append(index)
            }
        }
        return (active, inactive)
    }

    var entries: [WorkspaceEntry] {
        guard isSearching else { return sorted(folders) }
        return sorted(folders.compactMap { folder in
            if matches(folder) { return folder }
            guard let children = folder.children else { return nil }
            let matching = children.filter(matches)
            guard !matching.isEmpty else { return nil }
            var filtered = folder
            filtered.children = matching
            return filtered
        })
    }

    func sorted(_ entries: [WorkspaceEntry]) -> [WorkspaceEntry] {
        guard sort != .manual else { return entries }
        return entries.enumerated().sorted { left, right in
            let comparison: ComparisonResult
            if sort == .name {
                comparison = title(left.element).localizedStandardCompare(title(right.element))
            } else {
                let lhs = date(left.element)
                let rhs = date(right.element)
                // Unknown dates remain last in both directions.
                if lhs == nil || rhs == nil {
                    if lhs == nil && rhs == nil { return left.offset < right.offset }
                    return lhs != nil
                }
                comparison = lhs!.compare(rhs!)
            }
            if comparison == .orderedSame { return left.offset < right.offset }
            return ascending ? comparison == .orderedAscending : comparison == .orderedDescending
        }.map(\.element)
    }

    private func title(_ entry: WorkspaceEntry) -> String {
        entry.isRepository ? names.displayName(for: entry) : entry.displayName
    }

    private func matches(_ entry: WorkspaceEntry) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return entry.displayName.localizedStandardContains(query)
            || (entry.isRepository && names.displayName(for: entry).localizedStandardContains(query))
            || (entry.isRepository && (worktrees[entry.identity] ?? []).contains { tree in
                tree.url.path.localizedStandardContains(query)
                    || tree.branch?.localizedStandardContains(query) == true
                    || names.displayName(for: WorkspaceEntry(url: tree.url)).localizedStandardContains(query)
            })
    }

    private func date(_ entry: WorkspaceEntry) -> Date? {
        let values: [String: Date]
        switch sort {
        case .recentlyOpened: values = dates.opened
        case .recentlyModified: values = modified
        case .recentlyAdded: values = dates.added
        default: return nil
        }
        return entry.repositories.compactMap { values[$0.identity.path] }.max()
    }

    static func adding(_ entry: WorkspaceEntry, to folders: [WorkspaceEntry]) -> [WorkspaceEntry] {
        WorkspaceGroups.addingRepositories(entry.repositories, to: folders)
    }
}
