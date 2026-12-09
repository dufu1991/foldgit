import FoldGitCore
import SwiftUI

struct FileDiffHeaderView: View {
    @Environment(\.folder) private var directory
    @Environment(\.diffFileContext) private var context
    @State private var showingPreview = false
    @Binding var isExpanded: Bool
    var fileDiff: FileDiff
    var leadingActionImageSystemName: String?
    var leadingActionHelp: String?
    var treeDepth: Int?
    var isViewed: Binding<Bool>? = nil
    var showsPreview: Binding<Bool>? = nil
    var onLeadingAction: (() -> Void)?

    private var hasLeadingAction: Bool {
        leadingActionImageSystemName != nil
    }

    private var expansionTitle: String {
        isExpanded ? String(localized: "Collapse File") : String(localized: "Expand File")
    }

    var body: some View {
        Group {
            if hasLeadingAction {
                headerContent
                    .padding(.leading, CGFloat(treeDepth ?? 0) * 16)
                    .padding(.leading, 3)
                    .padding(.trailing, 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(NSColor.textBackgroundColor).opacity(0.9), in: RoundedRectangle(cornerRadius: 8))
                    .stageLandingRow(path: fileDiff.changeTreePath)
            } else {
                headerContent
                    .padding(.leading, CGFloat(treeDepth ?? 0) * 16 + 3)
                    .padding(.trailing, 12)
                    .background(Color(NSColor.textBackgroundColor).opacity(0.9), in: RoundedRectangle(cornerRadius: 8))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var headerContent: some View {
        HStack(spacing: 4) {
            if let leadingActionImageSystemName {
                Button {
                    onLeadingAction?()
                } label: {
                    Image(systemName: leadingActionImageSystemName)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .controlSize(.small)
                .help(leadingActionHelp ?? "")
                .accessibilityLabel(Text(verbatim: leadingActionHelp ?? ""))
                .disabled(onLeadingAction == nil)
            }

            Button {
                isExpanded.toggle()
            } label: {
                FileNameView(fileDiff: fileDiff, showsTreeName: treeDepth != nil)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(minHeight: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .textSelection(.disabled)
            .accessibilityLabel(Text(verbatim: fileDiff.filePathDisplay))
            .accessibilityValue(isExpanded ? Text("Expanded") : Text("Collapsed"))
            .accessibilityHint(Text(verbatim: expansionTitle))
            .accessibilityIdentifier("fileDiffExpansion-" + fileDiff.changeTreePath)

            if let directory, let context, case .revision = context.new {
                let deleted = context.version(for: fileDiff, oldSide: false) == .absent
                let path = deleted ? fileDiff.fromFilePath : fileDiff.toFilePath
                let version = deleted ? context.old : context.new
                if version != .absent, let kind = PreviewDocumentKind(path: path), kind.supportsRevisionSheet {
                    Button("Preview This Version", systemImage: "doc.richtext") { showingPreview = true }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .help("Preview This Version")
                        .sheet(isPresented: $showingPreview) {
                            RevisionDocumentView(directory: directory, version: version, path: path)
                        }
                }
            }
            if let showsPreview {
                SVGPreviewModePicker(selection: Binding(
                    get: { showsPreview.wrappedValue },
                    set: { newValue in
                        showsPreview.wrappedValue = newValue
                        if newValue && !isExpanded { isExpanded = true }
                    }
                ), identifier: "svgDiffModePicker-" + fileDiff.changeTreePath)
            }
            if let isViewed {
                Button {
                    isViewed.wrappedValue.toggle()
                } label: {
                    Image(systemName: isViewed.wrappedValue ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(isViewed.wrappedValue ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .controlSize(.small)
                .help(isViewed.wrappedValue ? String(localized: "Mark as Unviewed") : String(localized: "Mark as Viewed"))
                .accessibilityLabel(isViewed.wrappedValue ? Text("Mark as Unviewed") : Text("Mark as Viewed"))
                .accessibilityValue(isViewed.wrappedValue ? Text("Viewed") : Text("Unviewed"))
                .accessibilityIdentifier("fileDiffViewed-" + fileDiff.changeTreePath)
            }
            ViewWorkingTreeFileButton(filePath: fileDiff.changeTreePath,
                                      line: SourceReferenceFormatter.firstChangedNewLine(in: fileDiff))
            OpenFileButton(filePath: fileDiff.toFilePath)
        }
        .contextMenu {
            Button("Copy Path", systemImage: "doc.on.doc") {
                SourceReferenceFormatter.copyToPasteboard(fileDiff.changeTreePath)
            }
            if let line = SourceReferenceFormatter.firstChangedNewLine(in: fileDiff) {
                Button("Copy Path & Line Reference", systemImage: "link") {
                    SourceReferenceFormatter.copyToPasteboard(
                        SourceReferenceFormatter.format(path: fileDiff.changeTreePath, line: line)
                    )
                }
            }
        }
    }
}

struct SVGPreviewModePicker: View {
    @Binding var selection: Bool
    var identifier: String

    var body: some View {
        Picker("File View", selection: $selection) {
            Text("Source Code").tag(false)
            Text("Preview").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
        .accessibilityIdentifier(identifier)
    }
}
