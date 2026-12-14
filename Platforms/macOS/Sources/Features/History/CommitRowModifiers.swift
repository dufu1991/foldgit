import FoldGitCore
import SwiftUI

extension View {
    func commitContextMenu(
        commit: Commit,
        logStore: HistoryStore,
        showing: Binding<RepositoryPresentation>
    ) -> some View {
        contextMenu {
            CommitContextMenu(commit: commit, logStore: logStore, showing: showing)
        }
    }

    func tapGesture(logID: String, selectionLogID: Binding<String?>, subSelectionLogID: Binding<String?>, history: HistoryStore) -> some View {
        onTapGesture {
            history.select(logID, extending: NSEvent.modifierFlags.contains(.shift), comparing: NSEvent.modifierFlags.contains(.command))
            let ordered = history.logs().filter { history.selectedHashes.contains($0.id) }
            selectionLogID.wrappedValue = ordered.first?.id
            subSelectionLogID.wrappedValue = ordered.count > 1 ? ordered.last?.id : nil
        }
    }
}

/// A view rather than plain menu content, so the items follow the commit-operations setting as it changes.
private struct CommitContextMenu: View {
    @CommitOperationsSetting private var disableCommitOperations
    let commit: Commit
    let logStore: HistoryStore
    @Binding var showing: RepositoryPresentation

    var body: some View {
        Button("Checkout") { showing.commitOperation = .checkout(commit) }
        Button("New Branch from Here") {
            showing.createNewBranchFrom = Branch(name: commit.hash, isCurrent: false)
        }
        Button("New Tag") { showing.createNewTagAt = commit }
        Divider()
        Button("Copy Commit Hash") { copy(commit.hash) }
        Button("Copy Commit Message") { copy(commit.rawBody) }
        if !disableCommitOperations {
            Divider()
            Button("Cherry-Pick Commit") { showing.commitOperation = .cherryPick(commit) }
            Button(commit.revertMainline != nil
                   ? String(localized: "Revert using mainline \(String(commit.parentHashes[0].prefix(7)))")
                   : String(localized: "Revert")) {
                showing.commitOperation = .revert(commit)
            }
            Menu("Reset Current Branch to Here") {
                Button("Soft") { showing.commitOperation = .reset(commit, .soft) }
                Button("Mixed") { showing.commitOperation = .reset(commit, .mixed) }
                Button("Hard") { showing.commitOperation = .reset(commit, .hard) }
            }
            // Amending always rewrites HEAD, so only the HEAD row offers it, and only without staged changes.
            if commit.hash == logStore.snapshot?.headHash, logStore.notCommitted?.status.hasStagedChanges != true {
                Button("Amend Commit with a New Message") { showing.amendCommitAt = commit }
            }
            if logStore.selectedHashes.contains(commit.hash), logStore.selectedHashes.count >= 2 {
                Button("Squash Commits") { showing.squashCommits = true }
                    .disabled(logStore.squashSelectionError != nil)
                    .help(logStore.squashSelectionError.map { NSLocalizedString($0, comment: "Squash selection") } ?? "")
            }
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
