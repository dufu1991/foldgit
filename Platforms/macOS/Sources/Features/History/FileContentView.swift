import AppKit
import FoldGitCore
import QuickLook
import SwiftUI

/// Keep the viewport with its tab without retaining the document or TextKit hierarchy.
@MainActor final class FileReadingPosition {
    var path: String?
    var origin: CGPoint = .zero
    var handledLineJumpID: UUID?
    var selection: NSRange?
}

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
    var step: FileBlameHistory.Step?
    var onTrace: ((GitBlameLine) -> Void)?
    var lineJumpRequest: FileLineJumpRequest? = nil
    var readingPosition: FileReadingPosition? = nil
    var scrollToHeading: HeadingScrollRequest? = nil
    var onHeadingsChange: (([MarkdownHeading]) -> Void)? = nil
    var onSelectionReferenceChange: ((String?) -> Void)? = nil
    var onShowSource: (() -> Void)? = nil
    var headRevision: String? = nil
    @Environment(\.openCommitInHistory) private var openCommitInHistory
    @State private var highlightingFailed = false
    @State private var gutterChanges: [Int: GutterChangeKind] = [:]
    @State private var selectedLine: Int?
    @State private var blameResult: (key: BlameTaskKey, lines: [Int: GitBlameLine])?
    private struct LineInspection: Identifiable {
        let id = UUID()
        let line: Int
        let known: GitBlameLine?
    }

    @State private var inspectedBlame: LineInspection?
    @State private var blameAnchor: CGRect = .zero
    @State private var historicalState = FileContentStore.State.loading
    @State private var historicalJump: FileLineJumpRequest?
    @State private var wasAdded = false
    @State private var blameFailure: String?
    @State private var retryID = UUID()
    @State private var quickLookURL: URL?

    private var displayedState: FileContentStore.State { step == nil ? store.state : historicalState }

    private func loadHistoricalFile() async {
        guard let step, let directory else { return }
        historicalState = .loading
        do {
            let document = try await FileContentReader.historicalDocument(in: directory, revision: step.revision)
            try Task.checkCancellation()
            if step.position.path == nil, let location = try await step.source.previousLocation(in: directory) {
                try Task.checkCancellation()
                let count = document.layout.lineCount - (document.text.utf8.last == 10 ? 1 : 0)
                historicalJump = FileLineJumpRequest(path: path, line: max(1, min(location.line, count)))
                wasAdded = location.wasAdded
            }
            historicalState = .text(document)
        } catch {
            guard !Task.isCancelled else { return }
            historicalState = .failed(error.localizedDescription)
        }
    }

    private struct GutterTaskKey: Hashable {
        let directory: URL?
        let path: String
        let documentID: UUID?
        let headRevision: String?
    }

    private struct BlameTaskKey: Equatable {
        let directory: URL
        let path: String
        let documentID: UUID
        let line: Int?
    }

    private func blameRequest(for document: FileContentDocument) -> BlameTaskKey? {
        guard let directory, !document.plain, showBlame || selectedLine != nil else { return nil }
        return BlameTaskKey(directory: directory, path: path, documentID: document.id,
                            line: showBlame ? nil : selectedLine)
    }

    private var currentDocumentID: UUID? {
        if case let .text(document) = displayedState { return document.id }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            if wasAdded {
                Label("This line did not exist in the earlier version.", systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8).background(.bar)
            }
            switch displayedState {
            case .idle, .loading:
                DelayedProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .requiresLoad:
                largeTextFileView
            case .text(let document):
                textContentView(document)
            case .hex(let hexDocument):
                hexContentView(hexDocument)
            case .image(let image):
                FileImagePreviewView(image: image)
                    .id(path)
                    .accessibilityIdentifier("fileContentImage")
            case .missing:
                message("File No Longer Exists", description: "The selected file is no longer available in the working tree.") {
                    Button("Retry") { store.load() }
                }
            case .unavailable(let reason):
                unavailableContentView(reason)
            case .failed(let reason):
                ContentUnavailableView {
                    Label("Could Not Read File", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: reason)
                } actions: {
                    Button("Retry") {
                        if step != nil { retryID = UUID() } else { store.load() }
                    }
                }
            }
        }
        .quickLookPreview($quickLookURL)
        .errorSheet($openingError, operation: "Open File")
        .task(id: retryID) { await loadHistoricalFile() }
        .onChange(of: path) {
            quickLookURL = nil
        }
        .onDisappear {
            quickLookURL = nil
        }
        .onChange(of: currentDocumentID) {
            selectedLine = nil
            highlightingFailed = false
            inspectedBlame = nil
        }
        .task(id: GutterTaskKey(directory: directory, path: path, documentID: currentDocumentID, headRevision: headRevision)) {
            guard step == nil, let directory, currentDocumentID != nil else {
                gutterChanges = [:]
                return
            }
            let marks = await FileLineDiffStatus.read(in: directory, path: path)
            guard !Task.isCancelled else { return }
            gutterChanges = marks
        }
    }

    private var largeTextFileView: some View {
        VStack(spacing: 12) {
            Image(systemName: "doc.text")
                .font(.system(size: 40, weight: .regular))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(spacing: 4) {
                Text("Large Text File")
                    .font(.title3.weight(.semibold))
                if let size = store.metadata?.size {
                    Text(verbatim: ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            Text("Load the complete file as plain text. Syntax highlighting and line wrapping are disabled for performance.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            FlowActionLayout {
                Button("Load Plain Text") { store.load(allowLarge: true) }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("loadFilePlainText")
                Button("Open in Default App") { openFile() }
                    .accessibilityIdentifier("openInDefaultApp")
                Button("Show in Finder") { showInFinder() }
                    .accessibilityIdentifier("showInFinder")
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private func textContentView(_ document: FileContentDocument) -> some View {
        let kind = step == nil ? store.previewKind(for: path) : nil
        if highlightingFailed && (kind == nil || directory == nil || showsSource) {
            Text("Syntax highlighting is unavailable. The original text is shown.")
                .font(.callout).foregroundStyle(.secondary).padding(8)
        }
        if let notice = document.notice {
            documentNoticeBanner(notice)
        } else if document.plain {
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
            let request = blameRequest(for: document)
            let lines = blameResult?.key == request ? blameResult?.lines : nil
            if showBlame, let blameFailure {
                Label("No Commit History", systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8).background(.bar)
                    .help(Text(verbatim: blameFailure))
            }
            FileContentTextViewer(document: document, path: path, fontSize: fontSize,
                                  wraps: wraps && !document.plain,
                                  showBlame: showBlame && !document.plain,
                                  gutterChanges: gutterChanges,
                                  blameLines: lines ?? [:],
                                  onSelectedLineChange: { selectedLine = $0 },
                                  findRequest: findRequest,
                                  lineJumpRequest: step == nil ? lineJumpRequest : historicalJump,
                                  readingPosition: step?.position ?? readingPosition,
                                  onSelectionReferenceChange: onSelectionReferenceChange,
                                  onSelectBlame: { line, anchor in
                                      blameAnchor = anchor
                                      inspectedBlame = LineInspection(line: line, known: lines?[line])
                                  },
                                  onTrace: onTrace,
                                  onHighlightFailure: { highlightingFailed = true })
                .accessibilityIdentifier("fileContentText")
                .task(id: request) {
                    blameFailure = nil
                    guard let request else {
                        blameResult = nil
                        return
                    }
                    // Dragging a selection or stepping through lines should not start a process per event.
                    if request.line != nil {
                        try? await Task.sleep(for: .milliseconds(220))
                        guard !Task.isCancelled else { return }
                    }
                    let command = GitBlame(directory: request.directory, path: request.path, line: request.line,
                                           revision: step?.revision)
                    do {
                        let lines = try await GitRuntime.run(command)
                        guard !Task.isCancelled else { return }
                        blameResult = (request, lines)
                    } catch {
                        guard !Task.isCancelled else { return }
                        blameResult = nil
                        if request.line == nil { blameFailure = error.localizedDescription }
                    }
                }
                .onDisappear {
                    selectedLine = nil
                    blameResult = nil
                }
                .popover(item: $inspectedBlame, attachmentAnchor: .rect(.rect(blameAnchor))) { target in
                    BlameCommitPopover(directory: directory, path: path, revision: step?.revision,
                                       line: target.line, known: target.known) { hash in
                        inspectedBlame = nil
                        openCommitInHistory?(hash)
                    }
                }
        }
    }

    private func hexContentView(_ hexDocument: FileHexDocument) -> some View {
        FileHexView(
            document: hexDocument,
            fontSize: fontSize,
            findRequest: findRequest,
            onLoadOffset: { store.loadHex(offset: $0) },
            onOpenText: { store.loadForcedText() },
            onOpenDefault: { openFile() },
            onShowInFinder: { showInFinder() },
            onBack: { store.returnToOverview() }
        )
    }

    private func unavailableContentView(_ reason: FileContentRestriction) -> some View {
        let quickLookAction: (@MainActor () -> Void)?
        if store.unavailableDetails?.supportsQuickLook == true {
            quickLookAction = { self.toggleQuickLook() }
        } else {
            quickLookAction = nil
        }
        return FileUnavailableView(
            restriction: reason,
            details: store.unavailableDetails,
            decodingError: store.decodingErrorMessage,
            onOpenDefault: { self.openFile() },
            onShowInFinder: { self.showInFinder() },
            onQuickLook: quickLookAction,
            onOpenHex: { self.store.loadHex(offset: 0) },
            onOpenText: { self.store.loadForcedText() },
            onOpenEncoding: { encoding in self.store.loadWithEncoding(encoding) },
            onPreviewBeginning: { self.store.loadPrefixPreview() },
            onOpenTarget: makeOpenTargetAction()
        )
    }

    private func makeOpenTargetAction() -> (@MainActor (String) -> Void)? {
        guard let openWorkspaceFile else { return nil }
        return { target in _ = openWorkspaceFile(target) }
    }

    @State private var openingError: Error?

    private func openFile() {
        if let url = store.url { openingError = FileOpening.open(url, using: NSWorkspace.shared.open) }
    }

    private func showInFinder() {
        if let url = store.url {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    private func toggleQuickLook() {
        guard let url = store.url else { return }
        let target = store.metadata?.isSymbolicLink == true ? url.resolvingSymlinksInPath() : url
        quickLookURL = (quickLookURL == target) ? nil : target
    }

    @ViewBuilder private func documentNoticeBanner(_ notice: FileContentDocument.Notice) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    store.returnToOverview()
                } label: {
                    Label("Back", systemImage: "chevron.left")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .help("Back")
                .accessibilityIdentifier("fileNoticeBack")

                Divider().frame(height: 14)

                Group {
                    switch notice {
                    case let .alternateEncoding(encoding, shownBytes, totalBytes, truncated):
                        if truncated {
                            let shown = ByteCountFormatter.string(fromByteCount: shownBytes, countStyle: .file)
                            let total = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
                            Text("Opened with \(encoding.displayName) encoding (showing the first \(shown) of \(total)).")
                        } else {
                            Text("Opened with \(encoding.displayName) encoding.")
                        }
                    case let .truncatedPreview(shownBytes, totalBytes):
                        let shown = ByteCountFormatter.string(fromByteCount: shownBytes, countStyle: .file)
                        let total = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
                        Text("Showing the first \(shown) of \(total). Syntax highlighting and line wrapping are disabled.")
                    case let .forcedText(shownBytes, totalBytes, truncated):
                        if truncated {
                            let shown = ByteCountFormatter.string(fromByteCount: shownBytes, countStyle: .file)
                            let total = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
                            Text("Opened as plain text (showing the first \(shown) of \(total)). Unprintable bytes are replaced.")
                        } else {
                            Text("Opened as plain text. Unprintable bytes are replaced.")
                        }
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    switch notice {
                    case .alternateEncoding, .forcedText:
                        Menu("Encoding") {
                            ForEach(FileTextEncoding.alternateCases) { encoding in
                                Button(encoding.displayName) {
                                    store.loadWithEncoding(encoding)
                                }
                            }
                        }
                        .fixedSize()
                        .accessibilityIdentifier("bannerEncodingMenu")
                        Button("Open as Hex") { store.loadHex(offset: 0) }
                    case .truncatedPreview:
                        Button("Open in Default App") { openFile() }
                    }
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.bar)
            if let decodingError = store.decodingErrorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(verbatim: decodingError)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
                .background(.bar)
            }
            Divider()
        }
        .accessibilityIdentifier("fileContentNoticeBanner")
    }

    private func message(_ title: LocalizedStringKey, description: LocalizedStringKey,
                         @ViewBuilder actions: () -> some View) -> some View {
        ContentUnavailableView { Label(title, systemImage: "doc.text") } description: {
            Text(description)
        } actions: { actions() }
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
    var onSelectedLineChange: ((Int?) -> Void)? = nil
    var findRequest: UUID? = nil
    var lineJumpRequest: FileLineJumpRequest? = nil
    var readingPosition: FileReadingPosition? = nil
    var onSelectionReferenceChange: ((String?) -> Void)? = nil
    var onSelectBlame: ((Int, NSRect) -> Void)? = nil
    var onTrace: ((GitBlameLine) -> Void)? = nil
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
        blameGutter.clipsToBounds = true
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
            lineNumbers.leadingAnchor.constraint(equalTo: blameGutter.trailingAnchor),
            lineNumbers.topAnchor.constraint(equalTo: container.topAnchor),
            lineNumbers.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            lineNumberWidth,
            blameGutter.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            blameGutter.topAnchor.constraint(equalTo: container.topAnchor),
            blameGutter.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            blameWidth,
            scroll.leadingAnchor.constraint(equalTo: lineNumbers.trailingAnchor),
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
        coordinator.readingPosition = readingPosition
        coordinator.relativePath = path
        coordinator.lineStarts = document.layout.lineStarts
        text.relativePath = path
        text.lineStarts = document.layout.lineStarts
        scroll.lineNumbers?.updateGutterChanges(gutterChanges)
        scroll.blameGutter?.update(lines: showBlame ? blameLines : [:], locale: context.environment.locale,
                                   onSelectBlame: document.plain ? nil : onSelectBlame, onTrace: onTrace)
        text.updateInlineBlame(showBlame ? nil : blameLines.values.first, locale: context.environment.locale)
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
            text.unwrappedWidth = CGFloat(document.layout.maximumColumns) * spaceWidth + 32
            text.setFrameSize(NSSize(
                width: wraps ? max(1, scroll.contentSize.width) : max(scroll.contentSize.width, text.unwrappedWidth),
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
                let hadSelection = text.selectedRange().length > 0
                coordinator.onSelectionReferenceChange = nil
                text.onSelectedLineChange = nil
                text.textStorage?.setAttributedString(NSAttributedString(string: document.text, attributes: attributes))
                text.setSelectedRange(NSRange(location: 0, length: 0))
                scroll.contentView.scroll(to: .zero)
                if let readingPosition, readingPosition.path == path {
                    coordinator.handledLineJumpID = readingPosition.handledLineJumpID
                    let origin = readingPosition.origin
                    Task { @MainActor [weak scroll] in
                        await Task.yield()
                        guard let scroll, coordinator.documentID == document.id,
                              lineJumpRequest == nil || lineJumpRequest?.id == readingPosition.handledLineJumpID else { return }
                        scroll.layoutSubtreeIfNeeded()
                        if let selection = readingPosition.selection, let text = scroll.documentView as? NSTextView,
                           NSMaxRange(selection) <= (text.textStorage?.length ?? 0) {
                            text.setSelectedRange(selection)
                        }
                        scroll.contentView.scroll(to: origin)
                        scroll.reflectScrolledClipView(scroll.contentView)
                    }
                }
                if hadSelection {
                    Task { @MainActor [weak text] in
                        guard coordinator.documentID == document.id, text?.selectedRange().length == 0 else { return }
                        onSelectionReferenceChange?(nil)
                    }
                }
            } else if let storage = text.textStorage {
                storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
            }
            text.font = font
            if !document.plain {
                coordinator.highlight(document: document, path: path, isDark: isDark,
                                      textView: text, onFailure: onHighlightFailure)
            }
        }
        coordinator.onSelectionReferenceChange = onSelectionReferenceChange
        text.onSelectedLineChange = document.plain ? nil : onSelectedLineChange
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
        if let position = coordinator.readingPosition,
           let scroll = nsView.subviews.compactMap({ $0 as? FileContentScrollView }).first {
            position.path = coordinator.relativePath
            position.origin = scroll.contentView.bounds.origin
            position.selection = (scroll.documentView as? NSTextView)?.selectedRange()
            position.handledLineJumpID = coordinator.handledLineJumpID
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var readingPosition: FileReadingPosition?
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
            (textView as? FileContentTextView)?.reportSelectedLine()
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
        guard let text = documentView as? FileContentTextView else { return }
        let width = max(1, contentSize.width)
        if text.textContainer?.widthTracksTextView == true {
            text.setFrameSize(NSSize(width: width, height: max(text.frame.height, contentSize.height)))
        } else if text.frame.width != max(width, text.unwrappedWidth) {
            text.setFrameSize(NSSize(width: max(width, text.unwrappedWidth), height: text.frame.height))
        }
    }
}

/// A sibling of the scroll view avoids NSRulerView's window-level separator drawing.
private final class FileLineNumberView: NSView {
    weak var textView: FileContentTextView?
    var widthConstraint: NSLayoutConstraint?
    private var gutterChanges: [Int: GutterChangeKind] = [:]
    private var font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    override var isFlipped: Bool { true }

    func update(lineStarts: [Int], font: NSFont) {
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
        guard let text = textView else { return }
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
        text.enumerateVisibleLines { lineNumber, frame, fragment in
            let fragmentHeight = max(self.font.ascender - self.font.descender + 4, frame.height)
            let topY = self.convert(frame.origin, from: text).y
            if text.isBlameHighlighted(lineNumber) {
                NSColor.controlAccentColor.withAlphaComponent(0.09).setFill()
                NSRect(x: 0, y: topY, width: self.bounds.width, height: frame.height).fill()
            }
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
            let label = String(lineNumber) as NSString
            let baseline = fragment.textLineFragments.first.map {
                topY + $0.typographicBounds.minY + $0.glyphOrigin.y
            } ?? topY + self.font.ascender
            label.draw(at: NSPoint(x: self.bounds.width - label.size(withAttributes: attributes).width - 8,
                                   y: baseline - self.font.ascender), withAttributes: attributes)
        }
    }
}

@MainActor private struct BlameLabel {
    static let font = NSFont.systemFont(ofSize: 11)

    static func timestamp(_ line: GitBlameLine) -> String {
        CommitTimeFormatter.display(line.authorTime, mode: .absolute, now: .now, locale: .current, timeZone: .current).text
    }
    let author: String
    let time: String

    init(_ line: GitBlameLine, locale: Locale) {
        author = line.isUncommitted ? String(localized: "Uncommitted") : line.author
        time = line.isUncommitted ? "" : CommitTimeFormatter.display(
            line.authorTime, mode: .relative, now: .now, locale: locale, timeZone: .current
        ).text
    }

    var inline: String { time.isEmpty ? author : "\(author)  ·  \(time)" }

    func draw(in row: NSRect, baseline: CGFloat, highlighted: Bool, showAction: Bool) {
        let font = Self.font
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .paragraphStyle: style,
            .foregroundColor: highlighted ? NSColor.labelColor : NSColor.secondaryLabelColor
        ]
        let timeWidth = min(ceil((time as NSString).size(withAttributes: attributes).width), row.width * 0.6)
        let nameWidth = row.width - (showAction ? 20 : (time.isEmpty ? 0 : timeWidth + 8))
        let y = baseline - font.ascender
        let height = ceil(font.ascender - font.descender + font.leading) + 1
        (author as NSString).draw(in: NSRect(x: row.minX, y: y, width: nameWidth, height: height),
                                  withAttributes: attributes)
        guard !showAction else { return }
        (time as NSString).draw(in: NSRect(x: row.maxX - timeWidth, y: y, width: timeWidth, height: height),
                                withAttributes: attributes)
    }
}

private final class FileBlameGutterView: NSView {
    weak var textView: FileContentTextView?
    var widthConstraint: NSLayoutConstraint?
    var onSelectBlame: ((Int, NSRect) -> Void)?
    private var onTrace: ((GitBlameLine) -> Void)?
    private var actionLine: GitBlameLine?
    private lazy var previousButton: NSButton = {
        let label = String(localized: "Blame Before This Change")
        let image = NSImage(systemSymbolName: "arrow.uturn.backward.circle", accessibilityDescription: label)!
        let button = NSButton(image: image, target: self, action: #selector(tracePrevious))
        button.identifier = NSUserInterfaceItemIdentifier("blamePreviousButton")
        button.isBordered = false
        button.contentTintColor = .controlAccentColor
        button.toolTip = label
        button.isHidden = true
        addSubview(button)
        return button
    }()

    @objc private func tracePrevious() {
        if let actionLine { onTrace?(actionLine) }
    }
    private var lines: [Int: GitBlameLine] = [:]
    private var shaded = IndexSet()
    private var locale = Locale.current
    private var hitTargets: [(NSRect, GitBlameLine)] = []
    private var tracking: NSTrackingArea?
    private var hoverLocation: NSPoint?
    private var previewTask: Task<Void, Never>?
    private var previewLine: Int?
    private let preview = ImmediateHelpView(frame: .zero)
    private var hoveredHash: String? {
        didSet {
            if oldValue != hoveredHash {
                needsDisplay = true
                textView?.needsDisplay = true
                (textView?.enclosingScrollView as? FileContentScrollView)?.lineNumbers?.needsDisplay = true
            }
        }
    }
    override var isFlipped: Bool { true }

    func update(lines: [Int: GitBlameLine], locale: Locale, onSelectBlame: ((Int, NSRect) -> Void)?,
                onTrace: ((GitBlameLine) -> Void)?) {
        self.onSelectBlame = onSelectBlame
        self.onTrace = onTrace
        guard self.lines != lines || self.locale != locale else { return }
        self.lines = lines
        self.locale = locale
        hoverLocation = nil
        updateHover()
        hitTargets.removeAll()
        widthConstraint?.constant = lines.isEmpty ? 0 : 140
        // Keep the stripe for each contiguous commit stable when scrolling into the middle of a group.
        shaded.removeAll()
        var alternate = false
        for index in 0..<lines.count {
            if lines[index + 1]?.commitHash != lines[index]?.commitHash { alternate.toggle() }
            if alternate { shaded.insert(index + 1) }
        }
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    private func updateHover() {
        let point = hoverLocation.map { convert($0, from: nil) }
        let target = point.flatMap { point in hitTargets.first { $0.0.contains(point) } }
        hoveredHash = target?.1.commitHash
        let line = target?.1
        let action = line?.previous != nil && onTrace != nil ? line : nil
        if actionLine != action {
            actionLine = action
            previousButton.isHidden = action == nil
            needsDisplay = true
        }
        if let target, action != nil {
            let side = min(20, target.0.height)
            let frame = NSRect(x: bounds.maxX - side - 6, y: target.0.minY, width: side, height: side)
            if previousButton.frame != frame { previousButton.frame = frame }
        }
        let canPreview = target.map { row, line in
            !line.isUncommitted && (action == nil || (point?.x ?? row.maxX) < row.maxX - 28)
        } == true
        let number = canPreview ? line?.lineNumber : nil
        guard previewLine != number else { return }
        cancelPreview()
        guard let (row, line) = target, canPreview else { return }
        previewLine = number
        previewTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(420))
            guard !Task.isCancelled, let self, self.window?.isKeyWindow == true else { return }
            let date = BlameLabel.timestamp(line)
            let details = ImmediateHelpDetails(title: line.summary,
                summary: "\(line.author) · \(date) · \(line.shortHash)", sections: [])
            if self.preview.superview == nil { self.addSubview(self.preview) }
            self.preview.showHelp(details, at: row)
        }
    }

    private func cancelPreview() {
        guard previewLine != nil else { return }
        previewLine = nil
        previewTask?.cancel()
        preview.hideHelp()
        preview.frame = .zero
        preview.text = ""
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        cancelPreview()
        super.viewWillMove(toWindow: newWindow)
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        hoverLocation = event.locationInWindow
        updateHover()
    }
    override func mouseExited(with event: NSEvent) {
        hoverLocation = nil
        updateHover()
    }

    override func mouseDown(with event: NSEvent) {
        cancelPreview()
        let point = convert(event.locationInWindow, from: nil)
        if let (row, line) = hitTargets.first(where: { $0.0.contains(point) }) {
            onSelectBlame?(line.lineNumber, NSRect(x: row.midX, y: point.y, width: 1, height: 1))
        }
    }

    func isHighlighted(_ number: Int) -> Bool {
        guard let hoveredHash else { return false }
        return lines[number]?.commitHash == hoveredHash
    }

    func drawHighlights(in text: FileContentTextView, dirtyRect: NSRect) {
        guard hoveredHash != nil else { return }
        NSColor.controlAccentColor.withAlphaComponent(0.09).setFill()
        text.enumerateVisibleLines { number, frame, _ in
            guard self.isHighlighted(number) else { return }
            NSRect(x: text.bounds.minX, y: frame.minY, width: text.bounds.width, height: frame.height)
                .intersection(dirtyRect).fill()
        }
    }

    override func draw(_ rect: NSRect) {
        guard let text = textView, !lines.isEmpty else { return }
        NSColor.textBackgroundColor.setFill()
        bounds.intersection(rect).fill()
        hitTargets.removeAll(keepingCapacity: true)
        var previousCommit: String?
        text.enumerateVisibleLines { number, frame, fragment in
            guard let line = self.lines[number], let first = fragment.textLineFragments.first else { return }
            let top = self.convert(frame.origin, from: text).y
            let row = NSRect(x: 0, y: top, width: self.bounds.width, height: frame.height)
            self.hitTargets.append((row, line))
            let highlighted = line.commitHash == self.hoveredHash
            if highlighted {
                NSColor.controlAccentColor.withAlphaComponent(0.16).setFill()
            } else {
                NSColor.labelColor.withAlphaComponent(self.shaded.contains(number) ? 0.055 : 0.018).setFill()
            }
            row.fill()
            guard previousCommit != line.commitHash else { return }
            previousCommit = line.commitHash
            let baseline = top + first.typographicBounds.minY + first.glyphOrigin.y
            BlameLabel(line, locale: self.locale).draw(in: row.insetBy(dx: 9, dy: 0), baseline: baseline,
                                                     highlighted: highlighted,
                                                     showAction: number == self.actionLine?.lineNumber)
        }
        if hoverLocation != nil { updateHover() }
    }
}

/// Each popover keeps just the visited line pairs, independently of full-file navigation.
@MainActor @Observable final class BlameLineHistory {
    struct Entry {
        let blame: GitBlameLine
        let change: SideBySideDiff.Row?

        var predecessor: (revision: GitBlameRevision, line: Int)? {
            // Insertions have no predecessor, even if the file itself has an earlier version.
            guard let previous = blame.previous, let number = change?.old?.lineNumber else { return nil }
            return (previous, number)
        }
    }

    private var entries: [Entry] = []
    private(set) var index = 0
    private(set) var requestID = 0
    private(set) var loading = true
    private(set) var failure: String?
    var current: Entry? { entries.isEmpty ? nil : entries[index] }
    var canGoEarlier: Bool { !loading && current?.predecessor != nil }
    var canGoLater: Bool { !loading && index > 0 }

    func earlier() {
        guard canGoEarlier else { return }
        if index + 1 < entries.count {
            index += 1
        } else {
            requestNext()
        }
    }

    func later() {
        guard canGoLater else { return }
        failure = nil
        index -= 1
    }

    func requestNext() {
        guard !loading else { return }
        failure = nil
        loading = true
        requestID += 1
    }

    func load(in directory: URL, path: String, revision: GitBlameRevision?, line: Int, known: GitBlameLine?) async {
        guard loading else { return }
        defer { if !Task.isCancelled { loading = false } }
        do {
            let blame: GitBlameLine
            if entries.isEmpty, let known {
                blame = known
            } else {
                let previous = current?.predecessor
                guard entries.isEmpty || previous != nil else { return }
                let number = previous?.line ?? line
                let query = GitBlame(directory: directory, path: previous?.revision.path ?? path,
                                     line: number, revision: previous?.revision ?? revision)
                guard let result = try await GitRuntime.run(query)[number] else {
                    failure = String(localized: "No Commit History")
                    return
                }
                blame = result
            }
            try Task.checkCancellation()
            let change = try await blame.lineChange(in: directory)
            try Task.checkCancellation()
            entries.append(Entry(blame: blame, change: change))
            index = entries.count - 1
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }
}

struct BlameCommitPopover: View {
    let directory: URL?
    let path: String
    let revision: GitBlameRevision?
    let line: Int
    let known: GitBlameLine?
    let onJumpToCommit: (String) -> Void
    @State var history = BlameLineHistory()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let entry = history.current {
                let blame = entry.blame
                if blame.isUncommitted {
                    Label("Uncommitted Line Change", systemImage: "pencil.line").font(.headline)
                } else {
                    Text(verbatim: blame.summary.isEmpty ? blame.shortHash : blame.summary)
                        .font(.headline).lineLimit(3)
                    HStack {
                        Text(verbatim: "\(blame.author) · \(BlameLabel.timestamp(blame))")
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(verbatim: blame.shortHash).monospaced().textSelection(.enabled)
                            .help(Text(verbatim: blame.commitHash))
                    }
                    .font(.callout).foregroundStyle(.secondary)
                }
                if let change = entry.change {
                    BlameLineDiff(row: change).id(history.index)
                } else {
                    Text("No Changes").foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    navigation
                    if history.loading { ProgressView().controlSize(.small) }
                    Spacer(minLength: 4)
                    if !blame.isUncommitted {
                        Button("Copy Commit Hash", systemImage: "doc.on.doc") {
                            SourceReferenceFormatter.copyToPasteboard(blame.commitHash)
                        }
                        .labelStyle(.iconOnly).help("Copy Commit Hash")
                        Button("Jump to Commit", systemImage: "arrow.uturn.left") { onJumpToCommit(blame.commitHash) }
                    }
                }
                .font(.callout).controlSize(.small)
            } else if history.loading {
                ProgressView("Loading Differences").controlSize(.small).frame(height: 56)
            }
            if let failure = history.failure {
                HStack {
                    Label("Unable to Load Changes", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary).help(Text(verbatim: failure))
                    Spacer()
                    Button("Retry", action: history.requestNext)
                }
                .controlSize(.small)
            }
        }
        .frame(width: BlameLineDiff.width, alignment: .leading)
        .padding(14)
        .task(id: history.requestID) {
            guard let directory else { return }
            await history.load(in: directory, path: path, revision: revision, line: line, known: known)
        }
    }

    private var navigation: some View {
        ViewThatFits(in: .horizontal) {
            navigationButtons(labels: true).fixedSize()
            navigationButtons(labels: false).fixedSize()
        }
    }

    private func navigationButtons(labels: Bool) -> some View {
        HStack(spacing: 5) {
            Button(action: history.earlier) {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                    if labels { Text("Earlier Change") }
                }
            }
            .disabled(!history.canGoEarlier)
            .accessibilityLabel("Earlier Change")
            .accessibilityIdentifier("tracePreviousBlame")
            .help(history.current?.predecessor == nil ? Text("No Earlier Version") : Text("Earlier Change"))
            Button(action: history.later) {
                HStack(spacing: 4) {
                    if labels { Text("Later Change") }
                    Image(systemName: "chevron.right")
                }
            }
            .disabled(!history.canGoLater)
            .accessibilityLabel("Later Change")
            .accessibilityIdentifier("traceNextBlame")
            .help("Later Change")
        }
    }
}

private struct BlameLineDiff: View {
    static let width: CGFloat = 408
    let row: SideBySideDiff.Row
    private let theme = FileDiffTheme(fontSize: 12)

    var body: some View {
        ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                if let old = row.old { code(old) }
                if let new = row.new { code(new) }
            }
            .frame(minWidth: Self.width, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityIdentifier("blameLineDiff")
    }

    private func code(_ cell: SideBySideDiff.Cell) -> some View {
        let removed = cell.kind == .removed
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: cell.lineNumber.map(String.init) ?? "")
                .foregroundStyle(.secondary).frame(width: 42, alignment: .trailing)
            Text(verbatim: removed ? "−" : "+").foregroundStyle(removed ? Color.red : .green)
            Text(highlighted(cell)).fixedSize().textSelection(.enabled)
        }
        .font(.system(size: 12, design: .monospaced))
        .padding(.vertical, 6).padding(.trailing, 12)
        .frame(minWidth: Self.width, maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: theme.backGroundColor(for: cell.kind) ?? .clear))
        .accessibilityLabel(removed ? Text("Before") : Text("After"))
    }

    private func highlighted(_ cell: SideBySideDiff.Cell) -> AttributedString {
        var value = AttributedString(cell.text)
        if let color = theme.inlineBackgroundColor(for: cell.kind) {
            for range in cell.changedRanges {
                if let indices = Range(NSRange(location: range.lowerBound, length: range.count), in: value) {
                    value[indices].backgroundColor = Color(nsColor: color)
                }
            }
        }
        return value
    }
}

final class FileContentTextView: NSTextView {
    var relativePath = ""
    var lineStarts: [Int] = [0]

    var unwrappedWidth: CGFloat = 0
    var onSelectedLineChange: ((Int?) -> Void)?
    private(set) var inlineBlame: GitBlameLine?
    private var inlineLabel: String?
    private(set) var inlineRect: NSRect = .zero
    private var gutter: FileBlameGutterView? { (enclosingScrollView as? FileContentScrollView)?.blameGutter }

    func isBlameHighlighted(_ number: Int) -> Bool {
        gutter?.isHighlighted(number) == true
    }

    func reportSelectedLine() {
        guard let onSelectedLineChange else { return }
        let selection = selectedRange()
        guard selectedRanges.count == 1, selection.location != NSNotFound,
              let range = SourceReferenceFormatter.lineRange(for: selection, lineStarts: lineStarts,
                                                             textLength: textStorage?.length ?? 0),
              range.lowerBound == range.upperBound else {
            onSelectedLineChange(nil)
            return
        }
        onSelectedLineChange(range.lowerBound)
    }

    func updateInlineBlame(_ line: GitBlameLine?, locale: Locale) {
        let label = line.map { BlameLabel($0, locale: locale).inline }
        guard inlineBlame != line || inlineLabel != label else { return }
        inlineBlame = line
        inlineLabel = label
        if !inlineRect.isEmpty {
            inlineRect = .zero
            window?.invalidateCursorRects(for: self)
        }
        needsDisplay = true
    }

    func enumerateVisibleLines(_ visit: @escaping (Int, NSRect, NSTextLayoutFragment) -> Void) {
        guard let manager = textLayoutManager, let content = textContentStorage,
              let viewport = manager.textViewportLayoutController.viewportRange else { return }
        let visible = visibleRect
        let origin = textContainerOrigin
        var previous = 0
        manager.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            let frame = fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
            guard frame.minY < visible.maxY else { return false }
            guard frame.maxY > visible.minY else { return true }
            let offset = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            let number = SourceReferenceFormatter.lineNumber(forUTF16Offset: offset, lineStarts: self.lineStarts)
            if number != previous { visit(number, frame, fragment) }
            previous = number
            return true
        }
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        gutter?.drawHighlights(in: self, dirtyRect: rect)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let inlineBlame, let inlineLabel else { return }
        var target = NSRect.zero
        enumerateVisibleLines { number, frame, fragment in
            guard number == inlineBlame.lineNumber,
                  let last = fragment.textLineFragments.last(where: { $0.characterRange.length > 0 }) else { return }
            let font = BlameLabel.font
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
            let label = inlineLabel as NSString
            let size = label.size(withAttributes: attributes)
            // Only paint in free space after the last visual line. Never modify the text or its wrapping.
            let x = ceil(frame.minX + last.typographicBounds.maxX) + 22
            let baseline = frame.minY + last.typographicBounds.minY + last.glyphOrigin.y
            guard x + size.width + 8 <= self.bounds.maxX else { return }
            target = NSRect(x: x, y: baseline - font.ascender, width: ceil(size.width), height: ceil(size.height))
            label.draw(at: target.origin, withAttributes: attributes)
        }
        if target != inlineRect {
            inlineRect = target
            window?.invalidateCursorRects(for: self)
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if !inlineRect.isEmpty { addCursorRect(inlineRect, cursor: .pointingHand) }
    }

    override func mouseDown(with event: NSEvent) {
        if let inlineBlame, inlineRect.contains(convert(event.locationInWindow, from: nil)) {
            if let gutter { gutter.onSelectBlame?(inlineBlame.lineNumber, convert(inlineRect, to: gutter)) }
            return
        }
        super.mouseDown(with: event)
        // A click on the initial insertion point does not change the native selection.
        reportSelectedLine()
    }

    // The default getter can ensure layout for the entire document while finding its origin.
    // Code is always aligned to the top-left, so the origin never depends on document layout.
    override var textContainerOrigin: NSPoint {
        NSPoint(x: textContainerInset.width, y: textContainerInset.height)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        guard !relativePath.isEmpty else { return menu }
        let clicked = clickedLine(for: event)
        let selection = selectedRange()
        let reference: String
        if selection.length > 0,
           let range = SourceReferenceFormatter.lineRange(for: selection, lineStarts: lineStarts, textLength: textStorage?.length ?? 0) {
            reference = SourceReferenceFormatter.format(path: relativePath, lineRange: range)
        } else if let line = clicked {
            reference = SourceReferenceFormatter.format(path: relativePath, line: line)
        } else {
            reference = relativePath
        }
        menu.addItem(.separator())
        if let line = clicked, let gutter, gutter.onSelectBlame != nil {
            let item = menu.addItem(withTitle: String(localized: "Show Changes to This Line"),
                                    action: #selector(inspectLine(_:)), keyEquivalent: "")
            item.target = self
            let point = gutter.convert(event.locationInWindow, from: nil)
            item.representedObject = (line, NSRect(origin: point, size: NSSize(width: 1, height: 1)))
        }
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
        var clicked: Int?
        enumerateVisibleLines { number, frame, _ in
            if point.y >= frame.minY && point.y < frame.maxY { clicked = number }
        }
        return clicked
    }

    @objc private func inspectLine(_ item: NSMenuItem) {
        guard let (number, anchor) = item.representedObject as? (Int, NSRect) else { return }
        gutter?.onSelectBlame?(number, anchor)
    }

    @objc private func copyReferenceAction(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String else { return }
        SourceReferenceFormatter.copyToPasteboard(value)
    }
}
