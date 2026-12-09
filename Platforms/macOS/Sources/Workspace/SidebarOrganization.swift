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
    let folders: [WorkspaceEntry]
    let names: RepositoryDisplayNames
    var query = ""
    var sort: SidebarSort = .manual
    var ascending = true
    var dates = SidebarDates()
    var modified: [String: Date] = [:]
    var worktrees: [URL: [GitWorktree]] = [:]

    var isSearching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var canMove: Bool { sort == .manual && !isSearching }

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

    static func moving(_ visible: [WorkspaceEntry], in original: [WorkspaceEntry], from source: IndexSet, to destination: Int) -> [WorkspaceEntry] {
        let moved = visible.movingElements(at: Set(source), to: destination)
        let visibleIDs = Set(visible.map(\.identity))
        var iterator = moved.makeIterator()
        return original.map { visibleIDs.contains($0.identity) ? iterator.next()! : $0 }
    }

    func movingGroup(_ id: URL, relativeTo target: URL, after: Bool) -> [WorkspaceEntry]? {
        guard canMove,
              let source = folders.firstIndex(where: { !$0.isRepository && $0.identity == id }),
              let targetIndex = folders.firstIndex(where: { $0.identity == target }) else { return nil }
        let destination = targetIndex + (after ? 1 : 0)
        guard destination != source, destination != source + 1 else { return nil }
        return folders.movingElements(at: [source], to: destination)
    }

    func placingRepositories(_ ids: Set<URL>, relativeTo target: URL, in groupID: URL?, after: Bool) -> [WorkspaceEntry]? {
        guard !ids.isEmpty else { return nil }
        var updated = folders
        if let groupID {
            guard let original = folders.first(where: { !$0.isRepository && $0.identity == groupID }),
                  original.repositories.contains(where: { $0.identity == target }) else { return nil }
            if !canMove || ids.contains(target) {
                let incoming = ids.subtracting(original.repositories.map(\.identity))
                guard !incoming.isEmpty else { return nil }
                let regrouped = WorkspaceGroups.movingRepositories(incoming, to: groupID, in: folders)
                return regrouped == folders ? nil : regrouped
            }
            updated = WorkspaceGroups.movingRepositories(ids, to: groupID, in: folders)
            guard let index = updated.firstIndex(where: { !$0.isRepository && $0.identity == groupID }) else { return nil }
            let group = updated[index]
            let inactive = group.infrequentRepositories
            let visible = inactive.contains(where: { $0.identity == target }) ? inactive : group.frequentRepositories
            guard let targetIndex = visible.firstIndex(where: { $0.identity == target }) else { return nil }
            let source = IndexSet(visible.indices.filter { ids.contains(visible[$0].identity) })
            updated[index].children = Self.moving(visible, in: group.repositories, from: source,
                                                  to: targetIndex + (after ? 1 : 0))
        } else {
            guard canMove, !ids.contains(target),
                  let targetIndex = folders.firstIndex(where: { $0.isRepository && $0.identity == target }) else { return nil }
            let source = Set(folders.indices.filter { folders[$0].isRepository && ids.contains(folders[$0].identity) })
            updated = folders.movingElements(at: source, to: targetIndex + (after ? 1 : 0))
        }
        return updated == folders ? nil : updated
    }

    static func adding(_ entry: WorkspaceEntry, to folders: [WorkspaceEntry]) -> [WorkspaceEntry] {
        WorkspaceGroups.addingRepositories(entry.repositories, to: folders)
    }
}
