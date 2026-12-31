import AppKit
import FoldGitCore
import FoldGitTestSupport
import Foundation
import Observation
import ServiceManagement
import SwiftUI
import Testing
@testable import FoldGit

struct AppPreferencesTests {
    @Test func commitOperationMigrationPreservesOldChoiceAndNewChoiceWins() {
        for old in [true, false] {
            withDefaults { defaults, _ in
                defaults.set(old, forKey: PreferenceKey.showCommitMessageArea.rawValue)
                PreferenceDefaults.migrateCommitOperations(in: defaults)
                #expect(PreferenceDefaults.commitOperationsDisabled(in: defaults) == !old)
                #expect(defaults.object(forKey: PreferenceKey.showCommitMessageArea.rawValue) == nil)
                defaults.set(old, forKey: PreferenceKey.disableCommitOperations.rawValue)
                PreferenceDefaults.migrateCommitOperations(in: defaults)
                #expect(PreferenceDefaults.commitOperationsDisabled(in: defaults) == old)
            }
        }
        withDefaults { defaults, _ in
            PreferenceDefaults.migrateCommitOperations(in: defaults)
            #expect(defaults.object(forKey: PreferenceKey.disableCommitOperations.rawValue) as? Bool == true)
            // A workspace added after the first launch must not turn the new default into an old one.
            defaults.set(Data("[]".utf8), forKey: PreferenceKey.folder.rawValue)
            PreferenceDefaults.migrateCommitOperations(in: defaults)
            #expect(PreferenceDefaults.commitOperationsDisabled(in: defaults))
        }
        withDefaults { defaults, _ in
            defaults.set(Data("[]".utf8), forKey: PreferenceKey.folder.rawValue)
            PreferenceDefaults.migrateCommitOperations(in: defaults)
            #expect(!PreferenceDefaults.commitOperationsDisabled(in: defaults))
        }
    }

    @Test func directoryGroupsMigrateOnceWithOriginalDataBackup() throws {
        try withDefaults { defaults, _ in
            let repository = WorkspaceEntry(url: URL(fileURLWithPath: "/projects/client"))
            var group = WorkspaceEntry(url: URL(fileURLWithPath: "/projects"), children: [repository])
            group.setInfrequent(true, repository: repository)
            let original = try JSONEncoder().encode([group])
            defaults.set(original, forKey: PreferenceKey.folder.rawValue)
            PreferenceDefaults.migrateWorkspaceGroups(in: defaults)
            let migrated = try #require(defaults.data(forKey: PreferenceKey.folder.rawValue))
            let groups = try JSONDecoder().decode([WorkspaceEntry].self, from: migrated)
            #expect(groups[0].isLogicalGroup)
            #expect(groups[0].infrequentRepositories == [repository])
            #expect(defaults.data(forKey: PreferenceKey.folderBeforeLogicalGroups.rawValue) == original)
            PreferenceDefaults.migrateWorkspaceGroups(in: defaults)
            #expect(defaults.data(forKey: PreferenceKey.folder.rawValue) == migrated)
            #expect(defaults.data(forKey: PreferenceKey.folderBeforeLogicalGroups.rawValue) == original)
        }
    }

    private func withDefaults(_ body: (UserDefaults, String) throws -> Void) rethrows {
        let name = "FoldGit.AppPreferencesTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults, name)
    }

    @Test func newWindowsUseTheConfiguredRepositoryView() {
        withDefaults { defaults, _ in
            let key = PreferenceKey.defaultRepositoryView.rawValue
            #expect(AppPreferences.initialRepositoryView(in: defaults) == .commits)
            for mode in [RepositoryBrowseMode.files, .commits] {
                defaults.set(mode.rawValue, forKey: key)
                #expect(AppPreferences.initialRepositoryView(in: defaults) == mode)
            }
            defaults.set("unknown", forKey: key)
            #expect(AppPreferences.initialRepositoryView(in: defaults) == .commits)
        }
    }

    @Test @MainActor func eachRepositoryKeepsItsOwnTabs() throws {
        let workspace = WorkspaceRepositoryTabs()
        workspace.open("/projects/first", mode: .commits)
        let first = try #require(workspace.tabs(for: "/projects/first"))
        #expect(first.items.map(\.mode) == [.commits])
        #expect(first.selected.mode == .commits)
        first.branch = Branch(name: "feature/first", isCurrent: true)
        #expect(first.title(for: first.selected) == "feature/first · \(RepositoryBrowseMode.commits.title)")
        first.switchToMode(.files)
        #expect(first.items.map(\.mode) == [.commits, .files])
        #expect(first.selected.mode == .files)
        first.add(mode: .files)

        workspace.open("/projects/second", mode: .commits)
        let second = try #require(workspace.tabs(for: "/projects/second"))
        #expect(second.items.map(\.mode) == [.commits])
        #expect(second.selected.mode == .commits)
        #expect(second.title(for: second.selected) == RepositoryBrowseMode.commits.title)
        second.switchToMode(.files)
        #expect(second.selected.mode == .files)
        second.close(first.selected)
        #expect(second.items.count == 2)
        second.close(second.selected)
        #expect(second.items.count == 2)
        #expect(second.selected.isEmptySource)

        workspace.open("/projects/first", mode: .commits)
        #expect(workspace.tabs(for: "/projects/first") === first)
        #expect(first.items.count == 3)
        #expect(first.selectedIndex == 2)

        let saved = try JSONEncoder().encode(workspace.layouts)
        let restored = WorkspaceRepositoryTabs()
        restored.restore(try JSONDecoder().decode([String: RepositoryTabs.Layout].self, from: saved))
        #expect(restored.layouts == workspace.layouts)
    }

    @Test @MainActor func repositoriesOpenWithTheDefaultViewAndReleaseOldState() throws {
        let workspace = WorkspaceRepositoryTabs()
        workspace.open("/projects/files", mode: .files)
        let files = try #require(workspace.tabs(for: "/projects/files"))
        #expect(files.items.map(\.mode) == [.files])
        #expect(files.selected.mode == .files)
        _ = files.selected.session
        #expect(files.isLoaded)

        for index in 0..<WorkspaceRepositoryTabs.loadedRepositoryLimit {
            workspace.open("/projects/\(index)", mode: .commits)
        }
        let released = try #require(workspace.tabs(for: "/projects/files"))
        #expect(released !== files)
        #expect(!released.isLoaded)
        #expect(released.layout == files.layout)

        workspace.remove(["/projects/files"])
        #expect(workspace.tabs(for: "/projects/files") == nil)
        #expect(workspace.layouts.count == WorkspaceRepositoryTabs.loadedRepositoryLimit)
    }

    @Test @MainActor func restoringAnEmptyLayoutOpensOneTabInTheConfiguredView() throws {
        let workspace = WorkspaceRepositoryTabs()
        let saved = RepositoryTabs.Layout(modes: [.commits, .files], selectedIndex: 1)
        workspace.restore([
            "/projects/empty": .init(modes: [], selectedIndex: 0),
            "/projects/saved": saved,
        ], defaultMode: .files)

        let empty = try #require(workspace.tabs(for: "/projects/empty"))
        #expect(empty.items.map(\.mode) == [.files])
        #expect(empty.selected.mode == .files)
        #expect(workspace.tabs(for: "/projects/saved")?.layout == saved)
    }

    @Test @MainActor func switchingViewsReturnsToTheLastActiveTabAndPreservesItsState() {
        let tabs = RepositoryTabs(layout: .init(modes: [.commits, .files, .commits], selectedIndex: 2))
        let firstGitTab = tabs.items[0]
        let sourceTab = tabs.items[1]
        let selectedGitTab = tabs.selected
        let sourceHistory = sourceTab.fileHistory
        selectedGitTab.selectionLog = .notCommitted

        tabs.switchToMode(.commits)
        #expect(tabs.selected === selectedGitTab)
        tabs.switchToMode(.files)
        #expect(tabs.selected === sourceTab)
        #expect(tabs.selected.fileHistory === sourceHistory)
        tabs.switchToMode(.commits)
        #expect(tabs.selected === selectedGitTab)
        #expect(firstGitTab.selectionLog == nil)
        #expect(tabs.selected.selectionLog?.id == Log.notCommitted.id)
        #expect(tabs.items.map(\.mode) == [.commits, .files, .commits])
    }

    @Test @MainActor func modesKeepIndependentSelectionsAndCloseOnlyVisibleTabs() throws {
        let tabs = RepositoryTabs(layout: .init(modes: [.commits, .files, .commits, .files], selectedIndex: 2,
                                                filePaths: [nil, "First.swift", nil, "Second.swift"]))
        #expect(tabs.showsGitTabs)
        let git = tabs.selected
        tabs.switchToMode(.files)
        #expect(!tabs.showsGitTabs)
        #expect(tabs.visibleTabs.map(\.filePath) == ["First.swift", "Second.swift"])
        tabs.move(by: 1)
        let second = tabs.selected
        #expect(second.filePath == "Second.swift")
        tabs.navigateToGit(.commit("abc"))
        #expect(tabs.selected === git)
        #expect(git.navigation == .commit("abc"))
        let data = try JSONEncoder().encode(tabs.layout)
        let restored = RepositoryTabs(layout: try JSONDecoder().decode(RepositoryTabs.Layout.self, from: data))
        restored.switchToMode(.files)
        #expect(restored.selected.filePath == "Second.swift")
        tabs.switchToMode(.files)
        #expect(tabs.selected === second)
        #expect(tabs.closeSelected())
        #expect(tabs.selected.filePath == "First.swift")
        #expect(tabs.closeSelected())
        #expect(tabs.selected.isEmptySource)
        #expect(!tabs.canClose)
        tabs.switchToMode(.commits)
        #expect(tabs.selected === git)
    }

    @Test @MainActor func openingFromGitNeverReplacesTheCommitTab() async throws {
        let repository = try await TestRepository.create()
        defer { repository.remove() }
        let tabs = RepositoryTabs(layout: .init(modes: [.commits], selectedIndex: 0))
        let git = tabs.selected
        git.selectionLog = .notCommitted
        tabs.openFile("example.swift", in: repository.url, using: .currentTab)
        let history = tabs.selectedPresentation.fileHistory
        defer { history.deactivate() }
        #expect(tabs.visibleTabs.map(\.filePath) == ["example.swift"])
        tabs.switchToMode(.commits)
        #expect(tabs.selected === git)
        #expect(git.selectionLog?.id == Log.notCommitted.id)
        #expect(!tabs.showsGitTabs)
    }

    @Test @MainActor func switchingToAClosedViewOpensOneNewTab() {
        let tabs = RepositoryTabs(layout: .init(modes: [.commits, .files], selectedIndex: 0))
        let gitTab = tabs.selected
        let oldSourceTab = tabs.items[1]
        tabs.close(oldSourceTab)

        tabs.switchToMode(.files)
        #expect(tabs.selected.mode == .files)
        #expect(tabs.selected !== oldSourceTab)
        let newSourceTab = tabs.selected
        tabs.switchToMode(.files)
        #expect(tabs.selected === newSourceTab)
        #expect(tabs.items.map(\.mode) == [.commits, .files])
        #expect(tabs.items[0] === gitTab)
    }

    @Test @MainActor func sourceFilesDefaultToNewTabsAndRestoreThroughSettings() throws {
        try withDefaults { defaults, _ in
            let key = PreferenceKey.sourceFileOpening.rawValue
            let preference = AppStorage(wrappedValue: SourceFileOpening.defaultValue, key, store: defaults)
            #expect(preference.wrappedValue == .newTab)
            preference.wrappedValue = .currentTab
            #expect(defaults.string(forKey: key) == SourceFileOpening.currentTab.rawValue)
            try SettingsReset.restore(in: defaults) {}
            #expect(defaults.object(forKey: key) == nil)
            let restored = AppStorage(wrappedValue: SourceFileOpening.defaultValue, key, store: defaults)
            #expect(restored.wrappedValue == .newTab)
        }
    }

    @Test @MainActor func repositoryTabLimitHasBoundsAndResetsToTwelve() throws {
        try withDefaults { defaults, _ in
            let key = PreferenceKey.repositoryTabLimit.rawValue
            let preference = AppStorage(wrappedValue: AppPreferences.defaultRepositoryTabLimit, key, store: defaults)
            #expect(preference.wrappedValue == 12)
            #expect(AppPreferences.boundedRepositoryTabLimit(Int.min) == 2)
            #expect(AppPreferences.boundedRepositoryTabLimit(Int.max) == 30)
            preference.wrappedValue = 18
            #expect(defaults.integer(forKey: key) == 18)
            try SettingsReset.restore(in: defaults) {}
            #expect(defaults.object(forKey: key) == nil)
        }
    }

    @Test @MainActor func goingPastTheDefaultTabLimitClosesTheOldestEvenIfRecentlySelected() {
        let tabs = RepositoryTabs(layout: .init(modes: [.commits, .files], selectedIndex: 0))
        let oldest = tabs.selected
        for _ in 0..<10 { tabs.add(mode: .commits) }
        let expected = tabs.items.dropFirst().map(\.id)
        tabs.select(oldest)

        tabs.add(mode: .commits)

        #expect(tabs.items.count == 12)
        #expect(tabs.items.dropLast().map(\.id) == expected)
        #expect(tabs.selected === tabs.items.last)
    }

    @Test @MainActor func restoringAndLoweringTheLimitKeepsTheNewestTabsInEachRepository() throws {
        let workspace = WorkspaceRepositoryTabs()
        let modes = Array(repeating: RepositoryBrowseMode.files, count: 5)
        let paths: [String?] = (0..<5).map { "File\($0).swift" }
        workspace.setTabLimit(4)
        workspace.restore([
            "/first": .init(modes: modes, selectedIndex: 3, filePaths: paths),
            "/second": .init(modes: modes, selectedIndex: 0, filePaths: paths),
        ])

        let first = try #require(workspace.tabs(for: "/first"))
        let second = try #require(workspace.tabs(for: "/second"))
        #expect(first.items.map(\.filePath) == Array(paths.suffix(4)))
        #expect(first.selected.filePath == "File3.swift")
        #expect(second.selected.filePath == "File1.swift")
        workspace.setTabLimit(2)
        #expect(first.items.map(\.filePath) == Array(paths.suffix(2)))
        #expect(second.items.map(\.filePath) == Array(paths.suffix(2)))
        #expect(first.selected.filePath == "File3.swift")
        #expect(second.selected.filePath == "File3.swift")
        workspace.open("/third", mode: .commits)
        let third = try #require(workspace.tabs(for: "/third"))
        third.add(mode: .files)
        third.add(mode: .files)
        #expect(third.items.map(\.mode) == [.files, .files])
    }

    @Test @MainActor func fileTabsShareOneBrowserAndRestoreTheirPathsWithoutLoading() throws {
        let directory = URL(fileURLWithPath: "/projects/source")
        let legacyLayout = Data(#"{"modes":["commits","files"],"selectedIndex":1}"#.utf8)
        let layout = try JSONDecoder().decode(RepositoryTabs.Layout.self, from: legacyLayout)
        let limit = AppPreferences.repositoryTabLimitRange.upperBound
        let tabs = RepositoryTabs(layout: layout, tabLimit: limit)
        let sourceTab = tabs.selected
        #expect(sourceTab.filePath == nil)

        tabs.openFile("Folder0/Example.swift", in: directory, using: .newTab)
        let sharedBrowser = tabs.selectedPresentation
        let sharedHistory = sharedBrowser.fileHistory
        let sharedSession = sharedBrowser.session
        for index in 1..<300 {
            tabs.openFile("Folder\(index)/Example.swift", in: directory, using: .newTab)
            #expect(tabs.selectedPresentation.fileHistory === sharedHistory)
            #expect(tabs.selectedPresentation.session === sharedSession)
        }
        #expect(tabs.items.count == limit)
        #expect(tabs.items.allSatisfy { !$0.isLoaded })
        let oldestRetained = try #require(tabs.items.first)
        #expect(oldestRetained.filePath == "Folder270/Example.swift")
        #expect(tabs.title(for: oldestRetained) == "Example.swift")
        tabs.openFile("Folder270/Example.swift", in: directory, using: .newTab)
        #expect(tabs.selected === oldestRetained)
        #expect(tabs.items.count == limit)

        let saved = try JSONEncoder().encode(tabs.layout)
        let restoredLayout = try JSONDecoder().decode(RepositoryTabs.Layout.self, from: saved)
        let restored = RepositoryTabs(layout: restoredLayout, tabLimit: limit)
        #expect(restored.layout == tabs.layout)
        #expect(restored.selected.filePath == "Folder270/Example.swift")
        #expect(!restored.isLoaded)

        tabs.add(mode: .commits)
        for tab in tabs.items.filter({ $0.filePath != nil }) { tabs.close(tab) }
        #expect(!tabs.isLoaded)
    }

    @Test @MainActor func previewCountsTowardTheLimitAndReusesItsSlot() async throws {
        let repository = try await TestRepository.create()
        defer { repository.remove() }
        let tabs = RepositoryTabs(layout: .init(modes: [.files, .commits], selectedIndex: 0,
                                                filePaths: ["Pinned.swift", nil]), tabLimit: 2)
        let gitTab = tabs.items[1]

        tabs.previewFile("First.swift")
        let preview = tabs.selected
        #expect(tabs.items.map(\.id) == [gitTab.id, preview.id])
        tabs.previewFile("example.swift")
        #expect(tabs.items.map(\.id) == [gitTab.id, preview.id])
        #expect(tabs.selected.filePath == "example.swift")

        tabs.openFile("example.swift", in: repository.url, using: .currentTab)
        defer { tabs.selectedPresentation.fileHistory.deactivate() }
        #expect(tabs.items.map(\.id) == [gitTab.id, preview.id])
        #expect(tabs.selected === preview)
        #expect(!preview.isPreview)
    }

    @Test @MainActor func previewsReuseOneSlotAndStayOutOfTheSavedLayout() throws {
        let directory = URL(fileURLWithPath: "/projects/source")
        let tabs = RepositoryTabs(layout: .init(modes: [.commits, .files], selectedIndex: 1,
                                                filePaths: [nil, "Original.swift"]))
        let original = tabs.selected
        let presentation = tabs.selectedPresentation
        let initialLayout = tabs.layout

        tabs.previewFile("First.swift")
        let preview = tabs.selected
        #expect(preview.isPreview)
        #expect(tabs.selectedPresentation === presentation)
        for index in 0..<100 { tabs.previewFile("File\(index).swift") }
        #expect(tabs.items.count == 3)
        #expect(tabs.selected === preview)
        #expect(preview.filePath == "File99.swift")
        #expect(tabs.layout == initialLayout)

        tabs.openFile("File99.swift", in: directory, using: .newTab)
        #expect(tabs.selected === preview)
        #expect(!preview.isPreview)
        #expect(tabs.layout.filePaths?[2] == "File99.swift")

        tabs.previewFile("Second.swift")
        let another = tabs.selected
        tabs.previewFile("File99.swift")
        #expect(tabs.selected === preview)
        #expect(!tabs.items.contains { $0 === another })
        tabs.select(original)
        tabs.previewFile("Third.swift")
        #expect(tabs.closeSelected())
        #expect(tabs.selected === original)
    }

    @Test @MainActor func keepingPreviewPreservesTheTabWhenPreviewingAnotherFile() {
        let tabs = RepositoryTabs(layout: .init(modes: [.files], selectedIndex: 0), tabLimit: 3)
        tabs.previewFile("First.swift")
        let first = tabs.selected
        let presentation = tabs.selectedPresentation

        tabs.keepPreview(first)
        #expect(tabs.selected === first)
        #expect(tabs.selectedPresentation === presentation)
        #expect(!first.isPreview)
        #expect(tabs.layout.filePaths == ["First.swift"])

        tabs.previewFile("Second.swift")
        #expect(tabs.items.count == 2)
        #expect(tabs.items.first === first)
        #expect(first.filePath == "First.swift")
        #expect(tabs.selected.isPreview)
        #expect(tabs.selected.filePath == "Second.swift")
    }

    @Test @MainActor func theFirstFileReusesTheEmptySourceTab() {
        let directory = URL(fileURLWithPath: "/projects/source")
        let tabs = RepositoryTabs(layout: .init(modes: [.commits], selectedIndex: 0), tabLimit: 2)
        let gitTab = tabs.selected
        tabs.switchToMode(.files)
        let sourceTab = tabs.selected

        tabs.previewFile("README.md")
        #expect(tabs.items.map(\.id) == [gitTab.id, sourceTab.id])
        #expect(tabs.selected === sourceTab)
        #expect(sourceTab.filePath == "README.md")
        #expect(sourceTab.isPreview)

        tabs.openFile("README.md", in: directory, using: .newTab)
        #expect(tabs.items.map(\.id) == [gitTab.id, sourceTab.id])
        #expect(!sourceTab.isPreview)
        #expect(tabs.layout.filePaths == [nil, "README.md"])
        tabs.switchToMode(.commits)
        tabs.switchToMode(.files)
        #expect(tabs.selected === sourceTab)
    }

    @Test @MainActor func restoredFileTabsReplaceAnEmptySourceTabFromAnOlderLayout() {
        let tabs = RepositoryTabs(layout: .init(modes: [.commits, .files, .files, .files], selectedIndex: 1,
                                                filePaths: [nil, nil, "README.md", "Package.swift"]))
        #expect(tabs.items.map(\.filePath) == [nil, "README.md", "Package.swift"])
        #expect(tabs.selected.filePath == "README.md")
    }

    @Test @MainActor func closingTheOnlyPreviewReturnsToTheSourceBrowser() {
        let tabs = RepositoryTabs(layout: .init(modes: [.files], selectedIndex: 0))
        let sourceTab = tabs.selected
        tabs.previewFile("README.md")
        #expect(tabs.items.count == 1)
        #expect(tabs.closeSelected())
        #expect(tabs.selected === sourceTab)
        #expect(sourceTab.isEmptySource)
        #expect(!sourceTab.isPreview)
        #expect(!tabs.canClose)
    }

    @Test @MainActor func openingSourceFilesInPlaceReusesTheSelectedTab() async throws {
        let repository = try await TestRepository.create()
        defer { repository.remove() }
        try repository.write("Other.txt", "other\n")
        let tabs = RepositoryTabs(layout: .init(modes: [.commits, .files], selectedIndex: 1))
        let sourceTab = tabs.selected
        let fileHistory = tabs.selectedPresentation.fileHistory
        defer { fileHistory.deactivate() }
        tabs.previewFile("example.swift")
        tabs.openFile("example.swift", in: repository.url, using: .currentTab)
        #expect(tabs.selected === sourceTab)
        #expect(!sourceTab.isPreview)
        tabs.openFile("Other.txt", in: repository.url, using: .currentTab)
        #expect(tabs.items.count == 2)
        #expect(tabs.selected === sourceTab)
        #expect(tabs.selectedPresentation.fileHistory.selectedPath == "Other.txt")

        tabs.openFile("example.swift", in: repository.url, using: .newTab)
        let fileTab = tabs.selected
        tabs.openFile("Other.txt", in: repository.url, using: .currentTab)
        #expect(tabs.items.count == 3)
        #expect(tabs.selected === fileTab)
        #expect(fileTab.filePath == "Other.txt")
        #expect(fileHistory.selectedPath == "Other.txt")
        await fileHistory.content.readTask?.value
        if case .text(let document) = fileHistory.content.state {
            #expect(document.text == "other\n")
        } else {
            Issue.record("The active file tab did not load the replacement file.")
        }
    }

    @Test @MainActor func repositoryShortcutsKeepTheLastTabForWindowClosing() throws {
        let tabs = RepositoryTabs(layout: .init(modes: [.commits, .files, .commits], selectedIndex: 0))
        let key: (String, NSEvent.ModifierFlags) throws -> NSEvent = { character, modifiers in
            // Shift turns the bracket keys into braces, so those events carry the bracket key codes.
            let keyCode: UInt16 = ["[": 33, "{": 33, "]": 30, "}": 30][character] ?? 0
            return try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                                timestamp: 0, windowNumber: 0, context: nil, characters: character,
                                                charactersIgnoringModifiers: character, isARepeat: false, keyCode: keyCode))
        }
        let handle = { (event: NSEvent) in tabs.handleShortcut(event) { tabs.add(mode: .commits) } }
        #expect(!handle(try key("\t", .control)))
        #expect(!handle(try key("\u{19}", [.control, .shift])))
        #expect(!handle(try key("]", .command)))
        #expect(handle(try key("}", [.command, .shift])))
        #expect(tabs.selectedIndex == 2)
        #expect(handle(try key("{", [.command, .shift])))
        #expect(tabs.selectedIndex == 0)
        #expect(handle(try key("t", .command)))
        let close = try key("w", .command)
        #expect(tabs.items.count == 4)
        #expect(handle(close))
        #expect(handle(close))
        #expect(tabs.items.count == 2)
        #expect(tabs.visibleTabs.count == 1)
        #expect(!handle(close))
    }

    @Test func defaultSessionRestorationAndFontSize() {
        withDefaults { defaults, _ in
            #expect(AppPreferences.restoresSession(in: defaults))
            #expect(AppPreferences.codeFontSize(in: defaults) == 12)
            defaults.set(false, forKey: PreferenceKey.restoreSession.rawValue)
            #expect(!AppPreferences.restoresSession(in: defaults))
        }
    }

    @MainActor
    @Test func toolbarDefaultsToIconsAndTextAndPreservesAnExplicitChoice() {
        withDefaults { defaults, _ in
            let key = PreferenceKey.toolbarLabelStyle.rawValue
            let preference = AppStorage(wrappedValue: AppPreferences.defaultToolbarLabelStyle, key, store: defaults)
            #expect(preference.wrappedValue == .titleAndIcon)
            preference.wrappedValue = .iconOnly
            let restored = AppStorage(wrappedValue: AppPreferences.defaultToolbarLabelStyle, key, store: defaults)
            #expect(restored.wrappedValue == .iconOnly)
        }
    }

    @MainActor
    @Test func browseModeToolbarButtonsFollowDisplayModeAndKeepSelectionOnReclick() async throws {
        #expect(NSImage(named: "git.mark") != nil)
        let state = BrowseModeToolbarTestState()
        let controller = NSHostingController(rootView: BrowseModeToolbarTestView(state: state))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 180),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(150))

        let toolbar = try #require(window.toolbar)
        let gitItem = try #require(toolbar.items.first { $0.itemIdentifier.rawValue == RepositoryBrowseMode.commits.toolbarIdentifier })
        let sourceItem = try #require(toolbar.items.first { $0.itemIdentifier.rawValue == RepositoryBrowseMode.files.toolbarIdentifier })
        #expect(gitItem.isBordered)
        #expect(sourceItem.isBordered)
        #expect(gitItem.label == RepositoryBrowseMode.commits.title)
        #expect(sourceItem.label == RepositoryBrowseMode.files.title)

        for displayMode in [NSToolbar.DisplayMode.iconOnly, .iconAndLabel, .iconOnly] {
            toolbar.displayMode = displayMode
            try await Task.sleep(for: .milliseconds(100))
            let currentGit = try #require(toolbar.items.first { $0.itemIdentifier.rawValue == RepositoryBrowseMode.commits.toolbarIdentifier })
            let currentSource = try #require(toolbar.items.first { $0.itemIdentifier.rawValue == RepositoryBrowseMode.files.toolbarIdentifier })
            #expect(currentGit === gitItem)
            #expect(currentSource === sourceItem)
            #expect(currentGit.label == RepositoryBrowseMode.commits.title)
            #expect(currentSource.label == RepositoryBrowseMode.files.title)
        }

        // Clicking the active toggle must keep it selected.
        try clickToolbarItem(gitItem, in: window)
        try await Task.sleep(for: .milliseconds(100))
        #expect(state.mode == .commits)

        // Clicking the inactive toggle switches modes.
        try clickToolbarItem(sourceItem, in: window)
        try await Task.sleep(for: .milliseconds(100))
        #expect(state.mode == .files)

        // Re-clicking the newly active toggle keeps it selected.
        try clickToolbarItem(sourceItem, in: window)
        try await Task.sleep(for: .milliseconds(100))
        #expect(state.mode == .files)
    }

    @MainActor
    private func clickToolbarItem(_ item: NSToolbarItem, in window: NSWindow) throws {
        let view = try #require(item.view)
        let rect = view.convert(view.bounds, to: nil)
        let point = NSPoint(x: rect.midX, y: rect.midY)
        let timestamp = ProcessInfo.processInfo.systemUptime
        let down = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: point,
            modifierFlags: [],
            timestamp: timestamp,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        ))
        let up = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: point,
            modifierFlags: [],
            timestamp: timestamp + 0.02,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 2,
            clickCount: 1,
            pressure: 0
        ))
        window.sendEvent(down)
        window.sendEvent(up)
    }

    @MainActor
    @Test func launchAtLoginIsRegisteredOnceAndDoesNotOverrideLaterOptOut() throws {
        try withDefaults { defaults, _ in
            var registrations = 0
            try LaunchAtLoginPreferences.configureDefault(in: defaults, status: .notRegistered) { registrations += 1 }
            #expect(registrations == 1)
            #expect(defaults.bool(forKey: PreferenceKey.launchAtLoginConfigured.rawValue))
            try LaunchAtLoginPreferences.configureDefault(in: defaults, status: .notRegistered) { registrations += 1 }
            #expect(registrations == 1)
        }
        try withDefaults { defaults, _ in
            LaunchAtLoginPreferences.rememberUserChoice(in: defaults)
            var registrations = 0
            try LaunchAtLoginPreferences.configureDefault(in: defaults, status: .notRegistered) { registrations += 1 }
            #expect(registrations == 0)
        }
    }

    @MainActor
    @Test func existingLoginItemsAndPendingApprovalDoNotRegisterAgain() throws {
        for status in [SMAppService.Status.enabled, .requiresApproval] {
            try withDefaults { defaults, _ in
                var registrations = 0
                try LaunchAtLoginPreferences.configureDefault(in: defaults, status: status) { registrations += 1 }
                #expect(registrations == 0)
                #expect(defaults.bool(forKey: PreferenceKey.launchAtLoginConfigured.rawValue))
            }
        }
    }

    @MainActor
    @Test func unsuccessfulLoginRegistrationCanRetryOnNextLaunch() throws {
        enum RegistrationError: Error { case unavailable }
        try withDefaults { defaults, _ in
            #expect(throws: RegistrationError.self) {
                try LaunchAtLoginPreferences.configureDefault(in: defaults, status: .notRegistered) {
                    throw RegistrationError.unavailable
                }
            }
            #expect(!defaults.bool(forKey: PreferenceKey.launchAtLoginConfigured.rawValue))
            try LaunchAtLoginPreferences.configureDefault(in: defaults, status: .notFound) {}
            #expect(!defaults.bool(forKey: PreferenceKey.launchAtLoginConfigured.rawValue))
        }
    }

    @MainActor
    @Test func diffFileExpansionDefaultsToCollapsedAndPersistsTheSelectedMode() {
        withDefaults { defaults, _ in
            let key = PreferenceKey.diffFileExpansion.rawValue
            let preference = AppStorage(wrappedValue: AppPreferences.defaultDiffFileExpansion, key, store: defaults)
            #expect(!preference.wrappedValue.isExpanded)
            preference.wrappedValue = .expanded
            #expect(defaults.string(forKey: key) == "expanded")
            let restored = AppStorage(wrappedValue: AppPreferences.defaultDiffFileExpansion, key, store: defaults)
            #expect(restored.wrappedValue.isExpanded)
            restored.wrappedValue = .collapsed
            #expect(!restored.wrappedValue.isExpanded)
            #expect(defaults.string(forKey: key) == "collapsed")
        }
    }

    @Test func fontSizeIsBoundedAndPreservesValidChoices() {
        withDefaults { defaults, _ in
            for (saved, expected) in [(8.0, 11.0), (16.0, 16.0), (26.0, 18.0), (.nan, 12.0)] {
                defaults.set(saved, forKey: PreferenceKey.codeFontSize.rawValue)
                #expect(AppPreferences.codeFontSize(in: defaults) == CGFloat(expected))
            }
        }
    }

    @Test func explicitLanguageAndAutomaticUseOnlyApplicationDefaults() {
        withDefaults { defaults, name in
            InterfaceLanguage.simplifiedChinese.apply(to: defaults)
            #expect(defaults.stringArray(forKey: "AppleLanguages") == ["zh-Hans"])
            InterfaceLanguage.english.apply(to: defaults)
            #expect(defaults.stringArray(forKey: "AppleLanguages") == ["en"])
            InterfaceLanguage.automatic.apply(to: defaults)
            #expect(defaults.persistentDomain(forName: name)?["AppleLanguages"] == nil)
        }
    }

    @Test func supportedLanguagesMatchBundledTranslations() {
        let expected: Set<String> = ["en", "zh-Hans", "zh-Hant", "ja", "ko", "fr", "es", "ru"]
        #expect(Set(InterfaceLanguage.allCases.filter { $0 != .automatic }.map(\.rawValue)) == expected)
    }

    @Test func repositoryDisplayNameDefaultsToFolderAndDoesNotChangeRepositoryIdentity() {
        let repository = WorkspaceEntry(url: URL(fileURLWithPath: "/projects/FoldGit"))
        let original = repository
        var names = RepositoryDisplayNames.decode(PreferenceDefaults.repositoryDisplayNames)
        #expect(names.displayName(for: repository) == "FoldGit")
        #expect(names.customName(for: repository) == nil)

        names.setName("  FoldGit 客户端 \n", for: repository)
        #expect(names.displayName(for: repository) == "FoldGit 客户端")
        #expect(repository == original)
        #expect(repository.url.lastPathComponent == "FoldGit")
    }

    @Test func repositoryDisplayNamesPersistByPathAcrossRediscovery() throws {
        try withDefaults { defaults, _ in
            let first = WorkspaceEntry(url: URL(fileURLWithPath: "/projects/work/client"))
            let second = WorkspaceEntry(url: URL(fileURLWithPath: "/projects/personal/client"))
            var names = RepositoryDisplayNames()
            names.setName("工作项目", for: first)
            names.setName("个人项目", for: second)
            defaults.set(try JSONEncoder().encode(names), forKey: PreferenceKey.repositoryDisplayNames.rawValue)

            let data = try #require(defaults.data(forKey: PreferenceKey.repositoryDisplayNames.rawValue))
            let restored = RepositoryDisplayNames.decode(data)
            let rediscovered = WorkspaceEntry(url: first.url.appendingPathComponent("."))
            #expect(restored.displayName(for: rediscovered) == "工作项目")
            #expect(restored.displayName(for: second) == "个人项目")
            #expect(restored == names)
        }
    }

    @Test func repositoryDisplayNameCanBeRenamedAndResetWithoutAffectingOtherRepositories() {
        let repository = WorkspaceEntry(url: URL(fileURLWithPath: "/projects/FoldGit"))
        let other = WorkspaceEntry(url: URL(fileURLWithPath: "/projects/other"))
        var names = RepositoryDisplayNames()
        names.setName("其他项目", for: other)
        for reset in ["", " \n\t", "FoldGit"] {
            names.setName("原名称", for: repository)
            names.setName("新名称", for: repository)
            #expect(names.displayName(for: repository) == "新名称")
            names.setName(reset, for: repository)
            #expect(names.customName(for: repository) == nil)
            #expect(names.displayName(for: repository) == "FoldGit")
            #expect(names.displayName(for: other) == "其他项目")
        }
    }

    @Test func commitPrefixPreservesDescriptionBodyScopeAndBreakingMarker() {
        let body = "修复登录失败\n\n保留详细说明\n\nRefs: #123"
        #expect(CommitMessageSnippet.applying("fix: ", to: body) == "fix: " + body)
        #expect(CommitMessageSnippet.applying("fix: ", to: "feat(auth)!: " + body) == "fix(auth)!: " + body)
        #expect(CommitMessageSnippet.applying("docs: ", to: "fix: " + body) == "docs: " + body)
        #expect(CommitMessageSnippet.applying("fix: ", to: "fix: " + body) == "fix: " + body)
        #expect(CommitMessageSnippet.applying("fix: ", to: "") == "fix: ")
    }

    @Test func customSnippetsKeepTheirOriginalReplacementBehavior() {
        #expect(CommitMessageSnippet.applying("[fix] ", to: "原来的内容") == "[fix] ")
        #expect(CommitMessageSnippet.applying("自定义完整提交信息", to: "fix: 原来的内容") == "自定义完整提交信息")
    }

    @Test func legacyDefaultSnippetsMigrateAcrossInterfaceLanguages() throws {
        try withDefaults { defaults, _ in
            let key = PreferenceKey.commitMessageSnippet.rawValue
            let original = ["Tweaks", "Remove unused code", "Fix lint warnings"]
            for language in Bundle.main.localizations {
                let url = try #require(Bundle.main.url(forResource: language, withExtension: "lproj"))
                let bundle = try #require(Bundle(url: url))
                let previous = original.map { bundle.localizedString(forKey: $0, value: nil, table: nil) }
                defaults.set(try JSONEncoder().encode(previous), forKey: key)
                PreferenceDefaults.migrateLegacyCommitMessageSnippets(in: defaults)
                #expect(defaults.object(forKey: key) == nil)
            }
        }
    }

    @Test func snippetMigrationPreservesCustomListsEmptyListsAndUnreadableData() throws {
        try withDefaults { defaults, _ in
            let key = PreferenceKey.commitMessageSnippet.rawValue
            for snippets in [["[fix] ", "[feat] "], ["Tweaks", "自定义短语"], [], CommitMessageSnippet.defaultPrefixes] {
                let saved = try JSONEncoder().encode(snippets)
                defaults.set(saved, forKey: key)
                PreferenceDefaults.migrateLegacyCommitMessageSnippets(in: defaults)
                #expect(defaults.data(forKey: key) == saved)
            }
            let unreadable = Data("invalid JSON".utf8)
            defaults.set(unreadable, forKey: key)
            PreferenceDefaults.migrateLegacyCommitMessageSnippets(in: defaults)
            #expect(defaults.data(forKey: key) == unreadable)
        }
    }

    @Test func defaultQuickInputShowsOnlyThreePrefixes() {
        let entries = CommitMessageSnippetEntry.decode(PreferenceDefaults.commitMessageSnippetEntries)
        #expect(entries.map(\.text) == CommitMessageSnippet.defaultPrefixes)
        #expect(entries.filter(\.isFavorite).map(\.text) == ["fix: ", "feat: ", "docs: "])
    }

    @Test func snippetEntriesMigrateCustomTextDuplicatesAndEmptyLists() throws {
        try withDefaults { defaults, _ in
            let oldKey = PreferenceKey.commitMessageSnippet.rawValue
            let newKey = PreferenceKey.commitMessageSnippetEntries.rawValue
            for snippets in [["[fix] ", "[fix] ", "自定义短语\n第二行", "build: "], []] {
                defaults.removeObject(forKey: newKey)
                let original = try JSONEncoder().encode(snippets)
                defaults.set(original, forKey: oldKey)
                PreferenceDefaults.migrateCommitMessageSnippetEntries(in: defaults)
                let saved = try #require(defaults.data(forKey: newKey))
                let entries = try JSONDecoder().decode([CommitMessageSnippetEntry].self, from: saved)
                #expect(entries.map(\.text) == snippets)
                #expect(entries.filter(\.isFavorite).map(\.text) == Array(snippets.prefix(3)))
                #expect(Set(entries.map(\.id)).count == entries.count)
                #expect(defaults.data(forKey: oldKey) == original)
            }
        }
    }

    @Test func snippetMigrationKeepsSavedEditsFavoritesAndDeletedEntries() throws {
        try withDefaults { defaults, _ in
            let newKey = PreferenceKey.commitMessageSnippetEntries.rawValue
            let entry = CommitMessageSnippetEntry(text: "自定义快捷输入 ", isFavorite: false)
            let saved = try JSONEncoder().encode([entry])
            defaults.set(saved, forKey: newKey)
            defaults.set(PreferenceDefaults.commitMessageSnippets, forKey: PreferenceKey.commitMessageSnippet.rawValue)
            PreferenceDefaults.migrateCommitMessageSnippetEntries(in: defaults)
            #expect(defaults.data(forKey: newKey) == saved)
            #expect(CommitMessageSnippetEntry.decode(saved) == [entry])

            let empty = try JSONEncoder().encode([CommitMessageSnippetEntry]())
            defaults.set(empty, forKey: newKey)
            PreferenceDefaults.migrateCommitMessageSnippetEntries(in: defaults)
            #expect(defaults.data(forKey: newKey) == empty)
        }
    }

    @Test func snippetEntryMigrationLeavesUnreadableLegacyDataUntouched() {
        withDefaults { defaults, _ in
            let invalid = Data("invalid JSON".utf8)
            defaults.set(invalid, forKey: PreferenceKey.commitMessageSnippet.rawValue)
            PreferenceDefaults.migrateCommitMessageSnippetEntries(in: defaults)
            #expect(defaults.data(forKey: PreferenceKey.commitMessageSnippet.rawValue) == invalid)
            #expect(defaults.object(forKey: PreferenceKey.commitMessageSnippetEntries.rawValue) == nil)
        }
    }
}

@MainActor
struct CommitTimePresentationTests {
    private let now = Date(timeIntervalSince1970: 1_730_678_400) // 2024-11-04 00:00:00 UTC
    private let utc = TimeZone(secondsFromGMT: 0)!

    @Test func hybridUsesElapsedSevenDaysAndShowsFutureDatesExactly() {
        for (age, absolute) in [(0.0, false), (604_799.0, false), (604_800.0, true), (604_801.0, true), (-1.0, true)] {
            let result = CommitTimeFormatter.display(now.addingTimeInterval(-age), mode: .hybrid, now: now,
                                                     locale: Locale(identifier: "en"), timeZone: utc)
            #expect(result.isAbsolute == absolute)
            #expect(result.tooltip.hasSuffix("UTC+00:00"))
        }
    }

    @Test func explicitModesIgnoreAgeAndRelativeTimesAreLocalized() {
        for age: Double in [-3600, 0, 3600, 604_800, 400 * 86_400] {
            let date = now.addingTimeInterval(-age)
            let absolute = CommitTimeFormatter.display(date, mode: .absolute, now: now, locale: Locale(identifier: "en"), timeZone: utc)
            let relative = CommitTimeFormatter.display(date, mode: .relative, now: now, locale: Locale(identifier: "en"), timeZone: utc)
            #expect(absolute.isAbsolute)
            #expect(!relative.isAbsolute)
            #expect(relative.text != absolute.text)
            #expect(relative.tooltip == absolute.tooltip)
        }
        let english = CommitTimeFormatter.display(now.addingTimeInterval(-3600), mode: .relative, now: now, locale: Locale(identifier: "en"), timeZone: utc)
        let chinese = CommitTimeFormatter.display(now.addingTimeInterval(-3600), mode: .relative, now: now, locale: Locale(identifier: "zh-Hans"), timeZone: utc)
        #expect(english.text == "1 hour ago")
        #expect(chinese.text.contains("前"))
        #expect(CommitTimeFormatter.display(now.addingTimeInterval(3600), mode: .relative, now: now, locale: Locale(identifier: "en"), timeZone: utc).text == "in 1 hour")
        #expect(!CommitTimeFormatter.display(now, mode: .relative, now: now, locale: Locale(identifier: "en"), timeZone: utc).text.isEmpty)
    }

    @Test func absoluteTimesUseGregorianCalendarYearAndHistoricalOffsets() throws {
        let date = try Date("2021-01-01T00:00:00Z", strategy: .iso8601)
        let result = CommitTimeFormatter.display(date, mode: .absolute, now: now,
            locale: Locale(identifier: "th_TH@calendar=buddhist"), timeZone: TimeZone(secondsFromGMT: 8 * 3600)!)
        #expect(result.text == "2021-01-01 08:00:00")
        #expect(result.tooltip == "2021-01-01 08:00:00 UTC+08:00")
        let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let before = try Date("2024-03-10T09:59:59Z", strategy: .iso8601)
        let after = before.addingTimeInterval(1)
        #expect(CommitTimeFormatter.display(before, mode: .absolute, now: now, locale: .init(identifier: "en"), timeZone: zone).tooltip == "2024-03-10 01:59:59 UTC−08:00")
        #expect(CommitTimeFormatter.display(after, mode: .absolute, now: now, locale: .init(identifier: "en"), timeZone: zone).tooltip == "2024-03-10 03:00:00 UTC−07:00")
        #expect(CommitTimeFormatter.display(now.addingTimeInterval(-604_800), mode: .hybrid, now: now, locale: .init(identifier: "en"), timeZone: zone).isAbsolute)
    }

    @Test func timeModeDefaultsPersistsAndResetsWithAppearanceSettings() throws {
        let name = "FoldGit.CommitTime.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(AppPreferences.commitTimeDisplayMode(in: defaults) == .hybrid)
        let preference = AppStorage(wrappedValue: AppPreferences.defaultCommitTimeDisplayMode, PreferenceKey.commitTimeDisplayMode.rawValue, store: defaults)
        for mode in CommitTimeDisplayMode.allCases {
            preference.wrappedValue = mode
            #expect(defaults.string(forKey: PreferenceKey.commitTimeDisplayMode.rawValue) == mode.rawValue)
            #expect(AppPreferences.commitTimeDisplayMode(in: UserDefaults(suiteName: name)!) == mode)
        }
        #expect(SettingsReset.preferenceKeys.contains(.commitTimeDisplayMode))
        try SettingsReset.restore(in: defaults) {}
        #expect(AppPreferences.commitTimeDisplayMode(in: defaults) == .hybrid)
    }
}

@MainActor
struct CommitTimeLiveTests {
    @Test func sharedClockStopsForAbsoluteAndRefreshesTheSevenDayBoundary() throws {
        let name = "FoldGit.CommitClock.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let clock = CommitTimeClock(defaults: defaults)
        #expect(clock.isTicking)
        defaults.set("absolute", forKey: PreferenceKey.commitTimeDisplayMode.rawValue)
        clock.refresh()
        #expect(!clock.isTicking)
        defaults.set("hybrid", forKey: PreferenceKey.commitTimeDisplayMode.rawValue)
        let date = Date(timeIntervalSince1970: 1_730_678_400)
        clock.refresh(now: date.addingTimeInterval(604_799))
        #expect(clock.isTicking)
        #expect(!CommitTimeDisplayMode.hybrid.usesAbsoluteTime(for: date, now: clock.now))
        clock.refresh(now: date.addingTimeInterval(604_800))
        #expect(CommitTimeDisplayMode.hybrid.usesAbsoluteTime(for: date, now: clock.now))
    }

    @Test func twoOpenWindowsFollowTimeModeChangesAndKeepExactTextReadable() async throws {
        let name = "FoldGit.CommitTimeWindows.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let commit = Commit(hash: "abc1234", parentHashes: [], author: "Developer", authorEmail: "dev@example.com",
                            authorDate: "2021-01-01T00:00:00Z", title: "Commit", body: "", branches: [], tags: [])
        var english = ""
        var chinese = ""
        let first = NSHostingView(rootView: CommitTimePreferenceProbe(commit: commit) { english = $0 }
            .environment(\.locale, Locale(identifier: "en")) .defaultAppStorage(defaults))
        let second = NSHostingView(rootView: CommitTimePreferenceProbe(commit: commit) { chinese = $0 }
            .environment(\.locale, Locale(identifier: "zh-Hans")) .defaultAppStorage(defaults))
        let windows = [first, second].map { view in
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 60), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            window.orderBack(nil)
            return window
        }
        defer { windows.forEach { $0.close() } }
        try await Task.sleep(for: .milliseconds(150))
        #expect(english.count == 19 && english == chinese)
        defaults.set("relative", forKey: PreferenceKey.commitTimeDisplayMode.rawValue)
        try await Task.sleep(for: .milliseconds(150))
        #expect(english.contains("ago"))
        #expect(chinese.contains("前"))
        defaults.set("absolute", forKey: PreferenceKey.commitTimeDisplayMode.rawValue)
        try await Task.sleep(for: .milliseconds(150))
        #expect(english.count == 19 && english == chinese)
        #expect(first.fittingSize.width <= 260 && second.fittingSize.width <= 260)
    }
}

@MainActor
@Observable private final class BrowseModeToolbarTestState {
    var mode: RepositoryBrowseMode = .commits
}

private struct BrowseModeToolbarTestView: View {
    let state: BrowseModeToolbarTestState

    var body: some View {
        Color.clear
            .frame(width: 640, height: 120)
            .toolbar {
                ToolbarItem(id: RepositoryBrowseMode.commits.toolbarIdentifier, placement: .primaryAction) {
                    BrowseModeToolbarButton(mode: .commits, isSelected: state.mode == .commits) {
                        state.mode = .commits
                    }
                }
                ToolbarItem(id: RepositoryBrowseMode.files.toolbarIdentifier, placement: .primaryAction) {
                    BrowseModeToolbarButton(mode: .files, isSelected: state.mode == .files) {
                        state.mode = .files
                    }
                }
            }
    }
}

private struct CommitTimePreferenceProbe: View {
    let commit: Commit
    let changed: (String) -> Void
    @AppStorage(PreferenceKey.commitTimeDisplayMode.rawValue) private var mode = AppPreferences.defaultCommitTimeDisplayMode
    @Environment(\.locale) private var locale

    var body: some View {
        let display = CommitTimeFormatter.display(commit.date!, mode: mode, now: CommitTimeClock.shared.now,
                                                 locale: locale, timeZone: .current)
        CommitTimeView(commit: commit)
            .onChange(of: display.text, initial: true) { _, value in changed(value) }
    }
}
