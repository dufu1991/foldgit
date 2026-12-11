import AppKit
import FoldGitCore
import SwiftUI

struct MarkdownLocation: Hashable {
    enum LinkTarget: Equatable {
        case anchor(String)
        case file(path: String, line: Int?)
    }

    let directory: URL
    let path: String
    var version: GitFileVersion = .workingTree

    func resolveLink(_ target: String) -> LinkTarget? {
        if target.hasPrefix("#") {
            let raw = String(target.dropFirst())
            let anchor = (raw.removingPercentEncoding ?? raw).trimmingCharacters(in: .whitespacesAndNewlines)
            return anchor.isEmpty ? nil : .anchor(anchor)
        }
        guard let components = URLComponents(string: target), components.scheme == nil, components.host == nil,
              let resolved = relativePath(target) else { return nil }
        return .file(path: resolved, line: Self.parseLineNumber(from: components.fragment))
    }

    private static func parseLineNumber(from fragment: String?) -> Int? {
        guard let fragment, !fragment.isEmpty else { return nil }
        let trimmed = fragment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.first == "L" || trimmed.first == "l" else { return nil }
        let digits = trimmed.dropFirst().prefix(while: \.isNumber)
        guard !digits.isEmpty, let line = Int(digits), line > 0 else { return nil }
        return line
    }

    func relativePath(_ target: String) -> String? {
        let target = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: target), components.scheme == nil, components.host == nil,
              !components.path.isEmpty else { return nil }
        var parts = components.path.hasPrefix("/") ? [] : path.split(separator: "/").dropLast().map(String.init)
        for component in components.path.split(separator: "/") {
            switch component {
            case ".": continue
            case "..":
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            default: parts.append(String(component))
            }
        }
        let relative = parts.joined(separator: "/")
        guard !relative.isEmpty else { return nil }
        if version == .workingTree {
            let root = directory.resolvingSymlinksInPath().standardizedFileURL
            let file = root.appendingPathComponent(relative)
            guard FileManager.default.fileExists(atPath: file.path),
                  file.resolvingSymlinksInPath().path.hasPrefix(root.path + "/") else { return nil }
        }
        return relative
    }

    /// Decodes a repository image once per file version, so re-rendering on resize or appearance changes reuses it.
    func image(_ target: String) async -> Result<DiffImage, MarkdownImageFailure> {
        let target = target.trimmingCharacters(in: .whitespacesAndNewlines)
        if let components = URLComponents(string: target), components.scheme != nil || components.host != nil {
            return .failure(.unsupportedAddress)
        }
        guard let path = relativePath(target) else { return .failure(.missing) }
        guard DiffImage.supportsPreview(path: path) else { return .failure(.invalidImage) }
        let url = directory.appendingPathComponent(path)
        var key = "\(directory.path)\n\(version)\n\(path)"
        if version == .workingTree {
            // Working tree files can change on disk, so their cache entry follows the modification date.
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            key += "\n\(modified?.timeIntervalSinceReferenceDate ?? 0)"
        }
        if let cached = MarkdownImageCache.shared.object(forKey: key as NSString) { return .success(cached.image) }
        let isSVG = DiffImage.isSVG(path: path)
        let result: Result<DiffImage, MarkdownImageFailure>
        if version == .workingTree {
            result = await Task.detached {
                Self.decodeImage {
                    let file = try FileContentReader.read(url, allowLarge: isSVG, animatesImages: true)
                    switch file.content {
                    case let .text(source, _, _) where isSVG: return try DiffImage.decodeSVG(Data(source.utf8))
                    case let .image(image): return image
                    case .unavailable(.tooLarge), .unavailable(.imageTooLarge): throw DiffImageError.tooLarge
                    default: throw DiffImageError.invalidImage
                    }
                }
            }.value
        } else if let data = try? await GitFileContent.read(at: directory, path: path, version: version) {
            result = await Task.detached {
                Self.decodeImage { isSVG ? try DiffImage.decodeSVG(data) : try DiffImage.decode(data, animates: true) }
            }.value
        } else { result = .failure(.missing) }
        if case let .success(image) = result {
            MarkdownImageCache.shared.setObject(.init(image), forKey: key as NSString, cost: image.byteCount)
        }
        return result
    }

    private static func decodeImage(_ read: () throws -> DiffImage) -> Result<DiffImage, MarkdownImageFailure> {
        Result(catching: read).mapError { error in
            if case .tooLarge = error as? DiffImageError { return .tooLarge }
            return .invalidImage
        }
    }
}

private enum MarkdownImageCache {
    final class Entry: @unchecked Sendable {
        let image: DiffImage
        init(_ image: DiffImage) { self.image = image }
    }

    nonisolated(unsafe) static let shared: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()
}

struct HeadingScrollRequest: Equatable {
    let id = UUID()
    let heading: MarkdownHeading
}

private let markdownImageRetryLink = "foldgit:retry-image"

private extension NSAttributedString.Key {
    static let markdownImageRetry = Self("FoldGitMarkdownImageRetry")
}

struct MarkdownPreview: View {
    let document: FileContentDocument
    let kind: PreviewDocumentKind
    let location: MarkdownLocation
    var findRequest: UUID?
    var scrollToHeading: HeadingScrollRequest? = nil
    var onHeadingsChange: (([MarkdownHeading]) -> Void)? = nil
    let openDocument: (String, Int?) -> Void
    @AppStorage(PreferenceKey.codeFontSize.rawValue) private var fontSize = AppPreferences.defaultCodeFontSize
    @AppStorage(PreferenceKey.loadRemoteMarkdownImages.rawValue) private var loadsRemoteImages = PreferenceDefaults.loadRemoteMarkdownImages
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.markdownImageSession) private var imageSession
    @State private var content: RenderedMarkdown?
    @State private var inspectedDiagram: MermaidDiagramInspection?

    private struct ParsedMarkdown {
        let id: UUID
        let parts: [MarkdownPart]
        let images: [MarkdownImage]
        let inlineImageIndices: Set<Int>
        let hasDynamicWidthContent: Bool

        init(id: UUID, parts: [MarkdownPart]) {
            self.id = id
            self.parts = parts
            self.images = parts.compactMap {
                guard case let .image(image, _) = $0 else { return nil }
                return image
            }
            self.inlineImageIndices = Self.detectInlineImages(in: parts)
            self.hasDynamicWidthContent = !images.isEmpty || parts.contains { part in
                if case let .code(_, language, _) = part { return language?.lowercased() == "mermaid" }
                return false
            }
        }

        private static func detectInlineImages(in parts: [MarkdownPart]) -> Set<Int> {
            var inlineIndices: Set<Int> = []
            var inTable = false
            for (index, part) in parts.enumerated() {
                switch part {
                case .table: inTable = true
                case .endTable: inTable = false
                case .image:
                    if inTable || hasSameLineSibling(around: index, in: parts) {
                        inlineIndices.insert(index)
                    }
                default: break
                }
            }
            return inlineIndices
        }

        private static func hasSameLineSibling(around index: Int, in parts: [MarkdownPart]) -> Bool {
            backward: for candidate in stride(from: index - 1, through: 0, by: -1) {
                switch parts[candidate] {
                case let .text(value, _):
                    if let newline = value.lastIndex(of: "\n") {
                        if value[value.index(after: newline)...].contains(where: { !$0.isWhitespace }) { return true }
                        break backward
                    }
                    if value.contains(where: { !$0.isWhitespace }) { return true }
                case .image: return true
                case .heading, .code, .table, .cell, .endTable: break backward
                }
            }
            forward: for candidate in (index + 1)..<parts.count {
                switch parts[candidate] {
                case let .text(value, _):
                    if let newline = value.firstIndex(of: "\n") {
                        if value[..<newline].contains(where: { !$0.isWhitespace }) { return true }
                        break forward
                    }
                    if value.contains(where: { !$0.isWhitespace }) { return true }
                case .image: return true
                case .heading, .code, .table, .cell, .endTable: break forward
                }
            }
            return false
        }

        func imageTargets(_ key: RenderKey) -> [String] {
            var seen = Set<String>()
            return images.flatMap { key.targets(for: $0) }.filter { seen.insert($0).inserted }
        }
    }

    private typealias ImageResult = Result<DiffImage, MarkdownImageFailure>

    @MainActor private final class RemoteImageLoader {
        private static let cacheLimit = 64 * 1024 * 1024
        private static let maxConcurrent = 6

        private var documentID: UUID?
        private(set) var results: [String: ImageResult] = [:]
        private(set) var knownSizes: [String: NSSize] = [:]
        private var order: [String] = []
        private var totalBytes = 0
        private var inFlight: [String: Task<Void, Never>] = [:]
        private var queue: [(target: String, url: URL, reload: Bool)] = []

        func reset(for documentID: UUID) {
            guard self.documentID != documentID else { return }
            cancelAll()
            results.removeAll()
            knownSizes.removeAll()
            order.removeAll()
            totalBytes = 0
            self.documentID = documentID
        }

        func cancelAll() {
            for task in inFlight.values { task.cancel() }
            inFlight.removeAll()
            queue.removeAll()
        }

        func request(_ targets: [String], session: URLSession, reload: Bool = false, onUpdate: @escaping @MainActor () -> Void) {
            for target in targets {
                guard let url = MarkdownRemoteImage.url(for: target) else { continue }
                if reload {
                    if case .failure = results[target] {
                        results.removeValue(forKey: target)
                        order.removeAll { $0 == target }
                    }
                    inFlight.removeValue(forKey: target)?.cancel()
                    queue.removeAll { $0.target == target }
                    queue.append((target, url, true))
                } else {
                    guard results[target] == nil,
                          inFlight[target] == nil,
                          !queue.contains(where: { $0.target == target }) else { continue }
                    queue.append((target, url, false))
                }
            }
            drain(session: session, onUpdate: onUpdate)
        }

        private func drain(session: URLSession, onUpdate: @escaping @MainActor () -> Void) {
            let activeDocument = documentID
            while inFlight.count < Self.maxConcurrent, !queue.isEmpty {
                let item = queue.removeFirst()
                let task = Task { [weak self] in
                    let result = await MarkdownRemoteImage.load(item.url, session: session, reload: item.reload)
                    guard let self, !Task.isCancelled, self.documentID == activeDocument else { return }
                    self.inFlight.removeValue(forKey: item.target)
                    self.store(result, for: item.target)
                    onUpdate()
                    self.drain(session: session, onUpdate: onUpdate)
                }
                inFlight[item.target] = task
            }
        }

        private func store(_ result: ImageResult, for target: String) {
            if case let .success(previous) = results[target] {
                totalBytes -= previous.byteCount
            }
            order.removeAll { $0 == target }
            results[target] = result
            order.append(target)
            if case let .success(image) = result {
                totalBytes += image.byteCount
                knownSizes[target] = NSSize(width: image.pixelWidth, height: image.pixelHeight)
            }
            while totalBytes > Self.cacheLimit, let oldest = order.first {
                order.removeFirst()
                if case let .success(evicted) = results.removeValue(forKey: oldest) {
                    totalBytes -= evicted.byteCount
                }
            }
        }
    }

    @State private var parsed: ParsedMarkdown?
    @State private var remoteLoader = RemoteImageLoader()
    @State private var remoteRevision = UUID()
    @State private var retry = 0
    @State private var renderedAppearance: (dark: Bool, size: Double)?

    private struct RenderKey: Hashable {
        let id: UUID
        let width: Int
        let dark: Bool
        let size: Double
        let scale: CGFloat
        let loadsRemoteImages: Bool
        let imageRevision: UUID
        let retry: Int

        func targets(for image: MarkdownImage) -> [String] {
            image.targets(dark: dark, width: CGFloat(width), scale: scale)
        }

        func resolvedTargets(for image: MarkdownImage) -> [MarkdownImage.Target] {
            image.resolvedTargets(dark: dark, width: CGFloat(width), scale: scale)
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let key = RenderKey(id: document.id, width: max(64, Int(geometry.size.width) - 48), dark: scheme == .dark,
                                size: fontSize, scale: displayScale, loadsRemoteImages: loadsRemoteImages,
                                imageRevision: remoteRevision, retry: retry)
            ZStack {
                if let content {
                    MarkdownReader(
                        content: content,
                        findRequest: findRequest,
                        scrollToHeading: scrollToHeading,
                        animatesImages: !reduceMotion,
                        onInspectDiagram: { inspectedDiagram = $0 },
                        retryImages: { targets in
                            let remoteRetryTargets = targets.filter { MarkdownRemoteImage.url(for: $0) != nil }
                            if loadsRemoteImages, !remoteRetryTargets.isEmpty {
                                remoteLoader.request(remoteRetryTargets, session: imageSession, reload: true) {
                                    remoteRevision = UUID()
                                }
                            }
                            retry += 1
                        },
                        openTarget: { target in
                            guard let resolved = location.resolveLink(target) else { return false }
                            switch resolved {
                            case .anchor:
                                return true
                            case let .file(path, line):
                                openDocument(path, line)
                                return true
                            }
                        },
                        resolveLink: { location.resolveLink($0) }
                    )
                } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            .task(id: key) {
                if content != nil, let parsed, parsed.id == document.id,
                   !parsed.hasDynamicWidthContent,
                   let renderedAppearance, renderedAppearance == (key.dark, key.size) {
                    return
                }
                // Coalesce resizing and image arrivals. A newly opened document renders immediately.
                if content != nil, parsed?.id == document.id {
                    try? await Task.sleep(for: .milliseconds(120))
                    guard !Task.isCancelled else { return }
                }
                remoteLoader.reset(for: document.id)
                if !key.loadsRemoteImages {
                    remoteLoader.cancelAll()
                }
                let parsedDocument: ParsedMarkdown
                if let parsed, parsed.id == document.id { parsedDocument = parsed }
                else {
                    guard let parts = try? await MarkdownDocument.parse(document.text, kind: kind) else { return }
                    parsedDocument = .init(id: document.id, parts: parts)
                    parsed = parsedDocument
                }
                let remoteResults = key.loadsRemoteImages ? remoteLoader.results : [:]
                let knownSizes = remoteLoader.knownSizes
                let (result, pendingRemoteTargets) = await render(parsedDocument, key: key, remoteImages: remoteResults, knownSizes: knownSizes)
                if !Task.isCancelled {
                    content = result
                    renderedAppearance = (key.dark, key.size)
                    onHeadingsChange?(result.headings)
                    if key.loadsRemoteImages, !pendingRemoteTargets.isEmpty {
                        remoteLoader.request(pendingRemoteTargets, session: imageSession) {
                            remoteRevision = UUID()
                        }
                    }
                }
            }
        }
        .onDisappear {
            remoteLoader.cancelAll()
        }
        .sheet(item: $inspectedDiagram) { inspection in
            MermaidLightboxSheet(inspection: inspection)
        }
        .accessibilityIdentifier("markdownPreview")
    }

    private func loadRepositoryImages(_ targets: [String]) async -> [String: ImageResult] {
        let targets = targets.filter { MarkdownRemoteImage.url(for: $0) == nil }
        guard !targets.isEmpty else { return [:] }
        let location = location
        return await withTaskGroup(of: (String, ImageResult).self) { group in
            for target in targets { group.addTask { (target, await location.image(target)) } }
            var images: [String: ImageResult] = [:]
            for await (target, image) in group { images[target] = image }
            return images
        }
    }

    @MainActor private func render(_ document: ParsedMarkdown, key: RenderKey, remoteImages: [String: ImageResult], knownSizes: [String: NSSize]) async -> (RenderedMarkdown, [String]) {
        let parts = document.parts
        var minimumWidth: CGFloat = 0
        var headings: [MarkdownHeading] = []
        var seenSlugs: [String: Int] = [:]
        var pendingRemoteTargets: [String] = []
        var pendingSet = Set<String>()
        let result = NSMutableAttributedString()
        var table: NSTextTable?
        var cell: NSTextTableBlock?
        let size = key.size + 2
        func append(_ text: String, _ style: MarkdownStyle = .init(), codeBlock: NSTextTableBlock? = nil, color: NSColor = .textColor) {
            let pointSize = style.heading == 0 ? size : size * max(1.05, 2.1 - Double(style.heading) * 0.18)
            var font = style.code ? NSFont.monospacedSystemFont(ofSize: key.size, weight: .regular)
                                  : NSFont.systemFont(ofSize: pointSize, weight: style.bold || style.heading > 0 ? .semibold : .regular)
            if style.italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
            let paragraph = NSMutableParagraphStyle()
            if style.centered { paragraph.alignment = .center }
            paragraph.lineSpacing = 2
            paragraph.firstLineHeadIndent = CGFloat(style.indent * 16)
            paragraph.headIndent = paragraph.firstLineHeadIndent
            if let block = codeBlock ?? cell { paragraph.textBlocks = [block] }
            var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
            if style.strike { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = style.link { attrs[.link] = link }
            if style.code && codeBlock == nil { attrs[.backgroundColor] = NSColor.quaternaryLabelColor.withAlphaComponent(0.08) }
            result.append(NSAttributedString(string: text, attributes: attrs))
        }
        func attach(_ decoded: DiffImage, descriptor: MarkdownImage, density: CGFloat, style: MarkdownStyle) {
            let intrinsic = NSSize(width: decoded.pixelWidth, height: decoded.pixelHeight)
            let image = NSImage(cgImage: decoded.image, size: descriptor.displaySize(for: intrinsic, availableWidth: CGFloat(key.width), density: density))
            image.accessibilityDescription = descriptor.alt
            let attachment = NSTextAttachment()
            if let animation = decoded.animation {
                let cell = MarkdownAnimatedImageCell(imageCell: image)
                cell.animation = animation
                attachment.attachmentCell = cell
            } else { attachment.attachmentCell = NSTextAttachmentCell(imageCell: image) }
            let offset = result.length
            append("\u{FFFC}", style)
            result.addAttribute(.attachment, value: attachment, range: NSRange(location: offset, length: 1))
        }
        func attachPlaceholder(for descriptor: MarkdownImage, targets: [MarkdownImage.Target], inline: Bool, style: MarkdownStyle) {
            let size = targets.lazy.compactMap { target -> CGSize? in
                guard let known = knownSizes[target.url] else { return nil }
                return descriptor.displaySize(for: known, availableWidth: CGFloat(key.width), density: target.density)
            }.first ?? descriptor.placeholderSize(availableWidth: CGFloat(key.width), inline: inline)
            let attachment = NSTextAttachment()
            attachment.attachmentCell = MarkdownImagePlaceholderCell(size: size, label: descriptor.alt, inline: inline)
            let offset = result.length
            append("\u{FFFC}", style)
            result.addAttribute(.attachment, value: attachment, range: NSRange(location: offset, length: 1))
        }
        func appendImageFallback(_ descriptor: MarkdownImage, targets: [String], images: [String: ImageResult], style: MarkdownStyle) {
            append(descriptor.alt.isEmpty ? String(localized: "Image") : descriptor.alt, style)
            let remoteTargets = targets.filter { MarkdownRemoteImage.url(for: $0) != nil }
            let failure: MarkdownImageFailure
            if !key.loadsRemoteImages, !remoteTargets.isEmpty {
                failure = .disabled
            } else {
                failure = targets.lazy.compactMap { target in
                    if case let .failure(reason) = remoteImages[target] ?? images[target] { return reason }
                    return nil
                }.first ?? .missing
            }
            var status = style
            status.link = nil
            append(" · " + failure.message, status, color: .secondaryLabelColor)
            guard failure != .disabled, failure != .unsupportedAddress, !targets.isEmpty else { return }
            append(" ", status)
            status.link = markdownImageRetryLink
            let offset = result.length
            append(String(localized: "Retry"), status)
            result.addAttribute(.markdownImageRetry, value: targets, range: NSRange(location: offset, length: result.length - offset))
        }
        async let loadedImages = loadRepositoryImages(document.imageTargets(key))
        async let highlightedBlocks = highlightCodeBlocks(in: parts, dark: key.dark)
        let (images, codeSpans) = await (loadedImages, highlightedBlocks)
        for (index, part) in parts.enumerated() {
            if index.isMultiple(of: 64) { await Task.yield() }
            if Task.isCancelled { break }
            switch part {
            case let .text(value, style): append(value, style)
            case let .heading(level, title):
                let slug = MarkdownDocument.slug(for: title, seen: &seenSlugs)
                headings.append(MarkdownHeading(
                    id: "\(slug)#\(result.length)",
                    slug: slug,
                    title: title,
                    level: level,
                    utf16Location: result.length
                ))
            case let .table(columns):
                minimumWidth = max(minimumWidth, CGFloat(columns) * 86 + 48)
                table = NSTextTable()
                table?.numberOfColumns = max(1, columns)
                table?.collapsesBorders = true
            case let .cell(row, column):
                if let table {
                    cell = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
                    cell?.setWidth(4, type: .absoluteValueType, for: .padding)
                    cell?.setWidth(1, type: .absoluteValueType, for: .border)
                    cell?.setBorderColor(.separatorColor)
                }
            case .endTable: cell = nil; table = nil
            case let .image(descriptor, style):
                let targets = key.resolvedTargets(for: descriptor)
                if let match = targets.lazy.compactMap({ target -> (DiffImage, CGFloat)? in
                    let imageResult = (MarkdownRemoteImage.url(for: target.url) != nil ? remoteImages : images)[target.url]
                    if case let .success(image) = imageResult { return (image, target.density) }
                    return nil
                }).first {
                    attach(match.0, descriptor: descriptor, density: match.1, style: style)
                } else {
                    var pending = false
                    if key.loadsRemoteImages {
                        for target in targets {
                            if MarkdownRemoteImage.url(for: target.url) != nil {
                                if remoteImages[target.url] == nil {
                                    if pendingSet.insert(target.url).inserted {
                                        pendingRemoteTargets.append(target.url)
                                    }
                                    pending = true
                                    break
                                }
                            } else if case .success = images[target.url] {
                                break
                            }
                        }
                    }
                    if pending {
                        attachPlaceholder(for: descriptor, targets: targets, inline: document.inlineImageIndices.contains(index), style: style)
                    } else {
                        appendImageFallback(descriptor, targets: targets.map(\.url), images: images, style: style)
                    }
                }
            case let .code(source, language, line):
                if language?.lowercased() == "mermaid" {
                    let attachment = DiagramAttachment()
                    attachment.source = source
                    attachment.dark = key.dark
                    attachment.width = key.width
                    attachment.line = line
                    attachment.fontSize = key.size
                    attachment.attachmentCell = NSTextAttachmentCell(textCell: "Mermaid…")
                    result.append(NSAttributedString(attachment: attachment))
                    append("\n\n")
                    continue
                }
                let offset = result.length
                let block = NSTextTableBlock(table: NSTextTable(), startingRow: 0, rowSpan: 1, startingColumn: 0, columnSpan: 1)
                block.table.setContentWidth(100, type: .percentageValueType)
                block.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.08)
                block.setWidth(10, type: .absoluteValueType, for: .padding)
                for edge in [NSRectEdge.minX, .maxX] {
                    block.setWidth(14, type: .absoluteValueType, for: .padding, edge: edge)
                }
                append(source.hasSuffix("\n") ? source : source + "\n", .init(code: true), codeBlock: block)
                if let spans = codeSpans[index] {
                    for span in spans {
                        result.addAttribute(.foregroundColor, value: span.color, range: NSRange(location: offset + span.range.location, length: span.range.length))
                    }
                }
                append("\n")
            }
        }
        return (RenderedMarkdown(documentID: key.id, text: result, minimumWidth: minimumWidth, headings: headings), pendingRemoteTargets)
    }

    private func highlightCodeBlocks(in parts: [MarkdownPart], dark: Bool) async -> [Int: [SyntaxColorSpan]] {
        let targets: [(Int, String, String)] = parts.enumerated().compactMap { index, part in
            guard case let .code(source, language?, _) = part,
                  language.lowercased() != "mermaid" else { return nil }
            return (index, source, language)
        }
        guard !targets.isEmpty else { return [:] }
        return await withTaskGroup(of: (Int, [SyntaxColorSpan]).self) { group in
            for (index, source, language) in targets {
                group.addTask {
                    let spans = (try? await FileSyntaxHighlighter.shared.spans(in: source, path: "block." + language, isDark: dark)) ?? []
                    return (index, spans)
                }
            }
            var result: [Int: [SyntaxColorSpan]] = [:]
            for await (index, spans) in group where !spans.isEmpty {
                result[index] = spans
            }
            return result
        }
    }
}

private struct RenderedMarkdown {
    let documentID: UUID
    let text: NSAttributedString
    let minimumWidth: CGFloat
    let headings: [MarkdownHeading]
}

private final class MarkdownScrollView: NSScrollView {
    var minimumWidth: CGFloat = 0

    override func tile() {
        super.tile()
        guard let text = documentView as? NSTextView else { return }
        let width = max(minimumWidth, contentSize.width)
        if abs(text.frame.width - width) > 0.5 {
            text.setFrameSize(NSSize(width: width, height: text.frame.height))
        }
    }
}

private struct MarkdownReader: NSViewRepresentable {
    let content: RenderedMarkdown
    let findRequest: UUID?
    let scrollToHeading: HeadingScrollRequest?
    let animatesImages: Bool
    let onInspectDiagram: (MermaidDiagramInspection) -> Void
    let retryImages: ([String]) -> Void
    let openTarget: (String) -> Bool
    let resolveLink: (String) -> MarkdownLocation.LinkTarget?

    final class Coordinator: NSObject, NSTextViewDelegate {
        var documentID: UUID?
        var content: NSAttributedString?
        var headings: [MarkdownHeading] = []
        var findRequest: UUID?
        var scrollRequestID: UUID?
        var resolveLink: ((String) -> MarkdownLocation.LinkTarget?)?
        var openTarget: ((String) -> Bool)?
        var retryImages: (([String]) -> Void)?

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            guard let target = (link as? URL)?.absoluteString ?? link as? String else { return true }
            if target == markdownImageRetryLink, let storage = textView.textStorage, charIndex >= 0, charIndex < storage.length,
               let targets = storage.attribute(.markdownImageRetry, at: charIndex, effectiveRange: nil) as? [String] {
                retryImages?(targets)
                return true
            }
            if let url = URL(string: target), let scheme = url.scheme?.lowercased() {
                if ["http", "https", "mailto"].contains(scheme) { NSWorkspace.shared.open(url) }
                return true
            }
            if let resolved = resolveLink?(target), case let .anchor(slug) = resolved {
                let lowered = slug.lowercased()
                if let heading = headings.first(where: { $0.slug.lowercased() == lowered })
                    ?? headings.first(where: { $0.title.lowercased() == lowered }) {
                    let range = NSRange(location: min(heading.utf16Location, textView.string.utf16.count), length: 0)
                    textView.scrollRangeToVisible(range)
                    textView.showFindIndicator(for: NSRange(location: range.location, length: min(heading.title.utf16.count, max(0, textView.string.utf16.count - range.location))))
                }
                return true
            }
            _ = openTarget?(target)
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = MarkdownScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        let text = MarkdownTextView(usingTextLayoutManager: false)
        text.isEditable = false
        text.isSelectable = true
        text.usesFindBar = true
        text.isVerticallyResizable = true
        text.autoresizingMask = []
        text.textContainer?.widthTracksTextView = true
        text.textContainerInset = NSSize(width: 18, height: 16)
        text.delegate = context.coordinator
        text.onInspectDiagram = onInspectDiagram
        scroll.documentView = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? MarkdownTextView else { return }
        let coordinator = context.coordinator
        coordinator.headings = content.headings
        coordinator.resolveLink = resolveLink
        coordinator.openTarget = openTarget
        coordinator.retryImages = retryImages
        text.onInspectDiagram = onInspectDiagram
        text.animatesImages = animatesImages
        if coordinator.content !== content.text {
            let anchor: (characterIndex: Int, offsetY: CGFloat)? = {
                guard coordinator.documentID == content.documentID,
                      scroll.contentView.bounds.origin.y > 0.5,
                      let layoutManager = text.layoutManager,
                      let textContainer = text.textContainer,
                      let storage = text.textStorage, storage.length > 0,
                      layoutManager.numberOfGlyphs > 0 else { return nil }
                let origin = text.textContainerOrigin
                let point = NSPoint(x: 0, y: max(0, scroll.contentView.bounds.origin.y - origin.y))
                let glyph = layoutManager.glyphIndex(for: point, in: textContainer)
                guard glyph < layoutManager.numberOfGlyphs else { return nil }
                let characterIndex = layoutManager.characterIndexForGlyph(at: glyph)
                let lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                return (characterIndex, (lineRect.minY + origin.y) - scroll.contentView.bounds.origin.y)
            }()
            (scroll as? MarkdownScrollView)?.minimumWidth = content.minimumWidth
            scroll.tile()
            coordinator.content = content.text
            coordinator.documentID = content.documentID
            text.hasPendingDiagrams = true
            text.textStorage?.setAttributedString(content.text)
            if let anchor,
               let layoutManager = text.layoutManager,
               let textContainer = text.textContainer,
               let storage = text.textStorage, storage.length > 0 {
                layoutManager.ensureLayout(for: textContainer)
                let clamped = min(anchor.characterIndex, storage.length - 1)
                let glyph = layoutManager.glyphIndexForCharacter(at: clamped)
                if glyph < layoutManager.numberOfGlyphs {
                    let lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                    let lineTop = lineRect.minY + text.textContainerOrigin.y
                    let maxY = max(0, text.frame.height - scroll.contentView.bounds.height)
                    let targetY = min(maxY, max(0, lineTop - anchor.offsetY))
                    scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.origin.x, y: targetY))
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
            }
        }
        if let scrollToHeading, scrollToHeading.id != coordinator.scrollRequestID {
            coordinator.scrollRequestID = scrollToHeading.id
            let targetLocation = min(scrollToHeading.heading.utf16Location, text.textStorage?.length ?? 0)
            let range = NSRange(location: targetLocation, length: 0)
            Task { @MainActor [weak text] in
                await Task.yield()
                guard let text else { return }
                text.scrollRangeToVisible(range)
                let length = min(scrollToHeading.heading.title.utf16.count, max(0, (text.textStorage?.length ?? 0) - targetLocation))
                if length > 0 { text.showFindIndicator(for: NSRange(location: targetLocation, length: length)) }
            }
        }
        if let findRequest, findRequest != coordinator.findRequest {
            coordinator.findRequest = findRequest
            text.window?.makeFirstResponder(text)
            let item = NSMenuItem()
            item.tag = NSTextFinder.Action.showFindInterface.rawValue
            text.performFindPanelAction(item)
        }
    }
}
