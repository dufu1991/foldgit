import FoldGitCore
import SwiftUI

struct CommitCreateView: View {
    @AppStorage(PreferenceKey.diffFileExpansion.rawValue) private var fileExpansion = AppPreferences.defaultDiffFileExpansion
    @AppStorage(PreferenceKey.changeFileLayout.rawValue) private var changeFileLayout = AppPreferences.defaultChangeFileLayout
    @CommitOperationsSetting private var disableCommitOperations
    @AppStorage(PreferenceKey.hideReadOnlyModeBanner.rawValue) private var hideReadOnlyModeBanner = PreferenceDefaults.hideReadOnlyModeBanner
    @Environment(\.expandAllFiles) private var expandAllFilesID: UUID?
    @Environment(\.collapseAllFiles) private var collapseAllFilesID: UUID?
    @Environment(\.appearsActive) private var appearsActive
    @AppStorage(PreferenceKey.untrackedFilesExpanded.rawValue) private var isUntrackedExpanded = true

    var folder: WorkspaceEntry
    @State private var store = StagingStore()
    private var drafts = CommitDraftStore.shared
    private var commitMessage: Binding<String> { drafts.binding(for: folder.url) }
    @State private var stagedPaneHeight: CGFloat = 180
    @FocusState private var focusedPane: ChangePane?
    @State private var isStashSheetPresented = false
    @State private var stashMessage = ""
    @Binding var isRefresh: Bool
    var onCommit: @MainActor () -> Void
    var onStash: @MainActor () -> Void

    init(folder: WorkspaceEntry, isRefresh: Binding<Bool>, onCommit: @escaping @MainActor () -> Void, onStash: @escaping @MainActor () -> Void) {
        self.folder = folder
        _isRefresh = isRefresh
        self.onCommit = onCommit
        self.onStash = onStash
    }

    var body: some View {
        @Bindable var store = store
        VStack(spacing: 0) {
            // VSplitView kept the staged list at its first layout size after resizing the pane,
            // which left blank space above the heading. This split sizes the pane explicitly.
            if disableCommitOperations {
                VStack(spacing: 0) {
                    if !hideReadOnlyModeBanner {
                        readOnlyBanner
                    }
                    ScrollView {
                        unstagedChanges
                        loadError
                        if !store.cachedExpandableFileDiffs.isEmpty {
                            Text("Staged Changes").font(.headline).frame(maxWidth: .infinity, alignment: .leading).padding()
                            StageFileDiffsView(expandableFileDiffs: $store.cachedExpandableFileDiffs,
                                selectButtonImageSystemName: "minus", selectFileButtonHelp: String(localized: "Unstage This File"),
                                selectButtonHelp: String(localized: "Unstage This Hunk"), onSelectFileDiff: nil, onSelectChunk: nil,
                                layout: changeFileLayout, tree: store.stagedTree, collapsedDirectories: $store.collapsedStagedDirectories)
                                .environment(\.diffFileContext, .staged)
                                .environment(\.changeRowContext, rowContext(staged: true))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                GeometryReader { geometry in
                    let stagedHeight = store.cachedExpandableFileDiffs.isEmpty
                        ? 44 : min(max(72, stagedPaneHeight), max(72, geometry.size.height - 73))
                    VStack(spacing: 0) {
                        ScrollViewReader { proxy in
                            ScrollView {
                                unstagedChanges
                                loadError
                            }
                            .scrollEdgeEffectStyle(.hard, for: .vertical)
                            .frame(maxHeight: .infinity)
                            .changePaneKeyboard(staged: false, focus: $focusedPane) {
                                store.stageSelection(staged: false, in: folder.url, fileExpansion: fileExpansion,
                                                     layout: changeFileLayout, disableCommitOperations: disableCommitOperations)
                            }
                            .dropDestination(for: String.self) { items, _ in
                                return store.dropFiles(items, staged: false, in: folder.url, fileExpansion: fileExpansion,
                                                       layout: changeFileLayout, disableCommitOperations: disableCommitOperations)
                            }
                            .accessibilityIdentifier("unstagedChangesPane")
                            .scrollsToStageLanding(store.unstagedScrollTarget, with: proxy)
                        }

                        PaneResizeHandle(height: $stagedPaneHeight, current: stagedHeight, defaultHeight: 180,
                                         isEnabled: !store.cachedExpandableFileDiffs.isEmpty)
                        stagedChanges
                            .frame(height: stagedHeight, alignment: .top)
                            .clipped()
                            .changePaneKeyboard(staged: true, focus: $focusedPane) {
                                store.stageSelection(staged: true, in: folder.url, fileExpansion: fileExpansion,
                                                     layout: changeFileLayout, disableCommitOperations: disableCommitOperations)
                            }
                            .dropDestination(for: String.self) { items, _ in
                                return store.dropFiles(items, staged: true, in: folder.url, fileExpansion: fileExpansion,
                                                       layout: changeFileLayout, disableCommitOperations: disableCommitOperations)
                            }
                            .accessibilityIdentifier("stagedChangesPane")
                    }
                }
            }

            VStack(spacing: 0) {
                Divider()
                ViewThatFits(in: .horizontal) {
                    HStack {
                        changeControls
                        Spacer(minLength: 12)
                        changeActions
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 10) {
                        changeControls
                        changeActions
                    }
                }
                .textSelection(.disabled)
                .font(.callout)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 10)
                .padding(.horizontal)

                if !disableCommitOperations {
                    CommitMessageEditor(
                        folder: folder,
                        commitMessage: commitMessage,
                        cachedDiffStat: $store.cachedDiffStat,
                        error: $store.error,
                        cachedDiffRaw: $store.cachedDiffRaw) {
                            onCommit()
                        }
                        .frame(height: CommitMessageEditor.height)
                        .disabled(store.isStagingChanges)
                }
            }
            .background(.bar)
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(NSColor.textBackgroundColor))
        .onChange(of: isRefresh) { _, newValue in
            if newValue {
                Task { await refreshChanges() }
            }
        }
        .onChange(of: appearsActive) { _, newValue in
            if newValue {
                Task { await refreshChanges() }
            }
        }
        .task(id: folder.url) {
            await refreshChanges()
        }
        .task(id: ChangeWatchKey(directory: folder.url, isActive: appearsActive)) {
            guard appearsActive else { return }
            await followFileChanges()
        }
        .errorSheet($store.error, operation: "Load Changes")
        .confirmationDialog(store.pendingDiscard?.title ?? "",
                            isPresented: Binding(get: { store.pendingDiscard != nil },
                                                 set: { if !$0 { store.pendingDiscard = nil } }),
                            titleVisibility: .visible, presenting: store.pendingDiscard) { discard in
            Button(discard.untracked.isEmpty ? LocalizedStringKey("Discard Changes") : "Discard and Move to Trash", role: .destructive) {
                store.performDiscard(discard, in: folder.url, fileExpansion: fileExpansion,
                                     layout: changeFileLayout, disableCommitOperations: disableCommitOperations)
            }
            .accessibilityIdentifier("confirmDiscardChangesButton")
            Button("Cancel", role: .cancel) { store.pendingDiscard = nil }
        } message: { discard in
            Text(verbatim: discard.message)
        }
        .sheet(isPresented: $isStashSheetPresented) {
            StashChangesSheet(message: $stashMessage, onStash: confirmStash)
        }
        .sheet(item: $store.lineStagingTarget) { target in
            LineStagingSheet(
                target: target,
                onApply: { indices in
                    store.applySelectedLines(indices, in: target.chunk, fileDiff: target.fileDiff,
                                             staging: !target.isStaged, in: folder.url, fileExpansion: fileExpansion)
                },
                onDiscard: target.isStaged ? nil : { indices in
                    store.discardSelectedLines(indices, in: target.chunk, fileDiff: target.fileDiff,
                                               in: folder.url, fileExpansion: fileExpansion)
                }
            )
        }
        .environment(\.diffFileRefreshID, store.diffFileRefreshID)
        .focusedSceneValue(\.stagingMenu, menuActions)
        .onChange(of: expandAllFilesID) { _, _ in store.setAllDiffExpansion(true) }
        .onChange(of: collapseAllFilesID) { _, _ in store.setAllDiffExpansion(false) }
        .onChange(of: isUntrackedExpanded, initial: true) { _, expanded in store.isUntrackedExpanded = expanded }
    }

    @ViewBuilder
    private var unstagedChanges: some View {
        @Bindable var store = store
        if store.diff != nil {
            UnstagedView(
                fileDiffs: $store.expandableFileDiffs,
                status: store.notStagedHeaderCaption,
                untrackedFiles: store.status?.untrackedFiles ?? [],
                onSelectFileDiff: store.isStagingChanges || disableCommitOperations ? nil : { fileDiff in
                    store.stageFileDiff(fileDiff, in: folder.url, fileExpansion: fileExpansion)
                },
                onSelectChunk: store.isStagingChanges || disableCommitOperations || store.status?.unmergedFiles.isEmpty == false ? nil : { fileDiff, chunk in
                    store.stageChunk(chunk, in: fileDiff, directory: folder.url, fileExpansion: fileExpansion)
                },
                onSelectUntrackedFile: store.isStagingChanges || disableCommitOperations ? nil : { file in
                    store.stageUntrackedFile(file, in: folder.url, fileExpansion: fileExpansion)
                },
                layout: changeFileLayout,
                tree: store.unstagedTree,
                untrackedTree: store.untrackedTree,
                collapsedDirectories: $store.collapsedUnstagedDirectories,
                collapsedUntrackedDirectories: $store.collapsedUntrackedDirectories,
                isExpanded: $store.isUnstagedExpanded,
                isUntrackedExpanded: $isUntrackedExpanded,
                expandedUntrackedFiles: $store.expandedUntrackedFiles,
                onSelectDirectory: store.isStagingChanges || disableCommitOperations ? nil : { path in
                    store.stageDirectory(path, staging: true, in: folder.url, fileExpansion: fileExpansion)
                }
            )
            .padding(.top)
            .environment(\.stageLandingPaths, store.unstagedLanding)
            .environment(\.changeRowContext, rowContext(staged: false))
        } else if store.updateChangesError == nil {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity)
                .padding(.top, 48)
        }
    }

    @ViewBuilder
    private var stagedChanges: some View {
        @Bindable var store = store
        if store.cachedDiff != nil {
            StagedView(
                fileDiffs: $store.cachedExpandableFileDiffs,
                status: store.cachedDiffShortStat,
                onSelectFileDiff: store.isStagingChanges || disableCommitOperations ? nil : { fileDiff in
                    store.unstageFileDiff(fileDiff, in: folder.url, fileExpansion: fileExpansion)
                },
                onSelectChunk: store.isStagingChanges || disableCommitOperations || store.status?.unmergedFiles.isEmpty == false ? nil : { fileDiff, chunk in
                    store.unstageChunk(chunk, in: fileDiff, directory: folder.url, fileExpansion: fileExpansion)
                },
                layout: changeFileLayout,
                tree: store.stagedTree,
                collapsedDirectories: $store.collapsedStagedDirectories,
                isExpanded: $store.isStagedExpanded,
                onSelectDirectory: store.isStagingChanges || disableCommitOperations ? nil : { path in
                    store.stageDirectory(path, staging: false, in: folder.url, fileExpansion: fileExpansion)
                },
                scrollTarget: store.stagedScrollTarget
            )
            .environment(\.stageLandingPaths, store.stagedLanding)
            .environment(\.changeRowContext, rowContext(staged: true))
        }
    }

    /// Replaces the raw Git output with a readable failure and a way to retry.
    @ViewBuilder
    private var loadError: some View {
        if let updateChangesError = store.updateChangesError {
            ContentUnavailableView {
                Label("Unable to Load Changes", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: updateChangesError.localizedDescription)
                    .textSelection(.enabled)
            } actions: {
                Button("Try Again") { Task { await refreshChanges() } }
                    .accessibilityIdentifier("retryLoadChangesButton")
            }
            .padding(.top, store.diff == nil ? 32 : 8)
        }
    }

    @ViewBuilder
    private var readOnlyBanner: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "lock.shield")
                    .foregroundStyle(.secondary)
                Text("Commit operations are disabled in Read-Only Mode.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Don't Show Again") {
                    hideReadOnlyModeBanner = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .accessibilityIdentifier("dismissReadOnlyModeBannerButton")
                Button("Settings") {
                    SettingsWindowController.show(tab: .snippets)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .accessibilityIdentifier("readOnlyModeSettingsButton")
            }
            .textSelection(.disabled)
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(.bar)
            Divider()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("readOnlyModeBanner")
    }

    private var changeControls: some View {
        DiffDisplayControls(changeFileLayout: $changeFileLayout,
                            onExpandDirectories: { store.setAllDirectoryExpansion(true) },
                            onCollapseDirectories: { store.setAllDirectoryExpansion(false) },
                            onExpandAll: { store.setAllDiffExpansion(true) },
                            onCollapseAll: { store.setAllDiffExpansion(false) })
    }

    private var changeActions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { stagingActions }
                .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 8) { stagingActions }
        }
    }

    @ViewBuilder
    private var stagingActions: some View {
        Button("Stash All Changes", action: stashChanges)
            .disabled(store.isStagingChanges || (!store.canStage && store.cachedDiffRaw.isEmpty))
            .fixedSize()

        if !disableCommitOperations {
            Button("Stage All", action: stageAll)
                .disabled(!store.canStage || store.isStagingChanges)
                .fixedSize()

            Button("Unstage All", action: unstageAll)
                .disabled(store.cachedDiffRaw.isEmpty || store.isStagingChanges)
                .fixedSize()
        }
    }

    private var menuActions: MenuActions {
        var actions = MenuActions()
        if changeFileLayout == .tree {
            actions[.expandDirectories] = { store.setAllDirectoryExpansion(true) }
            actions[.collapseDirectories] = { store.setAllDirectoryExpansion(false) }
        }
        guard !store.isStagingChanges else { return actions }
        if !disableCommitOperations && store.canStage { actions[.stageAll] = stageAll }
        if !disableCommitOperations && !store.cachedDiffRaw.isEmpty { actions[.unstageAll] = unstageAll }
        if store.canStage || !store.cachedDiffRaw.isEmpty { actions[.stash] = stashChanges }
        return actions
    }

    private func stageAll() {
        store.stageAll(in: folder.url, fileExpansion: fileExpansion, disableCommitOperations: disableCommitOperations)
    }

    private func unstageAll() {
        store.unstageAll(in: folder.url, fileExpansion: fileExpansion, disableCommitOperations: disableCommitOperations)
    }

    /// Asks for an optional message first, so stashing never happens from a single stray click.
    private func stashChanges() {
        guard !store.isStagingChanges else { return }
        stashMessage = ""
        isStashSheetPresented = true
    }

    private func confirmStash() {
        let message = stashMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        isStashSheetPresented = false
        store.stashAll(message: message, in: folder.url, fileExpansion: fileExpansion, onStash: onStash)
    }

    private func rowContext(staged: Bool) -> ChangeRowContext {
        store.rowContext(staged: staged, directory: folder.url, layout: changeFileLayout,
                         fileExpansion: fileExpansion, disableCommitOperations: disableCommitOperations) { path in
            store.select(path, staged: staged, layout: changeFileLayout)
            focusedPane = staged ? .staged : .unstaged
        }
    }

    private func refreshChanges() async {
        await store.updateChanges(in: folder.url, fileExpansion: fileExpansion,
                                  layout: changeFileLayout, commitMessage: commitMessage)
    }

    private struct ChangeWatchKey: Hashable {
        let directory: URL
        let isActive: Bool
    }

    private var hasWorkingTreeChanges: Bool {
        !store.diffRaw.isEmpty || !store.cachedDiffRaw.isEmpty || store.status?.isEmpty == false
    }

    /// Keeps the changes current while an agent edits files and the window is in front.
    /// Bursts of events collapse into one read, and unchanged Git output is never parsed again.
    private func followFileChanges() async {
        var pending: Task<Void, Never>?
        for await _ in RepositoryChangeMonitor.sourceChanges(in: folder.url.path) {
            pending?.cancel()
            pending = Task {
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled else { return }
                let hadChanges = hasWorkingTreeChanges
                await refreshChanges()
                if hadChanges != hasWorkingTreeChanges {
                    isRefresh = true
                }
            }
        }
        pending?.cancel()
    }
}

enum ChangePane: Hashable { case unstaged, staged }

extension View {
    /// Space or Return stages or unstages the selected files of a focused change pane.
    func changePaneKeyboard(staged: Bool, focus: FocusState<ChangePane?>.Binding,
                            onActivate: @escaping () -> Void) -> some View {
        focusable()
            .focusEffectDisabled()
            .focused(focus, equals: staged ? .staged : .unstaged)
            .onKeyPress(keys: [.space, .return]) { _ in
                onActivate()
                return .handled
            }
    }
}

/// Asks for an optional stash message before stashing every change.
private struct StashChangesSheet: View {
    @Binding var message: String
    var onStash: () -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Stash All Changes").font(.headline)
            Text("Staged, unstaged, and untracked changes are saved in a stash and removed from the working tree.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Stash Message (Optional)", text: $message)
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .onSubmit(onStash)
                .accessibilityIdentifier("stashMessageField")
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Stash", action: onStash)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("confirmStashButton")
            }
        }
        .padding(24)
        .frame(width: 420)
        .task { isFocused = true }
    }
}

/// A horizontal divider that resizes the pane below it. Double-click restores the default height.
private struct PaneResizeHandle: View {
    @Binding var height: CGFloat
    var current: CGFloat
    var defaultHeight: CGFloat
    var isEnabled: Bool
    @State private var startHeight: CGFloat?

    var body: some View {
        Divider()
            .overlay {
                if isEnabled {
                    Color.clear
                        .frame(height: 9)
                        .contentShape(Rectangle())
                        .pointerStyle(.rowResize)
                        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                let start = startHeight ?? current
                                startHeight = start
                                height = start - value.translation.height
                            }
                            .onEnded { _ in
                                height = current
                                startHeight = nil
                            })
                        .onTapGesture(count: 2) { height = defaultHeight }
                }
            }
            .zIndex(1)
    }
}
