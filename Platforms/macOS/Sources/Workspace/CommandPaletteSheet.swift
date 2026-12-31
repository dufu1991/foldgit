import SwiftUI

struct PaletteCommand: Identifiable {
    let id: String
    let title: String
    let shortcut: String?
    let icon: Image
    let action: @MainActor () -> Void

    init(id: String, title: String, shortcut: String? = nil, systemImage: String, action: @escaping @MainActor () -> Void) {
        self.id = id
        self.title = title
        self.shortcut = shortcut
        self.icon = Image(systemName: systemImage)
        self.action = action
    }

    init(id: String, title: String, shortcut: String? = nil, icon: Image, action: @escaping @MainActor () -> Void) {
        self.id = id
        self.title = title
        self.shortcut = shortcut
        self.icon = icon
        self.action = action
    }
}

struct CommandPaletteSheet: View {
    let commands: [PaletteCommand]

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var focusRequest = UUID()
    @State private var selectedIndex = 0

    private var filteredCommands: [PaletteCommand] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return commands }
        return commands
            .compactMap { cmd -> (PaletteCommand, Int)? in
                guard let score = FuzzyMatcher.score(query: trimmed, candidate: cmd.title) else { return nil }
                return (cmd, score)
            }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
    }

    var body: some View {
        VStack(spacing: 0) {
            NativeSearchField(
                text: $query,
                placeholder: String(localized: "Type a Command"),
                accessibilityIdentifier: "commandPaletteSearchField",
                focusRequest: focusRequest
            ) { value, composing in
                if !composing {
                    query = value
                    selectedIndex = 0
                }
            }
            .frame(height: 28)
            .padding(12)

            Divider()

            if filteredCommands.isEmpty {
                ContentUnavailableView("No Matching Commands", systemImage: "command")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    List(Array(filteredCommands.enumerated()), id: \.element.id, selection: Binding(
                        get: { filteredCommands.indices.contains(selectedIndex) ? filteredCommands[selectedIndex].id : nil },
                        set: { id in
                            if let id, let index = filteredCommands.firstIndex(where: { $0.id == id }) {
                                selectedIndex = index
                            }
                        }
                    )) { index, cmd in
                        HStack(spacing: 10) {
                            cmd.icon
                                .frame(width: 18)
                                .foregroundStyle(.secondary)
                            Text(verbatim: cmd.title)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if let shortcut = cmd.shortcut, !shortcut.isEmpty {
                                Text(verbatim: shortcut)
                                    .font(.caption)
                                    .monospaced()
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                        .tag(cmd.id)
                        .onTapGesture(count: 2) { run(cmd) }
                        .onTapGesture(count: 1) { selectedIndex = index }
                    }
                    .listStyle(.inset)
                    .onChange(of: selectedIndex) { _, idx in
                        if filteredCommands.indices.contains(idx) {
                            proxy.scrollTo(filteredCommands[idx].id)
                        }
                    }
                }
            }

            Divider()
            HStack {
                Spacer()
                Button("Run") { runSelected() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!filteredCommands.indices.contains(selectedIndex))
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
        }
        .frame(width: 540, height: 420)
        .onKeyPress(.downArrow) {
            if !filteredCommands.isEmpty { selectedIndex = min(filteredCommands.count - 1, selectedIndex + 1) }
            return .handled
        }
        .onKeyPress(.upArrow) {
            if !filteredCommands.isEmpty { selectedIndex = max(0, selectedIndex - 1) }
            return .handled
        }
        .onAppear { focusRequest = UUID() }
    }

    private func runSelected() {
        guard filteredCommands.indices.contains(selectedIndex) else { return }
        run(filteredCommands[selectedIndex])
    }

    private func run(_ command: PaletteCommand) {
        dismiss()
        command.action()
    }
}
