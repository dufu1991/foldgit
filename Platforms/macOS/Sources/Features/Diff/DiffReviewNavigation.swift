import FoldGitCore
import SwiftUI

/// Scroll targets inside a diff: a file section or one of its hunks.
enum DiffNavigationAnchor: Hashable {
    case file(String)
    case chunk(String, String)

    var fileID: String {
        switch self {
        case .file(let id), .chunk(let id, _): id
        }
    }
}

/// Pure ordering rules for moving between files and hunks, kept separate from views so they can be tested.
enum DiffReviewNavigator {
    struct Item: Equatable {
        let id: String
        let isExpanded: Bool
        let chunkIDs: [String]
    }

    /// Files in on-screen order, honoring the filter and the list or tree layout.
    /// Pass the prepared tree so the unfiltered tree layout is not rebuilt on every update.
    static func orderedFiles(_ files: [ExpandableModel<FileDiff>], layout: ChangeFileLayout,
                             tree: ChangeFileTree, filterQuery: String) -> [ExpandableModel<FileDiff>] {
        let query = filterQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = query.isEmpty ? files : files.filter { $0.model.matchesFilter(query) }
        guard layout == .tree, filtered.count > 1 else { return filtered }
        let index = Dictionary(filtered.map { ($0.model.id, $0) }, uniquingKeysWith: { first, _ in first })
        let activeTree = query.isEmpty ? tree : ChangeFileTree(fileDiffs: filtered.map(\.model))
        let ordered = activeTree.rows.compactMap { $0.fileID.flatMap { index[$0] } }
        // A stale tree from a previous load must never hide files.
        return ordered.count == filtered.count ? ordered : filtered
    }

    static func items(_ files: [ExpandableModel<FileDiff>]) -> [Item] {
        files.map { Item(id: $0.model.id, isExpanded: $0.isExpanded,
                         chunkIDs: $0.model.chunks.map(\.id)) }
    }

    static func file(after current: DiffNavigationAnchor?, in items: [Item], forward: Bool) -> DiffNavigationAnchor? {
        guard !items.isEmpty else { return nil }
        guard let current, let index = items.firstIndex(where: { $0.id == current.fileID }) else {
            return .file((forward ? items.first : items.last)!.id)
        }
        let target = forward ? index + 1 : index - 1
        // Moving back from a hunk first returns to the top of its own file.
        if !forward, case .chunk = current { return .file(items[index].id) }
        return items.indices.contains(target) ? .file(items[target].id) : nil
    }

    /// Hunks of expanded files. A file without hunks, such as a binary file, counts as one stop.
    static func changeStops(in items: [Item]) -> [DiffNavigationAnchor] {
        items.flatMap { item -> [DiffNavigationAnchor] in
            guard item.isExpanded else { return [] }
            return item.chunkIDs.isEmpty ? [.file(item.id)] : item.chunkIDs.map { .chunk(item.id, $0) }
        }
    }

    static func change(after current: DiffNavigationAnchor?, in items: [Item], forward: Bool) -> DiffNavigationAnchor? {
        let stops = changeStops(in: items)
        guard !stops.isEmpty else { return nil }
        guard let current else { return forward ? stops.first : stops.last }
        if let index = stops.firstIndex(of: current) {
            let target = forward ? index + 1 : index - 1
            return stops.indices.contains(target) ? stops[target] : nil
        }
        // The cursor sits on a file header: continue from that file's position in the list.
        guard let fileIndex = items.firstIndex(where: { $0.id == current.fileID }) else {
            return forward ? stops.first : stops.last
        }
        let order = Dictionary(items.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        if forward {
            return stops.first { (order[$0.fileID] ?? 0) >= fileIndex }
        }
        return stops.last { (order[$0.fileID] ?? 0) < fileIndex }
    }
}

/// The review position of one diff view, shared by the menu commands and the diff scroll view.
@MainActor
@Observable final class DiffReviewCursor {
    private(set) var current: DiffNavigationAnchor?
    private(set) var scrollRequest = 0

    func move(to anchor: DiffNavigationAnchor?) {
        guard let anchor else { return }
        current = anchor
        scrollRequest &+= 1
    }

    func reset() { current = nil }
}

/// Everything the review commands need about the diff on screen.
struct DiffReviewContext {
    var files: Binding<[ExpandableModel<FileDiff>]>
    var ordered: [ExpandableModel<FileDiff>]
    var cursor: DiffReviewCursor
    /// Reveals a file hidden inside collapsed directories of the tree layout.
    var reveal: (String) -> Void = { _ in }

    @MainActor func go(to anchor: DiffNavigationAnchor?) {
        guard let anchor, let file = ordered.first(where: { $0.model.id == anchor.fileID }) else { return }
        reveal(file.model.changeTreePath)
        cursor.move(to: anchor)
    }

    /// Items are built only when a command runs, never while the view updates.
    @MainActor func install(into actions: inout MenuActions) {
        guard !ordered.isEmpty else { return }
        let ordered = ordered
        let items = { DiffReviewNavigator.items(ordered) }
        actions[.nextFile] = { go(to: DiffReviewNavigator.file(after: cursor.current, in: items(), forward: true)) }
        actions[.previousFile] = { go(to: DiffReviewNavigator.file(after: cursor.current, in: items(), forward: false)) }
        actions[.nextChange] = { go(to: DiffReviewNavigator.change(after: cursor.current, in: items(), forward: true)) }
        actions[.previousChange] = { go(to: DiffReviewNavigator.change(after: cursor.current, in: items(), forward: false)) }
    }
}

/// Scrolls a diff view to the review cursor's current file or hunk anchor.
struct DiffReviewLayout<Content: View>: View {
    var cursor: DiffReviewCursor
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                content()
            }
            .onChange(of: cursor.scrollRequest) {
                guard let anchor = cursor.current else { return }
                proxy.scrollTo(anchor, anchor: .top)
            }
        }
    }
}
