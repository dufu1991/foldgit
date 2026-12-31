import AppKit
import FoldGitCore
import SwiftUI

enum MenuCommand: String {
    case newTab, closeTab, previousTab, nextTab
    case openRepository, cloneRepository, newGroup, newWorktree, manageWorktrees, finishWorktree
    case toggleSidebar, toggleCommandLog, expandAll, collapseAll, searchCommits, findInFile, filterDiff, revealHead, showChanges
    case expandDirectories, collapseDirectories
    case commitView, directoryView
    case refresh, fetch, pull, push, stash, showStashes, showBranches, newBranch, renameBranch, mergeBranch, openTerminal
    case compare, showTags, newTag, checkoutCommit, revertCommit, copyCommitHash, amendCommit
    case squashCommits
    case stageAll, unstageAll, commit
    case showInFinder
    case quickOpenFile, searchRepositoryContent, commandPalette, showReflog
    case nextFile, previousFile, nextChange, previousChange

    /// The single source for key equivalents, shared by the menu bar and the Keyboard Shortcuts window.
    var shortcut: MenuShortcut? {
        switch self {
        case .newTab: MenuShortcut("t")
        case .closeTab: MenuShortcut("w")
        case .previousTab: MenuShortcut("[", [.command, .shift])
        case .nextTab: MenuShortcut("]", [.command, .shift])
        case .openRepository: MenuShortcut("o")
        case .cloneRepository: MenuShortcut("n", [.command, .shift])
        case .copyCommitHash: MenuShortcut("c", [.command, .shift])
        case .findInFile: MenuShortcut("f")
        case .searchCommits: MenuShortcut("f")
        case .filterDiff: MenuShortcut("f", [.command, .option])
        case .quickOpenFile: MenuShortcut("p")
        case .searchRepositoryContent: MenuShortcut("f", [.command, .option, .shift])
        case .commandPalette: MenuShortcut("k")
        case .toggleSidebar: MenuShortcut("s", [.command, .control])
        case .showChanges: MenuShortcut("1")
        case .revealHead: MenuShortcut("0")
        case .commitView: MenuShortcut("1", [.command, .control])
        case .directoryView: MenuShortcut("2", [.command, .control])
        case .expandAll: MenuShortcut(.rightArrow, .option)
        case .collapseAll: MenuShortcut(.leftArrow, .option)
        case .refresh: MenuShortcut("r")
        case .fetch: MenuShortcut("f", [.command, .shift])
        case .pull: MenuShortcut("l", [.command, .shift])
        case .push: MenuShortcut("p", [.command, .shift])
        case .stash: MenuShortcut("h", [.command, .shift])
        case .showInFinder: MenuShortcut("o", [.command, .control])
        case .openTerminal: MenuShortcut("t", [.command, .control])
        case .showBranches: MenuShortcut("b")
        case .newBranch: MenuShortcut("b", [.command, .shift])
        case .newTag: MenuShortcut("t", [.command, .shift])
        case .commit: MenuShortcut(.return)
        case .stageAll: MenuShortcut("s", [.command, .shift])
        case .unstageAll: MenuShortcut("s", [.command, .option, .shift])
        case .nextChange: MenuShortcut(.downArrow, [.command, .option])
        case .previousChange: MenuShortcut(.upArrow, [.command, .option])
        case .nextFile: MenuShortcut(.downArrow, [.command, .control])
        case .previousFile: MenuShortcut(.upArrow, [.command, .control])
        default: nil
        }
    }
}

struct MenuShortcut {
    var key: KeyEquivalent
    var modifiers: EventModifiers

    init(_ key: KeyEquivalent, _ modifiers: EventModifiers = .command) {
        self.key = key
        self.modifiers = modifiers
    }

    func matches(_ event: NSEvent) -> Bool {
        let modifierPairs: [(EventModifiers, NSEvent.ModifierFlags)] = [
            (.command, .command), (.control, .control), (.option, .option), (.shift, .shift),
        ]
        for (swiftUI, appKit) in modifierPairs {
            guard modifiers.contains(swiftUI) == event.modifierFlags.contains(appKit) else { return false }
        }
        let pressed = event.charactersIgnoringModifiers?.lowercased()
        // Shift can turn brackets into braces, so the US bracket key codes also match.
        switch key.character {
        case "[": return pressed == "[" || event.keyCode == 33
        case "]": return pressed == "]" || event.keyCode == 30
        default: return pressed == String(key.character)
        }
    }

    var symbols: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        switch key {
        case .return: return text + "↩"
        case .rightArrow: return text + "→"
        case .leftArrow: return text + "←"
        case .upArrow: return text + "↑"
        case .downArrow: return text + "↓"
        default: return text + String(key.character).uppercased()
        }
    }
}

/// Each scene publishes its own handlers so commands cannot target another window's repository.
struct MenuActions {
    var handlers: [MenuCommand: @MainActor () -> Void] = [:]
    /// Set while a text editor has focus so ⌘F stays with the editor instead of jumping to commit search.
    var isEditingText = false
    subscript(_ command: MenuCommand) -> (@MainActor () -> Void)? {
        get { handlers[command] }
        set { handlers[command] = newValue }
    }
}

struct WorkspaceMenuContext {
    var actions: MenuActions
    var browseMode: RepositoryBrowseMode?
    var recentRepositories: [WorkspaceEntry]
    var openRecent: @MainActor (URL) -> Void
}

struct RepositoryMenuContext {
    var actions: MenuActions
    var directory: URL
    var historyScope: HistoryScope
    var setHistoryScope: @MainActor (HistoryScope) -> Void
    var applications: [OpenInApplication]
    var openApplication: @MainActor (OpenInApplication) -> Void
    var isOpeningApplication: Bool
}

private struct WorkspaceMenuKey: FocusedValueKey { typealias Value = WorkspaceMenuContext }
private struct SidebarMenuKey: FocusedValueKey { typealias Value = MenuActions }
private struct RepositoryMenuKey: FocusedValueKey { typealias Value = RepositoryMenuContext }
private struct StagingMenuKey: FocusedValueKey { typealias Value = MenuActions }
private struct DiffMenuKey: FocusedValueKey { typealias Value = MenuActions }
private struct EditorMenuKey: FocusedValueKey { typealias Value = MenuActions }
private struct FileMenuKey: FocusedValueKey { typealias Value = MenuActions }

extension FocusedValues {
    var fileMenu: MenuActions? {
        get { self[FileMenuKey.self] }
        set { self[FileMenuKey.self] = newValue }
    }
    var workspaceMenu: WorkspaceMenuContext? {
        get { self[WorkspaceMenuKey.self] }
        set { self[WorkspaceMenuKey.self] = newValue }
    }
    var sidebarMenu: MenuActions? {
        get { self[SidebarMenuKey.self] }
        set { self[SidebarMenuKey.self] = newValue }
    }
    var repositoryMenu: RepositoryMenuContext? {
        get { self[RepositoryMenuKey.self] }
        set { self[RepositoryMenuKey.self] = newValue }
    }
    var stagingMenu: MenuActions? {
        get { self[StagingMenuKey.self] }
        set { self[StagingMenuKey.self] = newValue }
    }
    var editorMenu: MenuActions? {
        get { self[EditorMenuKey.self] }
        set { self[EditorMenuKey.self] = newValue }
    }
    var diffMenu: MenuActions? {
        get { self[DiffMenuKey.self] }
        set { self[DiffMenuKey.self] = newValue }
    }
}

struct AppMenuCommands: Commands {
    @FocusedValue(\.workspaceMenu) private var workspace
    @FocusedValue(\.sidebarMenu) private var sidebar
    @FocusedValue(\.repositoryMenu) private var repository
    @FocusedValue(\.stagingMenu) private var staging
    @FocusedValue(\.diffMenu) private var diff
    @FocusedValue(\.editorMenu) private var editor
    @FocusedValue(\.fileMenu) private var file
    @CommitOperationsSetting private var disableCommitOperations
    @AppStorage(PreferenceKey.showCommitGraph.rawValue) private var showGraph = true
    @AppStorage(PreferenceKey.diffLayout.rawValue) private var diffLayout = DiffLayout.automatic
    @AppStorage(PreferenceKey.changeFileLayout.rawValue) private var changeFileLayout = AppPreferences.defaultChangeFileLayout
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .newItem) {
            command("New Tab", .newTab)
            if let closeTab = handler(.closeTab) { Button("Close Tab", action: closeTab) }
            Divider()
            command("Open Repository", .openRepository)
            command("Clone Remote Repository", .cloneRepository)
            command("New Group", .newGroup)
            command("Quick Open File", .quickOpenFile)
            Menu("Open Recent") {
                ForEach(workspace?.recentRepositories ?? [], id: \.identity) { entry in
                    Button {
                        workspace?.openRecent(entry.url)
                    } label: {
                        Text(verbatim: entry.displayName)
                    }
                    .help(entry.url.path)
                }
            }
            .disabled(workspace?.recentRepositories.isEmpty != false)
            Divider()
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            if file != nil { command("Find in File", .findInFile) }
            else { command("Search Commits", .searchCommits) }
            command("Search in Repository", .searchRepositoryContent)
            command("Filter Diff Content", .filterDiff)
            command("Command Palette", .commandPalette)
            command("Copy Commit Hash", .copyCommitHash)
        }
        CommandGroup(replacing: .sidebar) {
            command("Sidebar", .toggleSidebar)
            command("Log", .toggleCommandLog)
        }
        CommandGroup(before: .toolbar) {
            browseModeToggle(.commits, .commitView)
            browseModeToggle(.files, .directoryView)
            Divider()
            Toggle("Commit Graph", isOn: $showGraph).disabled(repository == nil)
            command("Uncommitted Changes", .showChanges)
            command("Jump to HEAD", .revealHead)
            Picker("History Scope", selection: Binding(
                get: { repository?.historyScope ?? .currentBranch },
                set: { repository?.setHistoryScope($0) }
            )) {
                Text("Current Branch").tag(HistoryScope.currentBranch)
                Text("All Commits").tag(HistoryScope.allCommits)
            }
            .disabled(repository == nil)
            Divider()
            Picker("Diff Layout", selection: $diffLayout) {
                ForEach(DiffLayout.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .disabled(repository == nil)
            Picker("Changed File Display", selection: $changeFileLayout) {
                ForEach(ChangeFileLayout.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .disabled(repository == nil)
            if handler(.expandDirectories) != nil {
                command("Expand Directories", .expandDirectories)
                command("Collapse Directories", .collapseDirectories)
            }
            command("Expand Diffs", .expandAll)
            command("Collapse Diffs", .collapseAll)
            Divider()
            command("Next Change", .nextChange)
            command("Previous Change", .previousChange)
            command("Next File", .nextFile)
            command("Previous File", .previousFile)
            Divider()
        }
        CommandMenu("Repository") { repositoryCommands }
        CommandMenu("Branch") { branchCommands }
        CommandMenu("Commit") { commitCommands }
        CommandGroup(before: .windowList) {
            command("Show Previous Tab", .previousTab)
            command("Show Next Tab", .nextTab)
            Divider()
        }
        CommandGroup(replacing: .help) {
            Link("User Guide", destination: URL(string: "https://foldgit.com/manual")!)
            Button("Keyboard Shortcuts") { openWindow(id: "keyboard-shortcuts") }
            Divider()
            Link("Project Homepage", destination: URL(string: "https://github.com/dufu1991/foldgit")!)
            Link("Send Feedback", destination: URL(string: "https://github.com/dufu1991/foldgit/issues")!)
        }
    }

    @ViewBuilder private var repositoryCommands: some View {
        command("Refresh", .refresh)
        command("Reflog Recovery", .showReflog)
        Divider()
        command("Fetch", .fetch)
        command("Pull", .pull)
        command("Push", .push)
        Divider()
        command("Stash All Changes", .stash)
        command("Show Stashes", .showStashes)
        Menu("Worktrees") {
            command("New Worktree", .newWorktree)
            command("Manage Worktrees", .manageWorktrees)
            if !disableCommitOperations { command("Finish Worktree", .finishWorktree) }
        }
        Divider()
        command("Show in Finder", .showInFinder)
        command("Open in Terminal", .openTerminal)
        Menu("Open in") {
            ForEach(repository?.applications ?? []) { application in
                Button { repository?.openApplication(application) } label: { Text(verbatim: application.name) }
                    .disabled(repository?.isOpeningApplication == true)
            }
            Divider()
            Button("Manage External Applications") { SettingsWindowController.show(tab: .applications) }
        }
        .disabled(repository == nil)
    }

    @ViewBuilder private var branchCommands: some View {
        command("Select Branch", .showBranches)
        command("New Branch", .newBranch)
        command("Rename Branch", .renameBranch)
        if !disableCommitOperations { command("Merge Branch", .mergeBranch) }
        Divider()
        command("Compare Branches or Tags", .compare)
        Menu("Tags") {
            command("Show Tags", .showTags)
            command("New Tag", .newTag)
        }
    }

    @ViewBuilder private var commitCommands: some View {
        if !disableCommitOperations {
            command("Commit", .commit)
            command("Amend Last Commit", .amendCommit)
            command("Squash Commits", .squashCommits)
            Divider()
            command("Stage All", .stageAll)
            command("Unstage All", .unstageAll)
            Divider()
        }
        command("Checkout Selected Commit", .checkoutCommit)
        if !disableCommitOperations { command("Revert Selected Commit", .revertCommit) }
    }

    private func handler(_ command: MenuCommand) -> (@MainActor () -> Void)? {
        if disableCommitOperations && [.commit, .amendCommit, .squashCommits, .revertCommit, .stageAll, .unstageAll, .mergeBranch, .finishWorktree].contains(command) { return nil }
        switch command {
        case .findInFile: return file?[command]
        case .commit, .amendCommit:
            if let editor { return editor[command] }
        case .stageAll, .unstageAll:
            return staging?[command]
        case .expandDirectories, .collapseDirectories:
            return staging?[command] ?? diff?[command]
        case .expandAll, .collapseAll, .filterDiff, .nextFile, .previousFile, .nextChange, .previousChange:
            if let diff { return diff[command] }
        case .stash:
            if let staging { return staging[command] }
        case .showInFinder:
            guard let repository else { return nil }
            return { NSWorkspace.shared.activateFileViewerSelecting([repository.directory]) }
        default: break
        }
        for actions in [repository?.actions, sidebar, workspace?.actions] {
            if let action = actions?[command] { return action }
        }
        return nil
    }

    /// Checked like a picker, but each mode keeps its own key equivalent.
    private func browseModeToggle(_ mode: RepositoryBrowseMode, _ action: MenuCommand) -> some View {
        let toggle = Toggle(isOn: Binding(
            get: { workspace?.browseMode == mode },
            set: { if $0 { handler(action)?() } }
        )) {
            Text(mode.titleResource)
        }
        .disabled(handler(action) == nil)
        .accessibilityIdentifier("menu-\(action.rawValue)")
        return Group {
            if let shortcut = action.shortcut {
                toggle.keyboardShortcut(shortcut.key, modifiers: shortcut.modifiers)
            } else { toggle }
        }
    }

    @ViewBuilder private func command(_ title: LocalizedStringKey, _ action: MenuCommand) -> some View {
        let button = Button(title) { handler(action)?() }
            .disabled(handler(action) == nil)
            .accessibilityIdentifier("menu-\(action.rawValue)")
        let yieldsToEditor = action == .searchCommits && editor?.isEditingText == true
        if let shortcut = action.shortcut, !yieldsToEditor {
            button.keyboardShortcut(shortcut.key, modifiers: shortcut.modifiers)
        } else { button }
    }
}

struct KeyboardShortcutsView: View {
    var body: some View {
        Form {
            Section("Tabs") {
                shortcut("New Tab", .newTab)
                shortcut("Close Tab", .closeTab)
                shortcut("Show Previous Tab", .previousTab)
                shortcut("Show Next Tab", .nextTab)
            }
            Section("Repository") {
                shortcut("Open Repository", .openRepository)
                shortcut("Clone Remote Repository", .cloneRepository)
                shortcut("Refresh", .refresh)
                shortcut("Fetch", .fetch)
                shortcut("Pull", .pull)
                shortcut("Push", .push)
                shortcut("Show in Finder", .showInFinder)
                shortcut("Open in Terminal", .openTerminal)
            }
            Section("Branch") {
                shortcut("Select Branch", .showBranches)
                shortcut("New Branch", .newBranch)
                shortcut("New Tag", .newTag)
            }
            Section("Commit") {
                shortcut("Commit", .commit)
                shortcut("Stage All", .stageAll)
                shortcut("Unstage All", .unstageAll)
                shortcut("Stash All Changes", .stash)
                shortcut("Copy Commit Hash", .copyCommitHash)
            }
            Section("View") {
                shortcut("Git View", .commitView)
                shortcut("Source View", .directoryView)
                shortcut("Quick Open File", .quickOpenFile)
                shortcut("Search in Repository", .searchRepositoryContent)
                shortcut("Command Palette", .commandPalette)
                shortcut("Search Commits", .searchCommits)
                shortcut("Filter Diff Content", .filterDiff)
                shortcut("Uncommitted Changes", .showChanges)
                shortcut("Jump to HEAD", .revealHead)
                shortcut("Sidebar", .toggleSidebar)
                shortcut("Expand Diffs", .expandAll)
                shortcut("Collapse Diffs", .collapseAll)
            }
            Section("Review") {
                shortcut("Next Change", .nextChange)
                shortcut("Previous Change", .previousChange)
                shortcut("Next File", .nextFile)
                shortcut("Previous File", .previousFile)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 720)
    }

    private func shortcut(_ title: LocalizedStringKey, _ command: MenuCommand) -> some View {
        LabeledContent(title) { Text(verbatim: command.shortcut?.symbols ?? "").monospaced() }
    }
}
