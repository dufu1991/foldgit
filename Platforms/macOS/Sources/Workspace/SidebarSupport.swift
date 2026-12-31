import FoldGitCore
import SwiftUI

/// A request from outside the sidebar to start adding a repository.
struct SidebarRequest: Equatable {
    enum Kind: Equatable {
        case open, clone
        case locate(WorkspaceEntry)
        case remove(WorkspaceEntry)
    }
    let kind: Kind
    let id = UUID()
}

/// Sidebar edits share one undo target; the sidebar contents live in user defaults behind a binding.
@MainActor
final class SidebarUndo {
    static let shared = SidebarUndo()

    static func apply(_ folders: [WorkspaceEntry], to binding: Binding<[WorkspaceEntry]>,
                      manager: UndoManager?, actionName: String) {
        let previous = binding.wrappedValue
        binding.wrappedValue = folders
        manager?.registerUndo(withTarget: shared) { _ in
            MainActor.assumeIsolated {
                apply(previous, to: binding, manager: manager, actionName: actionName)
            }
        }
        manager?.setActionName(actionName)
    }
}

struct RepositoryNamingTarget: Identifiable {
    let repository: WorkspaceEntry
    var id: URL { repository.identity }
}

struct RepositoryDisplayNameSheet: View {
    let repository: WorkspaceEntry
    @State var name: String
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var nameIsFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Repository Display Name")
                .font(.headline)
            Text("Only changes the name shown in the sidebar. The folder name stays unchanged.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Display Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($nameIsFocused)
                .accessibilityIdentifier("repositoryDisplayNameField")
                .onSubmit { onSave(name) }
            Text(repository.url.path)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Text("Leave empty to use the folder name.")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack {
                Button("Use Folder Name") { name = repository.url.lastPathComponent }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { onSave(name) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 460)
        .task { nameIsFocused = true }
    }
}

struct CloneParent: Identifiable {
    let url: URL
    var id: URL { url }
}

struct GroupNamingTarget: Identifiable {
    let group: WorkspaceEntry
    var id: URL { group.identity }
}

struct SidebarRowContext {
    let organization: SidebarOrganization
    let savedOrder: [URL: Int]
    let manualPositions: [URL: SidebarOrganization.Position]

    init(organization: SidebarOrganization, saved: [WorkspaceEntry]) {
        self.organization = organization
        savedOrder = Dictionary(saved.enumerated().map { ($0.element.identity, $0.offset) }, uniquingKeysWith: min)
        manualPositions = organization.manualPositions
    }
}

struct SidebarEntryLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .center, spacing: 8) {
            configuration.icon
                .font(.system(size: 13, weight: .regular))
                .frame(width: 18)
            configuration.title.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct WorktreeRefreshID: Hashable {
    let paths: Set<URL>
    let enabled: Bool
}

struct MissingRefreshID: Hashable {
    let paths: Set<URL>
    let enabled: Bool
    let token: UUID?
}

enum SidebarActivitySeed {
    static func uninitializedModificationPaths(for paths: [String], existing: [String: Date]) -> [String] {
        paths.filter { existing[$0] == nil }
    }
}

struct WorktreeMonitorID: Hashable {
    let families: Set<Set<URL>>
    let enabled: Bool
}

extension View {
    /// Preserves consistent sidebar row height and full-row hit testing without drag/drop observers.
    func sidebarRowArea() -> some View {
        padding(.vertical, 7)
            .frame(minHeight: 32)
            .contentShape(Rectangle())
    }
}
