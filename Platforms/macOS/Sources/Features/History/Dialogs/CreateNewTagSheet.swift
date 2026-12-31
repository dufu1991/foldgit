import FoldGitCore
import SwiftUI

struct CreateNewTagSheet: View {
    var folder: WorkspaceEntry
    @Binding var showingCreateNewTagAt: Commit?
    var onCreate: (() -> Void)
    @State private var newTagname = ""
    @State private var isLoading = false
    @State private var error: Error?
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack {
            Text("New Tag")
                .font(.headline)
            VStack(alignment: .leading) {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                    GridRow {
                        Text("Commit:")
                            .gridColumnAlignment(.trailing)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(showingCreateNewTagAt?.hash ?? "")
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                    GridRow {
                        Text("Tag Name:")
                            .fixedSize(horizontal: false, vertical: true)
                        TextField("New tag name", text: $newTagname)
                            .focused($nameFocused)
                            .disabled(isLoading)
                    }
                }
                ViewThatFits(in: .horizontal) {
                    HStack {
                        Button("Cancel") {
                            showingCreateNewTagAt = nil
                        }
                        .keyboardShortcut(.cancelAction)
                        .disabled(isLoading)
                        Spacer(minLength: 12)
                        if isLoading {
                            ProgressView()
                                .controlSize(.small)
                        }
                        createAndPushButton
                        createButton
                    }
                    VStack(alignment: .trailing, spacing: 10) {
                        HStack {
                            Button("Cancel") {
                                showingCreateNewTagAt = nil
                            }
                            .keyboardShortcut(.cancelAction)
                            .disabled(isLoading)
                            Spacer(minLength: 12)
                            if isLoading {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                        HStack {
                            createAndPushButton
                            createButton
                        }
                    }
                }
                .padding(.top)
            }
            .frame(minWidth: 440, idealWidth: 500, maxWidth: 640)
            .padding()
        }
        .padding()
        .cornerRadius(8)
        .fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled(isLoading)
        .task { nameFocused = true }
        .errorSheet($error, operation: "New Tag")
    }

    private var createButton: some View {
        Button("Create") {
            guard !isLoading else { return }
            isLoading = true
            Task {
                defer { isLoading = false }
                do {
                    try await GitRuntime.run(
                        GitTagCreate(
                            directory: folder.url,
                            tagname: newTagname,
                            object: showingCreateNewTagAt!.hash
                        )
                    )
                    onCreate()
                    showingCreateNewTagAt = nil
                } catch {
                    self.error = OperationFailure("New Tag", error)
                }
            }
        }
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.defaultAction)
        .disabled(newTagname.isEmpty || isLoading)
    }

    private var createAndPushButton: some View {
        Button("Create & Push") {
            guard !isLoading else { return }
            isLoading = true
            Task {
                defer { isLoading = false }
                do {
                    let currentBranch = try await GitRuntime.run(GitBranch(directory: folder.url)).current
                    guard let currentBranch, let remote = try await TrackingBranch.inspect(in: folder.url, branch: currentBranch.name)?.remote else {
                        throw GitExecutionError(description: String(localized: "No remote repository is configured."))
                    }
                    try await GitRuntime.run(
                        GitTagCreate(
                            directory: folder.url,
                            tagname: newTagname,
                            object: showingCreateNewTagAt!.hash
                        )
                    )
                    try await GitRuntime.run(
                        GitPush(directory: folder.url, refspec: "refs/tags/\(newTagname)", remote: remote)
                    )
                    onCreate()
                    showingCreateNewTagAt = nil
                } catch {
                    self.error = OperationFailure("Create & Push", error)
                }
            }
        }
        .disabled(newTagname.isEmpty || isLoading)
    }
}
