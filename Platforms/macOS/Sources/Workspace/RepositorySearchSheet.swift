import FoldGitCore
import SwiftUI

struct RepositorySearchSheet: View {
    let directory: URL
    let onOpen: (String, Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var query = ""
    @State private var caseSensitive = false
    @State private var useRegex = false
    @State private var focusRequest = UUID()
    @State private var matches: [GitGrepMatch] = []
    @State private var isSearching = false
    @State private var errorMessage: String?

    private struct SearchKey: Hashable {
        let query: String
        let caseSensitive: Bool
        let useRegex: Bool
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                NativeSearchField(
                    text: $query,
                    placeholder: String(localized: "Search Text Across Repository Files"),
                    accessibilityIdentifier: "repositorySearchField",
                    focusRequest: focusRequest
                ) { value, composing in
                    if !composing { query = value }
                }
                .frame(height: 28)

                Toggle(isOn: $caseSensitive) { Text(verbatim: "Aa") }
                    .toggleStyle(.button)
                    .help("Match Case")
                    .accessibilityLabel(Text("Match Case"))
                Toggle(isOn: $useRegex) { Text(verbatim: ".*") }
                    .toggleStyle(.button)
                    .help("Regular Expression")
                    .accessibilityLabel(Text("Regular Expression"))
            }
            .padding(12)

            Divider()

            if isSearching && matches.isEmpty {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage {
                ContentUnavailableView {
                    Label("Search Failed", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: errorMessage)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ContentUnavailableView("Search Repository Content", systemImage: "text.magnifyingglass",
                                       description: Text("Enter text or a regular expression to search across tracked files."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if matches.isEmpty {
                ContentUnavailableView("No Results", systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(matches) { match in
                    Button {
                        dismiss()
                        onOpen(match.path, match.lineNumber)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Image(nsImage: FileIconTheme.bundled.image(filePath: match.path, isDark: colorScheme == .dark))
                                    .resizable().scaledToFit().frame(width: 14, height: 14)
                                Text(verbatim: "\(match.path):L\(match.lineNumber)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Text(verbatim: match.text.trimmingCharacters(in: .whitespaces))
                                .font(.system(.caption, design: .monospaced))
                                .lineLimit(2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 2)
                }
                .listStyle(.inset)
            }

            Divider()
            HStack {
                Text("\(matches.count) Matches")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
        }
        .frame(width: 700, height: 480)
        .task(id: SearchKey(query: query, caseSensitive: caseSensitive, useRegex: useRegex)) {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                matches = []
                errorMessage = nil
                isSearching = false
                return
            }
            isSearching = true
            errorMessage = nil
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            do {
                let result = try await GitRuntime.run(
                    GitGrep(directory: directory, query: trimmed, caseSensitive: caseSensitive, useRegex: useRegex)
                )
                guard !Task.isCancelled else { return }
                matches = result
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
                matches = []
            }
            isSearching = false
        }
        .onAppear { focusRequest = UUID() }
    }
}
