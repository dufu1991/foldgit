import FoldGitCore
import SwiftUI

/// Stands in for untracked files while their section is collapsed.
enum StageLandingAnchor: Hashable {
    case untrackedFiles
}

struct UnstagedView: View {
    @Environment(\.stageLandingPaths) private var landingPaths
    @Binding var fileDiffs: [ExpandableModel<FileDiff>]
    var status: String
    var untrackedFiles: [String]
    var onSelectFileDiff: ((FileDiff) -> Void)?
    var onSelectChunk: ((FileDiff, Chunk) -> Void)?
    var onSelectUntrackedFile: ((String) -> Void)?
    var layout = ChangeFileLayout.list
    var tree = ChangeFileTree()
    var untrackedTree = ChangeFileTree()
    @Binding var collapsedDirectories: Set<String>
    @Binding var collapsedUntrackedDirectories: Set<String>
    @Binding var isExpanded: Bool
    @Binding var isUntrackedExpanded: Bool
    @Binding var expandedUntrackedFiles: Set<String>
    var onSelectDirectory: ((String) -> Void)? = nil
    @State private var previewingUntrackedSVGs: Set<String> = []

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            if fileDiffs.isEmpty && untrackedFiles.isEmpty {
                LazyVStack(alignment: .center) {
                    Label("No Changes", systemImage: "plusminus")
                        .foregroundStyle(.secondary)
                        .padding()
                        .padding()
                        .padding(.bottom)
                        .padding(.trailing)
                }
            }
            StageFileDiffsView(
                expandableFileDiffs: $fileDiffs,
                selectButtonImageSystemName: "plus",
                selectFileButtonHelp: String(localized: "Stage This File"),
                selectButtonHelp: String(localized: "Stage This Hunk"),
                onSelectFileDiff: onSelectFileDiff,
                onSelectChunk: onSelectChunk,
                layout: layout,
                tree: tree,
                collapsedDirectories: $collapsedDirectories,
                onSelectDirectory: onSelectDirectory
            )
            .environment(\.diffFileContext, .unstaged)
            .padding(.leading, 4)
            .padding(.top)

            if !untrackedFiles.isEmpty {
                DisclosureGroup(isExpanded: $isUntrackedExpanded) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if layout == .tree {
                            ChangeFileTreeRows(tree: untrackedTree, collapsedDirectories: $collapsedUntrackedDirectories,
                                               onSelectDirectory: onSelectDirectory) { row in
                                untrackedFile(row.path, treeDepth: row.depth)
                            }
                        } else {
                            ForEach(untrackedFiles, id: \.self) { file in
                                untrackedFile(file)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Text("Untracked Files")
                        Text(untrackedFiles.count, format: .number)
                            .monospacedDigit()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(.secondary)
                    .font(.callout)
                    .stageLandingTint(!isUntrackedExpanded && untrackedFiles.contains(where: landingPaths.contains))
                }
                .id(StageLandingAnchor.untrackedFiles)
                .padding(.top)
                .padding(.leading, 12)
                .padding(.trailing, 2)
                .padding(.bottom)
            }
        } label: {
            SectionHeader(title: "Unstaged Changes", fileCount: fileDiffs.count + untrackedFiles.count, callout: status)
                .padding(.leading, 3)
        }
        .padding(.horizontal)
    }

    @ViewBuilder
    private func untrackedFile(_ file: String, treeDepth: Int? = nil) -> some View {
        let expansion = Binding(
            get: { expandedUntrackedFiles.contains(file) },
            set: { expanded in
                if expanded { expandedUntrackedFiles.insert(file) } else { expandedUntrackedFiles.remove(file) }
            }
        )
        VStack(alignment: .leading, spacing: 0) {
            untrackedFileRow(file, treeDepth: treeDepth, previewExpansion: expansion)
            if expansion.wrappedValue {
                if DiffImage.supports(path: file) {
                    ImageDiffView(untrackedPath: file)
                } else if DiffImage.isSVG(path: file), previewingUntrackedSVGs.contains(file) {
                    ImageDiffView(untrackedPath: file) {
                        previewingUntrackedSVGs.remove(file)
                    }
                } else {
                    UntrackedTextPreviewView(path: file)
                }
                FileDiffDivider()
            }
        }
    }

    private func untrackedFileRow(_ file: String, treeDepth: Int?, previewExpansion: Binding<Bool>) -> some View {
        HStack {
            if let onSelectUntrackedFile {
                StageActionButton(systemImage: "plus", help: String(localized: "Stage This File")) {
                    onSelectUntrackedFile(file)
                }
            }
            Button {
                previewExpansion.wrappedValue.toggle()
            } label: {
                untrackedFileName(file, treeDepth: treeDepth)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .textSelection(.disabled)
            .accessibilityLabel(Text(verbatim: file))
            .accessibilityValue(previewExpansion.wrappedValue ? Text("Expanded") : Text("Collapsed"))
            .accessibilityHint(previewExpansion.wrappedValue ? Text("Collapse File") : Text("Expand File"))
            .accessibilityIdentifier("untrackedFileExpansion-" + file)
            if DiffImage.isSVG(path: file) {
                SVGPreviewModePicker(selection: Binding(
                    get: { previewingUntrackedSVGs.contains(file) },
                    set: { showPreview in
                        if showPreview {
                            previewingUntrackedSVGs.insert(file)
                            previewExpansion.wrappedValue = true
                        } else {
                            previewingUntrackedSVGs.remove(file)
                        }
                    }
                ), identifier: "untrackedSvgModePicker-" + file)
            }
            ViewWorkingTreeFileButton(filePath: file)
            OpenFileButton(filePath: file)
        }
        .padding(.leading, CGFloat(treeDepth ?? 0) * 16)
        .changeFileRow(path: file)
        .stageLandingRow(path: file)
    }

    private func untrackedFileName(_ file: String, treeDepth: Int?) -> some View {
        Text(verbatim: treeDepth == nil ? file : (file as NSString).lastPathComponent)
            .fontWeight(.bold)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(minHeight: 22)
            .help(file)
    }

}

#Preview {
    @Previewable @State var fileDiffs: [ExpandableModel<FileDiff>] = []

    let raw = """
    diff --git a/GitBlamePR.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved b/GitBlamePR.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
    index ca7d6df..b9d9984 100644
    --- a/GitBlamePR.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
    +++ b/GitBlamePR.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
    @@ -24,7 +24,7 @@
     "repositoryURL": "https://github.com/onevcat/Kingfisher.git",
     "state": {
       "branch": null,
    -          "revision": "7ccfb6cefdb6180cde839310e3dbd5b2d6fefee5",
    +          "revision": "20d21b3fd7192a42851d7951453e96b41e4e1ed1",
       "version": "5.13.3"
     }
    }
    diff --git a/GitBlamePR/View/DetailFooter.swift b/GitBlamePR/View/DetailFooter.swift
    index ec290b6..46b0c19 100644
    --- a/GitBlamePR/View/DetailFooter.swift
    +++ b/GitBlamePR/View/DetailFooter.swift
    @@ -6,6 +6,7 @@
    //  Copyright © 2020 dev.aoyama. All rights reserved。
    
    +// test
    import SwiftUI
    
    struct DetailFooter: View {
    @@ -36,6 +37,9 @@ struct DetailFooter: View {
    }
    }
    
    +
    +
    +// test2
    struct DetailFooter_Previews: PreviewProvider {
    static var previews: some View {
     Group {
    diff --git a/testfile6.txt b/testfile6.txt
    new file mode 100644
    index 0000000..e69de29
    """

    let diff = try! Diff(raw: raw)
    fileDiffs = diff.fileDiffs.map { ExpandableModel(isExpanded: true, model: $0) }

    return ScrollView {
        UnstagedView(
            fileDiffs: $fileDiffs,
            status: "1 file changes",
            untrackedFiles: ["Projects/Files/Path.swift", "Projects/Files/Path1.swift"],
            onSelectFileDiff: { f in
                print(f)
            },
            onSelectChunk: { f, c in
                print(f, c)
            },
            onSelectUntrackedFile: { f in
                print(f)
            },
            collapsedDirectories: .constant([]),
            collapsedUntrackedDirectories: .constant([]),
            isExpanded: .constant(true),
            isUntrackedExpanded: .constant(false),
            expandedUntrackedFiles: .constant([])
        )
    }
}
