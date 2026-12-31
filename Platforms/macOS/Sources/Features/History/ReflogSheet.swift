import FoldGitCore
import SwiftUI

struct ReflogSheet: View {
    @CommitOperationsSetting private var disableCommitOperations
    @Environment(\.dismiss) private var dismiss
    let directory: URL
    let onDidMutate: () -> Void

    @State private var entries: [GitReflogEntry] = []
    @State private var searchText = ""
    @State private var isLoading = true
    @State private var error: Error?
    @State private var branchTarget: GitReflogEntry?
    @State private var branchName = ""
    @State private var isBusy = false

    private var filteredEntries: [GitReflogEntry] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return entries }
        return entries.filter {
            $0.selector.localizedCaseInsensitiveContains(trimmed)
                || $0.shortHash.localizedCaseInsensitiveContains(trimmed)
                || $0.hash.range(of: trimmed, options: [.caseInsensitive, .anchored]) != nil
                || $0.action.localizedCaseInsensitiveContains(trimmed)
                || $0.subject.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Reflog Recovery", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90")
                    .font(.headline)
                Spacer()
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await load() } }
                    .labelStyle(.iconOnly)
                    .disabled(isLoading || isBusy)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 10)

            NativeSearchField(
                text: $searchText,
                placeholder: String(localized: "Filter Reflog Entries"),
                accessibilityIdentifier: "reflogSearchField"
            ) { value, composing in
                if !composing { searchText = value }
            }
            .frame(height: 26)
            .padding(.horizontal, 16)
            .padding(.bottom, 10)

            Divider()

            if isLoading {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredEntries.isEmpty {
                ContentUnavailableView("No Reflog Entries", systemImage: "clock.arrow.circlepath")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filteredEntries) { entry in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(verbatim: entry.selector)
                                    .font(.caption)
                                    .monospaced()
                                    .foregroundStyle(.secondary)
                                Text(verbatim: entry.shortHash)
                                    .font(.caption)
                                    .monospaced()
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                                Text(verbatim: entry.action)
                                    .font(.caption)
                                    .fontWeight(.medium)
                                    .foregroundStyle(Color.accentColor)
                                Text(entry.date, style: .relative)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if !entry.subject.isEmpty {
                                Text(verbatim: entry.subject)
                                    .font(.callout)
                                    .lineLimit(2)
                            }
                        }
                        Spacer(minLength: 8)
                        HStack(spacing: 6) {
                            Button("Copy Hash") {
                                SourceReferenceFormatter.copyToPasteboard(entry.hash)
                            }
                            Button("Create Branch") {
                                branchName = "recover-\(entry.shortHash)"
                                branchTarget = entry
                            }
                            .disabled(isBusy)
                            if !disableCommitOperations {
                                Button("Check Out Detached") {
                                    checkoutDetached(entry)
                                }
                                .disabled(isBusy)
                            }
                        }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                    }
                    .padding(.vertical, 4)
                }
                .listStyle(.inset)
            }

            Divider()
            HStack {
                Text("Creating a branch at any reflog commit recovers orphaned work safely without altering HEAD.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
        }
        .frame(width: 720, height: 480)
        .task { await load() }
        .sheet(item: $branchTarget) { entry in
            VStack(alignment: .leading, spacing: 14) {
                Text("Create Branch at \(entry.shortHash)")
                    .font(.headline)
                TextField("Branch Name", text: $branchName)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { branchTarget = nil }
                        .keyboardShortcut(.cancelAction)
                    Button("Create Branch") {
                        createBranch(at: entry)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(branchName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isBusy)
                }
            }
            .padding(20)
            .frame(width: 360)
        }
        .errorSheet($error, operation: "Reflog Recovery")
    }

    private func load() async {
        isLoading = true
        do {
            entries = try await GitRuntime.run(GitReflog(directory: directory, limit: 100))
        } catch {
            self.error = error
        }
        isLoading = false
    }

    private func createBranch(at entry: GitReflogEntry) {
        let trimmed = branchName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isBusy else { return }
        isBusy = true
        branchTarget = nil
        Task {
            defer { isBusy = false }
            do {
                try await GitRuntime.run(GitCreateBranchAt(directory: directory, branchName: trimmed, startPoint: entry.hash))
                onDidMutate()
            } catch {
                self.error = error
            }
        }
    }

    private func checkoutDetached(_ entry: GitReflogEntry) {
        guard !disableCommitOperations, !isBusy else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                try CommitOperations.requireEnabled()
                try await GitRuntime.run(GitCheckout(directory: directory, commitHash: entry.hash))
                onDidMutate()
                dismiss()
            } catch {
                self.error = error
            }
        }
    }
}
