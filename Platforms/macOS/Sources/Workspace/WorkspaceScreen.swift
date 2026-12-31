import AppKit
import FoldGitCore
import SwiftUI

struct WorkspaceScreen: View {
    private static let minSidebarWidth: CGFloat = 200
    private static let defaultSidebarWidth: CGFloat = 260
    private static let maxSidebarWidth: CGFloat = 420
    private static let historyColumnWidth: CGFloat = 400
    @AppStorage(PreferenceKey.folder.rawValue) var folders: Data?
    @AppStorage(PreferenceKey.sidebarWidth.rawValue) private var savedSidebarWidth = Double(defaultSidebarWidth)
    @State private var currentSidebarWidth: CGFloat = defaultSidebarWidth
    @Environment(\.appearsActive) private var appearsActive
    @State private var folderCache = DecodedPreference<[WorkspaceEntry]> { WorkspaceEntry.decodeList($0) }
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
    private var repositoryHeaderHeight: CGFloat { selectedTabs?.showsGitTabs == true ? RepositoryTabBarMetrics.height : 0 }
    @State private var error: Error?
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    @State private var expandAllFiles: UUID?
    @State private var collapseAllFiles: UUID?
    @State private var showCommandLog = false
    @State private var sidebarRequest: SidebarRequest?
    @State private var availabilityRefreshToken = UUID()
    @State private var commandLogSelection: UUID?
    @State private var showingQuickOpen = false
    @State private var openInNewTab = false
    @State private var showingRepoSearch = false
    @State private var showingCommandPalette = false
    @State private var showingReflog = false
    @AppStorage(PreferenceKey.sidebarDates.rawValue) private var sidebarDatesData = PreferenceDefaults.sidebarDates
    @State private var sidebarDatesCache = DecodedPreference { SidebarDates.decode($0 ?? Data()) }

    private var workspaceSplitView: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            let idealSidebarWidth = min(max(CGFloat(savedSidebarWidth), Self.minSidebarWidth), Self.maxSidebarWidth)
            ProjectSidebarView(folders: Binding(get: { decodedFolders }, set: persistFolders),
                               selection: Binding(get: { selectionFolderURL }, set: { selectRepository($0) }),
                               onError: { error = $0 }, request: $sidebarRequest,
                               availabilityRefreshToken: availabilityRefreshToken)
            .navigationSplitViewColumnWidth(min: Self.minSidebarWidth, ideal: idealSidebarWidth, max: Self.maxSidebarWidth)
            .onGeometryChange(for: CGFloat.self) { floor($0.size.width) } action: { width in
                guard width >= Self.minSidebarWidth && width <= Self.maxSidebarWidth else { return }
                currentSidebarWidth = width
                if abs(savedSidebarWidth - Double(width)) >= 1 { savedSidebarWidth = Double(width) }
            }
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
                    let isSavedRepository = decodedFolders.flatMap(\.repositories).contains { $0.identity == folder.identity }
                    RepositoryScreen(
                        folder: folder,
                        selectionLog: $tab.selectionLog,
                        subSelectionLogID: $tab.subSelectionLogID,
                        isRefresh: $tab.isRefresh,
                        tabs: tabs,
                        tab: tab,
                        quickOpen: { showingQuickOpen = true },
                        searchRepository: { showingRepoSearch = true },
                        onLocateRepository: isSavedRepository ? { sidebarRequest = SidebarRequest(kind: .locate(folder)) } : nil,
                        onRemoveRepository: isSavedRepository ? { sidebarRequest = SidebarRequest(kind: .remove(folder)) } : nil,
                        onAvailabilityChange: { availabilityRefreshToken = UUID() },
                        fileHistory: presentation.fileHistory,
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
            .background(WorkspaceColumnConfiguration(
                historyWidth: Self.historyColumnWidth,
                defaultSidebarWidth: Self.defaultSidebarWidth,
                minSidebarWidth: Self.minSidebarWidth,
                maxSidebarWidth: Self.maxSidebarWidth
            ))
            .navigationSplitViewColumnWidth(min: 320, ideal: Self.historyColumnWidth, max: 640)
        } detail: {
            Group {
                if let folder = selectionFolder, let tabs = selectedTabs {
                    repositoryDetail(folder, tabs: tabs, tab: tabs.selected, fileHistory: tabs.selectedPresentation.fileHistory)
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
            if let tabs = selectedTabs, tabs.showsGitTabs {
                RepositoryTabBar(newTab: newTab, tabs: tabs)
                    .padding(.horizontal, 9)
                    .background(.bar)
                    .overlay(alignment: .bottom) { Divider() }
                    .padding(.leading, columnVisibility == .all ? currentSidebarWidth : 0)
            }
        }
        .background {
            if let tabs = selectedTabs {
                RepositoryTabShortcuts(tabs: tabs, newTab: newTab)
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
            currentSidebarWidth = min(max(CGFloat(savedSidebarWidth), Self.minSidebarWidth), Self.maxSidebarWidth)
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
        .environment(\.openCommitInHistory, openCommitInHistory)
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
        .sheet(isPresented: $showingQuickOpen, onDismiss: { openInNewTab = false }) {
            if let folder = selectionFolder {
                QuickOpenSheet(directory: folder.url) { path, line in
                    _ = openWorkspaceFile?(path, line: line)
                }
            }
        }
        .sheet(isPresented: $showingRepoSearch) {
            if let folder = selectionFolder {
                RepositorySearchSheet(directory: folder.url) { path, line in
                    _ = openWorkspaceFile?(path, line: line)
                }
            }
        }
        .sheet(isPresented: $showingCommandPalette) {
            CommandPaletteSheet(commands: paletteCommands)
        }
        .sheet(isPresented: $showingReflog) {
            if let folder = selectionFolder {
                ReflogSheet(directory: folder.url) {
                    selectedTabs?.selected.isRefresh = true
                }
            }
        }
    }

    private var paletteCommands: [PaletteCommand] {
        var commands: [PaletteCommand] = [
            PaletteCommand(id: "toggleSidebar", title: String(localized: "Sidebar"),
                           shortcut: MenuCommand.toggleSidebar.shortcut?.symbols, systemImage: "sidebar.left") {
                toggleSidebar()
            },
            PaletteCommand(id: "settings", title: String(localized: "Settings"),
                           shortcut: "⌘,", systemImage: "gearshape") {
                SettingsWindowController.show()
            },
        ]
        if let tabs = selectedTabs {
            let isAvailable = tabs.selectedPresentation.session.unavailableReason == nil
            if isAvailable {
                commands.append(contentsOf: [
                    PaletteCommand(id: "quickOpen", title: String(localized: "Quick Open File"),
                                   shortcut: MenuCommand.quickOpenFile.shortcut?.symbols, systemImage: "doc.text.magnifyingglass") {
                        showingQuickOpen = true
                    },
                    PaletteCommand(id: "repoSearch", title: String(localized: "Search in Repository"),
                                   shortcut: MenuCommand.searchRepositoryContent.shortcut?.symbols, systemImage: "magnifyingglass") {
                        showingRepoSearch = true
                    },
                ])
            }
            commands.append(contentsOf: [
                PaletteCommand(id: "commitView", title: RepositoryBrowseMode.commits.title,
                               shortcut: MenuCommand.commitView.shortcut?.symbols, icon: RepositoryBrowseMode.commits.icon) {
                    tabs.switchToMode(.commits)
                },
                PaletteCommand(id: "sourceView", title: RepositoryBrowseMode.files.title,
                               shortcut: MenuCommand.directoryView.shortcut?.symbols, icon: RepositoryBrowseMode.files.icon) {
                    tabs.switchToMode(.files)
                },
                PaletteCommand(id: "newTab", title: String(localized: "New Tab"),
                               shortcut: MenuCommand.newTab.shortcut?.symbols, systemImage: "plus.square.on.square") {
                    newTab()
                },
                PaletteCommand(id: "refresh", title: String(localized: "Refresh"),
                               shortcut: MenuCommand.refresh.shortcut?.symbols, systemImage: "arrow.clockwise") {
                    tabs.selected.isRefresh = true
                },
            ])
            if isAvailable {
                commands.append(PaletteCommand(id: "reflog", title: String(localized: "Reflog Recovery"),
                                               systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90") {
                    showingReflog = true
                })
            }
            commands.append(PaletteCommand(id: "log", title: String(localized: "Log"),
                                           systemImage: "terminal") {
                showCommandLog.toggle()
            })
        }
        return commands
    }

    private func newTab() {
        guard let tabs = selectedTabs else { return }
        if tabs.selected.mode == .files {
            openInNewTab = true
            showingQuickOpen = true
        } else {
            tabs.add(mode: .commits)
        }
    }

    @ViewBuilder private func repositoryDetail(_ folder: WorkspaceEntry, tabs: RepositoryTabs, tab: RepositoryTab, fileHistory: FileHistoryStore) -> some View {
        @Bindable var tab = tab
        if tabs.selectedPresentation.session.unavailableReason != nil {
            Color.clear
        } else if tab.mode == .files {
            FileHistoryDetailView(store: fileHistory, tabs: tabs, newTab: newTab, readingPosition: tab.readingPosition)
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
                let history = tab.session.history
                if history.isLoadingWorkingTree || (history.totalCommitsCount == nil && history.error == nil && tab.session.error == nil) {
                    // Avoid asking for a selection while the first one is being resolved.
                    Label(folder.url.lastPathComponent, systemImage: "folder")
                        .foregroundStyle(.secondary)
                } else {
                    ContentUnavailableView {
                        Label("Select a Commit", systemImage: "point.3.connected.trianglepath.dotted")
                    } description: {
                        Text("Choose a commit or the working changes in the history list to see its details.")
                    }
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
        if url != nil && url == selectionFolderURL {
            selectedTabs?.selected.isRefresh = true
        }
        selectionFolderURL = url
    }

    private func rememberActiveRepository() {
        guard restoreSession else { return }
        sceneRepositoryPath = selectionFolderURL?.path ?? ""
        if appearsActive, let selectionFolderURL { lastRepositoryPath = selectionFolderURL.path }
    }

    private var openWorkspaceFile: OpenWorkspaceFileAction? {
        guard let folder = selectionFolder, let tabs = selectedTabs else { return nil }
        return OpenWorkspaceFileAction(directory: folder.url) { path, line, intent in
            switch intent {
            case .preview: tabs.previewFile(path)
            case .keepOpen: tabs.openFile(path, in: folder.url, using: openInNewTab ? .newTab : sourceFileOpening)
            }
            if let line {
                tabs.selected.blame.returnToWorkingTree()
                let history = tabs.selectedPresentation.fileHistory
                history.pendingLineJump = FileLineJumpRequest(path: path, line: max(1, line))
                history.selectDetailMode(.content)
            }
        }
    }

    private var openCommitInHistory: OpenCommitInHistoryAction? {
        guard let tabs = selectedTabs else { return nil }
        return OpenCommitInHistoryAction { hash in
            guard !hash.isEmpty else { return }
            tabs.navigateToGit(.commit(hash))
        }
    }

    private var menuContext: WorkspaceMenuContext {
        var actions = MenuActions()
        actions[.toggleSidebar] = toggleSidebar
        if let tabs = selectedTabs {
            actions[.commitView] = { tabs.switchToMode(.commits) }
            actions[.directoryView] = { tabs.switchToMode(.files) }
            actions[.newTab] = newTab
            if tabs.canClose { actions[.closeTab] = { tabs.closeSelected() } }
            if tabs.visibleTabs.count > 1 {
                actions[.previousTab] = { tabs.move(by: -1) }
                actions[.nextTab] = { tabs.move(by: 1) }
            }
            actions[.toggleCommandLog] = { showCommandLog.toggle() }
            if tabs.selectedPresentation.session.unavailableReason == nil {
                actions[.expandAll] = { expandAllFiles = UUID() }
                actions[.collapseAll] = { collapseAllFiles = UUID() }
                actions[.quickOpenFile] = { showingQuickOpen = true }
                actions[.searchRepositoryContent] = { showingRepoSearch = true }
                actions[.showReflog] = { showingReflog = true }
            }
            actions[.commandPalette] = { showingCommandPalette = true }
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
            try self.folders = WorkspaceEntry.encodeList(folders)
            AutoFetchScheduler.shared.reload()
        } catch {
            self.error = error
        }
    }
}

#Preview {
    WorkspaceScreen()
}
