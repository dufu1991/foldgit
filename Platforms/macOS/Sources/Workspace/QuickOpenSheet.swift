import FoldGitCore
import SwiftUI

struct QuickOpenSheet: View {
    let directory: URL
    let onOpen: (String, Int?) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var query = ""
    @State private var focusRequest = UUID()
    @State private var allFiles: [String] = []
    @State private var isLoading = true
    @State private var selectedIndex = 0

    private var parsedQuery: (query: String, line: Int?) {
        FuzzyMatcher.parseFileQuery(query)
    }

    private var matches: [String] {
        FuzzyMatcher.rank(allFiles, query: parsedQuery.query, limit: 60)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                NativeSearchField(
                    text: $query,
                    placeholder: String(localized: "Open File by Name (e.g. App.swift:42)"),
                    accessibilityIdentifier: "quickOpenSearchField",
                    focusRequest: focusRequest
                ) { value, composing in
                    if !composing {
                        query = value
                        selectedIndex = 0
                    }
                }
                .frame(height: 28)

                if let line = parsedQuery.line {
                    Text(verbatim: ":\(line)")
                        .font(.caption)
                        .monospaced()
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                }
            }
            .padding(12)

            Divider()

            if isLoading {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if matches.isEmpty {
                ContentUnavailableView("No Matching Files", systemImage: "doc.text.magnifyingglass")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    List(Array(matches.enumerated()), id: \.element, selection: Binding(
                        get: { matches.indices.contains(selectedIndex) ? matches[selectedIndex] : nil },
                        set: { path in
                            if let path, let index = matches.firstIndex(of: path) {
                                selectedIndex = index
                            }
                        }
                    )) { index, path in
                        let fileName = (path as NSString).lastPathComponent
                        let dirName = (path as NSString).deletingLastPathComponent
                        HStack(spacing: 8) {
                            Image(nsImage: FileIconTheme.bundled.image(filePath: path, isDark: colorScheme == .dark))
                                .resizable().scaledToFit().frame(width: 16, height: 16)
                            Text(verbatim: fileName)
                                .fontWeight(.medium)
                            if !dirName.isEmpty {
                                Text(verbatim: dirName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.head)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                        .tag(path)
                        .onTapGesture(count: 2) { open(path) }
                        .onTapGesture(count: 1) { selectedIndex = index }
                    }
                    .listStyle(.inset)
                    .onChange(of: selectedIndex) { _, idx in
                        if matches.indices.contains(idx) {
                            proxy.scrollTo(matches[idx])
                        }
                    }
                }
            }

            Divider()
            HStack {
                Text("\(matches.count) Files")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Open") { openSelected() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!matches.indices.contains(selectedIndex))
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
        }
        .frame(width: 600, height: 420)
        .onKeyPress(.downArrow) {
            if !matches.isEmpty { selectedIndex = min(matches.count - 1, selectedIndex + 1) }
            return .handled
        }
        .onKeyPress(.upArrow) {
            if !matches.isEmpty { selectedIndex = max(0, selectedIndex - 1) }
            return .handled
        }
        .task {
            isLoading = true
            let files = (try? await GitRuntime.run(GitRepositoryFiles(directory: directory))) ?? []
            allFiles = files
            isLoading = false
            focusRequest = UUID()
        }
    }

    private func openSelected() {
        guard matches.indices.contains(selectedIndex) else { return }
        open(matches[selectedIndex])
    }

    private func open(_ path: String) {
        let line = parsedQuery.line
        dismiss()
        onOpen(path, line)
    }
}
