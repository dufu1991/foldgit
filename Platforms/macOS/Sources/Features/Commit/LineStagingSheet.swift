import FoldGitCore
import SwiftUI

struct LineStagingTarget: Identifiable {
    let id = UUID()
    let fileDiff: FileDiff
    let chunk: Chunk
    let isStaged: Bool
}

struct LineStagingSheet: View {
    let target: LineStagingTarget
    let onApply: (Set<Int>) -> Void
    var onDiscard: ((Set<Int>) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var selectedIDs: Set<Int> = []
    @State private var confirmingDiscard = false

    private var bodyLines: ArraySlice<Chunk.Line> {
        target.chunk.lines.dropFirst()
    }

    private var selectableIDs: [Int] {
        bodyLines.filter { $0.kind == .added || $0.kind == .removed }.map(\.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(target.isStaged
                         ? String(localized: "Unstage Selected Lines")
                         : String(localized: "Stage Selected Lines"))
                        .font(.headline)
                    Text(verbatim: "\(target.fileDiff.changeTreePath)  ·  \(target.chunk.lines.first?.raw ?? "")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button("Select All") { selectedIDs = Set(selectableIDs) }
                    .disabled(selectedIDs.count == selectableIDs.count)
                Button("Clear") { selectedIDs = [] }
                    .disabled(selectedIDs.isEmpty)
            }

            Divider()

            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(bodyLines) { line in
                        let isChange = line.kind == .added || line.kind == .removed
                        let isSelected = selectedIDs.contains(line.id)
                        HStack(spacing: 8) {
                            Group {
                                if isChange {
                                    Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                                        .foregroundStyle(isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                                } else {
                                    Color.clear
                                }
                            }
                            .frame(width: 16, height: 16)

                            Text(verbatim: line.raw)
                                .font(.system(.callout, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 2)
                        .background(rowBackground(for: line.kind))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            guard isChange else { return }
                            if isSelected { selectedIDs.remove(line.id) } else { selectedIDs.insert(line.id) }
                        }
                    }
                }
            }
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6).stroke(.separator)
            }

            HStack {
                Text("\(selectedIDs.count) Selected Lines")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                if !target.isStaged, onDiscard != nil {
                    Button("Discard Selected Lines", role: .destructive) {
                        confirmingDiscard = true
                    }
                    .disabled(selectedIDs.isEmpty)
                }
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(target.isStaged
                       ? String(localized: "Unstage Lines")
                       : String(localized: "Stage Lines")) {
                    let chosen = selectedIDs
                    dismiss()
                    onApply(chosen)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(selectedIDs.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 680, height: 480)
        .confirmationDialog("Discard Selected Lines?", isPresented: $confirmingDiscard) {
            Button("Discard Selected Lines", role: .destructive) {
                let chosen = selectedIDs
                dismiss()
                onDiscard?(chosen)
            }
        } message: {
            Text("Discarded lines are removed from the working tree file and cannot be undone.")
        }
    }

    private func rowBackground(for kind: Chunk.Line.Kind) -> Color {
        switch kind {
        case .added: Color(nsColor: .systemGreen).opacity(0.14)
        case .removed: Color(nsColor: .systemRed).opacity(0.14)
        case .unchanged, .header: .clear
        }
    }
}
