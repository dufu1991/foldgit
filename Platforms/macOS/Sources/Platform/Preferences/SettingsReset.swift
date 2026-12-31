import FoldGitCore
import Foundation
import ServiceManagement

extension Notification.Name {
    static let settingsDidRestoreDefaults = Notification.Name("FoldGit.settingsDidRestoreDefaults")
}

@MainActor
enum SettingsReset {
    struct Item: Identifiable {
        let id: String
        let title: String
        let value: String
        var keys: [PreferenceKey] = []
    }

    struct Group: Identifiable {
        let tab: SettingsTab
        var id: String { tab.rawValue }
        var title: String { tab.title }
        let items: [Item]
    }

    /// The confirmation and reset share this list so every reset preference is disclosed.
    static var groups: [Group] {
        let on = String(localized: "On")
        let off = String(localized: "Off")
        let automatic = String(localized: "Automatic")
        let none = String(localized: "None")
        let snippets = CommitMessageSnippetEntry.defaults
        let snippetText = { (entries: [CommitMessageSnippetEntry]) in
            entries.map { $0.text.trimmingCharacters(in: .whitespaces) }.joined(separator: "  ")
        }
        return [
            Group(tab: .general, items: [
                Item(id: "language", title: String(localized: "Interface Language"), value: automatic, keys: [.interfaceLanguage]),
                Item(id: "login", title: String(localized: "Launch at Login"), value: on),
                Item(id: "session", title: String(localized: "Restore Previous Repository and Window"), value: on, keys: [.restoreSession]),
                Item(id: "quit", title: String(localized: "Quit When the Last Window Closes"), value: off, keys: [.quitAfterLastWindow]),
                Item(id: "remoteImages", title: String(localized: "Load Remote Images"),
                     value: PreferenceDefaults.loadRemoteMarkdownImages ? on : off, keys: [.loadRemoteMarkdownImages]),
                Item(id: "updates", title: String(localized: "Automatically Check for Updates"), value: on, keys: [.checkForUpdatesAtLaunch]),
            ]),
            Group(tab: .workspace, items: [
                Item(id: "defaultRepositoryView", title: String(localized: "Default Repository View"),
                     value: AppPreferences.defaultRepositoryView.title, keys: [.defaultRepositoryView]),
                Item(id: "sourceFileOpening", title: String(localized: "Open Source Files"),
                     value: String(localized: SourceFileOpening.defaultValue.title), keys: [.sourceFileOpening]),
                Item(id: "repositoryTabLimit", title: String(localized: "Maximum Tabs per Repository"),
                     value: AppPreferences.defaultRepositoryTabLimit.formatted(.number), keys: [.repositoryTabLimit]),
                Item(id: "repositoryBranch", title: String(localized: "Show Branch for Repositories Without Worktrees"), value: off, keys: [.showRepositoryBranch]),
                Item(id: "sort", title: String(localized: "Sort Repositories"), value: SidebarSort.manual.title, keys: [.sidebarSort]),
                Item(id: "direction", title: String(localized: "Sort Direction"), value: String(localized: "Ascending"), keys: [.sidebarSortAscending]),
            ]),
            Group(tab: .appearance, items: [
                Item(id: "appearance", title: String(localized: "Color Scheme"), value: automatic, keys: [.appAppearance]),
                Item(id: "toolbar", title: String(localized: "Toolbar Display"), value: String(localized: "Icons and Text"), keys: [.toolbarLabelStyle]),
                Item(id: "font", title: String(localized: "Code Font Size"), value: String(localized: "\(Int(AppPreferences.defaultCodeFontSize)) pt"), keys: [.codeFontSize]),
                Item(id: "wrap", title: String(localized: "Wrap Long Lines"), value: off, keys: [.wrapLongLines]),
            ]),
            Group(tab: .comparison, items: [
                Item(id: "graph", title: String(localized: "Show Commit Graph"), value: on, keys: [.showCommitGraph]),
                Item(id: "commitTime", title: String(localized: "Commit Time"), value: AppPreferences.defaultCommitTimeDisplayMode.title, keys: [.commitTimeDisplayMode]),
                Item(id: "historyScope", title: String(localized: "History Scope"), value: String(localized: "Current Branch"), keys: [.repositoryHistoryScopes]),
                Item(id: "layout", title: String(localized: "Diff Layout"), value: automatic, keys: [.diffLayout]),
                Item(id: "ignoreWhitespace", title: String(localized: "Ignore Whitespace Changes"), value: off, keys: [.diffIgnoreWhitespace]),
                Item(id: "expansion", title: String(localized: "Default File Expansion"), value: AppPreferences.defaultDiffFileExpansion.title, keys: [.diffFileExpansion]),
                Item(id: "changeFiles", title: String(localized: "Changed File Display"), value: AppPreferences.defaultChangeFileLayout.title, keys: [.changeFileLayout]),
            ]),
            Group(tab: .snippets, items: [
                Item(id: "commitMessageArea", title: String(localized: "Disable Commit Operations in FoldGit"),
                     value: PreferenceDefaults.disableCommitOperations ? on : off,
                     keys: [.disableCommitOperations, .showCommitMessageArea, .hideReadOnlyModeBanner]),
                Item(id: "snippets", title: String(localized: "Commit Message Snippets"), value: snippetText(snippets),
                     keys: [.commitMessageSnippet, .commitMessageSnippetEntries]),
                Item(id: "favorites", title: String(localized: "Show in Quick Input"), value: snippetText(snippets.filter(\.isFavorite))),
            ]),
            Group(tab: .repositories, items: [
                Item(id: "worktrees", title: String(localized: "Enable Worktree Integration"), value: on, keys: [.showWorktreeInformation]),
                Item(id: "worktreeStatus", title: String(localized: "Show Worktree Status in Sidebar"), value: on, keys: [.showWorktreeStatus]),
                Item(id: "worktreeOverrides", title: String(localized: "Repository Worktrees"), value: String(localized: "Off for All Repositories"), keys: [.repositoryWorktreeVisibility]),
                Item(id: "defaultFetch", title: String(localized: "Default Interval"), value: AutoFetchInterval.off.title, keys: [.defaultAutoFetchInterval]),
                Item(id: "fetch", title: String(localized: "Automatic Fetch"), value: String(localized: "Use Default for All Repositories"), keys: [.projectAutoFetch]),
            ]),
            Group(tab: .applications, items: [
                Item(id: "pinned", title: String(localized: "Pinned Applications"), value: none, keys: [.openInPinnedApplications]),
                Item(id: "custom", title: String(localized: "Custom Applications"), value: none, keys: [.openInCustomApplications]),
            ]),
        ]
    }

    static var preferenceKeys: Set<PreferenceKey> {
        Set(groups.flatMap(\.items).flatMap(\.keys))
    }

    static func restore(in defaults: UserDefaults = .standard, ensureLoginAtDefault: () throws -> Void = {
        let service = SMAppService.mainApp
        let status = service.status
        if status != .enabled && status != .requiresApproval { try service.register() }
    }) throws {
        // Complete the only fallible operation before changing any saved preferences.
        try ensureLoginAtDefault()
        for key in preferenceKeys { defaults.removeObject(forKey: key.rawValue) }
        // Keep the restored default explicit, or the next launch would migrate it as an old workspace.
        defaults.set(PreferenceDefaults.disableCommitOperations, forKey: PreferenceKey.disableCommitOperations.rawValue)
        InterfaceLanguage.automatic.apply(to: defaults)
        LaunchAtLoginPreferences.rememberUserChoice(in: defaults)
    }
}
