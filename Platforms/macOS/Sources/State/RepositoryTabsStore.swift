import AppKit
import FoldGitCore
import Foundation
import Observation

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
    var pendingCommitHash: String? = nil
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
