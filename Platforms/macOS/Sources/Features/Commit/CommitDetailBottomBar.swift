import FoldGitCore
import SwiftUI

struct CommitDetailBottomBar: View {
    @Binding var fileDiffs: [ExpandableModel<FileDiff>]
    var shortstat: String
    var changeFileLayout: Binding<ChangeFileLayout>? = nil
    var ignoreWhitespace: Binding<Bool>? = nil
    var isFiltering = false
    var onToggleFilter: (() -> Void)? = nil
    var onExpandDirectories: (() -> Void)? = nil
    var onCollapseDirectories: (() -> Void)? = nil

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                displayControls
                statusAccessories
                statistics
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 8) {
                displayControls
                statusAccessories
                statistics
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .frame(minHeight: 40)
    }

    private var displayControls: some View {
        DiffDisplayControls(showsFileControls: !fileDiffs.isEmpty,
                            changeFileLayout: fileDiffs.isEmpty ? nil : changeFileLayout,
                            ignoreWhitespace: ignoreWhitespace,
                            onExpandDirectories: onExpandDirectories,
                            onCollapseDirectories: onCollapseDirectories,
                            onExpandAll: { setExpansion(true) },
                            onCollapseAll: { setExpansion(false) })
    }

    @ViewBuilder
    private var statusAccessories: some View {
        if !fileDiffs.isEmpty, let onToggleFilter {
            Button {
                onToggleFilter()
            } label: {
                Label("Filter Diff", systemImage: isFiltering ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(isFiltering ? Color.accentColor : nil)
            .help("Filter Diff Content")
            .accessibilityLabel(Text("Filter Diff Content"))
            .accessibilityIdentifier("toggleDiffFilterButton")
            .fixedSize()
        }
    }

    private func setExpansion(_ isExpanded: Bool) {
        fileDiffs = fileDiffs.settingExpansion(isExpanded)
    }

    private var statistics: some View {
        Text(shortstat)
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
