import AppKit
import FoldGitCore
import Foundation
import SwiftUI

struct ActivationRefreshGate {
    private(set) var skipNextActivation = false

    mutating func handlePresentationDismissed(appearsActive: Bool) {
        if !appearsActive {
            skipNextActivation = true
        }
    }

    mutating func handleActiveChange(_ active: Bool, readyForNavigation: Bool, isModalPresented: Bool) -> Bool {
        if active {
            if skipNextActivation {
                skipNextActivation = false
                return false
            }
            return readyForNavigation && !isModalPresented
        }
        if isModalPresented {
            skipNextActivation = true
        }
        return false
    }
}

struct RepositoryScreen: View {
    private struct SourceViewTaskID: Equatable {
        let mode: RepositoryBrowseMode
        let unavailable: Bool
    }

    @Environment(WorktreeStore.self) private var worktrees
    @Environment(\.openWorktree) private var openWorktree
    @Environment(\.worktreeVisibility) private var worktreeVisibility
    @Environment(\.toggleCommandLog) private var toggleCommandLog
    @Environment(\.appearsActive) private var appearsActive
    var folder: WorkspaceEntry
    @Binding var selectionLog: Log?
    @Binding var subSelectionLogID: String?
    @Binding var isRefresh: Bool
    let tabs: RepositoryTabs
    let tab: RepositoryTab
    var quickOpen: () -> Void = {}
    var searchRepository: () -> Void = {}
    var onLocateRepository: (() -> Void)? = nil
    var onRemoveRepository: (() -> Void)? = nil
    var onAvailabilityChange: (() -> Void)? = nil
    private var browseMode: RepositoryBrowseMode { tab.mode }
    private var openedFilePath: String? { tab.filePath }
    @State private var readyForNavigation = false
    var fileHistory: FileHistoryStore
    var onBranchChange: (Branch) -> Void = { _ in }
    /// Owned by the repository tab, so its loaded history survives switching tabs.
    let session: RepositorySession
    private var logStore: HistoryStore { session.history }
    private var syncState: RemoteSyncState { session.remote }
    private var isLoading: Bool { runningOperation != nil }
    @State private var isFetching = false
    @State private var error: Error?
    @State private var backgroundError: OperationFailure?
    @State private var dismissedBackgroundErrorReason: String?
    @State private var isRefreshingModels = false
    @State private var activationRefreshGate = ActivationRefreshGate()
    @State private var showing = RepositoryPresentation()
    private var isUnavailable: Bool { session.unavailableReason != nil }
    private var isModalPresented: Bool { error != nil || showing.isPresented || Self.isModalOrChildWindowActive() }
    private var branch: Branch? { session.branch }
    @State private var selectionLogID: String?
    @State private var searchText = ""
    @State private var searchFocusRequest = UUID()
    @AppStorage(PreferenceKey.showCommitGraph.rawValue) private var showGraph = true
    @CommitOperationsSetting private var disableCommitOperations
    private enum Operation {
        case branch, stash, commit, pull, push
    }
    @State private var runningOperation: Operation?
    /// Shared by the toolbar's Open in menu and the menu bar so applications are discovered once per repository.
    @State private var menuApplications = OpenInStore()
    private static let terminalURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal")

    private static func isModalOrChildWindowActive() -> Bool {
        guard NSApp.isActive else { return false }
        if NSApp.modalWindow != nil || NSApp.mainWindow?.attachedSheet != nil { return true }
        guard let key = NSApp.keyWindow else { return false }
        return key.sheetParent != nil || key.parent != nil || key is NSPanel
    }

    private func preloadSourceFiles() async {
        guard !isUnavailable, browseMode == .commits, logStore.snapshot != nil else { return }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled, browseMode == .commits else { return }
        let index = RepositoryFileIndex.shared
        if await index.preview(in: folder.url) == nil {
            _ = try? await index.read(in: folder.url)
        }
    }

    private var taskContent: some View {
        repositoryContent
        .focusedSceneValue(\.repositoryMenu, menuContext)
        .onAppear {
            selectionLogID = selectionLog?.id
            searchText = logStore.searchText
        }
        .onDisappear { logStore.cancelSearch(); fileHistory.deactivate() }
        .onChange(of: branch) { _, branch in if let branch { onBranchChange(branch) } }
        .task(id: readyForNavigation ? tab.navigation : nil) {
            guard readyForNavigation, let target = tab.navigation else { return }
            await navigate(to: target)
            if !Task.isCancelled, tab.navigation == target { tab.navigation = nil }
        }
        .onChange(of: error != nil) { wasPresented, isPresented in
            if wasPresented && !isPresented {
                activationRefreshGate.handlePresentationDismissed(appearsActive: appearsActive)
            }
        }
        .onChange(of: showing.isPresented) { wasPresented, presented in
            if presented {
                fileHistory.suspendQueries()
            } else {
                if wasPresented {
                    activationRefreshGate.handlePresentationDismissed(appearsActive: appearsActive)
                }
                if !isUnavailable {
                    fileHistory.refresh()
                }
            }
        }
        .task {
            let firstLoad = branch == nil
            if firstLoad, RepositoryLocation.availability(at: folder.url) == .available {
                do { try await GitSquash.recover(in: folder.url) }
                catch {
                    if !session.recordUnavailableIfNeeded(in: folder.url, error: error) {
                        self.error = error
                    }
                }
            }
            if browseMode == .commits { logStore.scroll(to: selectionLog?.id) }
            await refreshModels(fetchRemote: firstLoad)
            readyForNavigation = true
        }
        .task(id: logStore.snapshot != nil, priority: .utility) {
            await preloadSourceFiles()
        }
        .task(id: SourceViewTaskID(mode: browseMode, unavailable: isUnavailable)) {
            guard browseMode == .files else { return }
            guard !isUnavailable, RepositoryLocation.availability(at: folder.url) == .available else {
                fileHistory.deactivate()
                return
            }
            fileHistory.activate(in: folder.url)
            if let openedFilePath, fileHistory.selectedPath != openedFilePath {
                fileHistory.openFile(openedFilePath)
            } else if openedFilePath == nil {
                fileHistory.selectFile(nil)
            }
            for await change in RepositoryChangeMonitor.sourceChanges(in: folder.url.path) {
                guard !Task.isCancelled else { return }
                switch change {
                case .content: fileHistory.content.refresh()
                case .listing: fileHistory.refresh()
                }
            }
        }
    }

    private var observedContent: some View {
        taskContent
        .onChange(of: openedFilePath) { _, path in
            guard browseMode == .files, fileHistory.isActive, fileHistory.selectedPath != path else { return }
            if let path { fileHistory.openFile(path) }
            else { fileHistory.selectFile(nil) }
        }
        .loadsApplications(menuApplications, for: folder.url)
        .onChange(of: logStore.graphRevision) { syncHistorySelection() }
        .onChange(of: logStore.isSearching) { syncHistorySelection() }
        .onChange(of: logStore.isLoadingWorkingTree) { _, loading in
            if !loading { syncHistorySelection() }
        }
        .onChange(of: logStore.error?.localizedDescription) { _, _ in
            if let error = logStore.error {
                if session.recordUnavailableIfNeeded(in: folder.url, error: error) {
                    logStore.error = nil
                } else if !isRefreshingModels {
                    self.error = OperationFailure("Commit History", error)
                }
            }
        }
        .onChange(of: fileHistory.error?.localizedDescription) { _, _ in
            if let fileError = fileHistory.error,
               session.recordUnavailableIfNeeded(in: folder.url, error: fileError) {
                fileHistory.error = nil
                fileHistory.deactivate()
            }
        }
        .onChange(of: fileHistory.backgroundError?.localizedDescription) { _, _ in
            if let fileError = fileHistory.backgroundError,
               session.recordUnavailableIfNeeded(in: folder.url, error: fileError) {
                fileHistory.backgroundError = nil
                fileHistory.deactivate()
            }
        }
        .onChange(of: session.unavailableReason) { _, reason in
            if reason != nil {
                error = nil
                backgroundError = nil
                dismissedBackgroundErrorReason = nil
                fileHistory.deactivate()
                syncHistorySelection()
            }
            onAvailabilityChange?()
        }
        .onChange(of: selectionLogID, {
            selectionLog = logStore.log(for: selectionLogID)
        })
        .onChange(of: selectionLog, {
            if selectionLog == nil {
                selectionLogID = nil
                subSelectionLogID = nil
            }
        })
        .onChange(of: isRefresh, { oldValue, newValue in
            if newValue {
                Task {
                    await refreshModels(presentError: true)
                    isRefresh = false
                }
            }
        })
        .onReceive(NotificationCenter.default.publisher(for: .repositoryMergeDidChange)) { _ in
            Task { await refreshModels() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .settingsDidRestoreDefaults)) { _ in
            Task { await logStore.reloadSavedScope() }
        }
    }

    private var presentedContent: some View {
        observedContent
        .sheet(isPresented: $showing.mergeResolution, onDismiss: {
            Task { await refreshModels() }
        }) { MergeResolutionSheet(directory: folder.url) }
        .sheet(isPresented: $showing.squashCommits) {
            SquashCommitSheet(directory: folder.url, hashes: logStore.selectedHashes) { hash in
                Task {
                    await refreshModels()
                    logStore.selectedHashes = [hash]
                    subSelectionLogID = nil
                    selectionLogID = hash
                    logStore.scroll(to: hash)
                }
            }
        }
        .onChange(of: disableCommitOperations) { _, disabled in
            if disabled {
                showing.amendCommitAt = nil; showing.mergeBranch = false; showing.mergeResolution = false
                if showing.commitOperation?.requiresCommitOperations == true { showing.commitOperation = nil }
            }
        }
        .sheet(isPresented: $showing.mergeBranch) {
            MergeBranchMenuSheet(directory: folder.url, currentBranch: branch?.name) { selected in
                showing.mergeBranch = false
                mergeBranch(selected)
            }
        }
        .confirmationDialog(commitOperationTitle, isPresented: Binding(
            get: { showing.commitOperation != nil }, set: { if !$0 { showing.commitOperation = nil } }
        ), titleVisibility: .visible, presenting: showing.commitOperation) { request in
            commitOperationActions(request)
        } message: { request in
            commitOperationMessage(request)
        }
        .confirmationDialog("Check Out Remote Branch", isPresented: Binding(
            get: { showing.remoteCheckout != nil }, set: { if !$0 { showing.remoteCheckout = nil } }
        ), titleVisibility: .visible, presenting: showing.remoteCheckout) { remote in
            Button("Create Local Tracking Branch") { checkoutTracking(remote) }
                .keyboardShortcut(.defaultAction)
            Button("Check Out Detached") {
                runMenuOperation("Checkout", button: .branch) {
                    try await GitRuntime.run(GitSwitch(directory: folder.url, branchName: remote.name, detach: true))
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { remote in
            Text("Create a local branch that tracks \"\(remote.name)\", or check out its commit without a branch.")
        }
        .confirmationDialog("Push and Set Upstream?", isPresented: Binding(
            get: { showing.upstreamPush != nil }, set: { if !$0 { showing.upstreamPush = nil } }
        ), titleVisibility: .visible, presenting: showing.upstreamPush) { tracking in
            Button("Push") { performPush(tracking) }
                .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) {}
        } message: { tracking in
            Text("Push local branch to “\(tracking.remote)/\(tracking.remoteBranch)” and set it as the upstream branch.")
        }
        .errorSheet($error, operation: "Load Repository")
        .sheet(item: $showing.createNewBranchFrom, content: { _ in
            CreateNewBranchSheet(folder: folder, showingCreateNewBranchFrom: $showing.createNewBranchFrom) {
                Task {
                    await refreshModels()
                }
            }
        })
        .sheet(item: $showing.renameBranch, onDismiss: {
            Task {
                await refreshModels()
            }
        }, content: { _ in
            RenameBranchSheet(folder: folder, showingRenameBranch: $showing.renameBranch)
        })
        .sheet(item: $showing.createNewTagAt, content: { _ in
            CreateNewTagSheet(folder: folder, showingCreateNewTagAt: $showing.createNewTagAt) {
                Task {
                    await refreshModels()
                }
            }
        })
        .sheet(item: $showing.amendCommitAt, content: { _ in
            AmendCommitSheet(folder: folder, showingAmendCommitAt: $showing.amendCommitAt) {
                Task {
                    await refreshModels()
                }
            }
        })
        .sheet(isPresented: $showing.stashChanged, content: {
            StashChangedView(folder: folder, showingStashChanged: $showing.stashChanged)
        })
        .sheet(isPresented: $showing.compareRevisions) {
            CompareRevisionsView(folder: folder)
        }
    }

    var body: some View {
        presentedContent
        .navigationTitle(branch?.name ?? folder.displayName)
        .toolbar(removing: .title)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                branchesButton()
                    .disabled(runningOperation == .branch || isUnavailable)
            }
            ToolbarItem(id: RepositoryBrowseMode.commits.toolbarIdentifier, placement: .primaryAction) {
                BrowseModeToolbarButton(mode: .commits, isSelected: tabs.selected.mode == .commits) {
                    tabs.switchToMode(.commits)
                }
            }
            ToolbarItem(id: RepositoryBrowseMode.files.toolbarIdentifier, placement: .primaryAction) {
                BrowseModeToolbarButton(mode: .files, isSelected: tabs.selected.mode == .files) {
                    tabs.switchToMode(.files)
                }
            }
            if browseMode == .commits {
                ToolbarSpacer(.fixed, placement: .primaryAction)
                syncTools
                gitTools
            } else {
                ToolbarSpacer(.flexible, placement: .primaryAction)
                ToolbarItem(id: "quickOpenFile", placement: .primaryAction) {
                    Button("Quick Open File", systemImage: "doc.text.magnifyingglass", action: quickOpen)
                        .help("Quick Open File")
                        .disabled(isUnavailable)
                }
                ToolbarItem(id: "searchRepository", placement: .primaryAction) {
                    Button("Search in Repository", systemImage: "magnifyingglass", action: searchRepository)
                        .help("Search in Repository")
                        .disabled(isUnavailable)
                }
            }
            ToolbarItem(placement: .primaryAction) {
                OpenInMenu(directory: folder.url, store: menuApplications, onError: { error = $0 })
                    .disabled(isUnavailable)
            }
            if browseMode == .commits {
                ToolbarSpacer(.flexible, placement: .primaryAction)
                ToolbarItem(id: "commandLog", placement: .primaryAction) {
                    Button { toggleCommandLog() } label: {
                        Label("Log", systemImage: "terminal")
                    }
                    .help("Log")
                    .accessibilityIdentifier("toggleCommandLog")
                }
            } else {
                ToolbarItem(id: "sourceMore", placement: .primaryAction) {
                    Menu("More", systemImage: "ellipsis") {
                        Button("Refresh", systemImage: "arrow.clockwise") { Task { await refreshModels(presentError: true) } }
                        Button("Log", systemImage: "terminal") { toggleCommandLog() }
                    }
                    .help("More")
                }
            }
        }
        .onChange(of: showing.stashChanged) { _, new in
            if !new {
                Task {
                    await refreshModels()
                }
            }
        }
        .onChange(of: appearsActive) { _, active in
            guard activationRefreshGate.handleActiveChange(active, readyForNavigation: readyForNavigation,
                                                             isModalPresented: isModalPresented) else { return }
            Task {
                await refreshModels()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .projectAutoFetchDidFinish)) { notification in
            guard let event = notification.object as? AutoFetchEvent,
                  AutoFetchScheduler.key(for: event.directory) == AutoFetchScheduler.key(for: folder.url) else { return }
            syncState.syncError = event.error
            if event.error == nil {
                Task { await refreshModels() }
            }
        }
    }

    @ToolbarContentBuilder private var syncTools: some ToolbarContent {
        if syncState.syncError != nil {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    if let reason = syncState.syncError {
                        error = OperationFailure("Synchronize Repository", GenericError(errorDescription: reason))
                    }
                } label: {
                    Label {
                        Text("Sync Error")
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Color(nsColor: .systemOrange))
                    }
                }
                .help("Sync Error")
                .accessibilityLabel(Text("Sync Error"))
                .accessibilityHint(Text("Shows why the last synchronization failed."))
            }
        }
        ToolbarItem(placement: .primaryAction) {
            fetchButton()
                .disabled(isLoading || isUnavailable)
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(id: "repositoryPull", placement: .primaryAction) {
            pullButton()
                .disabled(isFetching || isLoading || isUnavailable)
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(id: "repositoryPush", placement: .primaryAction) {
            pushButton()
                .disabled(isFetching || isLoading || isUnavailable)
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
    }

    @ToolbarContentBuilder private var gitTools: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            addBranchButton()
                .disabled(isLoading || isUnavailable)
        }
        ToolbarItem(placement: .primaryAction) {
            tagButton()
                .disabled(isUnavailable)
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction) {
            stashButton()
                .disabled(runningOperation == .stash || isUnavailable)
        }
        ToolbarItem(placement: .primaryAction) {
            compareButton()
                .disabled(isUnavailable)
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
    }

    private var repositoryContent: some View {
        VStack(spacing: 0) {
            // Shares the toolbar edge with the detail column, whose scroll view draws its line there.
            Divider()
            if let failure = backgroundError, !isUnavailable {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: failure.operation)
                            .font(.callout.weight(.medium))
                        Text(verbatim: failure.reason)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    .help(failure.reason)
                    Spacer(minLength: 0)
                    Button("Try Again") {
                        Task { await refreshModels(presentError: true) }
                    }
                    .controlSize(.small)
                    Button {
                        dismissedBackgroundErrorReason = failure.reason
                        backgroundError = nil
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                    .help("Close")
                    .accessibilityLabel(Text("Close"))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.bar)
                Divider()
            }
            if let unavailable = session.unavailableReason {
                unavailableView(for: unavailable)
            } else if browseMode == .files {
                RepositoryFileTreeView(store: fileHistory)
            } else {
                HStack(spacing: 8) {
                    NativeSearchField(text: $searchText, placeholder: String(localized: "Search Commits"),
                                      accessibilityIdentifier: "commitSearchField", focusRequest: searchFocusRequest) { text, composing in
                        logStore.search(text, isComposing: composing)
                    }
                    .frame(height: 26)
                    Menu {
                        Picker("History Scope", selection: Binding(get: { logStore.scope }, set: { scope in
                            Task { await logStore.setScope(scope) }
                        })) {
                            Text("Current Branch").tag(HistoryScope.currentBranch)
                            Text("All Commits").tag(HistoryScope.allCommits)
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Text(logStore.scope == .currentBranch ? String(localized: "Current Branch") : String(localized: "All Commits"))
                    }
                    .fixedSize()
                    .accessibilityIdentifier("historyScopeMenu")
                    .help("History Scope")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.bar)
                if let tracking = syncState.tracking, tracking.behind > 0 {
                    HStack(spacing: 8) {
                        Text("Behind by \(tracking.behind) commits")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        if logStore.isRevealingIncoming { ProgressView().controlSize(.small) }
                        Button("Show") {
                            searchText = ""
                            Task {
                                if let target = await logStore.revealIncoming() {
                                    subSelectionLogID = nil
                                    selectionLogID = target
                                }
                            }
                        }
                        .help("View Incoming Commits")
                        .disabled(logStore.isRevealingIncoming)
                        .accessibilityIdentifier("viewIncomingCommitsButton")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.bar)
                }
                if showGraph {
                    CommitGraphView(
                        logStore: session.history,
                        selectionLogID: $selectionLogID,
                        subSelectionLogID: $subSelectionLogID,
                        showing: $showing,
                        isRefresh: $isRefresh
                    )
                } else {
                    CommitLogView(
                        logStore: session.history,
                        selectionLogID: $selectionLogID,
                        subSelectionLogID: $subSelectionLogID,
                        showing: $showing,
                        isRefresh: $isRefresh,
                        error: $error
                    )
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if session.mergeState?.isMerging == true {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Merge in Progress", systemImage: "arrow.trianglehead.merge").font(.callout.weight(.medium))
                    if !disableCommitOperations { Button("Resolve Merge") { showing.mergeResolution = true } }
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.bar)
            }
        }
        .scrollEdgeEffectStyle(.hard, for: .vertical)
        .safeAreaBar(edge: .bottom, spacing: 0) {
            if !isUnavailable && browseMode == .commits {
                HStack(spacing: 0) {
                    Spacer()
                    countText()
                        .font(.callout)
                    Spacer()
                }
                .overlay(alignment: .leading) {
                    if logStore.isSearching || logStore.isLoadingMore {
                        DelayedProgressView().padding(.leading, 12)
                    }
                }
                .overlay(alignment: .trailing, content: {
                    Toggle(isOn: $showGraph) {
                        Label("Commit Graph", systemImage: "arrow.trianglehead.branch")
                            .labelStyle(.iconOnly)
                            .font(.system(size: 14, weight: .medium))
                            .frame(width: 20, height: 20)
                    }
                    .toggleStyle(.button)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .padding(.horizontal)
                    .help("Commit Graph")
                    .accessibilityLabel(Text("Commit Graph"))
                })
                .frame(height: 40)
            }
        }
        .overlay {
            if !isUnavailable {
                if browseMode == .commits && logStore.commits.isEmpty && logStore.totalCommitsCount == nil
                    && logStore.error == nil && session.error == nil && !logStore.isSearching && logStore.notCommitted?.isEmpty != false {
                    DelayedProgressView()
                } else if browseMode == .commits && logStore.commits.isEmpty && !logStore.searchText.isEmpty && !logStore.isSearching {
                    Text("No Results").foregroundStyle(.secondary)
                } else if browseMode == .commits && logStore.searchText.isEmpty && !logStore.isSearching
                            && logStore.totalCommitsCount == 0 && logStore.error == nil {
                    // Never covers the working tree row's clicks, which stay available before the first commit.
                    ContentUnavailableView {
                        Label("No Commits Yet", systemImage: "clock.arrow.circlepath")
                    } description: {
                        Text("Commits appear here after the first commit is made.")
                    }
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("noCommitsYet")
                }
            }
        }
    }

    private func unavailableTitle(for reason: RepositoryAvailability) -> LocalizedStringKey {
        switch reason {
        case .notAGitRepository: "Not a Git Repository"
        case .directoryMissing, .available: "Repository Not Found"
        }
    }

    private func unavailableMessage(for reason: RepositoryAvailability) -> LocalizedStringKey {
        switch reason {
        case .notAGitRepository: "This folder is no longer a Git repository. It may have been moved or its Git metadata was removed."
        case .directoryMissing, .available: "The folder could not be found at this path. It may have been moved, renamed, or deleted."
        }
    }

    private func unavailableView(for reason: RepositoryAvailability) -> some View {
        ContentUnavailableView {
            Label {
                Text(unavailableTitle(for: reason))
            } icon: {
                Image(systemName: "folder.badge.questionmark")
            }
        } description: {
            VStack(spacing: 8) {
                Text(unavailableMessage(for: reason))
                Text(verbatim: folder.url.path)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
            }
        } actions: {
            VStack(spacing: 8) {
                if let onLocateRepository {
                    Button("Locate Repository", action: onLocateRepository)
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("locateMissingRepositoryButton")
                }
                HStack(spacing: 8) {
                    Button("Try Again") {
                        Task { await refreshModels(presentError: true) }
                    }
                    .accessibilityIdentifier("retryMissingRepositoryButton")
                    if let onRemoveRepository {
                        Button("Remove from Sidebar", role: .destructive, action: onRemoveRepository)
                            .accessibilityIdentifier("removeMissingRepositoryButton")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func syncHistorySelection() {
        guard !logStore.isSearching else { return }
        let logs = logStore.logs()
        // Only write a change, since every graph row observes the selection.
        let visible = logStore.selectedHashes.filter { logStore.log(for: $0) != nil }
        if visible != logStore.selectedHashes { logStore.selectedHashes = visible }
        if let subSelectionLogID, logStore.log(for: subSelectionLogID) == nil {
            self.subSelectionLogID = nil
        }
        guard !logStore.isLoadingWorkingTree, logStore.log(for: selectionLogID) == nil else { return }
        subSelectionLogID = nil
        selectionLogID = logs.first?.id
        selectionLog = logs.first
    }

    private var menuContext: RepositoryMenuContext {
        var actions = MenuActions()
        if isUnavailable {
            if !isLoading && !isFetching && !showing.isPresented {
                actions[.refresh] = { Task { await refreshModels(presentError: true) } }
            }
            return RepositoryMenuContext(actions: actions, directory: folder.url, historyScope: logStore.scope,
                setHistoryScope: { _ in }, applications: [], openApplication: { _ in }, isOpeningApplication: false)
        }
        // Keep read-only navigation, search, and inspection available during fetch, pull, and push.
        if !showing.isPresented {
            actions[.searchCommits] = { tabs.navigateToGit(.search) }
            actions[.showBranches] = { showing.branches = true }
            actions[.showTags] = { showing.tags = true }
            actions[.showStashes] = { showing.stashChanged = true }
            actions[.compare] = { showing.compareRevisions = true }
            actions[.showChanges] = { tabs.navigateToGit(.workingTree) }
            if browseMode == .files || logStore.snapshot?.headHash != nil {
                actions[.revealHead] = { tabs.navigateToGit(.head) }
            }
            if let terminal = Self.terminalURL {
                actions[.openTerminal] = {
                    Task {
                        do {
                            _ = try await NSWorkspace.shared.open([folder.url], withApplicationAt: terminal,
                                                                 configuration: NSWorkspace.OpenConfiguration())
                        } catch { self.error = OperationFailure("Open Terminal", error) }
                    }
                }
            }
            if let target = selectedCommit {
                actions[.copyCommitHash] = {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(target.hash, forType: .string)
                }
            }
        }
        if !isLoading && !isFetching && !showing.isPresented {
            actions[.refresh] = { Task { await refreshModels(presentError: true) } }
            actions[.fetch] = fetchChanges
            actions[.newBranch] = { showing.createNewBranchFrom = branch ?? Branch(name: "HEAD", isCurrent: true) }
            if let branch, !branch.isDetached {
                actions[.renameBranch] = { showing.renameBranch = branch }
                if !disableCommitOperations { actions[.mergeBranch] = { showing.mergeBranch = true } }
                actions[.push] = pushChanges
                if syncState.tracking?.upstream != nil { actions[.pull] = pullChanges }
            }
            if logStore.notCommitted?.isEmpty == false {
                actions[.stash] = { runMenuOperation("Stash All Changes", button: .stash) { try await GitRuntime.run(GitStash(directory: folder.url)) } }
            }
            if let target = selectedCommit {
                actions[.newTag] = { showing.createNewTagAt = target }
                actions[.checkoutCommit] = { showing.commitOperation = .checkout(target) }
                if !disableCommitOperations { actions[.revertCommit] = { showing.commitOperation = .revert(target) } }
            } else if let head = logStore.commits.first(where: { $0.hash == logStore.snapshot?.headHash }) {
                actions[.newTag] = { showing.createNewTagAt = head }
            }
            // Amending always rewrites HEAD, whichever commit is selected, as long as nothing is staged.
            if !disableCommitOperations, logStore.notCommitted?.status.hasStagedChanges != true,
               let head = logStore.commits.first(where: { $0.hash == logStore.snapshot?.headHash }) {
                actions[.amendCommit] = { showing.amendCommitAt = head }
            }
        }
        if !disableCommitOperations, logStore.squashSelectionError == nil, !showing.isPresented, !isLoading {
            actions[.squashCommits] = { showing.squashCommits = true }
        }
        return RepositoryMenuContext(actions: actions, directory: folder.url, historyScope: logStore.scope,
            setHistoryScope: { scope in Task { await logStore.setScope(scope) } },
            applications: menuApplications.pinned + menuApplications.suggested + menuApplications.others,
            openApplication: { application in openMenuApplication(application) },
            isOpeningApplication: menuApplications.isOpening)
    }

    private func openMenuApplication(_ application: OpenInApplication) {
        Task {
            do {
                try await menuApplications.open(application, directory: folder.url)
            } catch { self.error = OperationFailure("Open in", error) }
        }
    }

    private var selectedCommit: Commit? {
        guard browseMode == .commits, subSelectionLogID == nil, case let .committed(commit) = selectionLog else { return nil }
        return commit
    }

    private func beginOperation(_ operation: Operation) {
        fileHistory.suspendQueries()
        runningOperation = operation
    }

    private func endOperation() {
        runningOperation = nil
    }

    private func runMenuOperation(_ name: LocalizedStringResource, button: Operation = .commit,
                                  _ operation: @escaping @MainActor () async throws -> Void) {
        guard !isLoading, !isFetching else { return }
        beginOperation(button)
        Task {
            defer { endOperation() }
            do { try await operation() } catch { self.error = OperationFailure(name, error) }
            await refreshModels()
        }
    }

    private var commitOperationTitle: Text {
        switch showing.commitOperation {
        case .checkout: Text("Checkout Selected Commit")
        case .revert: Text("Revert Selected Commit")
        case .cherryPick: Text("Cherry-Pick Commit")
        case .reset(_, .hard): Text("Reset and Discard All Changes?")
        case .reset: Text("Reset Current Branch to Here")
        case nil: Text(verbatim: "")
        }
    }

    @ViewBuilder private func commitOperationActions(_ request: CommitOperationRequest) -> some View {
        switch request {
        case .checkout(let commit):
            Button("Checkout") {
                runMenuOperation("Checkout", button: .branch) {
                    try await GitRuntime.run(GitCheckout(directory: folder.url, commitHash: commit.hash))
                }
            }
        case .revert(let commit):
            Button("Revert") {
                runMenuOperation("Revert") {
                    try CommitOperations.requireEnabled()
                    try await GitRuntime.run(GitRevert(directory: folder.url, parentNumber: commit.revertMainline, commit: commit.hash))
                }
            }
        case .cherryPick(let commit):
            Button("Cherry-Pick") {
                runMenuOperation("Cherry-Pick") {
                    try CommitOperations.requireEnabled()
                    try await GitRuntime.run(GitCherryPick(directory: folder.url, parentNumber: commit.revertMainline, commit: commit.hash))
                }
            }
        case .reset(let commit, let mode):
            Button(mode == .hard ? "Discard Changes and Reset" : "Reset", role: mode == .hard ? .destructive : nil) {
                runMenuOperation("Reset") {
                    try CommitOperations.requireEnabled()
                    try await GitRuntime.run(GitReset(directory: folder.url, mode: mode, commit: commit.hash))
                }
            }
        }
        Button("Cancel", role: .cancel) {}
    }

    private func commitOperationMessage(_ request: CommitOperationRequest) -> Text {
        let commit = String(request.commit.hash.prefix(12)) + " · " + request.commit.title
        let explanation: String? = switch request {
        case .checkout, .revert: nil
        case .cherryPick: String(localized: "The changes from this commit will be applied on top of the current branch as a new commit.")
        case .reset(_, .soft): String(localized: "Commits after this one will be removed from the current branch. Their changes stay staged.")
        case .reset(_, .mixed): String(localized: "Commits after this one will be removed from the current branch. Their changes stay in the working tree, unstaged.")
        case .reset(_, .hard): String(localized: "Commits after this one and all uncommitted changes, staged or not, will be permanently lost. This cannot be undone.")
        }
        return Text(verbatim: explanation.map { commit + "\n\n" + $0 } ?? commit)
    }

    private func switchBranch(_ name: String) {
        runMenuOperation("Checkout", button: .branch) {
            try await GitRuntime.run(GitSwitch(directory: folder.url, branchName: name))
        }
    }

    /// Tracks the remote branch from a local branch of the same name, reusing that branch when it already exists.
    private func checkoutTracking(_ remote: Branch) {
        let local = GitSwitchTrack.localName(for: remote.name)
        if worktreeVisibility.showInformation, let tree = worktrees.destination(for: local, in: folder.url) {
            openWorktree(tree.url)
            return
        }
        runMenuOperation("Checkout", button: .branch) {
            let existing = try await GitRuntime.run(GitBranch(directory: folder.url))
            if existing.contains(where: { $0.name == local }) {
                try await GitRuntime.run(GitSwitch(directory: folder.url, branchName: local))
            } else {
                try await GitRuntime.run(GitSwitchTrack(directory: folder.url, localBranchName: local, remoteBranchName: remote.name))
            }
        }
    }

    private func mergeBranch(_ branch: Branch) {
        guard !isLoading, !isFetching else { return }
        beginOperation(.branch)
        Task {
            defer { endOperation() }
            do {
                try CommitOperations.requireEnabled()
                try await GitRuntime.run(GitMerge(directory: folder.url, branchName: branch.name))
            } catch {
                let state = try? await GitMergeState.read(in: folder.url)
                if state?.isMerging != true { self.error = OperationFailure("Merge", error) }
            }
            await refreshModels()
            if session.mergeState?.isMerging == true { showing.mergeResolution = true }
        }
    }

    /// Only opening the repository fetches; local operations refresh from local refs.
    private func refreshModels(fetchRemote: Bool = false, presentError: Bool = false) async {
        isRefreshingModels = true
        defer { isRefreshingModels = false }
        await session.refresh(in: folder.url, fetchRemote: fetchRemote, loadHistory: browseMode == .commits)
        guard !Task.isCancelled else { return }
        if let sessionError = session.error {
            let failure = OperationFailure("Load Repository", sessionError)
            if presentError {
                backgroundError = nil
                dismissedBackgroundErrorReason = nil
                self.error = failure
            } else if dismissedBackgroundErrorReason != failure.reason && backgroundError?.reason != failure.reason {
                backgroundError = failure
            }
        } else {
            backgroundError = nil
            dismissedBackgroundErrorReason = nil
        }
        if session.unavailableReason == nil && browseMode == .files && !fetchRemote {
            if fileHistory.isActive { fileHistory.refresh() }
            else { fileHistory.activate(in: folder.url) }
        }
        if browseMode == .commits, let selectionLog { self.selectionLog = logStore.log(for: selectionLog.id) }
    }

    fileprivate func branchesButton() -> some View {
        Button {
            showing.branches.toggle()
        } label: {
            Label {
                Text("Branch")
            } icon: {
                HStack(spacing: 8) {
                    ToolbarOperationIcon(image: .toolbarGitBranch, isLoading: runningOperation == .branch)
                        .foregroundStyle(Color.accentColor)
                    Text(branch?.name ?? String(localized: "Branches"))
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 240, alignment: .leading)
                }
            }
        }
        .accessibilityValue(Text(branch?.name ?? String(localized: "Branches")))
        .help("Select Branch")
        .popover(isPresented: $showing.branches) {
            BranchesView(
                folder: folder,
                branch: branch,
                onSelect: { selected in
                    showing.branches = false
                    if worktreeVisibility.showInformation, let tree = worktrees.destination(for: selected.name, in: folder.url) {
                        openWorktree(tree.url)
                        return
                    }
                    switchBranch(selected.name)
                },
                onSelectRemote: { selected in
                    showing.branches = false
                    // Present after the popover starts closing, so the dialog attaches to the window.
                    Task { showing.remoteCheckout = selected }
                },
                onSelectMergeInto: { selected in
                    showing.branches = false
                    mergeBranch(selected)
                },
                onSelectNewBranchFrom: { from in
                    showing.branches = false
                    showing.createNewBranchFrom = from
                },
                onSelectRenameBranch: { old in
                    showing.branches = false
                    showing.renameBranch = old
                }
            )
            .frame(width: 360, height: 560)
        }
    }

    fileprivate func addBranchButton() -> some View {
        Button {
            showing.createNewBranchFrom = branch
        } label: {
            Label("New Branch", systemImage: "plus")
        }
        .help("New Branch")
    }

    fileprivate func tagButton() -> some View {
        Button {
            showing.tags.toggle()
        } label: {
            Label("Tags", systemImage: "tag")
        }
        .help("Show Tags")
        .popover(isPresented: $showing.tags) {
            TagsView(folder: folder, showingTags: $showing.tags)
        }
        .onChange(of: showing.tags) { _, isPresented in
            if !isPresented {
                Task { await refreshModels() }
            }
        }
    }

    fileprivate func stashButton() -> some View {
        Button {
            showing.stashChanged.toggle()
        } label: {
            Label {
                Text("Stashes")
            } icon: {
                ToolbarOperationIcon(image: Image(systemName: "tray"), isLoading: runningOperation == .stash)
            }
        }
        .help("Show Stashes")
    }

    fileprivate func compareButton() -> some View {
        Button {
            showing.compareRevisions = true
        } label: {
            Label("Compare", systemImage: "arrow.left.arrow.right")
        }
        .help("Compare Branches or Tags")
    }

    private func navigate(to target: RepositoryTab.GitNavigation) async {
        let id: String?
        switch target {
        case .search:
            searchFocusRequest = UUID()
            return
        case .workingTree:
            await logStore.revealWorkingTree()
            id = Log.notCommitted.id
        case .head:
            id = await logStore.revealHead()
        case .commit(let hash):
            id = await logStore.revealCommit(hash)
        }
        guard !Task.isCancelled else { return }
        searchText = logStore.searchText
        guard let id else { return }
        subSelectionLogID = nil
        selectionLogID = id
        logStore.selectedHashes = [id]
    }

    private func fetchButton() -> some View {
        Button(action: fetchChanges) {
            Label {
                Text("Fetch")
            } icon: {
                ToolbarOperationIcon(image: Image(systemName: "arrow.clockwise"), isLoading: isFetching)
            }
        }
        .disabled(isFetching)
        .help("Fetch")
    }

    private func fetchChanges() {
        guard !isFetching, !isLoading else { return }
        fileHistory.suspendQueries()
        isFetching = true
        Task {
            defer { isFetching = false }
            do {
                try await RemoteUpdateService.shared.execute(GitFetch(directory: folder.url))
                AutoFetchScheduler.shared.recordFetchSuccess(for: folder.url)
                syncState.syncError = nil
                await refreshModels()
            } catch {
                syncState.syncError = error.localizedDescription
                self.error = OperationFailure("Fetch", error)
            }
        }
    }

    fileprivate func pullButton() -> some View {
        PullToolbarButton(count: pullBehindCount, toolTip: pullDescription, isLoading: runningOperation == .pull, onPull: pullChanges)
    }

    private func pullChanges() {
        guard !isLoading, !isFetching else { return }
        beginOperation(.pull)
        Task {
            defer { endOperation() }
            do {
                guard let branch, !branch.isDetached else {
                    throw GenericError(errorDescription: String(localized: "Switch to a branch before pulling or pushing."))
                }
                guard let tracking = try await TrackingBranch.inspect(in: folder.url, branch: branch.name) else {
                    throw GenericError(errorDescription: String(localized: "No remote repository is configured."))
                }
                guard tracking.upstream != nil else {
                    throw GenericError(errorDescription: String(localized: "No upstream branch is configured. Push this branch to set its upstream before pulling."))
                }
                try await RemoteUpdateService.shared.execute(GitPull(directory: folder.url, refspec: tracking.remoteBranch, remote: tracking.remote, fastForwardOnly: disableCommitOperations))
                syncState.shouldPull = false
                await refreshModels()
            } catch {
                self.error = OperationFailure("Pull", error)
            }
        }
    }

    private var pullDescription: String {
        if pullBehindCount > 0 {
            String(localized: "Pull") + " · " + String(localized: "Behind by \(pullBehindCount) commits")
        } else {
            String(localized: "Pull")
        }
    }

    private var pullBehindCount: Int {
        if syncState.shouldPull, let tracking = syncState.tracking {
            return tracking.behind
        }
        return 0
    }

    fileprivate func pushButton() -> some View {
        PushToolbarButton(count: pushAheadCount, isLoading: runningOperation == .push, onPush: pushChanges)
    }

    private var pushAheadCount: Int {
        if syncState.shouldPush, let tracking = syncState.tracking {
            return tracking.ahead
        }
        return 0
    }

    private func pushChanges() {
        guard !isLoading, !isFetching else { return }
        beginOperation(.push)
        Task {
            do {
                guard let branch, !branch.isDetached else {
                    throw GenericError(errorDescription: String(localized: "Switch to a branch before pulling or pushing."))
                }
                guard let tracking = try await TrackingBranch.inspect(in: folder.url, branch: branch.name) else {
                    throw GenericError(errorDescription: String(localized: "No remote repository is configured."))
                }
                if tracking.upstream == nil {
                    endOperation()
                    showing.upstreamPush = tracking
                    return
                }
                defer { endOperation() }
                try await GitRuntime.run(GitPush(directory: folder.url, refspec: "HEAD:refs/heads/\(tracking.remoteBranch)", remote: tracking.remote, setUpstream: false))
                syncState.shouldPush = false
                await refreshModels()
            } catch {
                endOperation()
                self.error = OperationFailure("Push", error)
            }
        }
    }

    private func performPush(_ tracking: TrackingBranch) {
        guard !isLoading, !isFetching else { return }
        beginOperation(.push)
        Task {
            defer { endOperation() }
            do {
                try await GitRuntime.run(GitPush(directory: folder.url, refspec: "HEAD:refs/heads/\(tracking.remoteBranch)", remote: tracking.remote, setUpstream: tracking.upstream == nil))
                syncState.shouldPush = false
                await refreshModels()
            } catch {
                self.error = OperationFailure("Push", error)
            }
        }
    }

    fileprivate func countText() -> some View {
        if let count = logStore.totalCommitsCount {
            return Text("\(count) commits")
        } else {
            return Text("")
        }
    }
}

struct BrowseModeToolbarButton: View {
    let mode: RepositoryBrowseMode
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        Toggle(isOn: Binding(
            get: { isSelected },
            set: { if $0 { onSelect() } }
        )) {
            Label {
                Text(mode.titleResource)
            } icon: {
                mode.toolbarIcon
            }
        }
        .help(Text(mode.titleResource))
        .accessibilityIdentifier(mode.toolbarIdentifier)
    }
}

struct PullToolbarButton: View {
    let count: Int
    let toolTip: String
    var isLoading = false
    let onPull: () -> Void

    var body: some View {
        Button(action: onPull) {
            Label {
                Text("Pull")
            } icon: {
                ToolbarOperationIcon(image: Image(systemName: "arrow.down"), isLoading: isLoading)
            }
        }
        .disabled(isLoading)
        .badge(count)
        .help(toolTip)
        .accessibilityLabel(Text(toolTip))
        .accessibilityIdentifier("pullChangesButton")
    }
}

struct PushToolbarButton: View {
    let count: Int
    var isLoading = false
    let onPush: () -> Void

    var body: some View {
        Button(action: onPush) {
            Label {
                Text("Push")
            } icon: {
                ToolbarOperationIcon(image: Image(systemName: "arrow.up"), isLoading: isLoading)
            }
        }
        .disabled(isLoading)
        .badge(count)
        .help("Push")
        .accessibilityIdentifier("pushChangesButton")
    }
}

private struct ToolbarOperationIcon: View {
    let image: Image
    let isLoading: Bool

    var body: some View {
        image
            .opacity(isLoading ? 0 : 1)
            .frame(width: 20, height: 20)
            .overlay {
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .allowsHitTesting(false)
                }
            }
    }
}

#Preview {
    @Previewable @State var tabs = RepositoryTabs(layout: .init(modes: [.commits], selectedIndex: 0))
    @Previewable @State var selection: Log?
    @Previewable @State var subSelection: String?
    @Previewable @State var refresh = false
    RepositoryScreen(
        folder: .init(url: URL(string: "file:///tmp/FoldGit/")!),
        selectionLog: $selection,
        subSelectionLogID: $subSelection,
        isRefresh: $refresh,
        tabs: tabs, tab: tabs.selected,
        fileHistory: FileHistoryStore(),
        session: RepositorySession()
    )
    .environment(WorktreeStore())
}
