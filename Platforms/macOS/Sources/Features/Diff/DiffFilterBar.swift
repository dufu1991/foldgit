import SwiftUI

/// Filters a diff by file name or patch content. Shared by commit and working tree reviews.
struct DiffFilterBar: View {
    @Binding var query: String
    var matchedCount: Int
    var totalCount: Int
    var focusRequest: UUID
    var onClose: () -> Void

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        HStack(spacing: 8) {
            NativeSearchField(text: $query,
                              placeholder: String(localized: "Filter Files or Diff Content"),
                              accessibilityIdentifier: "diffFilterField",
                              focusRequest: focusRequest) { newQuery, composing in
                if !composing { query = newQuery }
            }
            .frame(maxWidth: 320, minHeight: 26, maxHeight: 26)
            if !trimmedQuery.isEmpty {
                Text(verbatim: "\(matchedCount) / \(totalCount)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("Close", systemImage: "xmark.circle.fill", action: onClose)
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Close Filter")
                .accessibilityLabel(Text("Close Filter"))
        }
        .padding(.vertical, 8)
    }
}

/// Filter state for one diff view: the query, whether the bar is open, and focus requests.
struct DiffFilterState {
    var isOpen = false
    var query = ""
    var focusRequest = UUID()

    var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isVisible: Bool { isOpen || !trimmedQuery.isEmpty }

    mutating func toggle() {
        if isOpen && trimmedQuery.isEmpty {
            isOpen = false
        } else {
            isOpen = true
            focusRequest = UUID()
        }
    }

    mutating func close() {
        query = ""
        isOpen = false
    }
}
