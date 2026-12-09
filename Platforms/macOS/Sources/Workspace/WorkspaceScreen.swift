import AppKit
import FoldGitCore
import QuartzCore
import SwiftUI

struct WorkspaceScreen: View {
    private static let sidebarWidth: CGFloat = 260
    private static let historyColumnWidth: CGFloat = 400
    @AppStorage(PreferenceKey.folder.rawValue) var folders: Data?
    @Environment(\.appearsActive) private var appearsActive
    @State private var folderCache = DecodedPreference<[WorkspaceEntry]> { data in
        data.flatMap { try? JSONDecoder().decode([WorkspaceEntry].self, from: $0) } ?? []
    }
    @State private var worktreePreferencesCache = DecodedPreference { RepositoryWorktreePreferences.decode($0 ?? Data()) }
    private var decodedFolders: [WorkspaceEntry] { folderCache.value(for: folders) }
    @State private var selectionFolderURL: URL?
    @State private var repositoryTabs = WorkspaceRepositoryTabs()
    @State private var didRestoreWorkspace = false
    @State private var worktrees = WorktreeStore()
    @AppStorage(PreferenceKey.showWorktreeInformation.rawValue)
    private var showWorktreeInformation = PreferenceDefaults.showWorktreeInformation
    @AppStorage(PreferenceKey.repositoryWorktreeVisibility.rawValue)
    private var worktreePreferencesData = PreferenceDefaults.repositoryWorktreeVisibility
    @SceneStorage("selectedRepositoryPath") private var sceneRepositoryPath = ""
    @SceneStorage("repositoryTabs") private var savedTabLayouts: Data?
    @AppStorage(PreferenceKey.lastSelectedRepository.rawValue) private var lastRepositoryPath = ""
    @AppStorage(PreferenceKey.restoreSession.rawValue) private var restoreSession = true
    @AppStorage(PreferenceKey.sourceFileOpening.rawValue) private var sourceFileOpening = SourceFileOpening.defaultValue
    @AppStorage(PreferenceKey.repositoryTabLimit.rawValue) private var repositoryTabLimit = AppPreferences.defaultRepositoryTabLimit
    @AppStorage(PreferenceKey.appAppearance.rawValue) private var appearance = AppAppearance.automatic
    private var selectionFolder: WorkspaceEntry? {
        guard let selectionFolderURL = selectionFolderURL else { return nil}
        let repositories = decodedFolders.flatMap(\.repositories)
        if let saved = repositories.first(where: { $0.url == selectionFolderURL }) { return saved }
        let identity = RepositoryLocation.canonical(selectionFolderURL)
        let isRelated = repositories.contains { entry in worktrees.list(for: entry.url).contains { $0.id == identity } }
        return isRelated ? WorkspaceEntry(url: selectionFolderURL) : nil
    }
    private var selectedTabs: RepositoryTabs? { selectionFolder.flatMap { repositoryTabs.tabs(for: $0.identity.path) } }
    private var repositoryHeaderHeight: CGFloat { selectedTabs == nil ? 0 : RepositoryTabBar.height }
    @State private var error: Error?
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    @State private var expandAllFiles: UUID?
    @State private var collapseAllFiles: UUID?
    @State private var showCommandLog = false
    @State private var sidebarRequest: SidebarRequest?
    @State private var commandLogSelection: UUID?
    @AppStorage(PreferenceKey.sidebarDates.rawValue) private var sidebarDatesData = PreferenceDefaults.sidebarDates
    @State private var sidebarDatesCache = DecodedPreference { SidebarDates.decode($0 ?? Data()) }

    private var workspaceSplitView: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            ProjectSidebarView(folders: Binding(get: { decodedFolders }, set: persistFolders),
                               selection: Binding(get: { selectionFolderURL }, set: { selectRepository($0) }),
                               onError: { error = $0 }, request: $sidebarRequest)
            .frame(width: Self.sidebarWidth)
            .navigationSplitViewColumnWidth(min: Self.sidebarWidth, ideal: Self.sidebarWidth, max: Self.sidebarWidth)
            .toolbar(removing: .title)
            .toolbar(removing: .sidebarToggle)
            .toolbar {
                ToolbarSpacer(.flexible)
                ToolbarItem(id: "workspaceSidebar", placement: .automatic) {
                    Button("Sidebar", systemImage: "sidebar.left", action: toggleSidebar)
                    .immediateHelp(columnVisibility == .all ? String(localized: "Hide Sidebar") : String(localized: "Show Sidebar"))
                }
            }
        } content: {
            Group {
                if let folder = selectionFolder, let tabs = selectedTabs {
                    @Bindable var tab = tabs.selected
                    let presentation = tabs.selectedPresentation
                    RepositoryScreen(
                        folder: folder,
                        selectionLog: $tab.selectionLog,
                        subSelectionLogID: $tab.subSelectionLogID,
                        isRefresh: $tab.isRefresh,
                        browseMode: $tab.mode,
                        fileHistory: presentation.fileHistory,
                        openedFilePath: tab.filePath,
                        onBranchChange: { tabs.branch = $0 },
                        session: presentation.session
                    )
                    .id(presentation.id)
                } else {
                    ContentUnavailableView {
                        Label("No Repository Selected", systemImage: "folder")
                    } description: {
                        Text(decodedFolders.isEmpty
                             ? LocalizedStringKey("Add a Git repository or a folder containing multiple repositories.")
                             : "Select a repository in the sidebar.")
                    } actions: {
                        Button("Open Repository") { sidebarRequest = SidebarRequest(kind: .open) }
                            .accessibilityIdentifier("emptyStateOpenRepository")
                        Button("Clone Remote Repository") { sidebarRequest = SidebarRequest(kind: .clone) }
                            .accessibilityIdentifier("emptyStateCloneRepository")
                    }
                }
            }
            .padding(.top, repositoryHeaderHeight)
            .background(WorkspaceColumnConfiguration(historyWidth: Self.historyColumnWidth, sidebarWidth: Self.sidebarWidth))
            .navigationSplitViewColumnWidth(min: 320, ideal: Self.historyColumnWidth, max: 640)
        } detail: {
            Group {
                if let folder = selectionFolder, let tabs = selectedTabs {
                    repositoryDetail(folder, tab: tabs.selected, fileHistory: tabs.selectedPresentation.fileHistory)
                        .id(tabs.selected.id)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .top) {
                Divider().allowsHitTesting(false)
            }
            .padding(.top, repositoryHeaderHeight)
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar(removing: .title)
    }

    var body: some View {
        workspaceSplitView.overlay(alignment: .top) {
            if let tabs = selectedTabs {
                RepositoryTabBar(tabs: tabs)
                    .padding(.leading, columnVisibility == .all ? Self.sidebarWidth : 0)
            }
        }
        .overlay {
            if let folder = selectionFolder {
                CommandLogOverlay(directory: folder.url, isPresented: $showCommandLog, selectedID: $commandLogSelection)
                    .id(folder.url)
            }
        }
        .frame(minWidth: 900, minHeight: 420)
        .onAppear {
            AppDelegate.applyAppearance()
            repositoryTabs.setTabLimit(repositoryTabLimit)
            restoreWorkspace()
        }
        .onChange(of: appearance) { AppDelegate.applyAppearance() }
        .onChange(of: repositoryTabLimit) { _, limit in repositoryTabs.setTabLimit(limit) }
        .onChange(of: selectionFolderURL) {
            showCommandLog = false
            commandLogSelection = nil
            rememberActiveRepository()
        }
        .onChange(of: repositoryTabs.layouts) { _, layouts in
            if restoreSession { savedTabLayouts = try? JSONEncoder().encode(layouts) }
        }
        .onChange(of: appearsActive) { if appearsActive { rememberActiveRepository() } }
        .onChange(of: restoreSession) {
            if !restoreSession {
                sceneRepositoryPath = ""
                savedTabLayouts = nil
                lastRepositoryPath = ""
            } else {
                savedTabLayouts = try? JSONEncoder().encode(repositoryTabs.layouts)
                rememberActiveRepository()
            }
        }
        .onChange(of: decodedFolders) { old, new in
            // Forget the tabs of repositories removed from the sidebar so saved layouts do not accumulate.
            let remaining = Set(new.flatMap(\.repositories).map(\.identity.path))
            repositoryTabs.remove(Set(old.flatMap(\.repositories).map(\.identity.path)).subtracting(remaining))
            if selectionFolder == nil { selectionFolderURL = nil }
        }
        .errorSheet($error, operation: "Save Workspace")
        .environment(worktrees)
        .environment(\.worktreeVisibility, worktrees.visibility(for: selectionFolderURL, showInformation: worktrees.showsInformation(for: selectionFolderURL, global: showWorktreeInformation,
                preferences: worktreePreferencesCache.value(for: worktreePreferencesData))))
        .environment(\.openWorktree, OpenWorktreeAction { url in selectRepository(RepositoryLocation.canonical(url)) })
        .environment(\.folder, selectionFolder?.url)
        .environment(\.openWorkspaceFile, openWorkspaceFile)
        .environment(\.expandAllFiles, expandAllFiles)
        .environment(\.collapseAllFiles, collapseAllFiles)
        .environment(\.toggleCommandLog, ToggleCommandLogAction {
            commandLogSelection = nil
            showCommandLog.toggle()
        })
        .environment(\.openCommandLog, selectionFolder == nil ? nil : OpenCommandLogAction { id in
            commandLogSelection = id
            showCommandLog = true
        })
        .focusedSceneValue(\.workspaceMenu, menuContext)
    }

    @ViewBuilder private func repositoryDetail(_ folder: WorkspaceEntry, tab: RepositoryTab, fileHistory: FileHistoryStore) -> some View {
        @Bindable var tab = tab
        if tab.mode == .files {
            FileHistoryDetailView(store: fileHistory)
                .id(tab.filePath)
        } else if let selectionLog = tab.selectionLog, let subSelectionLogID = tab.subSelectionLogID {
            CommitDiffView(selectionLogID: selectionLog.id, subSelectionLogID: subSelectionLogID)
        } else {
            switch tab.selectionLog {
            case .notCommitted:
                CommitCreateView(folder: folder, isRefresh: $tab.isRefresh, onCommit: {
                    tab.selectionLog = nil
                    tab.isRefresh = true
                }, onStash: { tab.isRefresh = true })
            case .committed(let commit):
                CommitDetailStackView(commit: commit, folder: folder)
            case nil:
                ContentUnavailableView {
                    Label("Select a Commit", systemImage: "point.3.connected.trianglepath.dotted")
                } description: {
                    Text("Choose a commit or the working changes in the history list to see its details.")
                }
            }
        }
    }

    private func restoreWorkspace() {
        guard !didRestoreWorkspace else { return }
        didRestoreWorkspace = true
        guard restoreSession, selectionFolderURL == nil else { return }
        if let savedTabLayouts, let layouts = try? JSONDecoder().decode([String: RepositoryTabs.Layout].self, from: savedTabLayouts) {
            repositoryTabs.restore(layouts, defaultMode: AppPreferences.initialRepositoryView())
        }
        let path = sceneRepositoryPath.isEmpty ? lastRepositoryPath : sceneRepositoryPath
        guard !path.isEmpty else { return }
        let repositories = decodedFolders.flatMap(\.repositories)
        if let repository = repositories.first(where: { $0.url.path == path }) {
            selectRepository(repository.url)
        } else {
            let url = URL(fileURLWithPath: path)
            Task { @MainActor in
                await worktrees.refreshRepositories(repositories.map(\.url))
                if restoreSession, selectionFolderURL == nil, worktrees.contains(url) {
                    selectRepository(url)
                }
            }
        }
    }

    private func selectRepository(_ url: URL?) {
        if let url { repositoryTabs.open(RepositoryLocation.key(for: url), mode: AppPreferences.initialRepositoryView()) }
        selectionFolderURL = url
    }

    private func rememberActiveRepository() {
        guard restoreSession else { return }
        sceneRepositoryPath = selectionFolderURL?.path ?? ""
        if appearsActive, let selectionFolderURL { lastRepositoryPath = selectionFolderURL.path }
    }

    private var openWorkspaceFile: OpenWorkspaceFileAction? {
        guard let folder = selectionFolder, let tabs = selectedTabs else { return nil }
        return OpenWorkspaceFileAction(directory: folder.url) { path, intent in
            switch intent {
            case .preview: tabs.previewFile(path)
            case .keepOpen: tabs.openFile(path, in: folder.url, using: sourceFileOpening)
            }
        }
    }

    private var menuContext: WorkspaceMenuContext {
        var actions = MenuActions()
        actions[.toggleSidebar] = toggleSidebar
        if let tabs = selectedTabs {
            actions[.commitView] = { tabs.switchToMode(.commits) }
            actions[.directoryView] = { tabs.switchToMode(.files) }
            actions[.newTab] = { tabs.add(mode: AppPreferences.initialRepositoryView()) }
            if tabs.canClose { actions[.closeTab] = { tabs.closeSelected() } }
            if tabs.items.count > 1 {
                actions[.previousTab] = { tabs.move(by: -1) }
                actions[.nextTab] = { tabs.move(by: 1) }
            }
            actions[.toggleCommandLog] = { showCommandLog.toggle() }
            actions[.expandAll] = { expandAllFiles = UUID() }
            actions[.collapseAll] = { collapseAllFiles = UUID() }
        }
        let dates = sidebarDatesCache.value(for: sidebarDatesData)
        let recent = decodedFolders.flatMap(\.repositories)
            .filter { dates.opened[$0.identity.path] != nil }
            .sorted { (dates.opened[$0.identity.path] ?? .distantPast) > (dates.opened[$1.identity.path] ?? .distantPast) }
        return WorkspaceMenuContext(actions: actions, browseMode: selectedTabs?.selected.mode,
                                    recentRepositories: Array(recent.prefix(10)),
                                    openRecent: { selectRepository($0) })
    }

    private func toggleSidebar() {
        columnVisibility = columnVisibility == .all ? .doubleColumn : .all
    }

    private func persistFolders(_ folders: [WorkspaceEntry]) {
        do {
            try self.folders = JSONEncoder().encode(folders)
            AutoFetchScheduler.shared.reload()
        } catch {
            self.error = error
        }
    }
}

@MainActor @Observable final class WorkspaceRepositoryTabs {
    /// Repositories whose loaded history and file state stay in memory. Older ones keep only their tab layout.
    static let loadedRepositoryLimit = 3
    /// Repositories whose tab layout is remembered.
    static let layoutLimit = 50

    private var groups: [String: RepositoryTabs] = [:]
    private var tabLimit = AppPreferences.defaultRepositoryTabLimit
    /// Most recently opened first.
    @ObservationIgnored private var recent: [String] = []

    var layouts: [String: RepositoryTabs.Layout] { groups.mapValues(\.layout) }

    func tabs(for repository: String) -> RepositoryTabs? { groups[repository] }

    func setTabLimit(_ count: Int) {
        let limit = AppPreferences.boundedRepositoryTabLimit(count)
        guard tabLimit != limit else { return }
        tabLimit = limit
        for tabs in groups.values { tabs.setTabLimit(limit) }
    }

    /// Opens one tab in the configured view when a repository has no saved layout.
    func open(_ repository: String, mode: RepositoryBrowseMode) {
        if groups[repository] == nil {
            groups[repository] = RepositoryTabs(
                layout: .init(modes: [mode], selectedIndex: 0),
                tabLimit: tabLimit
            )
        }
        recent.removeAll { $0 == repository }
        recent.insert(repository, at: 0)
        for key in recent.dropFirst(Self.layoutLimit) { groups[key] = nil }
        recent = Array(recent.prefix(Self.layoutLimit))
        for key in recent.dropFirst(Self.loadedRepositoryLimit) {
            if let tabs = groups[key], tabs.isLoaded {
                groups[key] = RepositoryTabs(layout: tabs.layout, tabLimit: tabLimit, defaultMode: mode)
            }
        }
    }

    func restore(_ layouts: [String: RepositoryTabs.Layout], defaultMode: RepositoryBrowseMode = AppPreferences.defaultRepositoryView) {
        let kept = layouts.keys.sorted().prefix(Self.layoutLimit)
        groups = Dictionary(uniqueKeysWithValues: kept.map { key in
            (key, RepositoryTabs(layout: layouts[key]!, tabLimit: tabLimit, defaultMode: defaultMode))
        })
        recent = Array(kept)
    }

    func remove(_ repositories: Set<String>) {
        guard !repositories.isEmpty else { return }
        for key in repositories { groups[key] = nil }
        recent.removeAll(where: repositories.contains)
    }
}

@MainActor @Observable final class RepositoryTabs {
    struct Layout: Codable, Equatable {
        var modes: [RepositoryBrowseMode]
        var selectedIndex: Int
        var filePaths: [String?]? = nil
    }

    private(set) var items: [RepositoryTab]
    private(set) var selectedIndex: Int
    private var tabLimit: Int
    var branch: Branch?
    // All file tabs share one mounted browser and one repository session.
    @ObservationIgnored private var fileTabPresentation: RepositoryTab?
    private var previewOriginID: UUID?
    var selected: RepositoryTab { items[selectedIndex] }
    var selectedPresentation: RepositoryTab {
        guard selected.usesSourcePresentation else { return selected }
        if let fileTabPresentation { return fileTabPresentation }
        let presentation = RepositoryTab(mode: .files)
        fileTabPresentation = presentation
        return presentation
    }
    var canClose: Bool { items.count > 1 || selected.isPreview }
    var layout: Layout {
        let permanentTabs = items.filter { !$0.isPreview }
        let selectionID = selected.isPreview ? previewOriginID : selected.id
        let paths = permanentTabs.map(\.filePath)
        return Layout(modes: permanentTabs.map(\.mode),
                      selectedIndex: permanentTabs.firstIndex { $0.id == selectionID } ?? 0,
                      filePaths: paths.contains { $0 != nil } ? paths : nil)
    }
    /// Whether any tab has created its repository state.
    var isLoaded: Bool { fileTabPresentation?.isLoaded == true || items.contains(where: \.isLoaded) }

    init(layout: Layout, tabLimit: Int = AppPreferences.defaultRepositoryTabLimit,
         defaultMode: RepositoryBrowseMode = AppPreferences.defaultRepositoryView) {
        let limit = AppPreferences.boundedRepositoryTabLimit(tabLimit)
        self.tabLimit = limit
        let modes = layout.modes.isEmpty ? [defaultMode] : layout.modes
        let paths = layout.filePaths ?? []
        let path = { (index: Int) in paths.indices.contains(index) ? paths[index] : nil }
        let isEmptySource = { (index: Int) in modes[index] == .files && path(index) == nil }
        let hasSourceFile = modes.indices.contains { modes[$0] == .files && path($0) != nil }
        let retainedIndices = modes.indices.filter { !hasSourceFile || !isEmptySource($0) }.suffix(limit)
        items = retainedIndices.map { index in
            RepositoryTab(mode: modes[index], filePath: path(index))
        }
        let savedIndex = min(max(layout.selectedIndex, 0), modes.count - 1)
        let restoredIndex = hasSourceFile && isEmptySource(savedIndex)
            ? retainedIndices.first { modes[$0] == .files } ?? savedIndex
            : savedIndex
        selectedIndex = retainedIndices.firstIndex(of: restoredIndex).map { $0 - retainedIndices.startIndex } ?? 0
    }

    func setTabLimit(_ count: Int) {
        tabLimit = AppPreferences.boundedRepositoryTabLimit(count)
        closeOldestTabsOverLimit()
    }

    private func closeOldestTabsOverLimit() {
        let excess = items.count - tabLimit
        guard excess > 0 else { return }
        items.removeFirst(excess)
        selectedIndex = max(0, selectedIndex - excess)
        releaseUnusedSourcePresentation()
    }

    func title(for tab: RepositoryTab) -> String {
        if tab.mode == .files, let path = tab.filePath { return (path as NSString).lastPathComponent }
        guard let branch else { return tab.mode.title }
        let branchName = branch.isDetached ? "\(String(localized: "Detached HEAD")) \(branch.point)" : branch.name
        return "\(branchName) · \(tab.mode.title)"
    }

    func select(_ tab: RepositoryTab) {
        guard let index = items.firstIndex(where: { $0.id == tab.id }) else { return }
        let previous = selected
        selectedIndex = index
        if previous.isPreview, previous !== tab, tab.filePath != nil { close(previous) }
    }

    func switchToMode(_ mode: RepositoryBrowseMode) {
        guard selected.mode != mode else { return }
        if let tab = items.first(where: { $0.mode == mode }) {
            select(tab)
        } else {
            add(mode: mode)
        }
    }

    func add(mode: RepositoryBrowseMode) {
        append(RepositoryTab(mode: mode))
    }

    private func append(_ tab: RepositoryTab) {
        items.append(tab)
        selectedIndex = items.count - 1
        closeOldestTabsOverLimit()
    }

    func previewFile(_ path: String) {
        if !selected.isPreview { previewOriginID = selected.id }
        showFileTab(path, asPreview: true)
    }

    private func showFileTab(_ path: String, asPreview: Bool) {
        if let tab = items.first(where: { $0.filePath == path }) {
            tab.mode = .files
            if !asPreview { tab.isPreview = false }
            select(tab)
        } else if let tab = items.first(where: \.isPreview)
            ?? (selected.isEmptySource ? selected : items.first(where: \.isEmptySource)) {
            tab.mode = .files
            tab.filePath = path
            tab.isPreview = asPreview
            select(tab)
        } else {
            append(RepositoryTab(mode: .files, filePath: path, isPreview: asPreview))
        }
        discardEmptySourceTabs()
    }

    func openFile(_ path: String, in directory: URL, using opening: SourceFileOpening) {
        if opening == .newTab {
            showFileTab(path, asPreview: false)
            return
        }

        let target = selected.isPreview
            ? items.first { $0.id == previewOriginID } ?? selected
            : selected
        target.mode = .files
        target.filePath = path
        target.isPreview = false
        select(target)
        discardEmptySourceTabs()
        let history = selectedPresentation.fileHistory
        if !history.isActive { history.activate(in: directory) }
        history.openFile(path)
    }

    func close(_ tab: RepositoryTab) {
        guard canClose, let index = items.firstIndex(where: { $0.id == tab.id }) else { return }
        if items.count == 1 {
            tab.mode = .files
            tab.filePath = nil
            tab.isPreview = false
            previewOriginID = nil
            return
        }
        let selectedID = selected === tab && tab.isPreview ? previewOriginID : selected.id
        items.remove(at: index)
        selectedIndex = items.firstIndex(where: { $0.id == selectedID }) ?? min(index, items.count - 1)
        releaseUnusedSourcePresentation()
    }

    private func discardEmptySourceTabs() {
        guard items.contains(where: \.isEmptySource) else { return }
        let selectedID = selected.id
        items.removeAll(where: \.isEmptySource)
        selectedIndex = items.firstIndex { $0.id == selectedID } ?? 0
    }

    private func releaseUnusedSourcePresentation() {
        if fileTabPresentation != nil, !items.contains(where: \.usesSourcePresentation) { fileTabPresentation = nil }
    }

    @discardableResult func closeSelected() -> Bool {
        guard canClose else { return false }
        close(selected)
        return true
    }

    func move(by offset: Int) {
        select(items[(selectedIndex + offset % items.count + items.count) % items.count])
    }

    func handleShortcut(_ event: NSEvent) -> Bool {
        let commands: [MenuCommand] = [.newTab, .closeTab, .previousTab, .nextTab]
        switch commands.first(where: { $0.shortcut?.matches(event) == true }) {
        case .newTab:
            if !event.isARepeat { add(mode: AppPreferences.initialRepositoryView()) }
            return true
        case .closeTab:
            return event.isARepeat || closeSelected()
        case .previousTab where items.count > 1:
            move(by: -1)
            return true
        case .nextTab where items.count > 1:
            move(by: 1)
            return true
        default:
            return false
        }
    }
}

@MainActor @Observable final class RepositoryTab: Identifiable {
    let id = UUID()
    private let beganInSourceView: Bool
    var mode: RepositoryBrowseMode
    var filePath: String?
    var isPreview: Bool
    var isEmptySource: Bool { mode == .files && filePath == nil }
    var usesSourcePresentation: Bool { beganInSourceView || filePath != nil }
    var selectionLog: Log?
    var subSelectionLogID: String?
    var isRefresh = false
    @ObservationIgnored private var loadedFileHistory: FileHistoryStore?
    @ObservationIgnored private var loadedSession: RepositorySession?
    var isLoaded: Bool { loadedFileHistory != nil || loadedSession != nil }

    var fileHistory: FileHistoryStore {
        if let loadedFileHistory { return loadedFileHistory }
        let store = FileHistoryStore()
        loadedFileHistory = store
        return store
    }

    var session: RepositorySession {
        if let loadedSession { return loadedSession }
        let session = RepositorySession()
        loadedSession = session
        return session
    }

    init(mode: RepositoryBrowseMode, filePath: String? = nil, isPreview: Bool = false) {
        beganInSourceView = mode == .files
        self.mode = mode
        self.filePath = filePath
        self.isPreview = isPreview
    }
}

private struct RepositoryTabBar: View {
    static let height: CGFloat = 36
    let tabs: RepositoryTabs
    @State private var hoveredTab: UUID?
    private let tabSpacing: CGFloat = 4
    private let minimumTabWidth: CGFloat = 148

    var body: some View {
        HStack(spacing: 4) {
            Picker("Repository View", selection: Binding(
                get: { tabs.selected.mode },
                set: { tabs.switchToMode($0) }
            )) {
                ForEach(RepositoryBrowseMode.allCases, id: \.self) { mode in
                    Text(mode.titleResource).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.trailing, 5)
            .accessibilityIdentifier("repositoryBrowseMode")

            tabStrip
            Button { tabs.add(mode: AppPreferences.initialRepositoryView()) } label: {
                Image(systemName: "plus")
                    .font(.callout.weight(.medium))
                    .frame(width: 28, height: 28)
                    .background(Color(nsColor: .controlBackgroundColor).opacity(0.75), in: Circle())
                    .overlay { Circle().strokeBorder(.quaternary, lineWidth: 1).allowsHitTesting(false) }
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("New Tab"))
            .accessibilityIdentifier("newRepositoryTab")
            .help(Text("New Tab"))
        }
        .padding(.horizontal, 9)
        .frame(height: Self.height)
        .background(.bar, ignoresSafeAreaEdges: [])
        .background(RepositoryTabShortcuts(tabs: tabs))
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Tabs"))
        .accessibilityIdentifier("repositoryTabBar")
    }

    private var tabStrip: some View {
        GeometryReader { geometry in
            let count = CGFloat(tabs.items.count)
            let width = (geometry.size.width - (count - 1) * tabSpacing) / count

            if width >= minimumTabWidth {
                HStack(spacing: tabSpacing) {
                    tabButtons(width: width)
                }
                .frame(maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: tabSpacing) {
                            tabButtons(width: minimumTabWidth)
                        }
                    }
                    .scrollIndicators(.never)
                    .onChange(of: tabs.selected.id, initial: true) { _, id in proxy.scrollTo(id) }
                }
            }
        }
    }

    private func tabButtons(width: CGFloat) -> some View {
        ForEach(tabs.items) { tab in
            tabButton(tab)
                .frame(width: width)
                .id(tab.id)
        }
    }

    private func tabButton(_ tab: RepositoryTab) -> some View {
        let isSelected = tab.id == tabs.selected.id
        let isHovered = hoveredTab == tab.id
        let title = tabs.title(for: tab)
        return ZStack(alignment: .leading) {
            Button { tabs.select(tab) } label: {
                Text(verbatim: title)
                    .italic(tab.isPreview)
                    .font(.callout.weight(isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, tabs.canClose ? 27 : 10)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .frame(height: 28)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityValue(tab.isPreview ? Text("Preview Tab") : Text(verbatim: ""))
            .accessibilityIdentifier("repositoryTab")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .help(Text(verbatim: tab.mode == .files ? tab.filePath ?? title : title))
            if tabs.canClose && (isSelected || isHovered) {
                Button { tabs.close(tab) } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 22)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .padding(.leading, 5)
                .accessibilityLabel(Text("Close Tab"))
                .help(Text("Close Tab"))
            }
        }
        .background {
            Capsule().fill(isSelected ? Color(nsColor: .controlBackgroundColor).opacity(0.85)
                           : Color.primary.opacity(isHovered ? 0.05 : 0))
        }
        .overlay {
            if isSelected {
                Capsule().strokeBorder(.quaternary, lineWidth: 1).allowsHitTesting(false)
            }
        }
        .onHover { hovering in
            if hovering { hoveredTab = tab.id }
            else if hoveredTab == tab.id { hoveredTab = nil }
        }
    }
}

/// Route repository tab shortcuts before AppKit handles window closing or focus traversal.
private struct RepositoryTabShortcuts: NSViewRepresentable {
    let tabs: RepositoryTabs

    func makeNSView(context: Context) -> MonitorView { MonitorView() }
    func updateNSView(_ view: MonitorView, context: Context) { view.tabs = tabs }
    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.stopMonitoring() }

    final class MonitorView: NSView {
        var tabs: RepositoryTabs?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window, (event.window ?? NSApp.keyWindow) === window,
                      window.attachedSheet == nil, tabs?.handleShortcut(event) == true else { return event }
                return nil
            }
        }

        func stopMonitoring() {
            guard let monitor else { return }
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}

private struct WorkspaceColumnConfiguration: NSViewRepresentable {
    var historyWidth: CGFloat
    var sidebarWidth: CGFloat

    func makeNSView(context: Context) -> WorkspaceColumnLayoutView {
        let view = WorkspaceColumnLayoutView()
        view.defaultWidth = historyWidth
        view.sidebarWidth = sidebarWidth
        return view
    }

    func updateNSView(_ view: WorkspaceColumnLayoutView, context: Context) {
        view.defaultWidth = historyWidth
        view.sidebarWidth = sidebarWidth
        view.lockSidebarWidth()
    }

    static func dismantleNSView(_ view: WorkspaceColumnLayoutView, coordinator: ()) {
        view.stopMonitoring()
    }
}

private final class WorkspaceColumnLayoutView: NSView {
    var defaultWidth: CGFloat = 400
    var sidebarWidth: CGFloat = 260
    private var eventMonitor: Any?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopMonitoring()
        guard window != nil else { return }
        lockSidebarWidth()
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, self.resetWidth(for: event) else { return event }
            return nil
        }
    }

    override func layout() {
        super.layout()
        lockSidebarWidth()
    }

    func lockSidebarWidth() {
        var child: NSView = self
        while let parent = child.superview {
            if let splitView = parent as? NSSplitView,
               let controller = splitView.delegate as? NSSplitViewController,
               let sidebar = controller.splitViewItems.first(where: { $0.behavior == .sidebar }) {
                if sidebar.minimumThickness != sidebarWidth {
                    sidebar.minimumThickness = sidebarWidth
                }
                if sidebar.maximumThickness != sidebarWidth {
                    sidebar.maximumThickness = sidebarWidth
                }
                sidebar.canCollapse = false
                clipToolbarDivider(in: splitView, column: child)
                return
            }
            child = parent
        }
    }

    private func clipToolbarDivider(in splitView: NSSplitView, column: NSView) {
        guard let window, splitView.isVertical,
              let index = splitView.arrangedSubviews.firstIndex(of: column),
              index < splitView.arrangedSubviews.count - 1 else { return }
        let dividerRect = NSRect(x: column.frame.maxX, y: splitView.bounds.minY,
                                 width: splitView.dividerThickness, height: splitView.bounds.height)
        // Full-height split dividers can draw behind the toolbar on macOS 26.
        for divider in splitView.subviews where !splitView.arrangedSubviews.contains(divider)
            && divider.frame.width <= splitView.dividerThickness + 4
            && divider.frame.intersects(dividerRect) {
            let contentRect = divider.convert(window.contentLayoutRect, from: nil).intersection(divider.bounds)
            divider.wantsLayer = true
            let mask = CAShapeLayer()
            mask.frame = divider.bounds
            mask.path = CGPath(rect: contentRect, transform: nil)
            divider.layer?.mask = mask
        }
    }

    func stopMonitoring() {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
    }

    private func resetWidth(for event: NSEvent) -> Bool {
        guard event.clickCount == 2, let window, event.window === window else { return false }
        var child: NSView = self
        while let parent = child.superview {
            if let splitView = parent as? NSSplitView, splitView.isVertical,
               let index = splitView.arrangedSubviews.firstIndex(of: child), index < splitView.arrangedSubviews.count - 1,
               !splitView.isSubviewCollapsed(child) {
                let divider = NSRect(x: child.frame.maxX, y: splitView.bounds.minY,
                                     width: splitView.dividerThickness, height: splitView.bounds.height)
                let location = splitView.convert(event.locationInWindow, from: nil)
                if divider.insetBy(dx: -3, dy: 0).contains(location) {
                    // The pane wrapper can extend under the sidebar; measure the visible column.
                    let position = convert(bounds, to: splitView).minX + defaultWidth
                    let minimum = splitView.minPossiblePositionOfDivider(at: index)
                    let maximum = splitView.maxPossiblePositionOfDivider(at: index)
                    splitView.setPosition(min(max(position, minimum), maximum), ofDividerAt: index)
                    return true
                }
            }
            child = parent
        }
        return false
    }
}

#Preview {
    WorkspaceScreen()
}
