import AppKit
import Darwin
import Foundation
import SwiftUI

struct FileHexDocument: Equatable, Sendable {
    let id: UUID
    let url: URL
    let totalBytes: Int64
    let pageOffset: Int64
    let pageSize: Int
    let bytes: Data

    init(id: UUID = UUID(), url: URL, totalBytes: Int64, pageOffset: Int64, pageSize: Int, bytes: Data) {
        self.id = id
        self.url = url
        self.totalBytes = totalBytes
        self.pageOffset = pageOffset
        self.pageSize = pageSize
        self.bytes = bytes
    }

    static func == (lhs: FileHexDocument, rhs: FileHexDocument) -> Bool {
        lhs.url == rhs.url
            && lhs.totalBytes == rhs.totalBytes
            && lhs.pageOffset == rhs.pageOffset
            && lhs.pageSize == rhs.pageSize
            && lhs.bytes == rhs.bytes
    }

    var pageCount: Int {
        guard totalBytes > 0, pageSize > 0 else { return 1 }
        return Int((totalBytes - 1) / Int64(pageSize)) + 1
    }

    var currentPageIndex: Int {
        guard pageSize > 0 else { return 0 }
        return Int(pageOffset / Int64(pageSize))
    }

    var canGoPrevious: Bool { pageOffset > 0 }
    var canGoNext: Bool { pageOffset + Int64(pageSize) < totalBytes }
    var endOffset: Int64 { pageOffset + Int64(bytes.count) }
    var lastPageOffset: Int64 {
        guard totalBytes > 0, pageSize > 0 else { return 0 }
        return Int64(pageCount - 1) * Int64(pageSize)
    }
}

enum FileHexReader {
    static let defaultPageSize = 64 * 1_024

    static func readPage(url: URL, offset: Int64, pageSize: Int = defaultPageSize) throws -> (metadata: FileContentMetadata, document: FileHexDocument) {
        try Task.checkCancellation()
        guard pageSize > 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL))
        }
        let descriptor = url.withUnsafeFileSystemRepresentation {
            Darwin.open($0!, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        }
        guard descriptor >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { Darwin.close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        let metadata = FileContentMetadata(info)
        guard metadata.isRegularFile else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL))
        }
        let alignedOffset: Int64
        if metadata.size <= 0 {
            alignedOffset = 0
        } else {
            let clamped = max(0, min(offset, metadata.size - 1))
            let size64 = Int64(pageSize)
            alignedOffset = (clamped / size64) * size64
        }
        let readLength = metadata.size > alignedOffset ? Int(min(Int64(pageSize), metadata.size - alignedOffset)) : 0
        var buffer = [UInt8](repeating: 0, count: readLength)
        var totalRead = 0
        while totalRead < readLength {
            try Task.checkCancellation()
            let remaining = readLength - totalRead
            let count = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                return Darwin.pread(descriptor, base.advanced(by: totalRead), remaining, alignedOffset + Int64(totalRead))
            }
            if count > 0 {
                totalRead += count
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
        let data = totalRead == readLength ? Data(buffer) : Data(buffer.prefix(totalRead))
        let document = FileHexDocument(
            url: url,
            totalBytes: metadata.size,
            pageOffset: alignedOffset,
            pageSize: pageSize,
            bytes: data
        )
        return (metadata, document)
    }
}

enum FileHexFormatter {
    static let bytesPerRow = 16
    private static let hexDigits: [UInt8] = Array("0123456789ABCDEF".utf8)

    static func offsetWidth(for totalBytes: Int64) -> Int {
        let hexLen = String(max(0, totalBytes - 1), radix: 16).count
        return max(8, ((hexLen + 1) / 2) * 2)
    }

    static func hexOffset(_ offset: Int64, width: Int) -> String {
        let raw = String(max(0, offset), radix: 16, uppercase: true)
        if raw.count >= width { return raw }
        return String(repeating: "0", count: width - raw.count) + raw
    }

    static func plainText(bytes: Data, baseOffset: Int64, offsetWidth: Int = 8) -> String {
        guard !bytes.isEmpty else { return "" }
        let rowCount = (bytes.count + bytesPerRow - 1) / bytesPerRow
        let rowCapacity = offsetWidth + 2 + 49 + 2 + bytesPerRow + 2 + 1
        var output = [UInt8]()
        output.reserveCapacity(rowCount * rowCapacity)

        let rawBytes = Array(bytes)
        for rowStart in stride(from: 0, to: rawBytes.count, by: bytesPerRow) {
            if rowStart > 0 { output.append(10) }
            let rowEnd = min(rowStart + bytesPerRow, rawBytes.count)
            let offsetStr = hexOffset(baseOffset + Int64(rowStart), width: offsetWidth)
            output.append(contentsOf: offsetStr.utf8)
            output.append(32)
            output.append(32)

            for column in 0..<bytesPerRow {
                if column == 8 { output.append(32) }
                if rowStart + column < rowEnd {
                    let value = Int(rawBytes[rowStart + column])
                    output.append(hexDigits[value >> 4])
                    output.append(hexDigits[value & 0x0F])
                    output.append(32)
                } else {
                    output.append(32)
                    output.append(32)
                    output.append(32)
                }
            }

            output.append(32)
            output.append(124) // '|'
            for index in rowStart..<rowEnd {
                let byte = rawBytes[index]
                output.append((0x20...0x7E).contains(byte) ? byte : 46) // '.'
            }
            output.append(124) // '|'
        }
        return String(decoding: output, as: UTF8.self)
    }

    static func attributedString(for document: FileHexDocument, font: NSFont) -> NSAttributedString {
        let width = offsetWidth(for: document.totalBytes)
        let text = plainText(bytes: document.bytes, baseOffset: document.pageOffset, offsetWidth: width)
        guard !text.isEmpty else { return NSAttributedString() }

        let lineHeight = ceil(font.ascender - font.descender + font.leading) + 4
        let spaceWidth = (" " as NSString).size(withAttributes: [.font: font]).width
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        paragraph.defaultTabInterval = spaceWidth * 4
        paragraph.tabStops = []
        paragraph.baseWritingDirection = .leftToRight

        let baseAttributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph,
        ]
        let result = NSMutableAttributedString(string: text, attributes: baseAttributes)
        let rawBytes = Array(document.bytes)
        let rowCount = (rawBytes.count + bytesPerRow - 1) / bytesPerRow
        let rowStride = width + 2 + 49 + 2 + bytesPerRow + 2 + 1
        let hexSectionStart = width + 2
        let asciiPipeStart = hexSectionStart + 49 + 1

        let offsetColor = NSColor.secondaryLabelColor
        let mutedColor = NSColor.tertiaryLabelColor

        result.beginEditing()
        for row in 0..<rowCount {
            let lineStart = row * rowStride
            let rowByteStart = row * bytesPerRow
            let rowByteCount = min(bytesPerRow, rawBytes.count - rowByteStart)
            // Offset column
            result.addAttribute(.foregroundColor, value: offsetColor, range: NSRange(location: lineStart, length: width))
            // Zero hex bytes & non-printable ASCII dots
            for col in 0..<rowByteCount {
                let byte = rawBytes[rowByteStart + col]
                if byte == 0 {
                    let hexLoc = lineStart + hexSectionStart + col * 3 + (col >= 8 ? 1 : 0)
                    result.addAttribute(.foregroundColor, value: mutedColor, range: NSRange(location: hexLoc, length: 2))
                }
                if !(0x20...0x7E).contains(byte) {
                    let asciiLoc = lineStart + asciiPipeStart + 1 + col
                    result.addAttribute(.foregroundColor, value: mutedColor, range: NSRange(location: asciiLoc, length: 1))
                }
            }
            // ASCII border pipes
            result.addAttribute(.foregroundColor, value: offsetColor, range: NSRange(location: lineStart + asciiPipeStart, length: 1))
            result.addAttribute(.foregroundColor, value: offsetColor, range: NSRange(location: lineStart + asciiPipeStart + 1 + rowByteCount, length: 1))
        }
        result.endEditing()
        return result
    }
}

struct FileHexView: View {
    let document: FileHexDocument
    let fontSize: Double
    let findRequest: UUID?
    let onLoadOffset: @MainActor (Int64) -> Void
    let onOpenText: @MainActor () -> Void
    let onOpenDefault: @MainActor () -> Void
    let onShowInFinder: @MainActor () -> Void
    let onBack: @MainActor () -> Void

    private var offsetWidth: Int {
        FileHexFormatter.offsetWidth(for: document.totalBytes)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            if document.totalBytes == 0 {
                ContentUnavailableView {
                    Label("Empty File", systemImage: "doc")
                } description: {
                    Text("This file contains no text.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                FileHexTextViewer(document: document, fontSize: fontSize, findRequest: findRequest)
                    .accessibilityIdentifier("fileHexViewer")
            }
            if document.pageCount > 1 {
                Divider()
                paginationBar
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Button(action: onBack) {
                Label("Back", systemImage: "chevron.left")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .help("Back")
            .accessibilityIdentifier("hexViewBack")

            Divider()
                .frame(height: 14)

            Text("Hex View")
                .font(.callout.weight(.medium))
            Text(verbatim: ByteCountFormatter.string(fromByteCount: document.totalBytes, countStyle: .file))
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()

            Spacer(minLength: 8)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    Button("Open as Text", action: onOpenText)
                        .accessibilityIdentifier("hexOpenAsText")
                    Button("Open in Default App", action: onOpenDefault)
                    Button("Show in Finder", action: onShowInFinder)
                }
                .fixedSize()
                Menu("More", systemImage: "ellipsis.circle") {
                    Button("Open as Text", action: onOpenText)
                    Button("Open in Default App", action: onOpenDefault)
                    Button("Show in Finder", action: onShowInFinder)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("More")
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.bar)
    }

    private var paginationBar: some View {
        HStack(spacing: 8) {
            let startHex = "0x" + FileHexFormatter.hexOffset(document.pageOffset, width: offsetWidth)
            let endByte = max(document.pageOffset, document.endOffset - 1)
            let endHex = "0x" + FileHexFormatter.hexOffset(endByte, width: offsetWidth)
            Text(verbatim: "\(startHex) – \(endHex)")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer(minLength: 8)

            HStack(spacing: 4) {
                Button {
                    onLoadOffset(0)
                } label: {
                    Image(systemName: "backward.end")
                }
                .help("First Page")
                .accessibilityLabel("First Page")
                .disabled(!document.canGoPrevious)
                .accessibilityIdentifier("hexFirstPage")

                Button {
                    onLoadOffset(max(0, document.pageOffset - Int64(document.pageSize)))
                } label: {
                    Image(systemName: "chevron.left")
                }
                .help("Previous Page")
                .accessibilityLabel("Previous Page")
                .disabled(!document.canGoPrevious)
                .accessibilityIdentifier("hexPreviousPage")

                Text("Page \(Int64(document.currentPageIndex + 1)) of \(Int64(document.pageCount))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .padding(.horizontal, 4)

                Button {
                    onLoadOffset(document.pageOffset + Int64(document.pageSize))
                } label: {
                    Image(systemName: "chevron.right")
                }
                .help("Next Page")
                .accessibilityLabel("Next Page")
                .disabled(!document.canGoNext)
                .accessibilityIdentifier("hexNextPage")

                Button {
                    onLoadOffset(document.lastPageOffset)
                } label: {
                    Image(systemName: "forward.end")
                }
                .help("Last Page")
                .accessibilityLabel("Last Page")
                .disabled(!document.canGoNext)
                .accessibilityIdentifier("hexLastPage")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }
}

struct FileHexTextViewer: NSViewRepresentable {
    let document: FileHexDocument
    let fontSize: Double
    var findRequest: UUID? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        let proposed = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 640, height: 480))
        return CGSize(width: proposed.width.isFinite ? proposed.width : 640,
                      height: proposed.height.isFinite ? proposed.height : 480)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor

        let text = NSTextView(usingTextLayoutManager: true)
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
        text.textContainerInset = NSSize(width: 14, height: 10)
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = true
        text.minSize = .zero
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.textContainer?.widthTracksTextView = false
        text.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        scroll.documentView = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? NSTextView else { return }
        let coordinator = context.coordinator
        let isDark = context.environment.colorScheme == .dark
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
        let changedDocument = coordinator.document != document
        let changedStyle = coordinator.fontSize != fontSize || coordinator.isDark != isDark
        guard changedDocument || changedStyle else { return }
        coordinator.document = document
        coordinator.fontSize = fontSize
        coordinator.isDark = isDark

        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        let attributed = FileHexFormatter.attributedString(for: document, font: font)
        text.textStorage?.setAttributedString(attributed)
        text.font = font
        let lineHeight = ceil(font.ascender - font.descender + font.leading) + 4
        let sampleWidth = FileHexFormatter.offsetWidth(for: document.totalBytes) + 2 + 49 + 2 + FileHexFormatter.bytesPerRow + 2
        let charWidth = ("0" as NSString).size(withAttributes: [.font: font]).width
        let rowCount = max(1, (document.bytes.count + FileHexFormatter.bytesPerRow - 1) / FileHexFormatter.bytesPerRow)
        let contentWidth = ceil(CGFloat(sampleWidth) * charWidth + 32)
        let contentHeight = ceil(CGFloat(rowCount) * lineHeight + 24)
        text.setFrameSize(NSSize(width: max(scroll.contentSize.width, contentWidth),
                                 height: max(scroll.contentSize.height, contentHeight)))
        if changedDocument {
            text.setSelectedRange(NSRange(location: 0, length: 0))
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    @MainActor final class Coordinator {
        var document: FileHexDocument?
        var fontSize: Double?
        var isDark: Bool?
        var findRequest: UUID?
    }
}
