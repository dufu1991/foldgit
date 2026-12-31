import SwiftUI

struct FlowActionLayout: Layout {
    var horizontalSpacing: CGFloat = 8
    var verticalSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let rows = computeRows(maxWidth: maxWidth, subviews: subviews)
        let height = rows.reduce(CGFloat(0)) { $0 + $1.height } + CGFloat(max(0, rows.count - 1)) * verticalSpacing
        let width = rows.reduce(CGFloat(0)) { max($0, $1.width) }
        return CGSize(width: proposal.width.map { min($0, width) } ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = computeRows(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            var x = bounds.midX - row.width / 2
            for item in row.items {
                let itemY = y + (row.height - item.size.height) / 2
                item.subview.place(
                    at: CGPoint(x: x, y: itemY),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(item.size)
                )
                x += item.size.width + horizontalSpacing
            }
            y += row.height + verticalSpacing
        }
    }

    private struct Item {
        let subview: LayoutSubview
        let size: CGSize
    }

    private struct Row {
        var items: [Item] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func computeRows(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        let effectiveMax = maxWidth.isFinite ? max(1, maxWidth) : .infinity

        for subview in subviews {
            let proposed = effectiveMax.isFinite ? ProposedViewSize(width: effectiveMax, height: nil) : .unspecified
            let size = subview.sizeThatFits(proposed)
            let needed = current.items.isEmpty ? size.width : current.width + horizontalSpacing + size.width
            if !current.items.isEmpty && needed > effectiveMax {
                rows.append(current)
                current = Row(items: [Item(subview: subview, size: size)], width: size.width, height: size.height)
            } else {
                current.items.append(Item(subview: subview, size: size))
                current.width = needed
                current.height = max(current.height, size.height)
            }
        }
        if !current.items.isEmpty {
            rows.append(current)
        }
        return rows
    }
}

enum FileUnavailableAction: Equatable, Hashable, Sendable {
    case openDefault(prominent: Bool)
    case quickLook
    case showInFinder(prominent: Bool)
    case openHex
    case openText
    case openWithEncoding
    case previewBeginning
    case openTarget(String)
}

struct FileUnavailableView: View {
    let restriction: FileContentRestriction
    let details: FileUnavailableDetails?
    let decodingError: String?
    let onOpenDefault: @MainActor () -> Void
    let onShowInFinder: @MainActor () -> Void
    let onQuickLook: (@MainActor () -> Void)?
    let onOpenHex: @MainActor () -> Void
    let onOpenText: @MainActor () -> Void
    let onOpenEncoding: @MainActor (FileTextEncoding) -> Void
    let onPreviewBeginning: @MainActor () -> Void
    let onOpenTarget: (@MainActor (String) -> Void)?

    private var iconName: String {
        switch restriction {
        case .binary: "doc"
        case .encoding, .tooLarge, .tooManyLines, .lineTooLong: "doc.text"
        case .imageTooLarge: "photo"
        case .notRegular: details?.symlinkTarget != nil ? "link" : "doc"
        }
    }

    private var title: LocalizedStringKey {
        switch restriction {
        case .binary: "Binary File"
        case .encoding: "Unsupported Text Encoding"
        case .tooLarge: "File Too Large to Preview"
        case .imageTooLarge: "Image Too Large to Preview"
        case .tooManyLines: "Too Many Lines to Preview"
        case .lineTooLong: "Line Too Long to Preview"
        case .notRegular: details?.symlinkTarget != nil ? "Symbolic Link" : "Cannot Preview File"
        }
    }

    private var explanation: LocalizedStringKey {
        switch restriction {
        case .binary: "Binary files cannot be previewed directly."
        case .encoding: "This file is not valid UTF-8 or UTF-16 text."
        case .tooLarge: "Files larger than 10 MiB are not loaded automatically."
        case .imageTooLarge: "The image is too large to preview."
        case .tooManyLines: "Files with more than 100,000 lines are not loaded automatically."
        case .lineTooLong: "This file contains a line that is too long to display safely."
        case .notRegular:
            details?.symlinkTarget != nil
                ? "Symbolic links are not followed automatically."
                : "Folders and special files cannot be previewed."
        }
    }

    private var regularMetadataText: String? {
        guard restriction != .notRegular, let details else { return nil }
        let size = ByteCountFormatter.string(fromByteCount: details.fileSize, countStyle: .file)
        if let type = details.typeDescription, !type.isEmpty {
            return "\(type) · \(size)"
        }
        return size
    }

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: iconName)
                .font(.system(size: 40, weight: .regular))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            VStack(spacing: 4) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)

                if let target = details?.symlinkTarget {
                    Text(verbatim: "→ \(target)")
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(Text(verbatim: target))
                        .frame(maxWidth: 420)
                } else if let metadataText = regularMetadataText {
                    Text(verbatim: metadataText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            Text(explanation)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)

            if let decodingError {
                Label {
                    Text(verbatim: decodingError)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            }

            actions
                .padding(.top, 4)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    static func actionRows(
        for restriction: FileContentRestriction,
        details: FileUnavailableDetails?,
        hasQuickLook: Bool,
        hasOpenTarget: Bool
    ) -> [[FileUnavailableAction]] {
        let canQuickLook = details?.supportsQuickLook == true && hasQuickLook
        switch restriction {
        case .binary:
            var first: [FileUnavailableAction] = [.openDefault(prominent: true)]
            if canQuickLook { first.append(.quickLook) }
            first.append(.showInFinder(prominent: false))
            return [first, [.openHex, .openText]]
        case .encoding:
            return [
                [.openDefault(prominent: true), .openWithEncoding, .showInFinder(prominent: false)],
                [.openText, .openHex],
            ]
        case .tooLarge:
            var second: [FileUnavailableAction] = []
            if canQuickLook { second.append(.quickLook) }
            second.append(.openHex)
            return [
                [.previewBeginning, .openDefault(prominent: false), .showInFinder(prominent: false)],
                second,
            ]
        case .tooManyLines, .lineTooLong:
            var row: [FileUnavailableAction] = [.previewBeginning, .openDefault(prominent: false)]
            if canQuickLook { row.append(.quickLook) }
            row.append(.showInFinder(prominent: false))
            return [row]
        case .imageTooLarge:
            var row: [FileUnavailableAction] = [.openDefault(prominent: true)]
            if canQuickLook { row.append(.quickLook) }
            row.append(.showInFinder(prominent: false))
            return [row]
        case .notRegular:
            if let target = details?.resolvedInRepoPath, hasOpenTarget {
                return [[.openTarget(target), .openDefault(prominent: false), .showInFinder(prominent: false)]]
            } else if details?.targetExists == true {
                var row: [FileUnavailableAction] = [.openDefault(prominent: true)]
                if canQuickLook { row.append(.quickLook) }
                row.append(.showInFinder(prominent: false))
                return [row]
            } else {
                return [[.showInFinder(prominent: true)]]
            }
        }
    }

    @ViewBuilder private var actions: some View {
        let rows = Self.actionRows(
            for: restriction,
            details: details,
            hasQuickLook: onQuickLook != nil,
            hasOpenTarget: onOpenTarget != nil
        )
        VStack(spacing: 8) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                FlowActionLayout {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, action in
                        actionView(action)
                    }
                }
            }
        }
    }

    @ViewBuilder private func actionView(_ action: FileUnavailableAction) -> some View {
        switch action {
        case .openDefault(let prominent):
            openDefaultButton(prominent: prominent)
        case .quickLook:
            if let onQuickLook {
                quickLookButton(onQuickLook)
            }
        case .showInFinder(let prominent):
            showInFinderButton(prominent: prominent)
        case .openHex:
            Button("Open as Hex", action: onOpenHex)
                .accessibilityIdentifier("openAsHex")
        case .openText:
            Button("Open as Text", action: onOpenText)
                .accessibilityIdentifier("openAsText")
        case .openWithEncoding:
            encodingMenu
        case .previewBeginning:
            Button("Preview Beginning", action: onPreviewBeginning)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("previewBeginning")
        case .openTarget(let target):
            if let onOpenTarget {
                Button("Open Target File") { onOpenTarget(target) }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("openSymlinkTarget")
            }
        }
    }

    private func openDefaultButton(prominent: Bool) -> some View {
        Group {
            if prominent {
                Button("Open in Default App", action: onOpenDefault)
                    .buttonStyle(.borderedProminent)
            } else {
                Button("Open in Default App", action: onOpenDefault)
            }
        }
        .accessibilityIdentifier("openInDefaultApp")
    }

    private func quickLookButton(_ action: @escaping @MainActor () -> Void) -> some View {
        Button("Quick Look", action: action)
            .accessibilityIdentifier("quickLookFile")
    }

    private func showInFinderButton(prominent: Bool = false) -> some View {
        Group {
            if prominent {
                Button("Show in Finder", action: onShowInFinder)
                    .buttonStyle(.borderedProminent)
            } else {
                Button("Show in Finder", action: onShowInFinder)
            }
        }
        .accessibilityIdentifier("showInFinder")
    }

    private var encodingMenu: some View {
        Menu("Open with Encoding") {
            ForEach(FileTextEncoding.alternateCases) { encoding in
                Button(encoding.displayName) {
                    onOpenEncoding(encoding)
                }
            }
        }
        .fixedSize()
        .accessibilityIdentifier("openWithEncoding")
    }
}
