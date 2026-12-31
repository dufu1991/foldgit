import FoldGitCore
import SwiftUI

struct RepositoryFileTreeView: View {
    @Bindable var store: FileHistoryStore
    @Environment(\.openWorkspaceFile) private var openWorkspaceFile
    @Environment(\.colorScheme) private var colorScheme
    @State private var searchText = ""
    @State private var scrolledRevealRequest: UUID?
    @State private var focusedRow: ChangeFileTree.Row.ID?
    @State private var openError: Error?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                NativeSearchField(text: $searchText, placeholder: String(localized: "Search Files"),
                                  accessibilityIdentifier: "fileHistorySearch") { text, composing in
                    if !composing { store.search(text) }
                }
                .frame(height: 26)
                Button("Collapse All Folders", systemImage: "rectangle.compress.vertical", action: store.collapseDirectories)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .help("Collapse All Folders")
                    .accessibilityIdentifier("collapseHistoryDirectories")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
            if let failure = store.backgroundError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(verbatim: failure.localizedDescription)
                        .font(.callout)
                        .lineLimit(2)
                        .help(failure.localizedDescription)
                    Spacer(minLength: 0)
                    Button("Try Again") {
                        store.refresh()
                    }
                    .controlSize(.small)
                    Button {
                        store.backgroundError = nil
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                    .help("Close")
                    .accessibilityLabel(Text("Close"))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.bar)
                Divider()
            }
            ScrollViewReader { proxy in
                List(selection: treeSelection) {
                    ForEach(store.rows) { row in
                        if row.isDirectory {
                            HStack(spacing: 6) {
                                Button {
                                    store.toggleDirectory(row.path)
                                } label: {
                                    Image(systemName: store.isDirectoryCollapsed(row.path) ? "chevron.right" : "chevron.down")
                                        .font(.system(size: 9, weight: .semibold)).frame(width: 12)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help(store.isDirectoryCollapsed(row.path) ? "Expand" : "Collapse")
                                .accessibilityLabel(store.isDirectoryCollapsed(row.path) ? Text("Expand") : Text("Collapse"))
                                Label { Text(verbatim: row.name) } icon: {
                                    Image(systemName: "folder").foregroundStyle(.secondary)
                                }
                            }
                            .padding(.leading, CGFloat(row.depth) * 16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .tag(row.id)
                            .help(row.path)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("historyDirectory-" + row.path)
                            .accessibilityValue(store.isDirectoryCollapsed(row.path) ? Text("Collapsed") : Text("Expanded"))
                        } else {
                            HStack(spacing: 6) {
                                Image(nsImage: FileIconTheme.bundled.image(filePath: row.path, isDark: colorScheme == .dark))
                                    .resizable().scaledToFit().frame(width: 16, height: 16)
                                    .accessibilityHidden(true)
                                Text(verbatim: row.name).lineLimit(1).truncationMode(.middle)
                            }
                            .padding(.leading, CGFloat(row.depth) * 16 + 18)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .tag(row.id)
                            .help(row.path)
                            .accessibilityIdentifier("historyFile-" + row.path)
                        }
                    }
                }
                .contextMenu(forSelectionType: ChangeFileTree.Row.ID.self) { ids in
                    if ids.count == 1, let row = row(for: ids.first) {
                        if !row.isDirectory {
                            Button("Open") { open(row) }
                            Button("Open in Default App") { openExternally(row) }
                            Divider()
                        }
                        Button("Show in Finder") { revealInFinder(row) }
                        Divider()
                        Button("Copy Path") { copy(row.path) }
                        Button("Copy Full Path") { if let url = url(for: row) { copy(url.path) } }
                    }
                } primaryAction: { ids in
                    // Double-click or Return keeps the file open using the workspace preference.
                    guard ids.count == 1, let row = row(for: ids.first) else { return }
                    if row.isDirectory { store.toggleDirectory(row.path) } else { open(row) }
                }
                .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                    handleArrow(press.key == .rightArrow) ? .handled : .ignored
                }
                .accessibilityIdentifier("repositoryFileTree")
                .disabled(store.displayedSearch != store.searchText)
                .opacity(store.displayedSearch == store.searchText ? 1 : 0.55)
                .overlay {
                    if store.rows.isEmpty {
                        if !store.isActive || store.isLoadingFiles || store.isPreparingRows { DelayedProgressView() }
                        else { Text(store.searchText.isEmpty ? String(localized: "No Files") : String(localized: "No Results")).foregroundStyle(.secondary) }
                    }
                }
                .onAppear { scrollToRevealedFile(using: proxy) }
                .onChange(of: store.revealRequest) {
                    focusedRow = nil
                    scrollToRevealedFile(using: proxy)
                }
                .onChange(of: store.rowsRevision) { scrollToRevealedFile(using: proxy) }
            }
            HStack {
                Spacer()
                Text("Files: \(store.fileCount.formatted(.number))")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .help("Total files in this worktree, including tracked and non-ignored untracked files. Excludes folders and does not change when searching.")
                    .accessibilityIdentifier("repositoryFileCount")
                Spacer()
            }
            .font(.callout)
            .frame(height: 40)
            .overlay(alignment: .leading) {
                if !store.rows.isEmpty && (store.isLoadingFiles || store.isPreparingRows) {
                    DelayedProgressView().padding(.leading, 12)
                }
            }
            .background(.bar)
        }
        .errorSheet($openError, operation: "Open File")
        .onAppear { searchText = store.searchText }
        .onChange(of: store.searchText) { _, value in
            if searchText.trimmingCharacters(in: .whitespacesAndNewlines) != value { searchText = value }
        }
    }

    private var treeSelection: Binding<ChangeFileTree.Row.ID?> {
        Binding {
            if let focusedRow, store.row(for: focusedRow) != nil {
                return focusedRow
            }
            guard let path = store.selectedPath else { return nil }
            return store.rowID(forFilePath: path)
        } set: { id in
            guard let row = row(for: id) else { return }
            if row.isDirectory {
                focusedRow = row.id
            } else {
                focusedRow = nil
                if let openWorkspaceFile {
                    if openWorkspaceFile(row.path, intent: .preview) {
                        // Keep the clicked row in place so AppKit can deliver a double-click on it.
                        if store.selectedPath != row.path { store.openFile(row.path, revealInTree: false) }
                    } else {
                        openError = CocoaError(.fileNoSuchFile)
                    }
                } else {
                    store.selectFile(row.path)
                }
            }
        }
    }

    private func row(for id: ChangeFileTree.Row.ID?) -> ChangeFileTree.Row? {
        guard let id else { return nil }
        return store.row(for: id)
    }

    /// Right expands a folder or steps into it; Left collapses a folder or steps out to the parent.
    private func handleArrow(_ isRight: Bool) -> Bool {
        guard let current = row(for: treeSelection.wrappedValue),
              let offset = store.offset(for: current.id) else { return false }
        let collapsed = current.isDirectory && store.isDirectoryCollapsed(current.path)
        if isRight {
            guard current.isDirectory else { return false }
            if collapsed {
                store.toggleDirectory(current.path)
            } else if store.rows.indices.contains(offset + 1), store.rows[offset + 1].depth > current.depth {
                treeSelection.wrappedValue = store.rows[offset + 1].id
            }
            return true
        }
        if current.isDirectory && !collapsed {
            store.toggleDirectory(current.path)
            return true
        }
        let parent = (current.path as NSString).deletingLastPathComponent
        guard !parent.isEmpty, store.offset(for: .directory(parent)) != nil else { return false }
        treeSelection.wrappedValue = .directory(parent)
        return true
    }

    private func url(for row: ChangeFileTree.Row) -> URL? {
        store.directory?.appending(path: row.path, directoryHint: row.isDirectory ? .isDirectory : .notDirectory)
    }

    private func open(_ row: ChangeFileTree.Row) {
        guard let openWorkspaceFile else {
            store.openFile(row.path)
            return
        }
        if !openWorkspaceFile(row.path) { openError = CocoaError(.fileNoSuchFile) }
    }

    private func openExternally(_ row: ChangeFileTree.Row) {
        guard let url = url(for: row) else { return }
        openError = FileOpening.open(url, using: NSWorkspace.shared.open)
    }

    private func revealInFinder(_ row: ChangeFileTree.Row) {
        guard let url = url(for: row) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func scrollToRevealedFile(using proxy: ScrollViewProxy) {
        guard let request = store.revealRequest, request != scrolledRevealRequest,
              let path = store.selectedPath,
              let id = store.rowID(forFilePath: path) else { return }
        proxy.scrollTo(id, anchor: .center)
        scrolledRevealRequest = request
    }
}

struct FileHistoryDetailView: View {
    @Environment(\.openCommitInHistory) private var openCommitInHistory
    @Bindable var store: FileHistoryStore
    var tabs: RepositoryTabs?
    var newTab: () -> Void = {}
    var readingPosition: FileReadingPosition?
    @AppStorage("markdownShowsSource") private var markdownShowsSource = false
    @AppStorage("mermaidShowsSource") private var mermaidShowsSource = false
    @AppStorage("svgShowsSource") private var svgShowsSource = false
    @State private var findRequest: UUID?
    @State private var selectionReference: String?
    @State private var markdownHeadings: [MarkdownHeading] = []
    @State private var scrollToHeading: HeadingScrollRequest?
    @State private var openError: Error?
    private enum Presentation { case preview, code, blame }
    @State private var standaloneBlame = FileBlameHistory()
    private var blame: FileBlameHistory { tabs?.selected.blame ?? standaloneBlame }
    private var step: FileBlameHistory.Step? { blame.current }
    private var showBlame: Bool { blame.isShown }

    var body: some View {
        Group {
            if let path = store.selectedPath {
                let kind = store.content.previewKind(for: path)
                let showsSource: Binding<Bool> = switch kind {
                case .mermaid: $mermaidShowsSource
                case .svg: $svgShowsSource
                case .markdown, nil: $markdownShowsSource
                }
                VStack(spacing: 0) {
                    fileHeader(path: path, kind: kind, showsSource: showsSource)
                    switch store.detailMode {
                    case .history:
                        FileHistoryRecordsView(store: store)
                    case .content:
                        FileContentView(store: store.content, path: step?.revision.path ?? path, findRequest: findRequest,
                                        showsSource: step != nil || showBlame || showsSource.wrappedValue,
                                        showBlame: showBlame, step: step, onTrace: blame.trace,
                                        lineJumpRequest: store.pendingLineJump,
                                        readingPosition: readingPosition,
                                        scrollToHeading: scrollToHeading,
                                        onHeadingsChange: { markdownHeadings = $0 },
                                        onSelectionReferenceChange: { selectionReference = $0 },
                                        onShowSource: { showsSource.wrappedValue = true },
                                        headRevision: store.head)
                            .id(step?.id)
                    }
                }
                .onChange(of: step?.id) { selectionReference = nil }
                .onChange(of: path) {
                    standaloneBlame.reset()
                    selectionReference = nil
                    markdownHeadings = []
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ContentUnavailableView("Select a File", systemImage: "doc.text.magnifyingglass",
                                       description: store.detailMode == .history
                                           ? Text("Select a file to view its commit history.")
                                           : Text("Select a file to view its complete content."))
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .focusedSceneValue(\.fileMenu, fileMenu)
        .errorSheet($openError, operation: "Open File")
    }

    private func fileHeader(path: String, kind: PreviewDocumentKind?, showsSource: Binding<Bool>) -> some View {
        HStack(spacing: 8) {
            if let tabs {
                RepositoryTabBar(newTab: newTab, tabs: tabs) { tab in
                    if let target = tab.filePath {
                        fileActions(path: target, tab: tab, kind: kind, showsSource: showsSource.wrappedValue)
                    }
                }
                .frame(minWidth: 140)
                .layoutPriority(-1)
            } else {
                Spacer(minLength: 0)
            }
            if store.detailMode == .history {
                Button("File Content", systemImage: "chevron.left") { store.selectDetailMode(.content) }
                    .buttonStyle(.borderless)
                    .font(.callout)
                    .help("File Content")
                    .accessibilityIdentifier("returnToFileContent")
                if let entry = store.selectedEntry, let openCommitInHistory {
                    Button("Jump to Commit", systemImage: "arrow.uturn.left") {
                        store.selectDetailMode(.content)
                        openCommitInHistory(entry.commit.hash)
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Jump to Commit")
                    .accessibilityIdentifier("jumpToFileCommit")
                }
            } else if step != nil || supportsBlame {
                if let step {
                    Button("Back", systemImage: "chevron.left", action: blame.back)
                        .labelStyle(.iconOnly)
                        .help("Back")
                        .accessibilityIdentifier("blameBack")
                    Text(verbatim: String(step.revision.hash.prefix(7)))
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                        .help(Text(verbatim: "\(step.revision.path) @ \(step.revision.hash)"))
                        .accessibilityIdentifier("blameRevision")
                    Button(action: blame.returnToWorkingTree) {
                        ViewThatFits(in: .horizontal) {
                            Label("Working Tree", systemImage: "arrow.uturn.right").font(.callout).fixedSize()
                            Image(systemName: "arrow.uturn.right")
                        }
                    }
                    .help("View Working Tree File")
                    .accessibilityLabel("View Working Tree File")
                    .accessibilityIdentifier("blameWorkingTree")
                }
                presentationPicker(kind: kind, showsSource: showsSource)
            }
            Menu("More", systemImage: "ellipsis.circle") {
                fileActions(path: path, tab: tabs?.selected, kind: kind, showsSource: showsSource.wrappedValue)
            }
            .labelStyle(.iconOnly)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More")
            .accessibilityIdentifier("fileActionsMenu")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 9)
        .frame(height: RepositoryTabBarMetrics.height)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var supportsBlame: Bool {
        if case .text(let document) = store.content.state {
            return !document.plain && document.notice == nil && !document.text.isEmpty
        }
        return false
    }

    private func presentationPicker(kind: PreviewDocumentKind?, showsSource: Binding<Bool>) -> some View {
        let previewable = step == nil && kind != nil
        let selection = Binding<Presentation>(
            get: { showBlame ? .blame : (previewable && !showsSource.wrappedValue ? .preview : .code) },
            set: { value in
                if previewable && value != .blame { showsSource.wrappedValue = value == .code }
                blame.isShown = value == .blame
            })
        let picker = Picker("File View", selection: selection) {
            if previewable { Text("Preview").tag(Presentation.preview) }
            Text("Source Code").tag(Presentation.code)
            Text("Blame").tag(Presentation.blame)
        }
        return ViewThatFits(in: .horizontal) {
            picker
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("sourceBlamePicker")
                .fixedSize()
            Menu {
                picker
            } label: {
                Image(systemName: showBlame ? "person.text.rectangle.fill" : "doc.text")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("File View")
        }
    }

    @ViewBuilder private func fileActions(path: String, tab: RepositoryTab?, kind: PreviewDocumentKind?, showsSource: Bool) -> some View {
        let current = path == store.selectedPath && tab === tabs?.selected
        if current && store.detailMode == .history {
            Button("File Content", systemImage: "doc.text") { store.selectDetailMode(.content) }
        } else {
            Button("File History", systemImage: "clock.arrow.circlepath") {
                if let tab { tabs?.select(tab) }
                store.openHistory(for: path)
            }
            .accessibilityIdentifier("toggleFileHistory")
        }
        if current && store.detailMode == .content {
            if step == nil && !showBlame && kind == .markdown && !showsSource && !markdownHeadings.isEmpty {
                Menu("Document Outline", systemImage: "list.bullet.indent") {
                    ForEach(markdownHeadings) { heading in
                        Button {
                            scrollToHeading = HeadingScrollRequest(heading: heading)
                        } label: {
                            Text(verbatim: String(repeating: "  ", count: max(0, heading.level - 1)) + heading.title)
                        }
                    }
                }
                .accessibilityIdentifier("markdownOutlineButton")
            }
            if step != nil || supportsBlame {
                Button {
                    blame.isShown.toggle()
                } label: {
                    if showBlame {
                        Label("Hide Git Blame", systemImage: "person.text.rectangle.fill")
                    } else {
                        Label("Show Git Blame", systemImage: "person.text.rectangle")
                    }
                }
                .accessibilityIdentifier("toggleGitBlameButton")
            }
            if isFindSupported {
                Button("Find in File", systemImage: "magnifyingglass") { findRequest = UUID() }
            }
        }
        Divider()
        if current && store.detailMode == .content, let selectionReference {
            Button("Copy Path & Line Reference", systemImage: "doc.on.doc") {
                SourceReferenceFormatter.copyToPasteboard(selectionReference)
            }
            .accessibilityIdentifier("copySourceReference")
        }
        Button("Copy Path", systemImage: "doc.on.doc") {
            SourceReferenceFormatter.copyToPasteboard(current ? step?.revision.path ?? path : path)
        }
        if current, let step {
            Button("Copy Commit Hash", systemImage: "number") {
                SourceReferenceFormatter.copyToPasteboard(step.revision.hash)
            }
        } else if let url = store.directory?.appending(path: path) {
            Button("Open in Default App", systemImage: "arrow.up.right") {
                openError = FileOpening.open(url, using: NSWorkspace.shared.open)
            }
            Button("Show in Finder", systemImage: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
        if current, step == nil, let metadata = store.content.metadata {
            Divider()
            Text(verbatim: ByteCountFormatter.string(fromByteCount: metadata.size, countStyle: .file))
        }
    }

    private var hasText: Bool {
        if case .text(let document) = store.content.state { return !document.text.isEmpty }
        return false
    }

    private var isFindSupported: Bool {
        if step != nil || showBlame { return true }
        if case .hex = store.content.state { return true }
        guard hasText, let path = store.selectedPath else { return false }
        if store.content.previewKind(for: path) == .svg {
            return svgShowsSource
        }
        return true
    }

    private var fileMenu: MenuActions? {
        guard store.detailMode == .content, isFindSupported else { return nil }
        var actions = MenuActions()
        actions[.findInFile] = { findRequest = UUID() }
        return actions
    }
}

private struct FileHistoryRecordsView: View {
    @Bindable var store: FileHistoryStore

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    var body: some View {
        Group {
            if store.selectedPath != nil {
                VSplitView {
                    VStack(spacing: 0) {
                        List(selection: Binding(get: { store.selectedEntry?.id }, set: { id in
                            if let entry = store.entries.first(where: { $0.id == id }) { store.selectCommit(entry) }
                        })) {
                            ForEach(store.entries) { entry in
                                CommitSummaryView(commit: entry.commit, isSelected: store.selectedEntry?.id == entry.id)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                    .accessibilityElement(children: .combine)
                                    .tag(entry.id)
                                    .accessibilityIdentifier("fileHistoryCommit-" + entry.id)
                                    .contextMenu {
                                        Button("Copy Commit Hash") { Self.copy(entry.commit.hash) }
                                        Button("Copy Commit Message") { Self.copy(entry.commit.rawBody) }
                                    }
                            }
                            if store.canLoadMore {
                                Button("Load More", action: store.loadMore)
                                    .disabled(store.isLoadingHistory)
                                    .accessibilityIdentifier("fileHistoryLoadMore")
                            }
                        }
                        .overlay {
                            if store.entries.isEmpty && (store.isLoadingHistory || store.isLoadingFiles) {
                                DelayedProgressView()
                            } else if store.entries.isEmpty {
                                Text("No Commit History").foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(minHeight: 130, idealHeight: 230)

                    FileHistoryPatchView(store: store)
                        .frame(minHeight: 180, maxHeight: .infinity)
                }
            } else {
                ContentUnavailableView("Select a File", systemImage: "doc.text.magnifyingglass",
                                       description: Text("Select a file to view its commit history."))
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .errorSheet($store.error, operation: "File History")
    }
}

private struct FileHistoryPatchView: View {
    @AppStorage(PreferenceKey.diffFileExpansion.rawValue) private var fileExpansion = AppPreferences.defaultDiffFileExpansion
    var store: FileHistoryStore
    @State private var files: [ExpandableModel<FileDiff>] = []

    var body: some View {
        VStack(spacing: 0) {
            if let entry = store.selectedEntry {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: entry.commit.title).font(.headline).textSelection(.enabled)
                    if !entry.commit.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(verbatim: entry.commit.body.trimmingCharacters(in: .whitespacesAndNewlines))
                            .font(.callout).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled)
                    }
                    CommitMetadataView(commit: entry.commit)
                        .font(.caption)
                    if entry.commit.parentHashes.count > 1 {
                        Text("Compared with the first parent").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(12).background(.bar)
            }
            if store.isLoadingDiff {
                DelayedProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let patch = store.diff, let entry = store.selectedEntry {
                ScrollView {
                    if patch.fileDiffs.isEmpty { Text("No Changes").foregroundStyle(.secondary).padding() }
                    FileDiffsView(expandableFileDiffs: $files)
                        .padding(.horizontal, 12)
                        .environment(\.diffFileContext, DiffFileContext(
                            old: entry.commit.parentHashes.first.map { .revision($0) } ?? .absent,
                            new: .revision(entry.commit.hash)))
                }
                .scrollEdgeEffectStyle(.hard, for: .vertical)
                HStack {
                    DiffDisplayControls(onExpandAll: { files = files.settingExpansion(true) },
                                        onCollapseAll: { files = files.settingExpansion(false) })
                    Spacer()
                    Text(GitSummary.describe(DiffStat(diff: patch))).font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12).frame(minHeight: 40).background(.bar)
            } else {
                Text("No Selection").opacity(store.isLoadingHistory || store.isLoadingFiles ? 0 : 1).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: store.diff, initial: true) { _, patch in
            // Follows the expansion preference like commit and stash diffs; large or generated files start collapsed.
            files = patch.map {
                DiffLoading.expandable($0.fileDiffs, rawLineCount: DiffLoading.lineCount($0.raw),
                                       prefersExpanded: fileExpansion.isExpanded)
            } ?? []
        }
    }
}
