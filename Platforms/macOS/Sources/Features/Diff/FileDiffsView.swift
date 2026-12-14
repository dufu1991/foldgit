import FoldGitCore
import SwiftUI

struct FileDiffsView: View {
    @State private var viewportWidth: CGFloat = 0
    @Binding var expandableFileDiffs: [ExpandableModel<FileDiff>]
    @Environment(\.expandAllFiles) private var expandAllFilesID: UUID?
    @Environment(\.collapseAllFiles) private var collapseAllFilesID: UUID?
    var layout = ChangeFileLayout.list
    var tree = ChangeFileTree()
    var collapsedDirectories: Binding<Set<String>> = .constant([])
    var filterQuery = ""

    var body: some View {
        let index = ExpandableFileDiffIndex(expandableFileDiffs)
        let trimmedQuery = filterQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let filteredFiles = trimmedQuery.isEmpty
            ? index.files
            : index.files.filter { $0.model.matchesFilter(trimmedQuery) }
        let activeTree = trimmedQuery.isEmpty ? tree : ChangeFileTree(fileDiffs: filteredFiles.map(\.model))
        fileStack(count: filteredFiles.count) {
            if !trimmedQuery.isEmpty && filteredFiles.isEmpty && !expandableFileDiffs.isEmpty {
                ContentUnavailableView {
                    Label("No Matching Diffs", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text("No changed files or patch lines match your filter.")
                }
                .padding(.vertical, 32)
            } else if layout == .tree {
                ChangeFileTreeRows(tree: activeTree, collapsedDirectories: collapsedDirectories,
                                   showsDirectoryActions: false) { row in
                    if let id = row.fileID, let offset = index.offset(of: id) {
                        fileView(index.files[offset], sourceIndex: offset, treeDepth: row.depth)
                    }
                }
            } else {
                ForEach(filteredFiles, id: \.model.id) { file in
                    let offset = index.offset(of: file.model.id) ?? 0
                    fileView(file, sourceIndex: offset)
                }
            }
        }
        .environment(\.diffViewportWidth, viewportWidth)
        .onGeometryChange(for: CGFloat.self) { floor($0.size.width) } action: { newWidth in
            if abs(newWidth - viewportWidth) >= 1 { viewportWidth = newWidth }
        }
        .onChange(of: expandAllFilesID) { _, _ in
            expandableFileDiffs = expandableFileDiffs.settingExpansion(true)
        }
        .onChange(of: collapseAllFilesID) { _, _ in
            expandableFileDiffs = expandableFileDiffs.settingExpansion(false)
        }
        .font(Font.system(.body, design: .monospaced))
        .padding(.top)
    }

    /// Avoid building hundreds of offscreen focusable headers when jumping to a large commit.
    @ViewBuilder private func fileStack<Rows: View>(count: Int, @ViewBuilder rows: () -> Rows) -> some View {
        if count > DiffLoading.largeDiffFileCount {
            LazyVStack(alignment: .leading, spacing: 0, content: rows)
        } else {
            VStack(alignment: .leading, spacing: 0, content: rows)
        }
    }

    private func fileView(_ original: ExpandableModel<FileDiff>, sourceIndex: Int, treeDepth: Int? = nil) -> some View {
        FileDiffView(expandableFileDiff: $expandableFileDiffs.element(original, near: sourceIndex), treeDepth: treeDepth)
            .padding(.top, 2)
    }
}

extension FileDiff {
    func matchesFilter(_ query: String) -> Bool {
        if changeTreePath.localizedCaseInsensitiveContains(query) { return true }
        return chunks.contains { $0.raw.localizedCaseInsensitiveContains(query) }
    }
}

/// Looks up expandable diffs by file identity for list and tree layouts.
struct ExpandableFileDiffIndex {
    let files: [ExpandableModel<FileDiff>]
    private let offsets: [String: Int]

    init(_ files: [ExpandableModel<FileDiff>]) {
        self.files = files
        // Keep the first entry if malformed output repeats a diff header, rather than trapping.
        offsets = Dictionary(files.enumerated().map { ($0.element.model.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
    }

    func offset(of id: String) -> Int? { offsets[id] }
}

extension Binding where Value == [ExpandableModel<FileDiff>] {
    /// Lazy rows can outlive a refresh, so reads and writes resolve by file identity, never by a stale offset.
    func element(_ original: ExpandableModel<FileDiff>, near hint: Int) -> Binding<ExpandableModel<FileDiff>> {
        let id = original.model.id
        let currentIndex = { () -> Int? in
            let files = wrappedValue
            if files.indices.contains(hint), files[hint].model.id == id { return hint }
            return files.firstIndex { $0.model.id == id }
        }
        return Binding<ExpandableModel<FileDiff>>(
            get: { currentIndex().map { wrappedValue[$0] } ?? original },
            set: { updated in
                if let index = currentIndex() { wrappedValue[index] = updated }
            }
        )
    }
}
