import AppKit
import FoldGitCore
import SwiftUI

struct FileContentView: View {
    var store: FileContentStore
    let path: String
    @AppStorage(PreferenceKey.codeFontSize.rawValue) private var fontSize = AppPreferences.defaultCodeFontSize
    @AppStorage(PreferenceKey.wrapLongLines.rawValue) private var wraps = false
    let findRequest: UUID?
    @Environment(\.folder) private var directory
    @Environment(\.openWorkspaceFile) private var openWorkspaceFile
    var showsSource = false
    var showBlame = false
    var lineJumpRequest: FileLineJumpRequest? = nil
    var scrollToHeading: HeadingScrollRequest? = nil
    var onHeadingsChange: (([MarkdownHeading]) -> Void)? = nil
    var onSelectionReferenceChange: ((String?) -> Void)? = nil
    var onShowSource: (() -> Void)? = nil
    @Environment(\.openCommitInHistory) private var openCommitInHistory
    @State private var highlightingFailed = false
    @State private var gutterChanges: [Int: GutterChangeKind] = [:]
    @State private var blameLines: [Int: GitBlameLine] = [:]
    @State private var inspectedBlame: GitBlameLine?

    private struct GutterTaskKey: Hashable {
        let directory: URL?
        let path: String
        let documentID: UUID?
    }

    private struct BlameTaskKey: Hashable {
        let directory: URL?
        let path: String
        let documentID: UUID?
        let showBlame: Bool
    }

    private var currentDocumentID: UUID? {
        if case let .text(document) = store.state { return document.id }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            switch store.state {
            case .idle, .loading:
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .requiresLoad:
                message("Large Text File", description: "Load the complete file as plain text. Syntax highlighting and line wrapping are disabled for performance.") {
                    Button("Load Plain Text") { store.load(allowLarge: true) }
                        .accessibilityIdentifier("loadFilePlainText")
                }
            case .text(let document):
                let kind = store.previewKind(for: path)
                if highlightingFailed && (kind == nil || directory == nil || showsSource) {
                    Text("Syntax highlighting is unavailable. The original text is shown.")
                        .font(.callout).foregroundStyle(.secondary).padding(8)
                }
                if document.plain {
                    Text("Syntax highlighting and line wrapping are disabled for this large file.")
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8).background(.bar)
                }
                if document.text.isEmpty {
                    message("Empty File", description: "This file contains no text.") { EmptyView() }
                } else if !showsSource, let kind, let directory {
                    if kind == .svg {
                        FileSVGPreviewView(document: document, onShowSource: onShowSource)
                            .id(document.id)
                            .accessibilityIdentifier("fileContentSVG")
                    } else {
                        MarkdownPreview(document: document, kind: kind, location: .init(directory: directory, path: path),
                                        findRequest: findRequest,
                                        scrollToHeading: scrollToHeading,
                                        onHeadingsChange: onHeadingsChange) { targetPath, line in
                            _ = openWorkspaceFile?(targetPath, line: line)
                        }
                            .id(document.id)
                    }
                } else {
                    FileContentTextViewer(document: document, path: path, fontSize: fontSize,
                                          wraps: wraps && !document.plain,
                                          showBlame: showBlame && !document.plain,
                                          gutterChanges: gutterChanges,
                                          blameLines: blameLines,
                                          findRequest: findRequest,
                                          lineJumpRequest: lineJumpRequest,
                                          onSelectionReferenceChange: onSelectionReferenceChange,
                                          onSelectBlame: { inspectedBlame = $0 },
                                          onHighlightFailure: { highlightingFailed = true })
                        .accessibilityIdentifier("fileContentText")
                        .popover(item: $inspectedBlame) { blame in
                            BlameCommitPopover(blame: blame) { hash in
                                inspectedBlame = nil
                                openCommitInHistory?(hash)
                            }
                        }
                }
            case .image(let image):
                FileImagePreviewView(image: image)
                    .id(path)
                    .accessibilityIdentifier("fileContentImage")
            case .missing:
                message("File No Longer Exists", description: "The selected file is no longer available in the working tree.") {
                    Button("Retry") { store.load() }
                }
            case .unavailable(let reason):
                message("Cannot Preview File", description: reason.description) {
                    Button("Open File") { openFile() }
                }
            case .failed(let reason):
                ContentUnavailableView {
                    Label("Could Not Read File", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: reason)
                } actions: {
                    Button("Retry") { store.load() }
                }
            }
        }
        .onChange(of: path) {
            highlightingFailed = false
            inspectedBlame = nil
        }
        .task(id: GutterTaskKey(directory: directory, path: path, documentID: currentDocumentID)) {
            guard let directory, currentDocumentID != nil else {
                gutterChanges = [:]
                return
            }
            let marks = await FileLineDiffStatus.read(in: directory, path: path)
            guard !Task.isCancelled else { return }
            gutterChanges = marks
        }
        .task(id: BlameTaskKey(directory: directory, path: path, documentID: currentDocumentID, showBlame: showBlame)) {
            guard showBlame, let directory, currentDocumentID != nil else {
                blameLines = [:]
                return
            }
            let lines = (try? await GitRuntime.run(GitBlame(directory: directory, path: path))) ?? [:]
            guard !Task.isCancelled else { return }
            blameLines = lines
        }
    }

    @State private var openingError: Error?

    private func openFile() {
        if let url = store.url { openingError = FileOpening.open(url, using: NSWorkspace.shared.open) }
    }

    private func message(_ title: LocalizedStringKey, description: LocalizedStringKey,
                         @ViewBuilder actions: () -> some View) -> some View {
        ContentUnavailableView { Label(title, systemImage: "doc.text") } description: {
            Text(description)
        } actions: { actions() }
        .errorSheet($openingError, operation: "Open File")
    }
}

private extension FileContentRestriction {
    var description: LocalizedStringKey {
        switch self {
        case .tooLarge: "Files larger than 10 MiB must be opened externally."
        case .imageTooLarge: "The image is too large to preview."
        case .tooManyLines: "Files with more than 100,000 lines must be opened externally."
        case .lineTooLong: "This file contains a line that is too long to preview safely. Open it externally."
        case .binary: "Binary files and images must be opened externally."
        case .encoding: "This file uses an unsupported text encoding. Open it externally."
        case .notRegular: "Folders, symbolic links and special files must be opened externally."
        }
    }
}

/// A single native scroll container keeps TextKit 2 in charge of viewport layout.
struct FileContentTextViewer: NSViewRepresentable {
    let document: FileContentDocument
    let path: String
    let fontSize: Double
    let wraps: Bool
    var showBlame = false
    var gutterChanges: [Int: GutterChangeKind] = [:]
    var blameLines: [Int: GitBlameLine] = [:]
    var findRequest: UUID? = nil
    var lineJumpRequest: FileLineJumpRequest? = nil
    var onSelectionReferenceChange: ((String?) -> Void)? = nil
    var onSelectBlame: ((GitBlameLine) -> Void)? = nil
    var onHighlightFailure: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        let proposed = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 640, height: 480))
        return CGSize(width: proposed.width.isFinite ? proposed.width : 640,
                      height: proposed.height.isFinite ? proposed.height : 480)
    }

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        let scroll = FileContentScrollView()
        let lineNumbers = FileLineNumberView()
        lineNumbers.identifier = NSUserInterfaceItemIdentifier("fileContentLineNumbers")
        let blameGutter = FileBlameGutterView()
        blameGutter.identifier = NSUserInterfaceItemIdentifier("fileContentBlameGutter")
        scroll.lineNumbers = lineNumbers
        scroll.blameGutter = blameGutter
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor
        let text = FileContentTextView(usingTextLayoutManager: true)
        text.delegate = context.coordinator
        text.isEditable = false
        text.isSelectable = true
        text.isRichText = false
        text.allowsUndo = false
        text.isAutomaticLinkDetectionEnabled = false
        text.isAutomaticDataDetectionEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.isContinuousSpellCheckingEnabled = false
        text.usesFindBar = true
        text.isIncrementalSearchingEnabled = true
        text.backgroundColor = .textBackgroundColor
        text.textContainerInset = NSSize(width: 12, height: 8)
        text.isVerticallyResizable = true
        text.minSize = .zero
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        scroll.documentView = text
        lineNumbers.textView = text
        blameGutter.textView = text
        scroll.translatesAutoresizingMaskIntoConstraints = false
        lineNumbers.translatesAutoresizingMaskIntoConstraints = false
        blameGutter.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(lineNumbers)
        container.addSubview(blameGutter)
        container.addSubview(scroll)
        let lineNumberWidth = lineNumbers.widthAnchor.constraint(equalToConstant: 42)
        lineNumbers.widthConstraint = lineNumberWidth
        let blameWidth = blameGutter.widthAnchor.constraint(equalToConstant: 0)
        blameGutter.widthConstraint = blameWidth
        NSLayoutConstraint.activate([
            lineNumbers.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            lineNumbers.topAnchor.constraint(equalTo: container.topAnchor),
            lineNumbers.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            lineNumberWidth,
            blameGutter.leadingAnchor.constraint(equalTo: lineNumbers.trailingAnchor),
            blameGutter.topAnchor.constraint(equalTo: container.topAnchor),
            blameGutter.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            blameWidth,
            scroll.leadingAnchor.constraint(equalTo: blameGutter.trailingAnchor),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: container.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        guard let scroll = container.subviews.compactMap({ $0 as? FileContentScrollView }).first,
              let text = scroll.documentView as? FileContentTextView else { return }
        let coordinator = context.coordinator
        coordinator.relativePath = path
        coordinator.lineStarts = document.layout.lineStarts
        coordinator.onSelectionReferenceChange = onSelectionReferenceChange
        text.relativePath = path
        text.lineStarts = document.layout.lineStarts
        scroll.lineNumbers?.updateGutterChanges(gutterChanges)
        scroll.blameGutter?.update(showBlame: showBlame, lineStarts: document.layout.lineStarts,
                                   blameLines: blameLines, onSelectBlame: onSelectBlame)
        if let findRequest, findRequest != coordinator.findRequest {
            coordinator.findRequest = findRequest
            Task { @MainActor [weak text] in
                await Task.yield()
                guard coordinator.findRequest == findRequest, let text, let window = text.window else { return }
                window.makeFirstResponder(text)
                let action = NSMenuItem()
                action.tag = NSTextFinder.Action.showFindInterface.rawValue
                text.performFindPanelAction(action)
            }
        }
        let changedDocument = coordinator.documentID != document.id
        let isDark = context.environment.colorScheme == .dark
        let changedStyle = coordinator.fontSize != fontSize || coordinator.wraps != wraps || coordinator.isDark != isDark
        if changedDocument || changedStyle {
            coordinator.documentID = document.id
            coordinator.fontSize = fontSize
            coordinator.wraps = wraps
            coordinator.isDark = isDark
            coordinator.highlightTask?.cancel()
            text.isHorizontallyResizable = false
            text.isVerticallyResizable = wraps
            text.autoresizingMask = wraps ? [.width] : []
            scroll.hasHorizontalScroller = !wraps
            text.textContainer?.widthTracksTextView = wraps
            text.textContainer?.containerSize = NSSize(
                width: wraps ? max(1, scroll.contentSize.width - 24) : .greatestFiniteMagnitude,
                height: .greatestFiniteMagnitude)
            let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
            let lineHeight = ceil(font.ascender - font.descender + font.leading) + 4
            let spaceWidth = (" " as NSString).size(withAttributes: [.font: font]).width
            scroll.lineNumbers?.update(lineStarts: document.layout.lineStarts, font: font)
            text.setFrameSize(NSSize(
                width: wraps ? max(1, scroll.contentSize.width) : max(scroll.contentSize.width, CGFloat(document.layout.maximumColumns) * spaceWidth + 32),
                height: wraps ? max(1, scroll.contentSize.height) : max(scroll.contentSize.height, CGFloat(document.layout.lineCount) * lineHeight + 16)))
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = lineHeight
            paragraph.maximumLineHeight = lineHeight
            paragraph.defaultTabInterval = spaceWidth * 4
            paragraph.tabStops = []
            paragraph.baseWritingDirection = .leftToRight
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: NSColor.textColor, .paragraphStyle: paragraph,
            ]
            if changedDocument {
                text.textStorage?.setAttributedString(NSAttributedString(string: document.text, attributes: attributes))
                text.setSelectedRange(NSRange(location: 0, length: 0))
                scroll.contentView.scroll(to: .zero)
                onSelectionReferenceChange?(nil)
            } else if let storage = text.textStorage {
                storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
            }
            text.font = font
            if !document.plain {
                coordinator.highlight(document: document, path: path, isDark: isDark,
                                      textView: text, onFailure: onHighlightFailure)
            }
        }
        if let lineJumpRequest, lineJumpRequest.path == path, coordinator.handledLineJumpID != lineJumpRequest.id {
            coordinator.handledLineJumpID = lineJumpRequest.id
            let starts = document.layout.lineStarts
            if !starts.isEmpty {
                let lineIndex = min(max(0, lineJumpRequest.line - 1), starts.count - 1)
                let start = starts[lineIndex]
                let textLength = (document.text as NSString).length
                let end = lineIndex + 1 < starts.count ? max(start, starts[lineIndex + 1] - 1) : textLength
                let lineRange = NSRange(location: start, length: max(0, end - start))
                Task { @MainActor [weak text] in
                    await Task.yield()
                    guard let text, coordinator.documentID == document.id else { return }
                    text.setSelectedRange(lineRange)
                    text.scrollRangeToVisible(lineRange)
                    text.showFindIndicator(for: lineRange)
                }
            }
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.highlightTask?.cancel()
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var documentID: UUID?
        var fontSize: Double?
        var wraps: Bool?
        var isDark: Bool?
        var findRequest: UUID?
        var handledLineJumpID: UUID?
        var relativePath = ""
        var lineStarts: [Int] = [0]
        var onSelectionReferenceChange: ((String?) -> Void)?
        var highlightTask: Task<Void, Never>?

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView,
                  let storage = textView.textStorage else { return }
            let selection = textView.selectedRange()
            guard selection.length > 0,
                  let range = SourceReferenceFormatter.lineRange(for: selection, lineStarts: lineStarts, textLength: storage.length) else {
                onSelectionReferenceChange?(nil)
                return
            }
            onSelectionReferenceChange?(SourceReferenceFormatter.format(path: relativePath, lineRange: range))
        }

        func highlight(document: FileContentDocument, path: String, isDark: Bool,
                       textView: NSTextView, onFailure: (() -> Void)?) {
            highlightTask = Task { [weak textView] in
                let spans: [SyntaxColorSpan]
                do {
                    spans = try await FileSyntaxHighlighter.shared.spans(in: document.text, path: path, isDark: isDark)
                } catch {
                    if !Task.isCancelled, documentID == document.id { onFailure?() }
                    return
                }
                // Yield between bounded batches so selection and scrolling can respond immediately.
                let batchSize = 4_096
                for start in stride(from: 0, to: spans.count, by: batchSize) {
                    guard !Task.isCancelled, documentID == document.id, let storage = textView?.textStorage else { return }
                    storage.beginEditing()
                    for span in spans[start..<min(start + batchSize, spans.count)] {
                        storage.addAttribute(.foregroundColor, value: span.color, range: span.range)
                    }
                    storage.endEditing()
                    await Task.yield()
                }
            }
        }
    }
}

private final class FileContentScrollView: NSScrollView {
    weak var lineNumbers: FileLineNumberView?
    weak var blameGutter: FileBlameGutterView?

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        lineNumbers?.needsDisplay = true
        blameGutter?.needsDisplay = true
    }
    override func tile() {
        super.tile()
        guard let text = documentView as? NSTextView else { return }
        let width = max(1, contentSize.width)
        if text.textContainer?.widthTracksTextView == true {
            text.setFrameSize(NSSize(width: width, height: max(text.frame.height, contentSize.height)))
        }
    }
}

/// A sibling of the scroll view avoids NSRulerView's window-level separator drawing.
private final class FileLineNumberView: NSView {
    weak var textView: NSTextView?
    var widthConstraint: NSLayoutConstraint?
    private var lineStarts = [0]
    private var gutterChanges: [Int: GutterChangeKind] = [:]
    private var font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    override var isFlipped: Bool { true }

    func update(lineStarts: [Int], font: NSFont) {
        self.lineStarts = lineStarts
        self.font = NSFont.monospacedSystemFont(ofSize: max(9, font.pointSize - 1), weight: .regular)
        widthConstraint?.constant = max(42, CGFloat(String(lineStarts.count).count) * self.font.maximumAdvancement.width + 20)
        needsDisplay = true
    }

    func updateGutterChanges(_ changes: [Int: GutterChangeKind]) {
        guard gutterChanges != changes else { return }
        gutterChanges = changes
        needsDisplay = true
    }

    override func draw(_ rect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let rulerBounds = bounds
        NSBezierPath(rect: rulerBounds).addClip()
        NSColor.textBackgroundColor.setFill()
        rulerBounds.intersection(rect).fill()
        guard let text = textView,
              let manager = text.textLayoutManager, let content = text.textContentStorage,
              let viewport = manager.textViewportLayoutController.viewportRange else { return }
        let visible = text.visibleRect
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
        var lastDrawnLine = 0
        manager.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            let y = fragment.layoutFragmentFrame.minY + text.textContainerOrigin.y
            if y > visible.maxY { return false }
            let offset = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            let lineNumber = SourceReferenceFormatter.lineNumber(forUTF16Offset: offset, lineStarts: self.lineStarts)
            let fragmentHeight = max(self.font.ascender - self.font.descender + 4, fragment.layoutFragmentFrame.height)
            let topY = self.convert(NSPoint(x: 0, y: y), from: text).y
            if let change = self.gutterChanges[lineNumber] {
                switch change {
                case .added:
                    NSColor.systemGreen.withAlphaComponent(0.85).setFill()
                    NSRect(x: self.bounds.width - 3, y: topY + 1, width: 2.5, height: max(2, fragmentHeight - 2)).fill()
                case .modified:
                    NSColor.systemBlue.withAlphaComponent(0.85).setFill()
                    NSRect(x: self.bounds.width - 3, y: topY + 1, width: 2.5, height: max(2, fragmentHeight - 2)).fill()
                case .deletedBelow:
                    NSColor.systemRed.withAlphaComponent(0.9).setFill()
                    NSRect(x: self.bounds.width - 6, y: topY + fragmentHeight - 2.5, width: 5.5, height: 2.5).fill()
                }
            }
            if lineNumber != lastDrawnLine {
                lastDrawnLine = lineNumber
                let label = String(lineNumber) as NSString
                let baseline = fragment.textLineFragments.first.map {
                    y + $0.typographicBounds.minY + $0.glyphOrigin.y
                } ?? y + self.font.ascender
                let point = self.convert(NSPoint(x: 0, y: baseline - self.font.ascender), from: text)
                label.draw(at: NSPoint(x: self.bounds.width - label.size(withAttributes: attributes).width - 8, y: point.y),
                           withAttributes: attributes)
            }
            return true
        }
    }
}

private final class FileBlameGutterView: NSView {
    private static let blameWidth: CGFloat = 196
    weak var textView: NSTextView?
    var widthConstraint: NSLayoutConstraint?
    private var showBlame = false
    private var lineStarts = [0]
    private var blameLines: [Int: GitBlameLine] = [:]
    private var onSelectBlame: ((GitBlameLine) -> Void)?
    private var hitTargets: [(NSRect, GitBlameLine)] = []
    private let font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
    override var isFlipped: Bool { true }

    func update(showBlame: Bool, lineStarts: [Int], blameLines: [Int: GitBlameLine],
                onSelectBlame: ((GitBlameLine) -> Void)?) {
        self.lineStarts = lineStarts
        self.onSelectBlame = onSelectBlame
        let changedVisibility = self.showBlame != showBlame
        let changedLines = self.blameLines != blameLines
        self.showBlame = showBlame
        self.blameLines = blameLines
        if changedVisibility {
            widthConstraint?.constant = showBlame ? Self.blameWidth : 0
        }
        if changedVisibility || changedLines {
            needsDisplay = true
        }
    }

    override func draw(_ rect: NSRect) {
        hitTargets.removeAll(keepingCapacity: true)
        guard showBlame, bounds.width > 1 else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: bounds).addClip()
        NSColor.textBackgroundColor.setFill()
        bounds.intersection(rect).fill()
        NSColor.separatorColor.withAlphaComponent(0.45).setFill()
        NSRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height).fill()

        guard let text = textView,
              let manager = text.textLayoutManager, let content = text.textContentStorage,
              let viewport = manager.textViewportLayoutController.viewportRange else { return }
        let visible = text.visibleRect
        let normalAttrs: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: NSColor.secondaryLabelColor
        ]
        let uncommittedAttrs: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: NSColor.tertiaryLabelColor
        ]

        var lastLine = 0
        var previousCommit: String?
        manager.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            let y = fragment.layoutFragmentFrame.minY + text.textContainerOrigin.y
            if y > visible.maxY { return false }
            let offset = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            let lineNumber = SourceReferenceFormatter.lineNumber(forUTF16Offset: offset, lineStarts: self.lineStarts)
            guard lineNumber != lastLine else { return true }
            lastLine = lineNumber
            guard let blame = self.blameLines[lineNumber] else { return true }

            let rowY = self.convert(NSPoint(x: 0, y: y), from: text).y
            let rowHeight = max(14, fragment.layoutFragmentFrame.height)
            let rowRect = NSRect(x: 0, y: rowY, width: self.bounds.width - 1, height: rowHeight)
            self.hitTargets.append((rowRect, blame))

            if blame.commitHash != previousCommit {
                if previousCommit != nil {
                    NSColor.separatorColor.withAlphaComponent(0.25).setFill()
                    NSRect(x: 6, y: rowY, width: self.bounds.width - 12, height: 1).fill()
                }
                previousCommit = blame.commitHash
                let label: String
                if blame.isUncommitted {
                    label = String(localized: "Uncommitted")
                } else {
                    let dateText = blame.authorTime.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits))
                    label = "\(blame.shortHash) \(blame.author) · \(dateText)"
                }
                let attrs = blame.isUncommitted ? uncommittedAttrs : normalAttrs
                let drawRect = NSRect(x: 8, y: rowY + 1, width: max(10, self.bounds.width - 14), height: rowHeight - 2)
                (label as NSString).draw(with: drawRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
            }
            return true
        }
    }

    override func mouseDown(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        if let match = hitTargets.first(where: { $0.0.contains(location) }) {
            onSelectBlame?(match.1)
            return
        }
        super.mouseDown(with: event)
    }
}

private struct BlameCommitPopover: View {
    let blame: GitBlameLine
    let onJumpToCommit: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if blame.isUncommitted {
                Label("Uncommitted Line Change", systemImage: "pencil.line")
                    .font(.headline)
                Text("This line has local changes that have not been committed yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Text(verbatim: blame.summary.isEmpty ? blame.shortHash : blame.summary)
                    .font(.headline)
                    .lineLimit(3)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: "\(blame.author) · \(blame.authorTime.formatted(date: .abbreviated, time: .shortened))")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text(verbatim: blame.commitHash)
                        .font(.caption)
                        .monospaced()
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                HStack(spacing: 8) {
                    Button("Copy Commit Hash", systemImage: "doc.on.doc") {
                        SourceReferenceFormatter.copyToPasteboard(blame.commitHash)
                    }
                    Button("Jump to Commit", systemImage: "arrow.uturn.left") {
                        onJumpToCommit(blame.commitHash)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 320, alignment: .leading)
    }
}

private final class FileContentTextView: NSTextView {
    var relativePath = ""
    var lineStarts: [Int] = [0]

    // The default getter can ensure layout for the entire document while finding its origin.
    // Code is always aligned to the top-left, so the origin never depends on document layout.
    override var textContainerOrigin: NSPoint {
        NSPoint(x: textContainerInset.width, y: textContainerInset.height)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        guard !relativePath.isEmpty else { return menu }
        let selection = selectedRange()
        let reference: String
        if selection.length > 0,
           let range = SourceReferenceFormatter.lineRange(for: selection, lineStarts: lineStarts, textLength: textStorage?.length ?? 0) {
            reference = SourceReferenceFormatter.format(path: relativePath, lineRange: range)
        } else if let line = clickedLine(for: event) {
            reference = SourceReferenceFormatter.format(path: relativePath, line: line)
        } else {
            reference = relativePath
        }
        menu.addItem(.separator())
        let copyReferenceItem = menu.addItem(
            withTitle: String(localized: "Copy Path & Line Reference"),
            action: #selector(copyReferenceAction(_:)),
            keyEquivalent: ""
        )
        copyReferenceItem.target = self
        copyReferenceItem.representedObject = reference
        let copyPathItem = menu.addItem(
            withTitle: String(localized: "Copy Path"),
            action: #selector(copyReferenceAction(_:)),
            keyEquivalent: ""
        )
        copyPathItem.target = self
        copyPathItem.representedObject = relativePath
        return menu
    }

    private func clickedLine(for event: NSEvent) -> Int? {
        let point = convert(event.locationInWindow, from: nil)
        let containerPoint = NSPoint(x: max(0, point.x - textContainerOrigin.x), y: max(0, point.y - textContainerOrigin.y))
        guard let manager = textLayoutManager, let content = textContentStorage,
              let fragment = manager.textLayoutFragment(for: containerPoint) else {
            return SourceReferenceFormatter.lineNumber(forUTF16Offset: selectedRange().location, lineStarts: lineStarts)
        }
        let offset = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
        return SourceReferenceFormatter.lineNumber(forUTF16Offset: offset, lineStarts: lineStarts)
    }

    @objc private func copyReferenceAction(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String else { return }
        SourceReferenceFormatter.copyToPasteboard(value)
    }
}
