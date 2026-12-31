import FoldGitCore
import SwiftUI

struct StashChangedDetailContentView: View {
    @Binding var fileDiffs: [ExpandableModel<FileDiff>]
    var layout = ChangeFileLayout.list
    var tree = ChangeFileTree()
    var collapsedDirectories: Binding<Set<String>> = .constant([])

    var body: some View {
        VStack {
            FileDiffsView(expandableFileDiffs: $fileDiffs, layout: layout,
                          tree: tree, collapsedDirectories: collapsedDirectories)
                    .padding()
        }
        .textSelection(.enabled)
    }
}

